import sys
from pathlib import Path

import numpy as np
import pytest
import shapely
from shapely.geometry import Point, Polygon, box

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from fixtures.synthetic import PlaneSampler, make_context  # noqa: E402
from mapgen.geometry import ground  # noqa: E402


def _tri_area(v, f):
	t = v[f]
	return 0.5 * np.abs((t[:, 1, 0] - t[:, 0, 0]) * (t[:, 2, 1] - t[:, 0, 1]) - (t[:, 1, 1] - t[:, 0, 1]) * (t[:, 2, 0] - t[:, 0, 0]))


def test_drape_covers_the_polygon_with_holes_on_a_plane():
	poly = Polygon([(0.3, 0.7), (37.1, 2.2), (30.0, 25.5), (5.0, 19.0)], [[(10, 8), (14, 8), (14, 12), (10, 12)]])
	s = PlaneSampler(0.1, -0.05, 3.0)
	v, f = ground.drape(poly, 0.0, 0.0, 4.0, s, 0.03)
	assert _tri_area(v, f).sum() == pytest.approx(poly.area, rel=1e-9)
	np.testing.assert_allclose(v[:, 2], s.height_at(v[:, 0], v[:, 1]) + 0.03, atol=1e-12)
	# Normals up, nothing inside the hole.
	t = v[f]
	assert np.all(np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])[:, 2] > 0)
	cen = t.mean(axis=1)
	assert not shapely.contains_xy(box(10, 8, 14, 12), cen[:, 0], cen[:, 1]).any()


def test_drape_follows_terrain_triangles_exactly():
	ctx = make_context("grid")
	g = ctx.terrain
	poly = Point(13.7, -21.1).buffer(17.3)
	v, f = ground.drape(poly, g.x0, g.y0, g.step, g, 0.03)
	np.testing.assert_allclose(v[:, 2], g.height_at(v[:, 0], v[:, 1]) + 0.03, atol=1e-9)
	# Each draped triangle lies inside one terrain triangle: the terrain is linear
	# over it, so the surface at the centroid and edge midpoints matches too.
	t = v[f]
	for pts in (t.mean(axis=1), (t[:, 0] + t[:, 1]) / 2, (t[:, 1] + t[:, 2]) / 2):
		np.testing.assert_allclose(pts[:, 2], g.height_at(pts[:, 0], pts[:, 1]) + 0.03, atol=1e-9)
	assert _tri_area(v, f).sum() == pytest.approx(poly.area, rel=1e-9)


@pytest.fixture(scope="module")
def built():
	ctx = make_context("grid")
	parts = ground.build(ctx)
	return ctx, parts


def test_roads_join_without_gaps(built):
	ctx, _ = built
	roads = ctx.ground_layers["roads"]
	# T-junction (way/2 ends on way/1's centreline) and the bend shared by way/2 and way/3.
	assert roads.contains(Point(20, -20).buffer(4.9))
	assert roads.contains(Point(20, 40).buffer(3.1))
	# The curved road way/4 meets the main road.
	assert roads.contains(Point(-20, -20).buffer(3.1))
	# Roads are one connected piece except the separate ones: way/1-4 all connect.
	assert roads.geom_type == "Polygon"
	# Dead ends keep flat caps: nothing beyond the end of way/3.
	assert not roads.contains(Point(60.5, 90.5))


def test_centrelines_are_preserved(built):
	ctx, _ = built
	roads = ctx.ground_layers["roads"]
	for fid, line, hw in ctx.ground_layers["road_lines"]:
		clipped = line.intersection(ctx.area)
		assert roads.buffer(1e-6).contains(clipped), fid


def test_tunnels_are_skipped_with_a_warning(built):
	ctx, _ = built
	assert ctx.stats["ground"]["roads_skipped_tunnel"] == 1
	assert any("way/5" in w and "tunnel" in w for w in ctx.warnings)
	assert not ctx.ground_layers["roads"].intersects(Point(85, -70))


def test_layers_do_not_overlap_and_avoid_buildings(built):
	ctx, _ = built
	gl = ctx.ground_layers
	names = ["roads", "sidewalks", "pedestrian", "paths", "plazas", "green"]
	for a in range(len(names)):
		for b in range(a + 1, len(names)):
			inter = gl[names[a]].intersection(gl[names[b]]).area
			assert inter < 1e-2, (names[a], names[b], inter)  # sub-mm snapping along shared edges
	for name in ("sidewalks", "plazas", "green"):
		assert gl[name].intersection(gl["buildings"]).area < 1e-2
	# Park boundary preserved exactly where nothing covers it (west edge x = -90).
	assert gl["green"].contains(Point(-89.9, -60.0))
	assert not gl["green"].contains(Point(-90.1, -60.0))
	# The park's hole stays a hole.
	assert not gl["green"].intersects(Point(-12, -45))


def test_sidewalks_follow_the_sidewalk_tags(built):
	ctx, _ = built
	sw = ctx.ground_layers["sidewalks"]
	# way/1 both sides (width 10 -> band 5..7 m off the centreline).
	assert sw.contains(Point(-80, -20 + 6)) and sw.contains(Point(-80, -20 - 6))
	# way/4 sidewalk=no; way/3 sidewalk=right only (right of (20,40)->(60,90) is south-east).
	d = np.array([40.0, 50.0]) / np.hypot(40, 50)
	mid = np.array([40.0, 65.0])
	right = mid + np.array([d[1], -d[0]]) * 4.25
	left = mid - np.array([d[1], -d[0]]) * 4.25
	assert sw.contains(Point(*right)) and not sw.contains(Point(*left))
	st = ctx.stats["ground"]
	assert st["sidewalk_roads"] == 3 and st["sidewalk_roads_assumed"] == 1
	assert "not from OSM" in st["estimated"]["sidewalks"]


def test_parts_lift_correctly(built):
	ctx, parts = built
	g = ctx.terrain
	cfg = ctx.config
	for p in parts:
		top = p.vertices
		if p.object_name in ("Sidewalks", "SidewalkCollision"):
			continue
		off = {"Roads": cfg.roads.surface_offset_m, "Paths": cfg.roads.surface_offset_m, "Green": ground.AREA_OFFSET_M}[p.object_name]
		np.testing.assert_allclose(top[:, 2], g.height_at(top[:, 0], top[:, 1]) + off, atol=1e-9)
		assert p.uvs is not None and p.uvs.shape == (len(top), 2)
		assert p.chunk_key is None


def test_curbs_are_vertical_outward_and_climbable(built):
	ctx, parts = built
	g = ctx.terrain
	curb = ctx.config.roads.curb_height_m
	assert curb <= 0.10
	sw = ctx.ground_layers["sidewalks"]
	n_walls = 0
	for p in parts:
		if p.object_name != "Sidewalks":
			continue
		mats = np.asarray(p.materials)[p.face_materials]
		top = p.faces[mats == "M_MapSidewalk"]
		walls = p.faces[mats == "M_MapCurb"]
		tv = p.vertices[np.unique(top)]
		np.testing.assert_allclose(tv[:, 2], g.height_at(tv[:, 0], tv[:, 1]) + curb, atol=1e-9)
		t = p.vertices[walls]
		if not len(t):
			continue
		n_walls += len(t)
		n = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
		assert np.all(np.abs(n[:, 2]) < 1e-9 * np.maximum(1, np.abs(n).max(axis=1)))
		# Outward: a point just in front of the face is NOT inside the sidewalk.
		nn = n[:, :2] / np.linalg.norm(n[:, :2], axis=1, keepdims=True)
		c = t.mean(axis=1)[:, :2]
		front = c + nn * 0.005
		back = c - nn * 0.005
		inside_front = shapely.contains_xy(sw, front[:, 0], front[:, 1])
		inside_back = shapely.contains_xy(sw, back[:, 0], back[:, 1])
		assert not inside_front.any() and inside_back.all()
	assert n_walls > 0
	assert any(p.object_name == "SidewalkCollision" for p in parts)


def test_parts_are_within_one_chunk_and_list_feature_ids(built):
	ctx, parts = built
	S = ctx.config.chunk_size_m
	for p in parts:
		v = p.vertices
		i = np.floor((v[:, 0].min() + 1e-6) / S), np.floor((v[:, 0].max() - 1e-6) / S)
		j = np.floor((v[:, 1].min() + 1e-6) / S), np.floor((v[:, 1].max() - 1e-6) / S)
		assert i[0] == i[1] and j[0] == j[1]
		if p.object_name == "Roads":
			assert p.feature_ids and all(fid.startswith("way/") for fid in p.feature_ids)


def test_flat_and_sloped_samplers_work():
	for kind in ("flat", "sloped"):
		ctx = make_context(kind)
		parts = ground.build(ctx)
		assert sum(len(p.faces) for p in parts if p.object_name == "Roads") > 100
