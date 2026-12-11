"""Roads vs buildings: estimated widths fitted to the street space (process), estimated
surfaces clipped at the facades (ground), sidewalks to the wall, hidden party walls and
balcony checks (buildings), and validate's road_building_overlap check."""

from __future__ import annotations

import copy
import sys
from pathlib import Path

import numpy as np
import pytest
import shapely
from shapely.geometry import LineString, Point, box, mapping

TESTS = Path(__file__).resolve().parent
sys.path.insert(0, str(TESTS))
sys.path.insert(0, str(TESTS.parent))

from fixtures.synthetic import make_config, make_context  # noqa: E402
from mapgen import process  # noqa: E402
from mapgen.geometry import buildings as B  # noqa: E402
from mapgen.geometry import ground  # noqa: E402


# ---------------------------------------------------------------- process: width fitting

def _road(fid="way/1", coords=((0.0, 0.0), (60.0, 0.0)), width=6.5, source="estimated:class_default",
		sidewalk="unknown", highway="residential"):
	return {"id": fid, "kind": "road", "_geom": LineString(coords), "estimated": ["width"] if source.startswith("est") else [],
		"props": {"highway": highway, "width": width, "width_source": source, "sidewalk": sidewalk, "tunnel": False}}


def _bld(fid, x0, y0, x1, y1, btype="yes", min_height=0.0):
	return {"id": fid, "kind": "building", "_geom": box(x0, y0, x1, y1), "estimated": [],
		"props": {"building": btype, "min_height": min_height}}


def _fit(features, **cfg):
	stats = process.fit_road_widths(features, make_config(**{f"roads__{k}": v for k, v in cfg.items()}))
	return features[0]["props"], stats


def test_narrow_street_is_fitted_and_recorded():
	# Facades 3 m either side of the centreline: 2.8 m free each side, 1 m kept for each sidewalk.
	p, st = _fit([_road(), _bld("way/10", -5, 3, 65, 13), _bld("way/11", -5, -13, 65, -3)])
	assert p["width"] == pytest.approx(3.6) and p["width_left"] == pytest.approx(1.8) and p["width_right"] == pytest.approx(1.8)
	assert p["width_source"] == "estimated:fitted_to_buildings"
	assert p["width_unfitted"] == 6.5 and p["width_unfitted_source"] == "estimated:class_default"
	assert p["width_fit"]["clearance_left_m"] == pytest.approx(3.0, abs=0.01)
	assert p["width_fit"]["clearance_right_m"] == pytest.approx(3.0, abs=0.01)
	assert st["fitted"] == st["narrowed"] == 1 and st["at_min_width"] == 0


def test_off_centre_centreline_shifts_into_the_free_side():
	# Facade 2 m to the left, 6 m to the right: the surface reaches 0.8 m left, 4.8 m right.
	p, _ = _fit([_road(), _bld("way/10", -5, 2, 65, 12), _bld("way/11", -5, -16, 65, -6)])
	assert (p["width_left"], p["width_right"]) == (pytest.approx(0.8), pytest.approx(4.8))
	assert p["width"] == pytest.approx(5.6)
	# One side open: the estimate is kept, shifted away from the facade.
	p, st = _fit([_road(), _bld("way/10", -5, 2.5, 65, 12)])
	assert p["width"] == pytest.approx(6.5) and p["width_right"] > p["width_left"]
	assert p["width_left"] == pytest.approx(1.3) and p["width_fit"]["clearance_right_m"] is None
	assert st["shifted_only"] == 1


def test_wide_street_and_real_width_are_untouched():
	p, st = _fit([_road(), _bld("way/10", -5, 7.5, 65, 19), _bld("way/11", -5, -19, 65, -7.5)])
	assert p["width"] == 6.5 and p["width_source"] == "estimated:class_default" and "width_fit" not in p
	assert st["kept_estimate"] == 1
	p, st = _fit([_road(width=9.0, source="osm:width"), _bld("way/10", -5, 2, 65, 12)])
	assert p["width"] == 9.0 and p["width_source"] == "osm:width" and "width_left" not in p
	assert st["real_width"] == 1 and st["fitted"] == 0


def test_lower_bound_and_disabled():
	p, st = _fit([_road(), _bld("way/10", -5, 1.5, 65, 12), _bld("way/11", -5, -12, 65, -1.5)])
	assert p["width"] == pytest.approx(3.0) and p["width_fit"]["at_min_width"] and st["at_min_width"] == 1
	p, _ = _fit([_road(), _bld("way/10", -5, 1.5, 65, 12), _bld("way/11", -5, -12, 65, -1.5)], min_width_m=4.0)
	assert p["width"] == pytest.approx(4.0)
	p, st = _fit([_road(), _bld("way/10", -5, 1.5, 65, 12)], fit_to_buildings=False)
	assert p["width"] == 6.5 and st == {**st, "enabled": False, "fitted": 0}


def test_canopies_raised_parts_and_passages_are_ignored():
	feats = [_road(), _bld("way/10", 10, -4, 20, 4, btype="roof"), _bld("way/11", 25, -4, 35, 4, min_height=4.0),
		_bld("way/12", 40, -6, 50, 6)]   # the centreline runs 10 m through way/12: a passage
	p, st = _fit(feats)
	assert p["width"] == 6.5 and "width_fit" not in p and st["no_buildings_near"] == 1


def test_fit_sides_never_wider_than_the_estimate():
	for fl, fr in ((0.1, 0.1), (2.0, 9.0), (np.inf, 0.3), (5.0, np.inf), (np.inf, np.inf)):
		left, right = process.fit_sides(fl, fr, 6.5, 3.0, 1.0, 1.0)
		assert left >= process.FIT_MIN_SIDE_M - 1e-9 and right >= process.FIT_MIN_SIDE_M - 1e-9
		assert 3.0 - 1e-9 <= left + right <= 6.5 + 1e-9


# ---------------------------------------------------------------- ground: clipping + sidewalks

def _gj(geom):
	m = mapping(geom)
	return {"type": m["type"], "coordinates": m["coordinates"]}


def _gf(fid, kind, geom, props):
	return {"id": fid, "kind": kind, "geometry": _gj(geom), "props": props, "estimated": [],
		"provenance": {"tags": {}}, "ground": {"min": 0.0, "mean": 0.0, "max": 0.0}}


def _ground_ctx():
	ctx = make_context("flat")
	road = {"highway": "residential", "width": 6.5, "width_source": "estimated:class_default", "sidewalk": "unknown",
		"tunnel": False, "bridge": False, "layer": 0}
	ctx.features = [
		_gf("way/1", "road", LineString([(-60, 0), (60, 0)]), dict(road)),
		_gf("way/2", "road", LineString([(-60, 60), (60, 60)]), {**road, "width": 8.0, "width_source": "osm:width",
			"sidewalk": "no"}),
		_gf("way/3", "path", LineString([(-60, -40), (60, -40)]), {"highway": "footway", "width": 2.0,
			"width_source": "estimated:class_default", "area": False}),
		_gf("way/10", "building", box(-10, 2, 10, 12), {"building": "yes", "min_height": 0.0}),        # into way/1
		_gf("way/11", "building", box(20, 6, 40, 16), {"building": "yes", "min_height": 0.0}),         # 0.75 m gap
		_gf("way/12", "building", box(-40, 9, -25, 19), {"building": "yes", "min_height": 0.0}),       # 3.75 m gap
		_gf("way/13", "building", box(-10, 62, 10, 70), {"building": "yes", "min_height": 0.0}),       # into way/2
		_gf("way/14", "building", box(-5, -39.5, 5, -35), {"building": "yes", "min_height": 0.0}),     # into way/3
		_gf("way/15", "building", box(30, -6, 40, -1), {"building": "roof", "min_height": 0.0}),       # canopy
	]
	return ctx


@pytest.fixture(scope="module")
def clipped():
	ctx = _ground_ctx()
	parts = ground.build(ctx)
	return ctx, parts


def test_estimated_roads_never_run_into_a_building(clipped):
	ctx, _ = clipped
	gl = ctx.ground_layers
	b10 = box(-10, 2, 10, 12)
	assert gl["roads"].intersection(b10.buffer(0.19)).area < 1e-3
	assert gl["roads"].contains(Point(0, -3.0)) and gl["roads"].contains(Point(0, 1.5))
	assert gl["roads"].contains(Point(35, -3.0))                 # the canopy does not cut it
	# A real width (osm:width) is kept as mapped: validate reports the conflict.
	assert gl["roads"].intersection(box(-10, 62, 10, 70)).area == pytest.approx(40.0, rel=1e-3)
	# Estimated paths are clipped too.
	assert gl["paths"].intersection(box(-5, -39.5, 5, -35).buffer(0.19)).area < 1e-3
	assert gl["paths"].contains(Point(0, -40.5))
	assert ctx.stats["ground"]["roads_clipped_by_buildings_m2"] > 20


def test_sidewalks_run_to_the_wall_without_slivers(clipped):
	ctx, _ = clipped
	sw = ctx.ground_layers["sidewalks"]
	assert not sw.intersects(Point(0, 1.9))                      # 0.2 m gap road -> wall: no sliver
	assert sw.contains(Point(30, 4.2))                           # the normal band (3.25 .. 5.25 m)
	assert sw.contains(Point(30, 5.8))                           # 0.75 m to the wall: filled
	assert not sw.contains(Point(-32, 7.5))                      # 3.75 m: terrain stays
	assert sw.intersection(box(20, 6, 40, 16)).area < 1e-3
	# No piece narrower than MIN_SIDEWALK_M is left.
	for piece in getattr(sw, "geoms", [sw]):
		assert not piece.buffer(-ground.MIN_SIDEWALK_M / 2 + 0.02).is_empty


def test_no_curb_face_against_a_facade_and_areas_match(clipped):
	ctx, parts = clipped
	for p in parts:
		if p.object_name != "Sidewalks" or p.face_materials is None:
			continue
		curbs = p.vertices[p.faces[p.face_materials == 1]].reshape(-1, 3)
		on_wall = (np.abs(curbs[:, 1] - 6.0) < 0.01) & (curbs[:, 0] > 20.5) & (curbs[:, 0] < 39.5)
		assert not on_wall.any()
	# The junction/no-gap property: draped area == layer polygon area.
	tri = 0.0
	for p in parts:
		if p.object_name == "Roads":
			t = p.vertices[p.faces][:, :, :2]
			e1, e2 = t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]
			tri += 0.5 * np.abs(e1[:, 0] * e2[:, 1] - e1[:, 1] * e2[:, 0]).sum()
	assert tri == pytest.approx(ctx.ground_layers["roads"].area, rel=1e-6)


def test_asymmetric_extents_are_drawn():
	ctx = _ground_ctx()
	ctx.features[0]["props"].update({"width": 5.6, "width_left": 0.8, "width_right": 4.8,
		"width_source": "estimated:fitted_to_buildings"})
	ctx.features = [f for f in ctx.features if f["id"] in ("way/1",)]
	data = ground.collect_layers(ctx)
	roads = data["layers"][0].geom
	assert roads.contains(Point(0, 0.7)) and not roads.contains(Point(0, 0.9))
	assert roads.contains(Point(0, -4.7)) and not roads.contains(Point(0, -4.9))
	sw = data["layers"][1].geom
	assert sw.contains(Point(0, 2.7)) and sw.contains(Point(0, -6.7))


# ---------------------------------------------------------------- buildings: party walls, balconies

def _building(fid, ring, levels, height=None):
	from fixtures.synthetic import _ground
	return {"id": fid, "kind": "building", "geometry": {"type": "Polygon", "coordinates": [ring]},
		"props": {"building": "apartments", "height": height or levels * 3.0 + 0.6, "min_height": 0.0, "levels": levels,
			"height_source": "osm:building:levels"},
		"provenance": {"source": "openstreetmap", "tags": {"building": "apartments"}}, "estimated": [],
		"ground": _ground(ring)}


def _rect(x0, y0, x1, y1):
	return [[x0, y0], [x1, y0], [x1, y1], [x0, y1], [x0, y0]]


def _walls_at_x(part, x, tol=0.01):
	"""Wall quads (vertical faces) lying in the plane x = const."""
	t = part.vertices[part.faces]
	n = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
	vertical = np.abs(n[:, 2]) < 1e-6 * np.maximum(np.linalg.norm(n, axis=1), 1e-12)
	return vertical & np.all(np.abs(t[:, :, 0] - x) < tol, axis=1)


def _span(collision_part):
	z = collision_part.vertices[:, 2]
	return float(z.min()), float(z.max())


def _inside_span(part, x, span):
	"""Wall faces in the plane x lying entirely within the neighbour's vertical span."""
	t = part.vertices[part.faces]
	sel = _walls_at_x(part, x)
	z = t[sel][:, :, 2]
	return z[(z.min(axis=1) >= span[0] - 1e-6) & (z.max(axis=1) <= span[1] + 1e-6)], z


def test_party_walls_are_dropped_only_where_hidden():
	ctx = make_context("flat")
	tall, short = _building("way/500", _rect(-40, 50, -30, 62), 5), _building("way/501", _rect(-30, 50, -18, 62), 2)
	ctx.features = [tall, short]
	parts = {p.feature_ids[0] + p.object_name: p for p in B.build(ctx)}
	st = ctx.stats["buildings"]
	assert st["party_wall_quads_removed"] > 0 and st["party_wall_triangles_removed"] == 2 * st["party_wall_quads_removed"]
	span_tall, span_short = _span(parts["way/500BuildingCollision"]), _span(parts["way/501BuildingCollision"])
	# The tall one keeps its party wall only where it rises above the short neighbour.
	hidden, kept = _inside_span(parts["way/500Buildings"], -30.0, span_short)
	assert len(hidden) == 0 and kept.max() == pytest.approx(span_tall[1])
	# The short one is hidden behind the tall one everywhere.
	hidden, kept = _inside_span(parts["way/501Buildings"], -30.0, span_tall)
	assert len(hidden) == 0
	# Collision prisms are untouched.
	assert _walls_at_x(parts["way/501BuildingCollision"], -30.0).sum() == 2
	# Alone, nothing is dropped.
	ctx2 = make_context("flat")
	ctx2.features = [copy.deepcopy(short)]
	B.build(ctx2)
	assert ctx2.stats["buildings"]["party_wall_quads_removed"] == 0


def test_party_wall_across_a_slit_keeps_one_side():
	ctx = make_context("flat")
	ctx.features = [_building("way/600", _rect(-40, 50, -30, 62), 3), _building("way/601", _rect(-29.8, 50, -18, 62), 3)]
	parts = {p.feature_ids[0] + p.object_name: p for p in B.build(ctx)}
	# Only way/601 (the larger id) drops its wall facing the 0.2 m slit; way/600 keeps its own.
	hidden, _ = _inside_span(parts["way/601Buildings"], -29.8, _span(parts["way/600BuildingCollision"]))
	assert len(hidden) == 0
	hidden, _ = _inside_span(parts["way/600Buildings"], -30.0, _span(parts["way/601BuildingCollision"]))
	assert len(hidden) > 0


def test_balconies_not_low_over_roads_nor_into_buildings():
	poly = box(0, 0, 12, 10)
	plan = B.Plan("way/1", "apartments", "apartment", "cream", -0.5, 0.0, 15.6, 5, 3.0, 0.6, True, 15.6, "x", [])
	env = B.Surroundings.__new__(B.Surroundings)
	env.footprint_ids, env.footprints = ["way/1", "way/2"], [poly, box(0, 10.5, 12, 20)]
	env.footprint_tree = shapely.STRtree(env.footprints)
	env.walkable = box(-5, -5, 20, -0.01)
	shapely.prepare(env.walkable)
	counts = {"balconies_dropped_blocked": 0, "balconies_dropped_low": 0}
	a, c, out = np.array([0.0, 0.0]), np.array([3.0, 0.0]), np.array([0.0, -1.0])
	flat = lambda xs, ys: np.zeros(len(xs))       # noqa: E731
	assert B._balcony_ok(plan, a, c, out, 3.0, env, poly, flat, counts)
	hill = lambda xs, ys: np.full(len(xs), 1.0)  # noqa: E731 - ground 1 m higher: 2 m clearance
	assert not B._balcony_ok(plan, a, c, out, 3.0, env, poly, hill, counts) and counts["balconies_dropped_low"] == 1
	# Towards the neighbour 0.5 m away (north side): blocked.
	assert not B._balcony_ok(plan, np.array([12.0, 10.0]), np.array([9.0, 10.0]), np.array([0.0, 1.0]), 3.0, env, poly,
		flat, counts) and counts["balconies_dropped_blocked"] == 1


# ---------------------------------------------------------------- validate: road_building_overlap

def test_validate_road_building_overlap():
	from fixtures.validate import build
	import tempfile
	from mapgen import common, validate
	with tempfile.TemporaryDirectory() as tmp:
		root = Path(tmp)
		build.build_all(root)
		cfg, _ = build.synthetic_config()
		processed, meshes = root / "work/synthetic/processed", root / "work/synthetic/meshes"

		def run():
			d = validate.MapData("synthetic", processed, meshes, root / "generated_maps/synthetic", cfg=cfg,
				project_root=root / "project")
			return validate.check_road_building_overlap(d)

		c = run()
		assert c.status == "pass", c.message
		assert c.values["buildings_over_tolerance"] == 0
		doc = common.read_json(processed / "features.json")
		road = next(f for f in doc["features"] if f["kind"] == "road" and not f["props"].get("tunnel"))
		line = LineString(road["geometry"]["coordinates"])
		mid = line.interpolate(0.5, normalized=True)
		# A building dropped onto the road (beside the centreline, not a passage) fails...
		fp = box(mid.x - 3, mid.y - 3, mid.x + 3, mid.y + 3).difference(line.buffer(0.6))
		fp = max(getattr(fp, "geoms", [fp]), key=lambda g: g.area)
		bad = {"id": "way/99999", "kind": "building", "geometry": _gj(fp), "props": {"building": "yes", "min_height": 0.0},
			"estimated": [], "provenance": {"tags": {}}, "ground": {"min": 0, "mean": 0, "max": 0}}
		doc["features"].append(bad)
		common.write_json(processed / "features.json", doc)
		c = run()
		assert c.status == "fail" and "way/99999" in c.message
		# ...unless it is a canopy (the street runs under it).
		bad["props"]["building"] = "roof"
		common.write_json(processed / "features.json", doc)
		c = run()
		assert c.status == "pass" and "way/99999" in c.values["excluded_open_below"]
