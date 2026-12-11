"""DEM -> terrain mesh, its collision twin and the exact TerrainSampler.

The processed DEM (`terrain.npz`, ~30 m native spacing, heights relative to the
map's vertical origin) is interpolated with a cubic spline (interpolating: it
passes through every DEM sample, adds no noise or detail) onto a square grid of
`terrain.mesh_resolution_m` anchored at the local origin, so chunk borders
(multiples of `chunk_size_m`) fall on grid lines whenever the resolution divides
the chunk size.

Every grid cell is split by its SW->NE diagonal into two triangles:
	lower-right (SW, SE, NE) where u >= v, upper-left (SW, NE, NW) where u < v
(u, v = position inside the cell in [0, 1], east and north). `TerrainGrid.height_at`
evaluates exactly that piecewise-linear surface, so anything lifted with it sits on
the drawn triangles.

Collision (`TerrainCollision`) uses a grid whose step is a power-of-two multiple of
the render step, with vertices SUBSAMPLED from the render grid (so collision
vertices lie on the drawn surface). Because the cells are square and the diagonals
are the same family, the max vertical difference between the two piecewise-linear
surfaces is attained at render vertices; it is measured exactly and the collision
step is halved until it is <= COLLISION_MAX_DEVIATION_M.

Ground filter (`ground_filter`, run by the process stage on the native DEM raster
before anything samples it): Copernicus GLO-30 is a DSM - each ~24 x 31 m cell
holds the top of whatever covers it (roofs, tree crowns) mixed with the street
between them. In Buca that leaves bumps of 1-7 m wherever a block of flats or a
grove stands (mapped or not), so roads draped on it ride over humps and the dirt
between them rises as ramps. The filter is a morphological ground model:
	1. grey OPENING with a disc of GROUND_OPENING_RADIUS_M (erosion then dilation):
	   removes every bump narrower than the disc (buildings, blocks, groves) and keeps
	   planes, valleys and slopes exactly (a plane opened by a disc is the plane);
	   it never raises a cell.
	2. Gaussian smoothing with sigma GROUND_SMOOTH_SIGMA_M: removes the opening's
	   flat plateaus/kinks and the DSM's per-cell noise, so the 4 m cubic spline
	   below has no visible 30 m facets.
Deterministic (scipy.ndimage, fixed parameters), on the raster in metres
(`dx_m`, `dy_m`), so it works for any row order. Not a true DTM (no lidar): a
hilltop narrower than the disc is flattened by at most its own convexity (a few
cm at Buca's curvature). FABDEM (Copernicus with buildings and forests removed by
machine learning) would be a better source but is CC BY-NC-SA 4.0
(non-commercial) - not used.

Simplification (`terrain.simplify_tolerance_m` > 0): the render step is coarsened
globally (power-of-two multiples) as long as the coarse surface stays within the
tolerance of the full-resolution interpolated surface. A uniform coarsening keeps
chunk borders crack-free without T-junction handling.
"""

from __future__ import annotations

import math
from dataclasses import dataclass

import numpy as np
from scipy import ndimage

from ..common import log
from ..meshdata import MeshPart

# Max |collision - drawn surface| we accept before refining the collision grid.
# A 5 cm float/sink of the player capsule is not visible at PS1/PS2 resolution.
COLLISION_MAX_DEVIATION_M = 0.05
# Simplification never goes coarser than this many render steps per cell.
MAX_SIMPLIFY_FACTOR = 8
# DEM samples added around the border (linear extrapolation) before the cubic spline.
DEM_PAD = 6
# Ground filter (see the module doc): bumps narrower than 2 x radius go; sigma smooths.
# 45 m: a Buca block of flats with its yards is 40-80 m across; measured on buca_ataturk
# (docs/mapgen/REPORT.md "Terrain"): 30 m leaves 81 building sites > 1.5 m above the
# roads within 40 m, 45 m leaves 18, 60-75 m only lower the roads further.
GROUND_OPENING_RADIUS_M = 45.0
GROUND_SMOOTH_SIGMA_M = 25.0


@dataclass
class TerrainGrid:
	"""Regular square grid of vertex heights; implements meshdata.TerrainSampler.

	Vertex (r, c) is at (x0 + c*step, y0 + r*step) with height heights[r, c];
	r grows north. Cells: nx = cols - 1, ny = rows - 1.
	"""

	x0: float
	y0: float
	step: float
	heights: np.ndarray  # (rows, cols) float64

	@property
	def nx(self) -> int:
		return self.heights.shape[1] - 1

	@property
	def ny(self) -> int:
		return self.heights.shape[0] - 1

	@property
	def x1(self) -> float:
		return self.x0 + self.nx * self.step

	@property
	def y1(self) -> float:
		return self.y0 + self.ny * self.step

	@property
	def bounds(self) -> tuple[float, float, float, float]:
		return (self.x0, self.y0, self.x1, self.y1)

	def height_at(self, xs, ys) -> np.ndarray:
		"""Height of the drawn surface (same triangles as the mesh). Outside the
		grid the coordinates are clamped to the border."""
		xs = np.asarray(xs, dtype=np.float64)
		ys = np.asarray(ys, dtype=np.float64)
		u = (xs - self.x0) / self.step
		v = (ys - self.y0) / self.step
		c = np.clip(np.floor(u), 0, self.nx - 1).astype(np.int64)
		r = np.clip(np.floor(v), 0, self.ny - 1).astype(np.int64)
		fu = np.clip(u - c, 0.0, 1.0)
		fv = np.clip(v - r, 0.0, 1.0)
		h = self.heights
		h00 = h[r, c]
		h10 = h[r, c + 1]
		h01 = h[r + 1, c]
		h11 = h[r + 1, c + 1]
		lower = fu >= fv
		return np.where(
			lower,
			h00 + fu * (h10 - h00) + fv * (h11 - h10),
			h00 + fv * (h01 - h00) + fu * (h11 - h01),
		)

	def vertices(self) -> np.ndarray:
		"""(rows*cols, 3) vertex array, row-major (r, c)."""
		rows, cols = self.heights.shape
		xs = self.x0 + np.arange(cols) * self.step
		ys = self.y0 + np.arange(rows) * self.step
		gx, gy = np.meshgrid(xs, ys)
		return np.column_stack([gx.ravel(), gy.ravel(), self.heights.ravel()])

	def faces(self) -> np.ndarray:
		"""(2*nx*ny, 3) CCW-from-above faces, per cell: lower-right then upper-left."""
		cols = self.nx + 1
		r, c = np.meshgrid(np.arange(self.ny), np.arange(self.nx), indexing="ij")
		sw = (r * cols + c).ravel()
		se = sw + 1
		nw = sw + cols
		ne = nw + 1
		lr = np.column_stack([sw, se, ne])
		ul = np.column_stack([sw, ne, nw])
		return np.stack([lr, ul], axis=1).reshape(-1, 3).astype(np.int64)

	def subsample(self, k: int) -> "TerrainGrid":
		return TerrainGrid(self.x0, self.y0, self.step * k, self.heights[::k, ::k].copy())

	def describe(self) -> dict:
		return {
			"origin_xy": [round(self.x0, 3), round(self.y0, 3)],
			"step_m": self.step,
			"cells": [self.nx, self.ny],
			"triangles": 2 * self.nx * self.ny,
			"z_min": round(float(self.heights.min()), 3),
			"z_max": round(float(self.heights.max()), 3),
		}


def vertical_wall(p: np.ndarray, q: np.ndarray, top_p: np.ndarray, top_q: np.ndarray,
		bot_p: np.ndarray, bot_q: np.ndarray, u_p: np.ndarray, u_q: np.ndarray):
	"""Vertical quads along segments p->q (arrays (n, 2)), facing to the RIGHT of
	the direction of travel (outward for a CCW exterior ring / CW hole).
	Returns (vertices (4n, 3), faces (2n, 3), uvs (4n, 2)); uv = (along, z)."""
	n = len(p)
	if n == 0:
		return np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64), np.zeros((0, 2))
	v = np.empty((n, 4, 3))
	v[:, 0, :2] = p
	v[:, 0, 2] = bot_p
	v[:, 1, :2] = q
	v[:, 1, 2] = bot_q
	v[:, 2, :2] = q
	v[:, 2, 2] = top_q
	v[:, 3, :2] = p
	v[:, 3, 2] = top_p
	uv = np.empty((n, 4, 2))
	uv[:, 0] = np.column_stack([u_p, bot_p])
	uv[:, 1] = np.column_stack([u_q, bot_q])
	uv[:, 2] = np.column_stack([u_q, top_q])
	uv[:, 3] = np.column_stack([u_p, top_p])
	base = (np.arange(n) * 4)[:, None]
	f = np.concatenate([base + np.array([0, 1, 2]), base + np.array([0, 2, 3])], axis=1).reshape(-1, 3)
	return v.reshape(-1, 3), f.astype(np.int64), uv.reshape(-1, 2)


def _disc_footprint(radius_m: float, dx_m: float, dy_m: float) -> np.ndarray:
	"""Boolean footprint of a disc of radius_m on a raster of dx_m x dy_m cells."""
	kx = int(math.floor(radius_m / dx_m + 1e-9))
	ky = int(math.floor(radius_m / dy_m + 1e-9))
	yy, xx = np.mgrid[-ky:ky + 1, -kx:kx + 1]
	return ((xx * dx_m) ** 2 + (yy * dy_m) ** 2) <= radius_m * radius_m + 1e-6


def ground_filter(heights, dx_m: float, dy_m: float, *, radius_m: float = GROUND_OPENING_RADIUS_M,
		sigma_m: float = GROUND_SMOOTH_SIGMA_M) -> tuple[np.ndarray, dict]:
	"""DSM -> ground model (module doc "Ground filter"). `heights` is a raster of
	cells dx_m x dy_m metres (positive; row order does not matter); no nodata (fill
	it first). Returns (ground float64 same shape, info for terrain.json)."""
	dsm = np.asarray(heights, dtype=np.float64)
	dx_m, dy_m = abs(float(dx_m)), abs(float(dy_m))
	info = {
		"method": "grey opening with a disc + Gaussian smoothing (scipy.ndimage), on the native raster",
		"why": "Copernicus GLO-30 is a DSM: roofs and tree crowns raise its cells; the opening removes bumps "
			"narrower than the disc, the smoothing removes the opening's kinks and the DSM's per-cell noise",
		"opening_radius_m": radius_m,
		"smooth_sigma_m": sigma_m,
		"cell_m": [round(dx_m, 3), round(dy_m, 3)],
	}
	if dsm.size == 0 or min(dsm.shape) < 2:
		info["applied"] = False
		return dsm.copy(), info
	# Pad by point reflection (linear extrapolation) so a slope stays a slope up to the
	# raster's edge (constant padding would bend the edge cells).
	reach = radius_m + 3.0 * sigma_m
	py = min(int(math.ceil(reach / dy_m)) + 1, dsm.shape[0] - 1)
	px = min(int(math.ceil(reach / dx_m)) + 1, dsm.shape[1] - 1)
	ground = np.pad(dsm, ((py, py), (px, px)), mode="reflect", reflect_type="odd")
	if radius_m > 0:
		ground = ndimage.grey_opening(ground, footprint=_disc_footprint(radius_m, dx_m, dy_m), mode="nearest")
	if sigma_m > 0:
		ground = ndimage.gaussian_filter(ground, (sigma_m / dy_m, sigma_m / dx_m), mode="nearest", truncate=3.0)
	ground = ground[py:py + dsm.shape[0], px:px + dsm.shape[1]]
	diff = ground - dsm
	info.update({
		"applied": True,
		"lowered_mean_m": round(float(-diff.mean()), 3),
		"lowered_max_m": round(float(-diff.min()), 3),
		"raised_max_m": round(float(max(0.0, diff.max())), 3),
		"cells_lowered_over_1m": int((diff < -1.0).sum()),
		"cells": int(diff.size),
	})
	return ground, info


def _interpolate_dem(dem: dict, xs: np.ndarray, ys: np.ndarray) -> np.ndarray:
	"""Cubic-spline interpolation of the DEM samples at local points (no new detail:
	the spline passes through every DEM sample)."""
	heights = np.asarray(dem["heights"], dtype=np.float64)
	cc = (xs - float(dem["x0"])) / float(dem["dx"])
	rr = (ys - float(dem["y0"])) / float(dem["dy"])
	if min(heights.shape) < 4:
		return ndimage.map_coordinates(heights, [rr, cc], order=1, mode="nearest")
	# Pad by point reflection (= linear extrapolation) so the spline's boundary
	# condition does not bend the surface near the DEM edge (planes stay planes).
	pad = min(DEM_PAD, min(heights.shape) - 1)
	padded = np.pad(heights, pad, mode="reflect", reflect_type="odd")
	return ndimage.map_coordinates(padded, [rr + pad, cc + pad], order=3, mode="nearest")


def _dem_extent(dem: dict) -> tuple[float, float, float, float]:
	rows, cols = np.asarray(dem["heights"]).shape
	x0, y0, dx, dy = (float(dem[k]) for k in ("x0", "y0", "dx", "dy"))
	xa, xb = sorted((x0, x0 + (cols - 1) * dx))
	ya, yb = sorted((y0, y0 + (rows - 1) * dy))
	return xa, ya, xb, yb


def _grid_for(dem: dict, xmin: float, ymin: float, nx: int, ny: int, step: float) -> TerrainGrid:
	xs = xmin + np.arange(nx + 1) * step
	ys = ymin + np.arange(ny + 1) * step
	gx, gy = np.meshgrid(xs, ys)
	h = _interpolate_dem(dem, gx.ravel(), gy.ravel()).reshape(gy.shape)
	return TerrainGrid(xmin, ymin, step, h)


def _pow2_floor(x: float) -> int:
	if x < 1:
		return 1
	return 1 << int(math.floor(math.log2(x) + 1e-9))


def build_grids(ctx, dem: dict) -> tuple[TerrainGrid, TerrainGrid, dict]:
	"""Render grid, collision grid and stats for the map area (+ margin)."""
	cfg = ctx.config
	tcfg = cfg.terrain
	base = float(tcfg.mesh_resolution_m)
	chunk = float(cfg.chunk_size_m)
	if (chunk / base) != round(chunk / base):
		ctx.warn(f"terrain: mesh_resolution_m {base} does not divide chunk_size_m {chunk}; "
			"terrain cells straddle chunk borders and are clipped there")
	coll_k = _pow2_floor(float(tcfg.collision_resolution_m) / base)
	simp_k_max = MAX_SIMPLIFY_FACTOR if float(tcfg.simplify_tolerance_m) > 0 else 1
	unit = base * max(coll_k * simp_k_max, 1)  # extent snapping unit (all candidate steps divide it)

	ax0, ay0, ax1, ay1 = ctx.area.bounds
	margin = float(getattr(cfg.area, "margin_m", 0.0))
	dx0, dy0, dx1, dy1 = _dem_extent(dem)
	if dx0 > ax0 + 1e-6 or dy0 > ay0 + 1e-6 or dx1 < ax1 - 1e-6 or dy1 < ay1 - 1e-6:
		ctx.warn("terrain: the DEM does not cover the whole map area; border heights are extended flat")
	# Outward to the area (always covered), inward to the DEM samples for the margin.
	xmin = min(math.floor(ax0 / unit), math.ceil(max(ax0 - margin, dx0) / unit)) * unit
	ymin = min(math.floor(ay0 / unit), math.ceil(max(ay0 - margin, dy0) / unit)) * unit
	xmax = max(math.ceil(ax1 / unit), math.floor(min(ax1 + margin, dx1) / unit)) * unit
	ymax = max(math.ceil(ay1 / unit), math.floor(min(ay1 + margin, dy1) / unit)) * unit
	nx = int(round((xmax - xmin) / base))
	ny = int(round((ymax - ymin) / base))
	full = _grid_for(dem, xmin, ymin, nx, ny, base)
	stats = {
		"interpolation": "cubic spline through the DEM samples (no added detail)",
		"diagonal": "SW-NE per cell",
		"extent": [xmin, ymin, xmax, ymax],
		"mesh_resolution_m": base,
	}

	# Optional global simplification.
	render = full
	simplify_dev = 0.0
	tol = float(tcfg.simplify_tolerance_m)
	if tol > 0:
		fv = full.vertices()
		k = 2
		while k <= simp_k_max:
			cand = full.subsample(k)
			dev = float(np.max(np.abs(cand.height_at(fv[:, 0], fv[:, 1]) - fv[:, 2])))
			if dev > tol:
				break
			render, simplify_dev = cand, dev
			k *= 2
	stats["render"] = render.describe()
	stats["simplify"] = {"tolerance_m": tol, "step_m": render.step, "max_deviation_from_full_m": round(simplify_dev, 4)}

	# Collision: subsample the render grid; refine until close enough to the drawn surface.
	rv = render.vertices()
	k = _pow2_floor(float(tcfg.collision_resolution_m) / render.step)
	tried = {}
	while True:
		coll = render.subsample(k)
		dev = float(np.max(np.abs(coll.height_at(rv[:, 0], rv[:, 1]) - rv[:, 2]))) if k > 1 else 0.0
		tried[f"{render.step * k:g}"] = round(dev, 4)
		if dev <= COLLISION_MAX_DEVIATION_M or k == 1:
			break
		k //= 2
	if k * render.step < float(tcfg.collision_resolution_m) - 1e-9:
		log.info("terrain: collision refined to %.1f m (configured %.1f m deviated more than %.2f m)",
			render.step * k, float(tcfg.collision_resolution_m), COLLISION_MAX_DEVIATION_M)
	stats["collision"] = coll.describe()
	stats["collision"].update({
		"configured_resolution_m": float(tcfg.collision_resolution_m),
		"max_deviation_from_drawn_m": tried[f"{render.step * k:g}"],
		"deviation_by_step_m": tried,
		"max_allowed_deviation_m": COLLISION_MAX_DEVIATION_M,
	})
	return render, coll, stats


def _skirt(grid: TerrainGrid, depth: float):
	"""Outward-facing vertical skirt around the grid border."""
	h = grid.heights
	s = grid.step
	xs = grid.x0 + np.arange(grid.nx + 1) * s
	ys = grid.y0 + np.arange(grid.ny + 1) * s
	# CCW walk: south (W->E), east (S->N), north (E->W), west (N->S).
	pts = np.concatenate([
		np.column_stack([xs, np.full_like(xs, grid.y0), h[0, :]]),
		np.column_stack([np.full_like(ys[1:], grid.x1), ys[1:], h[1:, -1]]),
		np.column_stack([xs[::-1][1:], np.full_like(xs[1:], grid.y1), h[-1, ::-1][1:]]),
		np.column_stack([np.full_like(ys[1:-1], grid.x0), ys[::-1][1:-1], h[::-1, 0][1:-1]]),
	])
	p = pts
	q = np.roll(pts, -1, axis=0)
	along = np.concatenate([[0.0], np.cumsum(np.hypot(*(q[:-1, :2] - p[:-1, :2]).T))])
	along_q = along + np.hypot(*(q[:, :2] - p[:, :2]).T)
	return vertical_wall(p[:, :2], q[:, :2], p[:, 2], q[:, 2], p[:, 2] - depth, q[:, 2] - depth, along, along_q)


def build(ctx, dem: dict) -> tuple[TerrainGrid, list[MeshPart]]:
	"""Build the terrain. Sets nothing on ctx except stats/warnings; the caller
	assigns the returned grid to ctx.terrain."""
	render, coll, stats = build_grids(ctx, dem)
	v = render.vertices()
	f = render.faces()
	uv = v[:, :2].copy()
	depth = float(ctx.config.terrain.skirt_depth_m)
	if depth > 0:
		sv, sf, suv = _skirt(render, depth)
		f = np.concatenate([f, sf + len(v)])
		v = np.concatenate([v, sv])
		uv = np.concatenate([uv, suv])
	parts = [
		MeshPart("Terrain", v, f, uvs=uv, materials=["M_MapTerrain"]),
		MeshPart("TerrainCollision", coll.vertices(), coll.faces()),
	]
	stats["skirt_depth_m"] = depth
	ctx.stats["terrain"] = stats
	log.info("terrain: %dx%d cells @ %.1f m (%d tris), collision @ %.1f m (%d tris, max dev %.3f m), z %.1f..%.1f",
		render.nx, render.ny, render.step, 2 * render.nx * render.ny, coll.step, 2 * coll.nx * coll.ny,
		stats["collision"]["max_deviation_from_drawn_m"], render.heights.min(), render.heights.max())
	return render, parts
