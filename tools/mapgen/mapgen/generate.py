"""Stage 3 — generate: processed data -> 3D parts -> chunk files + manifest.

	work/<map_id>/processed/{features.json, terrain.npz, terrain.json, stats.json}
	-> work/<map_id>/meshes/{manifest.json, chunk_i_j.npz}   (atomic directory swap)

Order: terrain (sets ctx.terrain) -> ground (sets ctx.ground_layers) ->
buildings -> vegetation -> far building LODs (geometry/lod.py) -> spawn points ->
chunks (split into render cells, lod.CELL_SIZES). See docs/mapgen/DESIGN.md.
"""

from __future__ import annotations

import importlib
import math
import time
from pathlib import Path

import numpy as np
import shapely
from shapely.geometry import shape

from . import common
from .common import StageError, log
from .meshdata import COLLISION_OBJECTS, RENDER_OBJECTS, GenerationContext, MeshPart

SPAWN_COUNT = 8
SPAWN_MIN = 4
SPAWN_LIMIT_M = 300.0          # spawns stay inside |x|, |y| < this (network range is ±327 m)
SPAWN_SEPARATION_M = 15.0
SPAWN_BUILDING_CLEARANCE_M = 4.0
SPAWN_EDGE_INSET_M = 0.6       # keep the capsule (r ~0.35 m) off the sidewalk edge
SPAWN_SAMPLE_M = 0.5
SPAWN_TREE_CLEARANCE_M = 1.5


def load_processed(cfg, processed: Path) -> tuple[dict, dict]:
	needed = ["features.json", "terrain.npz", "terrain.json"]
	missing = [n for n in needed if not (processed / n).is_file()]
	if missing:
		raise StageError(f"generate: {processed} is missing {', '.join(missing)}; run `process` first")
	fdoc = common.read_json(processed / "features.json")
	with np.load(processed / "terrain.npz") as z:
		dem = {k: (z[k] if k == "heights" else float(z[k])) for k in ("heights", "x0", "y0", "dx", "dy")}
	return fdoc, dem


def build_context(cfg, fdoc: dict) -> GenerationContext:
	area = shape(fdoc["area"])
	if not area.is_valid:
		area = shapely.make_valid(area)
	feats = sorted(fdoc["features"], key=lambda f: f["id"])
	return GenerationContext(config=cfg, features=feats, area=area)


def _optional_builder(ctx, module: str) -> list[MeshPart]:
	"""buildings/vegetation are owned by another module; tolerate their absence."""
	name = f"mapgen.geometry.{module}"
	try:
		mod = importlib.import_module(name)
	except ModuleNotFoundError as e:
		if e.name != name:
			raise
		ctx.warn(f"generate: {name} not available yet; no {module} generated")
		log.warning("%s not available yet; skipping %s", name, module)
		return []
	if not hasattr(mod, "build"):
		ctx.warn(f"generate: {name}.build missing; no {module} generated")
		return []
	started = time.monotonic()
	parts = mod.build(ctx) or []
	known = set(RENDER_OBJECTS) | set(COLLISION_OBJECTS)
	for p in parts:
		if p.object_name not in known:
			raise StageError(f"generate: {module} produced unknown object {p.object_name!r}")
	log.info("%s: %d parts, %d triangles in %.2f s", module, len(parts),
		sum(p.triangle_count() for p in parts), time.monotonic() - started)
	return parts


def _yaw_along(lines_tree, lines, pt) -> float:
	"""Heading along the nearest road centreline: atan2(dy, dx), ccw from +x (east)."""
	if lines_tree is None:
		return 0.0
	k = int(lines_tree.nearest(pt))
	line = lines[k]
	d = line.project(pt)
	a = line.interpolate(max(d - 1.0, 0.0))
	b = line.interpolate(min(d + 1.0, line.length))
	if a.distance(b) < 1e-6:
		return 0.0
	return math.atan2(b.y - a.y, b.x - a.x)


def choose_spawns(ctx) -> list[list[float]]:
	""">= SPAWN_MIN deterministic spawn points on sidewalks (else road edges, else
	terrain), away from buildings, nearest the origin first, spread out."""
	cfg = ctx.config
	gl = getattr(ctx, "ground_layers", {}) or {}
	area = ctx.area
	lim = SPAWN_LIMIT_M
	window = shapely.intersection(area, shapely.box(-lim, -lim, lim, lim))
	buildings = gl.get("buildings")
	keep_out = buildings.buffer(SPAWN_BUILDING_CLEARANCE_M) if buildings is not None and not buildings.is_empty else None
	# Street trees stand on sidewalks: never spawn into a trunk (vegetation sets ctx.tree_points).
	trees = getattr(ctx, "tree_points", None) or []
	if trees:
		near_trees = shapely.union_all(shapely.buffer(shapely.points(np.asarray(trees, np.float64)), SPAWN_TREE_CLEARANCE_M))
		keep_out = near_trees if keep_out is None else shapely.union(keep_out, near_trees)
	road_lines = [line for _fid, line, _hw in gl.get("road_lines", [])]
	tree = shapely.STRtree(road_lines) if road_lines else None
	rc = cfg.roads

	sidewalks = gl.get("sidewalks")
	roads = gl.get("roads")
	candidates = []
	if sidewalks is not None and not sidewalks.is_empty:
		candidates.append(("sidewalk", sidewalks.buffer(-SPAWN_EDGE_INSET_M), float(rc.curb_height_m)))
	if roads is not None and not roads.is_empty:
		edge = shapely.difference(roads.buffer(-0.5), roads.buffer(-2.0))
		candidates.append(("road_edge", edge, float(rc.surface_offset_m)))
	candidates.append(("terrain", window, 0.0))

	b = window.bounds
	xs = np.arange(math.floor(b[0] / SPAWN_SAMPLE_M), math.ceil(b[2] / SPAWN_SAMPLE_M)) * SPAWN_SAMPLE_M + SPAWN_SAMPLE_M / 2
	ys = np.arange(math.floor(b[1] / SPAWN_SAMPLE_M), math.ceil(b[3] / SPAWN_SAMPLE_M)) * SPAWN_SAMPLE_M + SPAWN_SAMPLE_M / 2
	gx, gy = np.meshgrid(xs, ys)
	gx, gy = gx.ravel(), gy.ravel()

	chosen: list[tuple[float, float, float, str]] = []
	for kind, region, offset in candidates:
		if len(chosen) >= SPAWN_COUNT:
			break
		region = shapely.intersection(region, window)
		if keep_out is not None:
			region = shapely.difference(region, keep_out)
		if region.is_empty:
			continue
		shapely.prepare(region)
		inside = shapely.contains_xy(region, gx, gy)
		px, py = gx[inside], gy[inside]
		d = np.round(np.hypot(px, py), 6)
		order = np.lexsort((py, px, d))
		for k in order:
			x, y = float(px[k]), float(py[k])
			if any(math.hypot(x - c[0], y - c[1]) < SPAWN_SEPARATION_M for c in chosen):
				continue
			chosen.append((x, y, offset, kind))
			if len(chosen) >= SPAWN_COUNT:
				break
		if kind == "sidewalk" and len(chosen) >= SPAWN_MIN:
			break
	kinds = sorted({c[3] for c in chosen})
	if "terrain" in kinds:
		ctx.warn("generate: not enough sidewalk/road spawn spots; some spawn points are on bare terrain")
	if len(chosen) < SPAWN_MIN:
		ctx.warn(f"generate: only {len(chosen)} spawn points found (need {SPAWN_MIN})")
	out = []
	for x, y, offset, _kind in chosen:
		z = float(ctx.terrain.height_at(np.array([x]), np.array([y]))[0]) + offset
		yaw = _yaw_along(tree, road_lines, shapely.Point(x, y))
		out.append([round(x, 3), round(y, 3), round(z, 3), round(yaw, 4)])
	ctx.stats["spawn"] = {"count": len(out), "kinds": [c[3] for c in chosen],
		"yaw": "atan2(dy, dx) radians, counter-clockwise from +x (east), along the nearest road",
		"z": "walkable surface (sidewalk top = terrain + curb_height_m, road = terrain + surface_offset_m)"}
	return out


def run(cfg) -> Path:
	from .geometry import chunks as chunks_mod
	from .geometry import ground as ground_mod
	from .geometry import lod as lod_mod
	from .geometry import terrain as terrain_mod

	work = common.map_work_dir(cfg.map_id)
	processed = work / "processed"
	t0 = time.monotonic()
	fdoc, dem = load_processed(cfg, processed)
	ctx = build_context(cfg, fdoc)
	kinds: dict[str, int] = {}
	for f in ctx.features:
		kinds[f["kind"]] = kinds.get(f["kind"], 0) + 1
	log.info("generate %s: %d features (%s), area %.0f m2, chunk %g m", cfg.map_id, len(ctx.features),
		", ".join(f"{k} {v}" for k, v in sorted(kinds.items())), ctx.area.area, float(cfg.chunk_size_m))

	t = time.monotonic()
	grid, parts = terrain_mod.build(ctx, dem)
	ctx.terrain = grid
	log.info("terrain built in %.2f s", time.monotonic() - t)

	t = time.monotonic()
	parts += ground_mod.build(ctx)
	log.info("ground built in %.2f s", time.monotonic() - t)

	parts += _optional_builder(ctx, "buildings")
	parts += _optional_builder(ctx, "vegetation")

	t = time.monotonic()
	parts += lod_mod.build(ctx, parts)
	log.info("far LODs built in %.2f s", time.monotonic() - t)

	t = time.monotonic()
	spawns = choose_spawns(ctx)
	log.info("spawn points: %d (%s)", len(spawns), ", ".join(ctx.stats["spawn"]["kinds"]))

	size = float(cfg.chunk_size_m)
	t = time.monotonic()
	meshes = work / "meshes"
	with common.atomic_dir(meshes) as tmp:
		written = chunks_mod.write_chunks(tmp, parts, size, lod_mod.CELL_SIZES)
		stats = dict(ctx.stats)
		stats["objects"] = written["totals"]
		stats["triangles_total"] = sum(v["triangles"] for v in written["totals"].values())
		stats["feature_counts"] = dict(sorted(kinds.items()))
		manifest = {
			"map_id": cfg.map_id,
			"chunk_size": size if size != int(size) else int(size),
			"cell_sizes": {k: (v if v != int(v) else int(v)) for k, v in sorted(lod_mod.CELL_SIZES.items())},
			"render": dict(lod_mod.RENDER),
			"vertical_origin_m": fdoc.get("vertical_origin_m"),
			"origin": fdoc.get("origin"),
			"crs": fdoc.get("crs"),
			"bounds": written["bounds"],
			"spawn_points": spawns,
			"chunks": written["chunks"],
			"stats": stats,
			"warnings": list(ctx.warnings),
			"generator": {"name": common.GENERATOR_NAME, "version": common.GENERATOR_VERSION,
				"config_sha256": getattr(cfg, "config_sha256", "")},
		}
		common.write_json(tmp / "manifest.json", manifest)
	log.info("chunks: %d files written in %.2f s -> %s", len(written["chunks"]), time.monotonic() - t, meshes)
	for name, tot in written["totals"].items():
		log.info("  %-18s %8d tris %8d verts", name, tot["triangles"], tot["vertices"])
	for w in ctx.warnings:
		log.warning("%s", w)
	log.info("generate: %d triangles, %d chunks, %d spawn points, %d warnings in %.1f s",
		stats["triangles_total"], len(written["chunks"]), len(spawns), len(ctx.warnings), time.monotonic() - t0)
	return meshes
