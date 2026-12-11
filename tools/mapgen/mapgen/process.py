"""Stage 2 — process: cached OSM + DEM -> work/<map_id>/processed/ (DESIGN.md "Stage 2").

	features.json   normalised features in local metric coordinates, with provenance,
	                estimated flags and ground statistics, sorted by id
	terrain.npz     DEM resampled bilinearly onto a regular local metric grid (native spacing)
	terrain.json    terrain metadata
	stats.json      counts, repairs, drops, estimates, warnings

Deterministic: same cache + same config => byte-identical files (no wall-clock
timestamps, sorted keys and features, fixed zip timestamps in the npz).
"""

from __future__ import annotations

import io
import math
import re
import zipfile
from collections import Counter, defaultdict

import numpy as np

from . import common
from .common import StageError, log
from .sources import dem as dem_src
from .sources import osm as osm_src

COORD_DECIMALS = 3      # mm
Z_DECIMALS = 2          # cm
MIN_AREA_M2 = 1.0
MIN_LENGTH_M = 0.5

PATH_CLASSES = {"footway", "path", "pedestrian", "steps", "cycleway", "track", "bridleway"}
SKIP_HIGHWAY = {"construction", "proposed", "abandoned", "disused", "platform", "corridor", "elevator",
	"raceway", "bus_guideway", "escape", "rest_area", "services", "via_ferrata"}
POI_KEYS = ("amenity", "shop", "craft", "office", "tourism", "historic", "healthcare", "emergency",
	"man_made", "leisure", "public_transport", "highway", "railway", "power", "advertising")
# Closed ways with these keys are areas unless area=no (highway/barrier/railway/waterway are lines).
AREA_KEYS = ("building", "building:part", "landuse", "leisure", "natural", "amenity", "shop", "place",
	"man_made", "water", "tourism", "historic", "area:highway", "office", "craft")
LINEAR_NATURAL = {"tree_row", "coastline", "cliff", "ridge", "arete", "valley", "gorge"}
LINEAR_MAN_MADE = {"pipeline", "embankment", "cutline", "dyke", "breakwater", "groyne", "pier"}

AREA_TYPES = ("park", "grass", "garden", "playground", "pitch", "parking", "plaza", "forest", "scrub",
	"water", "construction", "other")
_AREA_MAP = [
	("leisure", {"park": "park", "dog_park": "park", "garden": "garden", "playground": "playground",
		"pitch": "pitch", "track": "pitch", "common": "grass"}),
	("place", {"square": "plaza"}),
	("amenity", {"parking": "parking", "marketplace": "plaza", "bicycle_parking": "parking",
		"motorcycle_parking": "parking"}),
	("natural", {"water": "water", "wood": "forest", "scrub": "scrub", "heath": "scrub", "grassland": "grass"}),
	("landuse", {"grass": "grass", "village_green": "grass", "meadow": "grass", "recreation_ground": "park",
		"forest": "forest", "construction": "construction", "flowerbed": "garden", "allotments": "garden",
		"plant_nursery": "garden", "reservoir": "water", "basin": "water"}),
	("water", None),            # any water=* -> water
	("waterway", {"riverbank": "water", "dock": "water"}),
]


# ---------------------------------------------------------------- tag parsing


_NUM_RE = re.compile(r"^\s*([-+]?\d+(?:[.,]\d+)?)\s*(m|meters?|metres?|ft|feet|')?\s*$", re.IGNORECASE)
_FT_IN_RE = re.compile(r"^\s*(\d+)\s*'\s*(\d+(?:\.\d+)?)\s*\"\s*$")


def parse_length(value) -> float | None:
	"""OSM length tag (width/height) -> metres, or None if missing/unparseable/<= 0."""
	if value is None:
		return None
	s = str(value).strip()
	m = _FT_IN_RE.match(s)
	if m:
		v = (float(m.group(1)) * 12 + float(m.group(2))) * 0.0254
		return v if v > 0 else None
	m = _NUM_RE.match(s)
	if not m:
		return None
	v = float(m.group(1).replace(",", "."))
	unit = (m.group(2) or "m").lower()
	if unit in ("ft", "feet", "'"):
		v *= 0.3048
	return v if v > 0 and math.isfinite(v) else None


def parse_number(value) -> float | None:
	"""First number of a tag like '4', '4.5', '4;5' -> float (> 0) or None."""
	if value is None:
		return None
	m = re.match(r"^\s*(\d+(?:[.,]\d+)?)", str(value))
	if not m:
		return None
	v = float(m.group(1).replace(",", "."))
	return v if v > 0 else None


def parse_int(value, default=None):
	if value is None:
		return default
	m = re.match(r"^\s*([-+]?\d+)", str(value))
	return int(m.group(1)) if m else default


def yes(value) -> bool:
	return value is not None and str(value).lower() not in ("no", "false", "0")


def num(v: float, decimals: int = 2) -> float:
	r = round(float(v), decimals)
	return 0.0 if r == 0 else r


def normalise_sidewalk(tags: dict) -> str:
	"""-> both|left|right|no|separate|unknown."""
	v = tags.get("sidewalk")
	if v is not None:
		return {"both": "both", "left": "left", "right": "right", "no": "no", "none": "no",
			"separate": "separate", "yes": "both"}.get(str(v).lower(), "unknown")
	both = tags.get("sidewalk:both")
	if both is not None:
		return {"yes": "both", "no": "no", "separate": "separate"}.get(str(both).lower(), "unknown")
	left, right = tags.get("sidewalk:left"), tags.get("sidewalk:right")
	if left is None and right is None:
		return "unknown"
	ly, ry = left == "yes", right == "yes"
	if ly and ry:
		return "both"
	if ly:
		return "left"
	if ry:
		return "right"
	if left in ("separate", None) and right in ("separate", None):
		return "separate"
	if left in ("no", None) and right in ("no", None):
		return "no"
	return "separate" if "separate" in (left, right) else "no"


# ---------------------------------------------------------------- rules


def building_props(tags: dict, bcfg) -> tuple[dict, list[str]]:
	"""Height rule (DESIGN.md): height tag -> levels x level_height + roof_extra ->
	default_levels[type] (fallback default) x level_height. Clamped to min_height_m."""
	estimated = []
	btype = tags.get("building") or tags.get("building:part") or "yes"
	height = parse_length(tags.get("height") or tags.get("building:height"))
	levels = parse_number(tags.get("building:levels"))
	if height is not None:
		source = "osm:height"
	elif levels is not None:
		height = levels * bcfg.level_height_m + bcfg.roof_extra_m
		source = "osm:building:levels"
	else:
		if btype in bcfg.default_levels and btype != "default":
			levels = float(bcfg.default_levels[btype])
			source = "estimated:type_default"
		else:
			levels = float(bcfg.default_levels["default"])
			source = "estimated:global_default"
		height = levels * bcfg.level_height_m
		estimated += ["height", "levels"]
	if height < bcfg.min_height_m:
		height = bcfg.min_height_m
		if "height" not in estimated:
			estimated.append("height")  # a real value was raised to the configured minimum
	min_height = parse_length(tags.get("min_height"))
	if min_height is None:
		min_level = parse_number(tags.get("building:min_level"))
		if min_level is not None:
			min_height = min_level * bcfg.level_height_m
			estimated.append("min_height")
	if min_height is not None and min_height >= height:
		min_height = None
	addr = " ".join(x for x in (tags.get("addr:street"), tags.get("addr:housenumber")) if x) or None
	props = {
		"building": btype,
		"height": num(height),
		"min_height": num(min_height) if min_height is not None else 0.0,
		"levels": num(levels, 1) if levels is not None else None,
		"roof_shape": tags.get("roof:shape"),
		"roof_levels": parse_number(tags.get("roof:levels")),
		"height_source": source,
		"name": tags.get("name"),
		"address": addr,
	}
	if "building:part" in tags and "building" not in tags:
		props["part"] = True
	return props, sorted(set(estimated))


def road_width(tags: dict, highway: str, rcfg) -> tuple[float, str]:
	"""Width rule: width tag -> lanes x lane_width -> class default."""
	w = parse_length(tags.get("width"))
	if w is not None:
		return w, "osm:width"
	lanes = parse_number(tags.get("lanes"))
	if lanes is not None:
		return lanes * rcfg.lane_width_m, "estimated:lanes"
	base = highway[:-5] if highway.endswith("_link") else highway
	if base == "bridleway":
		base = "path"
	return float(rcfg.widths_m.get(base, rcfg.widths_m.get("unclassified", 6.0))), "estimated:class_default"


def area_type_of(tags: dict) -> tuple[str, str] | None:
	"""-> (area_type, "key=value" it came from) for area-ish tags, None if nothing matches."""
	for key, mapping in _AREA_MAP:
		v = tags.get(key)
		if v is None:
			continue
		if mapping is None:
			return "water", f"{key}={v}"
		if v in mapping:
			if key == "amenity" and v == "parking" and tags.get("parking") in ("underground", "multi-storey", "rooftop"):
				return "other", f"{key}={v}"
			return mapping[v], f"{key}={v}"
	for key in ("leisure", "landuse", "natural", "amenity", "place", "man_made", "tourism", "historic"):
		if key in tags:
			return "other", f"{key}={tags[key]}"
	return None


def way_is_area(tags: dict, closed: bool) -> bool:
	if not closed:
		return False
	a = tags.get("area")
	if a == "no":
		return False
	if a == "yes":
		return True
	if "building" in tags or "building:part" in tags:
		return True
	for k in ("highway", "barrier", "railway", "waterway"):
		if k in tags and k != "area:highway":
			if k == "waterway" and tags[k] in ("riverbank", "dock", "boatyard"):
				return True
			return False
	if tags.get("natural") in LINEAR_NATURAL or tags.get("man_made") in LINEAR_MAN_MADE:
		return False
	if tags.get("leisure") == "track":
		return False
	return any(k in tags for k in AREA_KEYS)


def classify(tags: dict, gtype: str, cfg) -> tuple[str | None, dict, list[str], str]:
	"""-> (kind or None, props, estimated, skip_reason). gtype: point|line|polygon."""
	if "building" in tags or "building:part" in tags:
		if tags.get("building") == "no" and "building:part" not in tags:
			pass
		elif gtype == "polygon":
			props, est = building_props(tags, cfg.buildings)
			return "building", props, est, ""
		else:
			return None, {}, [], f"building_{gtype}"
	hw = tags.get("highway")
	if hw is not None and gtype != "point":
		if hw in SKIP_HIGHWAY:
			return None, {}, [], f"highway={hw}"
		base = hw[:-5] if hw.endswith("_link") else hw
		inc = "path" if base == "bridleway" else base
		if inc not in cfg.roads.include:
			return None, {}, [], f"highway={hw} (not in roads.include)"
		width, wsrc = road_width(tags, hw, cfg.roads)
		est = [] if wsrc == "osm:width" else ["width"]
		common_p = {"width": num(width), "width_source": wsrc, "surface": tags.get("surface"), "name": tags.get("name"),
			"layer": parse_int(tags.get("layer"), 0), "bridge": yes(tags.get("bridge")), "tunnel": yes(tags.get("tunnel"))}
		if base in PATH_CLASSES:
			props = {"highway": "path" if base == "bridleway" else base, "area": gtype == "polygon",
				"footway": tags.get("footway"), **common_p}
			return "path", props, est, ""
		if gtype == "polygon":
			props = {"area_type": "plaza", "name": tags.get("name"), "tag": f"highway={hw}"}
			return "area", props, [], ""
		oneway_tag = tags.get("oneway")
		oneway = oneway_tag in ("yes", "true", "1", "-1") or (oneway_tag is None and tags.get("junction") == "roundabout")
		props = {"highway": hw, "lanes": parse_int(tags.get("lanes")), "oneway": oneway,
			"oneway_reverse": oneway_tag == "-1", "sidewalk": normalise_sidewalk(tags), **common_p}
		return "road", props, est, ""
	if "area:highway" in tags and gtype == "polygon":
		v = tags["area:highway"]
		if v in PATH_CLASSES:
			w, _ = road_width({}, v, cfg.roads)
			props = {"highway": v, "area": True, "footway": None, "width": num(w), "width_source": "estimated:class_default",
				"surface": tags.get("surface"), "name": tags.get("name"), "layer": parse_int(tags.get("layer"), 0),
				"bridge": False, "tunnel": False}
			return "path", props, ["width"], ""
		return "area", {"area_type": "other", "name": tags.get("name"), "tag": f"area:highway={v}"}, [], ""
	if "railway" in tags and gtype == "line":
		props = {"railway": tags["railway"], "name": tags.get("name"), "service": tags.get("service"),
			"usage": tags.get("usage"), "layer": parse_int(tags.get("layer"), 0), "bridge": yes(tags.get("bridge")),
			"tunnel": yes(tags.get("tunnel"))}
		return "railway", props, [], ""
	if "waterway" in tags and gtype == "line":
		props = {"waterway": tags["waterway"], "name": tags.get("name"), "width": parse_length(tags.get("width")),
			"layer": parse_int(tags.get("layer"), 0), "tunnel": yes(tags.get("tunnel"))}
		return "water", props, [], ""
	if gtype == "polygon":
		at = area_type_of(tags)
		if at is not None:
			props = {"area_type": at[0], "name": tags.get("name"), "tag": at[1]}
			return "area", props, [], ""
	if "barrier" in tags:
		props = {"barrier": tags["barrier"], "height": parse_length(tags.get("height")), "material": tags.get("material")}
		return "barrier", props, [], ""
	if tags.get("natural") == "tree" and gtype == "point":
		return "tree", {}, [], ""
	if tags.get("natural") == "tree_row":
		return None, {}, [], "natural=tree_row (individual tree positions unknown)"
	if gtype == "point":
		for k in POI_KEYS:
			if k in tags:
				props = {k: tags[k], "name": tags.get("name")}
				for k2 in POI_KEYS:
					if k2 in tags:
						props[k2] = tags[k2]
				return "poi", props, [], ""
	return None, {}, [], "no_used_tags"


# ---------------------------------------------------------------- geometry helpers


def _round_coords(obj):
	if isinstance(obj, (list, tuple)):
		if obj and isinstance(obj[0], (int, float)):
			return [num(v, COORD_DECIMALS) for v in obj[:2]]
		return [_round_coords(o) for o in obj]
	return obj


def to_geojson(geom) -> dict:
	from shapely.geometry import mapping
	m = mapping(geom)
	return {"type": m["type"], "coordinates": _round_coords(m["coordinates"])}


def _parts(geom, dim: int) -> list:
	"""Flatten geom into its parts of the given dimension (0 point, 1 line, 2 polygon)."""
	out, stack = [], [geom]
	while stack:
		g = stack.pop()
		if g is None or g.is_empty:
			continue
		t = g.geom_type
		if t in ("MultiPoint", "MultiLineString", "MultiPolygon", "GeometryCollection"):
			stack.extend(reversed(list(g.geoms)))
		elif (dim == 0 and t == "Point") or (dim == 1 and t in ("LineString", "LinearRing")) or (dim == 2 and t == "Polygon"):
			out.append(g)
	return out


def finish_polygonal(geom):
	"""Snap to mm, keep polygonal parts, orient (exterior CCW), drop slivers."""
	import shapely
	from shapely.geometry import MultiPolygon
	g = shapely.set_precision(geom, 10 ** -COORD_DECIMALS)
	parts = [p for p in _parts(g, 2) if p.area >= MIN_AREA_M2]
	if not parts:
		return None
	g = parts[0] if len(parts) == 1 else MultiPolygon(parts)
	return shapely.orient_polygons(g)


def finish_linear(geom):
	import shapely
	from shapely.geometry import MultiLineString
	parts = _parts(geom, 1)
	if not parts:
		return None
	g = parts[0] if len(parts) == 1 else shapely.line_merge(MultiLineString(parts))
	g = shapely.set_precision(g, 10 ** -COORD_DECIMALS)
	parts = [p for p in _parts(g, 1) if p.length >= MIN_LENGTH_M]
	if not parts:
		return None
	return parts[0] if len(parts) == 1 else MultiLineString(parts)


# ---------------------------------------------------------------- terrain


class TerrainGrid:
	"""heights (rows, cols) local z; cell centres x = x0 + c*dx, y = y0 + r*dy (r grows north)."""

	def __init__(self, heights, x0, y0, dx, dy):
		self.heights, self.x0, self.y0, self.dx, self.dy = heights, x0, y0, dx, dy

	def sample(self, xs, ys) -> np.ndarray:
		from scipy.ndimage import map_coordinates
		r = (np.asarray(ys, dtype=np.float64) - self.y0) / self.dy
		c = (np.asarray(xs, dtype=np.float64) - self.x0) / self.dx
		return map_coordinates(self.heights.astype(np.float64), [r, c], order=1, mode="nearest")


def dem_sampler(band, transform):
	"""Bilinear sampler of the DEM raster at lon/lat (pixel values at pixel centres)."""
	from scipy.ndimage import map_coordinates
	inv = ~transform

	def sample(lon, lat):
		x, y = np.asarray(lon, dtype=np.float64), np.asarray(lat, dtype=np.float64)
		cols = inv.a * x + inv.b * y + inv.c - 0.5
		rows = inv.d * x + inv.e * y + inv.f - 0.5
		outside = int(np.count_nonzero((cols < 0) | (rows < 0) | (cols > band.shape[1] - 1) | (rows > band.shape[0] - 1)))
		return map_coordinates(band, [rows, cols], order=1, mode="nearest"), outside
	return sample


def fill_nodata(band, mask):
	"""Nearest valid neighbour (scipy EDT); returns (filled, count)."""
	n = int(mask.sum())
	if n == 0:
		return band, 0
	if n == mask.size:
		raise StageError("DEM window is entirely nodata")
	from scipy.ndimage import distance_transform_edt
	_, (ri, ci) = distance_transform_edt(mask, return_indices=True)
	return band[ri, ci], n


def sample_points(geom, spacing: float = 2.0, cap: int = 20000) -> tuple[np.ndarray, np.ndarray]:
	"""Deterministic sample points over a geometry for ground statistics."""
	import shapely
	t = geom.geom_type
	if t == "Point":
		return np.array([geom.x]), np.array([geom.y])
	coords = shapely.get_coordinates(geom)
	xs, ys = [coords[:, 0]], [coords[:, 1]]
	if t in ("Polygon", "MultiPolygon"):
		minx, miny, maxx, maxy = geom.bounds
		s = max(spacing, math.sqrt(max(geom.area, 1e-9) / cap))
		gx = np.arange(math.floor(minx / s) * s + s / 2, maxx, s)
		gy = np.arange(math.floor(miny / s) * s + s / 2, maxy, s)
		if len(gx) and len(gy):
			X, Y = np.meshgrid(gx, gy)
			X, Y = X.ravel(), Y.ravel()
			inside = shapely.contains_xy(geom, X, Y)
			xs.append(X[inside])
			ys.append(Y[inside])
	else:
		lines = _parts(geom, 1)
		total = sum(ln.length for ln in lines)
		s = max(spacing, total / cap)
		for ln in lines:
			d = np.arange(0.0, ln.length, s)
			if len(d):
				pc = shapely.get_coordinates(shapely.line_interpolate_point(ln, d))
				xs.append(pc[:, 0])
				ys.append(pc[:, 1])
	return np.concatenate(xs), np.concatenate(ys)


def write_npz(path, arrays: dict) -> None:
	"""np.savez equivalent with fixed zip timestamps (byte-identical reruns)."""
	path.parent.mkdir(parents=True, exist_ok=True)
	with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
		for name in sorted(arrays):
			buf = io.BytesIO()
			np.lib.format.write_array(buf, np.asarray(arrays[name]), allow_pickle=False)
			info = zipfile.ZipInfo(name + ".npy", date_time=(1980, 1, 1, 0, 0, 0))
			info.compress_type = zipfile.ZIP_DEFLATED
			info.external_attr = 0o644 << 16
			zf.writestr(info, buf.getvalue())


# ---------------------------------------------------------------- main


def run(cfg) -> dict:
	import shapely
	from pyproj import CRS, Transformer
	from shapely.geometry import LineString, Point, Polygon

	osm_json, osm_meta_path = osm_src.cache_paths_for(cfg)
	data, osm_meta = osm_src.load_cached(osm_json, osm_meta_path)
	tif, dem_meta_path = dem_src.cache_paths_for(cfg)
	band, dtransform, dem_meta, nodata_mask = dem_src.load_cached(tif, dem_meta_path)
	if common.file_sha256(tif) != dem_meta.get("sha256"):
		raise StageError(f"DEM cache {tif} does not match its sha256; run download --force")

	warnings: list[str] = []
	crs = CRS.from_user_input(cfg.crs)
	fwd = Transformer.from_crs("EPSG:4326", crs, always_xy=True)
	inv = Transformer.from_crs(crs, "EPSG:4326", always_xy=True)

	# ---- area + origin
	area_ll = cfg.area_polygon_lonlat()
	area_proj = shapely.transform(area_ll, lambda xy: np.column_stack(fwd.transform(xy[:, 0], xy[:, 1])))
	if cfg.origin == "auto":
		minx, miny, maxx, maxy = area_proj.bounds
		oe, on = round((minx + maxx) / 2.0), round((miny + maxy) / 2.0)
	else:
		e, n = fwd.transform(float(cfg.origin["lon"]), float(cfg.origin["lat"]))
		oe, on = round(e), round(n)
	olon, olat = inv.transform(float(oe), float(on))
	origin = {"lat": round(olat, 7), "lon": round(olon, 7), "easting": float(oe), "northing": float(on)}

	def to_local(lon, lat):
		x, y = fwd.transform(lon, lat)
		return np.asarray(x) - oe, np.asarray(y) - on

	area = shapely.transform(area_proj, lambda xy: xy - np.array([oe, on], dtype=np.float64))
	area = finish_polygonal(area)
	if area is None:
		raise StageError("map area is empty after projection")
	if not area.is_valid:
		area = shapely.make_valid(area)
	far = max(abs(v) for v in area.bounds)
	if far > 327.0:
		warnings.append(f"network_range: the area reaches {far:.0f} m from the origin (> ±327 m movement range)")

	# ---- terrain grid
	band, filled = fill_nodata(band, nodata_mask)
	if filled:
		warnings.append(f"dem: {filled} nodata pixel(s) filled from the nearest valid pixel")
	sample_dem = dem_sampler(band, dtransform)
	z0_abs, _ = sample_dem([olon], [olat])
	vertical_origin = round(float(z0_abs[0]), 1)
	dx, dy = (round(float(v), 2) for v in dem_meta["native_resolution_m"])
	m = cfg.area.margin_m
	minx, miny, maxx, maxy = area.bounds
	x0 = math.floor((minx - m) / dx) * dx
	y0 = math.floor((miny - m) / dy) * dy
	cols = int(math.ceil((maxx + m - x0) / dx)) + 1
	rows = int(math.ceil((maxy + m - y0) / dy)) + 1
	gx = x0 + np.arange(cols) * dx
	gy = y0 + np.arange(rows) * dy
	X, Y = np.meshgrid(gx, gy)  # rows grow north
	glon, glat = inv.transform(X.ravel() + oe, Y.ravel() + on)
	habs, outside = sample_dem(glon, glat)
	if outside:
		warnings.append(f"terrain: {outside} grid point(s) outside the DEM window (edge-clamped)")
	heights = (habs.reshape(rows, cols) - vertical_origin).astype(np.float32)
	grid = TerrainGrid(heights, x0, y0, dx, dy)

	# ---- OSM -> features
	osm = osm_src.OsmData(data)
	osm.project(lambda lon, lat: to_local(lon, lat))
	stats_skip: Counter = Counter()
	dropped: Counter = Counter()
	repaired = 0
	assembly_problems = []
	features: dict[str, dict] = {}
	retrieved_at = osm_meta.get("retrieved_at")
	base_ts = osm_meta.get("osm_base_timestamp")

	candidates = []  # (osm_type, osm_id, tags, raw geometry, gtype)
	for nid in sorted(osm.nodes):
		el = osm.nodes[nid]
		tags = el.get("tags")
		if not tags:
			continue
		x, y = osm.node_coord(nid)
		candidates.append(("node", nid, tags, Point(x, y), "point"))
	for wid in sorted(osm.ways):
		el = osm.ways[wid]
		tags = el.get("tags") or {}
		if not tags:
			continue
		coords = osm.way_coords(el)
		if not coords or len(coords) < 2:
			dropped["way_missing_nodes"] += 1
			continue
		closed = el["nodes"][0] == el["nodes"][-1] and len(coords) >= 4
		if way_is_area(tags, closed):
			candidates.append(("way", wid, tags, Polygon(coords), "polygon"))
		else:
			candidates.append(("way", wid, tags, LineString(coords), "line"))
	for rid in sorted(osm.relations):
		el = osm.relations[rid]
		tags = el.get("tags") or {}
		if tags.get("type") not in ("multipolygon",):
			stats_skip[f"relation type={tags.get('type')}"] += 1
			continue
		geom, info = osm_src.relation_polygon(osm, el)
		if info["open_chains"] or info["missing_members"]:
			assembly_problems.append({"id": f"relation/{rid}", **info})
		if geom is None:
			dropped["multipolygon_unassembled"] += 1
			continue
		candidates.append(("relation", rid, tags, geom, "polygon"))

	for otype, oid, tags, geom, gtype in candidates:
		fid = f"{otype}/{oid}"
		kind, props, estimated, reason = classify(tags, gtype, cfg)
		if kind is None:
			stats_skip[reason] += 1
			continue
		if kind == "tree" and not cfg.vegetation.osm_trees:
			stats_skip["tree (vegetation.osm_trees=false)"] += 1
			continue
		if gtype == "polygon":
			fixed, was_repaired = osm_src.repair_polygonal(geom)
			if fixed is None:
				dropped["invalid_unrepairable"] += 1
				continue
			if was_repaired:
				repaired += 1
			geom = fixed
			if kind == "building":
				if not area.contains(geom.centroid):
					stats_skip["outside_area"] += 1
					continue
				out = finish_polygonal(geom)
			else:
				if not geom.intersects(area):
					stats_skip["outside_area"] += 1
					continue
				out = finish_polygonal(geom.intersection(area))
			if out is None:
				dropped["degenerate_area"] += 1
				continue
		elif gtype == "line":
			if not geom.intersects(area):
				stats_skip["outside_area"] += 1
				continue
			out = finish_linear(geom.intersection(area))
			if out is None:
				dropped["degenerate_length"] += 1
				continue
		else:
			if not area.covers(geom):
				stats_skip["outside_area"] += 1
				continue
			out = shapely.set_precision(geom, 10 ** -COORD_DECIMALS)
		if fid in features:
			dropped["duplicate_id"] += 1
			continue
		sx, sy = sample_points(out)
		z = grid.sample(sx, sy)
		features[fid] = {
			"id": fid,
			"kind": kind,
			"geometry": to_geojson(out),
			"props": props,
			"provenance": {"source": "openstreetmap", "osm_type": otype, "osm_id": oid, "tags": dict(tags),
				"retrieved_at": retrieved_at, "osm_base_timestamp": base_ts},
			"estimated": estimated,
			"ground": {"min": num(z.min(), Z_DECIMALS), "mean": num(z.mean(), Z_DECIMALS), "max": num(z.max(), Z_DECIMALS)},
			"_geom": out,
		}

	# building:part handling: flag outlines that have parts inside them.
	parts = [f for f in features.values() if f["kind"] == "building" and f["props"].get("part")]
	if parts:
		for f in features.values():
			if f["kind"] == "building" and not f["props"].get("part"):
				if any(f["_geom"].contains(p["_geom"].representative_point()) for p in parts):
					f["props"]["has_parts"] = True

	ordered = [features[k] for k in sorted(features)]
	fit_stats = fit_road_widths(ordered, cfg)
	stats = build_stats(ordered, cfg)
	stats["roads"]["width_fit"] = fit_stats
	if fit_stats["fitted"]:
		log.info("process: %d of %d estimated road widths fitted to the buildings (median %.1f -> %.1f m, %d at the "
			"%.1f m minimum)", fit_stats["fitted"], fit_stats["candidates"], fit_stats["width_before_median_m"],
			fit_stats["width_after_median_m"], fit_stats["at_min_width"], cfg.roads.min_width_m)
	stats["overlapping_buildings"] = _building_overlaps(ordered)
	for f in ordered:
		f.pop("_geom")

	if assembly_problems:
		warnings.append(f"osm: {len(assembly_problems)} multipolygon(s) with open rings or missing members")
	overlaps = stats["overlapping_buildings"]
	if overlaps:
		warnings.append(f"osm: {len(overlaps)} pair(s) of building footprints overlap in the source "
			f"({sum(o['area_m2'] for o in overlaps):.1f} m² in all); kept as mapped")
	stats.update({
		"map_id": cfg.map_id,
		"repaired": repaired,
		"dropped": dict(sorted(dropped.items())),
		"skipped": dict(sorted(stats_skip.items())),
		"multipolygon_problems": assembly_problems,
		"warnings": warnings,
		"osm_elements": osm_meta.get("element_count"),
		"terrain": {"rows": rows, "cols": cols, "dx": dx, "dy": dy,
			"min": num(float(heights.min())), "max": num(float(heights.max())), "vertical_origin_m": vertical_origin},
	})

	area_info = None
	if cfg.area.polygon_file:
		area_info = {"polygon_file": cfg.area.polygon_file, "sha256": common.file_sha256(cfg.polygon_file_path())}
	generated_at = max(t for t in (retrieved_at, dem_meta.get("retrieved_at")) if t)
	attribution = [osm_meta.get("attribution", osm_src.ATTRIBUTION), dem_meta.get("attribution")]
	doc = {
		"map_id": cfg.map_id,
		"crs": cfg.crs,
		"origin": origin,
		"vertical_origin_m": vertical_origin,
		"area": to_geojson(area),
		"area_wgs84_bounds": [num(v, 7) for v in area_ll.bounds],
		"source": {"osm": osm_meta, "dem": dem_meta,
			"config": {"path": cfg.path.name if cfg.path else None, "sha256": cfg.config_sha256, "area_file": area_info}},
		"attribution": attribution,
		"generator": {"name": common.GENERATOR_NAME, "version": common.GENERATOR_VERSION},
		# Deterministic: the newest source retrieval time, not the wall clock.
		"generated_at": generated_at,
		"features": ordered,
	}
	terrain_doc = {
		"dataset": dem_meta["dataset"],
		"product": dem_meta.get("product"),
		"tile_ids": dem_meta.get("tile_ids"),
		"native_resolution_arcsec": dem_meta["native_resolution_arcsec"],
		"native_resolution_m": dem_meta["native_resolution_m"],
		"source_crs": dem_meta["crs"],
		"target_crs": cfg.crs,
		"vertical_datum": dem_meta["vertical_datum"],
		"heights": "local z in metres = absolute (EGM2008) - vertical_origin_m",
		"vertical_origin_m": vertical_origin,
		"grid": {"x0": num(x0, 3), "y0": num(y0, 3), "dx": dx, "dy": dy, "rows": rows, "cols": cols,
			"convention": "cell centres x = x0 + c*dx, y = y0 + r*dy; row index grows north; local metric"},
		"resampling": "bilinear from the DEM pixel centres at native spacing (no added detail)",
		"nodata": {"count": filled, "method": "nearest valid pixel" if filled else "none needed"},
		"min": num(float(heights.min())), "max": num(float(heights.max())),
		"min_abs": num(float(heights.min()) + vertical_origin), "max_abs": num(float(heights.max()) + vertical_origin),
		"license": dem_meta.get("license"), "license_url": dem_meta.get("license_url"),
		"attribution": dem_meta.get("attribution"), "retrieved_at": dem_meta.get("retrieved_at"),
	}

	final = common.map_work_dir(cfg.map_id) / "processed"
	with common.atomic_dir(final) as tmp:
		common.write_json(tmp / "features.json", doc)
		write_npz(tmp / "terrain.npz", {
			"heights": heights,
			"x0": np.float64(x0), "y0": np.float64(y0), "dx": np.float64(dx), "dy": np.float64(dy),
			"vertical_origin_m": np.float64(vertical_origin),
		})
		common.write_json(tmp / "terrain.json", terrain_doc)
		common.write_json(tmp / "stats.json", stats)
	log.info("process: %d features (%s) -> %s", len(ordered),
		", ".join(f"{k} {v}" for k, v in stats["counts"].items()), final)
	log.info("process: terrain %dx%d @ %.2fx%.2f m, z %.1f..%.1f m (vertical origin %.1f m), %d repaired, dropped %s",
		cols, rows, dx, dy, heights.min(), heights.max(), vertical_origin, repaired, dict(dropped))
	for w in warnings:
		log.warning("%s", w)
	return stats


def build_stats(features: list[dict], cfg) -> dict:
	counts = Counter(f["kind"] for f in features)
	b = [f for f in features if f["kind"] == "building"]
	roads = [f for f in features if f["kind"] == "road"]
	paths = [f for f in features if f["kind"] == "path"]
	areas = [f for f in features if f["kind"] == "area"]
	by_class = defaultdict(Counter)
	length_by_class = defaultdict(float)
	for f in roads + paths:
		by_class[f["props"]["highway"]][f["props"]["width_source"]] += 1
		length_by_class[f["props"]["highway"]] += f["_geom"].length
	est_props = Counter(p for f in features for p in f["estimated"])
	return {
		"counts": dict(sorted(counts.items())),
		"buildings": {
			"total": len(b),
			"height_source": dict(sorted(Counter(f["props"]["height_source"] for f in b).items())),
			"with_height_tag": sum(1 for f in b if f["props"]["height_source"] == "osm:height"),
			"with_levels_tag": sum(1 for f in b if "building:levels" in f["provenance"]["tags"]),
			"estimated_height": sum(1 for f in b if "height" in f["estimated"]),
			"by_type": dict(sorted(Counter(f["props"]["building"] for f in b).items())),
			"parts": sum(1 for f in b if f["props"].get("part")),
			"with_holes": sum(1 for f in b if f["geometry"]["type"] == "MultiPolygon"
				or len(f["geometry"]["coordinates"]) > 1),
			"footprint_m2": num(sum(f["_geom"].area for f in b), 1),
		},
		"roads": {
			"total": len(roads),
			"by_class": {k: dict(sorted(v.items())) for k, v in sorted(by_class.items()) if any(
				f["props"]["highway"] == k for f in roads)},
			"width_source": dict(sorted(Counter(f["props"]["width_source"] for f in roads).items())),
			"sidewalk": dict(sorted(Counter(f["props"]["sidewalk"] for f in roads).items())),
			"length_m_by_class": {k: num(v, 1) for k, v in sorted(length_by_class.items())},
		},
		"paths": {
			"total": len(paths),
			"by_class": {k: dict(sorted(v.items())) for k, v in sorted(by_class.items()) if any(
				f["props"]["highway"] == k for f in paths)},
			"areas": sum(1 for f in paths if f["props"]["area"]),
		},
		"areas": {
			"by_type": dict(sorted(Counter(f["props"]["area_type"] for f in areas).items())),
			"m2_by_type": {k: num(sum(f["_geom"].area for f in areas if f["props"]["area_type"] == k), 1)
				for k in sorted({f["props"]["area_type"] for f in areas})},
		},
		"trees": counts.get("tree", 0),
		"pois": dict(sorted(Counter(next((f"{k}={f['props'][k]}" for k in POI_KEYS if k in f["props"]), "?")
			for f in features if f["kind"] == "poi").items())),
		"estimated": {"features": sum(1 for f in features if f["estimated"]), "props": dict(sorted(est_props.items()))},
	}


FIT_STEP_M = 1.0          # clearance samples along the centreline
FIT_PERCENTILE = 10       # robust "narrowest" clearance per side (a few close corners don't count)
FIT_MIN_SIDE_M = 0.5      # the surface always reaches this far to each side (covers the centreline)
FITTED_SOURCE = "estimated:fitted_to_buildings"


def _floor05(x: float) -> float:
	return math.floor(x * 20.0 + 1e-6) / 20.0


def fit_sides(free_l: float, free_r: float, est: float, min_w: float, res_l: float, res_r: float) -> tuple[float, float]:
	"""(left, right) extent of the road surface from its centreline, fitted to the free
	space to the facades on each side (`free_*` = clearance - building clearance; inf =
	no building). Priorities: (1) at least min_w wide, (2) res_* left for a sidewalk on
	that side, (3) the estimated width est, centred on the centreline unless one side
	lacks room - then the surface shifts into the free side (the real street space; OSM
	centrelines are often off-centre). Never wider than est; each side >= FIT_MIN_SIDE_M."""
	room_l, room_r = free_l - res_l, free_r - res_r
	if room_l + room_r >= est:
		total = est
		left = est / 2.0
		if left > room_l:
			left = room_l
		elif est - left > room_r:
			left = est - room_r
		left = round(left * 20.0) / 20.0        # 5 cm steps; the total stays the estimate
	elif room_l + room_r >= min_w:
		left, right = _floor05(room_l), _floor05(room_r)
		total = max(min_w, left + right)
	else:
		# Facades closer than min_w + sidewalks: sidewalks give way, the minimum road sits
		# centred between the facades (the ground stage clips it where they are even closer).
		total = min_w
		left = round((min_w / 2.0 + (free_l - free_r) / 2.0) * 20.0) / 20.0
	# Each side covers the centreline by FIT_MIN_SIDE_M (may shift, never widens past total).
	left = min(max(FIT_MIN_SIDE_M, left), total - FIT_MIN_SIDE_M)
	right = total - left
	return round(left, 2), round(right, 2)


def fit_road_widths(features: list[dict], cfg) -> dict:
	"""Fit estimated road widths to the street space between the real footprints.

	For every drawn road whose width is estimated (never `osm:width`): sample the
	centreline every FIT_STEP_M, cast a perpendicular ray to each side and measure the
	distance to the first solid footprint; the clearance of a side is the
	FIT_PERCENTILE-th percentile of its samples (fewer than that share of samples with a
	footprint within reach = open). Ignored: canopies and raised parts (the street passes
	under them) and footprints the centreline itself runs through for >= PASSAGE_MIN_M
	(passages / covered ways / data errors). `fit_sides` turns the two clearances (minus
	roads.building_clearance_m) into the surface's extent left and right of the centreline.
	Roads whose surface changes get width = left + right (<= the estimate), width_source
	FITTED_SOURCE, `width_left`/`width_right`, `width_unfitted` (+ its source) and
	`width_fit` (the measurements). Mutates the features; returns stats."""
	import shapely
	from shapely.strtree import STRtree

	from .geometry.ground import PASSAGE_MIN_M, building_is_open_below, sidewalk_side, width_is_estimated

	rc = cfg.roads
	stats = {"enabled": bool(rc.fit_to_buildings), "candidates": 0, "fitted": 0, "narrowed": 0, "shifted_only": 0,
		"kept_estimate": 0, "no_buildings_near": 0, "at_min_width": 0, "real_width": 0, "skipped_tunnel": 0}
	if not rc.fit_to_buildings:
		return stats
	blds = [f for f in features if f["kind"] == "building" and not building_is_open_below(f["props"])]
	geoms = [f["_geom"] for f in blds]
	tree = STRtree(geoms) if geoms else None
	include = set(rc.include)
	clear = float(rc.building_clearance_m)
	min_w = float(rc.min_width_m)
	before, after = [], []
	for f in features:
		p = f["props"]
		if f["kind"] != "road" or p.get("highway") not in include:
			continue
		if p.get("tunnel"):
			stats["skipped_tunnel"] += 1
			continue
		if not width_is_estimated(p):
			stats["real_width"] += 1
			continue
		lines = _parts(f["_geom"], 1)
		if not lines:
			continue
		stats["candidates"] += 1
		est = float(p["width"])
		side = sidewalk_side(p)
		reserve_l = float(rc.fit_sidewalk_min_m) if side in ("both", "left") else 0.0
		reserve_r = float(rc.fit_sidewalk_min_m) if side in ("both", "right") else 0.0
		reach = est + clear + max(reserve_l, reserve_r) + 1.0
		near = [] if tree is None else sorted(int(i) for i in tree.query(f["_geom"], predicate="dwithin", distance=reach))
		ignored, cand = [], []
		for i in near:
			inside = f["_geom"].intersection(geoms[i]).length
			(ignored if inside >= PASSAGE_MIN_M else cand).append(i)
		if not cand:
			stats["no_buildings_near"] += 1
			continue
		obstacles = shapely.union_all([geoms[i] for i in cand])
		shapely.prepare(obstacles)
		dl, dr = [], []
		for line in lines:
			L = line.length
			n = max(1, int(round(L / FIT_STEP_M)))
			s = (np.arange(n) + 0.5) * (L / n)
			pts = shapely.line_interpolate_point(line, s)
			a = shapely.get_coordinates(shapely.line_interpolate_point(line, np.maximum(s - 0.5, 0.0)))
			b = shapely.get_coordinates(shapely.line_interpolate_point(line, np.minimum(s + 0.5, L)))
			t = b - a
			tl = np.hypot(t[:, 0], t[:, 1])
			ok = tl > 1e-9
			if not ok.any():
				continue
			pts, a, t, tl = pts[ok], shapely.get_coordinates(pts[ok]), t[ok], tl[ok]
			nl = np.column_stack([-t[:, 1], t[:, 0]]) / tl[:, None]   # left of travel
			for sign, out in ((1.0, dl), (-1.0, dr)):
				ends = a + sign * nl * reach
				rays = shapely.linestrings(np.stack([a, ends], axis=1))
				hit = shapely.intersection(rays, obstacles)
				d = shapely.distance(pts, hit)
				d = np.where(shapely.is_empty(hit) | ~np.isfinite(d), np.inf, d)
				out.extend(d.tolist())
		if not dl:
			continue
		cl = [float(np.percentile(np.minimum(d, reach), FIT_PERCENTILE)) for d in (dl, dr)]
		free = [c - clear if c < reach - 1e-9 else math.inf for c in cl]
		left, right = fit_sides(free[0], free[1], est, min_w, reserve_l, reserve_r)
		new = round(left + right, 2)
		if abs(left - right) < 1e-6 and new >= est - 1e-6:
			stats["kept_estimate"] += 1
			continue
		at_min = new <= min_w + 1e-6
		stats["fitted"] += 1
		stats["narrowed" if new < est - 1e-6 else "shifted_only"] += 1
		stats["at_min_width"] += int(at_min)
		before.append(est)
		after.append(new)
		p["width_unfitted"] = num(est)
		p["width_unfitted_source"] = p["width_source"]
		p["width"] = num(new)
		p["width_left"] = num(left)
		p["width_right"] = num(right)
		p["width_source"] = FITTED_SOURCE
		p["width_fit"] = {
			"clearance_left_m": num(cl[0]) if free[0] < math.inf else None,
			"clearance_right_m": num(cl[1]) if free[1] < math.inf else None,
			"percentile": FIT_PERCENTILE, "samples": len(dl), "reach_m": num(reach), "building_clearance_m": num(clear),
			"sidewalk_reserve_m": [num(reserve_l), num(reserve_r)], "min_width_m": num(min_w), "at_min_width": at_min,
			"ignored_buildings": [blds[i]["id"] for i in ignored],
		}
		if "width" not in f["estimated"]:
			f["estimated"] = sorted(set(f["estimated"]) | {"width"})
	if after:
		stats["width_before_median_m"] = num(float(np.median(before)))
		stats["width_after_median_m"] = num(float(np.median(after)))
		stats["width_after_histogram"] = {f"{k}-{k + 1} m": c for k, c in
			sorted(Counter(int(math.floor(w)) for w in after).items())}
	return stats


def _building_overlaps(ordered: list[dict]) -> list[dict]:
	"""Pairs of non-part building footprints that overlap each other in the source data
	(an OSM mapping issue). Reported, never changed: the generator keeps what was mapped."""
	from shapely.strtree import STRtree
	blds = [f for f in ordered if f["kind"] == "building" and not f["props"].get("part")]
	geoms = [f["_geom"] for f in blds]
	tree = STRtree(geoms)
	out = []
	for i, g in enumerate(geoms):
		for j in sorted(int(k) for k in tree.query(g)):
			if j <= i:
				continue
			area = g.intersection(geoms[j]).area
			if area > 0.01:
				out.append({"ids": [blds[i]["id"], blds[j]["id"]], "area_m2": round(area, 2)})
	return out
