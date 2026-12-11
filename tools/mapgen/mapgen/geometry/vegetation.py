"""Trees: low-poly plane / olive / pine / cypress trees at OSM natural=tree points (real)
and, when vegetation.park_tree_spacing_m > 0, planted procedurally in parks, gardens and
woods and along a few streets (never claimed as OSM: ids "procedural/tree/<n>", with
"placement" park | alley | street in collect_trees and stats["vegetation"]).

build(ctx) -> list[MeshPart]: one "Trees" part per tree (M_MapTree, T_MapTree atlas UVs,
anchor = the trunk, so a whole tree lands in one render cell), its far stand-in in
"TreesLod" (16-26 triangles, same anchor, inside the detailed tree; game/world/generated_map.gd
draws exactly one of the two, switching at render.tree_lod_distance_m, and lets the stand-in
cast the shadow of the near trees) and one "TreeCollision"
part (a box round each trunk, 2.5 m tall) per chunk; trees go into the chunk of their
trunk (DESIGN.md "Chunks").

Shapes (v0.3; the v0.2 trees were a trunk with 2-3 separate leaf lumps that left
see-through gaps between them and between trunk and crown). Every crown is now a CLOSED
mesh (shared vertices, no holes, outward faces, so back-face culling hides nothing that
should show and nothing shows through), the trunk runs up into it, and the extra lumps
that break the silhouette overlap the main one:
	plane   Platanus-like broadleaf (park and street tree): an irregular ellipsoid crown
	        about 0.75 x height wide on a 0.35 x height trunk + 2 overlapping side lumps.
	olive   Olea: short, thick, leaning trunk with a fork; a low, wide, grey-green crown
	        of two flattened overlapping masses + a small one.
	pine    Pinus brutia / pinea (the Izmir park pine): tall bare trunk in two bends, a
	        flat umbrella crown (+ one offset lump).
	cypress Cupressus sempervirens: a narrow dark-green column/spindle to the ground.
Ring vertices are jittered (seeded) so no two trees share a silhouette. Triangles per
tree (TREE_TRIANGLES): plane 98, olive 100, pine 96, cypress 58 - about 1.5 x the v0.2
trees; with the far stand-ins the frame cost stays flat (DESIGN.md "Rendering").

Placement of procedural trees (all seeded, stable_seed(seed, ...), sorted inputs):
	- park interior: a jittered grid of park_tree_spacing_m x TREE_AREAS[type] anchored at
	  the map origin (overlapping areas never double-plant); species by grove (GROVE_M
	  cells pick a main species, GROVE_MIX of the trees pick freely);
	- alleys: rows along both sides of the footways/paths inside those areas, every
	  ALLEY_SPACING_M, ALLEY_OFFSET_M beyond the path edge, one species per path;
	- street trees (Buca streets have few; OSM maps none here): only on the sidewalks of
	  STREET_TREE_CLASSES roads, in STREET_RUN_M runs of which STREET_RUN_SHARE are
	  planted, and along the park side of streets bordering a park; STREET_TREE_CURB_M
	  from the kerb, never within STREET_TREE_JUNCTION_M of a junction or
	  STREET_TREE_BUILDING_M of a facade.
	Every procedural tree stands OBSTACLE_MARGIN_M from roads, sidewalks (except street
	trees), paths, plazas and buildings and MIN_TREE_GAP_M from every other tree.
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
TREE_AREAS = {"park": 1.0, "garden": 1.25, "forest": 0.8}   # spacing factor
OBSTACLE_MARGIN_M = 1.5
MIN_TREE_GAP_M = 3.0
JITTER = 0.35          # of the spacing, each way
COLLISION_HEIGHT_M = 2.5
COLLISION_HALF_M = 0.22
SINK_M = 0.3           # trunks start below the ground so slopes show no gap
SPECIES_PINE = ("pinus", "cedrus", "abies", "picea", "pine", "çam")
SPECIES_CYPRESS = ("cupressus", "juniperus", "thuja", "cypress", "selvi", "servi")
SPECIES_OLIVE = ("olea", "olive", "zeytin")
KINDS = ("plane", "olive", "pine", "cypress")
# Height ranges (m) of procedural / untagged trees, by kind.
HEIGHTS = {"plane": (8.0, 13.0), "olive": (4.5, 7.0), "pine": (9.0, 14.0), "cypress": (8.0, 13.0)}
STREET_HEIGHTS = (6.0, 9.0)
# Species mix per area type (weights in KINDS order).
SPECIES_MIX = {
	"park": (0.4, 0.15, 0.3, 0.15),
	"garden": (0.3, 0.4, 0.1, 0.2),
	"forest": (0.05, 0.15, 0.7, 0.1),
}
GROVE_M = 36.0          # species groves: one main species per GROVE_M square
GROVE_MIX = 0.3         # share of trees that ignore their grove's species
ALLEY_SPACING_M = 10.0
ALLEY_OFFSET_M = 2.2    # trunk beyond the path edge
ALLEY_PATHS = ("footway", "path", "cycleway", "pedestrian", "track", "bridleway")
STREET_TREE_CLASSES = ("trunk", "trunk_link", "primary", "primary_link", "secondary", "secondary_link",
	"tertiary", "tertiary_link")
STREET_TREE_SPACING_M = 9.0
STREET_RUN_M = 45.0
STREET_RUN_SHARE = 0.5
STREET_PARK_EDGE_M = 12.0    # a sidewalk this close to a park gets a full row of trees
STREET_TREE_CURB_M = 0.7     # trunk centre from the kerb
STREET_TREE_JUNCTION_M = 8.0
STREET_TREE_BUILDING_M = 2.0
STREET_TREE_SIDEWALK_INSET_M = 0.45
# Triangles of each kind (fixed by construction, tests check them).
TREE_TRIANGLES = {"plane": 98, "olive": 100, "pine": 96, "cypress": 58}
TREE_LOD_TRIANGLES = {"plane": 26, "olive": 26, "pine": 26, "cypress": 16}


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
	if any(s in names for s in SPECIES_CYPRESS):
		return "cypress"
	if leaf == "needleleaved" or any(s in names for s in SPECIES_PINE):
		return "pine"
	if any(s in names for s in SPECIES_OLIVE):
		return "olive"
	return "plane"


# --- tree meshes --------------------------------------------------------------------

class _Mesh:
	"""Indexed mesh: shared vertices inside a crown / trunk (smooth shading, closed)."""

	def __init__(self):
		self.v, self.uv, self.f = [], [], []

	def vert(self, p, uv) -> int:
		self.v.append(p)
		self.uv.append(uv)
		return len(self.v) - 1

	def tri(self, a, b, c):
		self.f.append((a, b, c))


def _uv(rect, fu, fv):
	u0, v0, u1, v1 = rect
	return (u0 + (u1 - u0) * fu, v0 + (v1 - v0) * fv)


def _blob(mesh, rng, cx, cy, z0, rx, ry, height, profile, sides, rect, jitter=0.12, phase=None):
	"""A closed leaf mass: bottom apex at z0, rings at profile [(t, radius factor)], top apex
	at z0 + height. Ring vertices jittered radially (and a little in z). Triangles:
	2 * sides * len(profile)."""
	if phase is None:
		phase = float(rng.uniform(0.0, 2.0 * math.pi))
	bottom = mesh.vert((cx, cy, z0), _uv(rect, 0.5, 0.0))
	top = mesh.vert((cx, cy, z0 + height), _uv(rect, 0.5, 1.0))
	rings = []
	for t, rf in profile:
		jr = rng.uniform(1.0 - jitter, 1.0 + jitter, sides)
		jz = rng.uniform(-jitter, jitter, sides) * 0.25 * height / max(1, len(profile))
		ring = []
		for j in range(sides + 1):
			k = j % sides
			a = phase + 2.0 * math.pi * k / sides
			p = (cx + rx * rf * jr[k] * math.cos(a), cy + ry * rf * jr[k] * math.sin(a), z0 + height * t + jz[k])
			ring.append(mesh.vert(p, _uv(rect, j / sides, t)))
		rings.append(ring)
	for j in range(sides):
		mesh.tri(bottom, rings[0][j + 1], rings[0][j])
		mesh.tri(rings[-1][j], rings[-1][j + 1], top)
	for lo, hi in zip(rings[:-1], rings[1:]):
		for j in range(sides):
			mesh.tri(lo[j], lo[j + 1], hi[j + 1])
			mesh.tri(lo[j], hi[j + 1], hi[j])


def _limb(mesh, a, b, r0, r1, sides, rect, v_scale=6.0, flat_base=None):
	"""An open tapered tube from point a to point b (trunk, bough): 2 * sides triangles.
	Its ends are buried in the ground / hidden inside the crown. flat_base (default: when
	a is below the ground) keeps the bottom ring horizontal, all of it at a's depth."""
	a, b = np.asarray(a, float), np.asarray(b, float)
	axis = b - a
	length = float(np.linalg.norm(axis))
	w = axis / max(length, 1e-9)
	ref = np.array([0.0, 0.0, 1.0]) if abs(w[2]) < 0.9 else np.array([1.0, 0.0, 0.0])
	u = np.cross(w, ref)
	u /= np.linalg.norm(u)
	v = np.cross(w, u)
	if flat_base is None:
		flat_base = a[2] < 0.0
	rings = []
	for end, (centre, r, fv) in enumerate(((a, r0, 0.0), (b, r1, min(1.0, length / v_scale)))):
		ring = []
		for j in range(sides + 1):
			ang = 2.0 * math.pi * (j % sides) / sides
			if end == 0 and flat_base:
				p = centre + r * np.array([math.cos(ang), math.sin(ang), 0.0])
			else:
				p = centre + r * (math.cos(ang) * u + math.sin(ang) * v)
			ring.append(mesh.vert(tuple(p), _uv(rect, j / sides, fv)))
		rings.append(ring)
	lo, hi = rings
	for j in range(sides):
		mesh.tri(lo[j], lo[j + 1], hi[j + 1])
		mesh.tri(lo[j], hi[j + 1], hi[j])


ELLIPSOID = ((0.12, 0.72), (0.42, 1.0), (0.75, 0.82))
LUMP = ((0.3, 0.95), (0.7, 0.8))


# Far LOD (TreesLod, drawn instead of the tree beyond render.tree_lod_distance_m): the same
# trunk position, crown centre and size (the builders draw those numbers first, in the same
# order), one 5-sided two-ring crown and a 3-sided trunk. It also casts the shadow of the
# near tree (game/world/generated_map.gd: a shadow-only copy while the detailed cell is
# drawn), so it stays INSIDE the detailed tree (crown LOD_SHRINK, thinner trunk, no
# jitter): the detailed surface is never shadowed by its own stand-in.
LOD_CROWN = ((0.3, 1.0), (0.7, 0.82))
LOD_SHRINK = 0.75


def _plane(mesh, h, rng, lod=False):
	bark, leaves = tree_uv_rect("bark_plane"), tree_uv_rect("leaves_plane")
	trunk_h = h * float(rng.uniform(0.3, 0.38))
	lean = (float(rng.normal(0, 0.2)), float(rng.normal(0, 0.2)))
	r = h * float(rng.uniform(0.34, 0.4))          # crown radius (diameter ~0.75 h)
	squash = float(rng.uniform(0.85, 1.0))
	ch = h - trunk_h + r * 0.25                     # crown height (its base hangs a little below the trunk top)
	zb = h - ch
	if lod:
		_limb(mesh, (0, 0, -SINK_M), (lean[0], lean[1], zb + ch * 0.45), 0.2, 0.13, 3, bark)     # 6
		_blob(mesh, rng, lean[0], lean[1], zb + 0.1, r * LOD_SHRINK, r * squash * LOD_SHRINK, ch - 0.2, LOD_CROWN, 5,
			leaves, jitter=0.0)                                                                   # 20
		return
	_limb(mesh, (0, 0, -SINK_M), (lean[0], lean[1], zb + ch * 0.45), 0.26, 0.17, 6, bark)       # 12
	_blob(mesh, rng, lean[0], lean[1], zb, r, r * squash, ch, ELLIPSOID, 9, leaves)            # 54
	for k in range(2):                                                                         # 2 x 16
		ang = float(rng.uniform(0, 2 * math.pi)) + k * math.pi * float(rng.uniform(0.7, 1.3))
		d = r * float(rng.uniform(0.45, 0.6))
		lr = r * float(rng.uniform(0.5, 0.62))
		lz = zb + ch * float(rng.uniform(0.15, 0.4))
		_blob(mesh, rng, lean[0] + d * math.cos(ang), lean[1] + d * math.sin(ang), lz, lr, lr,
			ch * float(rng.uniform(0.5, 0.65)), LUMP, 4, leaves, jitter=0.1)


def _olive(mesh, h, rng, lod=False):
	bark, leaves = tree_uv_rect("bark_plane"), tree_uv_rect("leaves_olive")
	trunk_h = h * float(rng.uniform(0.28, 0.36))
	lean_a = float(rng.uniform(0, 2 * math.pi))
	lean = (0.5 * math.cos(lean_a), 0.5 * math.sin(lean_a))
	top = (lean[0], lean[1], trunk_h)
	r = h * float(rng.uniform(0.42, 0.5))
	ch = (h - trunk_h) * 1.15
	zb = h - ch
	if lod:
		_limb(mesh, (0, 0, -SINK_M), top, 0.23, 0.17, 3, bark)                                   # 6
		_blob(mesh, rng, lean[0] * 0.6, lean[1] * 0.6, zb + 0.1, r * LOD_SHRINK, r * 0.8 * LOD_SHRINK, ch - 0.2,
			LOD_CROWN, 5, leaves, jitter=0.0)                                                     # 20
		return
	_limb(mesh, (0, 0, -SINK_M), top, 0.3, 0.22, 6, bark)                                    # 12
	fork = (lean[0] - 0.9 * math.cos(lean_a + 0.6), lean[1] - 0.9 * math.sin(lean_a + 0.6), trunk_h + 1.0)
	_limb(mesh, (top[0] * 0.6, top[1] * 0.6, trunk_h * 0.6), fork, 0.17, 0.11, 5, bark)          # 10
	flat = ((0.18, 0.85), (0.5, 1.0), (0.8, 0.7))
	_blob(mesh, rng, lean[0] * 0.6, lean[1] * 0.6, zb, r, r * 0.8, ch, flat, 7, leaves, jitter=0.15)  # 42
	_blob(mesh, rng, fork[0], fork[1], zb + ch * 0.25, r * 0.7, r * 0.65, ch * 0.7, LUMP, 6, leaves)  # 24
	_blob(mesh, rng, lean[0] + 0.6 * r * math.cos(lean_a), lean[1] + 0.6 * r * math.sin(lean_a),
		zb + ch * 0.1, r * 0.5, r * 0.5, ch * 0.6, ((0.5, 1.0),), 6, leaves)                     # 12


def _pine(mesh, h, rng, lod=False):
	bark, leaves = tree_uv_rect("bark_pine"), tree_uv_rect("leaves_pine")
	trunk_h = h * float(rng.uniform(0.55, 0.68))
	bend_a = float(rng.uniform(0, 2 * math.pi))
	mid = (0.35 * math.cos(bend_a), 0.35 * math.sin(bend_a), trunk_h * 0.5)
	top_a = bend_a + float(rng.uniform(-1.2, 1.2))
	top = (mid[0] + 0.6 * math.cos(top_a), mid[1] + 0.6 * math.sin(top_a), trunk_h + 0.6)
	r = h * float(rng.uniform(0.3, 0.38))
	squash = float(rng.uniform(0.8, 1.0))
	ch = (h - trunk_h) * 1.1
	zb = h - ch
	if lod:
		_limb(mesh, (0, 0, -SINK_M), top, 0.18, 0.09, 3, bark)                                   # 6
		_blob(mesh, rng, top[0], top[1], zb + 0.1, r * LOD_SHRINK, r * squash * LOD_SHRINK, ch - 0.2, LOD_CROWN, 5,
			leaves, jitter=0.0)                                                                   # 20
		return
	_limb(mesh, (0, 0, -SINK_M), mid, 0.24, 0.18, 6, bark)                                   # 12
	_limb(mesh, mid, top, 0.18, 0.12, 6, bark)                                               # 12
	umbrella = ((0.18, 0.82), (0.45, 1.0), (0.78, 0.66))
	_blob(mesh, rng, top[0], top[1], zb, r, r * squash, ch, umbrella, 8, leaves, jitter=0.16)   # 48
	oa = float(rng.uniform(0, 2 * math.pi))
	_blob(mesh, rng, top[0] + 0.55 * r * math.cos(oa), top[1] + 0.55 * r * math.sin(oa), zb - ch * 0.15,
		r * 0.55, r * 0.5, ch * 0.8, LUMP, 6, leaves)                                            # 24


def _cypress(mesh, h, rng, lod=False):
	bark, leaves = tree_uv_rect("bark_pine"), tree_uv_rect("leaves_cypress")
	r = h * float(rng.uniform(0.1, 0.13))
	lean = (float(rng.normal(0, 0.1)), float(rng.normal(0, 0.1)))
	if lod:
		_blob(mesh, rng, lean[0], lean[1], 0.6, r * LOD_SHRINK, r * LOD_SHRINK, h - 0.8, ((0.25, 1.0), (0.6, 0.72)), 4,
			leaves, jitter=0.0)                                                                   # 16
		return
	_limb(mesh, (0, 0, -SINK_M), (0, 0, 1.2), 0.16, 0.12, 5, bark)                           # 10
	spindle = ((0.07, 0.75), (0.3, 1.0), (0.6, 0.78), (0.85, 0.4))
	_blob(mesh, rng, lean[0], lean[1], 0.5, r, r, h - 0.5, spindle, 6, leaves, jitter=0.1)    # 48


_BUILDERS = {"plane": _plane, "olive": _olive, "pine": _pine, "cypress": _cypress}


def tree_mesh(kind: str, height: float, rng, lod: bool = False) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
	"""(vertices, faces, uvs) of one tree standing at the origin, z up, before rotation;
	lod=True: its far stand-in (same rng seed -> same trunk, crown centre and size)."""
	mesh = _Mesh()
	_BUILDERS.get(kind, _plane)(mesh, float(height), rng, lod)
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

def _layers(ctx) -> dict:
	return getattr(ctx, "ground_layers", None) or {}


def _obstacles(ctx):
	"""Everything park trees keep away from, as one geometry (buffered by the margin)."""
	layers = _layers(ctx)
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


def _pick(rng, weights) -> str:
	return KINDS[int(rng.choice(len(KINDS), p=np.asarray(weights) / np.sum(weights)))]


def _grove_kind(seed: int, area_type: str, x: float, y: float) -> str:
	gi, gj = int(math.floor(x / GROVE_M)), int(math.floor(y / GROVE_M))
	return _pick(np.random.default_rng(stable_seed(seed, "grove", gi, gj, area_type)), SPECIES_MIX[area_type])


def _green_areas(ctx) -> list[tuple[str, str, object]]:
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
	return areas


def _line_parts(g) -> list:
	if g.is_empty:
		return []
	if g.geom_type == "LineString":
		return [g]
	return [p for p in getattr(g, "geoms", []) if p.geom_type == "LineString"]


def _alley_candidates(ctx, areas, allowed_by_area, seed, spacing) -> list[tuple]:
	"""Rows of trees beside the paths inside the planted areas: (x, y, kind, area id, rng)."""
	widths = getattr(getattr(ctx.config, "roads", None), "widths_m", {}) or {}
	out = []
	paths = [f for f in sorted(ctx.features_of("path"), key=lambda f: f["id"])
		if (f.get("props") or {}).get("highway") in ALLEY_PATHS and not (f.get("props") or {}).get("area")]
	for f in paths:
		try:
			line = shape(f["geometry"])
		except Exception:  # noqa: BLE001
			continue
		props = f.get("props") or {}
		w = float(props.get("width") or widths.get(props.get("highway"), 2.0) or 2.0)
		off = w / 2.0 + ALLEY_OFFSET_M
		prng = np.random.default_rng(stable_seed(seed, f["id"], "alley"))
		pkind = ("plane", "cypress", "pine")[int(prng.integers(0, 3))]
		for fid, atype, g in areas:
			if not line.intersects(g):
				continue
			allowed = allowed_by_area[fid]
			if allowed is None or allowed.is_empty:
				continue
			for part in _line_parts(line.intersection(g.buffer(1.0))):
				n = int(part.length // ALLEY_SPACING_M)
				for k in range(n + 1):
					d = (k + 0.5) * ALLEY_SPACING_M if n else part.length / 2
					if d > part.length:
						break
					a = part.interpolate(max(0.0, d - 0.5))
					b = part.interpolate(min(part.length, d + 0.5))
					p = part.interpolate(d)
					dx, dy = b.x - a.x, b.y - a.y
					ln = math.hypot(dx, dy)
					if ln < 1e-6:
						continue
					nx, ny = -dy / ln, dx / ln
					for side in (1.0, -1.0):
						x, y = p.x + side * nx * off, p.y + side * ny * off
						if not allowed.contains(Point(x, y)):
							continue
						rng = np.random.default_rng(stable_seed(seed, "alleytree", round(x, 2), round(y, 2)))
						out.append((x, y, pkind, fid, rng, "alley"))
	return out


def _street_candidates(ctx, areas, seed) -> list[tuple]:
	"""Street trees on sidewalks: (x, y, kind, road id, rng, "street")."""
	layers = _layers(ctx)
	sidewalks = layers.get("sidewalks")
	road_lines = layers.get("road_lines") or []
	if sidewalks is None or sidewalks.is_empty or not road_lines:
		return []
	inner = sidewalks.buffer(-STREET_TREE_SIDEWALK_INSET_M)
	if inner.is_empty:
		return []
	shapely.prepare(inner)
	solid = layers.get("solid_buildings") or layers.get("buildings")
	solid_tree = STRtree(list(getattr(solid, "geoms", [solid]))) if solid is not None and not solid.is_empty else None
	parks = shapely.union_all([g for _fid, kind, g in areas if kind == "park"]) if areas else None
	widths = getattr(getattr(ctx.config, "roads", None), "widths_m", {}) or {}
	props_by_id = {f["id"]: (f.get("props") or {}) for f in ctx.features_of("road")}
	# Junctions: road line ends shared by two or more lines, and ends lying on another line.
	ends: dict[tuple[int, int], int] = {}
	for _fid, line, _hw in road_lines:
		for part in _line_parts(line):
			for c in (part.coords[0], part.coords[-1]):
				key = (round(c[0] * 2), round(c[1] * 2))
				ends[key] = ends.get(key, 0) + 1
	junctions = [Point(k[0] / 2.0, k[1] / 2.0) for k, n in sorted(ends.items()) if n >= 2]
	jtree = STRtree(junctions) if junctions else None
	out = []
	for fid, line, hw in sorted(road_lines, key=lambda t: t[0]):
		props = props_by_id.get(fid, {})
		main = hw in STREET_TREE_CLASSES
		w = float(props.get("width") or widths.get(hw, 6.0) or 6.0)
		half = {1.0: float(props.get("width_left") or w / 2.0), -1.0: float(props.get("width_right") or w / 2.0)}
		for pi, part in enumerate(_line_parts(line)):
			n = int(part.length // STREET_TREE_SPACING_M)
			for k in range(n):
				d = (k + 0.5) * STREET_TREE_SPACING_M
				run = int(d // STREET_RUN_M)
				planted_run = np.random.default_rng(stable_seed(seed, fid, pi, run, "street-run")).random() < STREET_RUN_SHARE
				a = part.interpolate(max(0.0, d - 0.5))
				b = part.interpolate(min(part.length, d + 0.5))
				p = part.interpolate(d)
				dx, dy = b.x - a.x, b.y - a.y
				ln = math.hypot(dx, dy)
				if ln < 1e-6:
					continue
				nx, ny = -dy / ln, dx / ln
				for side in (1.0, -1.0):
					off = half[side] + STREET_TREE_CURB_M
					x, y = p.x + side * nx * off, p.y + side * ny * off
					q = Point(x, y)
					park_edge = parks is not None and parks.distance(q) <= STREET_PARK_EDGE_M
					if not ((main and planted_run) or park_edge):
						continue
					if not inner.contains(q):
						continue
					if jtree is not None and len(jtree.query(q, predicate="dwithin", distance=STREET_TREE_JUNCTION_M)):
						continue
					if solid_tree is not None and len(solid_tree.query(q, predicate="dwithin", distance=STREET_TREE_BUILDING_M)):
						continue
					rng = np.random.default_rng(stable_seed(seed, "streettree", round(x, 2), round(y, 2)))
					out.append((x, y, "plane", fid, rng, "street"))
	return out


def collect_trees(ctx) -> tuple[list[dict], dict]:
	"""Every tree to plant: {id, x, y, kind, height, real, height_estimated[, area, placement]}."""
	cfg = ctx.config
	seed = int(getattr(cfg, "seed", 1))
	veg = getattr(cfg, "vegetation", None)
	osm_trees = bool(getattr(veg, "osm_trees", True))
	spacing = float(getattr(veg, "park_tree_spacing_m", 9.0) or 0.0)
	trees = []
	info = {"real_height_from_osm": 0, "real_height_estimated": 0, "procedural_by_area": {},
		"procedural_by_placement": {}}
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
				h = float(rng.uniform(*HEIGHTS[kind]))
				info["real_height_estimated"] += 1
				est = True
			else:
				info["real_height_from_osm"] += 1
				est = False
			trees.append({"id": f["id"], "x": x, "y": y, "kind": kind, "height": h, "real": True,
				"height_estimated": est})
	if spacing <= 0:
		return trees, info
	areas = _green_areas(ctx)
	obstacles = _obstacles(ctx)
	allowed_by_area = {}
	for fid, _kind, g in areas:
		allowed = g if obstacles is None else g.difference(obstacles)
		if not allowed.is_empty:
			shapely.prepare(allowed)
		allowed_by_area[fid] = allowed
	# Candidates in priority order: alleys, street trees, then the park grid.
	candidates = _alley_candidates(ctx, areas, allowed_by_area, seed, spacing)
	candidates += _street_candidates(ctx, areas, seed)
	taken: set[tuple] = set()
	for fid, kind, g in areas:
		allowed = allowed_by_area[fid]
		if allowed is None or allowed.is_empty:
			continue
		s = spacing * TREE_AREAS[kind]
		minx, miny, maxx, maxy = g.bounds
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
				taken.add(key)
				own = float(rng.random()) < GROVE_MIX
				tkind = _pick(rng, SPECIES_MIX[kind]) if own else _grove_kind(seed, kind, x, y)
				candidates.append((x, y, tkind, fid, rng, "park"))
	real_tree = STRtree([Point(t["x"], t["y"]) for t in trees]) if trees else None
	placed: dict[tuple[int, int], list[tuple[float, float]]] = {}
	n = 0
	for x, y, tkind, fid, rng, placement in candidates:
		if real_tree is not None and len(real_tree.query(Point(x, y), predicate="dwithin", distance=MIN_TREE_GAP_M)):
			continue
		cx, cy = int(math.floor(x / MIN_TREE_GAP_M)), int(math.floor(y / MIN_TREE_GAP_M))
		near = [q for dx in (-1, 0, 1) for dy in (-1, 0, 1) for q in placed.get((cx + dx, cy + dy), ())]
		if any((x - px) ** 2 + (y - py) ** 2 < MIN_TREE_GAP_M ** 2 for px, py in near):
			continue
		placed.setdefault((cx, cy), []).append((x, y))
		h = float(rng.uniform(*(STREET_HEIGHTS if placement == "street" else HEIGHTS[tkind])))
		trees.append({"id": "procedural/tree/%d" % n, "x": x, "y": y, "kind": tkind, "height": h,
			"real": False, "height_estimated": True, "area": fid, "placement": placement})
		info["procedural_by_area"][fid] = info["procedural_by_area"].get(fid, 0) + 1
		info["procedural_by_placement"][placement] = info["procedural_by_placement"].get(placement, 0) + 1
		n += 1
	return trees, info


def build(ctx) -> list[MeshPart]:
	cfg = ctx.config
	seed = int(getattr(cfg, "seed", 1))
	size = float(getattr(cfg, "chunk_size_m", 128.0))
	trees, info = collect_trees(ctx)
	zs = _ground(ctx, [t["x"] for t in trees], [t["y"] for t in trees]) if trees else []
	parts = []
	collision: dict[tuple[int, int], dict] = {}
	by_kind: dict[str, int] = {}
	tri_total = lod_total = 0
	for t, z in zip(trees, zs):
		key = (int(math.floor(t["x"] / size)), int(math.floor(t["y"] / size)))
		yaw = float(np.random.default_rng(stable_seed(seed, t["id"], "tree-yaw")).uniform(0.0, 2 * math.pi))
		cs, sn = math.cos(yaw), math.sin(yaw)
		rot = np.array([[cs, sn, 0.0], [-sn, cs, 0.0], [0.0, 0.0, 1.0]])
		for obj, lod in (("Trees", False), ("TreesLod", True)):
			rng = np.random.default_rng(stable_seed(seed, t["id"], "tree-shape"))
			v, f, uv = tree_mesh(t["kind"], t["height"], rng, lod)
			v = v @ rot + np.array([t["x"], t["y"], float(z)])
			parts.append(MeshPart(obj, v, f, uv, [MATERIAL], np.zeros(len(f), np.int16), [t["id"]], key,
				anchor=(t["x"], t["y"])))
			if lod:
				lod_total += len(f)
			else:
				tri_total += len(f)
		c = collision.setdefault(key, {"v": [], "f": [], "ids": [], "n": 0})
		cv, cf = _collision_box(t["x"], t["y"], float(z))
		c["v"].append(cv)
		c["f"].append(cf + c["n"])
		c["n"] += len(cv)
		c["ids"].append(t["id"])
		by_kind[t["kind"]] = by_kind.get(t["kind"], 0) + 1
	for key in sorted(collision):
		c = collision[key]
		parts.append(MeshPart("TreeCollision", np.concatenate(c["v"]), np.concatenate(c["f"]), None, [], None,
			list(c["ids"]), key))
	ctx.tree_points = [(t["x"], t["y"]) for t in trees]
	real = sum(1 for t in trees if t["real"])
	stats = {
		"trees_real": real,
		"trees_procedural": len(trees) - real,
		"real_height_from_osm": info["real_height_from_osm"],
		"real_height_estimated": info["real_height_estimated"],
		"procedural_by_area": dict(sorted(info["procedural_by_area"].items())),
		"procedural_by_placement": dict(sorted(info["procedural_by_placement"].items())),
		"procedural": "estimated: positions, species and sizes are generated (seeded), not mapped",
		"by_kind": dict(sorted(by_kind.items())),
		"triangles": tri_total,
		"avg_triangles_per_tree": round(tri_total / max(1, len(trees)), 1),
		"lod_triangles": lod_total,
		"avg_lod_triangles_per_tree": round(lod_total / max(1, len(trees)), 1),
		"park_tree_spacing_m": float(getattr(getattr(cfg, "vegetation", None), "park_tree_spacing_m", 0.0) or 0.0),
	}
	ctx.stats["vegetation"] = stats
	log.info("trees: %d real (OSM natural=tree), %d procedural (%s), %.0f triangles each",
		real, len(trees) - real, ", ".join(f"{k} {v}" for k, v in stats["procedural_by_placement"].items()),
		stats["avg_triangles_per_tree"])
	return parts
