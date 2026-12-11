"""Far building LODs, render cells and the rendering settings of a generated map.

Rendering (DESIGN.md "Rendering"): the detailed building meshes (geometry/buildings.py,
~350 triangles a building) are only drawn near the player. Further away each building
is a cheap stand-in, the "BuildingsLod" object built here from the same processed
building features (and ctx.terrain, through buildings.make_plan, so heights, colours,
bays and storeys are exactly those of the detailed mesh):

	- walls: one quad per footprint edge and storey group (ground floor + foundation,
	  upper storeys in groups of <= FAR_UPPER_ROWS, parapet band), UV-mapped onto
	  T_MapFacadeFar (M_MapFacadeFar, retro_model): u counts the edge's facade bays
	  (u wraps, 32 bays per texture width), v the storeys inside the band of the
	  building's plaster colour, so windows and floors line up with the detailed facade;
	- a flat roof (M_MapRoof, as the detailed roofs) at the top of the walls.
	Canopies (roof-only buildings) get their roof slab, top and bottom.

Render cells: the near Buildings and far BuildingsLod objects (and Trees) are split
inside every chunk into square cells (CELL_SIZES, metres; they divide the chunk size),
so they are culled and switched per cell rather than per 128 m chunk. A building goes
whole into the cell of its anchor (the centroid of its footprint, the point that also
picks its chunk), clamped into its chunk; a far cell contains whole near cells, so
game/world/generated_map.gd can make every near cell a visibility child of its far
cell (hierarchical LOD: exactly one of the two is drawn).

RENDER holds the distances the runtime uses (written into map.tscn metadata/render).
"""

from __future__ import annotations

import math

import numpy as np
import shapely
from shapely.geometry import Polygon
from shapely.geometry.polygon import orient

from ..common import log, stable_seed
from ..meshdata import MeshPart
from . import buildings as bld

FACADE_FAR = "M_MapFacadeFar"
ROOF = "M_MapRoof"
MATERIALS = [FACADE_FAR, ROOF]

# T_MapFacadeFar layout (mapgen/art/paint_textures.py paint_facade_far): 256 x 256 px,
# one horizontal band of FAR_ROWS storey rows per plaster colour (colour k from the top),
# FAR_BAY_PX x FAR_ROW_PX per bay and storey, FAR_BAYS bays across (u wraps).
FAR_SIZE = 256
FAR_BAY_PX = 8
FAR_ROW_PX = 8
FAR_BAYS = FAR_SIZE // FAR_BAY_PX            # 32
FAR_ROWS = 8                                  # per colour band: parapet, 6 upper, ground
FAR_UPPER_ROWS = FAR_ROWS - 2                 # upper storeys per wall quad
FAR_INSET_PX = 0.5                            # keep nearest samples off the next row

# Cell size per render object kind (metres). Must divide the chunk size; a far cell
# must hold whole near cells (BuildingsLod size = k * Buildings size).
CELL_SIZES = {"Buildings": 64.0, "BuildingsLod": 64.0, "Trees": 64.0, "TreesLod": 64.0}

# Runtime rendering settings (game/world/generated_map.gd; metres). The afternoon fog
# (game/world/afternoon_environment.tres, exponential, density 0.014) leaves under 3 %
# of a surface's own colour beyond ~250 m: under one step of the 32-level retro colour.
RENDER = {
	"no_shadow": ["Terrain", "Roads", "Sidewalks", "Paths", "Green", "BuildingsLod", "TreesLod"],
	"draw_distance_m": 260.0,     # far LOD cells (by cell centre) and tree cells stop here
	"lod_distance_m": 110.0,      # detailed buildings inside, far LODs outside (far cell centre)
	"lod_margin_m": 8.0,          # hysteresis of every range
	"tree_distance_m": 220.0,     # far tree stand-ins (TreesLod cells, by cell centre) stop here
	"tree_lod_distance_m": 90.0,  # detailed trees inside, TreesLod outside (cell centre; >= 45 m from the eye)
	"camera_far_m": 300.0,        # nothing beyond draw_distance + a cell's half diagonal
}


def colour_band(colour: str) -> int:
	return list(bld.COLOUR_NAMES).index(colour) if colour in bld.COLOUR_NAMES else 0


def row_v(band: int, row_from_bottom: float) -> float:
	"""v (Blender, up) of a storey-row boundary: row 0 = the bottom (ground floor) row
	of the colour band; band 0 is the top band of the image."""
	band_bottom_px = (band + 1) * FAR_ROWS * FAR_ROW_PX   # image y (down) of the band's bottom
	return 1.0 - (band_bottom_px - row_from_bottom * FAR_ROW_PX) / FAR_SIZE


def _row_span(band: int, r0: int, r1: int) -> tuple[float, float]:
	"""v range of rows r0..r1 (r1 exclusive), inset by FAR_INSET_PX at both ends."""
	inset = FAR_INSET_PX / FAR_SIZE
	return row_v(band, r0) + inset, row_v(band, r1) - inset


class _Mesh:
	def __init__(self):
		self.v: list = []
		self.uv: list = []
		self.f: list = []
		self.m: list = []

	def quad(self, a, b, z0, z1, u0, u1, v0, v1, mat=0):
		k = len(self.v)
		self.v += [(a[0], a[1], z0), (b[0], b[1], z0), (b[0], b[1], z1), (a[0], a[1], z1)]
		self.uv += [(u0, v0), (u1, v0), (u1, v1), (u0, v1)]
		self.f += [(k, k + 1, k + 2), (k, k + 2, k + 3)]
		self.m += [mat, mat]

	def flat(self, poly: Polygon, z: float, mat: int, down: bool = False):
		for tri in bld.triangulate(orient(poly, 1.0)):
			if down:
				tri = (tri[0], tri[2], tri[1])
			k = len(self.v)
			self.v += [(x, y, z) for x, y in tri]
			self.uv += [(x, y) for x, y in tri]   # retro_world ignores UVs; metres keep them sane
			self.f.append((k, k + 1, k + 2))
			self.m.append(mat)

	def part(self, fid: str, key, anchor) -> MeshPart:
		return MeshPart("BuildingsLod", np.asarray(self.v, np.float64).reshape(-1, 3),
			np.asarray(self.f, np.int64).reshape(-1, 3), np.asarray(self.uv, np.float64).reshape(-1, 2),
			list(MATERIALS), np.asarray(self.m, np.int16), [fid], key, anchor=anchor)


def far_walls(mesh: _Mesh, plan, edges, seed: int) -> None:
	"""Wall quads of one building, bays and storeys aligned with the detailed facade."""
	band = colour_band(plan.colour)
	lh = plan.level_h
	z_ground_top = plan.z_base + lh
	z_upper_top = plan.z_base + plan.levels * lh
	for ei, e in enumerate(edges):
		rng = np.random.default_rng(stable_seed(seed, plan.fid, "far-bays", ei))
		u0 = float(rng.integers(0, FAR_BAYS)) / FAR_BAYS
		u1 = u0 + e.bays / FAR_BAYS
		a, b = e.a, e.b
		# Ground floor, stretched down over the foundation / exposed basement.
		top = min(z_ground_top, plan.z_top)
		if top > plan.z_bottom + 1e-3:
			va, vb = _row_span(band, 0, 1)
			mesh.quad(a, b, plan.z_bottom, top, u0, u1, va, vb)
		# Upper storeys, at most FAR_UPPER_ROWS per quad (rows 1..FAR_UPPER_ROWS of the band).
		z = z_ground_top
		while z < z_upper_top - 1e-3:
			rows = min(FAR_UPPER_ROWS, int(round((z_upper_top - z) / lh)))
			rows = max(1, rows)
			z1 = min(z_upper_top, z + rows * lh)
			va, vb = _row_span(band, 1, 1 + rows)
			mesh.quad(a, b, z, z1, u0, u1, va, vb)
			z = z1
		# Parapet band up to the top (the band's top row: plain wall).
		z0 = max(z_upper_top, z_ground_top) if plan.levels > 1 else z_ground_top
		if plan.z_top > z0 + 1e-3:
			va, vb = _row_span(band, FAR_ROWS - 1, FAR_ROWS)
			frac = min(1.0, (plan.z_top - z0) / lh)
			mesh.quad(a, b, z0, plan.z_top, u0, u1, va, va + (vb - va) * frac)


def build_one(ctx, s, feature, polys) -> MeshPart | None:
	plan = bld.make_plan(ctx, s, feature, polys)
	mesh = _Mesh()
	if plan.style == "canopy":
		for poly in polys:
			mesh.flat(poly, plan.z_top, 1)
			mesh.flat(poly, plan.z_base, 1, down=True)
	else:
		far_walls(mesh, plan, bld._edges(polys, s), s.seed)
		for poly in polys:
			mesh.flat(poly, plan.z_top, 1)
	if not mesh.f:
		return None
	anchor = building_anchor(polys)
	return mesh.part(feature["id"], bld.chunk_of(anchor[0], anchor[1], s.chunk_size), anchor)


def building_anchor(polys) -> tuple[float, float]:
	"""The footprint centroid: picks the building's chunk (as buildings.py does) and cell."""
	union = polys[0] if len(polys) == 1 else shapely.union_all(polys)
	c = union.centroid
	return (float(c.x), float(c.y))


def build(ctx, near_parts: list[MeshPart]) -> list[MeshPart]:
	"""Far LODs for every building that has a detailed mesh in near_parts; also gives
	those detailed parts (and their collision) the same anchor."""
	s = bld.Settings.from_ctx(ctx)
	built = {}
	for p in near_parts:
		if p.object_name in ("Buildings", "BuildingCollision") and p.feature_ids:
			built.setdefault(p.feature_ids[0], []).append(p)
	out = []
	tris = 0
	for f in sorted(ctx.features_of("building"), key=lambda f: f["id"]):
		near = built.get(f["id"])
		if not near:
			continue
		try:
			polys = bld._polygons(f["geometry"])
			part = build_one(ctx, s, f, polys) if polys else None
		except Exception as exc:  # noqa: BLE001 - a far LOD must never stop the map
			ctx.warn("building %s: no far LOD (%s)" % (f["id"], exc))
			continue
		if part is None:
			continue
		for p in near:
			p.anchor = part.anchor
			if p.chunk_key is not None and tuple(p.chunk_key) != tuple(part.chunk_key):
				# The detailed mesh picked another chunk: follow it (one chunk per building).
				part.chunk_key = tuple(p.chunk_key)
		out.append(part)
		tris += part.triangle_count()
	n = max(1, len(out))
	near_tris = sum(p.triangle_count() for ps in built.values() for p in ps if p.object_name == "Buildings")
	ctx.stats["lod"] = {
		"buildings": len(out), "far_triangles": tris, "near_triangles": near_tris,
		"avg_far_triangles_per_building": round(tris / n, 1),
		"cell_sizes_m": dict(CELL_SIZES), "render": dict(RENDER),
	}
	log.info("far LODs: %d buildings, %.0f triangles each (detailed: %.0f)", len(out), tris / n,
		near_tris / n)
	return out


def cell_of(anchor, chunk: tuple[int, int], chunk_size: float, cell_size: float) -> tuple[int, int]:
	"""Cell (a, b) of an anchor point inside chunk (i, j), clamped into the chunk."""
	n = max(1, int(round(chunk_size / cell_size)))
	a = int(math.floor((anchor[0] - chunk[0] * chunk_size) / cell_size))
	b = int(math.floor((anchor[1] - chunk[1] * chunk_size) / cell_size))
	return (min(max(a, 0), n - 1), min(max(b, 0), n - 1))
