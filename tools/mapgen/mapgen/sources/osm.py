"""OpenStreetMap via Overpass: query, fetch with retries + mirror fallback, cache, and
turn raw elements into shapely geometry (ways, multipolygon relations with holes).

Cache layout (DESIGN.md "Stage 1"):
	cache/osm/<map_id>-<sha1(query)[:12]>.json        raw Overpass JSON
	cache/osm/<map_id>-<sha1(query)[:12]>.meta.json   {url, query, retrieved_at, osm_base_timestamp,
	                                                   element_count, sha256, license, attribution}

Data © OpenStreetMap contributors, available under the Open Database Licence (ODbL).
"""

from __future__ import annotations

import hashlib
import json
import math
import time
from pathlib import Path

from .. import common
from ..common import StageError, log

LICENSE = "ODbL-1.0"
LICENSE_URL = "https://www.openstreetmap.org/copyright"
ATTRIBUTION = "© OpenStreetMap contributors"

# Everything the later stages may use. Recursion (>) pulls in all nodes of the
# matched ways and all member ways/nodes of the matched relations, so
# multipolygons are complete even where they leave the bbox.
QUERY_TEMPLATE = """[out:json][timeout:{timeout}][bbox:{s},{w},{n},{e}];
(
  nwr["building"];
  nwr["building:part"];
  way["highway"];
  node["highway"];
  nwr["area:highway"];
  nwr["leisure"];
  nwr["landuse"];
  nwr["natural"];
  nwr["amenity"];
  nwr["shop"];
  nwr["craft"];
  nwr["office"];
  nwr["tourism"];
  nwr["historic"];
  nwr["man_made"];
  nwr["place"="square"];
  nwr["barrier"];
  way["railway"];
  nwr["water"];
  way["waterway"];
);
(._;>;);
out body qt;
"""

DEG_LAT_M = 111320.0


def margin_bbox(bounds: tuple[float, float, float, float], margin_m: float, *, grid: float = 1e-5):
	"""(west, south, east, north) grown by margin_m metres, rounded OUTWARD to `grid` degrees."""
	w, s, e, n = bounds
	mid_lat = (s + n) / 2.0
	dlat = margin_m / DEG_LAT_M
	dlon = margin_m / (DEG_LAT_M * math.cos(math.radians(mid_lat)))
	w, s, e, n = w - dlon, s - dlat, e + dlon, n + dlat
	return (
		math.floor(w / grid) * grid, math.floor(s / grid) * grid,
		math.ceil(e / grid) * grid, math.ceil(n / grid) * grid,
	)


def build_query(bbox_wsen, timeout_s: float) -> str:
	w, s, e, n = bbox_wsen
	return QUERY_TEMPLATE.format(timeout=int(timeout_s), s=f"{s:.5f}", w=f"{w:.5f}", n=f"{n:.5f}", e=f"{e:.5f}")


def download_margin_m(cfg) -> float:
	"""Data is fetched for the area bbox + this: margin_m, or more when the built content reaches further."""
	return max(float(cfg.area.margin_m), float(getattr(cfg.area, "content_margin_m", 0.0)))


def query_for(cfg) -> str:
	area = cfg.area_polygon_lonlat()
	return build_query(margin_bbox(area.bounds, download_margin_m(cfg)), cfg.sources.osm.timeout_s)


def cache_paths(map_id: str, query: str) -> tuple[Path, Path]:
	key = hashlib.sha1(query.encode("utf-8")).hexdigest()[:12]
	base = common.CACHE_DIR / "osm" / f"{map_id}-{key}"
	return base.with_suffix(".json"), base.with_suffix(".meta.json")


def cache_paths_for(cfg) -> tuple[Path, Path]:
	return cache_paths(cfg.map_id, query_for(cfg))


def overpass_fetch(query: str, endpoints: list[str], timeout_s: float, *, attempts_per_endpoint: int = 4):
	"""POST the query; try each endpoint in order, retrying transient failures.

	Returns (response_bytes, parsed_json, endpoint_url).
	"""
	import requests

	errors = []
	headers = {"User-Agent": common.USER_AGENT, "Accept": "application/json"}
	for url in endpoints:
		for attempt in range(attempts_per_endpoint):
			if attempt:
				wait = 20 * attempt
				log.info("overpass: retrying %s in %d s", url, wait)
				time.sleep(wait)
			try:
				log.info("overpass: POST %s (attempt %d)", url, attempt + 1)
				r = requests.post(url, data={"data": query}, headers=headers, timeout=timeout_s + 30)
			except requests.RequestException as e:
				errors.append(f"{url}: {e}")
				continue
			if r.status_code in (429, 502, 503, 504):
				errors.append(f"{url}: HTTP {r.status_code}")
				continue
			if r.status_code != 200:
				errors.append(f"{url}: HTTP {r.status_code}: {r.text[:200]}")
				break  # a 4xx won't get better on this mirror
			try:
				data = r.json()
			except ValueError:
				errors.append(f"{url}: response is not JSON: {r.text[:200]}")
				continue
			remark = data.get("remark") or ""
			if "error" in remark.lower():
				errors.append(f"{url}: {remark[:200]}")
				continue
			return r.content, data, url
	raise StageError("Overpass query failed on every endpoint:\n  " + "\n  ".join(errors))


def fetch_to_cache(json_path: Path, meta_path: Path, query: str, endpoints, timeout_s, *, force: bool, offline: bool) -> dict:
	"""Make sure the cached response for `query` exists; returns its meta dict."""
	if json_path.is_file() and meta_path.is_file() and not force:
		log.info("osm: cached %s", json_path.name)
		return common.read_json(meta_path)
	if offline:
		raise StageError(f"--offline: OSM cache missing: {json_path} (run download without --offline first)")
	content, data, url = overpass_fetch(query, endpoints, timeout_s)
	json_path.parent.mkdir(parents=True, exist_ok=True)
	tmp = json_path.with_name(json_path.name + ".tmp")
	tmp.write_bytes(content)
	tmp.replace(json_path)
	meta = {
		"url": url,
		"query": query,
		"retrieved_at": common.utc_now(),
		"osm_base_timestamp": (data.get("osm3s") or {}).get("timestamp_osm_base"),
		"element_count": len(data.get("elements") or []),
		"sha256": common.file_sha256(json_path),
		"license": LICENSE,
		"license_url": LICENSE_URL,
		"attribution": ATTRIBUTION,
		"generator": data.get("generator"),
	}
	common.write_json(meta_path, meta)
	log.info("osm: %d elements -> %s", meta["element_count"], json_path)
	return meta


def load_cached(json_path: Path, meta_path: Path) -> tuple[dict, dict]:
	if not json_path.is_file() or not meta_path.is_file():
		raise StageError(f"OSM cache missing: {json_path} (run the download stage first)")
	meta = common.read_json(meta_path)
	if common.file_sha256(json_path) != meta.get("sha256"):
		raise StageError(f"OSM cache {json_path} does not match its sha256 in {meta_path.name}; run download --force")
	return json.loads(json_path.read_text(encoding="utf-8")), meta


# ---------------------------------------------------------------- geometry


class OsmData:
	"""Indexed Overpass elements."""

	def __init__(self, data: dict):
		# Optional projected coordinates per node id (set by project()); node_coord()
		# returns them instead of lon/lat when present.
		self.xy: dict[int, tuple[float, float]] | None = None
		self.nodes: dict[int, dict] = {}
		self.ways: dict[int, dict] = {}
		self.relations: dict[int, dict] = {}
		for el in data.get("elements") or []:
			t = el.get("type")
			if t == "node":
				self.nodes[el["id"]] = el
			elif t == "way":
				self.ways[el["id"]] = el
			elif t == "relation":
				self.relations[el["id"]] = el

	def node_lonlat(self, nid: int):
		n = self.nodes.get(nid)
		return None if n is None else (float(n["lon"]), float(n["lat"]))

	def project(self, fn) -> None:
		"""fn(lons ndarray, lats ndarray) -> (xs, ys); caches projected coords for every node."""
		import numpy as np
		ids = sorted(self.nodes)
		lon = np.array([float(self.nodes[i]["lon"]) for i in ids], dtype=np.float64)
		lat = np.array([float(self.nodes[i]["lat"]) for i in ids], dtype=np.float64)
		xs, ys = fn(lon, lat)
		self.xy = {i: (float(x), float(y)) for i, x, y in zip(ids, xs, ys)}

	def node_coord(self, nid: int):
		if self.xy is not None:
			return self.xy.get(nid)
		return self.node_lonlat(nid)

	def way_coords(self, way: dict):
		"""Coordinates (projected if project() was called, else lon/lat) of a way, or None if a node is missing."""
		out = []
		for nid in way.get("nodes") or []:
			p = self.node_coord(nid)
			if p is None:
				return None
			out.append(p)
		return out

	def way_lonlat(self, way: dict):
		"""Coordinates of a way, or None if any node is missing."""
		out = []
		for nid in way.get("nodes") or []:
			p = self.node_lonlat(nid)
			if p is None:
				return None
			out.append(p)
		return out


def join_rings(node_lists: list[list[int]]) -> tuple[list[list[int]], int]:
	"""Join way node-id lists end to end into closed rings.

	Returns (rings, open_count): rings are closed node-id lists (first == last);
	open_count is the number of chains that could not be closed.
	Deterministic: follows the input (member) order.
	"""
	remaining = [list(n) for n in node_lists if len(n) >= 2]
	rings, open_count = [], 0
	while remaining:
		cur = remaining.pop(0)
		while cur[0] != cur[-1]:
			for k, cand in enumerate(remaining):
				if cand[0] == cur[-1]:
					cur = cur + cand[1:]
				elif cand[-1] == cur[-1]:
					cur = cur + cand[::-1][1:]
				elif cand[-1] == cur[0]:
					cur = cand + cur[1:]
				elif cand[0] == cur[0]:
					cur = cand[::-1] + cur[1:]
				else:
					continue
				remaining.pop(k)
				break
			else:
				break
		if cur[0] == cur[-1] and len(cur) >= 4:
			rings.append(cur)
		else:
			open_count += 1
	return rings, open_count


def polygon_from_rings(rings_lonlat: list[list[tuple[float, float]]]):  # any planar coords
	"""Build a (Multi)Polygon from unlabelled rings by nesting depth.

	Even depth (not inside any other ring, or inside an odd number) -> shell,
	odd depth -> hole of the smallest ring that contains it. This ignores OSM
	roles on purpose (they are often wrong) and handles islands in holes.
	Returns a shapely geometry (may be invalid; the caller repairs it).
	"""
	from shapely.geometry import MultiPolygon, Polygon

	polys = [Polygon(r) for r in rings_lonlat if len(r) >= 4]
	polys = [p for p in polys if p.area > 0]
	if not polys:
		return None
	order = sorted(range(len(polys)), key=lambda i: -polys[i].area)
	polys = [polys[i] for i in order]
	reps = [p.representative_point() if p.is_valid else p.exterior.interpolate(0.5, normalized=True) for p in polys]
	parent = [-1] * len(polys)
	depth = [0] * len(polys)
	for i in range(len(polys)):
		for j in range(i - 1, -1, -1):  # larger rings first; the last match is the smallest container
			if j != i and polys[j].area > polys[i].area and Polygon(polys[j].exterior).contains(reps[i]):
				depth[i] += 1
				if parent[i] == -1 or polys[j].area < polys[parent[i]].area:
					parent[i] = j
	shells = {}
	for i in range(len(polys)):
		if depth[i] % 2 == 0:
			shells[i] = []
	for i in range(len(polys)):
		if depth[i] % 2 == 1 and parent[i] in shells:
			shells[parent[i]].append(list(polys[i].exterior.coords))
	out = [Polygon(list(polys[i].exterior.coords), holes) for i, holes in sorted(shells.items())]
	return out[0] if len(out) == 1 else MultiPolygon(out)


def relation_polygon(osm: OsmData, rel: dict):
	"""Assemble a multipolygon/boundary relation. Returns (geometry or None, info dict)."""
	node_lists = []
	missing = 0
	for m in rel.get("members") or []:
		if m.get("type") != "way" or m.get("role", "") not in ("outer", "inner", ""):
			continue
		way = osm.ways.get(m["ref"])
		if way is None or any(n not in osm.nodes for n in way.get("nodes") or []):
			missing += 1
			continue
		node_lists.append(way["nodes"])
	rings, open_count = join_rings(node_lists)
	rings_ll = [[osm.node_coord(n) for n in r] for r in rings]
	geom = polygon_from_rings(rings_ll)
	return geom, {"rings": len(rings), "open_chains": open_count, "missing_members": missing}


def repair_polygonal(geom):
	"""make_valid + keep only polygonal parts. Returns (geometry or None, repaired: bool)."""
	import shapely
	from shapely.geometry import MultiPolygon, Polygon

	if geom is None or geom.is_empty:
		return None, False
	if geom.is_valid:
		return geom, False
	fixed = shapely.make_valid(geom)
	parts = []
	stack = [fixed]
	while stack:
		g = stack.pop()
		if isinstance(g, Polygon):
			if g.area > 0:
				parts.append(g)
		elif isinstance(g, MultiPolygon) or g.geom_type == "GeometryCollection":
			stack.extend(g.geoms)
	if not parts:
		return None, True
	parts.sort(key=lambda p: (p.bounds, p.area))
	out = parts[0] if len(parts) == 1 else shapely.union_all(parts)
	if not out.is_valid:
		out = shapely.make_valid(out)
	if out.is_empty or out.geom_type not in ("Polygon", "MultiPolygon"):
		return None, True
	return out, True


# ---------------------------------------------------------------- area helper


def build_area_geojson(relation_ids: list[int], way_ids: list[int], out_path: Path, *, endpoints=None,
		timeout_s: float = 120, force: bool = False, offline: bool = False) -> dict:
	"""Union of OSM relation/way polygons -> GeoJSON FeatureCollection (WGS84) with provenance.

	If the union has several disjoint parts (e.g. a park across the street from
	the neighbourhood) they are joined by the minimal connection: the gap
	between the two parts is closed morphologically (buffer by half the shortest
	gap + 0.5 m, growing in 0.5 m steps until the parts join, then buffer back) and only the filled pockets that touch both
	parts are added; i.e. the strip (usually a street) along their common
	frontage. Fallback: a corridor along the shortest line. Recorded in the
	properties ("connections").
	"""
	import shapely
	import numpy as np
	from shapely.geometry import LineString, Polygon, mapping
	from pyproj import Transformer

	endpoints = endpoints or ["https://overpass-api.de/api/interpreter", "https://overpass.kumi.systems/api/interpreter"]
	parts = [f"rel({r});" for r in sorted(relation_ids)] + [f"way({w});" for w in sorted(way_ids)]
	query = f"[out:json][timeout:{int(timeout_s)}];\n(\n  " + "\n  ".join(parts) + "\n);\n(._;>;);\nout body qt;\n"
	key = "area-" + "-".join([f"r{r}" for r in sorted(relation_ids)] + [f"w{w}" for w in sorted(way_ids)])
	json_path, meta_path = cache_paths(key, query)
	meta = fetch_to_cache(json_path, meta_path, query, endpoints, timeout_s, force=force, offline=offline)
	data, meta = load_cached(json_path, meta_path)
	osm = OsmData(data)
	sources, geoms = [], []
	for rid in sorted(relation_ids):
		rel = osm.relations.get(rid)
		if rel is None:
			raise StageError(f"relation {rid} not in the Overpass response")
		g, info = relation_polygon(osm, rel)
		g, _ = repair_polygonal(g)
		if g is None:
			raise StageError(f"relation {rid}: could not assemble a polygon ({info})")
		geoms.append(g)
		sources.append({"osm_type": "relation", "osm_id": rid, "tags": rel.get("tags", {}), "assembly": info})
	for wid in sorted(way_ids):
		way = osm.ways.get(wid)
		coords = osm.way_lonlat(way) if way else None
		if not coords or coords[0] != coords[-1]:
			raise StageError(f"way {wid}: missing or not closed")
		g, _ = repair_polygonal(Polygon(coords))
		geoms.append(g)
		sources.append({"osm_type": "way", "osm_id": wid, "tags": way.get("tags", {})})

	# Work in UTM for distances.
	c = shapely.union_all(geoms).centroid
	zone = int((c.x + 180) // 6) + 1
	epsg = (32600 if c.y >= 0 else 32700) + zone
	t_fwd = Transformer.from_crs("EPSG:4326", f"EPSG:{epsg}", always_xy=True)
	t_inv = Transformer.from_crs(f"EPSG:{epsg}", "EPSG:4326", always_xy=True)
	fwd = lambda xy: np.column_stack(t_fwd.transform(xy[:, 0], xy[:, 1]))  # noqa: E731
	inv = lambda xy: np.column_stack(t_inv.transform(xy[:, 0], xy[:, 1]))  # noqa: E731
	metric = [shapely.transform(g, fwd) for g in geoms]
	union = shapely.union_all(metric)
	connections = []
	if union.geom_type == "MultiPolygon":
		pieces = sorted(union.geoms, key=lambda p: -p.area)
		main = pieces[0]
		for other in pieces[1:]:
			line = shapely.shortest_line(main, other)
			gap = line.length
			pair = shapely.union_all([main, other])
			merged, method, d = None, "corridor", 0.0
			# Smallest closing radius (0.5 m steps, up to gap/2 + 15 m) that joins the parts.
			for step in range(31):
				d = gap / 2.0 + 0.5 + 0.5 * step
				closed = pair.buffer(d, join_style="mitre").buffer(-d, join_style="mitre")
				fill = closed.difference(pair)
				pockets = [g for g in getattr(fill, "geoms", [fill]) if not g.is_empty and g.area > 1.0
					and g.distance(main) < 0.01 and g.distance(other) < 0.01]
				cand = shapely.union_all([pair] + pockets)
				if cand.geom_type == "Polygon":
					merged, method = cand, "closing"
					break
			if merged is None:
				corridor = LineString(line.coords).buffer(max(20.0, gap) / 2.0, cap_style="square")
				merged = shapely.union_all([pair, corridor])
			main = merged
			connections.append({"method": method, "gap_m": round(gap, 2), "closing_buffer_m": round(d, 2),
				"added_area_m2": round(merged.area - pair.area, 1),
				"shortest_line_wgs84": [[round(float(v), 7) for v in p] for p in inv(np.array(line.coords))]})
		union = main
	touching = {
		"pairwise_min_distance_m": [round(metric[i].distance(metric[j]), 2)
			for i in range(len(metric)) for j in range(i + 1, len(metric))],
		"pairwise_overlap_m2": [round(metric[i].intersection(metric[j]).area, 1)
			for i in range(len(metric)) for j in range(i + 1, len(metric))],
	}
	area_ll = shapely.transform(union, inv)
	area_ll = shapely.set_precision(area_ll, 1e-7)
	final_metric = shapely.transform(area_ll, fwd)
	fc = {
		"type": "FeatureCollection",
		"features": [{
			"type": "Feature",
			"geometry": mapping(area_ll),
			"properties": {
				"description": "union of the OSM polygons listed in sources",
				"sources": sources,
				"retrieved_at": meta["retrieved_at"],
				"osm_base_timestamp": meta.get("osm_base_timestamp"),
				"overpass_url": meta.get("url"),
				"query": query,
				"license": LICENSE, "attribution": ATTRIBUTION,
				"area_m2": round(final_metric.area, 1),
				"parts_relation": touching,
				"connections": connections,
				# Interior rings of the union that are in neither source polygon (left as holes on purpose).
				"holes_m2": sorted(round(Polygon(r).area, 1) for p in getattr(final_metric, "geoms", [final_metric]) for r in p.interiors),
			},
		}],
	}
	out_path = Path(out_path)
	out_path.parent.mkdir(parents=True, exist_ok=True)
	out_path.write_text(json.dumps(fc, indent=1, sort_keys=True, ensure_ascii=False) + "\n", encoding="utf-8")
	log.info("area: %s (%.0f m², %d connection(s))", out_path, union.area, len(connections))
	return fc


def _main(argv=None) -> int:
	import argparse
	p = argparse.ArgumentParser(description="Build a map-area GeoJSON from OSM relations/ways")
	p.add_argument("command", choices=["area"])
	p.add_argument("--relation", type=int, action="append", default=[])
	p.add_argument("--way", type=int, action="append", default=[])
	p.add_argument("--out", required=True)
	p.add_argument("--force", action="store_true")
	p.add_argument("--offline", action="store_true")
	a = p.parse_args(argv)
	common.setup_logging()
	build_area_geojson(a.relation, a.way, Path(a.out), force=a.force, offline=a.offline)
	return 0


if __name__ == "__main__":
	raise SystemExit(_main())
