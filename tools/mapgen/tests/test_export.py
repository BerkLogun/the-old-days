"""Export stage (Blender -> GLB -> Godot scene) on a small synthetic map.

	tools/mapgen/.venv/bin/python -m pytest tools/mapgen/tests/test_export.py
needs Blender (`blender` on the PATH or BLENDER). The Godot part (import + the
coordinate probe) only runs with MAPGEN_GODOT_TESTS=1, because Godot must not run
twice at once on the same project:
	MAPGEN_GODOT_TESTS=1 tools/mapgen/.venv/bin/python -m pytest tools/mapgen/tests/test_export.py

The synthetic map is also a fixture for the Godot tests (walk test, shots):
	tools/mapgen/.venv/bin/python tools/mapgen/tests/test_export.py --make mapgen_synthetic [--export]
writes work/mapgen_synthetic/{meshes,processed} (and with --export runs the export
stage into generated_maps/mapgen_synthetic/, including Godot's import).

Synthetic map: 2x1 chunks of 32 m, (0,-1) and (1,-1), i.e. local x in [0, 64), y in [-32, 0):
a sloped terrain, an asphalt road along x (y in [-20, -14]) draped on it, a raised
sidewalk (y in [-14, -12], curb 0.10 m) with curb faces, a box building, and a 1 m
"Marker" cube centred at chunk-local (10, 20, 3) in chunk (1,-1): it must appear in
Godot at (10 + 32, 3, -20 + 32) = (42, 3, 12).
"""

from __future__ import annotations

import json
import os
import struct
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import pytest

TOOL_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(TOOL_ROOT))

from mapgen import common, export  # noqa: E402

SIZE = 32.0
CHUNKS = [(0, -1), (1, -1)]
GRID = 2.0
ROAD = (-20.0, -14.0)           # local y range of the road
SIDEWALK = (-14.0, -12.0)       # local y range of the raised sidewalk
CURB = 0.10
ROAD_LIFT = 0.03
BUILDING = (40.0, 52.0, -10.0, -2.0, 9.0)   # x0, x1, y0, y1 (local), height above the base
MARKER_LOCAL = (10.0, 20.0, 3.0)            # chunk-local, in chunk (1, -1)
MARKER_CHUNK = (1, -1)


def ground(x, y):
	"""Terrain height: a slope east + a gentle wave north (bilinear on the 2 m grid is exact at nodes)."""
	return 0.04 * np.asarray(x) + 0.3 * np.sin(np.asarray(y) / 9.0)


def _grid(x0, x1, y0, y1, step, zfun):
	xs = np.arange(x0, x1 + 1e-6, step)
	ys = np.arange(y0, y1 + 1e-6, step)
	gx, gy = np.meshgrid(xs, ys)
	v = np.stack([gx.ravel(), gy.ravel(), zfun(gx.ravel(), gy.ravel())], axis=1)
	nx = len(xs)
	f = []
	for r in range(len(ys) - 1):
		for c in range(nx - 1):
			a = r * nx + c
			b, d, e = a + 1, a + nx, a + nx + 1
			f += [(a, b, e), (a, e, d)]    # counter-clockwise seen from above
	return v, np.array(f, dtype=np.int32)


def _box(x0, x1, y0, y1, z0, z1):
	v = np.array([[x0, y0, z0], [x1, y0, z0], [x1, y1, z0], [x0, y1, z0],
		[x0, y0, z1], [x1, y0, z1], [x1, y1, z1], [x0, y1, z1]], dtype=float)
	f = np.array([[0, 2, 1], [0, 3, 2], [4, 5, 6], [4, 6, 7], [0, 1, 5], [0, 5, 4], [1, 2, 6], [1, 6, 5],
		[2, 3, 7], [2, 7, 6], [3, 0, 4], [3, 4, 7]], dtype=np.int32)
	return v, f


def _box_split(x0, x1, y0, y1, z0, z1):
	"""A box with its own vertices per face (flat UVs per face), for render objects."""
	v, f = _box(x0, x1, y0, y1, z0, z1)
	verts = v[f.ravel()]
	faces = np.arange(len(verts), dtype=np.int32).reshape(-1, 3)
	return verts, faces


def _curb(x0, x1, y, step):
	"""Vertical curb face at local y, facing south (-y), from road height to sidewalk height."""
	xs = np.arange(x0, x1 + 1e-6, step)
	lo = ground(xs, np.full_like(xs, y)) + ROAD_LIFT
	hi = ground(xs, np.full_like(xs, y)) + CURB
	v = np.concatenate([np.stack([xs, np.full_like(xs, y), lo], 1), np.stack([xs, np.full_like(xs, y), hi], 1)])
	n = len(xs)
	f = []
	for k in range(n - 1):
		f += [(k, k + 1, n + k + 1), (k, n + k + 1, n + k)]
	return v, np.array(f, dtype=np.int32)


def _merge(parts):
	vs, fs, ms, off = [], [], [], 0
	for v, f, m in parts:
		vs.append(v)
		fs.append(f + off)
		ms.append(np.full(len(f), m, dtype=np.int16))
		off += len(v)
	return np.concatenate(vs), np.concatenate(fs), np.concatenate(ms)


def make_synthetic(map_id: str = "mapgen_synthetic") -> Path:
	"""Writes work/<map_id>/meshes (manifest + npz) and processed/features.json."""
	work = common.map_work_dir(map_id)
	meshes = work / "meshes"
	meshes.mkdir(parents=True, exist_ok=True)
	chunks = []
	for (i, j) in CHUNKS:
		ox, oy = i * SIZE, j * SIZE
		arrays = {}
		objects = []

		def add(name, v, f, materials=None, m=None, collision=False, fids=()):
			v = np.asarray(v, dtype=np.float64) - np.array([ox, oy, 0.0])
			arrays[name + "/v"] = v.astype(np.float32)
			arrays[name + "/f"] = np.asarray(f, dtype=np.int32)
			if not collision:
				arrays[name + "/uv"] = v[:, :2].astype(np.float32)
				arrays[name + "/m"] = (np.zeros(len(f), np.int16) if m is None else m).astype(np.int16)
			objects.append({"name": name, "collision": collision, "materials": [] if collision else materials,
				"vertices": int(len(v)), "triangles": int(len(f)), "feature_ids": list(fids)})

		x0, x1, y0, y1 = ox, ox + SIZE, oy, oy + SIZE
		tv, tf = _grid(x0, x1, y0, y1, GRID, ground)
		add("Terrain", tv, tf, ["M_MapTerrain"])
		rv, rf = _grid(x0, x1, ROAD[0], ROAD[1], GRID, lambda x, y: ground(x, y) + ROAD_LIFT)
		add("Roads", rv, rf, ["M_MapAsphalt"], fids=["way/1"])
		sv, sf = _grid(x0, x1, SIDEWALK[0], SIDEWALK[1], GRID, lambda x, y: ground(x, y) + CURB)
		cv, cf = _curb(x0, x1, SIDEWALK[0], GRID)
		v, f, m = _merge([(sv, sf, 0), (cv, cf, 1)])
		add("Sidewalks", v, f, ["M_MapSidewalk", "M_MapCurb"], m, fids=["way/1"])
		add("SidewalkCollision", v, f, collision=True, fids=["way/1"])
		add("TerrainCollision", tv, tf, collision=True)
		bx0, bx1, by0, by1, bh = BUILDING
		if x0 <= (bx0 + bx1) / 2 < x1:
			base = float(ground(np.array([bx0, bx1]), np.array([by0, by1])).min()) - 0.5
			top = float(ground((bx0 + bx1) / 2, (by0 + by1) / 2)) + bh
			wv, wf = _box_split(bx0, bx1, by0, by1, base, top)
			roof = np.zeros(len(wf), np.int16)
			roof[2:4] = 1                       # faces 2, 3 are the top
			add("Buildings", wv, wf, ["M_MapFacade", "M_MapRoof"], roof, fids=["way/2"])
			cbv, cbf = _box(bx0, bx1, by0, by1, base, top)
			add("BuildingCollision", cbv, cbf, collision=True, fids=["way/2"])
		if (i, j) == MARKER_CHUNK:
			mx, my, mz = MARKER_LOCAL
			mv, mf = _box_split(mx - 0.5, mx + 0.5, my - 0.5, my + 0.5, mz - 0.5, mz + 0.5)
			mv = mv + np.array([ox, oy, 0.0])   # add() subtracts the chunk origin again
			add("Marker", mv, mf, ["M_MapCurb"])
		np.savez(meshes / ("chunk_%d_%d.npz" % (i, j)), **arrays)
		chunks.append({"i": i, "j": j, "file": "chunk_%d_%d.npz" % (i, j), "objects": objects})

	spawn_y = (SIDEWALK[0] + SIDEWALK[1]) / 2
	road_y = (ROAD[0] + ROAD[1]) / 2
	spawns = [
		[4.0, road_y, float(ground(4.0, road_y)) + ROAD_LIFT, 0.0],
		[8.0, spawn_y, float(ground(8.0, spawn_y)) + CURB, 0.0],
		[30.0, road_y, float(ground(30.0, road_y)) + ROAD_LIFT, np.pi],
		[20.0, road_y - 2, float(ground(20.0, road_y - 2)) + ROAD_LIFT, np.pi / 2],
	]
	manifest = {
		"map_id": map_id, "chunk_size": SIZE, "vertical_origin_m": 100.0,
		"origin": {"lat": 38.38, "lon": 27.18, "easting": 0, "northing": 0},
		"bounds": {"min": [0.0, -32.0, -1.0], "max": [64.0, 0.0, 12.0]},
		"spawn_points": spawns, "chunks": chunks, "stats": {"synthetic": True}, "warnings": [],
	}
	common.write_json(meshes / "manifest.json", manifest)
	common.write_json(work / "processed" / "features.json", {
		"crs": "EPSG:32635", "origin": manifest["origin"], "vertical_origin_m": 100.0,
		"source": {"osm": {"url": "synthetic", "retrieved_at": "2026-01-01T00:00:00+00:00"},
			"dem": {"dataset": "synthetic"}},
		"generated_at": "2026-01-01T00:00:00+00:00",
		"features": [
			{"id": "way/1", "kind": "road", "geometry": None, "props": {"highway": "residential", "width": 6.0,
				"width_source": "estimated:class_default"}, "provenance": {"source": "synthetic", "osm_type": "way", "osm_id": 1},
				"estimated": ["width"]},
			{"id": "way/2", "kind": "building", "geometry": None, "props": {"building": "apartments", "height": 9.0,
				"height_source": "osm:height"}, "provenance": {"source": "synthetic", "osm_type": "way", "osm_id": 2},
				"estimated": []},
		],
	})
	return work


def synthetic_cfg(map_id: str):
	return SimpleNamespace(map_id=map_id, title="Synthetic export test", crs="EPSG:32635", chunk_size_m=SIZE,
		export=SimpleNamespace(godot_import=True), config_sha256=None)


def read_glb(path: Path) -> dict:
	"""The glTF JSON of a .glb (header + JSON chunk), plus the binary chunk under "_bin"."""
	data = Path(path).read_bytes()
	magic, version, length = struct.unpack_from("<4sII", data, 0)
	assert magic == b"glTF" and version == 2 and length == len(data)
	jlen, jtype = struct.unpack_from("<I4s", data, 12)
	assert jtype == b"JSON"
	gltf = json.loads(data[20:20 + jlen])
	off = 20 + jlen
	if off < len(data):
		blen, btype = struct.unpack_from("<I4s", data, off)
		assert btype == b"BIN\x00"
		gltf["_bin"] = data[off + 8: off + 8 + blen]
	return gltf


def node_bounds(gltf: dict, node_name: str):
	node = next(n for n in gltf["nodes"] if n["name"] == node_name)
	mesh = gltf["meshes"][node["mesh"]]
	lo = np.full(3, np.inf)
	hi = np.full(3, -np.inf)
	for prim in mesh["primitives"]:
		acc = gltf["accessors"][prim["attributes"]["POSITION"]]
		lo = np.minimum(lo, acc["min"])
		hi = np.maximum(hi, acc["max"])
	return node, lo, hi


# --- tests --------------------------------------------------------------------

MAP_ID = "mapgen_selftest"


@pytest.fixture(scope="module")
def exported():
	make_synthetic(MAP_ID)
	godot = os.environ.get("MAPGEN_GODOT_TESTS") == "1"
	out = export.run(synthetic_cfg(MAP_ID), godot_import=godot)
	yield out


def test_unit_conversions():
	assert export.to_godot(10, 20, 3) == (10.0, 3.0, -20.0)
	assert abs(export.godot_yaw(np.pi / 2)) < 1e-12            # facing north = Godot yaw 0
	assert abs(export.godot_yaw(0.0) + np.pi / 2) < 1e-12      # facing east = -pi/2 (turned right)


def test_output_files(exported):
	out = Path(exported)
	for name in ("map.tscn", "map.json", "features.json", "chunks/chunk_0_-1.glb", "chunks/chunk_1_-1.glb",
			"chunks/chunk_0_-1.glb.import"):
		assert (out / name).is_file(), name
	meta = common.read_json(out / "map.json")
	assert meta["counts"]["chunks"] == 2
	for rel, digest in meta["files"].items():
		assert common.file_sha256(out / rel) == digest
	assert "map.json" not in meta["files"]
	assert any("OpenStreetMap" in a for a in meta["attribution"])
	assert (common.map_work_dir(MAP_ID) / "blender" / "chunk_1_-1.blend").is_file()
	tscn = (out / "map.tscn").read_text()
	assert '[node name="GeneratedMap" type="Node3D"]' in tscn
	# Runtime rendering set-up (DESIGN.md "Rendering").
	assert '[ext_resource type="Script" path="res://game/world/generated_map.gd" id="0_map"]' in tscn
	assert 'script = ExtResource("0_map")' in tscn and "metadata/render = {" in tscn
	assert (common.PROJECT_ROOT / "game" / "world" / "generated_map.gd").is_file()
	assert '[node name="chunk_1_-1" parent="Chunks"' in tscn
	assert "transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 32, 0, 32)" in tscn
	assert tscn.count('type="Marker3D" parent="SpawnPoints"') == 4
	feats = common.read_json(out / "features.json")["features"]
	assert [f["id"] for f in feats] == ["way/1", "way/2"]
	assert feats[0]["chunks"] == ["chunk_0_-1", "chunk_1_-1"] and feats[0]["estimated"] == ["width"]


def test_glb_names_and_coordinates(exported):
	gltf = read_glb(Path(exported) / "chunks" / "chunk_1_-1.glb")
	names = sorted(n["name"] for n in gltf["nodes"])
	assert names == sorted(["Terrain", "Roads", "Sidewalks", "SidewalkCollision-colonly", "TerrainCollision-colonly",
		"Buildings", "BuildingCollision-colonly", "Marker"])
	for n in gltf["nodes"]:
		assert "translation" not in n and "rotation" not in n and "scale" not in n, n["name"]
	assert sorted(m["name"] for m in gltf["materials"]) == sorted(
		["M_MapTerrain", "M_MapAsphalt", "M_MapSidewalk", "M_MapCurb", "M_MapFacade", "M_MapRoof"])
	assert "images" not in gltf and "textures" not in gltf and "cameras" not in gltf
	# Blender (x, y, z) -> glTF (x, z, -y): the marker at chunk-local (10, 20, 3).
	_, lo, hi = node_bounds(gltf, "Marker")
	np.testing.assert_allclose((lo + hi) / 2, [10.0, 3.0, -20.0], atol=1e-4)
	np.testing.assert_allclose(hi - lo, [1.0, 1.0, 1.0], atol=1e-4)
	# Collision meshes carry no material.
	node, _, _ = node_bounds(gltf, "TerrainCollision-colonly")
	assert all("material" not in p for p in gltf["meshes"][node["mesh"]]["primitives"])
	# Two materials on Sidewalks -> two primitives.
	node, _, _ = node_bounds(gltf, "Sidewalks")
	assert len(gltf["meshes"][node["mesh"]]["primitives"]) == 2


def test_failure_keeps_previous_output(exported, monkeypatch):
	out = Path(exported)
	before = (out / "map.json").read_bytes()

	def boom(*a, **k):
		raise common.StageError("simulated Blender failure")
	monkeypatch.setattr(export, "run_blender", boom)
	with pytest.raises(common.StageError):
		export.run(synthetic_cfg(MAP_ID), godot_import=False)
	assert (out / "map.json").read_bytes() == before
	assert not [p for p in out.parent.iterdir() if p.name.startswith("." + MAP_ID + ".tmp-")]


def test_attribution_and_fill_provenance(exported):
	"""The processed attribution list goes to map.json and features.json; building-fill provenance stays traceable."""
	processed = common.map_work_dir(MAP_ID) / "processed" / "features.json"
	data = common.read_json(processed)
	credits = ["\u00a9 OpenStreetMap contributors", "DEM credit",
		"Building footprints \u00a9 Microsoft (Global ML Building Footprints), ODbL"]
	data["attribution"] = credits
	data["features"].append({"id": "msft/0123456789ab", "kind": "building", "geometry": None, "props": {},
		"provenance": {"source": "microsoft_ml_footprints", "release": "2025-01", "confidence": 0.91, "quadkey": "120"},
		"estimated": ["height"]})
	common.write_json(processed, data)
	try:
		out = export.run(synthetic_cfg(MAP_ID), godot_import=False)
		expected = [export.OSM_ATTRIBUTION] + credits[1:]   # the OSM credit names the licence
		assert common.read_json(out / "map.json")["attribution"] == expected
		fdoc = common.read_json(out / "features.json")
		assert fdoc["attribution"] == expected
		fill = next(f for f in fdoc["features"] if f["id"] == "msft/0123456789ab")
		assert fill["provenance"] == {"source": "microsoft_ml_footprints", "release": "2025-01", "confidence": 0.91}
	finally:
		make_synthetic(MAP_ID)
		export.run(synthetic_cfg(MAP_ID), godot_import=False)


@pytest.mark.skipif(os.environ.get("MAPGEN_GODOT_TESTS") != "1", reason="set MAPGEN_GODOT_TESTS=1 (runs Godot)")
def test_godot_coordinates(exported):
	godot = export.godot_binary()
	assert godot
	proc = subprocess.run([godot, "--headless", "--path", str(common.PROJECT_ROOT), "res://tests/mapgen/coord_probe.tscn",
		"--", "--map=" + MAP_ID, "--node=Chunks/chunk_1_-1/Marker"], capture_output=True, text=True, timeout=300)
	lines = [l for l in proc.stdout.splitlines() if l.startswith("[CoordProbe]")]
	assert proc.returncode == 0, proc.stdout[-3000:] + proc.stderr[-3000:]
	values = dict(kv.split("=", 1) for l in lines for kv in l.split()[1:])
	center = [float(c) for c in values["center"].split(",")]
	np.testing.assert_allclose(center, [42.0, 3.0, 12.0], atol=1e-3)
	# The collision objects became StaticBody3D with a ConcavePolygonShape3D.
	assert int(values["trimesh_bodies"]) >= 3
	assert values["spawn1_yaw"] and abs(float(values["spawn1_yaw"]) + np.pi / 2) < 1e-3


if __name__ == "__main__":
	import argparse
	ap = argparse.ArgumentParser()
	ap.add_argument("--make", default="mapgen_synthetic", help="map id of the synthetic map")
	ap.add_argument("--export", action="store_true", help="also run the export stage (+ Godot import)")
	ap.add_argument("--no-godot-import", action="store_true")
	a = ap.parse_args()
	common.setup_logging()
	print(make_synthetic(a.make))
	if a.export:
		print(export.run(synthetic_cfg(a.make), godot_import=not a.no_godot_import))
