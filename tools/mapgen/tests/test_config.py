"""Config loading/validation (docs/mapgen/DESIGN.md "Config schema")."""

import sys
from pathlib import Path

import pytest

TOOL = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(TOOL))

from mapgen.common import StageError  # noqa: E402
from mapgen.config import load_config  # noqa: E402

BBOX = "area:\n  bbox: {south: 38.373, west: 27.185, north: 38.375, east: 27.188}\n"


def write(tmp_path, text, name="t.yaml"):
	p = tmp_path / name
	p.write_text(text, encoding="utf-8")
	return p


def test_minimal_config_takes_defaults(tmp_path):
	cfg = load_config(write(tmp_path, "map_id: t1\n" + BBOX))
	assert cfg.map_id == "t1"
	assert cfg.seed == 1 and cfg.crs == "EPSG:32635" and cfg.origin == "auto" and cfg.chunk_size_m == 128
	assert cfg.area.margin_m == 40
	assert cfg.area.bbox.south == 38.373 and cfg.area.polygon is None and cfg.area.polygon_file is None
	assert cfg.sources.osm.endpoints[0] == "https://overpass-api.de/api/interpreter"
	assert cfg.sources.osm.timeout_s == 120 and cfg.sources.dem.source == "copernicus_glo30"
	assert cfg.terrain.mesh_resolution_m == 8.0 and cfg.terrain.collision_resolution_m == 8.0
	assert cfg.buildings.level_height_m == 3.0 and cfg.buildings.roof_extra_m == 0.6
	assert cfg.buildings.default_levels["default"] == 4 and cfg.buildings.default_levels["apartments"] == 5
	assert cfg.roads.widths_m["residential"] == 6.5 and cfg.roads.sidewalk_width_m == 2.0
	assert cfg.roads.curb_height_m == 0.10 and "footway" in cfg.roads.include
	assert cfg.green.include == ["park", "grass", "garden", "playground", "pitch", "forest", "scrub"]
	assert cfg.vegetation.osm_trees is True and cfg.vegetation.park_tree_spacing_m == 9.0
	assert cfg.export.godot_import is True
	assert cfg.path == (tmp_path / "t.yaml").resolve()
	assert cfg.raw["map_id"] == "t1" and len(cfg.config_sha256) == 64


def test_config_hash_is_stable_and_content_based(tmp_path):
	a = load_config(write(tmp_path, "map_id: t1\nseed: 3\n" + BBOX, "a.yaml"))
	b = load_config(write(tmp_path, BBOX + "seed: 3\nmap_id: t1\n", "b.yaml"))
	c = load_config(write(tmp_path, "map_id: t1\nseed: 4\n" + BBOX, "c.yaml"))
	assert a.config_sha256 == b.config_sha256 != c.config_sha256


@pytest.mark.parametrize("extra", [
	"colour: red\n",
	"roads:\n  sidewalk_widht_m: 2\n",
	"sources:\n  osm: {endpoint: x}\n",
	"terrain:\n  resolution: 2\n",
])
def test_unknown_keys_are_errors(tmp_path, extra):
	with pytest.raises(StageError, match="unknown key"):
		load_config(write(tmp_path, "map_id: t1\n" + BBOX + extra))


def test_unknown_area_key_is_error(tmp_path):
	with pytest.raises(StageError, match="unknown key"):
		load_config(write(tmp_path, "map_id: t1\narea:\n  box: {south: 1, west: 1, north: 2, east: 2}\n"))


@pytest.mark.parametrize("area", [
	"area:\n  margin_m: 40\n",
	"area:\n  bbox: {south: 38.373, west: 27.185, north: 38.375, east: 27.188}\n"
	"  polygon: [[27.185, 38.373], [27.188, 38.373], [27.188, 38.375]]\n",
])
def test_exactly_one_area_kind(tmp_path, area):
	with pytest.raises(StageError, match="exactly one"):
		load_config(write(tmp_path, "map_id: t1\n" + area))


def test_polygon_area_and_polygon_file(tmp_path):
	cfg = load_config(write(tmp_path, "map_id: t1\narea:\n  polygon: [[27.185, 38.373], [27.188, 38.373], [27.188, 38.375]]\n"))
	assert cfg.area_polygon_lonlat().geom_type == "Polygon"
	(tmp_path / "a.geojson").write_text(
		'{"type": "FeatureCollection", "features": [{"type": "Feature", "properties": {}, "geometry": '
		'{"type": "Polygon", "coordinates": [[[27.185, 38.373], [27.188, 38.373], [27.188, 38.375], [27.185, 38.373]]]}}]}')
	cfg = load_config(write(tmp_path, "map_id: t1\narea:\n  polygon_file: a.geojson\n"))
	assert cfg.polygon_file_path() == (tmp_path / "a.geojson").resolve()
	assert cfg.area_polygon_lonlat().bounds == (27.185, 38.373, 27.188, 38.375)
	with pytest.raises(StageError, match="does not exist"):
		load_config(write(tmp_path, "map_id: t1\narea:\n  polygon_file: missing.geojson\n"))


@pytest.mark.parametrize("text,match", [
	("map_id: Bad-Id\n" + BBOX, "map_id"),
	(BBOX, "map_id is required"),
	("map_id: t1\narea:\n  bbox: {south: 38.38, west: 27.185, north: 38.37, east: 27.188}\n", "south < north"),
	("map_id: t1\n" + BBOX + "crs: EPSG:4326\n", "not a projected"),
	("map_id: t1\n" + BBOX + "roads:\n  curb_height_m: 0.2\n", "curb_height_m"),
	("map_id: t1\n" + BBOX + "chunk_size_m: 0\n", "chunk_size_m"),
	("map_id: t1\n" + BBOX + "sources:\n  dem: {source: srtm}\n", "unknown 'srtm'"),
	("map_id: t1\n" + BBOX + "origin: centre\n", "origin"),
	("map_id: t1\n" + BBOX + "buildings:\n  level_height_m: abc\n", "expected a number"),
])
def test_invalid_values(tmp_path, text, match):
	with pytest.raises(StageError, match=match):
		load_config(write(tmp_path, text))


def test_partial_maps_extend_defaults(tmp_path):
	cfg = load_config(write(tmp_path, "map_id: t1\n" + BBOX
		+ "buildings:\n  default_levels: {house: 3, villa: 2}\nroads:\n  widths_m: {residential: 7}\n"
		+ "origin: {lat: 38.374, lon: 27.186}\n"))
	assert cfg.buildings.default_levels["house"] == 3 and cfg.buildings.default_levels["villa"] == 2
	assert cfg.buildings.default_levels["default"] == 4
	assert cfg.roads.widths_m["residential"] == 7 and cfg.roads.widths_m["footway"] == 2
	assert cfg.origin == {"lat": 38.374, "lon": 27.186}


@pytest.mark.parametrize("name", ["buca_prototype.yaml", "buca_ataturk.yaml"])
def test_shipped_configs_are_valid(name):
	cfg = load_config(TOOL / "maps" / name)
	assert cfg.map_id == name[:-5]
	assert cfg.area_polygon_lonlat().is_valid
