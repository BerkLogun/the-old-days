import hashlib
import sys
from pathlib import Path

import numpy as np
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from fixtures.synthetic import make_config, make_processed  # noqa: E402
from mapgen import common, generate  # noqa: E402
from mapgen.geometry import chunks  # noqa: E402
from mapgen.meshdata import COLLISION_OBJECTS, RENDER_OBJECTS, MeshPart  # noqa: E402

CLIPPED = ("Terrain", "Roads", "Sidewalks", "Paths", "Green", "TerrainCollision", "SidewalkCollision")


def _area3(v, f):
	t = v[f]
	return 0.5 * np.linalg.norm(np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]), axis=1).sum()


def test_clipping_splits_triangles_exactly_on_borders(tmp_path):
	v = np.array([[-50.0, -30.0, 1.0], [200.0, -10.0, 3.0], [10.0, 150.0, 2.0], [140.0, 140.0, 5.0]])
	f = np.array([[0, 1, 2], [1, 3, 2]])
	part = MeshPart("Roads", v, f, uvs=v[:, :2].copy(), materials=["M_MapAsphalt"])
	coll = MeshPart("TerrainCollision", v, f)
	out = chunks.write_chunks(tmp_path, [part, coll], 128.0)
	total = {"Roads": 0.0, "TerrainCollision": 0.0}
	for c in out["chunks"]:
		z = np.load(tmp_path / c["file"])
		for o in c["objects"]:
			lv = z[o["name"] + "/v"].astype(np.float64)
			lf = z[o["name"] + "/f"]
			assert lv[:, 0].min() >= -1e-4 and lv[:, 0].max() <= 128 + 1e-4
			assert lv[:, 1].min() >= -1e-4 and lv[:, 1].max() <= 128 + 1e-4
			total[o["name"]] += _area3(lv, lf)
			if o["name"] == "Roads":
				# z and uv were interpolated linearly: uv == world xy.
				world = lv[:, :2] + np.array([c["i"], c["j"]]) * 128.0
				np.testing.assert_allclose(z["Roads/uv"], world, atol=1e-3)
	assert total["Roads"] == pytest.approx(_area3(v, f), rel=1e-5)
	assert total["TerrainCollision"] == pytest.approx(_area3(v, f), rel=1e-5)
	assert sorted((c["i"], c["j"]) for c in out["chunks"]) == [(-1, -1), (-1, 0), (0, -1), (0, 0), (0, 1), (1, -1), (1, 0), (1, 1)]


def test_chunk_key_parts_go_whole(tmp_path):
	v = np.array([[120.0, 5.0, 0.0], [140.0, 5.0, 0.0], [130.0, 20.0, 9.0]])
	part = MeshPart("Buildings", v, np.array([[0, 1, 2]]), uvs=np.zeros((3, 2)), materials=["M_MapFacade"],
		feature_ids=["way/9"], chunk_key=(0, 0))
	out = chunks.write_chunks(tmp_path, [part], 128.0)
	assert len(out["chunks"]) == 1 and out["chunks"][0]["file"] == "chunk_0_0.npz"
	o = out["chunks"][0]["objects"][0]
	assert o["feature_ids"] == ["way/9"] and o["materials"] == ["M_MapFacade"]
	z = np.load(tmp_path / "chunk_0_0.npz")
	assert z["Buildings/v"][:, 0].max() == pytest.approx(140.0)


def test_materials_deduplicated_and_vertices_welded(tmp_path):
	v = np.array([[1.0, 1.0, 0.0], [2.0, 1.0, 0.0], [1.0, 2.0, 0.0]])
	a = MeshPart("Paths", v, np.array([[0, 1, 2]]), uvs=v[:, :2], materials=["M_MapPath"])
	b = MeshPart("Paths", v + [1.0, 1.0, 0.0], np.array([[0, 1, 2]]), uvs=(v + [1.0, 1.0, 0.0])[:, :2],
		materials=["M_MapPlaza", "M_MapPath"], face_materials=np.array([1]))
	c = MeshPart("Paths", np.array([[2.0, 1.0, 0.0], [2.0, 2.0, 0.0], [1.0, 2.0, 0.0]]), np.array([[0, 1, 2]]),
		uvs=np.array([[2.0, 1.0], [2.0, 2.0], [1.0, 2.0]]), materials=["M_MapPlaza"])
	out = chunks.write_chunks(tmp_path, [a, b, c], 128.0)
	o = out["chunks"][0]["objects"][0]
	assert o["materials"] == ["M_MapPath", "M_MapPlaza"]
	assert o["triangles"] == 3 and o["vertices"] == 6  # 9 corners, 3 shared
	z = np.load(tmp_path / "chunk_0_0.npz")
	assert z["Paths/v"].dtype == np.float32 and z["Paths/f"].dtype == np.int32
	assert z["Paths/uv"].dtype == np.float32 and z["Paths/m"].dtype == np.int16
	assert z["Paths/m"].tolist().count(1) == 1


@pytest.fixture(scope="module")
def generated(tmp_path_factory):
	root = tmp_path_factory.mktemp("gen")
	make_processed(root)
	old = common.WORK_DIR
	common.WORK_DIR = root / "work"
	try:
		meshes = generate.run(make_config())
		first = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(meshes.iterdir())}
		meshes2 = generate.run(make_config())
		second = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(meshes2.iterdir())}
	finally:
		common.WORK_DIR = old
	return meshes, first, second


def test_generate_is_byte_deterministic(generated):
	_meshes, first, second = generated
	assert first == second
	assert "manifest.json" in first and any(n.startswith("chunk_") for n in first)


def test_manifest_and_npz_follow_the_contract(generated):
	meshes, _, _ = generated
	man = common.read_json(meshes / "manifest.json")
	for key in ("map_id", "chunk_size", "vertical_origin_m", "origin", "bounds", "spawn_points", "chunks", "stats", "warnings"):
		assert key in man
	assert man["chunk_size"] == 128
	assert len(man["spawn_points"]) >= 4
	for x, y, z, yaw in man["spawn_points"]:
		assert abs(x) < 300 and abs(y) < 300 and -np.pi <= yaw <= np.pi
	S = man["chunk_size"]
	names_seen = set()
	for c in man["chunks"]:
		assert c["file"] == f"chunk_{c['i']}_{c['j']}.npz"
		z = np.load(meshes / c["file"])
		keys = set(z.files)
		for o in c["objects"]:
			n = o["name"]
			names_seen.add(n)
			v, f = z[n + "/v"], z[n + "/f"]
			assert v.dtype == np.float32 and v.shape == (o["vertices"], 3)
			assert f.dtype == np.int32 and f.shape == (o["triangles"], 3)
			assert f.min() >= 0 and f.max() < len(v)
			assert np.isfinite(v).all()
			if n in CLIPPED:  # buildings/trees go whole into their centroid's chunk
				assert v[:, :2].min() >= -1e-3 and v[:, :2].max() <= S + 1e-3
			if o["collision"]:
				assert n + "/uv" not in keys and n + "/m" not in keys and o["materials"] == []
			else:
				assert z[n + "/uv"].shape == (len(v), 2) and z[n + "/m"].dtype == np.int16
				assert z[n + "/m"].max() < len(o["materials"])
				assert all(m in common.MATERIALS for m in o["materials"])
	assert {"Terrain", "TerrainCollision", "Roads", "Sidewalks", "SidewalkCollision", "Paths", "Green"} <= names_seen
	# Every entry has its kind; cell objects are named after kind and cell, with a far LOD per near cell.
	for c in man["chunks"]:
		kinds = {}
		for o in c["objects"]:
			assert o["kind"] in RENDER_OBJECTS + COLLISION_OBJECTS
			if "cell" in o:
				assert o["name"] == "%s_%d_%d" % (o["kind"], *o["cell"])
			else:
				assert o["name"] == o["kind"]
			kinds.setdefault(o["kind"], set()).add(tuple(o.get("cell", (-1, -1))))
		ratio = man["cell_sizes"]["BuildingsLod"] / man["cell_sizes"]["Buildings"]
		for a, b in kinds.get("Buildings", ()):
			assert (int(a // ratio), int(b // ratio)) in kinds["BuildingsLod"]
	assert man["cell_sizes"] == {"Buildings": 64, "BuildingsLod": 64, "Trees": 64, "TreesLod": 64}
	assert man["render"]["draw_distance_m"] > man["render"]["lod_distance_m"]
	assert man["stats"]["lod"]["buildings"] == man["stats"]["buildings"]["count"]
	assert any("tunnel" in w for w in man["warnings"])
	assert man["stats"]["terrain"]["collision"]["max_deviation_from_drawn_m"] <= 0.05


def test_chunk_borders_share_vertices(generated):
	"""Terrain and road vertices on x = 0 (between chunk -1 and 0) are identical on both sides."""
	meshes, _, _ = generated
	man = common.read_json(meshes / "manifest.json")
	S = man["chunk_size"]
	for name in ("Terrain", "Roads"):
		sides = {-1: set(), 0: set()}
		for c in man["chunks"]:
			if c["i"] not in sides or not any(o["name"] == name for o in c["objects"]):
				continue
			z = np.load(meshes / c["file"])
			v = z[name + "/v"].astype(np.float64) + np.array([c["i"] * S, c["j"] * S, 0.0])
			on = np.abs(v[:, 0]) < 1e-4
			sides[c["i"]].update(map(tuple, np.round(v[on], 3).tolist()))
		assert sides[-1] and sides[-1] == sides[0], name
