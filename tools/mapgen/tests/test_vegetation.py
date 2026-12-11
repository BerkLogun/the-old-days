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


def _leaf_faces(v, f, uv):
	"""Faces whose UVs lie in a leaves_* rect of the atlas."""
	ok = np.zeros(len(f), bool)
	tri = uv[f]
	lo, hi = tri.min(axis=1), tri.max(axis=1)
	for name in pt.TREE_PARTS:
		if not name.startswith("leaves_"):
			continue
		u0, v0, u1, v1 = pt.tree_uv_rect(name, inset=0.0)
		ok |= (lo[:, 0] >= u0 - 1e-9) & (lo[:, 1] >= v0 - 1e-9) & (hi[:, 0] <= u1 + 1e-9) & (hi[:, 1] <= v1 + 1e-9)
	return ok


def _welded(v, f):
	"""Face indices over vertices welded by position (the u seam duplicates vertices)."""
	_u, inv = np.unique(np.round(v, 6), axis=0, return_inverse=True)
	return inv.reshape(-1)[f]


def test_triangle_budget_and_variants():
	for kind in V.KINDS:
		lo, hi = V.HEIGHTS[kind]
		for k in range(6):
			rng = np.random.default_rng(k)
			h = lo + (hi - lo) * k / 5
			v, f, uv = V.tree_mesh(kind, h, rng)
			assert len(f) == V.TREE_TRIANGLES[kind] <= 100, (kind, len(f))
			lv, lf, luv = V.tree_mesh(kind, h, np.random.default_rng(k), lod=True)
			assert len(lf) == V.TREE_LOD_TRIANGLES[kind] <= 0.3 * len(f), (kind, len(lf))
			assert len(luv) == len(lv)
			# the stand-in has the tree's size (top and crown width a little inside) and lies
			# within it (it casts the near tree's shadow: it must not shade the near surface)
			assert lv[:, 2].max() == pytest.approx(v[:, 2].max(), rel=0.15)
			w, lw = np.ptp(v[:, :2], axis=0).max(), np.ptp(lv[:, :2], axis=0).max()
			assert 0.55 * w <= lw <= w
			from scipy.spatial import Delaunay
			assert (Delaunay(v).find_simplex(lv) >= 0).all(), (kind, k)
			assert len(uv) == len(v)
			assert v[:, 2].max() == pytest.approx(h, rel=0.2)
			assert v[:, 2].min() == pytest.approx(-V.SINK_M)  # flat trunk base below the ground


def test_crowns_are_closed_and_face_outward():
	"""No see-through gaps: every leaf mass is a closed surface (each edge shared by
	exactly two of its triangles) and its faces point away from its centre."""
	from scipy.sparse import coo_matrix
	from scipy.sparse.csgraph import connected_components
	for kind, lod in [(k, lod) for k in V.KINDS for lod in (False, True)]:
		for k in range(4):
			v, f, uv = V.tree_mesh(kind, sum(V.HEIGHTS[kind]) / 2, np.random.default_rng(k), lod=lod)
			leaf = f[_leaf_faces(v, f, uv)]
			w = _welded(v, leaf)
			edges = np.sort(np.concatenate([w[:, [0, 1]], w[:, [1, 2]], w[:, [2, 0]]]), axis=1)
			_e, counts = np.unique(edges, axis=0, return_counts=True)
			assert (counts == 2).all(), (kind, k, np.bincount(counts))
			n = int(w.max()) + 1
			g = coo_matrix((np.ones(len(edges)), (edges[:, 0], edges[:, 1])), shape=(n, n))
			_nc, labels = connected_components(g, directed=False)
			vw = np.zeros((n, 3))
			vw[w.ravel()] = v[leaf.ravel()]
			normals = np.cross(vw[w[:, 1]] - vw[w[:, 0]], vw[w[:, 2]] - vw[w[:, 0]])
			centres = vw[w].mean(axis=1)
			comp = labels[w[:, 0]]
			out = np.zeros(len(w), bool)
			for c in np.unique(comp):
				m = comp == c
				ids = np.unique(w[m])
				centre = vw[ids].mean(axis=0)
				out[m] = np.einsum("ij,ij->i", normals[m], centres[m] - centre) > 0
			assert out.all(), (kind, k, int((~out).sum()))


def test_trunk_reaches_into_the_crown():
	"""No gap between trunk and leaves: the top of the trunk lies inside a leaf mass."""
	from scipy.spatial import Delaunay
	for kind in V.KINDS:
		for k in range(4):
			v, f, uv = V.tree_mesh(kind, sum(V.HEIGHTS[kind]) / 2, np.random.default_rng(k))
			leaf = _leaf_faces(v, f, uv)
			leaf_v = v[np.unique(f[leaf])]
			bark_v = v[np.unique(f[~leaf])]
			top = bark_v[np.argmax(bark_v[:, 2])]
			assert Delaunay(leaf_v).find_simplex(top[None, :])[0] >= 0, (kind, k)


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
	at = {t["id"]: (t["x"], t["y"]) for t in trees}
	for p in parts:
		for fid in p.feature_ids:
			assert where[fid] == p.chunk_key
	render: dict = {}
	lods: dict = {}
	for p in parts:
		if p.object_name == "TreesLod":
			assert len(p.feature_ids) == 1 and p.anchor == at[p.feature_ids[0]]
			lods.setdefault(p.chunk_key, []).extend(p.feature_ids)
		if p.object_name == "Trees":
			# one part per tree, anchored at its trunk: a tree never straddles two render cells
			assert len(p.feature_ids) == 1 and p.anchor == at[p.feature_ids[0]]
			render.setdefault(p.chunk_key, []).extend(p.feature_ids)
	collision = {p.chunk_key: p for p in parts if p.object_name == "TreeCollision"}
	assert set(render) == set(collision) and lods == render
	for key, c in collision.items():
		assert c.uvs is None and c.feature_ids == render[key]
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
	assert V.tree_kind({"genus": "Cupressus", "leaf_type": "needleleaved"}) == "cypress"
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


def test_alleys_line_the_park_footway(built):
	ctx, _parts = built
	trees, info = V.collect_trees(ctx)
	footway = shape(next(f for f in ctx.features if f["id"] == "way/10")["geometry"])
	alley = [t for t in trees if t.get("placement") == "alley"]
	assert alley and info["procedural_by_placement"]["alley"] == len(alley)
	for t in alley:
		d = footway.distance(Point(t["x"], t["y"]))
		assert V.OBSTACLE_MARGIN_M <= d <= 2.0 / 2 + V.ALLEY_OFFSET_M + 0.5
	# one species per path
	assert len({t["kind"] for t in alley}) == 1


def test_street_trees_only_on_sidewalks_of_main_roads_or_park_edges():
	from mapgen.geometry import ground
	ctx = make_context("grid")
	ground.build(ctx)
	trees, info = V.collect_trees(ctx)
	street = [t for t in trees if t.get("placement") == "street"]
	assert street, info
	layers = ctx.ground_layers
	inner = layers["sidewalks"].buffer(-V.STREET_TREE_SIDEWALK_INSET_M + 1e-6)
	roads = {f["id"]: f for f in ctx.features if f["kind"] == "road"}
	parks = [shape(f["geometry"]) for f in ctx.features if (f.get("props") or {}).get("area_type") == "park"]
	for t in street:
		p = Point(t["x"], t["y"])
		assert inner.contains(p)
		assert layers["buildings"].distance(p) >= V.STREET_TREE_BUILDING_M - 1e-6
		main = roads[t["area"]]["props"]["highway"] in V.STREET_TREE_CLASSES
		assert main or min(g.distance(p) for g in parks) <= V.STREET_PARK_EDGE_M
		assert t["id"].startswith("procedural/tree/") and t["height_estimated"]
	# patchy, not every metre of the main road: about STREET_RUN_SHARE of the runs
	assert len(street) < 2 * 190 / V.STREET_TREE_SPACING_M


def test_spawn_points_keep_clear_of_trees():
	from mapgen import generate
	from mapgen.geometry import ground
	ctx = make_context("grid")
	ground.build(ctx)
	V.build(ctx)
	spawns = generate.choose_spawns(ctx)
	for x, y, _z, _yaw in spawns:
		for tx, ty in ctx.tree_points:
			assert math.hypot(x - tx, y - ty) >= generate.SPAWN_TREE_CLEARANCE_M - 1e-6
