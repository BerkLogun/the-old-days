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
	assert s == 4.0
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
	ctx = _ctx()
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
	ctx = _ctx(terrain__collision_resolution_m=16.0)
	terrain.build(ctx, bumpy)
	st = ctx.stats["terrain"]["collision"]
	assert st["max_deviation_from_drawn_m"] <= terrain.COLLISION_MAX_DEVIATION_M or st["step_m"] == 4.0
	assert len(st["deviation_by_step_m"]) > 1


def test_simplification_respects_the_tolerance():
	d = dem_arrays()
	flat = dict(d, heights=np.full_like(d["heights"], 2.0))
	ctx = _ctx(terrain__simplify_tolerance_m=0.05)
	grid, _ = terrain.build(ctx, flat)
	assert grid.step > 4.0
	ctx2 = _ctx(terrain__simplify_tolerance_m=0.05)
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
