"""Buildings: real OSM footprints extruded into low-poly 1980s-90s Izmir apartment blocks.

build(ctx) -> list[MeshPart]: per building one "Buildings" part (M_MapFacade walls +
M_MapRoof roof) and one "BuildingCollision" part (a plain prism), both with
chunk_key = the chunk of the footprint's centroid (DESIGN.md "Chunks").

Geometry (DESIGN.md Stage 3 "Buildings"):
- The footprint is the processed polygon, holes and concave corners included. Only
  near-duplicate (< 0.2 m apart) and collinear (< 5 cm off the line) vertices are
  dropped; if that would change the area by more than 0.5 % the raw ring is used.
- Walls run from ground.min - foundation_m (and never above the drawn terrain under the
  outline) up to ground.mean + height; building:part features with min_height start at
  ground.mean + min_height and get an underside.
- Facade: every wall edge is cut into n = max(1, round(len / facade_bay_m)) bays of
  equal width; every bay of every level is one quad mapped onto a module of the
  T_MapFacade atlas (art/paint_textures.py). Levels come from props.levels, else
  round(height / level_height_m); the storeys stretch a little so that a parapet band of
  0.3-1.2 m is left on top, the level count is never changed. The wall below the
  ground floor is the stone plinth module; where the drawn terrain in front of a bay
  drops 2 m or more below the ground floor (slopes), that bay shows exposed basement
  storeys (grilled windows) instead of a tall stone wall. Balcony bays get a real
  1 m deep balcony box (the module's painted parapet on its front; glazed-in balconies
  are a full-storey box), never at concave corners or towards a nearby building; a box
  that would hit a building or hang lower than BALCONY_MIN_CLEARANCE_M over a road,
  sidewalk or path becomes a plain window instead.
- Wall quads hidden by an adjoining building (party walls, PARTY_GAP_M) are left out of
  the render mesh; the collision prism keeps every wall.
- Flat roof triangulated with a constrained Delaunay triangulation, 0.2 m parapet
  with a coping round it. Apartment roofs carry a few solar water heaters (decoration,
  like the curtains: not a geographic claim; counted in stats).
- building=roof is an open canopy (slab on posts), building=construction an unfinished
  concrete frame with brick infill, garages/sheds/kiosks plain bays.

Which module goes where is decided per building from a seed
(stable_seed(cfg.seed, feature id, ...)): one plaster colour per building; shops on
the ground floor of street-facing walls when the building has shop/amenity POIs or
tags, is building=retail/commercial or faces a main road; otherwise the apartment
entrance on the wall nearest a road (stairwell windows above it) and windows; party
walls (touching another building) stay blank; windows vary per bay and storey,
balconies per column on street sides.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field

import numpy as np
import shapely
from shapely.geometry import MultiPolygon, Point, Polygon, shape
from shapely.geometry.polygon import orient
from shapely.strtree import STRtree

from ..art.paint_textures import COLOUR_NAMES, SHOPS, module_uv_rect
from ..common import log, stable_seed
from ..meshdata import MeshPart

FACADE = "M_MapFacade"
ROOF = "M_MapRoof"
MATERIALS = [FACADE, ROOF]

DUPLICATE_M = 0.2
COLLINEAR_M = 0.05
SHORT_EDGE_M = 1.0
PARAPET_T = 0.2
COPING_H = 0.08
BAND_MIN, BAND_MAX = 0.3, 1.2
FOUNDATION_DEFAULT = 0.5
BALCONY_DEPTH = 1.0
BASEMENT_MIN_DROP_M = 2.0
BALCONY_INSET = 0.12          # each side, so neighbouring balconies don't touch
BALCONY_PARAPET_PX = 15       # the painted parapet + slab band: the bottom 15 of 32 module rows
BALCONY_MIN_CLEARANCE_M = 2.5  # a balcony box over a road/sidewalk/path never hangs lower than this
# Hidden party walls: a wall quad is dropped from the render mesh (never from the collision
# prism) when another solid building covers the whole quad - every sample point PARTY_GAP_M in
# front of the bay lies in a neighbour whose walls span the quad's height. Touching/overlapping
# neighbours (within PARTY_TOUCH_M) hide it from both sides; across a real slit (up to
# PARTY_GAP_M) only one of the two walls is dropped (the building with the larger id), so the
# slit still shows a wall instead of the sky.
PARTY_GAP_M = 0.3
PARTY_TOUCH_M = 0.05
PARTY_SAMPLES = (0.0, 0.25, 0.5, 0.75, 1.0)

MAIN_ROADS = {"motorway", "trunk", "primary", "secondary", "tertiary", "motorway_link", "trunk_link",
	"primary_link", "secondary_link", "tertiary_link"}
CANOPY_TYPES = {"roof", "carport"}
UNFINISHED_TYPES = {"construction"}
PLAIN_TYPES = {"garage", "garages", "shed", "hut", "cabin", "service", "kiosk", "container", "toilets",
	"transformer_tower", "storage_tank", "greenhouse", "barn", "stable", "bunker", "ruins", "boathouse"}
INDUSTRIAL_TYPES = {"industrial", "warehouse", "factory", "manufacture", "hangar"}
PUBLIC_TYPES = {"school", "university", "college", "kindergarten", "hospital", "public", "civic", "government",
	"office", "mosque", "church", "chapel", "religious", "synagogue", "train_station", "transportation",
	"fire_station", "sports_hall", "stadium", "hotel"}
SHOP_TYPES = {"retail", "commercial", "supermarket"}
SHOP_WEIGHTS = {"shop_bakkal": 0.34, "shop_terzi": 0.24, "shop_emlak": 0.24, "shop_eczane": 0.18}
POI_SHOP_KEYS = ("shop", "amenity", "craft", "office")
# Amenities that do not make a shop front (an apartment with a parking amenity is no shop).
NON_SHOP_AMENITIES = {"parking", "parking_space", "bench", "waste_basket", "recycling", "bicycle_parking",
	"place_of_worship", "school", "kindergarten", "fountain", "drinking_water", "telephone", "post_box",
	"vending_machine", "toilets", "shelter", "clock", "parking_entrance", "motorcycle_parking"}


# --- small helpers ------------------------------------------------------------------

def _num(value):
	if value is None or isinstance(value, bool):
		return None
	try:
		v = float(value)
	except (TypeError, ValueError):
		return None
	return v if math.isfinite(v) else None


def _round_half_up(x: float) -> int:
	return int(math.floor(x + 0.5))


def _cfg(ctx, section, name, default):
	sec = getattr(ctx.config, section, None)
	value = getattr(sec, name, default) if sec is not None else default
	return default if value is None else value


@dataclass
class Settings:
	seed: int = 1
	chunk_size: float = 128.0
	level_h: float = 3.0
	roof_extra: float = 0.6
	foundation: float = FOUNDATION_DEFAULT
	min_height: float = 2.5
	bay: float = 3.0
	default_levels: dict = field(default_factory=lambda: {"default": 4})

	@classmethod
	def from_ctx(cls, ctx) -> "Settings":
		return cls(
			seed=int(getattr(ctx.config, "seed", 1)),
			chunk_size=float(getattr(ctx.config, "chunk_size_m", 128.0)),
			level_h=float(_cfg(ctx, "buildings", "level_height_m", 3.0)),
			roof_extra=float(_cfg(ctx, "buildings", "roof_extra_m", 0.6)),
			foundation=float(_cfg(ctx, "buildings", "foundation_m", FOUNDATION_DEFAULT)),
			min_height=float(_cfg(ctx, "buildings", "min_height_m", 2.5)),
			bay=float(_cfg(ctx, "buildings", "facade_bay_m", 3.0)),
			default_levels=dict(_cfg(ctx, "buildings", "default_levels", {"default": 4})),
		)


def chunk_of(x: float, y: float, size: float) -> tuple[int, int]:
	return (int(math.floor(x / size)), int(math.floor(y / size)))


# --- footprint cleaning -------------------------------------------------------------

def _clean_ring(coords) -> list[tuple[float, float]] | None:
	"""Drops near-duplicate and collinear vertices only. None if < 3 remain."""
	pts = [(float(x), float(y)) for x, y, *_ in coords]
	if len(pts) > 1 and pts[0] == pts[-1]:
		pts = pts[:-1]
	changed = True
	while changed and len(pts) >= 3:
		changed = False
		n = len(pts)
		for i in range(n):
			p, q = pts[i - 1], pts[i]
			if math.dist(p, q) < DUPLICATE_M:
				del pts[i]
				changed = True
				break
		if changed:
			continue
		n = len(pts)
		for i in range(n):
			a, p, b = pts[i - 1], pts[i], pts[(i + 1) % n]
			ab = math.dist(a, b)
			if ab < 1e-9:
				del pts[i]
				changed = True
				break
			cross = (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
			# Off the line by less than COLLINEAR_M and between a and b.
			t = ((p[0] - a[0]) * (b[0] - a[0]) + (p[1] - a[1]) * (b[1] - a[1])) / (ab * ab)
			if abs(cross) / ab < COLLINEAR_M and 0.0 < t < 1.0:
				del pts[i]
				changed = True
				break
	return pts if len(pts) >= 3 else None


def clean_polygon(poly: Polygon) -> Polygon:
	"""Oriented (exterior CCW, holes CW) and lightly cleaned; the raw polygon if
	cleaning would break it or change its area by more than 0.5 %."""
	raw = orient(poly, 1.0)
	ext = _clean_ring(raw.exterior.coords)
	if ext is None:
		return raw
	holes = []
	for ring in raw.interiors:
		h = _clean_ring(ring.coords)
		if h is not None:
			holes.append(h)
		else:
			holes.append([(float(x), float(y)) for x, y, *_ in ring.coords][:-1])
	cleaned = orient(Polygon(ext, holes), 1.0)
	if not cleaned.is_valid or abs(cleaned.area - raw.area) > 0.005 * raw.area:
		return raw
	return cleaned


def _polygons(geometry: dict) -> list[Polygon]:
	geom = shape(geometry)
	if isinstance(geom, Polygon):
		polys = [geom]
	elif isinstance(geom, MultiPolygon):
		polys = list(geom.geoms)
	else:
		return []
	out = []
	for p in polys:
		if p.is_empty or p.area < 1.0:
			continue
		if not p.is_valid:
			p = shapely.make_valid(p)
			if not isinstance(p, Polygon):
				continue
		out.append(clean_polygon(p))
	return out


def _rings(poly: Polygon) -> list[tuple[np.ndarray, bool]]:
	"""(points (N, 2) without the closing point, is_hole); exterior CCW, holes CW,
	so the outside of the solid is always on the right of each edge."""
	out = [(np.asarray(poly.exterior.coords, np.float64)[:-1, :2], False)]
	for ring in poly.interiors:
		out.append((np.asarray(ring.coords, np.float64)[:-1, :2], True))
	return out


def triangulate(poly: Polygon) -> list[tuple[tuple[float, float], ...]]:
	"""Constrained Delaunay triangles of poly (holes respected), counter-clockwise."""
	tris = []
	result = shapely.constrained_delaunay_triangles(poly)
	for t in getattr(result, "geoms", []):
		c = list(t.exterior.coords)[:3]
		(ax, ay), (bx, by), (cx, cy) = c
		area2 = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
		if abs(area2) < 1e-9:
			continue
		if area2 < 0:
			c = [c[0], c[2], c[1]]
		tris.append(tuple((float(x), float(y)) for x, y in c))
	return tris


# --- mesh accumulation --------------------------------------------------------------

class MeshBuilder:
	"""Unshared vertices per face (flat-shaded, per-face UVs)."""

	def __init__(self, with_uv=True):
		self.v: list[tuple[float, float, float]] = []
		self.uv: list[tuple[float, float]] = []
		self.f: list[tuple[int, int, int]] = []
		self.m: list[int] = []
		self.with_uv = with_uv

	def poly(self, pts, uvs=None, mat=0):
		"""A convex polygon (fan), points counter-clockwise seen from outside."""
		base = len(self.v)
		self.v.extend(tuple(float(c) for c in p) for p in pts)
		if self.with_uv:
			self.uv.extend(uvs if uvs is not None else [(0.0, 0.0)] * len(pts))
		for i in range(1, len(pts) - 1):
			self.f.append((base, base + i, base + i + 1))
			self.m.append(mat)

	def quad_uv(self, p0, p1, p2, p3, rect, fu=(0.0, 1.0), fv=(0.0, 1.0), mat=0):
		"""p0 bottom-left, p1 bottom-right, p2 top-right, p3 top-left (seen from the
		front); rect a UV rect (u0, v0, u1, v1); fu/fv the part of it to use."""
		u0, v0, u1, v1 = rect
		ua = u0 + (u1 - u0) * fu[0]
		ub = u0 + (u1 - u0) * fu[1]
		va = v0 + (v1 - v0) * fv[0]
		vb = v0 + (v1 - v0) * fv[1]
		self.poly((p0, p1, p2, p3), [(ua, va), (ub, va), (ub, vb), (ua, vb)], mat)

	def box(self, lo, hi, rect, mat=0, bottom=False):
		(x0, y0, z0), (x1, y1, z1) = lo, hi
		sides = [
			((x0, y0, z0), (x1, y0, z0), (x1, y0, z1), (x0, y0, z1)),
			((x1, y0, z0), (x1, y1, z0), (x1, y1, z1), (x1, y0, z1)),
			((x1, y1, z0), (x0, y1, z0), (x0, y1, z1), (x1, y1, z1)),
			((x0, y1, z0), (x0, y0, z0), (x0, y0, z1), (x0, y1, z1)),
			((x0, y0, z1), (x1, y0, z1), (x1, y1, z1), (x0, y1, z1)),
		]
		if bottom:
			sides.append(((x0, y1, z0), (x1, y1, z0), (x1, y0, z0), (x0, y0, z0)))
		for s in sides:
			if self.with_uv:
				self.quad_uv(*s, rect, mat=mat)
			else:
				self.poly(s)

	def __len__(self):
		return len(self.f)

	def part(self, object_name, materials, feature_ids, chunk_key) -> MeshPart:
		v = np.asarray(self.v, np.float64).reshape(-1, 3)
		f = np.asarray(self.f, np.int32).reshape(-1, 3)
		if not self.with_uv:
			return MeshPart(object_name, v, f, None, [], None, list(feature_ids), chunk_key)
		uv = np.asarray(self.uv, np.float64).reshape(-1, 2)
		m = np.asarray(self.m, np.int16)
		return MeshPart(object_name, v, f, uv, list(materials), m, list(feature_ids), chunk_key)


# --- context: roads, POIs, neighbours -----------------------------------------------

@dataclass
class Edge:
	poly_i: int
	ring_i: int
	a: np.ndarray
	b: np.ndarray
	length: float
	normal: np.ndarray
	hole: bool
	road_dist: float = math.inf
	main_road_dist: float = math.inf
	party: bool = False
	bays: int = 1
	reflex_a: bool = False     # the corner at a / b is concave seen from outside
	reflex_b: bool = False
	blocked: bool = False      # another building within BALCONY_DEPTH + 0.6 m in front


class Surroundings:
	"""Spatial lookups shared by all buildings: roads, shop POIs, other footprints."""

	def __init__(self, ctx, footprints: dict[str, list[Polygon]]):
		roads, self.road_width, self.road_main = [], [], []
		for f in sorted(ctx.features_of("road", "path"), key=lambda f: f["id"]):
			props = f.get("props") or {}
			hw = str(props.get("highway") or "")
			if f["kind"] == "path" and hw not in ("pedestrian", "living_street"):
				continue
			try:
				geom = shape(f["geometry"])
			except Exception:  # noqa: BLE001 - malformed geometry: skip, the data stage counts it
				continue
			if geom.is_empty or geom.geom_type not in ("LineString", "MultiLineString", "Polygon", "MultiPolygon"):
				continue
			if geom.geom_type in ("Polygon", "MultiPolygon"):
				geom = geom.boundary
			roads.append(geom)
			self.road_width.append(_num(props.get("width")) or 6.0)
			self.road_main.append(hw in MAIN_ROADS)
		self.roads = roads
		self.road_tree = STRtree(roads) if roads else None
		pois = []
		for f in sorted(ctx.features_of("poi"), key=lambda f: f["id"]):
			if _is_shop_like((f.get("props") or {}), (f.get("provenance") or {}).get("tags") or {}):
				try:
					pois.append(shape(f["geometry"]))
				except Exception:  # noqa: BLE001
					continue
		self.poi_tree = STRtree(pois) if pois else None
		self.footprint_ids, polys = [], []
		for fid in sorted(footprints):
			for p in footprints[fid]:
				self.footprint_ids.append(fid)
				polys.append(p)
		self.footprints = polys
		self.footprint_tree = STRtree(polys) if polys else None

	def road_distance(self, point: np.ndarray, normal: np.ndarray, reach=40.0) -> tuple[float, float]:
		"""Distance from point to the edge of the nearest road in front of it (within
		60 degrees of normal), and the same for main roads only."""
		if self.road_tree is None:
			return math.inf, math.inf
		pt = Point(float(point[0]), float(point[1]))
		best, best_main = math.inf, math.inf
		for i in sorted(int(i) for i in self.road_tree.query(pt, predicate="dwithin", distance=reach)):
			road = self.roads[i]
			q = road.interpolate(road.project(pt))
			d = np.array([q.x - point[0], q.y - point[1]])
			dist = float(np.hypot(*d))
			if dist < 1e-6:
				continue
			if float(np.dot(d / dist, normal)) < 0.5:
				continue
			edge_dist = max(0.0, dist - self.road_width[i] * 0.5)
			best = min(best, edge_dist)
			if self.road_main[i]:
				best_main = min(best_main, edge_dist)
		return best, best_main

	def set_plans(self, plans: dict, walkable=None):
		"""Vertical extent of every solid footprint (canopies are open: None) and the
		walkable ground surfaces (for balcony clearance)."""
		self.z_span = []
		for fid in self.footprint_ids:
			pl = plans.get(fid)
			self.z_span.append(None if pl is None or pl.style == "canopy" else (pl.z_bottom, pl.z_top))
		self.walkable = walkable
		if walkable is not None and not walkable.is_empty:
			shapely.prepare(walkable)

	def covers(self, a: np.ndarray, c: np.ndarray, normal: np.ndarray, fid: str) -> list | None:
		"""For the wall segment a-c: per sample point the (bottom, top) spans of the other
		solid buildings that hide it (see PARTY_GAP_M); None if some point is not hidden."""
		if self.footprint_tree is None or not getattr(self, "z_span", None):
			return None
		out = []
		for t in PARTY_SAMPLES:
			p = a + (c - a) * t
			far = Point(float(p[0] + normal[0] * PARTY_GAP_M), float(p[1] + normal[1] * PARTY_GAP_M))
			near = Point(float(p[0] + normal[0] * PARTY_TOUCH_M), float(p[1] + normal[1] * PARTY_TOUCH_M))
			spans = []
			for i in sorted(int(i) for i in self.footprint_tree.query(far, predicate="dwithin", distance=0.02)):
				other = self.footprint_ids[i]
				if other == fid or self.z_span[i] is None:
					continue
				if other < fid or self.footprints[i].distance(near) <= 0.02:
					spans.append(self.z_span[i])
			if not spans:
				return None
			out.append(spans)
		return out

	def near_other(self, e: "Edge", fid: str) -> bool:
		"""Another solid footprint lies within PARTY_GAP_M in front of edge e."""
		if self.footprint_tree is None or not getattr(self, "z_span", None):
			return False
		off = e.normal * PARTY_GAP_M
		probe = Polygon([tuple(e.a), tuple(e.b), tuple(e.b + off), tuple(e.a + off)])
		return any(self.footprint_ids[int(i)] != fid and self.z_span[int(i)] is not None
			for i in self.footprint_tree.query(probe, predicate="intersects"))

	def balcony_blocked(self, box_poly: Polygon, fid: str) -> bool:
		"""The balcony box would intersect another building's footprint."""
		if self.footprint_tree is None:
			return False
		for i in self.footprint_tree.query(box_poly, predicate="intersects"):
			i = int(i)
			if self.footprint_ids[i] != fid and self.footprints[i].intersection(box_poly).area > 0.01:
				return True
		return False

	def has_shop_poi(self, polys: list[Polygon]) -> bool:
		if self.poi_tree is None:
			return False
		for p in polys:
			if len(self.poi_tree.query(p.buffer(1.0), predicate="intersects")):
				return True
		return False

	def in_other_building(self, point: np.ndarray, fid: str) -> bool:
		if self.footprint_tree is None:
			return False
		pt = Point(float(point[0]), float(point[1]))
		for i in self.footprint_tree.query(pt, predicate="within"):
			if self.footprint_ids[int(i)] != fid:
				return True
		return False


def _is_shop_like(props: dict, tags: dict) -> bool:
	for key in POI_SHOP_KEYS:
		value = props.get(key, tags.get(key))
		if not value or value == "no":
			continue
		if key == "amenity" and value in NON_SHOP_AMENITIES:
			continue
		return True
	return False


# --- building description -----------------------------------------------------------

@dataclass
class Plan:
	fid: str
	btype: str
	style: str                 # apartment | public | plain | industrial | unfinished | canopy
	colour: str
	z_bottom: float            # lowest point of the walls
	z_base: float              # bottom of the facade (ground floor, or min_height)
	z_top: float
	levels: int
	level_h: float
	band: float                # parapet band above the last storey
	has_ground_floor: bool
	height: float
	height_source: str
	estimated: list
	shop: bool = False


def _style(btype: str, tags: dict) -> str:
	if btype in CANOPY_TYPES:
		return "canopy"
	if btype in UNFINISHED_TYPES:
		return "unfinished"
	if btype in PLAIN_TYPES:
		return "plain"
	if btype in INDUSTRIAL_TYPES:
		return "industrial"
	if btype in PUBLIC_TYPES or tags.get("amenity") in ("school", "place_of_worship", "hospital"):
		return "public"
	return "apartment"


def level_layout(span: float, levels_prop, lh: float, roof_extra: float) -> tuple[int, float, float]:
	"""(levels, storey height, parapet band) for a facade span metres tall.

	Levels are props.levels when given, else round(span / lh), at least 1. When the
	rest above levels * lh is a sensible parapet band (BAND_MIN..BAND_MAX) storeys keep
	lh; otherwise they stretch evenly so a band of roof_extra (clamped) is left: the
	level count is never changed to make the numbers fit."""
	if levels_prop is not None and levels_prop >= 1:
		levels = max(1, _round_half_up(levels_prop))
	else:
		levels = max(1, _round_half_up(span / lh))
	band = span - levels * lh
	if BAND_MIN <= band <= BAND_MAX:
		return levels, lh, band
	band = min(max(roof_extra, BAND_MIN), 1.0, span * 0.3)
	return levels, (span - band) / levels, band


def _ground_heights(ctx, feature, polys: list[Polygon]) -> tuple[float, float]:
	"""(lowest, mean) ground: the processed DEM stats and the drawn terrain under the
	outline (sampled every 2 m), so walls never end above the visible ground."""
	g = feature.get("ground") or {}
	gmin, gmean = _num(g.get("min")), _num(g.get("mean"))
	if ctx.terrain is not None:
		xs, ys = [], []
		for p in polys:
			ring = p.exterior
			n = max(4, int(math.ceil(ring.length / 2.0)))
			for d in np.linspace(0.0, ring.length, n, endpoint=False):
				q = ring.interpolate(float(d))
				xs.append(q.x)
				ys.append(q.y)
		hs = np.asarray(ctx.terrain.height_at(np.asarray(xs), np.asarray(ys)), np.float64)
		hs = hs[np.isfinite(hs)]
		if len(hs):
			gmin = float(hs.min()) if gmin is None else min(gmin, float(hs.min()))
			if gmean is None:
				gmean = float(hs.mean())
	if gmean is None:
		gmean = 0.0
	if gmin is None:
		gmin = gmean
	return gmin, gmean


def make_plan(ctx, s: Settings, feature, polys: list[Polygon]) -> Plan:
	props = feature.get("props") or {}
	tags = (feature.get("provenance") or {}).get("tags") or {}
	btype = str(props.get("building") or tags.get("building") or "yes")
	style = _style(btype, tags)
	height = _num(props.get("height"))
	levels_prop = _num(props.get("levels"))
	min_h = max(0.0, _num(props.get("min_height")) or 0.0)
	estimated = list(feature.get("estimated") or [])
	source = str(props.get("height_source") or "")
	if height is None:
		# The data stage always sets one; this is only a guard (marked estimated).
		lv = levels_prop or s.default_levels.get(btype, s.default_levels.get("default", 4))
		height = lv * s.level_h
		source = source or "estimated:global_default"
		if "height" not in estimated:
			estimated.append("height")
	height = max(height, min_h + 0.5, s.min_height if min_h == 0 else 0.0)
	gmin, gmean = _ground_heights(ctx, feature, polys)
	z_top = gmean + height
	if min_h > 0:
		z_base = gmean + min_h
		z_bottom = z_base
		levels_prop = None  # building:levels counts from the ground, this part starts higher
	else:
		z_base = gmean
		z_bottom = gmin - s.foundation
	span = z_top - z_base
	if style == "canopy":
		levels, level_h, band = 1, span, 0.0
	else:
		levels, level_h, band = level_layout(span, levels_prop, s.level_h, s.roof_extra)
	rng = np.random.default_rng(stable_seed(s.seed, feature["id"], "colour"))
	if style in ("public", "industrial"):
		colour = ("cream", "greywhite")[int(rng.integers(0, 2))]
	else:
		colour = COLOUR_NAMES[int(rng.choice(len(COLOUR_NAMES), p=(0.3, 0.27, 0.25, 0.18)))]
	return Plan(feature["id"], btype, style, colour, z_bottom, z_base, z_top, levels, level_h, band,
		min_h == 0, height, source, estimated)


# --- facade layout ------------------------------------------------------------------

def _edges(polys: list[Polygon], s: Settings) -> list[Edge]:
	edges = []
	for pi, poly in enumerate(polys):
		for ri, (pts, hole) in enumerate(_rings(poly)):
			n = len(pts)
			for k in range(n):
				a, b = pts[k], pts[(k + 1) % n]
				d = b - a
				length = float(np.hypot(*d))
				if length < 1e-6:
					continue
				normal = np.array([d[1], -d[0]]) / length
				bays = max(1, _round_half_up(length / s.bay))
				prev, nxt = pts[k - 1], pts[(k + 2) % n]
				reflex_a = _cross(a - prev, d) < -1e-9
				reflex_b = _cross(d, nxt - b) < -1e-9
				edges.append(Edge(pi, ri, a, b, length, normal, hole, bays=bays, reflex_a=reflex_a,
					reflex_b=reflex_b))
	return edges


def _cross(u, v) -> float:
	return float(u[0] * v[1] - u[1] * v[0])


def _analyse_edges(plan: Plan, edges: list[Edge], env: Surroundings):
	for e in edges:
		if e.hole:
			continue
		samples = [0.5] if e.length < 6.0 else [0.25, 0.5, 0.75]
		party = 0
		for t in samples:
			p = e.a + (e.b - e.a) * t
			if env.in_other_building(p + e.normal * 0.6, plan.fid):
				party += 1
			if env.in_other_building(p + e.normal * (BALCONY_DEPTH + 0.6), plan.fid):
				e.blocked = True
			d, dm = env.road_distance(p + e.normal * 0.05, e.normal)
			e.road_dist = min(e.road_dist, d)
			e.main_road_dist = min(e.main_road_dist, dm)
		e.party = party * 2 > len(samples)
		if e.party:
			e.road_dist = e.main_road_dist = math.inf


def _pick(rng, options, weights):
	w = np.asarray(weights, np.float64)
	return options[int(rng.choice(len(options), p=w / w.sum()))]


def facade_modules(plan: Plan, edges: list[Edge], s: Settings, tags: dict):
	"""modules[edge][level][bay] -> atlas module name (all deterministic)."""
	rng = np.random.default_rng(stable_seed(s.seed, plan.fid, "facade"))
	colour = plan.colour
	outer = [i for i, e in enumerate(edges) if not e.hole and not e.party and e.length >= 2.0]
	street = {i for i in outer if edges[i].road_dist <= 12.0}
	near = {i for i in outer if edges[i].road_dist <= 25.0}
	main = any(edges[i].main_road_dist <= 15.0 for i in outer)
	shop = plan.style == "apartment" and plan.has_ground_floor and (
		plan.btype in SHOP_TYPES or _is_shop_like({}, tags) or main)
	plan.shop = shop
	# Entrance: middle of the wall nearest a road (else the longest free wall).
	entrance = None
	if plan.has_ground_floor and plan.style in ("apartment", "public"):
		cands = outer or [i for i, e in enumerate(edges) if not e.hole]
		if cands:
			ei = min(cands, key=lambda i: (edges[i].road_dist, -edges[i].length, i))
			n = edges[ei].bays
			bay = n // 2
			if shop and n >= 3:
				bay = (0, n - 1)[int(rng.integers(0, 2))]
			entrance = (ei, bay)
	balcony_share = float(rng.choice([0.0, 0.34, 0.5, 0.67, 1.0], p=[0.15, 0.25, 0.25, 0.2, 0.15]))
	win_w = rng.dirichlet((4.0, 3.0, 2.0)) if plan.style == "apartment" else np.array([0.6, 0.1, 0.3])
	last_shop = None
	pharmacy = False
	out = []
	for ei, e in enumerate(edges):
		short = e.length < SHORT_EDGE_M
		cols = []
		for b in range(e.bays):
			if plan.style == "unfinished":
				kind = "unfinished"
			elif plan.style in ("plain", "industrial"):
				kind = "plain"
			elif e.party or short:
				kind = "wall"
			elif entrance == (ei, b):
				kind = "stair"
			elif plan.style == "apartment" and ei in near and not e.blocked and e.length / e.bays >= 2.2 \
					and not (b == 0 and e.reflex_a) and not (b == e.bays - 1 and e.reflex_b) \
					and rng.random() < balcony_share:
				kind = "balcony"
			elif not e.hole and ei not in near and rng.random() < 0.22:
				kind = "small"
			elif rng.random() < 0.06:
				kind = "wall"
			else:
				kind = "window"
			cols.append(kind)
		levels = []
		for lv in range(plan.levels):
			row = []
			for b, kind in enumerate(cols):
				ground = lv == 0 and plan.has_ground_floor
				if kind == "unfinished":
					name = "unfinished"
				elif ground:
					if entrance == (ei, b):
						name = colour + "/entrance"
					elif kind == "plain":
						garage = plan.btype in ("garage", "garages") or plan.style == "industrial"
						name = "garage" if garage and (ei in street or ei in near) else colour + "/ground_wall"
					elif kind == "wall" or kind == "small":
						name = colour + "/ground_wall"
					elif shop and ei in street:
						# No two equal signs side by side, one pharmacy per building at most.
						choices = [sh for sh in SHOPS if sh != last_shop and not (sh == "shop_eczane" and pharmacy)]
						weights = [SHOP_WEIGHTS[sh] for sh in choices]
						name = _pick(rng, choices, weights)
						pharmacy = pharmacy or name == "shop_eczane"
						last_shop = name
					else:
						name = colour + ("/ground_window" if rng.random() < 0.85 else "/ground_wall")
				elif kind == "plain":
					name = colour + ("/window_bronze" if plan.style == "industrial" and rng.random() < 0.5
						else "/wall")
				elif kind == "stair":
					name = colour + "/stair"
				elif kind == "small":
					name = colour + "/small_window"
				elif kind == "wall":
					name = colour + "/wall"
				elif kind == "balcony":
					name = colour + ("/balcony_glazed" if rng.random() < 0.3 else "/balcony")
				else:
					name = colour + _pick(rng, ["/window_net", "/window_shutter", "/window_bronze"], win_w)
				row.append(name)
			levels.append(row)
		out.append(levels)
	return out


# --- geometry -----------------------------------------------------------------------

def _wall_quad(mb: MeshBuilder, a, b, z0, z1, rect, fu=(0.0, 1.0), fv=(0.0, 1.0)):
	mb.quad_uv((a[0], a[1], z0), (b[0], b[1], z0), (b[0], b[1], z1), (a[0], a[1], z1), rect, fu, fv, 0)


def _bay_points(e: Edge):
	ts = np.linspace(0.0, 1.0, e.bays + 1)
	return [e.a + (e.b - e.a) * t for t in ts]


def _module_frac(z_span: float, module_h: float = 3.0) -> float:
	return min(1.0, max(0.0, z_span / module_h))


def _basement_rows(plan: Plan, e: Edge, b: int, ground_fn, s: Settings) -> int:
	"""Exposed basement storeys under bay b: on a slope the drawn ground can fall well
	below the ground floor (z_base = ground.mean); Izmir blocks show a basement storey
	with grilled windows there, not a bare stone wall. One row per level_h of drop
	(rounded, from BASEMENT_MIN_DROP_M), the rest stays stone plinth."""
	if ground_fn is None or not plan.has_ground_floor or plan.style not in ("apartment", "public"):
		return 0
	pts = _bay_points(e)
	a, c = pts[b], pts[b + 1]
	xs = np.array([a[0], (a[0] + c[0]) / 2, c[0]]) + e.normal[0] * 0.3
	ys = np.array([a[1], (a[1] + c[1]) / 2, c[1]]) + e.normal[1] * 0.3
	hs = np.asarray(ground_fn(xs, ys), np.float64)
	if not np.isfinite(hs).all():
		return 0
	drop = plan.z_base - float(hs.max())
	if drop < BASEMENT_MIN_DROP_M:
		return 0
	return max(1, min(_round_half_up(drop / plan.level_h), int((plan.z_base - plan.z_bottom) // plan.level_h)))


def _hidden(spans, z0: float, z1: float) -> bool:
	"""Every sample point has a neighbour whose walls span [z0, z1]."""
	if spans is None:
		return False
	return all(any(lo <= z0 + 1e-3 and hi >= z1 - 1e-3 for lo, hi in pt) for pt in spans)


def _balcony_ok(plan: Plan, a, c, normal, z0: float, env, own, ground_fn, counts: dict) -> bool:
	"""A balcony box fits: it hits no other building (nor its own footprint) and hangs at
	least BALCONY_MIN_CLEARANCE_M above any road/sidewalk/path it reaches over."""
	d = c - a
	width = float(np.hypot(*d))
	if width < 1e-6:
		return False
	t = d / width
	inset = min(BALCONY_INSET, width * 0.1)
	p0, p1 = a + t * inset, c - t * inset
	q0, q1 = p0 + normal * BALCONY_DEPTH, p1 + normal * BALCONY_DEPTH
	box_poly = Polygon([tuple(p0), tuple(p1), tuple(q1), tuple(q0)])
	if not box_poly.is_valid or box_poly.area < 1e-6:
		return False
	if own is not None and own.intersection(box_poly.buffer(-0.02)).area > 0.01:
		counts["balconies_dropped_blocked"] += 1
		return False
	if env is not None and env.balcony_blocked(box_poly, plan.fid):
		counts["balconies_dropped_blocked"] += 1
		return False
	walk = getattr(env, "walkable", None) if env is not None else None
	if walk is not None and not walk.is_empty and ground_fn is not None and walk.intersects(box_poly):
		pts = np.array([p0, p1, q1, q0, (p0 + q1) / 2])
		hs = np.asarray(ground_fn(pts[:, 0], pts[:, 1]), np.float64)
		hs = hs[np.isfinite(hs)]
		if len(hs) and z0 - float(hs.max()) < BALCONY_MIN_CLEARANCE_M:
			counts["balconies_dropped_low"] += 1
			return False
	return True


def build_walls(mb: MeshBuilder, plan: Plan, edges: list[Edge], modules, s: Settings, ground_fn=None,
		rng=None, env=None, polys=None, counts: dict | None = None) -> int:
	"""All facade quads. Returns the number of exposed basement bays drawn. With `env`
	(plans set): wall quads hidden by a neighbour are left out and balcony boxes that
	would hit a building or hang low over a road become plain windows (`counts`)."""
	counts = counts if counts is not None else {}
	for k in ("party_wall_quads_removed", "balconies", "balconies_dropped_blocked", "balconies_dropped_low"):
		counts.setdefault(k, 0)
	own = None
	if polys:
		own = polys[0] if len(polys) == 1 else shapely.union_all(polys)
	wall_rect = module_uv_rect(plan.colour + "/wall")
	plinth_rect = module_uv_rect("plinth")
	band_rect = module_uv_rect("unfinished") if plan.style == "unfinished" else wall_rect
	coping_rect = module_uv_rect("trim/coping")
	rng = rng or np.random.default_rng(stable_seed(s.seed, plan.fid, "basement"))
	basements = 0
	for ei, e in enumerate(edges):
		pts = _bay_points(e)
		near = env is not None and env.near_other(e, plan.fid)
		edge_spans = env.covers(e.a, e.b, e.normal, plan.fid) if near else None

		def quad(a, c, z0, z1, rect, fv=(0.0, 1.0), spans=None):
			if _hidden(spans, z0, z1):
				counts["party_wall_quads_removed"] += 1
				return
			_wall_quad(mb, a, c, z0, z1, rect, fv=fv)

		for b in range(e.bays):
			a, c = pts[b], pts[b + 1]
			spans = (edge_spans if e.bays == 1 else env.covers(a, c, e.normal, plan.fid)) if near else None
			rows = _basement_rows(plan, e, b, ground_fn, s)
			z_floor = plan.z_base - rows * plan.level_h
			# Foundation: stone, one quad per 3 m, up to the lowest storey.
			z = plan.z_bottom
			while plan.has_ground_floor and z < z_floor - 1e-3:
				z1 = min(z_floor, z + 3.0)
				quad(a, c, z, z1, plinth_rect, fv=(0.0, _module_frac(z1 - z)), spans=spans)
				z = z1
			plain = e.party or e.length < SHORT_EDGE_M
			for r in range(rows):
				z0 = z_floor + r * plan.level_h
				kind = "/ground_wall" if plain or rng.random() < 0.3 else "/ground_window"
				quad(a, c, z0, z0 + plan.level_h, module_uv_rect(plan.colour + kind), spans=spans)
			basements += rows
			for lv in range(plan.levels):
				z0 = plan.z_base + lv * plan.level_h
				name = modules[ei][lv][b]
				balcony = name.endswith("/balcony") or name.endswith("/balcony_glazed")
				if balcony and env is not None and not _balcony_ok(plan, a, c, e.normal, z0, env, own, ground_fn, counts):
					name, balcony = plan.colour + "/window_shutter", False
				quad(a, c, z0, z0 + plan.level_h, module_uv_rect(name), spans=spans)
				if balcony:
					counts["balconies"] += 1
					_balcony_box(mb, a, c, e.normal, z0, plan.level_h, name, wall_rect)
			z0 = plan.z_base + plan.levels * plan.level_h
			z1 = plan.z_top - COPING_H
			if z1 > z0 + 1e-3:
				# The parapet band: the bottom of the plain wall module (its slab band = the roof slab).
				quad(a, c, z0, z1, band_rect, fv=(0.0, _module_frac(z1 - z0)), spans=spans)
		if plan.z_top - COPING_H > plan.z_base:
			quad(e.a, e.b, plan.z_top - COPING_H, plan.z_top, coping_rect, spans=edge_spans)
	return basements


def _balcony_box(mb: MeshBuilder, a, c, normal, z0, level_h, name, wall_rect):
	"""The balcony in front of a balcony bay: a box BALCONY_DEPTH deep whose front
	is the module's painted parapet (open balcony) or the whole module (glazed-in
	balcony, full storey height). Sides plaster, top coping, bottom slab."""
	glazed = name.endswith("_glazed")
	rect = module_uv_rect(name)
	d = c - a
	width = float(np.hypot(*d))
	t = d / width
	inset = min(BALCONY_INSET, width * 0.1)
	p0 = a + t * inset
	p1 = c - t * inset
	q0 = p0 + normal * BALCONY_DEPTH
	q1 = p1 + normal * BALCONY_DEPTH
	frac = 1.0 if glazed else BALCONY_PARAPET_PX / 32.0
	z1 = z0 + level_h * frac
	fu = (inset / width, 1.0 - inset / width)
	mb.quad_uv((q0[0], q0[1], z0), (q1[0], q1[1], z0), (q1[0], q1[1], z1), (q0[0], q0[1], z1), rect, fu, (0.0, frac))
	side_v = (0.0, _module_frac(z1 - z0))
	side_u = (0.0, BALCONY_DEPTH / 3.0)
	mb.quad_uv((p0[0], p0[1], z0), (q0[0], q0[1], z0), (q0[0], q0[1], z1), (p0[0], p0[1], z1), wall_rect, side_u, side_v)
	mb.quad_uv((q1[0], q1[1], z0), (p1[0], p1[1], z0), (p1[0], p1[1], z1), (q1[0], q1[1], z1), wall_rect, side_u, side_v)
	top = module_uv_rect("trim/coping")
	mb.quad_uv((q0[0], q0[1], z1), (q1[0], q1[1], z1), (p1[0], p1[1], z1), (p0[0], p0[1], z1), top)
	under = module_uv_rect("trim/canopy")
	mb.quad_uv((p0[0], p0[1], z0), (p1[0], p1[1], z0), (q1[0], q1[1], z0), (q0[0], q0[1], z0), under)


def _inset(poly: Polygon, t: float):
	try:
		inner = poly.buffer(-t, join_style="mitre", mitre_limit=2.0)
	except Exception:  # noqa: BLE001
		return None
	if inner.is_empty or inner.area < 4.0:
		return None
	parts = [inner] if isinstance(inner, Polygon) else [g for g in getattr(inner, "geoms", []) if isinstance(g, Polygon)]
	parts = [orient(p, 1.0) for p in parts if p.area >= 1.0]
	return parts or None


def _flat(mb: MeshBuilder, poly: Polygon, z: float, rect, mat: int, down=False, planar=False):
	for tri in triangulate(poly):
		if down:
			tri = (tri[0], tri[2], tri[1])
		pts = [(x, y, z) for x, y in tri]
		if not mb.with_uv:
			uvs = None
		elif planar:
			uvs = [(x, y) for x, y in tri]  # retro_world ignores UVs; metres keep them sane
		else:
			u0, v0, u1, v1 = rect
			uvs = [(u0 + (u1 - u0) * f, v0 + (v1 - v0) * g) for f, g in ((0.2, 0.3), (0.8, 0.3), (0.5, 0.7))]
		mb.poly(pts, uvs, mat)


def build_roof(mb: MeshBuilder, plan: Plan, polys: list[Polygon], rng, decorations: list):
	"""Flat roof with a parapet (cap + inner faces) where the footprint allows one."""
	coping_rect = module_uv_rect("trim/coping")
	inner_rect = module_uv_rect(plan.colour + "/wall")
	parapet = plan.style not in ("unfinished",) and plan.band >= BAND_MIN - 1e-6
	z_roof = plan.z_top - plan.band + min(0.15, plan.band * 0.3) if parapet else plan.z_top
	roof_area = 0.0
	for poly in polys:
		inner = _inset(poly, PARAPET_T) if parapet else None
		if inner is None:
			_flat(mb, poly, plan.z_top, None, 1, planar=True)
			roof_area += poly.area
			continue
		union = shapely.union_all(inner)
		cap = poly.difference(union)
		for piece in getattr(cap, "geoms", [cap]):
			if isinstance(piece, Polygon) and not piece.is_empty:
				_flat(mb, orient(piece, 1.0), plan.z_top, coping_rect, 0)
		for ip in inner:
			_flat(mb, ip, z_roof, None, 1, planar=True)
			roof_area += ip.area
			for pts, _hole in _rings(ip):
				n = len(pts)
				for k in range(n):
					a, b = pts[k], pts[(k + 1) % n]
					# Faces the roof: the inside of the inset ring.
					mb.quad_uv((b[0], b[1], z_roof), (a[0], a[1], z_roof), (a[0], a[1], plan.z_top),
						(b[0], b[1], plan.z_top), inner_rect, fv=(0.35, 0.35 + _module_frac(plan.z_top - z_roof)), mat=0)
			if plan.style == "apartment":
				_solar_heaters(mb, ip, z_roof, rng, decorations)


def _solar_heaters(mb: MeshBuilder, roof: Polygon, z: float, rng, decorations: list):
	"""1-3 flat-plate solar water heaters (collector tilted south, tank on top), the
	rooftop clutter of every Izmir block. Placed where they fit, never over an edge."""
	if roof.area < 60.0:
		return
	room = roof.buffer(-1.4)
	if room.is_empty:
		return
	want = 1 + int(rng.integers(0, 3)) if roof.area > 150 else 1
	minx, miny, maxx, maxy = room.bounds
	placed = []
	glass = module_uv_rect("trim/solar")
	metal = module_uv_rect("trim/metal")
	tank = module_uv_rect("trim/tank")
	for _ in range(want * 8):
		if len(placed) >= want:
			break
		x = float(rng.uniform(minx, maxx))
		y = float(rng.uniform(miny, maxy))
		if not room.contains(Point(x, y)) or any(math.dist((x, y), p) < 2.6 for p in placed):
			continue
		placed.append((x, y))
		w, depth, rise = 1.0, 1.4, 1.0   # collector 1 x 1.7 m, tilted ~35 degrees, facing south (-y)
		y0, y1 = y - depth * 0.5, y + depth * 0.5
		for xa, xb in ((x - w, x), (x, x + w)):
			mb.quad_uv((xa, y0, z + 0.25), (xb, y0, z + 0.25), (xb, y1, z + 0.25 + rise), (xa, y1, z + 0.25 + rise),
				glass, mat=0)
		# Back and sides of the frame.
		mb.quad_uv((x + w, y1, z), (x - w, y1, z), (x - w, y1, z + 0.25 + rise), (x + w, y1, z + 0.25 + rise),
			metal, mat=0)
		mb.poly([(x - w, y1, z), (x - w, y0, z), (x - w, y0, z + 0.25), (x - w, y1, z + 0.25 + rise)],
			[(metal[0], metal[1]), (metal[2], metal[1]), (metal[2], metal[3]), (metal[0], metal[3])], 0)
		mb.poly([(x + w, y0, z), (x + w, y1, z), (x + w, y1, z + 0.25 + rise), (x + w, y0, z + 0.25)],
			[(metal[0], metal[1]), (metal[2], metal[1]), (metal[2], metal[3]), (metal[0], metal[3])], 0)
		# The tank: a horizontal drum (a box here) along the top edge.
		mb.box((x - w, y1, z + 0.2 + rise), (x + w, y1 + 0.55, z + 0.75 + rise), tank, mat=0)
	decorations.extend(placed)


def build_underside(mb: MeshBuilder, polys: list[Polygon], z: float, rect):
	for poly in polys:
		_flat(mb, poly, z, rect, 0, down=True)


def build_canopy(mb: MeshBuilder, col: MeshBuilder, plan: Plan, polys: list[Polygon]):
	"""building=roof: a 0.2 m slab on thin steel posts at the outline's corners."""
	slab = 0.2
	z1 = plan.z_top
	z0 = z1 - slab
	edge_rect = module_uv_rect("trim/canopy")
	post_rect = module_uv_rect("trim/metal")
	for poly in polys:
		_flat(mb, poly, z1, None, 1, planar=True)
		_flat(mb, poly, z0, edge_rect, 0, down=True)
		_flat(col, poly, z1, None, 0)
		_flat(col, poly, z0, None, 0, down=True)
		for pts, _hole in _rings(poly):
			n = len(pts)
			for k in range(n):
				a, b = pts[k], pts[(k + 1) % n]
				_wall_quad(mb, a, b, z0, z1, edge_rect)
				col.poly([(a[0], a[1], z0), (b[0], b[1], z0), (b[0], b[1], z1), (a[0], a[1], z1)])
		ext = np.asarray(poly.exterior.coords)[:-1, :2]
		step = max(1, len(ext) // 8)
		for k in range(0, len(ext), step):
			p = ext[k]
			inward = np.array(poly.representative_point().coords[0]) - p
			dist = float(np.hypot(*inward))
			if dist < 0.5:
				continue
			c = p + inward / dist * 0.25
			lo = (c[0] - 0.06, c[1] - 0.06, plan.z_bottom)
			hi = (c[0] + 0.06, c[1] + 0.06, z0)
			mb.box(lo, hi, post_rect, mat=0)
			col.box(lo, hi, None)


def build_collision(col: MeshBuilder, plan: Plan, polys: list[Polygon]):
	"""The plain prism: one quad per wall edge, the full footprint as the roof."""
	for poly in polys:
		for pts, _hole in _rings(poly):
			n = len(pts)
			for k in range(n):
				a, b = pts[k], pts[(k + 1) % n]
				col.poly([(a[0], a[1], plan.z_bottom), (b[0], b[1], plan.z_bottom),
					(b[0], b[1], plan.z_top), (a[0], a[1], plan.z_top)])
		_flat(col, poly, plan.z_top, None, 0)
		if not plan.has_ground_floor:
			_flat(col, poly, plan.z_bottom, None, 0, down=True)


# --- entry point --------------------------------------------------------------------

def build_one(ctx, s: Settings, feature, polys: list[Polygon], env: Surroundings | None, plan: Plan | None = None):
	"""(render part, collision part, plan, info) for one building feature."""
	tags = (feature.get("provenance") or {}).get("tags") or {}
	plan = plan or make_plan(ctx, s, feature, polys)
	counts: dict = {}
	rng = np.random.default_rng(stable_seed(s.seed, feature["id"], "roof"))
	mb = MeshBuilder()
	col = MeshBuilder(with_uv=False)
	decorations: list = []
	info_basements = 0
	if plan.style == "canopy":
		build_canopy(mb, col, plan, polys)
	else:
		edges = _edges(polys, s)
		if env is not None:
			_analyse_edges(plan, edges, env)
			shop_poi = env.has_shop_poi(polys)
		else:
			shop_poi = False
		if shop_poi:
			tags = dict(tags)
			tags.setdefault("shop", "yes")
		modules = facade_modules(plan, edges, s, tags)
		ground_fn = ctx.terrain.height_at if ctx.terrain is not None else None
		info_basements = build_walls(mb, plan, edges, modules, s, ground_fn, env=env, polys=polys, counts=counts)
		build_roof(mb, plan, polys, rng, decorations)
		if not plan.has_ground_floor:
			build_underside(mb, polys, plan.z_base, module_uv_rect("trim/canopy"))
		build_collision(col, plan, polys)
	union = polys[0] if len(polys) == 1 else shapely.union_all(polys)
	centroid = union.centroid
	key = chunk_of(centroid.x, centroid.y, s.chunk_size)
	fids = [feature["id"]]
	return (mb.part("Buildings", MATERIALS, fids, key), col.part("BuildingCollision", [], fids, key), plan,
		{"solar_heaters": len(decorations), "basement_bays": info_basements, **counts})


def build(ctx) -> list[MeshPart]:
	s = Settings.from_ctx(ctx)
	features = sorted(ctx.features_of("building"), key=lambda f: f["id"])
	footprints: dict[str, list[Polygon]] = {}
	skipped = []
	for f in features:
		try:
			polys = _polygons(f["geometry"])
		except Exception as exc:  # noqa: BLE001 - one bad footprint must not stop the map
			ctx.warn("building %s: unreadable geometry (%s), skipped" % (f["id"], exc))
			polys = []
		if polys:
			footprints[f["id"]] = polys
		else:
			skipped.append(f["id"])
	env = Surroundings(ctx, footprints)
	plans: dict[str, Plan] = {}
	for f in features:
		if f["id"] in footprints:
			try:
				plans[f["id"]] = make_plan(ctx, s, f, footprints[f["id"]])
			except Exception as exc:  # noqa: BLE001 - reported again (and skipped) by build_one
				log.debug("building %s: no plan (%s)", f["id"], exc)
	gl = getattr(ctx, "ground_layers", None) or {}
	walk = [g for k in ("roads", "sidewalks", "pedestrian", "paths", "plazas")
		for g in [gl.get(k)] if g is not None and not g.is_empty]
	env.set_plans(plans, shapely.union_all(walk) if walk else None)
	parts: list[MeshPart] = []
	stats = {
		"count": 0, "skipped": len(skipped), "render_triangles": 0, "collision_triangles": 0,
		"styles": {}, "shop_buildings": 0, "levels_total": 0, "height_sources": {},
		"estimated": {}, "estimated_height_ids": [], "solar_heaters": 0, "basement_bays": 0, "max_triangles": 0,
		"party_wall_quads_removed": 0, "party_wall_triangles_removed": 0, "balconies": 0, "balconies_dropped_blocked": 0,
		"balconies_dropped_low": 0,
	}
	for f in features:
		polys = footprints.get(f["id"])
		if not polys:
			continue
		try:
			render, collision, plan, info = build_one(ctx, s, f, polys, env, plans.get(f["id"]))
		except Exception as exc:  # noqa: BLE001
			ctx.warn("building %s: %s, skipped" % (f["id"], exc))
			log.warning("building %s failed: %s", f["id"], exc)
			stats["skipped"] += 1
			continue
		parts.extend((render, collision))
		stats["count"] += 1
		stats["render_triangles"] += render.triangle_count()
		stats["max_triangles"] = max(stats["max_triangles"], render.triangle_count())
		stats["collision_triangles"] += collision.triangle_count()
		stats["styles"][plan.style] = stats["styles"].get(plan.style, 0) + 1
		stats["shop_buildings"] += int(plan.shop)
		stats["levels_total"] += plan.levels
		stats["height_sources"][plan.height_source or "unknown"] = \
			stats["height_sources"].get(plan.height_source or "unknown", 0) + 1
		for name in plan.estimated:
			stats["estimated"][name] = stats["estimated"].get(name, 0) + 1
		if "height" in plan.estimated:
			stats["estimated_height_ids"].append(plan.fid)
		stats["solar_heaters"] += info["solar_heaters"]
		stats["basement_bays"] += info["basement_bays"]
		for k in ("party_wall_quads_removed", "balconies", "balconies_dropped_blocked", "balconies_dropped_low"):
			stats[k] += info.get(k, 0)
	stats["party_wall_triangles_removed"] = 2 * stats["party_wall_quads_removed"]
	n = max(1, stats["count"])
	stats["avg_triangles_per_building"] = round(stats["render_triangles"] / n, 1)
	stats["avg_collision_triangles_per_building"] = round(stats["collision_triangles"] / n, 1)
	stats["styles"] = dict(sorted(stats["styles"].items()))
	stats["height_sources"] = dict(sorted(stats["height_sources"].items()))
	stats["estimated"] = dict(sorted(stats["estimated"].items()))
	ctx.stats["buildings"] = stats
	log.info("buildings: %d built (%d skipped), %.0f triangles each on average, %d with shops, "
		"%d with estimated heights; %d hidden party-wall triangles left out, %d balconies dropped (%d blocked, "
		"%d low over a road)", stats["count"], stats["skipped"], stats["avg_triangles_per_building"],
		stats["shop_buildings"], len(stats["estimated_height_ids"]), stats["party_wall_triangles_removed"],
		stats["balconies_dropped_blocked"] + stats["balconies_dropped_low"], stats["balconies_dropped_blocked"],
		stats["balconies_dropped_low"])
	return parts
