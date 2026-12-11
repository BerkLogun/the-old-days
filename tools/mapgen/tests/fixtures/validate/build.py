"""Fake meshes/ + generated_maps/ outputs over the synthetic processed data, for validate tests.

	paths = build_all(tmp_path)   # {"processed", "meshes", "out", "project", "cfg"}

Independent of the real generate/export stages: a small, exact implementation of the
contract (chunk-local npz, manifest, GLBs from a minimal glTF writer, map.json with
hashes, map.tscn, fake assets/materials/*.tres), so every check should pass on it and
tests can break one thing at a time.
"""

from __future__ import annotations

import json
import struct
import sys
from pathlib import Path

import numpy as np
import shapely
from shapely.geometry import Polygon, box, shape
from shapely.ops import unary_union

_TOOL = Path(__file__).resolve().parents[3]
if str(_TOOL) not in sys.path:
	sys.path.insert(0, str(_TOOL))
_TESTS = Path(__file__).resolve().parents[2]
if str(_TESTS) not in sys.path:
	sys.path.insert(0, str(_TESTS))

from fixtures import synthetic  # noqa: E402
from mapgen import common  # noqa: E402
from mapgen.validate import TriSurface  # noqa: E402

S = 128.0
GRID = 4.0
TX0, TX1, TY0, TY1 = -140.0, 152.0, -132.0, 140.0   # area bbox + 40 m margin, snapped to 4 m
ROAD_OFFSET, GREEN_OFFSET, CURB = 0.03, 0.02, 0.10


def chunk_of(x: float, y: float) -> tuple[int, int]:
	return int(np.floor(x / S)), int(np.floor(y / S))


def terrain_grid():
	xs = np.arange(TX0, TX1 + 1e-9, GRID)
	ys = np.arange(TY0, TY1 + 1e-9, GRID)
	gx, gy = np.meshgrid(xs, ys)
	z = synthetic._bilinear_dem(gx.ravel(), gy.ravel()).reshape(gx.shape)
	return xs, ys, z


def terrain_parts() -> dict[tuple[int, int], tuple[np.ndarray, np.ndarray]]:
	"""Per chunk: (vertices local metric, faces) of the 4 m terrain grid, SW-NE diagonals."""
	xs, ys, z = terrain_grid()
	out = {}
	for i in range(int(np.floor(TX0 / S)), int(np.ceil(TX1 / S))):
		for j in range(int(np.floor(TY0 / S)), int(np.ceil(TY1 / S))):
			cx = np.nonzero((xs >= i * S - 1e-9) & (xs <= (i + 1) * S + 1e-9))[0]
			cy = np.nonzero((ys >= j * S - 1e-9) & (ys <= (j + 1) * S + 1e-9))[0]
			if len(cx) < 2 or len(cy) < 2:
				continue
			gx, gy = np.meshgrid(xs[cx], ys[cy])
			v = np.stack([gx.ravel(), gy.ravel(), z[np.ix_(cy, cx)].ravel()], axis=1)
			nx = len(cx)
			faces = []
			for r in range(len(cy) - 1):
				for c in range(nx - 1):
					a, b = r * nx + c, r * nx + c + 1
					d, e = (r + 1) * nx + c, (r + 1) * nx + c + 1
					faces += [(a, b, e), (a, e, d)]
			out[(i, j)] = (v, np.asarray(faces, dtype=np.int64))
	return out


def triangulate(geom) -> tuple[np.ndarray, np.ndarray]:
	"""Constrained Delaunay of a (multi)polygon -> 2D vertices (welded), CCW faces."""
	verts: dict[tuple, int] = {}
	faces = []
	if geom.is_empty:
		return np.zeros((0, 2)), np.zeros((0, 3), dtype=np.int64)
	for tri in shapely.constrained_delaunay_triangles(geom).geoms:
		c = list(tri.exterior.coords)[:3]
		a2 = (c[1][0] - c[0][0]) * (c[2][1] - c[0][1]) - (c[1][1] - c[0][1]) * (c[2][0] - c[0][0])
		if abs(a2) < 1e-9:
			continue
		if a2 < 0:
			c = [c[0], c[2], c[1]]
		idx = []
		for p in c:
			k = (round(p[0], 6), round(p[1], 6))
			if k not in verts:
				verts[k] = len(verts)
			idx.append(verts[k])
		faces.append(idx)
	v = np.array(list(verts.keys()), dtype=np.float64).reshape(-1, 2)
	return v, np.asarray(faces, dtype=np.int64).reshape(-1, 3)


class Obj:
	def __init__(self, name: str, materials: list[str] | None = None):
		self.name = name
		self.materials = materials or []
		self.v: list[np.ndarray] = []
		self.f: list[np.ndarray] = []
		self.m: list[np.ndarray] = []
		self.n = 0
		self.feature_ids: set[str] = set()

	def add(self, v, f, mat: int = 0, fid: str | None = None):
		if not len(f):
			return
		self.v.append(np.asarray(v, dtype=np.float64))
		self.f.append(np.asarray(f, dtype=np.int64) + self.n)
		self.m.append(np.full(len(f), mat, dtype=np.int16))
		self.n += len(v)
		if fid:
			self.feature_ids.add(fid)

	def arrays(self):
		return np.concatenate(self.v), np.concatenate(self.f), np.concatenate(self.m)


def _draped(geom, surf: TriSurface, offset: float):
	v2, f = triangulate(geom)
	if not len(f):
		return None, None
	z = surf.height_at(v2[:, 0], v2[:, 1]) + offset
	return np.column_stack([v2, z]), f


def build_meshes(meshes_dir: Path, map_id: str = synthetic.MAP_ID) -> dict:
	meshes_dir = Path(meshes_dir)
	meshes_dir.mkdir(parents=True, exist_ok=True)
	feats = synthetic.features()
	area = Polygon(synthetic.AREA)
	tparts = terrain_parts()
	allv = np.concatenate([v for v, _ in tparts.values()])
	allf = []
	n = 0
	for v, f in tparts.values():
		allf.append(f + n)
		n += len(v)
	surf = TriSurface(allv, np.concatenate(allf))
	chunks: dict[tuple[int, int], dict[str, Obj]] = {}

	def obj(key, name, mats=None) -> Obj:
		return chunks.setdefault(key, {}).setdefault(name, Obj(name, mats))

	for key, (v, f) in tparts.items():
		obj(key, "Terrain", ["M_MapTerrain"]).add(v, f)
		obj(key, "TerrainCollision").add(v, f)
	roads = [f for f in feats if f["kind"] == "road" and not f["props"].get("tunnel")]
	buildings = [f for f in feats if f["kind"] == "building"]
	bunion = unary_union([shape(b["geometry"]) for b in buildings])
	road_geom = unary_union([shape(r["geometry"]).buffer(r["props"]["width"] / 2, cap_style="flat") for r in roads]).intersection(area)
	side = unary_union([shape(r["geometry"]).buffer(r["props"]["width"] / 2 + 2.0, cap_style="flat") for r in roads
		if r["props"]["sidewalk"] != "no"]).difference(road_geom).difference(bunion).intersection(area)
	paths = unary_union([shape(p["geometry"]).buffer(p["props"]["width"] / 2, cap_style="flat") if not p["props"]["area"]
		else shape(p["geometry"]) for p in feats if p["kind"] == "path"]).difference(road_geom).intersection(area)
	green = unary_union([shape(a["geometry"]) for a in feats if a["kind"] == "area" and a["props"]["area_type"] == "park"])
	green = green.difference(road_geom).difference(paths).difference(side).intersection(area)
	for (i, j) in sorted(tparts):
		cb = box(i * S, j * S, (i + 1) * S, (j + 1) * S)
		for name, geom, off, mats, coll in (
				("Roads", road_geom, ROAD_OFFSET, ["M_MapAsphalt"], None),
				("Sidewalks", side, CURB, ["M_MapSidewalk", "M_MapCurb"], "SidewalkCollision"),
				("Paths", paths, ROAD_OFFSET, ["M_MapPath"], None),
				("Green", green, GREEN_OFFSET, ["M_MapGrass"], None)):
			v, f = _draped(geom.intersection(cb), surf, off)
			if v is None:
				continue
			obj((i, j), name, mats).add(v, f)
			if coll:
				obj((i, j), coll).add(v, f)
	for b in buildings:
		fp = shape(b["geometry"])
		key = chunk_of(fp.centroid.x, fp.centroid.y)
		z0 = b["ground"]["min"] - 0.5
		z1 = b["ground"]["mean"] + b["props"]["height"]
		ob = obj(key, "Buildings", ["M_MapFacade", "M_MapRoof"])
		oc = obj(key, "BuildingCollision")
		for ring in [fp.exterior, *fp.interiors]:
			c = np.asarray(ring.coords)[:, :2]
			for a, bb in zip(c[:-1], c[1:]):
				q = np.array([[a[0], a[1], z0], [bb[0], bb[1], z0], [bb[0], bb[1], z1], [a[0], a[1], z1]])
				ff = np.array([[0, 1, 2], [0, 2, 3]])
				ob.add(q, ff, 0, b["id"])
				oc.add(q, ff, 0, b["id"])
		v2, f = triangulate(fp)
		roof = np.column_stack([v2, np.full(len(v2), z1)])
		ob.add(roof, f, 1, b["id"])
		oc.add(roof, f, 0, b["id"])
	for t in (f for f in feats if f["kind"] == "tree"):
		x, y = t["geometry"]["coordinates"]
		g = float(surf.height_at([x], [y])[0])
		v = np.array([[x - 1, y - 1, g - 0.2], [x + 1, y - 1, g - 0.2], [x + 1, y + 1, g - 0.2], [x - 1, y + 1, g - 0.2], [x, y, g + 6]])
		f = np.array([[0, 1, 4], [1, 2, 4], [2, 3, 4], [3, 0, 4]])
		obj(chunk_of(x, y), "Trees", ["M_MapTree"]).add(v, f, 0, t["id"])
		obj(chunk_of(x, y), "TreeCollision").add(v, f, 0, t["id"])

	manifest_chunks = []
	allmin = np.full(3, np.inf)
	allmax = np.full(3, -np.inf)
	for (i, j) in sorted(chunks):
		arrays = {}
		objs = []
		for name in sorted(chunks[(i, j)]):
			o = chunks[(i, j)][name]
			v, f, m = o.arrays()
			allmin = np.minimum(allmin, v.min(axis=0))
			allmax = np.maximum(allmax, v.max(axis=0))
			lv = v.copy()
			lv[:, 0] -= i * S
			lv[:, 1] -= j * S
			collision = name.endswith("Collision")
			arrays[f"{name}/v"] = lv.astype(np.float32)
			arrays[f"{name}/f"] = f.astype(np.int32)
			if not collision:
				arrays[f"{name}/uv"] = (v[:, :2] / 4.0).astype(np.float32)
				arrays[f"{name}/m"] = m.astype(np.int16)
			objs.append({"name": name, "collision": collision, "materials": [] if collision else o.materials,
				"vertices": int(len(v)), "triangles": int(len(f)), "feature_ids": sorted(o.feature_ids)})
		fn = f"chunk_{i}_{j}.npz"
		np.savez(meshes_dir / fn, **arrays)
		manifest_chunks.append({"i": i, "j": j, "file": fn, "objects": objs})
	spawn = []
	for x in (-60.0, -20.0, 40.0, 90.0):
		g = float(surf.height_at([x], [-20.0])[0])
		spawn.append([x, -20.0, round(g + ROAD_OFFSET, 3), 0.0])
	manifest = {"map_id": map_id, "chunk_size": S, "vertical_origin_m": synthetic.VERTICAL_ORIGIN_M,
		"origin": dict(synthetic.ORIGIN), "bounds": {"min": allmin.tolist(), "max": allmax.tolist()},
		"spawn_points": spawn, "chunks": manifest_chunks,
		"stats": {"trees": {"osm": 2, "procedural": 0}}, "warnings": []}
	common.write_json(meshes_dir / "manifest.json", manifest)
	return manifest


# --------------------------------------------------------------------------- minimal glTF writer


def write_glb(path: Path, npz: dict, objects: list[dict]) -> None:
	"""One node + mesh per object, one primitive per material, positions converted to +Y up."""
	gltf = {"asset": {"version": "2.0", "generator": "validate test writer"}, "scene": 0,
		"scenes": [{"nodes": []}], "nodes": [], "meshes": [], "materials": [], "accessors": [],
		"bufferViews": [], "buffers": []}
	blob = bytearray()
	mat_index: dict[str, int] = {}

	def view(data: bytes, target: int) -> int:
		while len(blob) % 4:
			blob.append(0)
		gltf["bufferViews"].append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(data), "target": target})
		blob.extend(data)
		return len(gltf["bufferViews"]) - 1

	for o in objects:
		name = o["name"]
		v = np.asarray(npz[f"{name}/v"], dtype=np.float32)
		f = np.asarray(npz[f"{name}/f"], dtype=np.uint32)
		yup = np.stack([v[:, 0], v[:, 2], -v[:, 1]], axis=1).astype(np.float32)
		groups = [(None, f)]
		if not o["collision"]:
			m = np.asarray(npz[f"{name}/m"])
			groups = [(o["materials"][k], f[m == k]) for k in range(len(o["materials"])) if np.any(m == k)]
		prims = []
		for mname, ff in groups:
			bv = view(yup.tobytes(), 34962)
			gltf["accessors"].append({"bufferView": bv, "componentType": 5126, "count": len(yup), "type": "VEC3",
				"min": yup.min(axis=0).tolist(), "max": yup.max(axis=0).tolist()})
			pos = len(gltf["accessors"]) - 1
			iv = view(ff.astype(np.uint32).tobytes(), 34963)
			gltf["accessors"].append({"bufferView": iv, "componentType": 5125, "count": int(ff.size), "type": "SCALAR"})
			prim = {"attributes": {"POSITION": pos}, "indices": len(gltf["accessors"]) - 1, "mode": 4}
			if mname:
				if mname not in mat_index:
					mat_index[mname] = len(gltf["materials"])
					gltf["materials"].append({"name": mname})
				prim["material"] = mat_index[mname]
			prims.append(prim)
		gltf["meshes"].append({"name": name, "primitives": prims})
		gltf["nodes"].append({"name": name + ("-colonly" if o["collision"] else ""), "mesh": len(gltf["meshes"]) - 1})
		gltf["scenes"][0]["nodes"].append(len(gltf["nodes"]) - 1)
	while len(blob) % 4:
		blob.append(0)
	gltf["buffers"].append({"byteLength": len(blob)})
	js = json.dumps(gltf, separators=(",", ":")).encode("utf-8")
	while len(js) % 4:
		js += b" "
	total = 12 + 8 + len(js) + 8 + len(blob)
	with open(path, "wb") as fh:
		fh.write(struct.pack("<4sII", b"glTF", 2, total))
		fh.write(struct.pack("<II", len(js), 0x4E4F534A))
		fh.write(js)
		fh.write(struct.pack("<II", len(blob), 0x004E4942))
		fh.write(bytes(blob))


def build_output(meshes_dir: Path, processed_dir: Path, out_dir: Path, map_id: str = synthetic.MAP_ID) -> None:
	out_dir = Path(out_dir)
	(out_dir / "chunks").mkdir(parents=True, exist_ok=True)
	manifest = common.read_json(Path(meshes_dir) / "manifest.json")
	nodes = []
	ext = []
	for k, c in enumerate(manifest["chunks"]):
		with np.load(Path(meshes_dir) / c["file"]) as z:
			npz = {key: z[key] for key in z.files}
		stem = f"chunk_{c['i']}_{c['j']}"
		write_glb(out_dir / "chunks" / f"{stem}.glb", npz, c["objects"])
		ext.append(f'[ext_resource type="PackedScene" path="res://generated_maps/{map_id}/chunks/{stem}.glb" id="{k + 1}"]')
		nodes.append(f'[node name="{stem}" parent="Chunks" instance=ExtResource("{k + 1}")]\n'
			f"transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, {c['i'] * S:g}, 0, {-c['j'] * S:g})")
	spawns = [f'[node name="Spawn{k + 1}" type="Marker3D" parent="SpawnPoints"]' for k in range(len(manifest["spawn_points"]))]
	tscn = "\n\n".join([f"[gd_scene load_steps={len(ext) + 1} format=3]", "\n".join(ext),
		'[node name="GeneratedMap" type="Node3D"]', '[node name="Chunks" type="Node3D" parent="."]', *nodes,
		'[node name="SpawnPoints" type="Node3D" parent="."]', *spawns]) + "\n"
	(out_dir / "map.tscn").write_text(tscn, encoding="utf-8")
	doc = common.read_json(Path(processed_dir) / "features.json")
	common.write_json(out_dir / "features.json", {"features": [{"id": f["id"], "kind": f["kind"]} for f in doc["features"]]})
	files = {p.relative_to(out_dir).as_posix(): common.file_sha256(p) for p in sorted(out_dir.rglob("*")) if p.is_file()}
	common.write_json(out_dir / "map.json", {"map_id": map_id, "crs": "EPSG:32635", "origin": dict(synthetic.ORIGIN),
		"vertical_origin_m": synthetic.VERTICAL_ORIGIN_M, "chunk_size": S,
		"counts": {"chunks": len(manifest["chunks"])}, "files": files})


def fake_project(root: Path) -> Path:
	mats = Path(root) / "assets" / "materials"
	mats.mkdir(parents=True, exist_ok=True)
	for name in common.MATERIALS:
		(mats / f"{name}.tres").write_text("[gd_resource]\n", encoding="utf-8")
	return Path(root)


def synthetic_config():
	"""The synthetic config with an explicit origin = the fixture's origin lat/lon.

	The fixture's easting/northing are round numbers, not the projection of
	(38.38, 27.18), so derive lat/lon from them for the CRS check to be meaningful."""
	from pyproj import Transformer
	inv = Transformer.from_crs("EPSG:32635", "EPSG:4326", always_xy=True)
	lon, lat = inv.transform(synthetic.ORIGIN["easting"], synthetic.ORIGIN["northing"])
	cfg = synthetic.make_config()
	cfg.origin = {"lat": lat, "lon": lon}
	# area bbox: the fixture's local area, projected back to lon/lat
	E, N = synthetic.ORIGIN["easting"], synthetic.ORIGIN["northing"]
	ring = [inv.transform(E + x, N + y) for x, y in synthetic.AREA]
	cfg.area.bbox = None
	cfg.area.polygon = [[lo, la] for lo, la in ring]
	return cfg, (lat, lon)


def build_all(tmp: Path) -> dict:
	tmp = Path(tmp)
	processed = synthetic.make_processed(tmp)
	cfg, (lat, lon) = synthetic_config()
	# record the consistent lat/lon in the processed origin too
	doc = common.read_json(processed / "features.json")
	doc["origin"].update({"lat": lat, "lon": lon})
	common.write_json(processed / "features.json", doc)
	meshes = tmp / "work" / synthetic.MAP_ID / "meshes"
	manifest = build_meshes(meshes)
	manifest["origin"] = dict(doc["origin"])
	common.write_json(meshes / "manifest.json", manifest)
	out = tmp / "generated_maps" / synthetic.MAP_ID
	build_output(meshes, processed, out)
	mj = common.read_json(out / "map.json")
	mj["origin"] = dict(doc["origin"])
	common.write_json(out / "map.json", mj)
	project = fake_project(tmp / "project")
	return {"processed": processed, "meshes": meshes, "out": out, "project": project, "cfg": cfg}
