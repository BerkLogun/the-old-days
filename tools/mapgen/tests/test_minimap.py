"""minimap.py: the in-game map image + its world rectangle, labels, determinism."""

import json
import sys
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from mapgen import minimap  # noqa: E402

AREA = [[-100.0, -80.0], [100.0, -80.0], [100.0, 120.0], [-100.0, 120.0], [-100.0, -80.0]]


def _road(fid, coords, name, highway="residential", width=8.0, **extra):
	props = {"highway": highway, "name": name, "width": width, "layer": 0, "tunnel": False}
	props.update(extra)
	return {"id": fid, "kind": "road", "geometry": {"type": "LineString", "coordinates": coords}, "props": props}


def _rect(x0, y0, x1, y1):
	return [[x0, y0], [x1, y0], [x1, y1], [x0, y1], [x0, y0]]


def doc(features=None):
	feats = features if features is not None else [
		_road("way/1", [[-100.0, 0.0], [100.0, 0.0]], "Atatürk Caddesi", "secondary", 10.0),
		_road("way/2", [[30.0, 0.0], [30.0, 120.0]], "Çiğdem Sokağı"),
		{"id": "way/3", "kind": "building", "geometry": {"type": "Polygon", "coordinates": [_rect(-60, 20, -30, 40)]},
			"props": {"building": "yes"}},
		{"id": "way/4", "kind": "area", "geometry": {"type": "Polygon", "coordinates": [_rect(-90, 60, 10, 115)]},
			"props": {"area_type": "park", "name": "Güzel Parkı"}},
		{"id": "way/5", "kind": "path", "geometry": {"type": "LineString", "coordinates": [[-80, 70], [0, 110]]},
			"props": {"highway": "footway", "name": None, "width": 2.0}},
	]
	return {"map_id": "t", "area": {"type": "Polygon", "coordinates": [AREA]}, "features": feats}


def pixel_of(info, x_godot, z_godot):
	"""Godot world -> image pixel through minimap.json only (as the game does)."""
	r = info["world_rect"]
	m = info["metres_per_pixel"]
	return int((x_godot - r["x_min"]) / m), int((z_godot - r["z_min"]) / m)


@pytest.fixture(scope="module")
def out(tmp_path_factory):
	d = tmp_path_factory.mktemp("minimap")
	files = minimap.write(doc(), d, map_id="t", title="Test — Şehir")
	img = np.asarray(Image.open(files["png"]).convert("RGB"))
	info = json.loads(files["json"].read_text(encoding="utf-8"))
	return files, img, info


def test_writes_png_and_json(out):
	files, img, info = out
	assert files["png"].name == "minimap.png" and files["json"].name == "minimap.json"
	assert img.shape[1] == info["width"] and img.shape[0] == info["height"]
	assert info["map_id"] == "t" and info["title"] == "Test — Şehir"
	assert info["attribution"] == "© OpenStreetMap contributors"
	assert info["north"] == "-z" and info["image"] == "minimap.png"
	assert info["metres_per_pixel"] == 0.5   # small map: 2 px per metre


def test_rect_math(out):
	_files, _img, info = out
	r, m = info["world_rect"], info["metres_per_pixel"]
	assert r["x_max"] - r["x_min"] == pytest.approx(info["width"] * m)
	assert r["z_max"] - r["z_min"] == pytest.approx(info["height"] * m)
	loc = info["local_rect"]
	assert r["z_min"] == pytest.approx(-loc["y_max"]) and r["z_max"] == pytest.approx(-loc["y_min"])
	# covers the area plus the margin on every side
	assert r["x_min"] <= -100 - minimap.MARGIN_M + 1e-6 and r["x_max"] >= 100 + minimap.MARGIN_M - 1e-6
	assert r["z_min"] <= -120 - minimap.MARGIN_M + 1e-6 and r["z_max"] >= 80 + minimap.MARGIN_M - 1e-6


def test_features_land_where_the_json_says(out):
	_files, img, info = out
	# building centre: local (-45, 30) -> Godot (x, z) = (-45, -30)
	c, r = pixel_of(info, -45.0, -30.0)
	assert tuple(img[r, c]) == minimap.BUILDING
	# the secondary road at local y = 0 (Godot z = 0), away from labels
	c, r = pixel_of(info, -80.0, 0.0)
	assert tuple(img[r, c]) in (minimap.ROAD_COLOURS["secondary"], minimap.LABEL_TEXT, minimap.LABEL_HALO)
	c, r = pixel_of(info, 60.0, -3.0)
	assert tuple(img[r, c]) in (minimap.ROAD_COLOURS["secondary"], minimap.LABEL_TEXT, minimap.LABEL_HALO)
	# beside the 10 m road (7 m from the centreline): land
	c, r = pixel_of(info, -80.0, -7.0)
	assert tuple(img[r, c]) == minimap.LAND
	# outside the area: the dark border
	c, r = pixel_of(info, -110.0, 50.0)
	assert tuple(img[r, c]) == minimap.OUTSIDE


def test_north_is_up(out):
	_files, img, info = out
	park = np.argwhere(np.all(img == np.array(minimap.AREA_COLOURS["park"]), axis=2))
	road_row = pixel_of(info, -80.0, 0.0)[1]
	assert len(park) and park[:, 0].max() < road_row   # the park (north) is above the road


def test_street_names_follow_the_streets(out):
	_files, img, info = out
	texts = {lb["text"]: lb for lb in info["labels"]}
	assert "Atatürk Caddesi" in texts or "Atatürk Cd." in texts
	assert "Çiğdem Sokağı" in texts or "Çiğdem Sk." in texts
	east = texts.get("Atatürk Caddesi") or texts["Atatürk Cd."]
	assert east["angle_deg"] == 0.0 and east["z"] == pytest.approx(0.0, abs=0.5)
	north = texts.get("Çiğdem Sokağı") or texts["Çiğdem Sk."]
	assert abs(north["angle_deg"]) == 90.0 and north["x"] == pytest.approx(30.0, abs=0.5)
	# text pixels exist where the label is
	c, r = pixel_of(info, east["x"], east["z"])
	win = img[r - 6:r + 7, c - 20:c + 21]
	assert np.all(win == np.array(minimap.LABEL_TEXT), axis=2).any()
	assert any(lb["kind"] == "area" and lb["text"] == "Güzel Parkı" for lb in info["labels"])


def test_deterministic(tmp_path):
	a = minimap.write(doc(), tmp_path / "a", map_id="t", title="x")
	b = minimap.write(doc(), tmp_path / "b", map_id="t", title="x")
	assert a["png"].read_bytes() == b["png"].read_bytes()
	assert a["json"].read_bytes() == b["json"].read_bytes()


def test_big_map_stays_within_max_side():
	big = [[-700.0, -700.0], [650.0, -700.0], [650.0, 700.0], [-700.0, 700.0], [-700.0, -700.0]]
	d = {"area": {"type": "Polygon", "coordinates": [big]}, "features": []}
	img, r, _labels = minimap.render(d)
	assert max(img.size) <= minimap.MAX_SIDE_PX
	assert round(r.m / minimap.M_PER_PX_STEP, 6) == round(r.m / minimap.M_PER_PX_STEP)
	assert r.m > minimap.BEST_M_PER_PX


def test_turkish_letters():
	assert minimap.turkish_upper("çiğdem ılık şüpheli öykü") == "ÇİĞDEM ILIK ŞÜPHELİ ÖYKÜ"
	for ch in "ÇĞİÖŞÜIçğıöşü":
		m = minimap.text_mask(ch)
		assert m.any(), ch
	# İ (dot above) is taller than I
	assert minimap.text_mask("İ")[:2].any() and not minimap.text_mask("I")[:2].any()
	# every letter of the Latin alphabet has a glyph (none falls back to a blank)
	for ch in "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789./-'":
		assert minimap.text_mask(ch).any(), ch


def test_straight_runs_split_at_turns():
	runs = minimap.straight_runs([(0, 0), (50, 0), (100, 1), (100, 30)])
	assert len(runs) == 2
	assert runs[0][0] == pytest.approx(100.0, abs=0.1)
	assert runs[1][0] == pytest.approx(29.0, abs=0.1)


def test_fitted_asymmetric_width(tmp_path):
	"""width_left / width_right (fitted roads): the surface follows them, not the centred width."""
	road = _road("way/1", [[-100.0, 0.0], [100.0, 0.0]], None, "residential", 8.0, width_left=2.0, width_right=6.0)
	files = minimap.write(doc([road]), tmp_path, map_id="t", title="x")
	img = np.asarray(Image.open(files["png"]).convert("RGB"))
	info = json.loads(files["json"].read_text(encoding="utf-8"))
	# left of an eastbound line = north (Godot z < 0); right = south
	assert tuple(img[pixel_of(info, 0.0, 5.0)[::-1]]) == minimap.ROAD_DEFAULT    # 5 m south: road
	assert tuple(img[pixel_of(info, 0.0, -4.0)[::-1]]) == minimap.LAND           # 4 m north: land


def test_export_hook_without_data_writes_nothing(tmp_path):
	class Cfg:
		map_id = "t"
		title = ""
	assert minimap.write_minimap(Cfg(), {"features": [], "source": {}}, tmp_path) == {}
	no_geometry = {"features": [{"id": "way/1", "kind": "road", "geometry": None, "props": {}}]}
	assert minimap.write_minimap(Cfg(), no_geometry, tmp_path) == {}
	assert not any(tmp_path.iterdir())
	files = minimap.write_minimap(Cfg(), doc(), tmp_path)
	assert json.loads(files["json"].read_text(encoding="utf-8"))["title"] == "t"   # falls back to the id


def test_cli(tmp_path):
	cfg = tmp_path / "t.yaml"
	cfg.write_text("map_id: clitest\ntitle: CLI test\narea:\n  bbox: {south: 38.38, west: 27.18, north: 38.381, east: 27.181}\n",
		encoding="utf-8")
	src = tmp_path / "features.json"
	src.write_text(json.dumps(doc()), encoding="utf-8")
	out = tmp_path / "out"
	assert minimap.main(["--config", str(cfg), "--processed", str(src), "--out", str(out)]) == 0
	info = json.loads((out / "minimap.json").read_text(encoding="utf-8"))
	assert info["map_id"] == "clitest" and info["title"] == "CLI test"
	assert (out / "minimap.png").is_file()
