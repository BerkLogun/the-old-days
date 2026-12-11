"""Content margin + building fill (Microsoft ML footprints): source module, merge filters, provenance, determinism."""

import gzip
import json
import sys
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import pytest
from shapely.geometry import LineString, box, shape

TOOL = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(TOOL))

from mapgen import common, download, minimap, process  # noqa: E402
from mapgen.common import StageError  # noqa: E402
from mapgen.config import BuildingsConfig, RoadsConfig, load_config  # noqa: E402
from mapgen.sources import msbuildings, osm  # noqa: E402

from test_process import mini_map  # noqa: E402,F401  (fixture)


# ---------------------------------------------------------------- source module


def test_quadkeys():
	# Buca, İzmir lies in the zoom-9 tile the dataset lists as 122100310
	assert msbuildings.quadkeys_for((27.175, 38.372, 27.191, 38.386)) == ["122100310"]
	assert msbuildings.quadkey(0, 0, 3) == "000" and msbuildings.quadkey(7, 7, 3) == "333"
	assert msbuildings.quadkey(1, 0, 1) == "1" and msbuildings.quadkey(0, 1, 1) == "2"
	# a bbox across a tile edge gets both tiles
	assert len(msbuildings.quadkeys_for((-0.01, 10.0, 0.01, 10.01), zoom=9)) == 2


def test_parse_index():
	text = ("Location,QuadKey,Url,Size,UploadDate\n"
		"Turkey,122100310,https://x/global-buildings/2026-02-03/a/RegionName=Turkey/quadkey=122100310/p.csv.gz,36.3MB,2026-02-23\n"
		"Asia,122100310,https://x/global-buildings/2026-02-03/a/RegionName=Asia/quadkey=122100310/q.csv.gz,21.3KB,2026-02-23\n"
		"Turkey,122100311,https://x/global-buildings/2026-02-03/a/r.csv.gz,1MB,2026-02-23\n")
	rows = msbuildings.parse_index(text, ["122100310"])
	assert [r["region"] for r in rows] == ["Asia", "Turkey"]
	assert {r["release"] for r in rows} == {"2026-02-03"}


def _line(ring, conf=0.95, height=-1.0):
	return json.dumps({"type": "Feature", "properties": {"height": height, "confidence": conf},
		"geometry": {"type": "Polygon", "coordinates": [ring]}})


def test_extract_and_ids():
	inside = [[27.18, 38.37], [27.1801, 38.37], [27.1801, 38.3701], [27.18, 38.3701], [27.18, 38.37]]
	outside = [[28.0, 39.0], [28.001, 39.0], [28.001, 39.001], [28.0, 39.001], [28.0, 39.0]]
	lines = [_line(inside), "", _line(outside)]
	got = msbuildings.extract(lines, (27.17, 38.36, 27.19, 38.38), "Turkey", "122100310")
	assert len(got) == 1
	f = got[0]
	assert f["id"].startswith("msft/") and len(f["id"]) == len("msft/") + 12
	assert f["id"] == msbuildings.footprint_id([inside])  # stable: from the coordinates only
	assert f["properties"] == {"confidence": 0.95, "height": -1.0, "region": "Turkey", "quadkey": "122100310", "line": 1}


# ---------------------------------------------------------------- merge filters (local coordinates)


class _Grid:
	def sample(self, xs, ys):
		return np.zeros(len(np.atleast_1d(xs)))


def _osm(fid, kind, geom, **props):
	return {"id": fid, "kind": kind, "_geom": geom, "props": props, "provenance": {"source": "openstreetmap", "tags": {}},
		"estimated": [], "geometry": process.to_geojson(geom)}


def _cand(fid, geom, conf=0.95):
	return {"id": fid, "properties": {"confidence": conf, "height": -1.0, "region": "Turkey", "quadkey": "q", "line": 1},
		"geometry": {"type": "Polygon", "coordinates": [list(geom.exterior.coords)]}}


MOD = SimpleNamespace(SOURCE=msbuildings.SOURCE, DATASET=msbuildings.DATASET, LICENSE=msbuildings.LICENSE)


def _fill(cands, **bcfg):
	feats = {
		"way/1": _osm("way/1", "building", box(0, 0, 10, 10), building="yes"),
		"way/2": _osm("way/2", "road", LineString([(-50, 20), (50, 20)]), highway="residential", width=6.5),
		"way/3": _osm("way/3", "area", box(30, -30, 60, 0), area_type="pitch"),
	}
	cfg = SimpleNamespace(buildings=BuildingsConfig(fill_sources=["microsoft"], **bcfg), roads=RoadsConfig())
	stats = process.fill_buildings(feats, cands, {"release": "2026-02-03", "retrieved_at": "2026-12-11T00:00:00+00:00"},
		MOD, cfg, box(-100, -100, 100, 100), lambda x, y: (x, y), _Grid())
	return feats, stats


CANDIDATES = [
	_cand("msft/a", box(-40, -40, -25, -25)),            # free: added as is
	_cand("msft/b", box(1, 1, 9, 9)),                    # under an OSM building
	_cand("msft/c", box(8, -5, 20, 5)),                  # 8 % under an OSM building: clipped off it
	_cand("msft/d", box(-10, 15, 0, 25)),                # across the road: 34 % in the 1.7 m corridor
	_cand("msft/e", box(-10, 21, 0, 31)),                # 7 % in the corridor: clipped off it
	_cand("msft/f", box(35, -25, 45, -15)),              # inside a pitch
	_cand("msft/g", box(-60, -60, -58, -58)),            # 4 m²
	_cand("msft/h", box(-35, -35, -20, -20)),            # 44 % under msft/a (accepted first)
	_cand("msft/i", box(60, 60, 70, 70), conf=0.5),      # low confidence (with the 0.8 filter)
	_cand("msft/z", box(150, 150, 160, 160)),            # outside the content area: not a candidate
]


def test_fill_filters_and_provenance():
	feats, stats = _fill(CANDIDATES, fill_min_confidence=0.8)
	added = sorted(k for k in feats if k.startswith("msft/"))
	assert added == ["msft/a", "msft/c", "msft/e"]
	assert stats["candidates"] == 9 and stats["added"] == 3
	assert stats["rejected"] == {"in_open_area": 1, "low_confidence": 1, "on_road_corridor": 1,
		"overlaps_fill_building": 1, "overlaps_osm_building": 1, "too_small": 1}
	a, c, e = feats["msft/a"], feats["msft/c"], feats["msft/e"]
	assert a["_geom"].equals(box(-40, -40, -25, -25)) and a["provenance"]["footprint"]["clipped_by"] == []
	# clipped: never overlaps the OSM building / the road corridor afterwards
	assert c["provenance"]["footprint"]["clipped_by"] == ["osm_buildings"]
	assert c["_geom"].intersection(box(0, 0, 10, 10)).area < 1e-6 and c["_geom"].area == pytest.approx(110.0, abs=0.01)
	assert e["provenance"]["footprint"]["clipped_by"] == ["road_corridor"]
	assert e["_geom"].bounds[1] == pytest.approx(21.7, abs=0.001)
	assert stats["clipped"] == 2 and stats["added_m2"] == pytest.approx(225 + 110 + 93, abs=0.1)
	# provenance + estimated flags + the default height rule of an untagged building
	p = a["provenance"]
	assert p["source"] == "microsoft_ml_footprints" and p["release"] == "2026-02-03" and p["confidence"] == 0.95
	assert p["source_height_m"] is None and p["tags"] == {} and p["license"] == "ODbL-1.0"
	assert a["kind"] == "building" and a["props"]["building"] == "yes"
	assert a["props"]["height"] == 12.0 and a["props"]["height_source"] == "estimated:global_default"
	assert a["estimated"] == ["height", "levels"]
	# < 50 m²: one storey, not the 4-storey default
	assert stats["small_or_in_green"] == 0
	f2, s2 = _fill([_cand("msft/s", box(-40, -40, -34, -34))])
	assert f2["msft/s"]["props"]["height_source"] == "estimated:fill_small" and f2["msft/s"]["props"]["levels"] == 1.0
	assert f2["msft/s"]["props"]["height"] == 3.0 and s2["small_or_in_green"] == 1


def test_fill_is_order_independent():
	f1, s1 = _fill(CANDIDATES)
	f2, s2 = _fill(list(reversed(CANDIDATES)))
	assert s1 == s2
	assert {k: v["geometry"] for k, v in f1.items()} == {k: v["geometry"] for k, v in f2.items()}


def test_fill_thresholds():
	# a looser OSM-overlap threshold lets the half-covered candidate through, clipped
	half = [_cand("msft/k", box(5, 0, 15, 10))]
	assert _fill(half)[1]["rejected"] == {"overlaps_osm_building": 1}
	feats, stats = _fill(half, fill_max_osm_overlap=0.6)
	# it loses 50 % to the clip, which is the most a candidate may lose
	assert stats["added"] == 1 and feats["msft/k"]["_geom"].area == pytest.approx(50.0, abs=0.01)
	feats, stats = _fill([_cand("msft/k", box(4, 0, 14, 10))], fill_max_osm_overlap=0.7)
	assert stats["rejected"] == {"clipped_away": 1}


# ---------------------------------------------------------------- config


def test_config_keys(tmp_path):
	p = tmp_path / "m.yaml"
	p.write_text("map_id: m\narea:\n  bbox: {south: 38.373, west: 27.185, north: 38.375, east: 27.188}\n", encoding="utf-8")
	cfg = load_config(p)
	assert cfg.area.content_margin_m == 40 and cfg.buildings.fill_sources == []
	for bad, msg in [("buildings: {fill_sources: [google]}", "fill_sources"),
			("buildings: {fill_max_osm_overlap: 2}", "fill_max_osm_overlap"),
			("area: {bbox: {south: 38.373, west: 27.185, north: 38.375, east: 27.188}, content_margin_m: 80}", "content_margin_m")]:
		text = p.read_text().split("area:")[0] if bad.startswith("area") else p.read_text()
		p.write_text(text + bad + "\n", encoding="utf-8")
		with pytest.raises(StageError, match=msg):
			load_config(p)
		p.write_text("map_id: m\narea:\n  bbox: {south: 38.373, west: 27.185, north: 38.375, east: 27.188}\n", encoding="utf-8")
	for name in ("buca_ataturk", "buca_prototype"):
		c = load_config(TOOL / "maps" / f"{name}.yaml")
		assert c.buildings.fill_sources == ["microsoft"] and c.area.content_margin_m == 40


def test_download_margin_covers_content(tmp_path):
	p = tmp_path / "m.yaml"
	p.write_text("map_id: m\narea:\n  bbox: {south: 38.373, west: 27.185, north: 38.375, east: 27.188}\n"
		"  margin_m: 20\n  content_margin_m: 50\n", encoding="utf-8")
	cfg = load_config(p)
	assert osm.download_margin_m(cfg) == 50
	assert msbuildings.bbox_for(cfg) == osm.margin_bbox(cfg.area_polygon_lonlat().bounds, 50)


# ---------------------------------------------------------------- full process stage


def _set_margin(cfg, m):
	cfg.area.content_margin_m = m
	return cfg


def test_content_margin(mini_map, monkeypatch):  # noqa: F811
	cfg = mini_map
	# the fixture cached OSM for the default (40 m) download margin; keep using it
	fixed = osm.cache_paths_for(cfg)
	monkeypatch.setattr(osm, "cache_paths_for", lambda c: fixed)
	out = common.map_work_dir(cfg.map_id) / "processed"
	process.run(_set_margin(cfg, 0.0))
	d0 = json.loads((out / "features.json").read_text())
	s0 = json.loads((out / "stats.json").read_text())
	process.run(_set_margin(cfg, 30.0))
	d1 = json.loads((out / "features.json").read_text())
	s1 = json.loads((out / "stats.json").read_text())
	core = shape(d1["core_area"])
	assert shape(d0["area"]).equals_exact(core, 1e-6) and d1["content_margin_m"] == 30.0
	# the built extent is the area grown by the margin
	assert shape(d1["area"]).hausdorff_distance(core.buffer(30.0)) < 0.5
	assert shape(d1["area"]).area > core.area
	# a road crossing the area edge now continues 30 m past it on both sides (way/2001 runs east-west past both edges)
	f0 = {f["id"]: f for f in d0["features"]}
	f1 = {f["id"]: f for f in d1["features"]}
	l0, l1 = shape(f0["way/2001"]["geometry"]).length, shape(f1["way/2001"]["geometry"]).length
	assert l1 == pytest.approx(l0 + 60.0, abs=1.0)
	assert s1["content"]["road_length_m"]["core"] == pytest.approx(s0["content"]["road_length_m"]["core"], abs=0.5)
	assert s1["content"]["road_length_m"]["band"] > 50 and s0["content"]["road_length_m"]["band"] == 0
	assert s1["content"]["core_area_m2"] == pytest.approx(core.area, abs=1)


def test_content_area_fills_enclaves():
	ring = box(0, 0, 100, 100).difference(box(30, 30, 70, 70))     # a 40 m hole
	assert len(process.content_area(ring, 10).interiors) == 0       # 20 m left after growing: filled
	assert process.content_area(ring, 10).area == pytest.approx(box(-10, -10, 110, 110).area, rel=0.01)
	assert process.content_area(ring, 0).equals(ring)


@pytest.fixture
def mini_fill(mini_map):  # noqa: F811
	"""mini_map with buildings.fill_sources = [microsoft] and a fake Microsoft cache."""
	cfg = mini_map
	cfg.buildings.fill_sources = ["microsoft"]
	gj, meta = msbuildings.cache_paths_for(cfg)

	def sq(lon, lat, d=0.0001):
		return [[lon, lat], [lon + d, lat], [lon + d, lat + d], [lon, lat + d], [lon, lat]]
	rings = [sq(27.1874, 38.3734), sq(27.1878, 38.37395), sq(27.18600, 38.3731, 0.00001)]
	feats = [{"type": "Feature", "id": msbuildings.footprint_id([r]), "geometry": {"type": "Polygon", "coordinates": [r]},
		"properties": {"confidence": 0.97, "height": -1.0, "region": "Turkey", "quadkey": "122100310", "line": k + 1}}
		for k, r in enumerate(rings)]
	gj.parent.mkdir(parents=True, exist_ok=True)
	common.write_json(gj, {"type": "FeatureCollection", "features": sorted(feats, key=lambda f: f["id"])})
	common.write_json(meta, {"dataset": msbuildings.DATASET, "release": "2026-02-03", "tiles": [], "feature_count": 3,
		"retrieved_at": "2026-01-03T00:00:00+00:00", "sha256": common.file_sha256(gj), "license": msbuildings.LICENSE,
		"attribution": msbuildings.ATTRIBUTION})
	return cfg


def test_process_with_fill(mini_fill):
	cfg = mini_fill
	stats = process.run(cfg)
	out = common.map_work_dir(cfg.map_id) / "processed"
	first = {p.name: p.read_bytes() for p in sorted(out.iterdir())}
	doc = json.loads(first["features.json"])
	ms = [f for f in doc["features"] if f["provenance"]["source"] == "microsoft_ml_footprints"]
	fs = stats["building_fill"]["microsoft"]
	# the free square is added, the one on Test Sokak (way/2001, lat 38.374) and the 1 m one are not
	assert fs["candidates"] == 3 and fs["added"] == 1 and fs["rejected"] == {"on_road_corridor": 1, "too_small": 1}
	assert len(ms) == 1 and ms[0]["kind"] == "building" and ms[0]["estimated"] == ["height", "levels"]
	assert ms[0]["provenance"]["release"] == "2026-02-03" and ms[0]["provenance"]["confidence"] == 0.97
	assert msbuildings.ATTRIBUTION in doc["attribution"] and doc["source"]["microsoft"]["release"] == "2026-02-03"
	assert doc["generated_at"] == "2026-01-03T00:00:00+00:00"   # the newest source retrieval, not the clock
	assert stats["content"]["buildings_core"]["by_source"]["microsoft_ml_footprints"] == 1
	assert minimap.attribution_for(doc) == "© OpenStreetMap contributors; Microsoft (building footprints, ODbL)"
	# rerun: byte-identical
	process.run(cfg)
	assert {p.name: p.read_bytes() for p in sorted(out.iterdir())} == first


def test_fill_offline_and_missing_cache(mini_fill, monkeypatch):
	import requests

	def boom(*a, **k):
		raise AssertionError("network used in --offline")
	monkeypatch.setattr(requests, "get", boom)
	monkeypatch.setattr(requests, "post", boom)
	monkeypatch.setattr(requests, "head", boom)
	res = download.run(mini_fill, offline=True)
	assert res["microsoft"]["meta"]["feature_count"] == 3
	gj, _ = msbuildings.cache_paths_for(mini_fill)
	gj.write_text(gj.read_text() + " ")
	with pytest.raises(StageError, match="sha256"):
		process.run(mini_fill)
	gj.unlink()
	with pytest.raises(StageError, match="offline"):
		download.run(mini_fill, offline=True)


def test_fetch_extracts_from_tiles(mini_map, monkeypatch):  # noqa: F811
	"""download: index lookup by quadkey, tile cached as <region>_<quadkey>.csv.gz, bbox extract + meta."""
	cfg = mini_map
	cfg.buildings.fill_sources = ["microsoft"]
	w, s, e, n = msbuildings.bbox_for(cfg)
	qk = msbuildings.quadkeys_for((w, s, e, n))[0]
	ring = [[w + 1e-4, s + 1e-4], [w + 2e-4, s + 1e-4], [w + 2e-4, s + 2e-4], [w + 1e-4, s + 2e-4], [w + 1e-4, s + 1e-4]]
	far = [[0.0, 0.0], [0.001, 0.0], [0.001, 0.001], [0.0, 0.001], [0.0, 0.0]]
	tile = gzip.compress((_line(ring) + "\n" + _line(far) + "\n").encode())
	url = f"https://x/global-buildings/2026-02-03/g/RegionName=Turkey/quadkey={qk}/p.csv.gz"
	index = f"Location,QuadKey,Url,Size,UploadDate\nTurkey,{qk},{url},1KB,2026-02-23\n".encode()
	calls = []

	def get(u, timeout=0):
		calls.append(u)
		return index if u == msbuildings.INDEX_URL else tile
	monkeypatch.setattr(msbuildings, "_http_get", get)
	meta = msbuildings.fetch(cfg)
	assert calls == [msbuildings.INDEX_URL, url]
	assert meta["feature_count"] == 1 and meta["release"] == "2026-02-03" and meta["tiles"][0]["file"] == f"turkey_{qk}.csv.gz"
	assert msbuildings.tile_path("Turkey", qk).is_file()
	feats, m2 = msbuildings.load_cached(cfg)
	assert m2 == meta and feats[0]["id"] == msbuildings.footprint_id([ring])
	# cached: no network on the second call; --force re-reads the index but reuses nothing stale
	calls.clear()
	assert msbuildings.fetch(cfg) == meta and calls == []
