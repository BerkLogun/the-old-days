"""Far building LODs and render cells (geometry/lod.py, geometry/chunks.py cells)."""

from __future__ import annotations

import copy
import math
import sys
from pathlib import Path

import numpy as np
import pytest
from shapely.geometry import Point

TESTS = Path(__file__).resolve().parent
sys.path.insert(0, str(TESTS))
sys.path.insert(0, str(TESTS.parent))

from fixtures.synthetic import make_context  # noqa: E402
from mapgen import common  # noqa: E402
from mapgen.art import paint_textures as pt  # noqa: E402
from mapgen.geometry import buildings as B  # noqa: E402
from mapgen.geometry import chunks, lod  # noqa: E402
from test_buildings import EXTRA  # noqa: E402


@pytest.fixture(scope="module")
def built():
	ctx = make_context("sloped")
	ctx.features = sorted(ctx.features + copy.deepcopy(EXTRA), key=lambda f: f["id"])
	near = B.build(ctx)
	far = lod.build(ctx, near)
	return ctx, near, far


def _by_fid(parts, name):
	return {p.feature_ids[0]: p for p in parts if p.object_name == name}


def test_every_building_gets_a_cheap_far_lod_in_its_chunk(built):
	ctx, near, far = built
	n_by, f_by = _by_fid(near, "Buildings"), _by_fid(far, "BuildingsLod")
	assert set(f_by) == set(n_by) and len(f_by) >= 7
	for fid, fp in f_by.items():
		np_ = n_by[fid]
		assert fp.chunk_key == np_.chunk_key
		assert fp.anchor is not None and np_.anchor == fp.anchor
		assert fp.materials == [lod.FACADE_FAR, lod.ROOF]
		assert fp.triangle_count() * 3 <= np_.triangle_count() or np_.triangle_count() < 60, fid
		# Same extent as the detailed building (balconies may stick out of it, nothing else).
		lo_n, hi_n = np_.vertices.min(axis=0), np_.vertices.max(axis=0)
		lo_f, hi_f = fp.vertices.min(axis=0), fp.vertices.max(axis=0)
		assert np.all(lo_f[:2] >= lo_n[:2] - 1e-6) and np.all(hi_f[:2] <= hi_n[:2] + 1e-6)
		assert hi_f[2] <= hi_n[2] + 1e-6          # (solar heaters stand on the detailed roofs)
		assert lo_f[2] >= lo_n[2] - 1e-6
	assert ctx.stats["lod"]["buildings"] == len(f_by)


def test_far_walls_follow_bays_and_storeys(built):
	ctx, _near, far = built
	s = B.Settings.from_ctx(ctx)
	feats = {f["id"]: f for f in ctx.features}
	fp = _by_fid(far, "BuildingsLod")["way/900"]   # L-shaped, 5 storeys, shop
	plan = B.make_plan(ctx, s, feats["way/900"], B._polygons(feats["way/900"]["geometry"]))
	band = lod.colour_band(plan.colour)
	walls = fp.face_materials == 0
	v = fp.vertices[fp.faces[walls]]
	uv = fp.uvs[fp.faces[walls]]
	# Every wall vertex v lies inside the building's colour band; u spans whole bays.
	lo, hi = lod.row_v(band, 0), lod.row_v(band, lod.FAR_ROWS)
	assert uv[:, :, 1].min() >= lo - 1e-9 and uv[:, :, 1].max() <= hi + 1e-9
	# Storey boundaries of the quads are those of the detailed facade.
	zs = np.unique(np.round(v[:, :, 2], 4))
	for z in (plan.z_base + plan.level_h, plan.z_base + plan.levels * plan.level_h, plan.z_top, plan.z_bottom):
		assert np.min(np.abs(zs - z)) < 1e-3
	edges = B._edges(B._polygons(feats["way/900"]["geometry"]), s)
	du = uv[:, :, 0].max(axis=1) - uv[:, :, 0].min(axis=1)
	expected = sorted({round(e.bays / lod.FAR_BAYS, 6) for e in edges})
	assert all(min(abs(d - x) for x in expected) < 1e-6 for d in np.round(du, 6))
	# Outward normals (counter-clockwise from outside), like the detailed walls.
	tri = fp.vertices[fp.faces[walls]]
	n = np.cross(tri[:, 1] - tri[:, 0], tri[:, 2] - tri[:, 0])
	poly = B._polygons(feats["way/900"]["geometry"])[0]
	for k in range(0, len(tri), 7):
		mid = tri[k].mean(axis=0)
		probe = mid[:2] + n[k, :2] / np.linalg.norm(n[k, :2]) * 0.3
		assert not poly.contains(Point(*probe)), k


def test_canopy_and_raised_parts(built):
	_ctx, near, far = built
	f_by, n_by = _by_fid(far, "BuildingsLod"), _by_fid(near, "Buildings")
	canopy = f_by["way/903"]
	assert set(np.unique(canopy.face_materials)) == {1}      # roof slab only, top and bottom
	raised = f_by["way/906"]                                 # min_height 6 m: walls start there
	assert raised.vertices[:, 2].min() == pytest.approx(n_by["way/906"].vertices[:, 2].min(), abs=1e-6)


def test_far_texture_layout_matches_lod_constants():
	assert pt.FAR_FACADE_SIZE == lod.FAR_SIZE and pt.FAR_CELL_PX == lod.FAR_BAY_PX == lod.FAR_ROW_PX
	assert pt.FAR_BAND_ROWS == lod.FAR_ROWS
	assert len(pt.COLOUR_NAMES) * lod.FAR_ROWS * lod.FAR_ROW_PX == lod.FAR_SIZE
	c = pt.paint_facade_far()
	assert c.w == c.h == 256
	# Each colour band has its plaster tint (mean of the parapet row ~ the plain wall).
	means = [c.px[k * 64:k * 64 + 8].mean(axis=(0, 1)) for k in range(4)]
	assert len({tuple(np.round(m, 2)) for m in means}) == 4
	assert "M_MapFacadeFar" in common.MATERIALS and "M_MapFacadeFar" in pt.MODEL_MATERIALS


def test_cells_nest_and_divide_the_chunk():
	S = 128.0
	sizes = lod.CELL_SIZES
	for kind, size in sizes.items():
		assert S / size == int(S / size), kind
	assert sizes["BuildingsLod"] / sizes["Buildings"] == int(sizes["BuildingsLod"] / sizes["Buildings"])
	# Clamped into the chunk, also for an anchor just outside it.
	assert lod.cell_of((-0.01, 5.0), (0, 0), S, 32.0) == (0, 0)
	assert lod.cell_of((127.99, 200.0), (0, 0), S, 32.0) == (3, 3)
	assert chunks._cell_of(70.0, -10.0, (0, -1), S, 64.0) == (1, 1)


def test_chunker_splits_cells_by_anchor_and_pieces(tmp_path):
	cube = np.array([[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]], float)
	f = np.array([[0, 1, 2], [0, 2, 3]])
	from mapgen.meshdata import MeshPart

	def part(name, dx, dy, anchor=None):
		v = cube + [dx, dy, 0]
		return MeshPart(name, v, f, v[:, :2].copy(), ["M_MapFacade"], None, ["way/%d" % int(dx)], (0, 0), anchor=anchor)
	# Anchored: whole part into the anchor's cell even though its triangles lie elsewhere.
	a = part("Buildings", 5, 5, anchor=(100.0, 100.0))
	b = part("Buildings", 40, 5)
	# Two pieces of one tree part: each into its own cell.
	trees = MeshPart("Trees", np.concatenate([cube + [10, 10, 0], cube + [90, 10, 0]]),
		np.concatenate([f, f + 4]), None, ["M_MapTree"], None, ["t/1", "t/2"], (0, 0))
	out = chunks.write_chunks(tmp_path, [a, b, trees], 128.0, {"Buildings": 32.0, "Trees": 64.0})
	objs = {o["name"]: o for o in out["chunks"][0]["objects"]}
	assert objs["Buildings_3_3"]["kind"] == "Buildings" and objs["Buildings_3_3"]["cell"] == [3, 3]
	assert objs["Buildings_1_0"]["triangles"] == 2
	assert objs["Trees_0_0"]["triangles"] == 2 and objs["Trees_1_0"]["triangles"] == 2
	assert out["totals"]["Buildings"]["objects"] == 2 and out["totals"]["Trees"]["triangles"] == 4
	z = np.load(tmp_path / "chunk_0_0.npz")
	assert {k.split("/")[0] for k in z.files} == set(objs)
	# Unsplit kinds keep their plain name.
	t = MeshPart("Terrain", cube * 10, f, None, ["M_MapTerrain"], None, [], None)
	(tmp_path / "t").mkdir()
	out2 = chunks.write_chunks(tmp_path / "t", [t], 128.0, lod.CELL_SIZES)
	assert [(o["name"], o["kind"], "cell" in o) for o in out2["chunks"][0]["objects"]] == [("Terrain", "Terrain", False)]


def test_render_settings_are_consistent():
	r = lod.RENDER
	assert r["lod_distance_m"] + r["lod_margin_m"] < r["draw_distance_m"]
	half_cell = lod.CELL_SIZES["BuildingsLod"] * math.sqrt(2) / 2
	# The camera far plane may clip a far cell's far half, never a cell that is still drawn up close.
	assert r["camera_far_m"] >= r["draw_distance_m"] - half_cell
	assert "Buildings" not in r["no_shadow"] and "Trees" not in r["no_shadow"]
	assert set(r["no_shadow"]) >= {"Terrain", "Roads", "Sidewalks", "Paths", "Green"}
