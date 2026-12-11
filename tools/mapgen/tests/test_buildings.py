"""Buildings builder + facade atlas: footprints, heights, UVs, normals, determinism."""

from __future__ import annotations

import copy
import math
import sys
from pathlib import Path

import numpy as np
import pytest
from shapely.geometry import LineString, Point, Polygon, shape

TESTS = Path(__file__).resolve().parent
sys.path.insert(0, str(TESTS))
sys.path.insert(0, str(TESTS.parent))

from fixtures.synthetic import _ground, make_context  # noqa: E402
from mapgen import common  # noqa: E402
from mapgen.art import paint_textures as pt  # noqa: E402
from mapgen.geometry import buildings as B  # noqa: E402


def _building(fid, ring, levels=None, height=None, btype="apartments", holes=(), estimated=(), min_height=0.0,
		tags=None):
	h = height if height is not None else levels * 3.0 + 0.6
	t = {"building": btype}
	t.update(tags or {})
	return {"id": fid, "kind": "building",
		"geometry": {"type": "Polygon", "coordinates": [ring] + [list(x) for x in holes]},
		"props": {"building": btype, "height": h, "min_height": min_height, "levels": levels,
			"height_source": "estimated:type_default" if "height" in estimated else "osm:building:levels"},
		"provenance": {"source": "openstreetmap", "tags": t}, "estimated": list(estimated), "ground": _ground(ring)}


def _rect(x0, y0, x1, y1):
	return [[x0, y0], [x1, y0], [x1, y1], [x0, y1], [x0, y0]]


L_SHAPE = [[-30, 7.5], [-4.5, 7.5], [-4.5, 34], [-16, 34], [-16, 20], [-30, 20], [-30, 7.5]]
EXTRA = [
	_building("way/900", L_SHAPE, 5, tags={"shop": "bakery"}),
	_building("way/901", _rect(-80, 50, -68, 58), height=7.3, estimated=("height", "levels")),
	# A chamfered corner: a 0.78 m edge.
	_building("way/902", [[60, 40], [75, 40], [75.6, 40.5], [75.6, 50], [60, 50], [60, 40]], 3),
	_building("way/903", _rect(-80, 70, -65, 80), 1, btype="roof", height=3.2),
	_building("way/904", _rect(-60, 70, -45, 85), 4, btype="construction"),
	_building("way/905", _rect(80, 40, 95, 52), 2, btype="garages", height=2.6),
	_building("way/906", _rect(80, 60, 95, 75), 3, min_height=6.0, height=15.0),
]


@pytest.fixture(scope="module")
def ctx_parts():
	ctx = make_context("sloped")
	ctx.features = sorted(ctx.features + copy.deepcopy(EXTRA), key=lambda f: f["id"])
	parts = B.build(ctx)
	return ctx, parts


def _by_id(parts, object_name):
	return {p.feature_ids[0]: p for p in parts if p.object_name == object_name}


def _face_normals(part):
	v = part.vertices
	f = part.faces
	n = np.cross(v[f[:, 1]] - v[f[:, 0]], v[f[:, 2]] - v[f[:, 0]])
	area2 = np.linalg.norm(n, axis=1)
	return n / np.maximum(area2, 1e-12)[:, None], area2 * 0.5


def _source_polygon(feature):
	return shape(feature["geometry"])


def _features(ctx):
	return {f["id"]: f for f in ctx.features_of("building")}


# --- footprints -----------------------------------------------------------------------

def test_every_building_built(ctx_parts):
	ctx, parts = ctx_parts
	render = _by_id(parts, "Buildings")
	collision = _by_id(parts, "BuildingCollision")
	assert set(render) == set(_features(ctx)) == set(collision)
	assert ctx.stats["buildings"]["count"] == len(render)
	assert ctx.stats["buildings"]["skipped"] == 0


def test_roof_covers_exact_footprint(ctx_parts):
	"""The roof (collision top, and the drawn roof + parapet cap) covers the source
	footprint's area within 0.5 %, holes and concave corners included."""
	ctx, parts = ctx_parts
	feats = _features(ctx)
	for fid, part in _by_id(parts, "BuildingCollision").items():
		src = _source_polygon(feats[fid])
		n, area = _face_normals(part)
		top = part.vertices[part.faces][:, :, 2].min(axis=1)
		ztop = part.vertices[:, 2].max()
		up = (n[:, 2] > 0.99) & (np.abs(top - ztop) < 1e-6)
		assert abs(area[up].sum() - src.area) <= 0.005 * src.area, fid
	for fid, part in _by_id(parts, "Buildings").items():
		if feats[fid]["props"]["building"] == "roof":
			continue
		src = _source_polygon(feats[fid])
		plan = B.make_plan(ctx, B.Settings.from_ctx(ctx), feats[fid], B._polygons(feats[fid]["geometry"]))
		n, area = _face_normals(part)
		zs = part.vertices[part.faces][:, :, 2]
		roof = (part.face_materials == 1) & (n[:, 2] > 0.99)
		cap = (part.face_materials == 0) & (n[:, 2] > 0.99) & (np.abs(zs - plan.z_top).max(axis=1) < 1e-6)
		assert abs(area[roof | cap].sum() - src.area) <= 0.005 * src.area, fid


def test_holes_are_kept(ctx_parts):
	ctx, parts = ctx_parts
	part = _by_id(parts, "Buildings")["way/31"]  # courtyard 38..46 x 0..10
	tri = part.vertices[part.faces]
	n, _ = _face_normals(part)
	up = n[:, 2] > 0.99
	centre = Point(42.0, 5.0)
	for t in tri[up]:
		assert not Polygon(t[:, :2]).buffer(-1e-6).contains(centre)
	# Walls face into the courtyard.
	wall_c = tri.mean(axis=1)
	inward = [(c, nn) for c, nn in zip(wall_c, n) if abs(nn[2]) < 0.01 and 38 <= c[0] <= 46 and 0 <= c[1] <= 10]
	assert len(inward) >= 4 * 4 * 2
	for c, nn in inward:
		to_centre = np.array([42.0 - c[0], 5.0 - c[1]])
		assert np.dot(to_centre, nn[:2]) > 0


def test_clean_ring_only_drops_redundant_vertices():
	ring = [[0, 0], [5, 0.02], [5.1, 0.0], [10, 0.01], [10, 6], [10.03, 6.05], [10, 10], [0, 10], [0, 0]]
	poly = B.clean_polygon(Polygon(ring))
	assert len(poly.exterior.coords) - 1 == 4
	assert abs(poly.area - Polygon(ring).area) <= 0.005 * Polygon(ring).area
	concave = Polygon(L_SHAPE)
	assert len(B.clean_polygon(concave).exterior.coords) == len(L_SHAPE)


def test_walls_follow_the_outline_and_face_out(ctx_parts):
	ctx, parts = ctx_parts
	feats = _features(ctx)
	for name in ("Buildings", "BuildingCollision"):
		for fid, part in _by_id(parts, name).items():
			src = _source_polygon(feats[fid])
			n, area = _face_normals(part)
			centres = part.vertices[part.faces].mean(axis=1)
			walls = (np.abs(n[:, 2]) < 0.01) & (area > 1e-4)
			checked = 0
			for c, nn in zip(centres[walls], n[walls]):
				if src.exterior.distance(Point(c[0], c[1])) > 1e-3 and \
						all(r.distance(Point(c[0], c[1])) > 1e-3 for r in src.interiors):
					continue  # parapet inner faces, balconies, posts
				out = Point(c[0] + nn[0] * 0.1, c[1] + nn[1] * 0.1)
				inside = Point(c[0] - nn[0] * 0.1, c[1] - nn[1] * 0.1)
				assert not src.contains(out) and src.contains(inside), (name, fid, c)
				checked += 1
			assert checked > 0 or feats[fid]["props"]["building"] == "roof", (name, fid)


def test_roofs_face_up(ctx_parts):
	_ctx, parts = ctx_parts
	for part in _by_id(parts, "Buildings").values():
		n, _ = _face_normals(part)
		assert (n[part.face_materials == 1][:, 2] > 0.99).all()


def test_chunk_key_is_centroid_chunk(ctx_parts):
	ctx, parts = ctx_parts
	feats = _features(ctx)
	size = ctx.config.chunk_size_m
	for part in parts:
		c = _source_polygon(feats[part.feature_ids[0]]).centroid
		assert part.chunk_key == (math.floor(c.x / size), math.floor(c.y / size))


# --- heights and levels ---------------------------------------------------------------

@pytest.mark.parametrize("span,levels,expect", [
	(15.6, 5, (5, 3.0, 0.6)),
	(15.6, None, (5, 3.0, 0.6)),
	(15.0, 5, (5, (15.0 - 0.6) / 5, 0.6)),     # exact multiple: storeys shrink a little for the parapet
	(12.0, None, (4, (12.0 - 0.6) / 4, 0.6)),
	(16.0, 4, (4, 3.85, 0.6)),                  # tall storeys: the level count stays 4
	(7.3, None, (2, 3.0, 1.3 - 0.0)),           # 7.3 / 3 -> 2 levels, 1.3 band is too much -> stretched
	(2.6, 1, (1, 2.6 - 0.6, 0.6)),
])
def test_level_layout(span, levels, expect):
	got = B.level_layout(span, levels, 3.0, 0.6)
	assert got[0] == expect[0]
	assert got[0] * got[1] + got[2] == pytest.approx(span)
	assert B.BAND_MIN - 1e-9 <= got[2] <= B.BAND_MAX + 1e-9
	if expect[2] <= B.BAND_MAX:
		assert got[1] == pytest.approx(expect[1])
		assert got[2] == pytest.approx(expect[2])


def test_height_from_ground_mean(ctx_parts):
	ctx, parts = ctx_parts
	feats = _features(ctx)
	s = B.Settings.from_ctx(ctx)
	for fid, part in _by_id(parts, "BuildingCollision").items():
		f = feats[fid]
		top = part.vertices[:, 2].max()
		assert top == pytest.approx(f["ground"]["mean"] + f["props"]["height"], abs=1e-6), fid
		bottom = part.vertices[:, 2].min()
		if f["props"]["min_height"]:
			assert bottom == pytest.approx(f["ground"]["mean"] + f["props"]["min_height"], abs=1e-6)
		elif f["props"]["building"] != "roof":
			assert bottom <= f["ground"]["min"] - s.foundation + 1e-6
			# Never above the drawn terrain under the outline.
			ring = np.asarray(_source_polygon(f).exterior.coords)
			assert bottom <= ctx.terrain.height_at(ring[:, 0], ring[:, 1]).min() - s.foundation + 1e-6


def test_level_count_in_facade(ctx_parts):
	"""Each bay has exactly one quad per level: the storey modules of a 5-level building
	appear in 5 rows."""
	ctx, parts = ctx_parts
	part = _by_id(parts, "Buildings")["way/30"]  # 5 levels, 25 x 20 m, flat-sided
	f = _features(ctx)["way/30"]
	plan = B.make_plan(ctx, B.Settings.from_ctx(ctx), f, B._polygons(f["geometry"]))
	assert plan.levels == 5
	zs = part.vertices[part.faces][:, :, 2]
	n, _ = _face_normals(part)
	walls = np.abs(n[:, 2]) < 0.01
	z_rows = sorted({round(float(z), 4) for z in zs[walls].min(axis=1)})
	for lv in range(5):
		assert round(plan.z_base + lv * plan.level_h, 4) in z_rows


def test_estimated_flags_reach_stats(ctx_parts):
	ctx, _parts = ctx_parts
	st = ctx.stats["buildings"]
	assert st["estimated_height_ids"] == ["way/901"]
	assert st["estimated"] == {"height": 1, "levels": 1}
	assert st["height_sources"]["estimated:type_default"] == 1


# --- facade modules and UVs -----------------------------------------------------------

def _atlas_rects():
	return [pt.module_uv_rect(name, inset=0.0) for name in pt.FACADE_MODULES]


def test_uvs_inside_one_atlas_module(ctx_parts):
	_ctx, parts = ctx_parts
	rects = np.array(_atlas_rects())
	eps = 1e-9
	for part in _by_id(parts, "Buildings").values():
		facade = part.face_materials == 0
		tri_uv = part.uvs[part.faces[facade]]
		lo = tri_uv.min(axis=1)
		hi = tri_uv.max(axis=1)
		inside = ((lo[:, None, 0] >= rects[None, :, 0] - eps) & (lo[:, None, 1] >= rects[None, :, 1] - eps)
			& (hi[:, None, 0] <= rects[None, :, 2] + eps) & (hi[:, None, 1] <= rects[None, :, 3] + eps))
		assert inside.any(axis=1).all(), part.feature_ids
		assert part.uvs.shape == (len(part.vertices), 2)
		assert np.isfinite(part.uvs).all() and np.isfinite(part.vertices).all()


def _modules_of(part):
	"""Atlas module names used by the facade faces."""
	names = []
	for name in pt.FACADE_MODULES:
		u0, v0, u1, v1 = pt.module_uv_rect(name, inset=0.0)
		uv = part.uvs[part.faces[part.face_materials == 0]].mean(axis=1)
		if ((uv[:, 0] > u0) & (uv[:, 0] < u1) & (uv[:, 1] > v0) & (uv[:, 1] < v1)).any():
			names.append(name)
	return names


def test_shop_and_entrance_rules(ctx_parts):
	_ctx, parts = ctx_parts
	render = _by_id(parts, "Buildings")
	# way/30 faces the secondary road (main): shops; every apartment has one entrance.
	m30 = _modules_of(render["way/30"])
	assert any(n.startswith("shop_") for n in m30)
	assert sum(1 for n in m30 if n.endswith("/entrance")) == 1
	# way/900 has a shop tag.
	assert any(n.startswith("shop_") for n in _modules_of(render["way/900"]))
	# way/32 is on a residential street only: an entrance and windows, no shops.
	m32 = _modules_of(render["way/32"])
	assert not any(n.startswith("shop_") for n in m32)
	assert any(n.endswith("/entrance") for n in m32)
	# Unfinished / garages / canopy use their own modules.
	assert "unfinished" in _modules_of(render["way/904"])
	assert all(not n.endswith("/window_net") for n in _modules_of(render["way/905"]))


def test_one_plaster_colour_per_building(ctx_parts):
	_ctx, parts = ctx_parts
	for fid, part in _by_id(parts, "Buildings").items():
		colours = {n.split("/")[0] for n in _modules_of(part) if "/" in n and not n.startswith("trim")}
		assert len(colours) <= 1, (fid, colours)


def test_short_edges_are_plain(ctx_parts):
	ctx, parts = ctx_parts
	part = _by_id(parts, "Buildings")["way/902"]
	f = _features(ctx)["way/902"]
	polys = B._polygons(f["geometry"])
	edges = B._edges(polys, B.Settings.from_ctx(ctx))
	short = [e for e in edges if e.length < B.SHORT_EDGE_M]
	assert short, "fixture should have a short edge"
	n, _ = _face_normals(part)
	centres = part.vertices[part.faces].mean(axis=1)
	plain = {pt.module_uv_rect(c + s, 0.0) for c in pt.COLOUR_NAMES for s in ("/wall", "/ground_wall")}
	plain |= {pt.module_uv_rect("plinth", 0.0), pt.module_uv_rect("trim/coping", 0.0)}
	for e in short:
		seg = LineString([tuple(e.a), tuple(e.b)])
		on_edge = [i for i, c in enumerate(centres) if seg.distance(Point(c[0], c[1])) < 1e-3
			and abs(n[i, 2]) < 0.01 and np.dot(n[i, :2], e.normal) > 0.99]
		assert on_edge
		for i in on_edge:
			uv = part.uvs[part.faces[i]].mean(axis=0)
			assert any(r[0] < uv[0] < r[2] and r[1] < uv[1] < r[3] for r in plain)


def test_low_poly_budget(ctx_parts):
	ctx, parts = ctx_parts
	st = ctx.stats["buildings"]
	assert st["avg_triangles_per_building"] < 800
	for part in _by_id(parts, "BuildingCollision").values():
		assert part.triangle_count() < 200
		assert part.uvs is None and part.materials == []


def test_part_contract(ctx_parts):
	_ctx, parts = ctx_parts
	for part in parts:
		assert part.object_name in ("Buildings", "BuildingCollision")
		assert part.faces.dtype.kind == "i" and part.faces.min() >= 0 and part.faces.max() < len(part.vertices)
		if part.object_name == "Buildings":
			assert part.materials == ["M_MapFacade", "M_MapRoof"]
			assert set(part.materials) <= set(common.MATERIALS)
			assert len(part.face_materials) == len(part.faces)


def test_deterministic():
	def run():
		ctx = make_context("sloped")
		ctx.features = sorted(ctx.features + copy.deepcopy(EXTRA), key=lambda f: f["id"])
		return B.build(ctx), ctx.stats["buildings"]
	(a, sa), (b, sb) = run(), run()
	assert sa == sb
	assert len(a) == len(b)
	for p, q in zip(a, b):
		assert p.feature_ids == q.feature_ids and p.chunk_key == q.chunk_key
		assert np.array_equal(p.vertices, q.vertices) and np.array_equal(p.faces, q.faces)
		if p.uvs is not None:
			assert np.array_equal(p.uvs, q.uvs) and np.array_equal(p.face_materials, q.face_materials)


def test_seed_changes_look_not_shape():
	a = make_context("flat")
	b = make_context("flat", seed=2)
	pa = _by_id(B.build(a), "BuildingCollision")
	pb = _by_id(B.build(b), "BuildingCollision")
	for fid in pa:
		assert np.array_equal(pa[fid].vertices, pb[fid].vertices)


def test_no_ground_or_roads_still_builds():
	ctx = make_context("flat")
	ctx.terrain = None
	ctx.features = [f for f in ctx.features if f["kind"] == "building"]
	for f in ctx.features:
		f.pop("ground", None)
	parts = B.build(ctx)
	assert len(parts) == 2 * len(ctx.features)


# --- textures and materials -----------------------------------------------------------

def test_atlas_layout_fits_and_does_not_overlap():
	occupied = np.zeros((pt.FACADE_SIZE, pt.FACADE_SIZE), int)
	for name, (x, y, w, h) in pt.FACADE_MODULES.items():
		assert 0 <= x and 0 <= y and x + w <= pt.FACADE_SIZE and y + h <= pt.FACADE_SIZE, name
		if not name.startswith("trim/"):
			occupied[y:y + h, x:x + w] += 1
	assert occupied.max() == 1
	for name in pt.TREE_PARTS:
		u0, v0, u1, v1 = pt.tree_uv_rect(name)
		assert 0 <= u0 < u1 <= 1 and 0 <= v0 < v1 <= 1


def test_paint_textures_writes_everything(tmp_path):
	written = pt.run(tmp_path / "tex", tmp_path / "mat")
	names = {p.name for p in written}
	for mat in common.MATERIALS:
		assert mat + ".tres" in names
		tex = pt.MATERIAL_TEXTURES[mat]
		assert tex + ".png" in names and tex + ".png.import" in names
		text = (tmp_path / "mat" / (mat + ".tres")).read_text()
		assert 'resource_name = "%s"' % mat in text
		assert ("retro_model" in text) == (mat in pt.MODEL_MATERIALS)
	from PIL import Image
	for p in written:
		if p.suffix == ".png":
			im = Image.open(p)
			assert im.width == im.height and im.width <= 256 and im.width & (im.width - 1) == 0
			assert "mipmaps/generate=true" in p.with_name(p.name + ".import").read_text()
	# Deterministic bytes.
	again = pt.run(tmp_path / "tex2", tmp_path / "mat2")
	for p, q in zip(written, again):
		assert p.read_bytes() == q.read_bytes()
