"""Trees: real OSM trees, procedural park trees, counts, determinism, budget."""

from __future__ import annotations

import math
import sys
from pathlib import Path

import numpy as np
import pytest
from shapely.geometry import Point, shape

TESTS = Path(__file__).resolve().parent
sys.path.insert(0, str(TESTS))
sys.path.insert(0, str(TESTS.parent))

from fixtures.synthetic import make_context  # noqa: E402
from mapgen.art import paint_textures as pt  # noqa: E402
from mapgen.geometry import vegetation as V  # noqa: E402


@pytest.fixture(scope="module")
def built():
	ctx = make_context("sloped")
	return ctx, V.build(ctx)


def _ids(parts, name="Trees"):
	return [i for p in parts if p.object_name == name for i in p.feature_ids]


def test_real_trees_all_planted(built):
	ctx, parts = built
	real = sorted(f["id"] for f in ctx.features_of("tree"))
	ids = _ids(parts)
	assert [i for i in ids if not i.startswith("procedural/")] == real
	st = ctx.stats["vegetation"]
	assert st["trees_real"] == len(real)
	assert st["real_height_estimated"] == len(real)  # the fixture's trees have no height tag


def test_procedural_trees_marked_and_placed(built):
	ctx, parts = built
	proc = [i for i in _ids(parts) if i.startswith("procedural/tree/")]
	assert len(proc) == ctx.stats["vegetation"]["trees_procedural"] > 10
	park = shape(next(f for f in ctx.features if f["id"] == "way/20")["geometry"])
	footway = shape(next(f for f in ctx.features if f["id"] == "way/10")["geometry"])
	trees, _info = V.collect_trees(ctx)
	positions = [(t["x"], t["y"]) for t in trees]
	for t in trees:
		if t["real"]:
			continue
		p = Point(t["x"], t["y"])
		assert park.contains(p)
		assert footway.distance(p) >= 1.0 + V.OBSTACLE_MARGIN_M - 1e-6
		assert t["height_estimated"]
	for i, a in enumerate(positions):
		for b in positions[i + 1:]:
			assert math.dist(a, b) >= V.MIN_TREE_GAP_M - 1e-6


def test_no_procedural_when_disabled():
	ctx = make_context("flat", vegetation__park_tree_spacing_m=0.0)
	parts = V.build(ctx)
	assert not [i for i in _ids(parts) if i.startswith("procedural/")]
	assert ctx.stats["vegetation"]["trees_procedural"] == 0


def test_osm_trees_can_be_switched_off():
	ctx = make_context("flat", vegetation__osm_trees=False)
	V.build(ctx)
	assert ctx.stats["vegetation"]["trees_real"] == 0


def test_counts_and_meshes_deterministic():
	a_ctx, b_ctx = make_context("sloped"), make_context("sloped")
	a, b = V.build(a_ctx), V.build(b_ctx)
	assert a_ctx.stats["vegetation"] == b_ctx.stats["vegetation"]
	assert len(a) == len(b)
	for p, q in zip(a, b):
		assert p.feature_ids == q.feature_ids and p.chunk_key == q.chunk_key
		assert np.array_equal(p.vertices, q.vertices) and np.array_equal(p.faces, q.faces)


def test_triangle_budget_and_variants():
	for kind in ("plane", "olive", "pine"):
		for k in range(6):
			rng = np.random.default_rng(k)
			v, f, uv = V.tree_mesh(kind, 5.0 + k, rng)
			assert 40 <= len(f) <= 80, (kind, len(f))
			assert len(uv) == len(v)
			assert v[:, 2].max() == pytest.approx(5.0 + k, rel=0.25)


def test_canopy_faces_point_outward():
	v, f, _uv = V.tree_mesh("plane", 7.0, np.random.default_rng(3))
	n = np.cross(v[f[:, 1]] - v[f[:, 0]], v[f[:, 2]] - v[f[:, 0]])
	centres = v[f].mean(axis=1)
	# Outward = away from the vertical axis of the lump the face belongs to; at least
	# check most faces point away from the tree's axis or up/down consistently.
	radial = centres[:, :2] - centres[:, :2].mean(axis=0)
	outward = (np.einsum("ij,ij->i", n[:, :2], radial) > 0) | (np.abs(n[:, 2]) > np.linalg.norm(n[:, :2], axis=1))
	assert outward.mean() > 0.8


def test_uvs_in_tree_atlas(built):
	_ctx, parts = built
	rects = [pt.tree_uv_rect(n, inset=0.0) for n in pt.TREE_PARTS]
	for p in parts:
		if p.object_name != "Trees":
			continue
		assert p.materials == ["M_MapTree"]
		tri = p.uvs[p.faces]
		lo, hi = tri.min(axis=1), tri.max(axis=1)
		ok = np.zeros(len(tri), bool)
		for u0, v0, u1, v1 in rects:
			ok |= (lo[:, 0] >= u0 - 1e-9) & (lo[:, 1] >= v0 - 1e-9) & (hi[:, 0] <= u1 + 1e-9) & (hi[:, 1] <= v1 + 1e-9)
		assert ok.all()


def test_chunks_and_collision(built):
	ctx, parts = built
	size = ctx.config.chunk_size_m
	trees, _ = V.collect_trees(ctx)
	where = {t["id"]: (math.floor(t["x"] / size), math.floor(t["y"] / size)) for t in trees}
	for p in parts:
		for fid in p.feature_ids:
			assert where[fid] == p.chunk_key
	render = {p.chunk_key: p for p in parts if p.object_name == "Trees"}
	collision = {p.chunk_key: p for p in parts if p.object_name == "TreeCollision"}
	assert set(render) == set(collision)
	for key, c in collision.items():
		assert c.uvs is None and c.feature_ids == render[key].feature_ids
		assert c.triangle_count() == 10 * len(c.feature_ids)


def test_trees_stand_on_the_terrain(built):
	ctx, _parts = built
	trees, _ = V.collect_trees(ctx)
	parts = V.build(ctx)
	for p in parts:
		if p.object_name != "TreeCollision":
			continue
		for k, fid in enumerate(p.feature_ids):
			t = next(t for t in trees if t["id"] == fid)
			box = p.vertices[8 * k:8 * k + 8]
			ground = float(ctx.terrain.height_at(np.array([t["x"]]), np.array([t["y"]]))[0])
			assert box[:, 2].min() == pytest.approx(ground - V.SINK_M)
			assert box[:, 2].max() == pytest.approx(ground + V.COLLISION_HEIGHT_M)


def test_height_tag_and_species():
	assert V._height_tag({"height": "8"}) == 8.0
	assert V._height_tag({"height": "8.5 m"}) == 8.5
	assert V._height_tag({"height": "tall"}) is None
	assert V.tree_kind({"leaf_type": "needleleaved"}) == "pine"
	assert V.tree_kind({"genus": "Pinus"}) == "pine"
	assert V.tree_kind({"species": "Olea europaea"}) == "olive"
	assert V.tree_kind({}) == "plane"


def test_osm_height_used_when_tagged():
	ctx = make_context("flat")
	for f in ctx.features:
		if f["id"] == "node/40":
			f["provenance"]["tags"]["height"] = "12"
	trees, info = V.collect_trees(ctx)
	t = next(t for t in trees if t["id"] == "node/40")
	assert t["height"] == 12.0 and not t["height_estimated"]
	assert info["real_height_from_osm"] == 1
