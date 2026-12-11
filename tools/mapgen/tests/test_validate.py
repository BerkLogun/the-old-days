"""validate.py: every check passes on a contract-exact fake output, and each breaks on the fault it guards."""

import json
import shutil
import struct
import sys
from pathlib import Path

import numpy as np
import pytest
from shapely.geometry import box

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from fixtures.validate import build  # noqa: E402
from mapgen import common, validate  # noqa: E402


@pytest.fixture(scope="module")
def base(tmp_path_factory):
	root = tmp_path_factory.mktemp("validate_base")
	build.build_all(root)
	return root


@pytest.fixture
def paths(base, tmp_path):
	"""A fresh copy of the fixture tree per test (tests mutate it)."""
	dst = tmp_path / "t"
	shutil.copytree(base, dst)
	cfg, _ = build.synthetic_config()
	return {"processed": dst / "work/synthetic/processed", "meshes": dst / "work/synthetic/meshes",
		"out": dst / "generated_maps/synthetic", "project": dst / "project", "cfg": cfg, "root": dst}


def load(p) -> validate.MapData:
	return validate.MapData("synthetic", p["processed"], p["meshes"], p["out"], cfg=p["cfg"], project_root=p["project"])


def chunk_with(p, name: str) -> dict:
	man = common.read_json(p["meshes"] / "manifest.json")
	have = [c for c in man["chunks"] if any(o["name"] == name for o in c["objects"])]
	return max(have, key=lambda c: next(o["triangles"] for o in c["objects"] if o["name"] == name))


def edit_npz(p, chunk: dict, fn) -> None:
	path = p["meshes"] / chunk["file"]
	with np.load(path) as z:
		arrays = {k: z[k] for k in z.files}
	fn(arrays)
	np.savez(path, **arrays)


def edit_manifest(p, fn) -> None:
	man = common.read_json(p["meshes"] / "manifest.json")
	fn(man)
	common.write_json(p["meshes"] / "manifest.json", man)


def status(check: validate.Check) -> str:
	return check.status


# ---------------------------------------------------------------- the clean fixture


def test_clean_fixture_passes_everything(paths):
	d = load(paths)
	ok, rep = validate.validate_map(d, godot=False, history=paths["root"] / "hist.json")
	bad = {c["name"]: c["message"] for c in rep["checks"] if c["status"] in ("fail", "warn")}
	assert ok, bad
	assert not bad, bad
	assert rep["status"] == "pass"
	names = {c["name"] for c in rep["checks"]}
	for n in ("crs", "geographic_bounds", "unit_scale", "network_range", "geometry_validity", "building_footprints",
			"road_connectivity", "terrain_alignment", "mesh_validity", "materials", "glb_integrity",
			"output_consistency", "spawn_points", "determinism", "godot_probe", "previews"):
		assert n in names
	assert (paths["out"] / "report.json").is_file()
	md = (paths["out"] / "report.md").read_text(encoding="utf-8")
	assert "Status: PASS" in md and "building_footprints" in md


def test_report_counts(paths):
	_, rep = validate.validate_map(load(paths), godot=False, write=False)
	c = rep["counts"]
	assert c["buildings"]["total"] == 4
	assert c["buildings"]["by_height_class"] == {"real": 0, "levels": 4, "estimated": 0}
	assert c["roads"]["segments"] == 5
	assert c["roads"]["by_class"] == {"residential": 3, "secondary": 1, "service": 1}
	assert c["roads"]["by_width_source"] == {"estimated:class_default": 5}
	assert c["green_spaces"]["total"] == 1
	assert c["trees"]["osm_source"] == 2 and c["trees"]["procedural"] == 0
	assert rep["estimated_vs_source"]["road_widths"] == {"source": 0, "estimated": 5}
	m = rep["meshes"]
	assert m["triangles_total"] == m["render"]["triangles"] + m["collision"]["triangles"] > 0
	assert m["per_object"]["Buildings"]["triangles"] > 0
	assert rep["terrain"]["grid_rows_cols"] == [13, 13]
	assert rep["geographic_bounds"]["lonlat"]["south"] < rep["geographic_bounds"]["lonlat"]["north"]
	json.dumps(rep, allow_nan=False)        # strictly JSON


def test_road_and_building_measurements_are_exact_on_the_fixture(paths):
	d = load(paths)
	c = validate.check_unit_scale(d)
	assert c.values["road_widths"]["median_ratio"] == pytest.approx(1.0, abs=0.01)
	assert c.values["building_heights"]["max_abs_error_m"] < 0.01
	r = validate.check_roads(d)
	assert r.values["tunnels_skipped"] == 1
	assert r.values["source_components"] == 3  # 1-2-3 joined, 4 touches 1 without a shared node, ...
	assert r.values["coverage"] == 1.0


# ---------------------------------------------------------------- one fault each


def test_footprint_shrunk_roof_fails(paths):
	ch = chunk_with(paths, "Buildings")

	def shrink(a):
		v = a["Buildings/v"]
		c = v[:, :2].mean(axis=0)
		v[:, :2] = c + (v[:, :2] - c) * 0.95
	edit_npz(paths, ch, shrink)
	c = validate.check_footprints(load(paths))
	assert c.status == "fail" and c.values["mismatched"] >= 1


def test_missing_building_fails(paths):
	ch = chunk_with(paths, "Buildings")

	def drop_roofs(a):
		m = a["Buildings/m"]
		a["Buildings/f"] = a["Buildings/f"][m == 0]
		a["Buildings/m"] = m[m == 0]
	edit_npz(paths, ch, drop_roofs)
	c = validate.check_footprints(load(paths))
	assert c.status == "fail" and c.values["missing"] >= 1


def test_floating_and_misplaced_roads(paths):
	ch = chunk_with(paths, "Roads")
	edit_npz(paths, ch, lambda a: a["Roads/v"].__setitem__((slice(None), 2), a["Roads/v"][:, 2] + 0.2))
	assert validate.check_terrain_alignment(load(paths)).status == "warn"
	edit_npz(paths, ch, lambda a: a["Roads/v"].__setitem__((slice(None), 2), a["Roads/v"][:, 2] + 0.6))
	c = validate.check_terrain_alignment(load(paths))
	assert c.status == "fail" and "Roads" in c.message


def test_floating_building_fails(paths):
	ch = chunk_with(paths, "Buildings")
	edit_npz(paths, ch, lambda a: a["Buildings/v"].__setitem__((slice(None), 2), a["Buildings/v"][:, 2] + 3.0))
	c = validate.check_terrain_alignment(load(paths))
	assert c.status == "fail" and c.values["building_bases"]["floating"] >= 1


def test_nan_and_bad_indices_fail(paths):
	ch = chunk_with(paths, "Roads")
	edit_npz(paths, ch, lambda a: a["Roads/v"].__setitem__((0, 0), np.nan))
	c = validate.check_mesh_validity(load(paths))
	assert c.status == "fail" and "NaN" in c.message
	ch2 = chunk_with(paths, "Terrain")
	edit_npz(paths, ch2, lambda a: a["Terrain/f"].__setitem__((0, 0), 10 ** 6))
	c = validate.check_mesh_validity(load(paths))
	assert "out of range" in c.message


def test_degenerate_triangles_warn(paths):
	ch = chunk_with(paths, "Green")

	def degen(a):
		f = a["Green/f"]
		f[0] = [f[0, 0], f[0, 0], f[0, 1]]
	edit_npz(paths, ch, degen)
	c = validate.check_mesh_validity(load(paths))
	assert c.status == "warn" and "degenerate" in c.message


def test_missing_collision_fails(paths):
	ch = chunk_with(paths, "Terrain")
	edit_npz(paths, ch, lambda a: [a.pop(k) for k in list(a) if k.startswith("TerrainCollision/")])
	edit_manifest(paths, lambda m: [c.__setitem__("objects", [o for o in c["objects"] if o["name"] != "TerrainCollision"])
		for c in m["chunks"] if c["file"] == ch["file"]])
	c = validate.check_mesh_validity(load(paths))
	assert c.status == "fail" and "without TerrainCollision" in c.message


def test_manifest_count_mismatch_fails(paths):
	edit_manifest(paths, lambda m: m["chunks"][0]["objects"][0].__setitem__("triangles", 1))
	assert validate.check_mesh_validity(load(paths)).status == "fail"


def test_unknown_material_and_missing_tres_fail(paths):
	ch = chunk_with(paths, "Roads")
	edit_manifest(paths, lambda m: [o.__setitem__("materials", ["M_MapUnknown"])
		for c in m["chunks"] if c["file"] == ch["file"] for o in c["objects"] if o["name"] == "Roads"])
	c = validate.check_materials(load(paths))
	assert c.status == "fail" and "M_MapUnknown" in c.message
	(paths["project"] / "assets/materials/M_MapGrass.tres").unlink()
	edit_manifest(paths, lambda m: [o.__setitem__("materials", ["M_MapAsphalt"])
		for c in m["chunks"] for o in c["objects"] if o["name"] == "Roads"])
	c = validate.check_materials(load(paths))
	assert c.status == "fail" and c.values["missing_tres"] == ["M_MapGrass"]


def test_glb_corruptions(paths):
	glbs = sorted((paths["out"] / "chunks").glob("*.glb"))
	data = bytearray(glbs[0].read_bytes())
	data[0:4] = b"gLTF"
	glbs[0].write_bytes(bytes(data))
	c = validate.check_glb(load(paths))
	assert c.status == "fail" and "magic" in c.message
	glbs[1].write_bytes(glbs[1].read_bytes()[:-8])
	c = validate.check_glb(load(paths))
	assert "length" in c.message or "truncated" in c.message


def _rewrite_glb(p, chunk, mutate_objects=None, mutate_npz=None):
	with np.load(p["meshes"] / chunk["file"]) as z:
		npz = {k: z[k].copy() for k in z.files}
	objs = json.loads(json.dumps(chunk["objects"]))
	if mutate_objects:
		mutate_objects(objs)
	if mutate_npz:
		mutate_npz(npz)
	build.write_glb(p["out"] / "chunks" / f"chunk_{chunk['i']}_{chunk['j']}.glb", npz, objs)


def test_glb_missing_colonly_hint_fails(paths):
	ch = chunk_with(paths, "TerrainCollision")
	_rewrite_glb(paths, ch, mutate_objects=lambda objs: [o.__setitem__("collision", False) or o.__setitem__("materials", ["M_MapTerrain"])
		for o in objs if o["name"] == "TerrainCollision"],
		mutate_npz=lambda a: a.update({"TerrainCollision/m": np.zeros(len(a["TerrainCollision/f"]), np.int16)}))
	c = validate.check_glb(load(paths))
	assert c.status == "fail" and "TerrainCollision-colonly" in c.message


def test_glb_axis_error_fails(paths):
	"""A GLB written without the chunk-local / +Y-up convention: bounds no longer match the npz."""
	ch = chunk_with(paths, "Terrain")

	def shift(a):
		for k in list(a):
			if k.endswith("/v"):
				a[k] = a[k] + np.float32([ch["i"] * 128.0, ch["j"] * 128.0, 0.0])
	_rewrite_glb(paths, ch, mutate_npz=shift)
	c = validate.check_glb(load(paths))
	assert c.status == "fail" and "bounds" in c.message


def test_glb_triangle_count_mismatch_fails(paths):
	ch = chunk_with(paths, "Roads")
	_rewrite_glb(paths, ch, mutate_npz=lambda a: a.update({"Roads/f": a["Roads/f"][:-1], "Roads/m": a["Roads/m"][:-1]}))
	c = validate.check_glb(load(paths))
	assert c.status == "fail" and "triangles" in c.message


def test_output_hash_and_missing_glb(paths):
	glbs = sorted((paths["out"] / "chunks").glob("*.glb"))
	with open(glbs[0], "ab") as fh:
		fh.write(b"\0\0\0\0")
	c = validate.check_output(load(paths))
	assert c.status == "fail" and "hash mismatch" in c.message
	glbs[1].unlink()
	c = validate.check_output(load(paths))
	assert "chunks without GLB" in c.message and "missing" in c.message


def test_tscn_reference_missing_fails(paths):
	t = paths["out"] / "map.tscn"
	t.write_text(t.read_text().replace("chunk_0_0.glb", "chunk_9_9.glb"))
	mj = common.read_json(paths["out"] / "map.json")
	mj["files"]["map.tscn"] = common.file_sha256(t)
	common.write_json(paths["out"] / "map.json", mj)
	c = validate.check_output(load(paths))
	assert c.status == "fail" and "chunk_9_9.glb" in c.message


def test_crs_disagreement_and_origin_shift_fail(paths):
	mj = common.read_json(paths["out"] / "map.json")
	mj["crs"] = "EPSG:32636"
	common.write_json(paths["out"] / "map.json", mj)
	c = validate.check_crs(load(paths))
	assert c.status == "fail" and "CRS disagree" in c.message
	mj["crs"] = "EPSG:32635"
	common.write_json(paths["out"] / "map.json", mj)
	assert validate.check_crs(load(paths)).status == "pass"
	paths["cfg"].origin = {"lat": paths["cfg"].origin["lat"] + 0.00002, "lon": paths["cfg"].origin["lon"]}  # ~2.2 m north
	c = validate.check_crs(load(paths))
	assert c.status == "fail" and "configured/auto origin" in c.message


def test_bounds_overflow_fails(paths):
	ch = chunk_with(paths, "Buildings")
	edit_npz(paths, ch, lambda a: a["Buildings/v"].__setitem__((0, 0), 900.0))
	c = validate.check_bounds(load(paths))
	assert c.status == "fail" and "outside area" in c.message


def test_invalid_source_geometry_fails(paths):
	doc = common.read_json(paths["processed"] / "features.json")
	b = next(f for f in doc["features"] if f["kind"] == "building")
	b["geometry"]["coordinates"] = [[[0, 0], [10, 10], [10, 0], [0, 10], [0, 0]]]   # bow-tie
	common.write_json(paths["processed"] / "features.json", doc)
	c = validate.check_geometry(load(paths))
	assert c.status == "fail" and c.values["invalid_count"] == 1


def test_road_width_unit_error_fails(paths):
	doc = common.read_json(paths["processed"] / "features.json")
	for f in doc["features"]:
		if f["kind"] == "road":
			f["props"]["width"] *= 2.0
	common.write_json(paths["processed"] / "features.json", doc)
	c = validate.check_unit_scale(load(paths))
	assert c.status == "fail" and "Roads width" in c.message


def test_road_gap_is_reported(paths):
	"""Cut the generated main road surface in two: the source component is split."""
	man = common.read_json(paths["meshes"] / "manifest.json")
	for c in man["chunks"]:
		if c["i"] == -1 and c["j"] == -1 and any(o["name"] == "Roads" for o in c["objects"]):
			def cut(a):
				v, f = a["Roads/v"], a["Roads/f"]
				cx = v[f][:, :, 0].mean(axis=1) + c["i"] * 128.0
				keep = ~((cx > -42) & (cx < -38))
				a["Roads/f"], a["Roads/m"] = f[keep], a["Roads/m"][keep]
			edit_npz(paths, c, cut)
	c = validate.check_roads(load(paths))
	assert c.status in ("warn", "fail")
	assert c.values["split_components"] >= 1 or c.values["coverage"] < 1.0


def test_network_range_warns_with_partition_hint(paths):
	d = load(paths)
	d._cache["area"] = box(-500.0, -100.0, 400.0, 100.0)
	c = validate.check_network_range(d)
	assert c.status == "warn" and "split into 2 x 1" in c.message
	d._cache["area"] = box(0.0, 0.0, 600.0, 100.0)
	c = validate.check_network_range(d)
	assert c.status == "warn" and "origin moves to its centre" in c.message


def test_spawn_point_off_road_warns(paths):
	edit_manifest(paths, lambda m: m["spawn_points"][0].__setitem__(1, 60.0))
	c = validate.check_spawns(load(paths))
	assert c.status in ("warn", "fail")
	edit_manifest(paths, lambda m: m.__setitem__("spawn_points", m["spawn_points"][:2]))
	assert validate.check_spawns(load(paths)).status == "fail"


def test_determinism_compares_with_previous_run(paths):
	hist = paths["root"] / "hist.json"
	d = load(paths)
	assert validate.check_determinism(d, hist, {}).message.startswith("recorded")
	validate.validate_map(load(paths), godot=False, history=hist, previews=False)
	c = validate.check_determinism(load(paths), hist, {})
	assert c.status == "pass" and "identical" in c.message
	# a timestamp-only change is not a difference
	doc = common.read_json(paths["processed"] / "features.json")
	doc["generated_at"] = "2030-01-01T00:00:00+00:00"
	common.write_json(paths["processed"] / "features.json", doc)
	c = validate.check_determinism(load(paths), hist, {})
	assert c.status == "pass" and "generated_at" in c.message
	ch = chunk_with(paths, "Roads")
	edit_npz(paths, ch, lambda a: a["Roads/v"].__setitem__((0, 2), a["Roads/v"][0, 2] + 0.001))
	c = validate.check_determinism(load(paths), hist, {})
	assert c.status == "warn" and "same config and source data" in c.message


def test_crashing_check_becomes_a_failure(paths):
	c = validate._guarded("boom", lambda: 1 / 0)
	assert c.status == "fail" and "ZeroDivisionError" in c.message


def test_missing_everything_fails_cleanly(tmp_path):
	d = validate.MapData("nothing", tmp_path / "p", tmp_path / "m", tmp_path / "o")
	ok, rep = validate.validate_map(d, godot=False, write=False)
	assert not ok
	assert rep["checks"][0]["name"] == "inputs" and rep["checks"][0]["status"] == "fail"


def test_run_entry_point(paths, monkeypatch):
	monkeypatch.setattr(common, "WORK_DIR", paths["root"] / "work")
	monkeypatch.setattr(common, "OUTPUT_ROOT", paths["root"] / "generated_maps")
	assert validate.run(paths["cfg"], godot=False, project_root=paths["project"]) is True
	assert (paths["root"] / "work/synthetic/validate/hashes.json").is_file()
	assert (paths["out"] / "preview_generated.png").is_file()


# ---------------------------------------------------------------- pieces


def test_trisurface_matches_plane():
	rng = np.random.default_rng(1)
	xs, ys = np.meshgrid(np.arange(0, 41, 4.0), np.arange(0, 41, 4.0))
	v = np.stack([xs.ravel(), ys.ravel(), 0.1 * xs.ravel() - 0.05 * ys.ravel() + 3], axis=1)
	n = 11
	f = []
	for r in range(n - 1):
		for c in range(n - 1):
			a, b, d, e = r * n + c, r * n + c + 1, (r + 1) * n + c, (r + 1) * n + c + 1
			f += [(a, b, e), (a, e, d)]
	s = validate.TriSurface(v, np.array(f))
	px, py = rng.uniform(0, 40, 500), rng.uniform(0, 40, 500)
	assert np.allclose(s.height_at(px, py), 0.1 * px - 0.05 * py + 3, atol=1e-9)
	assert np.isnan(s.height_at([50.0], [5.0])[0])


def test_read_glb_rejects_garbage(tmp_path):
	p = tmp_path / "x.glb"
	p.write_bytes(b"nope")
	assert validate.read_glb(p)[2]
	js = b'{"asset":{"version":"2.0"}}     '   # 32 bytes, 4-aligned
	p.write_bytes(struct.pack("<4sII", b"glTF", 2, 12 + 8 + len(js)) + struct.pack("<II", len(js), 0x4E4F534A) + js)
	gltf, binc, errs = validate.read_glb(p)
	assert gltf == {"asset": {"version": "2.0"}} and binc is None and not errs


def test_probe_output_parsing():
	ok = "noise\n[MapProbe] map=synthetic\n[MapProbe] chunks=4\n[MapProbe] materials_unresolved=0\n[MapProbe] grid_hit_ratio=0.98\n[MapProbe] result=pass\n"
	r = validate.parse_probe_output(ok, 0)
	assert r["status"] == "pass" and r["results"]["chunks"] == 4 and r["results"]["grid_hit_ratio"] == 0.98
	bad = ok.replace("materials_unresolved=0", "materials_unresolved=3").replace("result=pass", "[MapProbe] problem: chunk_0_0: Roads surface 0 is not M_Map*\n[MapProbe] result=fail")
	r = validate.parse_probe_output(bad, 1)
	assert r["status"] == "fail" and "materials_unresolved=3" in r["problems"]
	assert "chunk_0_0: Roads surface 0 is not M_Map*" in r["problems"] and "problem" not in r["results"]
	assert validate.parse_probe_output("", 0)["status"] == "fail"


def test_probe_skipped_when_scene_missing(paths):
	d = load(paths)                       # project root = fake project without tests/mapgen
	assert validate.run_probe(d, True)["status"] == "skip"
	assert validate.run_probe(d, False)["reason"] == "--no-godot"
