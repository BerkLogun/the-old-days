import sys
from pathlib import Path

import numpy as np
import pytest
from shapely.geometry import Polygon

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from fixtures.synthetic import AREA, dem_arrays, dem_height, make_config, make_context  # noqa: E402
from mapgen.geometry import terrain  # noqa: E402
from mapgen.meshdata import GenerationContext  # noqa: E402


def _ctx(**overrides):
	return GenerationContext(config=make_config(**overrides), features=[], area=Polygon(AREA))


def _barycentric_height(v, f, xs, ys):
	"""Reference: height of the triangle mesh (v, f) at points, by brute force."""
	out = np.full(len(xs), np.nan)
	t = v[f]
	for k, (x, y) in enumerate(zip(xs, ys)):
		a, b, c = t[:, 0], t[:, 1], t[:, 2]
		det = (b[:, 1] - c[:, 1]) * (a[:, 0] - c[:, 0]) + (c[:, 0] - b[:, 0]) * (a[:, 1] - c[:, 1])
		ok = np.abs(det) > 1e-12
		l1 = np.where(ok, ((b[:, 1] - c[:, 1]) * (x - c[:, 0]) + (c[:, 0] - b[:, 0]) * (y - c[:, 1])) / np.where(ok, det, 1), -1)
		l2 = np.where(ok, ((c[:, 1] - a[:, 1]) * (x - c[:, 0]) + (a[:, 0] - c[:, 0]) * (y - c[:, 1])) / np.where(ok, det, 1), -1)
		l3 = 1 - l1 - l2
		inside = ok & (l1 >= -1e-9) & (l2 >= -1e-9) & (l3 >= -1e-9)
		i = np.nonzero(inside)[0][0]
		out[k] = l1[i] * a[i, 2] + l2[i] * b[i, 2] + l3[i] * c[i, 2]
	return out


def test_height_at_reproduces_the_drawn_triangles():
	ctx = _ctx()
	grid, parts = terrain.build(ctx, dem_arrays())
	mesh = parts[0]
	assert mesh.object_name == "Terrain"
	nflat = 2 * grid.nx * grid.ny
	rng = np.random.default_rng(1)
	xs = rng.uniform(grid.x0, grid.x1, 300)
	ys = rng.uniform(grid.y0, grid.y1, 300)
	# include points exactly on diagonals and grid lines
	xs = np.concatenate([xs, grid.x0 + np.arange(5) * grid.step + 1.3, [grid.x0 + 8.0]])
	ys = np.concatenate([ys, grid.y0 + np.arange(5) * grid.step + 1.3, [grid.y0 + 5.0]])
	ref = _barycentric_height(mesh.vertices, mesh.faces[:nflat], xs, ys)
	np.testing.assert_allclose(grid.height_at(xs, ys), ref, atol=1e-9)


def test_grid_is_anchored_on_the_origin_and_covers_the_area():
	ctx = _ctx()
	grid, _ = terrain.build(ctx, dem_arrays())
	s = grid.step
	assert s == ctx.config.terrain.mesh_resolution_m
	assert grid.x0 % s == 0 and grid.y0 % s == 0
	assert 128 % s == 0  # chunk borders fall on grid lines
	ax0, ay0, ax1, ay1 = ctx.area.bounds
	assert grid.x0 <= ax0 and grid.y0 <= ay0 and grid.x1 >= ax1 and grid.y1 >= ay1


def test_interpolation_adds_no_detail():
	d = dem_arrays()
	# The spline passes through the DEM samples.
	xs = d["x0"] + np.array([3, 5, 7]) * d["dx"]
	ys = d["y0"] + np.array([4, 6, 8]) * d["dy"]
	np.testing.assert_allclose(terrain._interpolate_dem(d, xs, ys), d["heights"][[4, 6, 8], [3, 5, 7]], atol=1e-4)
	# A flat DEM stays exactly flat; a planar DEM stays planar (no noise).
	flat = dict(d, heights=np.full_like(d["heights"], 7.5))
	grid, _ = terrain.build(_ctx(), flat)
	assert np.all(grid.heights == pytest.approx(7.5, abs=1e-5))
	gx, gy = np.meshgrid(d["x0"] + np.arange(13) * 30.0, d["y0"] + np.arange(13) * 30.0)
	plane = dict(d, heights=(0.05 * gx - 0.02 * gy + 3.0).astype(np.float64))
	grid, _ = terrain.build(_ctx(), plane)
	v = grid.vertices()
	np.testing.assert_allclose(v[:, 2], 0.05 * v[:, 0] - 0.02 * v[:, 1] + 3.0, atol=1e-4)


def test_terrain_follows_the_dem_shape():
	grid, _ = terrain.build(_ctx(), dem_arrays())
	v = grid.vertices()
	# Cubic interpolation of a smooth 30 m surface: close to the generating function.
	assert np.max(np.abs(v[:, 2] - dem_height(v[:, 0], v[:, 1]))) < 0.15


def test_collision_is_coarser_but_close_to_the_drawn_surface():
	ctx = _ctx(terrain__mesh_resolution_m=4.0)
	grid, parts = terrain.build(ctx, dem_arrays())
	coll = parts[1]
	assert coll.object_name == "TerrainCollision" and coll.uvs is None
	st = ctx.stats["terrain"]["collision"]
	assert st["step_m"] == 8.0
	dev = st["max_deviation_from_drawn_m"]
	assert dev <= terrain.COLLISION_MAX_DEVIATION_M
	# Measured deviation is the true max: check against dense random samples.
	cgrid = terrain.TerrainGrid(grid.x0, grid.y0, 8.0, grid.heights[::2, ::2])
	rng = np.random.default_rng(2)
	xs = rng.uniform(grid.x0, grid.x1, 20000)
	ys = rng.uniform(grid.y0, grid.y1, 20000)
	assert np.max(np.abs(cgrid.height_at(xs, ys) - grid.height_at(xs, ys))) <= dev + 1e-6


def test_collision_refines_when_too_far_from_the_drawn_surface():
	d = dem_arrays()
	gx, gy = np.meshgrid(d["x0"] + np.arange(13) * 30.0, d["y0"] + np.arange(13) * 30.0)
	bumpy = dict(d, heights=(8.0 * np.sin(gx / 25.0) * np.cos(gy / 21.0)))
	ctx = _ctx(terrain__mesh_resolution_m=4.0, terrain__collision_resolution_m=16.0)
	terrain.build(ctx, bumpy)
	st = ctx.stats["terrain"]["collision"]
	assert st["max_deviation_from_drawn_m"] <= terrain.COLLISION_MAX_DEVIATION_M or st["step_m"] == 4.0
	assert len(st["deviation_by_step_m"]) > 1


def test_simplification_respects_the_tolerance():
	d = dem_arrays()
	flat = dict(d, heights=np.full_like(d["heights"], 2.0))
	ctx = _ctx(terrain__mesh_resolution_m=4.0, terrain__simplify_tolerance_m=0.05)
	grid, _ = terrain.build(ctx, flat)
	assert grid.step > 4.0
	ctx2 = _ctx(terrain__mesh_resolution_m=4.0, terrain__simplify_tolerance_m=0.05)
	grid2, _ = terrain.build(ctx2, d)
	assert ctx2.stats["terrain"]["simplify"]["max_deviation_from_full_m"] <= 0.05
	assert ctx2.stats["terrain"]["collision"]["step_m"] >= grid2.step


def test_skirt_faces_outward_and_goes_down():
	ctx = _ctx()
	grid, parts = terrain.build(ctx, dem_arrays())
	mesh = parts[0]
	nflat = 2 * grid.nx * grid.ny
	sk = mesh.faces[nflat:]
	assert len(sk) == 2 * 2 * (grid.nx + grid.ny)
	t = mesh.vertices[sk]
	n = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
	cx, cy = (grid.x0 + grid.x1) / 2, (grid.y0 + grid.y1) / 2
	c = t.mean(axis=1)
	outward = (c[:, 0] - cx) * n[:, 0] + (c[:, 1] - cy) * n[:, 1]
	assert np.all(outward > 0)
	assert np.all(np.abs(n[:, 2]) < 1e-9)
	assert mesh.vertices[:, 2].min() == pytest.approx(grid.heights.min() - 2.0, abs=0.5)
	# Top surface normals point up.
	tt = mesh.vertices[mesh.faces[:nflat]]
	assert np.all(np.cross(tt[:, 1] - tt[:, 0], tt[:, 2] - tt[:, 0])[:, 2] > 0)


def test_make_context_grid_sampler():
	ctx = make_context("grid")
	assert isinstance(ctx.terrain, terrain.TerrainGrid)


# --- ground filter (DSM -> ground model) ----------------------------------------------

DX, DY = 24.27, 30.83   # the Copernicus GLO-30 cell at Izmir


def _raster(fn, rows=40, cols=50):
	yy, xx = np.mgrid[0:rows, 0:cols]
	return fn(xx * DX, yy * DY), xx * DX, yy * DY


def _interior(a, cells=8):
	return a[cells:-cells, cells:-cells]


def test_ground_filter_keeps_slopes_and_broad_valleys():
	plane, x, y = _raster(lambda x, y: 0.06 * x - 0.03 * y + 5.0)
	g, info = terrain.ground_filter(plane, DX, DY)
	assert info["applied"] and info["opening_radius_m"] == terrain.GROUND_OPENING_RADIUS_M
	np.testing.assert_allclose(g, plane, atol=1e-6)  # up to the raster's edge
	# a valley 600 m across (wider than the disc) keeps its depth within a few cm
	cx = x.max() / 2
	valley = 20.0 * ((x - cx) / 600.0) ** 2
	g, _ = terrain.ground_filter(valley, DX, DY)
	assert np.abs(_interior(g) - _interior(valley)).max() < 0.25


def test_ground_filter_removes_building_and_tree_bumps():
	base, x, y = _raster(lambda x, y: 0.05 * x)
	dsm = base.copy()
	# a block of flats (~50 x 60 m, +12 m) and a grove (~30 m, +8 m) as the DSM sees them
	dsm += 12.0 * ((np.abs(x - 500) < 26) & (np.abs(y - 600) < 31))
	dsm += 8.0 * ((np.abs(x - 800) < 13) & (np.abs(y - 450) < 16))
	g, info = terrain.ground_filter(dsm, DX, DY)
	assert np.abs(_interior(g) - _interior(base)).max() < 0.15
	assert info["lowered_max_m"] > 7.5 and info["cells_lowered_over_1m"] >= 5
	# the opening never raises a cell; the smoothing only rounds slope breaks
	assert info["raised_max_m"] < 0.05


def test_ground_filter_is_deterministic_and_row_order_free():
	rng = np.random.default_rng(5)
	dsm = rng.normal(0, 2.0, (30, 35)).cumsum(axis=1) * 0.3
	a, ia = terrain.ground_filter(dsm, DX, DY)
	b, ib = terrain.ground_filter(dsm.copy(), DX, DY)
	assert np.array_equal(a, b) and ia == ib
	flipped, _ = terrain.ground_filter(dsm[::-1], DX, DY)
	np.testing.assert_allclose(flipped[::-1], a, atol=1e-9)


def test_ground_filter_takes_the_facets_out_of_the_drawn_surface():
	"""A noisy DSM (per-cell +-1.5 m) drawn through the 4 m spline shows 30 m facets and
	steep pitches; after the filter the slope and the slope change between neighbouring
	4 m cells are small."""
	rng = np.random.default_rng(2)
	dsm, x, y = _raster(lambda x, y: 0.05 * x + 0.02 * y, rows=24, cols=30)
	dsm = dsm + rng.uniform(0.0, 3.0, dsm.shape)

	def surface(h):
		dem = {"heights": h, "x0": 0.0, "y0": 0.0, "dx": DX, "dy": DY}
		xs, ys = np.meshgrid(np.arange(200.0, 500.0, 4.0), np.arange(200.0, 500.0, 4.0))
		z = terrain._interpolate_dem(dem, xs.ravel(), ys.ravel()).reshape(xs.shape)
		gy, gx = np.gradient(z, 4.0)
		slope = np.degrees(np.arctan(np.hypot(gx, gy)))
		bend = np.abs(np.diff(gx, axis=1)).max()
		return slope.max(), bend
	raw_slope, raw_bend = surface(dsm)
	g, _ = terrain.ground_filter(dsm, DX, DY)
	slope, bend = surface(g)
	assert slope < 5.0 < raw_slope
	assert bend < 0.2 * raw_bend


def test_ground_filter_without_parameters_or_data():
	dsm = np.arange(12.0).reshape(3, 4)
	g, info = terrain.ground_filter(dsm, DX, DY, radius_m=0.0, sigma_m=0.0)
	assert np.array_equal(g, dsm) and info["applied"]
	g, info = terrain.ground_filter(np.zeros((1, 5)), DX, DY)
	assert not info["applied"]


def test_default_grid_collision_is_the_drawn_surface():
	"""Default 8 m render grid = the 8 m collision grid: the player walks on the drawn triangles."""
	ctx = _ctx()
	grid, parts = terrain.build(ctx, dem_arrays())
	st = ctx.stats["terrain"]["collision"]
	assert grid.step == st["step_m"] == ctx.config.terrain.collision_resolution_m
	assert st["max_deviation_from_drawn_m"] == 0.0
