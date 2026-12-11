"""Synthetic processed dataset for tests (NOT geographic data).

	from fixtures.synthetic import make_processed, make_context, make_config
	processed_dir = make_processed(tmp_path)          # tmp_path/work/synthetic/processed/*
	ctx = make_context(terrain="sloped")              # GenerationContext, no files needed

Contents (local metric, x east, y north, metres; origin inside the area):
	area      polygon [-100, 110] x [-90, 100] -> spans chunks (-1..0, -1..0) at 128 m
	terrain   ~30 m grid of a smooth slope + gentle wave (heights relative to the vertical origin)
	roads     way/1 secondary E-W along y=-20 (width 10, sidewalk both)
	          way/2 residential N from (20,-20) to (20,40)  (T-junction; sidewalk unknown)
	          way/3 residential (20,40) -> (60,90)          (bend at a shared node with way/2; sidewalk right)
	          way/4 residential curved arc from the main road to the NW (sidewalk no)
	          way/5 service tunnel (must be skipped with a warning)
	paths     way/10 footway through the park; way/11 pedestrian area (polygon)
	areas     way/20 park (polygon with a hole), way/21 parking
	buildings way/30..33 rectangles beside the roads (one with a courtyard hole)
	trees     node/40, node/41 inside the park
"""

from __future__ import annotations

import math
import sys
from pathlib import Path

import numpy as np

_TOOL = Path(__file__).resolve().parents[2]
if str(_TOOL) not in sys.path:
	sys.path.insert(0, str(_TOOL))

from mapgen import common  # noqa: E402
from mapgen.config import AreaConfig, BBox, MapConfig  # noqa: E402
from mapgen.meshdata import GenerationContext  # noqa: E402

MAP_ID = "synthetic"
AREA = [(-100.0, -90.0), (110.0, -90.0), (110.0, 100.0), (-100.0, 100.0)]
VERTICAL_ORIGIN_M = 112.3
ORIGIN = {"lat": 38.38, "lon": 27.18, "easting": 515700.0, "northing": 4248100.0}
RETRIEVED_AT = "2026-01-01T00:00:00+00:00"
OSM_BASE = "2026-01-01T00:00:00Z"

# DEM grid (cell centres), 30 m like Copernicus GLO-30, covering area + margin.
DEM_X0, DEM_Y0, DEM_D = -165.0, -165.0, 30.0
DEM_N = 13  # -165 .. 195


def dem_height(x, y):
	"""The smooth synthetic 'true' ground (local z, metres)."""
	x = np.asarray(x, dtype=np.float64)
	y = np.asarray(y, dtype=np.float64)
	return 0.04 * x + 0.015 * y + 1.5 * np.sin(x / 70.0) * np.cos(y / 90.0)


def dem_arrays() -> dict:
	xs = DEM_X0 + np.arange(DEM_N) * DEM_D
	ys = DEM_Y0 + np.arange(DEM_N) * DEM_D
	gx, gy = np.meshgrid(xs, ys)
	return {"heights": dem_height(gx, gy).astype(np.float32), "x0": DEM_X0, "y0": DEM_Y0, "dx": DEM_D, "dy": DEM_D}


def _bilinear_dem(x, y):
	from scipy import ndimage
	d = dem_arrays()
	return ndimage.map_coordinates(np.asarray(d["heights"], np.float64),
		[(np.asarray(y) - DEM_Y0) / DEM_D, (np.asarray(x) - DEM_X0) / DEM_D], order=1, mode="nearest")


def make_config(**overrides) -> MapConfig:
	"""MapConfig with the documented defaults (map_id 'synthetic')."""
	cfg = MapConfig(map_id=MAP_ID, title="synthetic test map", area=AreaConfig(bbox=BBox(38.379, 27.179, 38.381, 27.181)))
	for key, value in overrides.items():
		target = cfg
		parts = key.split("__")  # make_config(terrain__mesh_resolution_m=2.0)
		for p in parts[:-1]:
			target = getattr(target, p)
		setattr(target, parts[-1], value)
	return cfg


def _osm(osm_type: str, osm_id: int, tags: dict) -> dict:
	return {"source": "openstreetmap", "osm_type": osm_type, "osm_id": osm_id, "tags": dict(tags),
		"retrieved_at": RETRIEVED_AT, "osm_base_timestamp": OSM_BASE}


def _ground(coords) -> dict:
	a = np.asarray(coords, dtype=np.float64)
	z = _bilinear_dem(a[:, 0], a[:, 1])
	return {"min": round(float(z.min()), 3), "mean": round(float(z.mean()), 3), "max": round(float(z.max()), 3)}


def _road(osm_id, coords, highway, width, sidewalk, **extra):
	tags = {"highway": highway, **{k: str(v) for k, v in extra.items() if v is not None}}
	if sidewalk not in ("unknown",):
		tags["sidewalk"] = sidewalk
	props = {"highway": highway, "width": width, "width_source": "estimated:class_default",
		"lanes": None, "oneway": False, "surface": "asphalt", "sidewalk": sidewalk,
		"layer": int(extra.get("layer", 0) or 0), "bridge": bool(extra.get("bridge")), "tunnel": bool(extra.get("tunnel")),
		"name": None}
	return {"id": f"way/{osm_id}", "kind": "road", "geometry": {"type": "LineString", "coordinates": [list(c) for c in coords]},
		"props": props, "provenance": _osm("way", osm_id, tags), "estimated": ["width"]}


def _rect(x0, y0, x1, y1):
	return [[x0, y0], [x1, y0], [x1, y1], [x0, y1], [x0, y0]]


def _building(osm_id, ring, levels, holes=()):
	height = levels * 3.0
	return {"id": f"way/{osm_id}", "kind": "building",
		"geometry": {"type": "Polygon", "coordinates": [ring] + [list(h) for h in holes]},
		"props": {"building": "apartments", "height": height, "min_height": 0.0, "levels": levels,
			"roof_shape": "flat", "roof_levels": None, "height_source": "osm:building:levels", "name": None, "address": None},
		"provenance": _osm("way", osm_id, {"building": "apartments", "building:levels": str(levels)}),
		"estimated": [], "ground": _ground(ring)}


def features() -> list[dict]:
	arc = [(-20.0 - 60.0 * (1 - math.cos(t)), -20.0 + 100.0 * math.sin(t))
		for t in np.linspace(0.0, math.pi / 2, 12)]
	feats = [
		_road(1, [(-100.0, -20.0), (110.0, -20.0)], "secondary", 10.0, "both"),
		_road(2, [(20.0, -20.0), (20.0, 40.0)], "residential", 6.5, "unknown"),
		_road(3, [(20.0, 40.0), (60.0, 90.0)], "residential", 6.5, "right"),
		_road(4, [(round(x, 3), round(y, 3)) for x, y in arc], "residential", 6.5, "no"),
		_road(5, [(70.0, -80.0), (100.0, -60.0)], "service", 4.0, "no", tunnel="yes", layer=-1),
		{"id": "way/10", "kind": "path", "geometry": {"type": "LineString",
			"coordinates": [[-85.0, -60.0], [-30.0, -55.0], [10.0, -70.0], [60.0, -62.0]]},
			"props": {"highway": "footway", "width": 2.0, "width_source": "estimated:class_default", "surface": None, "area": False},
			"provenance": _osm("way", 10, {"highway": "footway"}), "estimated": ["width"]},
		{"id": "way/11", "kind": "path", "geometry": {"type": "Polygon", "coordinates": [_rect(-95.0, 10.0, -70.0, 40.0)]},
			"props": {"highway": "pedestrian", "width": None, "width_source": None, "surface": "paving_stones", "area": True},
			"provenance": _osm("way", 11, {"highway": "pedestrian", "area": "yes"}), "estimated": [],
			"ground": _ground(_rect(-95.0, 10.0, -70.0, 40.0))},
		{"id": "way/20", "kind": "area", "geometry": {"type": "Polygon",
			"coordinates": [_rect(-90.0, -85.0, 65.0, -32.0), _rect(-20.0, -50.0, -5.0, -40.0)[::-1]]},
			"props": {"area_type": "park", "name": "Synthetic Park"},
			"provenance": _osm("way", 20, {"leisure": "park"}), "estimated": [], "ground": _ground(_rect(-90.0, -85.0, 65.0, -32.0))},
		{"id": "way/21", "kind": "area", "geometry": {"type": "Polygon", "coordinates": [_rect(40.0, 45.0, 85.0, 70.0)]},
			"props": {"area_type": "parking", "name": None},
			"provenance": _osm("way", 21, {"amenity": "parking"}), "estimated": [], "ground": _ground(_rect(40.0, 45.0, 85.0, 70.0))},
		_building(30, _rect(-60.0, -5.0, -35.0, 15.0), 5),
		_building(31, _rect(30.0, -8.0, 55.0, 20.0), 4, holes=[_rect(38.0, 0.0, 46.0, 10.0)[::-1]]),
		_building(32, _rect(-5.0, 10.0, 12.0, 30.0), 3),
		_building(33, [[70.0, -10.0], [95.0, -8.0], [93.0, 15.0], [68.0, 12.0], [70.0, -10.0]], 6),
		{"id": "node/40", "kind": "tree", "geometry": {"type": "Point", "coordinates": [-50.0, -70.0]},
			"props": {}, "provenance": _osm("node", 40, {"natural": "tree"}), "estimated": []},
		{"id": "node/41", "kind": "tree", "geometry": {"type": "Point", "coordinates": [30.0, -45.0]},
			"props": {}, "provenance": _osm("node", 41, {"natural": "tree"}), "estimated": []},
	]
	return sorted(feats, key=lambda f: f["id"])


def features_doc() -> dict:
	return {
		"crs": "EPSG:32635", "origin": dict(ORIGIN), "vertical_origin_m": VERTICAL_ORIGIN_M,
		"area": {"type": "Polygon", "coordinates": [[list(p) for p in AREA + [AREA[0]]]]},
		"source": {"osm": {"synthetic": True}, "dem": {"synthetic": True}},
		"generated_at": RETRIEVED_AT,
		"features": features(),
	}


def make_processed(tmp_dir, map_id: str = MAP_ID) -> Path:
	"""Write <tmp_dir>/work/<map_id>/processed/{features.json, terrain.npz, terrain.json, stats.json}.
	Returns the processed dir. Point common.WORK_DIR at <tmp_dir>/work to run stages on it."""
	out = Path(tmp_dir) / "work" / map_id / "processed"
	out.mkdir(parents=True, exist_ok=True)
	common.write_json(out / "features.json", features_doc())
	d = dem_arrays()
	np.savez(out / "terrain.npz", heights=d["heights"], x0=np.float64(d["x0"]), y0=np.float64(d["y0"]),
		dx=np.float64(d["dx"]), dy=np.float64(d["dy"]))
	common.write_json(out / "terrain.json", {
		"dataset": "synthetic", "native_resolution": {"arc_seconds": 1.0, "metres": 30.0},
		"source_crs": "EPSG:4326", "target_crs": "EPSG:32635", "vertical_datum": "EGM2008 (synthetic)",
		"nodata": "none", "min": float(d["heights"].min()), "max": float(d["heights"].max()),
		"vertical_origin_m": VERTICAL_ORIGIN_M})
	feats = features()
	counts: dict[str, int] = {}
	for f in feats:
		counts[f["kind"]] = counts.get(f["kind"], 0) + 1
	common.write_json(out / "stats.json", {"counts": dict(sorted(counts.items())), "repaired": 0, "dropped": 0,
		"estimated": 0, "warnings": []})
	return out


class PlaneSampler:
	"""Analytic TerrainSampler z = a*x + b*y + c (flat when a = b = 0)."""

	def __init__(self, a: float = 0.0, b: float = 0.0, c: float = 0.0):
		self.a, self.b, self.c = a, b, c

	def height_at(self, xs, ys):
		return self.a * np.asarray(xs, np.float64) + self.b * np.asarray(ys, np.float64) + self.c


def make_context(terrain: str = "sloped", **config_overrides) -> GenerationContext:
	"""GenerationContext over the synthetic features.
	terrain: "flat" (z = 0), "sloped" (plane 4 % east, 1.5 % north) or "grid"
	(the real geometry.terrain grid built from the synthetic DEM)."""
	from shapely.geometry import Polygon
	cfg = make_config(**config_overrides)
	ctx = GenerationContext(config=cfg, features=features(), area=Polygon(AREA))
	if terrain == "flat":
		ctx.terrain = PlaneSampler()
	elif terrain == "sloped":
		ctx.terrain = PlaneSampler(0.04, 0.015, 0.0)
	elif terrain == "grid":
		from mapgen.geometry import terrain as terrain_mod
		grid, _parts = terrain_mod.build(ctx, dem_arrays())
		ctx.terrain = grid
	else:
		raise ValueError(f"terrain must be flat, sloped or grid, got {terrain!r}")
	return ctx
