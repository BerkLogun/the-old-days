"""Data stages: height/width rules, OSM geometry assembly + repair, process outputs, determinism, offline."""

import json
import shutil
import sys
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import pytest

TOOL = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(TOOL))

from mapgen import common, download, process  # noqa: E402
from mapgen.common import StageError  # noqa: E402
from mapgen.config import BuildingsConfig, RoadsConfig, load_config  # noqa: E402
from mapgen.sources import dem, osm  # noqa: E402

FIXTURE = TOOL / "tests" / "fixtures" / "data" / "mini_osm.json"


# ---------------------------------------------------------------- rules


@pytest.mark.parametrize("tags,height,source,estimated,levels", [
	({"building": "yes", "height": "12.5"}, 12.5, "osm:height", [], None),
	({"building": "yes", "height": "41 ft"}, 12.5, "osm:height", [], None),
	({"building": "yes", "height": "10", "building:levels": "2"}, 10.0, "osm:height", [], 2.0),
	({"building": "yes", "building:levels": "3"}, 9.6, "osm:building:levels", [], 3.0),
	({"building": "yes", "building:levels": "4;5"}, 12.6, "osm:building:levels", [], 4.0),
	({"building": "apartments"}, 15.0, "estimated:type_default", ["height", "levels"], 5.0),
	({"building": "house"}, 6.0, "estimated:type_default", ["height", "levels"], 2.0),
	({"building": "yes"}, 12.0, "estimated:global_default", ["height", "levels"], 4.0),
	({"building": "weird_type"}, 12.0, "estimated:global_default", ["height", "levels"], 4.0),
	({"building": "yes", "height": "0"}, 12.0, "estimated:global_default", ["height", "levels"], 4.0),
	({"building": "yes", "height": "abc", "building:levels": "1"}, 3.6, "osm:building:levels", [], 1.0),
	({"building": "shed", "height": "1.8"}, 2.5, "osm:height", ["height"], None),  # raised to min_height_m
])
def test_height_rule(tags, height, source, estimated, levels):
	props, est = process.building_props(tags, BuildingsConfig())
	assert props["height"] == height
	assert props["height_source"] == source
	assert est == estimated
	assert props["levels"] == levels


def test_building_props_extras():
	props, est = process.building_props({"building": "yes", "building:levels": "3", "min_height": "3",
		"roof:shape": "flat", "addr:street": "202/8. Sokak", "addr:housenumber": "5", "name": "X"}, BuildingsConfig())
	assert props["min_height"] == 3.0 and props["roof_shape"] == "flat"
	assert props["address"] == "202/8. Sokak 5" and props["name"] == "X" and est == []


@pytest.mark.parametrize("tags,highway,width,source", [
	({"width": "7"}, "residential", 7.0, "osm:width"),
	({"width": "7,5 m", "lanes": "4"}, "primary", 7.5, "osm:width"),
	({"lanes": "2"}, "secondary", 6.0, "estimated:lanes"),
	({"width": "wide", "lanes": "3"}, "primary", 9.0, "estimated:lanes"),
	({}, "residential", 6.5, "estimated:class_default"),
	({}, "secondary_link", 10.0, "estimated:class_default"),
	({}, "footway", 2.0, "estimated:class_default"),
	({}, "road", 6.0, "estimated:class_default"),
])
def test_width_rule(tags, highway, width, source):
	assert process.road_width(tags, highway, RoadsConfig()) == (width, source)


@pytest.mark.parametrize("tags,expected", [
	({"sidewalk": "both"}, "both"), ({"sidewalk": "yes"}, "both"), ({"sidewalk": "none"}, "no"),
	({"sidewalk": "separate"}, "separate"), ({"sidewalk": "left"}, "left"), ({}, "unknown"),
	({"sidewalk:both": "no"}, "no"), ({"sidewalk:left": "yes", "sidewalk:right": "no"}, "left"),
	({"sidewalk:left": "yes", "sidewalk:right": "yes"}, "both"), ({"sidewalk:right": "separate"}, "separate"),
])
def test_sidewalk_normalisation(tags, expected):
	assert process.normalise_sidewalk(tags) == expected


def test_classify_kinds():
	cfg = SimpleNamespace(buildings=BuildingsConfig(), roads=RoadsConfig())
	assert process.classify({"highway": "residential"}, "line", cfg)[0] == "road"
	assert process.classify({"highway": "footway"}, "line", cfg)[0] == "path"
	assert process.classify({"highway": "pedestrian", "area": "yes"}, "polygon", cfg)[1]["area"] is True
	assert process.classify({"highway": "construction"}, "line", cfg)[0] is None
	assert process.classify({"leisure": "park"}, "polygon", cfg)[1]["area_type"] == "park"
	assert process.classify({"amenity": "parking"}, "polygon", cfg)[1]["area_type"] == "parking"
	assert process.classify({"landuse": "residential"}, "polygon", cfg)[1]["area_type"] == "other"
	assert process.classify({"natural": "tree"}, "point", cfg)[0] == "tree"
	assert process.classify({"shop": "bakery", "name": "Fırın"}, "point", cfg)[1] == {"shop": "bakery", "name": "Fırın"}
	assert process.classify({"barrier": "wall"}, "line", cfg)[0] == "barrier"
	assert process.classify({"building": "yes"}, "point", cfg)[0] is None
	assert process.way_is_area({"highway": "residential"}, True) is False
	assert process.way_is_area({"barrier": "fence"}, True) is False
	assert process.way_is_area({"leisure": "park"}, True) is True
	assert process.way_is_area({"leisure": "park"}, False) is False


# ---------------------------------------------------------------- geometry


def test_join_rings_out_of_order_and_reversed():
	rings, open_count = osm.join_rings([[1, 2, 3], [5, 1], [3, 4], [5, 4]])
	assert open_count == 0 and len(rings) == 1
	assert rings[0][0] == rings[0][-1] and sorted(set(rings[0])) == [1, 2, 3, 4, 5]
	rings, open_count = osm.join_rings([[1, 2, 3], [3, 4]])
	assert rings == [] and open_count == 1


def test_multipolygon_assembly_with_hole():
	data = json.loads(FIXTURE.read_text())
	o = osm.OsmData(data)
	geom, info = osm.relation_polygon(o, o.relations[4001])
	assert info == {"rings": 2, "open_chains": 0, "missing_members": 0}
	assert geom.geom_type == "Polygon" and geom.is_valid and len(geom.interiors) == 1


def test_nesting_island_in_hole_ignores_roles():
	sq = lambda a, b: [(a, a), (b, a), (b, b), (a, b), (a, a)]  # noqa: E731
	g = osm.polygon_from_rings([sq(4, 6), sq(0, 10), sq(2, 8)])  # outer, hole, island (any order)
	assert g.geom_type == "MultiPolygon" and g.area == pytest.approx(100 - 36 + 4)
	assert sorted(len(p.interiors) for p in g.geoms) == [0, 1]


def test_make_valid_repairs_bowtie():
	from shapely.geometry import Polygon
	bow = Polygon([(0, 0), (10, 10), (10, 0), (0, 10), (0, 0)])
	assert not bow.is_valid
	fixed, repaired = osm.repair_polygonal(bow)
	assert repaired and fixed.is_valid and fixed.area == pytest.approx(50)
	ok, repaired = osm.repair_polygonal(Polygon([(0, 0), (1, 0), (1, 1)]))
	assert not repaired and ok.area == pytest.approx(0.5)
	line_only, repaired = osm.repair_polygonal(Polygon([(0, 0), (1, 1), (2, 2), (0, 0)]))
	assert line_only is None and repaired


def test_dem_tiles_and_parse_length():
	src = dem.DEM_SOURCES["copernicus_glo30"]
	assert src.tiles_for((27.17, 38.37, 27.19, 38.39)) == ["Copernicus_DSM_COG_10_N38_00_E027_00_DEM"]
	assert src.tiles_for((26.9, 37.9, 27.1, 38.1)) == [
		"Copernicus_DSM_COG_10_N37_00_E026_00_DEM", "Copernicus_DSM_COG_10_N37_00_E027_00_DEM",
		"Copernicus_DSM_COG_10_N38_00_E026_00_DEM", "Copernicus_DSM_COG_10_N38_00_E027_00_DEM"]
	assert src.tiles_for((-0.5, -0.5, -0.2, -0.2)) == ["Copernicus_DSM_COG_10_S01_00_W001_00_DEM"]
	assert process.parse_length("3'6\"") == pytest.approx(1.0668)
	assert process.parse_length("-2") is None and process.parse_length(None) is None


# ---------------------------------------------------------------- full stage on fixtures


@pytest.fixture
def mini_map(tmp_path, monkeypatch):
	"""A config + fake cache (fixture OSM, synthetic DEM sloping up to the north-east) in tmp dirs."""
	import rasterio
	from rasterio.transform import from_origin

	monkeypatch.setattr(common, "CACHE_DIR", tmp_path / "cache")
	monkeypatch.setattr(common, "WORK_DIR", tmp_path / "work")
	(tmp_path / "mini.yaml").write_text(
		"map_id: mini\narea:\n  bbox: {south: 38.37328, west: 27.18589, north: 38.37472, east: 27.18772}\n"
		"  margin_m: 20\n", encoding="utf-8")
	cfg = load_config(tmp_path / "mini.yaml")
	js, meta = osm.cache_paths_for(cfg)
	js.parent.mkdir(parents=True)
	shutil.copy(FIXTURE, js)
	common.write_json(meta, {"url": "fixture", "query": osm.query_for(cfg), "retrieved_at": "2026-01-01T00:00:00+00:00",
		"osm_base_timestamp": "2026-01-01T00:00:00Z", "element_count": 62, "sha256": common.file_sha256(js),
		"attribution": osm.ATTRIBUTION, "license": osm.LICENSE})
	tif, dmeta = dem.cache_paths_for(cfg)
	tif.parent.mkdir(parents=True)
	w, s, e, n = dem.dem_bbox_for(cfg)
	px = 1 / 3600
	cols, rows = int((e - w) / px) + 2, int((n - s) / px) + 2
	r, c = np.mgrid[0:rows, 0:cols]
	band = (100.0 + 0.5 * c + 1.0 * (rows - r)).astype(np.float32)  # rises east and north
	with rasterio.open(tif, "w", driver="GTiff", width=cols, height=rows, count=1, dtype="float32",
			crs="EPSG:4326", transform=from_origin(w, n, px, px)) as dst:
		dst.write(band, 1)
	common.write_json(dmeta, {"dataset": "copernicus_glo30", "tile_ids": ["fixture"], "crs": "EPSG:4326",
		"native_resolution_arcsec": [1.0, 1.0], "native_resolution_m": [24.27, 30.83], "vertical_datum": "EGM2008",
		"retrieved_at": "2026-01-02T00:00:00+00:00", "sha256": common.file_sha256(tif), "attribution": "fixture DEM",
		"shape": [rows, cols]})
	return cfg


def _load(cfg):
	d = common.map_work_dir(cfg.map_id) / "processed"
	return {p.name: p.read_bytes() for p in sorted(d.iterdir())}


def test_process_outputs(mini_map):
	cfg = mini_map
	stats = process.run(cfg)
	out = common.map_work_dir(cfg.map_id) / "processed"
	doc = json.loads((out / "features.json").read_text())
	feats = {f["id"]: f for f in doc["features"]}
	assert [f["id"] for f in doc["features"]] == sorted(feats)
	assert doc["crs"] == "EPSG:32635" and doc["generated_at"] == "2026-01-02T00:00:00+00:00"
	assert doc["origin"]["easting"] == round(doc["origin"]["easting"])
	# buildings: height rule, repair, centroid rule
	assert feats["way/1001"]["props"]["height"] == 9.6 and feats["way/1001"]["estimated"] == []
	assert feats["way/1002"]["props"]["height_source"] == "osm:height"
	assert feats["way/1002"]["props"]["address"] == "202/8. Sokak 5"
	assert feats["way/1003"]["props"]["height"] == 6.0 and feats["way/1003"]["estimated"] == ["height", "levels"]
	assert feats["way/1004"]["kind"] == "building" and feats["way/1004"]["geometry"]["type"] == "MultiPolygon"
	assert "way/1005" not in feats
	assert stats["repaired"] == 1
	assert stats["buildings"]["height_source"] == {"estimated:global_default": 1, "estimated:type_default": 2, "osm:building:levels": 1, "osm:height": 1}
	# roads: clipped to the area, width rule, sidewalk
	r = feats["way/2001"]
	xs = [p[0] for p in r["geometry"]["coordinates"]]
	minx, miny, maxx, maxy = (min(p[0] for p in doc["area"]["coordinates"][0]), min(p[1] for p in doc["area"]["coordinates"][0]),
		max(p[0] for p in doc["area"]["coordinates"][0]), max(p[1] for p in doc["area"]["coordinates"][0]))
	assert min(xs) >= minx - 1e-6 and max(xs) <= maxx + 1e-6 and max(xs) - min(xs) > 150
	assert (r["props"]["width"], r["props"]["width_source"], r["estimated"]) == (7.0, "osm:width", [])
	s = feats["way/2002"]["props"]
	assert (s["width"], s["width_source"], s["sidewalk"], s["lanes"]) == (6.0, "estimated:lanes", "both", 2)
	assert feats["way/2003"]["props"]["width_source"] == "estimated:class_default"
	assert feats["way/2004"]["kind"] == "path" and feats["way/2004"]["props"]["footway"] == "sidewalk"
	assert "way/2005" not in feats and stats["dropped"]["degenerate_length"] == 1
	# multipolygon park with hole, tree, poi, barrier
	park = feats["relation/4001"]
	assert park["kind"] == "area" and park["props"]["area_type"] == "park" and len(park["geometry"]["coordinates"]) == 2
	assert park["provenance"]["tags"]["name"] == "Test Parkı" and park["provenance"]["osm_type"] == "relation"
	assert "way/3001" not in feats  # untagged member ways are not features
	assert feats["node/" + str(next(i for i, f in feats.items() if f["kind"] == "tree")).split("/")[1]]["props"] == {}
	assert any(f["kind"] == "poi" and f["props"]["amenity"] == "pharmacy" for f in feats.values())
	assert any(f["kind"] == "barrier" and f["props"]["barrier"] == "bollard" for f in feats.values())
	for f in feats.values():
		g = f["ground"]
		assert g["min"] <= g["mean"] <= g["max"]
		assert f["provenance"]["source"] == "openstreetmap" and f["provenance"]["retrieved_at"]
	# terrain grid: rows grow north, so heights increase with the row index (the DEM rises northward)
	t = np.load(out / "terrain.npz")
	h = t["heights"]
	assert h.dtype == np.float32 and h.ndim == 2
	assert float(t["dx"]) == 24.27 and float(t["dy"]) == 30.83
	assert np.all(np.diff(h[:, h.shape[1] // 2]) > 0) and np.all(np.diff(h[h.shape[0] // 2, :]) > 0)
	assert float(t["x0"]) <= minx - 20 and float(t["y0"]) <= miny - 20
	assert float(t["x0"]) + (h.shape[1] - 1) * 24.27 >= maxx + 20 and float(t["y0"]) + (h.shape[0] - 1) * 30.83 >= maxy + 20
	tj = json.loads((out / "terrain.json").read_text())
	assert tj["vertical_origin_m"] == doc["vertical_origin_m"]
	# the origin is the centre, so local z there is ~0
	sampler = process.TerrainGrid(h, float(t["x0"]), float(t["y0"]), 24.27, 30.83)
	assert abs(float(sampler.sample([0.0], [0.0])[0])) < 0.1


def test_process_is_deterministic(mini_map):
	process.run(mini_map)
	first = _load(mini_map)
	process.run(mini_map)
	assert _load(mini_map) == first
	assert set(first) == {"features.json", "stats.json", "terrain.json", "terrain.npz"}


def test_offline_download(mini_map, monkeypatch, tmp_path):
	import requests

	def boom(*a, **k):
		raise AssertionError("network used in --offline")
	monkeypatch.setattr(requests, "post", boom)
	monkeypatch.setattr(requests, "head", boom)
	res = download.run(mini_map, offline=True)
	assert res["osm"]["meta"]["element_count"] == 62
	monkeypatch.setattr(common, "CACHE_DIR", tmp_path / "empty")
	with pytest.raises(StageError, match="offline"):
		download.run(mini_map, offline=True)
	with pytest.raises(StageError, match="download"):
		process.run(mini_map)
