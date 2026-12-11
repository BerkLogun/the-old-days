"""Draped ground surfaces: roads, sidewalks + curbs, paths, plazas, green areas.

All surfaces are 2D shapely polygons first, then DRAPED: intersected with every
terrain triangle they cover (grid cell -> SW-NE diagonal split, the same split
the terrain mesh uses), triangulated with constrained Delaunay (holes respected)
and lifted to the exact plane of that terrain triangle plus a small offset. So
they follow the terrain exactly and are never flat ribbons.

Layer priority (higher layers are subtracted from lower ones, so nothing overlaps
and nothing z-fights):
	roads > sidewalks > pedestrian/paths > plazas/parking > green
Heights above the drawn terrain:
	Roads, Paths (footway/path/steps/pedestrian/plaza/parking): roads.surface_offset_m (0.03)
	Green: AREA_OFFSET_M (0.02)
	Sidewalk tops: roads.curb_height_m (<= 0.10). Roads have no collision, players
		stand on TerrainCollision, so the step terrain -> sidewalk is curb_height_m.
	Curb faces: vertical, from terrain - CURB_SINK_M up to the sidewalk top, on every
		sidewalk boundary edge (towards roads and where the sidewalk drops to terrain).

Sidewalks and curbs are PROCEDURALLY ESTIMATED (never from OSM): a band of
roads.sidewalk_width_m beside roads whose `sidewalk` prop is both/left/right, or
unknown on classes in SIDEWALK_DEFAULT_CLASSES; minus road surfaces and buildings.

Output: one MeshPart per (layer, material, chunk) with the chunk's feature ids;
geometry is pre-clipped to the chunk square so the chunker's clip is a no-op.
"""

from __future__ import annotations

import math
from typing import Iterable

import numpy as np
import shapely
from shapely.geometry import Point, box, shape
from shapely.geometry.polygon import orient

from ..common import log
from ..meshdata import MeshPart

AREA_OFFSET_M = 0.02
CURB_SINK_M = 0.05
MIN_POLY_AREA_M2 = 0.05
PRECISION_M = 0.001
JOIN_QUAD_SEGS = 4  # round joins / junction discs: 4 segments per quarter circle
# `sidewalk` unknown -> a sidewalk on both sides for these classes ("residential and above").
SIDEWALK_DEFAULT_CLASSES = ("trunk", "trunk_link", "primary", "primary_link", "secondary", "secondary_link",
	"tertiary", "tertiary_link", "residential")
NO_SIDEWALK = ("no", "none", "separate", "false")
PEDESTRIAN_HIGHWAYS = ("pedestrian",)
PLAZA_AREAS = ("plaza", "parking")


# --------------------------------------------------------------------------- helpers

def _truthy(v) -> bool:
	if isinstance(v, str):
		return v.strip().lower() not in ("", "no", "false", "0")
	return bool(v)


def _layer(v) -> int:
	try:
		return int(float(v))
	except (TypeError, ValueError):
		return 0


def polygonal(geom, min_area: float = MIN_POLY_AREA_M2):
	"""Only the polygon parts of geom with area >= min_area, as one (Multi)Polygon."""
	if geom is None or geom.is_empty:
		return shapely.MultiPolygon()
	parts = shapely.get_parts(np.asarray([geom]))
	out = []
	while len(parts):
		t = shapely.get_type_id(parts)
		out.extend(p for p in parts[t == 3] if p.area >= min_area)
		parts = shapely.get_parts(parts[(t == 6) | (t == 7)])
	if not out:
		return shapely.MultiPolygon()
	return shapely.union_all(out) if len(out) > 1 else out[0]


def _union(geoms: list):
	geoms = [g for g in geoms if g is not None and not g.is_empty]
	if not geoms:
		return shapely.MultiPolygon()
	return shapely.union_all(geoms)


def _diff(a, b):
	if a.is_empty or b is None or b.is_empty:
		return a
	return polygonal(shapely.difference(a, b))


def _feature_geom(f):
	g = shape(f["geometry"])
	if not g.is_valid:
		g = shapely.make_valid(g)
	return g


def _line_parts(g) -> list:
	parts = []
	for p in shapely.get_parts(np.asarray([g])):
		if p.geom_type == "LineString":
			parts.append(p)
		elif p.geom_type in ("MultiLineString", "GeometryCollection"):
			parts.extend(q for q in p.geoms if q.geom_type == "LineString")
	return [p for p in parts if p.length > 0]


def _endpoint_key(xy) -> tuple[int, int]:
	return (int(round(xy[0] * 100)), int(round(xy[1] * 100)))


def _buffer_lines(items: list, shared: dict) -> list:
	"""items: (fid, line, half_width). Flat caps at dead ends; a disc at endpoints
	shared with another line, so bends split across two ways have no wedge gap."""
	out = []
	for fid, line, hw in items:
		g = line.buffer(hw, cap_style="flat", join_style="round", quad_segs=JOIN_QUAD_SEGS)
		discs = []
		for xy in (line.coords[0], line.coords[-1]):
			if shared.get(_endpoint_key(xy), 0) >= 2:
				discs.append(Point(xy).buffer(hw, quad_segs=JOIN_QUAD_SEGS))
		if discs:
			g = _union([g] + discs)
		out.append((fid, polygonal(g, 0.0)))
	return out


def _count_endpoints(items: list) -> dict:
	shared: dict = {}
	for _fid, line, _hw in items:
		for xy in (line.coords[0], line.coords[-1]):
			k = _endpoint_key(xy)
			shared[k] = shared.get(k, 0) + 1
	return shared


# --------------------------------------------------------------------------- draping

def drape(poly, ox: float, oy: float, step: float, sampler, offset: float):
	"""Split `poly` along the terrain triangles of the grid (origin ox, oy; square
	cells of `step`; SW-NE diagonals), triangulate, lift to sampler + offset.
	Returns (vertices (3n, 3), faces (n, 3)); faces CCW from above (normals up)."""
	empty = (np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64))
	if poly is None or poly.is_empty:
		return empty
	minx, miny, maxx, maxy = poly.bounds
	c0 = math.floor((minx - ox) / step)
	c1 = math.ceil((maxx - ox) / step)
	r0 = math.floor((miny - oy) / step)
	r1 = math.ceil((maxy - oy) / step)
	cs, rs = np.meshgrid(np.arange(c0, c1), np.arange(r0, r1))
	bx = (ox + cs.ravel() * step).astype(np.float64)
	by = (oy + rs.ravel() * step).astype(np.float64)
	boxes = shapely.box(bx, by, bx + step, by + step)
	shapely.prepare(poly)
	hit = shapely.intersects(poly, boxes)
	inside = hit & shapely.contains_properly(poly, boxes)
	partial = hit & ~inside
	tris = []
	# Cells fully inside: exactly the two terrain triangles.
	if inside.any():
		x, y = bx[inside], by[inside]
		sw = np.column_stack([x, y])
		se = np.column_stack([x + step, y])
		ne = np.column_stack([x + step, y + step])
		nw = np.column_stack([x, y + step])
		tris.append(np.stack([np.stack([sw, se, ne], 1), np.stack([sw, ne, nw], 1)], 1).reshape(-1, 3, 2))
	if partial.any():
		x, y = bx[partial], by[partial]
		sw = np.column_stack([x, y])
		se = np.column_stack([x + step, y])
		ne = np.column_stack([x + step, y + step])
		nw = np.column_stack([x, y + step])
		rings = np.stack([np.stack([sw, se, ne, sw], 1), np.stack([sw, ne, nw, sw], 1)], 1).reshape(-1, 4, 2)
		cells = shapely.polygons(rings)
		pieces = shapely.intersection(cells, poly)
		pieces = pieces[~shapely.is_empty(pieces)]
		polys = []
		parts = shapely.get_parts(pieces)
		while len(parts):
			t = shapely.get_type_id(parts)
			polys.append(parts[t == 3])
			parts = shapely.get_parts(parts[(t == 6) | (t == 7)])
		polys = np.concatenate(polys) if polys else np.zeros(0, dtype=object)
		polys = polys[shapely.area(polys) > 1e-9]
		if len(polys):
			# Pieces that are already triangles skip the CDT.
			ncoords = shapely.get_num_coordinates(polys)
			is_tri = ncoords == 4
			if is_tri.any():
				tris.append(shapely.get_coordinates(polys[is_tri]).reshape(-1, 4, 2)[:, :3])
			rest = polys[~is_tri]
			if len(rest):
				cdt = shapely.constrained_delaunay_triangles(rest)
				tparts = shapely.get_parts(cdt)
				tparts = tparts[shapely.get_type_id(tparts) == 3]
				if len(tparts):
					tris.append(shapely.get_coordinates(tparts).reshape(-1, 4, 2)[:, :3])
	if not tris:
		return empty
	t = np.concatenate(tris)
	cross = (t[:, 1, 0] - t[:, 0, 0]) * (t[:, 2, 1] - t[:, 0, 1]) - (t[:, 1, 1] - t[:, 0, 1]) * (t[:, 2, 0] - t[:, 0, 0])
	keep = np.abs(cross) > 2e-8
	t, cross = t[keep], cross[keep]
	flip = cross < 0
	t[flip] = t[flip][:, [0, 2, 1]]
	xy = t.reshape(-1, 2)
	z = np.asarray(sampler.height_at(xy[:, 0], xy[:, 1]), dtype=np.float64) + offset
	v = np.column_stack([xy, z])
	f = np.arange(len(v), dtype=np.int64).reshape(-1, 3)
	return v, f


def split_rings(rings: list[np.ndarray], families: list[tuple[float, float, float, float]]):
	"""Subdivide closed rings (each (n+1, 2), first == last) at every crossing with
	the line families a*x + b*y = off + k*step. Returns (p, q, ring_id) of the
	resulting segments, in ring order."""
	ps, qs, ids = [], [], []
	for rid, ring in enumerate(rings):
		p = ring[:-1]
		q = ring[1:]
		n = len(p)
		seg_all = [np.arange(n)]
		t_all = [np.zeros(n)]
		for a, b, off, step in families:
			fp = (a * p[:, 0] + b * p[:, 1] - off) / step
			fq = (a * q[:, 0] + b * q[:, 1] - off) / step
			lo = np.minimum(fp, fq)
			hi = np.maximum(fp, fq)
			start = np.floor(lo).astype(np.int64) + 1
			count = np.maximum(np.ceil(hi).astype(np.int64) - 1 - start + 1, 0)
			total = int(count.sum())
			if total == 0:
				continue
			seg = np.repeat(np.arange(n), count)
			first = np.repeat(np.cumsum(count) - count, count)
			k = np.repeat(start, count) + (np.arange(total) - first)
			denom = fq[seg] - fp[seg]
			t = (k - fp[seg]) / denom
			ok = (t > 1e-9) & (t < 1 - 1e-9)
			seg_all.append(seg[ok])
			t_all.append(t[ok])
		seg = np.concatenate(seg_all)
		t = np.concatenate(t_all)
		order = np.lexsort((t, seg))
		seg, t = seg[order], t[order]
		pts = p[seg] + t[:, None] * (q[seg] - p[seg])
		nxt = np.roll(pts, -1, axis=0)
		ln = np.hypot(*(nxt - pts).T)
		keep = ln > 1e-6
		ps.append(pts[keep])
		qs.append(nxt[keep])
		ids.append(np.full(int(keep.sum()), rid))
	if not ps:
		z = np.zeros((0, 2))
		return z, z, np.zeros(0, dtype=np.int64)
	return np.concatenate(ps), np.concatenate(qs), np.concatenate(ids)


def oriented_rings(geom) -> list[np.ndarray]:
	"""Exterior rings CCW and holes CW (the polygon interior is LEFT of travel)."""
	rings = []
	for p in shapely.get_parts(np.asarray([polygonal(geom, 0.0)])):
		p = orient(p, 1.0)
		rings.append(np.asarray(p.exterior.coords)[:, :2])
		rings.extend(np.asarray(h.coords)[:, :2] for h in p.interiors)
	return rings


# --------------------------------------------------------------------------- builder

class _Layer:
	def __init__(self, obj: str, material: str, offset: float, geom, sources: list):
		self.obj = obj
		self.material = material
		self.offset = offset
		self.geom = geom
		self.sources = sources  # [(fid, geom)]


def _grid_params(ctx) -> tuple[float, float, float]:
	t = ctx.terrain
	if all(hasattr(t, a) for a in ("x0", "y0", "step")):
		return float(t.x0), float(t.y0), float(t.step)
	# Analytic samplers (tests): split on a grid of the configured resolution at the origin.
	return 0.0, 0.0, float(ctx.config.terrain.mesh_resolution_m)


def _chunk_range(bounds, size):
	minx, miny, maxx, maxy = bounds
	return (range(math.floor(minx / size), math.floor(maxx / size) + 1),
		range(math.floor(miny / size), math.floor(maxy / size) + 1))


def _ids_in(sources: list, tree, region) -> list[str]:
	if tree is None:
		return []
	idx = tree.query(region, predicate="intersects")
	return sorted({sources[i][0] for i in idx})


def collect_layers(ctx) -> dict:
	"""2D polygons of every ground layer (local metric, clipped to the area)."""
	cfg = ctx.config
	rc = cfg.roads
	area = polygonal(ctx.area, 0.0)
	include = set(rc.include)
	stats = {"roads": 0, "roads_skipped_tunnel": 0, "roads_draped_bridge_or_layer": 0, "paths": 0, "steps": 0,
		"pedestrian_areas": 0, "plazas": 0, "green_areas": 0, "skipped_area_types": {},
		"sidewalk_roads": 0, "sidewalk_roads_assumed": 0}

	buildings = []
	for f in ctx.features_of("building"):
		g = polygonal(_feature_geom(f), 0.0)
		if not g.is_empty:
			buildings.append(g)
	building_union = _union(buildings)

	# Roads.
	road_items, sidewalk_specs = [], []
	for f in ctx.features_of("road"):
		p = f.get("props", {})
		hw_name = p.get("highway")
		if hw_name not in include:
			continue
		if _truthy(p.get("tunnel")):
			stats["roads_skipped_tunnel"] += 1
			ctx.warn(f"ground: {f['id']} is a tunnel; not drawn")
			continue
		if _truthy(p.get("bridge")) or _layer(p.get("layer")) != 0:
			stats["roads_draped_bridge_or_layer"] += 1
			ctx.warn(f"ground: {f['id']} is a bridge or layer {p.get('layer')}; draped on the terrain")
		width = p.get("width") or rc.widths_m.get(hw_name) or rc.widths_m.get("residential", 6.0)
		hw = float(width) / 2.0
		g = _feature_geom(f)
		stats["roads"] += 1
		if g.geom_type in ("Polygon", "MultiPolygon"):
			road_items.append((f["id"], None, g))
			continue
		for line in _line_parts(g):
			road_items.append((f["id"], line, hw))
		side = str(p.get("sidewalk") or "unknown").lower()
		if side in NO_SIDEWALK:
			continue
		if side not in ("both", "left", "right", "yes"):
			if hw_name not in SIDEWALK_DEFAULT_CLASSES:
				continue
			side = "both"
			stats["sidewalk_roads_assumed"] += 1
		stats["sidewalk_roads"] += 1
		for line in _line_parts(g):
			sidewalk_specs.append((f["id"], line, hw, "both" if side == "yes" else side))

	line_items = [(fid, l, hw) for fid, l, hw in road_items if l is not None]
	shared = _count_endpoints(line_items)
	road_sources = _buffer_lines(line_items, shared)
	road_sources += [(fid, polygonal(g, 0.0)) for fid, l, g in road_items if l is None]
	road_sources.sort(key=lambda s: s[0])
	roads = polygonal(shapely.intersection(_union([g for _fid, g in road_sources]), area))

	# Sidewalks (estimated).
	sw = float(rc.sidewalk_width_m)
	sw_sources = []
	for fid, line, hw, side in sidewalk_specs:
		d = hw + sw
		if side == "both":
			g = line.buffer(d, cap_style="flat", join_style="round", quad_segs=JOIN_QUAD_SEGS)
			discs = [Point(xy).buffer(d, quad_segs=JOIN_QUAD_SEGS) for xy in (line.coords[0], line.coords[-1])
				if shared.get(_endpoint_key(xy), 0) >= 2]
			g = _union([g] + discs)
		else:
			g = line.buffer(d if side == "left" else -d, single_sided=True, cap_style="flat",
				join_style="round", quad_segs=JOIN_QUAD_SEGS)
		sw_sources.append((fid, polygonal(g, 0.0)))
	sw_sources.sort(key=lambda s: s[0])
	sidewalks = polygonal(shapely.intersection(_union([g for _fid, g in sw_sources]), area))
	sidewalks = _diff(_diff(sidewalks, roads), building_union)
	sidewalks = polygonal(sidewalks, 0.5)  # drop slivers left at junction corners

	# Paths and pedestrian areas.
	path_items, ped_sources, path_poly_sources = [], [], []
	for f in ctx.features_of("path"):
		p = f.get("props", {})
		hw_name = p.get("highway")
		if hw_name not in include:
			continue
		g = _feature_geom(f)
		if hw_name == "steps":
			stats["steps"] += 1
		if g.geom_type in ("Polygon", "MultiPolygon") or _truthy(p.get("area")):
			pg = polygonal(g, 0.0)
			if hw_name in PEDESTRIAN_HIGHWAYS:
				stats["pedestrian_areas"] += 1
				ped_sources.append((f["id"], pg))
			else:
				stats["paths"] += 1
				path_poly_sources.append((f["id"], pg))
			continue
		stats["paths"] += 1
		width = p.get("width") or rc.widths_m.get(hw_name) or 2.0
		for line in _line_parts(g):
			path_items.append((f["id"], line, float(width) / 2.0, hw_name in PEDESTRIAN_HIGHWAYS))
	pshared = _count_endpoints([(a, b, c) for a, b, c, _d in path_items])
	for fid, line, hw, ped in path_items:
		[(fid2, g)] = _buffer_lines([(fid, line, hw)], pshared)
		(ped_sources if ped else path_poly_sources).append((fid2, g))
	ped_sources.sort(key=lambda s: s[0])
	path_poly_sources.sort(key=lambda s: s[0])
	above = _union([roads, sidewalks])
	pedestrian = _diff(polygonal(shapely.intersection(_union([g for _f, g in ped_sources]), area)), above)
	above = _union([above, pedestrian])
	paths = _diff(polygonal(shapely.intersection(_union([g for _f, g in path_poly_sources]), area)), above)
	above = _union([above, paths])

	# Areas.
	plaza_sources, green_sources = [], []
	green_types = set(cfg.green.include)
	for f in ctx.features_of("area"):
		t = (f.get("props") or {}).get("area_type")
		g = polygonal(_feature_geom(f), 0.0)
		if t in PLAZA_AREAS:
			stats["plazas"] += 1
			plaza_sources.append((f["id"], g))
		elif t in green_types:
			stats["green_areas"] += 1
			green_sources.append((f["id"], g))
		else:
			stats["skipped_area_types"][str(t)] = stats["skipped_area_types"].get(str(t), 0) + 1
	stats["skipped_area_types"] = dict(sorted(stats["skipped_area_types"].items()))
	plaza_sources.sort(key=lambda s: s[0])
	green_sources.sort(key=lambda s: s[0])
	plazas = _diff(_diff(polygonal(shapely.intersection(_union([g for _f, g in plaza_sources]), area)), above),
		building_union)
	above = _union([above, plazas])
	green = _diff(_diff(polygonal(shapely.intersection(_union([g for _f, g in green_sources]), area)), above),
		building_union)

	# Snap to a 1 mm grid: collapses zero-width spikes/slivers left by the overlay
	# (they would otherwise get back-to-back curb walls) and makes shared edges exact.
	roads, sidewalks, pedestrian, paths, plazas, green = (
		polygonal(shapely.set_precision(g, PRECISION_M), 1e-4) if not g.is_empty else g
		for g in (roads, sidewalks, pedestrian, paths, plazas, green))
	off = float(rc.surface_offset_m)
	layers = [
		_Layer("Roads", "M_MapAsphalt", off, roads, road_sources),
		_Layer("Sidewalks", "M_MapSidewalk", float(rc.curb_height_m), sidewalks, sw_sources),
		_Layer("Paths", "M_MapSidewalk", off, pedestrian, ped_sources),
		_Layer("Paths", "M_MapPath", off, paths, path_poly_sources),
		_Layer("Paths", "M_MapPlaza", off, plazas, plaza_sources),
		_Layer("Green", "M_MapGrass", AREA_OFFSET_M, green, green_sources),
	]
	return {"layers": layers, "buildings": building_union, "stats": stats,
		"road_lines": [(fid, line, hw) for fid, line, hw in line_items]}


def _curb_walls(sidewalks, ctx, ox, oy, step, chunk):
	"""Vertical curb faces along every sidewalk boundary edge, split at terrain
	grid lines/diagonals and chunk borders. Returns {(i, j): (v, f, uv)} and length."""
	rings = oriented_rings(sidewalks)
	if not rings:
		return {}, 0.0
	fams = [(1.0, 0.0, ox, step), (0.0, 1.0, oy, step), (1.0, -1.0, ox - oy, step),
		(1.0, 0.0, 0.0, chunk), (0.0, 1.0, 0.0, chunk)]
	p, q, _rid = split_rings(rings, fams)
	curb = float(ctx.config.roads.curb_height_m)
	hp = np.asarray(ctx.terrain.height_at(p[:, 0], p[:, 1]), np.float64)
	hq = np.asarray(ctx.terrain.height_at(q[:, 0], q[:, 1]), np.float64)
	seglen = np.hypot(*(q - p).T)
	along = np.cumsum(seglen) - seglen
	mid = (p + q) / 2
	ci = np.floor(mid[:, 0] / chunk).astype(np.int64)
	cj = np.floor(mid[:, 1] / chunk).astype(np.int64)
	from .terrain import vertical_wall
	out = {}
	keys = sorted(set(zip(ci.tolist(), cj.tolist())))
	for key in keys:
		m = (ci == key[0]) & (cj == key[1])
		out[key] = vertical_wall(p[m], q[m], hp[m] + curb, hq[m] + curb, hp[m] - CURB_SINK_M, hq[m] - CURB_SINK_M,
			along[m], along[m] + seglen[m])
	return out, float(seglen.sum())


def build(ctx) -> list[MeshPart]:
	"""All draped ground parts (render + SidewalkCollision). Also stores the 2D
	layers on ctx.ground_layers for later builders (vegetation, spawn points)."""
	cfg = ctx.config
	chunk = float(cfg.chunk_size_m)
	ox, oy, step = _grid_params(ctx)
	data = collect_layers(ctx)
	layers = data["layers"]
	stats = data["stats"]
	parts: list[MeshPart] = []
	tri_counts: dict[str, int] = {}

	sidewalk_layer = next(l for l in layers if l.obj == "Sidewalks")
	walls, curb_len = _curb_walls(sidewalk_layer.geom, ctx, ox, oy, step, chunk)

	for layer in layers:
		if layer.geom.is_empty:
			continue
		tree = shapely.STRtree([g for _f, g in layer.sources]) if layer.sources else None
		irange, jrange = _chunk_range(layer.geom.bounds, chunk)
		shapely.prepare(layer.geom)
		for j in jrange:
			for i in irange:
				cbox = box(i * chunk, j * chunk, (i + 1) * chunk, (j + 1) * chunk)
				if not shapely.intersects(layer.geom, cbox):
					continue
				piece = polygonal(shapely.intersection(layer.geom, cbox), 1e-6)
				if piece.is_empty:
					continue
				v, f = drape(piece, ox, oy, step, ctx.terrain, layer.offset)
				if not len(f):
					continue
				ids = _ids_in(layer.sources, tree, piece)
				uv = v[:, :2].copy()
				mats = [layer.material]
				fm = np.zeros(len(f), dtype=np.int64)
				if layer.obj == "Sidewalks":
					col_v, col_f = v.copy(), f.copy()
					wv, wf, wuv = walls.pop((i, j), (np.zeros((0, 3)), np.zeros((0, 3), np.int64), np.zeros((0, 2))))
					if len(wf):
						f = np.concatenate([f, wf + len(v)])
						fm = np.concatenate([fm, np.ones(len(wf), dtype=np.int64)])
						v = np.concatenate([v, wv])
						uv = np.concatenate([uv, wuv])
						col_f = np.concatenate([col_f, wf + len(col_v)])
						col_v = np.concatenate([col_v, wv])
					mats = ["M_MapSidewalk", "M_MapCurb"]
					parts.append(MeshPart("SidewalkCollision", col_v, col_f, feature_ids=ids))
				parts.append(MeshPart(layer.obj, v, f, uvs=uv, materials=mats, face_materials=fm, feature_ids=ids))
				tri_counts[layer.obj + ":" + layer.material] = tri_counts.get(layer.obj + ":" + layer.material, 0) + len(f)
	# Curb walls in chunks without sidewalk top (edge cases: a wall whose sidewalk is in the next chunk).
	for (i, j), (wv, wf, wuv) in sorted(walls.items()):
		if len(wf):
			parts.append(MeshPart("Sidewalks", wv, wf, uvs=wuv, materials=["M_MapCurb"], feature_ids=[]))
			parts.append(MeshPart("SidewalkCollision", wv.copy(), wf.copy(), feature_ids=[]))

	stats["area_m2"] = {}
	for layer in layers:
		k = f"{layer.obj}:{layer.material}"
		stats["area_m2"][k] = round(stats["area_m2"].get(k, 0.0) + float(layer.geom.area), 1)
	stats["triangles"] = dict(sorted(tri_counts.items()))
	stats["curb_length_m"] = round(curb_len, 1)
	stats["estimated"] = {"sidewalks": "procedural band beside roads (not from OSM)",
		"curbs": f"procedural, {cfg.roads.curb_height_m} m high (not from OSM)",
		"sidewalk_default_classes": list(SIDEWALK_DEFAULT_CLASSES)}
	ctx.stats["ground"] = stats
	ctx.ground_layers = {
		"roads": layers[0].geom, "sidewalks": layers[1].geom, "pedestrian": layers[2].geom, "paths": layers[3].geom,
		"plazas": layers[4].geom, "green": layers[5].geom, "buildings": data["buildings"],
		"road_lines": data["road_lines"],
	}
	log.info("ground: %d roads (%d tunnels skipped), %d sidewalk roads (%d assumed), %d paths, %d plazas, %d green; "
		"%s; curbs %.0f m", stats["roads"], stats["roads_skipped_tunnel"], stats["sidewalk_roads"],
		stats["sidewalk_roads_assumed"], stats["paths"], stats["plazas"], stats["green_areas"],
		", ".join(f"{k} {v} tris" for k, v in stats["triangles"].items()), curb_len)
	return parts
