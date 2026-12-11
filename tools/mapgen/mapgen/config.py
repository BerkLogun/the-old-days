"""Map configuration: maps/<map_id>.yaml -> MapConfig.

Schema and defaults: docs/mapgen/DESIGN.md "Config schema". Unknown keys are an
error, missing keys take the defaults below. Nested sections are dataclasses
with exactly the documented attribute names.
"""

from __future__ import annotations

import copy
import dataclasses
import hashlib
import json
import math
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import yaml

from .common import StageError

MAP_ID_RE = re.compile(r"^[a-z0-9_]+$")

DEFAULT_LEVELS = {
	"default": 4, "apartments": 5, "residential": 4, "house": 2, "detached": 2, "commercial": 3, "retail": 2,
	"school": 3, "mosque": 3, "garage": 1, "garages": 1, "shed": 1, "roof": 1, "kiosk": 1, "construction": 4,
}
ROAD_WIDTHS = {
	"motorway": 14, "trunk": 12, "primary": 12, "secondary": 10, "tertiary": 8, "residential": 6.5,
	"unclassified": 6, "living_street": 5, "service": 4, "pedestrian": 6, "footway": 2, "path": 1.5,
	"steps": 2, "cycleway": 2, "track": 3,
}
ROAD_INCLUDE = [
	"motorway", "trunk", "primary", "secondary", "tertiary", "residential", "unclassified", "living_street",
	"service", "pedestrian", "footway", "path", "steps", "cycleway", "track",
]
GREEN_INCLUDE = ["park", "grass", "garden", "playground", "pitch", "forest", "scrub"]
DEFAULT_ENDPOINTS = ["https://overpass-api.de/api/interpreter", "https://overpass.kumi.systems/api/interpreter"]


@dataclass
class BBox:
	south: float
	west: float
	north: float
	east: float


@dataclass
class AreaConfig:
	bbox: BBox | None = None
	polygon: list[list[float]] | None = None       # [[lon, lat], ...]
	polygon_file: str | None = None                # relative to the yaml
	margin_m: float = 40.0                         # extra data fetched around the area (terrain, clipping context)
	# Everything (roads, paths, areas, buildings, terrain) is built for the area grown by this
	# much, so the far side of a boundary street and its buildings exist; the true area stays
	# the "core" for stats and the map outline (DESIGN.md "Content margin").
	content_margin_m: float = 40.0


@dataclass
class OsmSourceConfig:
	endpoints: list[str] = field(default_factory=lambda: list(DEFAULT_ENDPOINTS))
	timeout_s: float = 120


@dataclass
class DemSourceConfig:
	source: str = "copernicus_glo30"


@dataclass
class SourcesConfig:
	osm: OsmSourceConfig = field(default_factory=OsmSourceConfig)
	dem: DemSourceConfig = field(default_factory=DemSourceConfig)


@dataclass
class TerrainConfig:
	mesh_resolution_m: float = 8.0
	simplify_tolerance_m: float = 0.0
	collision_resolution_m: float = 8.0
	skirt_depth_m: float = 2.0


@dataclass
class BuildingsConfig:
	level_height_m: float = 3.0
	roof_extra_m: float = 0.6
	foundation_m: float = 0.5
	min_height_m: float = 2.5
	default_levels: dict[str, float] = field(default_factory=lambda: dict(DEFAULT_LEVELS))
	facade_bay_m: float = 3.0
	# Extra footprint sources that fill buildings OSM lacks (OSM stays primary; DESIGN.md
	# "Building fill"). Known: "microsoft" (Global ML Building Footprints, ODbL).
	fill_sources: list[str] = field(default_factory=list)
	fill_min_confidence: float = 0.0       # 0 = keep every confidence (Microsoft: -1 = unknown)
	fill_min_area_m2: float = 12.0         # smaller detections are mostly noise (or sheds)
	fill_max_osm_overlap: float = 0.2      # share of the footprint already covered by OSM buildings
	fill_max_road_overlap: float = 0.25    # share inside the minimum road corridor (straddles a street)
	fill_max_area_overlap: float = 0.5     # share inside a pitch / playground / water / parking area


@dataclass
class RoadsConfig:
	widths_m: dict[str, float] = field(default_factory=lambda: dict(ROAD_WIDTHS))
	lane_width_m: float = 3.0
	sidewalk_width_m: float = 2.0
	curb_height_m: float = 0.10
	surface_offset_m: float = 0.03
	include: list[str] = field(default_factory=lambda: list(ROAD_INCLUDE))
	# Estimated widths are fitted to the street space between the real building footprints
	# (process stage) and estimated road/path surfaces never run into a building (ground stage).
	fit_to_buildings: bool = True
	min_width_m: float = 3.0               # a fitted road never gets narrower than this
	building_clearance_m: float = 0.2      # gap kept between an estimated road surface and a facade
	fit_sidewalk_min_m: float = 1.0        # room kept for each sidewalk before the road keeps its estimate


@dataclass
class GreenConfig:
	include: list[str] = field(default_factory=lambda: list(GREEN_INCLUDE))


@dataclass
class VegetationConfig:
	osm_trees: bool = True
	park_tree_spacing_m: float = 9.0


@dataclass
class ExportConfig:
	godot_import: bool = True


@dataclass
class MapConfig:
	map_id: str
	title: str = ""
	seed: int = 1
	area: AreaConfig = field(default_factory=AreaConfig)
	crs: str = "EPSG:32635"
	origin: Any = "auto"                           # "auto" or {"lat": .., "lon": ..}
	chunk_size_m: float = 128
	sources: SourcesConfig = field(default_factory=SourcesConfig)
	terrain: TerrainConfig = field(default_factory=TerrainConfig)
	buildings: BuildingsConfig = field(default_factory=BuildingsConfig)
	roads: RoadsConfig = field(default_factory=RoadsConfig)
	green: GreenConfig = field(default_factory=GreenConfig)
	vegetation: VegetationConfig = field(default_factory=VegetationConfig)
	export: ExportConfig = field(default_factory=ExportConfig)
	# Not from the YAML schema: filled by load_config.
	path: Path | None = None
	raw: dict = field(default_factory=dict)
	config_sha256: str = ""

	# ---- helpers used by the data stages ----

	def area_polygon_lonlat(self):
		"""The map area as a shapely (Multi)Polygon in WGS84 lon/lat."""
		from shapely.geometry import Polygon, box, shape
		from shapely.ops import unary_union
		a = self.area
		if a.bbox is not None:
			return box(a.bbox.west, a.bbox.south, a.bbox.east, a.bbox.north)
		if a.polygon is not None:
			return Polygon([(float(p[0]), float(p[1])) for p in a.polygon])
		path = self.polygon_file_path()
		data = json.loads(path.read_text(encoding="utf-8"))
		geoms = []
		if data.get("type") == "FeatureCollection":
			geoms = [shape(f["geometry"]) for f in data["features"]]
		elif data.get("type") == "Feature":
			geoms = [shape(data["geometry"])]
		else:
			geoms = [shape(data)]
		geom = unary_union(geoms)
		if geom.is_empty or geom.geom_type not in ("Polygon", "MultiPolygon"):
			raise StageError(f"{path}: area must be a Polygon/MultiPolygon, got {geom.geom_type}")
		return geom

	def polygon_file_path(self) -> Path:
		base = self.path.parent if self.path is not None else Path.cwd()
		return (base / self.area.polygon_file).resolve()


_SECTIONS = {
	"area": AreaConfig, "sources": SourcesConfig, "terrain": TerrainConfig, "buildings": BuildingsConfig,
	"roads": RoadsConfig, "green": GreenConfig, "vegetation": VegetationConfig, "export": ExportConfig,
}
_NESTED = {
	(AreaConfig, "bbox"): BBox,
	(SourcesConfig, "osm"): OsmSourceConfig,
	(SourcesConfig, "dem"): DemSourceConfig,
}
_INTERNAL = {"path", "raw", "config_sha256"}


def _build(cls, data: Any, where: str):
	if data is None:
		data = {}
	if not isinstance(data, dict):
		raise StageError(f"config {where}: expected a mapping, got {type(data).__name__}")
	names = {f.name for f in dataclasses.fields(cls)} - (_INTERNAL if cls is MapConfig else set())
	unknown = sorted(set(data) - names)
	if unknown:
		raise StageError(f"config {where}: unknown key(s) {', '.join(unknown)} (allowed: {', '.join(sorted(names))})")
	kwargs = {}
	for f in dataclasses.fields(cls):
		if f.name not in data:
			continue
		value = data[f.name]
		sub = _SECTIONS.get(f.name) if cls is MapConfig else _NESTED.get((cls, f.name))
		if sub is not None and not (cls is AreaConfig and value is None):
			value = _build(sub, value, f"{where}.{f.name}" if where else f.name)
		kwargs[f.name] = copy.deepcopy(value)
	try:
		return cls(**kwargs)
	except TypeError as e:  # missing required keys
		raise StageError(f"config {where or 'root'}: {e}") from None


def _num(value, where: str, *, positive: bool = False, nonneg: bool = False) -> float:
	if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
		raise StageError(f"config {where}: expected a number, got {value!r}")
	if positive and value <= 0:
		raise StageError(f"config {where}: must be > 0, got {value}")
	if nonneg and value < 0:
		raise StageError(f"config {where}: must be >= 0, got {value}")
	return float(value)


def _validate(cfg: MapConfig) -> None:
	if not isinstance(cfg.map_id, str) or not MAP_ID_RE.match(cfg.map_id):
		raise StageError(f"config map_id: must match [a-z0-9_]+, got {cfg.map_id!r}")
	if isinstance(cfg.seed, bool) or not isinstance(cfg.seed, int):
		raise StageError(f"config seed: expected an integer, got {cfg.seed!r}")
	a = cfg.area
	given = [k for k in ("bbox", "polygon", "polygon_file") if getattr(a, k) is not None]
	if len(given) != 1:
		raise StageError(f"config area: exactly one of bbox / polygon / polygon_file is required, got {given or 'none'}")
	_num(a.margin_m, "area.margin_m", nonneg=True)
	_num(a.content_margin_m, "area.content_margin_m", nonneg=True)
	if a.content_margin_m > 60:
		# The DEM window is the area bbox + margin_m + 100 m (sources/dem.py); the terrain grid
		# reaches content_margin_m + margin_m (+ a DEM pixel for interpolation) past the area.
		raise StageError(f"config area.content_margin_m: at most 60 m (DEM window), got {a.content_margin_m}")
	if a.bbox is not None:
		b = a.bbox
		for k in ("south", "west", "north", "east"):
			_num(getattr(b, k), f"area.bbox.{k}")
		if not (-90 <= b.south < b.north <= 90 and -180 <= b.west < b.east <= 180):
			raise StageError(f"config area.bbox: need south < north and west < east in WGS84 degrees, got {b}")
	if a.polygon is not None:
		if not isinstance(a.polygon, list) or len(a.polygon) < 3:
			raise StageError("config area.polygon: need a ring of at least 3 [lon, lat] pairs")
		for p in a.polygon:
			if not (isinstance(p, (list, tuple)) and len(p) == 2):
				raise StageError(f"config area.polygon: bad point {p!r}, expected [lon, lat]")
			_num(p[0], "area.polygon lon")
			_num(p[1], "area.polygon lat")
		if not cfg.area_polygon_lonlat().is_valid:
			raise StageError("config area.polygon: the ring is not a valid polygon (self-intersecting?)")
	if a.polygon_file is not None:
		if not isinstance(a.polygon_file, str):
			raise StageError("config area.polygon_file: expected a path string")
		p = cfg.polygon_file_path()
		if not p.is_file():
			raise StageError(f"config area.polygon_file: {p} does not exist")
		cfg.area_polygon_lonlat()  # parses + type check
	if not isinstance(cfg.crs, str) or not cfg.crs.upper().startswith("EPSG:"):
		raise StageError(f"config crs: expected 'EPSG:<code>', got {cfg.crs!r}")
	try:
		from pyproj import CRS
		crs = CRS.from_user_input(cfg.crs)
	except Exception as e:  # noqa: BLE001
		raise StageError(f"config crs: {e}") from None
	if not crs.is_projected:
		raise StageError(f"config crs: {cfg.crs} is not a projected (metric) CRS")
	if cfg.origin != "auto":
		o = cfg.origin
		if not isinstance(o, dict) or sorted(o) != ["lat", "lon"]:
			raise StageError(f"config origin: 'auto' or {{lat: .., lon: ..}}, got {o!r}")
		_num(o["lat"], "origin.lat")
		_num(o["lon"], "origin.lon")
	_num(cfg.chunk_size_m, "chunk_size_m", positive=True)
	if not isinstance(cfg.sources.osm.endpoints, list) or not cfg.sources.osm.endpoints \
			or not all(isinstance(e, str) and e.startswith("http") for e in cfg.sources.osm.endpoints):
		raise StageError("config sources.osm.endpoints: need a non-empty list of http(s) URLs")
	_num(cfg.sources.osm.timeout_s, "sources.osm.timeout_s", positive=True)
	from .sources.dem import DEM_SOURCES
	if cfg.sources.dem.source not in DEM_SOURCES:
		raise StageError(f"config sources.dem.source: unknown {cfg.sources.dem.source!r} (known: {', '.join(sorted(DEM_SOURCES))})")
	t = cfg.terrain
	_num(t.mesh_resolution_m, "terrain.mesh_resolution_m", positive=True)
	_num(t.simplify_tolerance_m, "terrain.simplify_tolerance_m", nonneg=True)
	_num(t.collision_resolution_m, "terrain.collision_resolution_m", positive=True)
	_num(t.skirt_depth_m, "terrain.skirt_depth_m", nonneg=True)
	b = cfg.buildings
	for k in ("level_height_m", "min_height_m", "facade_bay_m"):
		_num(getattr(b, k), f"buildings.{k}", positive=True)
	for k in ("roof_extra_m", "foundation_m"):
		_num(getattr(b, k), f"buildings.{k}", nonneg=True)
	if not isinstance(b.default_levels, dict):
		raise StageError("config buildings.default_levels: expected a mapping")
	# A partial default_levels map extends the defaults instead of replacing them.
	b.default_levels = {**DEFAULT_LEVELS, **b.default_levels}
	for k, v in b.default_levels.items():
		_num(v, f"buildings.default_levels.{k}", positive=True)
	from .sources import FILL_SOURCES
	if not isinstance(b.fill_sources, list) or not all(isinstance(x, str) for x in b.fill_sources):
		raise StageError("config buildings.fill_sources: expected a list of source names")
	unknown = sorted(set(b.fill_sources) - set(FILL_SOURCES))
	if unknown:
		raise StageError(f"config buildings.fill_sources: unknown {', '.join(unknown)} (known: {', '.join(sorted(FILL_SOURCES))})")
	_num(b.fill_min_confidence, "buildings.fill_min_confidence")
	_num(b.fill_min_area_m2, "buildings.fill_min_area_m2", nonneg=True)
	for k in ("fill_max_osm_overlap", "fill_max_road_overlap", "fill_max_area_overlap"):
		v = _num(getattr(b, k), f"buildings.{k}", nonneg=True)
		if v > 1:
			raise StageError(f"config buildings.{k}: a share 0..1, got {v}")
	r = cfg.roads
	if not isinstance(r.widths_m, dict):
		raise StageError("config roads.widths_m: expected a mapping")
	r.widths_m = {**ROAD_WIDTHS, **r.widths_m}
	for k, v in r.widths_m.items():
		_num(v, f"roads.widths_m.{k}", positive=True)
	for k in ("lane_width_m", "sidewalk_width_m"):
		_num(getattr(r, k), f"roads.{k}", positive=True)
	_num(r.curb_height_m, "roads.curb_height_m", nonneg=True)
	_num(r.surface_offset_m, "roads.surface_offset_m", nonneg=True)
	if not isinstance(r.fit_to_buildings, bool):
		raise StageError("config roads.fit_to_buildings: expected true/false")
	_num(r.min_width_m, "roads.min_width_m", positive=True)
	_num(r.building_clearance_m, "roads.building_clearance_m", nonneg=True)
	_num(r.fit_sidewalk_min_m, "roads.fit_sidewalk_min_m", nonneg=True)
	if r.curb_height_m > 0.10:
		raise StageError(f"config roads.curb_height_m: must be <= 0.10 so the player can step up, got {r.curb_height_m}")
	if not isinstance(r.include, list) or not all(isinstance(x, str) for x in r.include):
		raise StageError("config roads.include: expected a list of highway values")
	if not isinstance(cfg.green.include, list) or not all(isinstance(x, str) for x in cfg.green.include):
		raise StageError("config green.include: expected a list of area types")
	if not isinstance(cfg.vegetation.osm_trees, bool):
		raise StageError("config vegetation.osm_trees: expected true/false")
	_num(cfg.vegetation.park_tree_spacing_m, "vegetation.park_tree_spacing_m", nonneg=True)
	if not isinstance(cfg.export.godot_import, bool):
		raise StageError("config export.godot_import: expected true/false")


def load_config(path) -> MapConfig:
	path = Path(path)
	if not path.is_file():
		raise StageError(f"config {path}: file not found")
	text = path.read_text(encoding="utf-8")
	try:
		raw = yaml.safe_load(text)
	except yaml.YAMLError as e:
		raise StageError(f"config {path}: invalid YAML: {e}") from None
	if not isinstance(raw, dict):
		raise StageError(f"config {path}: top level must be a mapping")
	if "map_id" not in raw:
		raise StageError(f"config {path}: map_id is required")
	cfg = _build(MapConfig, raw, "")
	cfg.path = path.resolve()
	cfg.raw = copy.deepcopy(raw)
	cfg.config_sha256 = hashlib.sha256(
		json.dumps(raw, sort_keys=True, ensure_ascii=False, default=str).encode("utf-8")).hexdigest()
	_validate(cfg)
	return cfg
