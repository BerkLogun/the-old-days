"""Trees: low-poly broadleaf / olive / pine trees at OSM natural=tree points (real) and,
when vegetation.park_tree_spacing_m > 0, scattered inside parks, gardens and woods
(procedural, never claimed as OSM: their ids are "procedural/tree/<n>").

build(ctx) -> list[MeshPart]: one "Trees" part (M_MapTree, T_MapTree atlas UVs) and one
"TreeCollision" part (a box round each trunk, 2.5 m tall) per chunk; trees go whole into
the chunk of their trunk (DESIGN.md "Chunks").

Real trees keep their position; their size comes from the OSM height tag when there is
one, else it is estimated from a seed (counted in stats["vegetation"]). The kind of tree
follows leaf_type / genus / species tags when present (needleleaved or Pinus/Cupressus ->
pine, Olea -> olive), else a plane-like broadleaf. Procedural trees sit on a jittered
grid anchored at the map origin (so overlapping areas never double-plant), inside the
area, at least OBSTACLE_MARGIN_M from roads, sidewalks, paths, plazas and buildings and
MIN_TREE_GAP_M from every other tree.

Every tree is 40-60 triangles: a 5-sided trunk and two or three canopy masses, with a
few seeded variations in size, lean, rotation and lump placement.
"""

from __future__ import annotations

import math
import re

import numpy as np
import shapely
from shapely.geometry import Point, shape
from shapely.strtree import STRtree

from ..art.paint_textures import tree_uv_rect
from ..common import log, stable_seed
from ..meshdata import MeshPart

MATERIAL = "M_MapTree"
TREE_AREAS = {"park": 1.0, "garden": 1.25, "forest": 0.75}   # spacing factor
OBSTACLE_MARGIN_M = 1.5
MIN_TREE_GAP_M = 3.0
JITTER = 0.35          # of the spacing, each way
TRUNK_SIDES = 5
COLLISION_HEIGHT_M = 2.5
COLLISION_HALF_M = 0.22
SINK_M = 0.3           # trunks start below the ground so slopes show no gap
SPECIES_PINE = ("pinus", "cupressus", "cedrus", "abies", "picea", "juniperus", "pine", "çam")
SPECIES_OLIVE = ("olea", "olive", "zeytin")


def _height_tag(tags: dict):
	raw = tags.get("height")
	if raw is None:
		return None
	m = re.match(r"^\s*([0-9]+(?:\.[0-9]+)?)\s*(m|meters|metres)?\s*$", str(raw))
	if not m:
		return None
	h = float(m.group(1))
	return h if 1.5 <= h <= 40.0 else None


def tree_kind(tags: dict) -> str:
	leaf = str(tags.get("leaf_type", "")).lower()
	names = " ".join(str(tags.get(k, "")) for k in ("genus", "species", "taxon", "genus:en", "species:en",
		"taxon:en", "species:tr")).lower()
	if leaf == "needleleaved" or any(s in names for s in SPECIES_PINE):
		return "pine"
	if any(s in names for s in SPECIES_OLIVE):
		return "olive"
	return "plane"


# --- tree meshes --------------------------------------------------------------------

class _Mesh:
	def __init__(self):
		self.v, self.uv, self.f = [], [], []

	def tri(self, pts, uvs):
		base = len(self.v)
		self.v.extend(pts)
		self.uv.extend(uvs)
		self.f.append((base, base + 1, base + 2))


def _ring(n, r, z, phase=0.0, cx=0.0, cy=0.0, squash=1.0):
	return [(cx + r * math.cos(phase + 2 * math.pi * k / n), cy + r * squash * math.sin(phase + 2 * math.pi * k / n), z)
		for k in range(n)]


def _uv(rect, fu, fv):
	u0, v0, u1, v1 = rect
	return (u0 + (u1 - u0) * fu, v0 + (v1 - v0) * fv)


def _band(mesh, lo, hi, rect, v_lo, v_hi, u_lo=0.0, u_hi=1.0):
	"""Quads (as triangles) between two rings of equal size, outward facing."""
	n = len(lo)
	for k in range(n):
		j = (k + 1) % n
		ua = u_lo + (u_hi - u_lo) * k / n
		ub = u_lo + (u_hi - u_lo) * (k + 1) / n
		a, b, c, d = lo[k], lo[j], hi[j], hi[k]
		mesh.tri((a, b, c), (_uv(rect, ua, v_lo), _uv(rect, ub, v_lo), _uv(rect, ub, v_hi)))
		mesh.tri((a, c, d), (_uv(rect, ua, v_lo), _uv(rect, ub, v_hi), _uv(rect, ua, v_hi)))


def _cone(mesh, ring, apex, rect, v_ring, v_apex, up=True):
	"""Triangles from a ring to an apex; up=True when the apex is above the ring."""
	n = len(ring)
	for k in range(n):
		j = (k + 1) % n
		ua, ub = k / n, (k + 1) / n
		if up:
			mesh.tri((ring[k], ring[j], apex), (_uv(rect, ua, v_ring), _uv(rect, ub, v_ring), _uv(rect, (ua + ub) / 2, v_apex)))
		else:
			mesh.tri((ring[j], ring[k], apex), (_uv(rect, ub, v_ring), _uv(rect, ua, v_ring), _uv(rect, (ua + ub) / 2, v_apex)))


def _lump(mesh, cx, cy, z0, radius, height, rect, sides, phase, squash=1.0, cap=True):
	"""A low-poly leaf mass: a cone underneath, a band, a rounded top (22 tris at 6 sides)."""
	mid = z0 + height * 0.42
	top = z0 + height * 0.82
	r_mid = _ring(sides, radius, mid, phase, cx, cy, squash)
	r_top = _ring(sides, radius * 0.62, top, phase + math.pi / sides, cx, cy, squash)
	# A flattish underside (the apex only a little below the widest ring).
	_cone(mesh, r_mid, (cx, cy, z0 + height * 0.22), rect, 0.4, 0.0, up=False)
	_band(mesh, r_mid, r_top, rect, 0.4, 0.85)
	if cap:
		_cone(mesh, r_top, (cx, cy, z0 + height), rect, 0.85, 1.0, up=True)


def _bipyramid(mesh, cx, cy, z0, radius, height, rect, sides, phase):
	"""A smaller leaf mass: two cones (12 tris at 6 sides)."""
	r = _ring(sides, radius, z0 + height * 0.45, phase, cx, cy)
	_cone(mesh, r, (cx, cy, z0 + height * 0.2), rect, 0.45, 0.0, up=False)
	_cone(mesh, r, (cx, cy, z0 + height), rect, 0.45, 1.0, up=True)


def _trunk(mesh, height, r0, r1, rect, lean=(0.0, 0.0)):
	lo = _ring(TRUNK_SIDES, r0, -SINK_M)
	hi = _ring(TRUNK_SIDES, r1, height, 0.0, lean[0], lean[1])
	_band(mesh, lo, hi, rect, 0.0, min(1.0, (height + SINK_M) / 6.0))


def tree_mesh(kind: str, height: float, rng) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
	"""(vertices, faces, uvs) of one tree standing at the origin, z up, before rotation."""
	mesh = _Mesh()
	if kind == "pine":
		bark = tree_uv_rect("bark_pine")
		leaves = tree_uv_rect("leaves_pine")
		trunk_h = height * float(rng.uniform(0.45, 0.6))
		lean = (float(rng.normal(0, 0.25)), float(rng.normal(0, 0.25)))
		_trunk(mesh, trunk_h + 0.3, 0.2, 0.11, bark, lean)
		# Aegean pines: an irregular, flat-topped crown of two or three tiers.
		width = height * float(rng.uniform(0.28, 0.36))
		tiers = 2 if height < 8 else 3
		z = trunk_h - height * 0.05
		for t in range(tiers):
			r = width * (1.0 - 0.22 * t)
			h = (height - trunk_h) / tiers * 1.5
			ox = lean[0] + float(rng.normal(0, 0.25))
			oy = lean[1] + float(rng.normal(0, 0.25))
			_lump(mesh, ox, oy, z, r, h, leaves, 5, float(rng.uniform(0, math.pi)), squash=float(rng.uniform(0.8, 1.0)))
			z += (height - trunk_h) / tiers * 0.85
	else:
		bark = tree_uv_rect("bark_plane")
		leaves = tree_uv_rect("leaves_olive" if kind == "olive" else "leaves_plane")
		trunk_h = height * (float(rng.uniform(0.25, 0.32)) if kind == "olive" else float(rng.uniform(0.3, 0.4)))
		lean = (float(rng.normal(0, 0.15)), float(rng.normal(0, 0.15)))
		r_base = 0.22 if kind == "olive" else 0.17
		_trunk(mesh, trunk_h + 0.6, r_base, r_base * 0.65, bark, lean)
		crown = height - trunk_h
		width = height * (float(rng.uniform(0.32, 0.4)) if kind == "olive" else float(rng.uniform(0.27, 0.34)))
		_lump(mesh, lean[0], lean[1], trunk_h, width, crown, leaves, 6, float(rng.uniform(0, math.pi)),
			squash=float(rng.uniform(0.85, 1.0)))
		for k in range(2):
			ang = float(rng.uniform(0, 2 * math.pi)) + k * math.pi
			d = width * float(rng.uniform(0.45, 0.65))
			r = width * float(rng.uniform(0.5, 0.65))
			h = crown * float(rng.uniform(0.45, 0.6))
			z0 = trunk_h + crown * float(rng.uniform(0.2, 0.4))
			_bipyramid(mesh, lean[0] + d * math.cos(ang), lean[1] + d * math.sin(ang), z0, r, h, leaves, 6,
				float(rng.uniform(0, math.pi)))
	return (np.asarray(mesh.v, np.float64), np.asarray(mesh.f, np.int32), np.asarray(mesh.uv, np.float64))


def _collision_box(x, y, z):
	h, top = COLLISION_HALF_M, z + COLLISION_HEIGHT_M
	b = z - SINK_M
	v = np.array([[x - h, y - h, b], [x + h, y - h, b], [x + h, y + h, b], [x - h, y + h, b],
		[x - h, y - h, top], [x + h, y - h, top], [x + h, y + h, top], [x - h, y + h, top]], np.float64)
	f = np.array([[0, 1, 5], [0, 5, 4], [1, 2, 6], [1, 6, 5], [2, 3, 7], [2, 7, 6], [3, 0, 4], [3, 4, 7],
		[4, 5, 6], [4, 6, 7]], np.int32)
	return v, f


# --- placement ----------------------------------------------------------------------

def _obstacles(ctx):
	"""Everything trees keep away from, as one geometry (buffered by the margin)."""
	layers = getattr(ctx, "ground_layers", None) or {}
	geoms = [g for key in ("roads", "sidewalks", "pedestrian", "paths", "plazas", "buildings")
		for g in [layers.get(key)] if g is not None and not g.is_empty]
	if not geoms:
		widths = getattr(getattr(ctx.config, "roads", None), "widths_m", {}) or {}
		walk = float(getattr(getattr(ctx.config, "roads", None), "sidewalk_width_m", 2.0) or 2.0)
		for f in sorted(ctx.features_of("road", "path", "building"), key=lambda f: f["id"]):
			try:
				g = shape(f["geometry"])
			except Exception:  # noqa: BLE001
				continue
			if g.is_empty:
				continue
			if f["kind"] == "building":
				geoms.append(g)
				continue
			props = f.get("props") or {}
			if g.geom_type in ("Polygon", "MultiPolygon"):
				geoms.append(g)
				continue
			w = props.get("width") or widths.get(props.get("highway"), 3.0)
			extra = walk if f["kind"] == "road" else 0.0
			geoms.append(g.buffer(float(w) * 0.5 + extra, cap_style="flat"))
	if not geoms:
		return None
	return shapely.union_all(geoms).buffer(OBSTACLE_MARGIN_M)


def _ground(ctx, xs, ys):
	if ctx.terrain is None:
		return np.zeros(len(xs))
	return np.asarray(ctx.terrain.height_at(np.asarray(xs, np.float64), np.asarray(ys, np.float64)), np.float64)


def collect_trees(ctx) -> tuple[list[dict], dict]:
	"""Every tree to plant: {id, x, y, kind, height, real, height_estimated}."""
	cfg = ctx.config
	seed = int(getattr(cfg, "seed", 1))
	veg = getattr(cfg, "vegetation", None)
	osm_trees = bool(getattr(veg, "osm_trees", True))
	spacing = float(getattr(veg, "park_tree_spacing_m", 9.0) or 0.0)
	trees = []
	info = {"real_height_from_osm": 0, "real_height_estimated": 0, "procedural_by_area": {}}
	if osm_trees:
		for f in sorted(ctx.features_of("tree"), key=lambda f: f["id"]):
			geom = f.get("geometry") or {}
			if geom.get("type") != "Point":
				continue
			x, y = (float(c) for c in geom["coordinates"][:2])
			tags = (f.get("provenance") or {}).get("tags") or {}
			kind = tree_kind(tags)
			rng = np.random.default_rng(stable_seed(seed, f["id"], "tree-size"))
			h = _height_tag(tags)
			if h is None:
				h = float(rng.uniform(7.0, 11.0) if kind == "pine" else rng.uniform(5.0, 8.5))
				info["real_height_estimated"] += 1
				est = True
			else:
				info["real_height_from_osm"] += 1
				est = False
			trees.append({"id": f["id"], "x": x, "y": y, "kind": kind, "height": h, "real": True,
				"height_estimated": est})
	if spacing > 0:
		areas = []
		for f in sorted(ctx.features_of("area"), key=lambda f: f["id"]):
			kind = (f.get("props") or {}).get("area_type")
			if kind not in TREE_AREAS:
				continue
			try:
				g = shape(f["geometry"])
			except Exception:  # noqa: BLE001
				continue
			if ctx.area is not None:
				g = g.intersection(ctx.area)
			if not g.is_empty and g.area > 0:
				areas.append((f["id"], kind, g))
		obstacles = _obstacles(ctx)
		real_tree = STRtree([Point(t["x"], t["y"]) for t in trees]) if trees else None
		taken: dict[tuple[int, int], str] = {}
		candidates = []
		for fid, kind, g in areas:
			s = spacing * TREE_AREAS[kind]
			minx, miny, maxx, maxy = g.bounds
			allowed = g if obstacles is None else g.difference(obstacles)
			if allowed.is_empty:
				continue
			shapely.prepare(allowed)
			for gi in range(int(math.floor(minx / s)), int(math.floor(maxx / s)) + 1):
				for gj in range(int(math.floor(miny / s)), int(math.floor(maxy / s)) + 1):
					key = (gi, gj, round(s, 3))
					if key in taken:
						continue
					rng = np.random.default_rng(stable_seed(seed, "parktree", gi, gj, round(s, 3)))
					x = (gi + 0.5 + float(rng.uniform(-JITTER, JITTER))) * s
					y = (gj + 0.5 + float(rng.uniform(-JITTER, JITTER))) * s
					if not allowed.contains(Point(x, y)):
						continue
					taken[key] = fid
					candidates.append((gi, gj, x, y, kind, fid, rng))
		candidates.sort(key=lambda c: (c[0], c[1], c[5]))
		placed: dict[tuple[int, int], list[tuple[float, float]]] = {}
		n = 0
		for gi, gj, x, y, kind, fid, rng in candidates:
			if real_tree is not None and len(real_tree.query(Point(x, y), predicate="dwithin", distance=MIN_TREE_GAP_M)):
				continue
			cx, cy = int(math.floor(x / MIN_TREE_GAP_M)), int(math.floor(y / MIN_TREE_GAP_M))
			near = [q for dx in (-1, 0, 1) for dy in (-1, 0, 1) for q in placed.get((cx + dx, cy + dy), ())]
			if any((x - px) ** 2 + (y - py) ** 2 < MIN_TREE_GAP_M ** 2 for px, py in near):
				continue
			placed.setdefault((cx, cy), []).append((x, y))
			r = float(rng.random())
			if kind == "forest":
				tkind = "pine" if r < 0.8 else "olive"
			else:
				tkind = "plane" if r < 0.5 else ("pine" if r < 0.8 else "olive")
			h = float(rng.uniform(7.0, 11.0) if tkind == "pine" else rng.uniform(5.0, 8.5))
			trees.append({"id": "procedural/tree/%d" % n, "x": x, "y": y, "kind": tkind, "height": h,
				"real": False, "height_estimated": True, "area": fid})
			info["procedural_by_area"][fid] = info["procedural_by_area"].get(fid, 0) + 1
			n += 1
	return trees, info


def build(ctx) -> list[MeshPart]:
	cfg = ctx.config
	seed = int(getattr(cfg, "seed", 1))
	size = float(getattr(cfg, "chunk_size_m", 128.0))
	trees, info = collect_trees(ctx)
	zs = _ground(ctx, [t["x"] for t in trees], [t["y"] for t in trees]) if trees else []
	chunks: dict[tuple[int, int], dict] = {}
	by_kind: dict[str, int] = {}
	tri_total = 0
	for t, z in zip(trees, zs):
		key = (int(math.floor(t["x"] / size)), int(math.floor(t["y"] / size)))
		c = chunks.setdefault(key, {"v": [], "f": [], "uv": [], "cv": [], "cf": [], "ids": [], "n": 0, "cn": 0})
		rng = np.random.default_rng(stable_seed(seed, t["id"], "tree-shape"))
		v, f, uv = tree_mesh(t["kind"], t["height"], rng)
		yaw = float(rng.uniform(0.0, 2 * math.pi))
		cs, sn = math.cos(yaw), math.sin(yaw)
		v = v @ np.array([[cs, sn, 0.0], [-sn, cs, 0.0], [0.0, 0.0, 1.0]])
		v += np.array([t["x"], t["y"], float(z)])
		c["v"].append(v)
		c["f"].append(f + c["n"])
		c["uv"].append(uv)
		c["n"] += len(v)
		cv, cf = _collision_box(t["x"], t["y"], float(z))
		c["cv"].append(cv)
		c["cf"].append(cf + c["cn"])
		c["cn"] += len(cv)
		c["ids"].append(t["id"])
		by_kind[t["kind"]] = by_kind.get(t["kind"], 0) + 1
		tri_total += len(f)
	parts = []
	for key in sorted(chunks):
		c = chunks[key]
		faces = np.concatenate(c["f"])
		parts.append(MeshPart("Trees", np.concatenate(c["v"]), faces, np.concatenate(c["uv"]), [MATERIAL],
			np.zeros(len(faces), np.int16), list(c["ids"]), key))
		parts.append(MeshPart("TreeCollision", np.concatenate(c["cv"]), np.concatenate(c["cf"]), None, [], None,
			list(c["ids"]), key))
	real = sum(1 for t in trees if t["real"])
	stats = {
		"trees_real": real,
		"trees_procedural": len(trees) - real,
		"real_height_from_osm": info["real_height_from_osm"],
		"real_height_estimated": info["real_height_estimated"],
		"procedural_by_area": dict(sorted(info["procedural_by_area"].items())),
		"by_kind": dict(sorted(by_kind.items())),
		"triangles": tri_total,
		"avg_triangles_per_tree": round(tri_total / max(1, len(trees)), 1),
		"park_tree_spacing_m": float(getattr(getattr(cfg, "vegetation", None), "park_tree_spacing_m", 0.0) or 0.0),
	}
	ctx.stats["vegetation"] = stats
	log.info("trees: %d real (OSM natural=tree), %d procedural in parks, %.0f triangles each",
		real, len(trees) - real, stats["avg_triangles_per_tree"])
	return parts
