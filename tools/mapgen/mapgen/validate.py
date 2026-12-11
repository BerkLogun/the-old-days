"""Stage 5 — validate: check every stage's output, write report.json/report.md and the previews.

Reads work/<map>/processed/, work/<map>/meshes/ and generated_maps/<map>/ (see
docs/mapgen/DESIGN.md) and runs independent checks. Each check yields a `Check`
(name, status pass/warn/fail/skip, message, measured values). A crash inside one
check becomes a failed check; it never hides the others. `run()` returns False if
any check failed.

The determinism history lives in work/<map>/validate/hashes.json, because the
export stage replaces generated_maps/<map>/ (and with it the previous report)
atomically on every run.
"""

from __future__ import annotations

import hashlib
import json
import math
import re
import struct
import subprocess
import time
import traceback
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable

import numpy as np

from . import common
from .common import log
from .meshdata import COLLISION_HINT, COLLISION_OBJECTS, RENDER_OBJECTS

PASS, WARN, FAIL, SKIP = "pass", "warn", "fail", "skip"
NETWORK_LIMIT_M = 327.0          # game/network/movement_replicator.gd: s16 centimetres
GODOT_BIN = Path("/Applications/Godot.app/Contents/MacOS/Godot")
PROBE_SCENE = "tests/mapgen/map_probe.tscn"
PROBE_TIMEOUT_S = 900

# Ground surfaces: allowed height above the terrain surface rebuilt from the Terrain
# object (metres). Sidewalk curb faces tuck 0.05 m under the ground.
SURFACE_RANGES = {
	"Roads": (-0.005, 0.15),
	"Paths": (-0.005, 0.15),
	"Green": (-0.005, 0.15),
	"Sidewalks": (-0.06, 0.15),
}
# Objects clipped exactly on chunk borders (DESIGN "Chunks").
CLIPPED_OBJECTS = ("Terrain", "TerrainCollision", "Roads", "Sidewalks", "SidewalkCollision", "Paths", "Green")
# render object -> collision twin; True = required (fail when missing), False = warn.
COLLISION_TWINS = {
	"Terrain": ("TerrainCollision", True),
	"Sidewalks": ("SidewalkCollision", True),
	"Buildings": ("BuildingCollision", True),
	"Trees": ("TreeCollision", False),
	"Urban": ("UrbanCollision", False),
}
FOOTPRINT_AREA_TOL = 0.01        # 1 %
FOOTPRINT_CENTROID_TOL_M = 0.5
ORIGIN_TOL_M = 0.5


@dataclass
class Check:
	name: str
	status: str
	message: str
	values: dict = field(default_factory=dict)

	def to_dict(self) -> dict:
		return {"name": self.name, "status": self.status, "message": self.message, "values": _jsonable(self.values)}


def _jsonable(v: Any) -> Any:
	"""Plain JSON types (numpy scalars/arrays, tuples, NaN -> None)."""
	if isinstance(v, dict):
		return {str(k): _jsonable(x) for k, x in v.items()}
	if isinstance(v, (list, tuple)):
		return [_jsonable(x) for x in v]
	if isinstance(v, np.ndarray):
		return _jsonable(v.tolist())
	if isinstance(v, (np.integer,)):
		return int(v)
	if isinstance(v, (np.floating, float)):
		f = float(v)
		return round(f, 6) if math.isfinite(f) else None
	if isinstance(v, (np.bool_,)):
		return bool(v)
	if isinstance(v, Path):
		return v.as_posix()
	return v


def _cfg(cfg: Any, dotted: str, default: Any = None) -> Any:
	cur = cfg
	for part in dotted.split("."):
		if cur is None:
			return default
		cur = cur.get(part) if isinstance(cur, dict) else getattr(cur, part, None)
	return default if cur is None else cur


def _round(x: float, n: int = 3) -> float:
	return float(round(float(x), n))


# --------------------------------------------------------------------------- data


class ObjData:
	"""One object of one chunk (arrays straight from the npz)."""

	def __init__(self, name: str, entry: dict, arrays: dict, offset: tuple[float, float]):
		self.name = name
		self.entry = entry
		# Render objects split into cells are named f"{kind}_{a}_{b}"; old manifests have no kind.
		self.kind = str(entry.get("kind") or name)
		self.collision = bool(entry.get("collision", self.kind in COLLISION_OBJECTS))
		self.materials = list(entry.get("materials") or [])
		self.v = arrays.get("v")
		self.f = arrays.get("f")
		self.uv = arrays.get("uv")
		self.m = arrays.get("m")
		self.offset = offset
		self._local = None

	@property
	def ok(self) -> bool:
		return self.v is not None and self.f is not None and self.v.ndim == 2 and self.v.shape[1] == 3 \
			and self.f.ndim == 2 and self.f.shape[1] == 3

	@property
	def local_v(self) -> np.ndarray:
		"""Vertices in local metric (float64)."""
		if self._local is None:
			v = np.asarray(self.v, dtype=np.float64).copy()
			v[:, 0] += self.offset[0]
			v[:, 1] += self.offset[1]
			self._local = v
		return self._local

	def valid_faces(self) -> np.ndarray:
		"""Faces whose indices are in range (others are reported by mesh_validity)."""
		if not self.ok or len(self.f) == 0:
			return np.zeros((0, 3), dtype=np.int64)
		f = np.asarray(self.f, dtype=np.int64)
		keep = np.all((f >= 0) & (f < len(self.v)), axis=1)
		return f[keep]


class ChunkData:
	def __init__(self, i: int, j: int, file: str, entry: dict):
		self.i, self.j, self.file, self.entry = i, j, file, entry
		self.objects: dict[str, ObjData] = {}
		self.npz_keys: list[str] = []
		self.load_error: str | None = None

	@property
	def stem(self) -> str:
		return f"chunk_{self.i}_{self.j}"


class MapData:
	"""Everything validate/report/preview read, loaded once. Missing parts stay None."""

	def __init__(self, map_id: str, processed_dir: Path, meshes_dir: Path, out_dir: Path, cfg: Any = None,
				project_root: Path | None = None):
		self.map_id = map_id
		self.cfg = cfg
		self.processed_dir = Path(processed_dir)
		self.meshes_dir = Path(meshes_dir)
		self.out_dir = Path(out_dir)
		self.project_root = Path(project_root) if project_root else common.PROJECT_ROOT
		self.load_errors: list[str] = []
		self.features_doc = self._json(self.processed_dir / "features.json")
		self.features: list[dict] = list((self.features_doc or {}).get("features") or [])
		self.stats = self._json(self.processed_dir / "stats.json")
		self.terrain_meta = self._json(self.processed_dir / "terrain.json")
		self.terrain_grid = self._npz(self.processed_dir / "terrain.npz")
		self.manifest = self._json(self.meshes_dir / "manifest.json")
		self.map_json = self._json(self.out_dir / "map.json")
		self.chunk_size = float((self.manifest or {}).get("chunk_size") or _cfg(cfg, "chunk_size_m", 128.0))
		self.chunks: list[ChunkData] = []
		for c in (self.manifest or {}).get("chunks") or []:
			self.chunks.append(self._load_chunk(c))
		self._cache: dict[str, Any] = {}

	# -- loading helpers
	def _json(self, path: Path):
		if not path.is_file():
			return None
		try:
			return common.read_json(path)
		except Exception as e:  # noqa: BLE001
			self.load_errors.append(f"{path.name}: unreadable JSON ({e})")
			return None

	def _npz(self, path: Path):
		if not path.is_file():
			return None
		try:
			with np.load(path, allow_pickle=False) as z:
				return {k: z[k] for k in z.files}
		except Exception as e:  # noqa: BLE001
			self.load_errors.append(f"{path.name}: unreadable npz ({e})")
			return None

	def _load_chunk(self, c: dict) -> ChunkData:
		i, j = int(c.get("i", 0)), int(c.get("j", 0))
		ch = ChunkData(i, j, c.get("file") or f"chunk_{i}_{j}.npz", c)
		arrays = self._npz(self.meshes_dir / ch.file)
		if arrays is None:
			ch.load_error = f"{ch.file}: missing or unreadable"
			arrays = {}
		ch.npz_keys = sorted(arrays)
		off = (i * self.chunk_size, j * self.chunk_size)
		for o in c.get("objects") or []:
			name = o.get("name", "?")
			sub = {k.split("/", 1)[1]: arrays[k] for k in arrays if k.startswith(name + "/")}
			ch.objects[name] = ObjData(name, o, sub, off)
		return ch

	# -- convenience
	def features_of(self, *kinds: str) -> list[dict]:
		return [f for f in self.features if f.get("kind") in kinds]

	def objects(self, kind: str):
		"""(chunk, object) for every well-formed object of this kind (all cells)."""
		for ch in self.chunks:
			for o in ch.objects.values():
				if o.kind == kind and o.ok:
					yield ch, o

	def cached(self, key: str, fn: Callable[[], Any]) -> Any:
		if key not in self._cache:
			self._cache[key] = fn()
		return self._cache[key]

	@property
	def area(self):
		"""Map area (shapely, local metric) from processed/features.json."""
		def build():
			from shapely.geometry import shape
			a = (self.features_doc or {}).get("area")
			return shape(a) if a else None
		return self.cached("area", build)

	@property
	def core_area(self):
		"""The configured area (processed `core_area`); maps processed before the content margin: `area`."""
		def build():
			from shapely.geometry import shape
			a = (self.features_doc or {}).get("core_area")
			return shape(a) if a else self.area
		return self.cached("core_area", build)

	@property
	def crs(self) -> str:
		return (self.features_doc or {}).get("crs") or _cfg(self.cfg, "crs", "EPSG:32635")

	@property
	def origin(self) -> dict:
		return (self.features_doc or {}).get("origin") or (self.manifest or {}).get("origin") or {}

	def terrain_surface(self) -> "TriSurface | None":
		def build():
			vs, fs, n = [], [], 0
			for _, o in self.objects("Terrain"):
				f = o.valid_faces()
				vs.append(o.local_v)
				fs.append(f + n)
				n += len(o.local_v)
			if not vs:
				return None
			return TriSurface(np.concatenate(vs), np.concatenate(fs))
		return self.cached("terrain_surface", build)

	def surface_union(self, name: str):
		"""xy union (shapely) of the non-vertical faces of an object over all chunks."""
		def build():
			import shapely
			polys = []
			for _, o in self.objects(name):
				f = o.valid_faces()
				if not len(f):
					continue
				tri = o.local_v[f][:, :, :2]
				a2 = _cross2(tri[:, 1] - tri[:, 0], tri[:, 2] - tri[:, 0])
				tri = tri[np.abs(a2) > 1e-6]
				if len(tri):
					ring = np.concatenate([tri, tri[:, :1]], axis=1)
					polys.append(shapely.polygons(ring))
			if not polys:
				return None
			geoms = np.concatenate(polys)
			# Weld hairline cracks (< 1 cm) the 5 mm snapping leaves between neighbouring
			# triangles; without it one road network counted as several pieces.
			u = shapely.union_all(geoms, grid_size=0.005)
			return u.buffer(0.01, join_style="mitre").buffer(-0.01, join_style="mitre")
		return self.cached("union:" + name, build)

	def roof_triangles(self):
		"""Upward-facing Buildings triangles: (polys xy, centroids xy, mean z, xy area)."""
		def build():
			import shapely
			tris = []
			for _, o in self.objects("Buildings"):
				f = o.valid_faces()
				if len(f):
					tris.append(o.local_v[f])
			if not tris:
				return None
			t = np.concatenate(tris)
			e1, e2 = t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]
			n = np.cross(e1, e2)
			nl = np.linalg.norm(n, axis=1)
			up = (nl > 1e-9) & (n[:, 2] > 0.7 * np.maximum(nl, 1e-12))
			t = t[up]
			xy = t[:, :, :2]
			ring = np.concatenate([xy, xy[:, :1]], axis=1)
			return {
				"polys": shapely.polygons(ring),
				"xy": xy,
				"centroids": xy.mean(axis=1),
				"z": t[:, :, 2].mean(axis=1),
				"area": 0.5 * np.abs(_cross2(xy[:, 1] - xy[:, 0], xy[:, 2] - xy[:, 0])),
			}
		return self.cached("roofs", build)

	def building_vertices(self) -> np.ndarray | None:
		def build():
			vs = [o.local_v for _, o in self.objects("Buildings")]
			if not vs:
				return None
			v = np.concatenate(vs)
			return v[np.argsort(v[:, 0], kind="stable")]
		return self.cached("bverts", build)


def _cross2(a: np.ndarray, b: np.ndarray) -> np.ndarray:
	return a[..., 0] * b[..., 1] - a[..., 1] * b[..., 0]


class TriSurface:
	"""Exact height lookup on a triangle mesh seen from above (vertical faces ignored)."""

	def __init__(self, verts: np.ndarray, faces: np.ndarray, cell: float = 8.0):
		t = np.asarray(verts, dtype=np.float64)[np.asarray(faces, dtype=np.int64)]
		a2 = _cross2(t[:, 1, :2] - t[:, 0, :2], t[:, 2, :2] - t[:, 0, :2])
		keep = np.abs(a2) > 2e-6
		self.t = t[keep]
		self.a2 = a2[keep]
		self.cell = float(cell)
		self.buckets: dict[tuple[int, int], np.ndarray] = {}
		if not len(self.t):
			self.origin = np.zeros(2)
			return
		mn = self.t[:, :, :2].min(axis=1)
		mx = self.t[:, :, :2].max(axis=1)
		self.origin = mn.min(axis=0)
		lo = np.floor((mn - self.origin) / self.cell).astype(np.int64)
		hi = np.floor((mx - self.origin) / self.cell).astype(np.int64)
		tmp: dict[tuple[int, int], list[int]] = {}
		for k in range(len(self.t)):
			for gx in range(lo[k, 0], hi[k, 0] + 1):
				for gy in range(lo[k, 1], hi[k, 1] + 1):
					tmp.setdefault((gx, gy), []).append(k)
		self.buckets = {key: np.asarray(v, dtype=np.int64) for key, v in tmp.items()}

	def height_at(self, xs, ys) -> np.ndarray:
		xs = np.asarray(xs, dtype=np.float64).ravel()
		ys = np.asarray(ys, dtype=np.float64).ravel()
		out = np.full(len(xs), np.nan)
		if not self.buckets or not len(xs):
			return out
		gx = np.floor((xs - self.origin[0]) / self.cell).astype(np.int64)
		gy = np.floor((ys - self.origin[1]) / self.cell).astype(np.int64)
		order = np.lexsort((gy, gx))
		keys = np.stack([gx[order], gy[order]], axis=1)
		if not len(keys):
			return out
		brk = np.flatnonzero(np.any(np.diff(keys, axis=0) != 0, axis=1)) + 1
		for grp in np.split(order, brk):
			cand = self.buckets.get((int(gx[grp[0]]), int(gy[grp[0]])))
			if cand is None:
				continue
			t = self.t[cand]                       # (c,3,3)
			p = np.stack([xs[grp], ys[grp]], axis=1)[:, None, :]   # (k,1,2)
			a = t[None, :, 0, :2]
			e1 = t[None, :, 1, :2] - a
			e2 = t[None, :, 2, :2] - a
			d = p - a
			den = self.a2[cand][None, :]
			wb = _cross2(d, e2) / den
			wc = _cross2(e1, d) / den
			wa = 1.0 - wb - wc
			inside = (wa >= -1e-7) & (wb >= -1e-7) & (wc >= -1e-7)
			z = wa * t[None, :, 0, 2] + wb * t[None, :, 1, 2] + wc * t[None, :, 2, 2]
			z = np.where(inside, z, -np.inf).max(axis=1)
			out[grp] = np.where(np.isfinite(z), z, np.nan)
		return out


# --------------------------------------------------------------------------- GLB


GLB_MAGIC = b"glTF"
CHUNK_JSON = 0x4E4F534A
CHUNK_BIN = 0x004E4942


def read_glb(path: Path) -> tuple[dict | None, bytes | None, list[str]]:
	"""Parse a binary glTF: (json, bin chunk, structural errors)."""
	errors: list[str] = []
	data = Path(path).read_bytes()
	if len(data) < 20:
		return None, None, [f"file too short ({len(data)} bytes)"]
	magic, version, length = struct.unpack_from("<4sII", data, 0)
	if magic != GLB_MAGIC:
		errors.append(f"bad magic {magic!r}")
	if version != 2:
		errors.append(f"glTF version {version}, expected 2")
	if length != len(data):
		errors.append(f"header length {length} != file size {len(data)}")
	off = 12
	gltf = None
	binc = None
	idx = 0
	while off + 8 <= len(data):
		clen, ctype = struct.unpack_from("<II", data, off)
		body = data[off + 8: off + 8 + clen]
		if len(body) != clen:
			errors.append(f"chunk {idx} truncated ({len(body)} of {clen} bytes)")
			break
		if clen % 4:
			errors.append(f"chunk {idx} length {clen} not 4-byte aligned")
		if idx == 0:
			if ctype != CHUNK_JSON:
				errors.append(f"first chunk type 0x{ctype:08x} is not JSON")
			try:
				gltf = json.loads(body.decode("utf-8").rstrip(" \x00"))
			except Exception as e:  # noqa: BLE001
				errors.append(f"JSON chunk does not parse: {e}")
		elif idx == 1:
			if ctype != CHUNK_BIN:
				errors.append(f"second chunk type 0x{ctype:08x} is not BIN")
			binc = body
		off += 8 + clen
		idx += 1
	if gltf is None and not errors:
		errors.append("no JSON chunk")
	if gltf is not None:
		bufs = gltf.get("buffers") or []
		if bufs and "uri" not in bufs[0]:
			need = int(bufs[0].get("byteLength", 0))
			if binc is None:
				errors.append("buffer 0 has no BIN chunk")
			elif len(binc) < need:
				errors.append(f"BIN chunk {len(binc)} bytes < buffer byteLength {need}")
			elif len(binc) - need > 3:
				errors.append(f"BIN chunk {len(binc)} bytes > buffer byteLength {need} + padding")
		for bv in gltf.get("bufferViews") or []:
			end = int(bv.get("byteOffset", 0)) + int(bv.get("byteLength", 0))
			if binc is not None and bv.get("buffer", 0) == 0 and end > len(binc):
				errors.append(f"bufferView ends at {end} beyond BIN chunk ({len(binc)})")
				break
	return gltf, binc, errors


def _quat_matrix(q) -> np.ndarray:
	x, y, z, w = q
	return np.array([
		[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
		[2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
		[2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
	])


def _node_matrix(node: dict) -> np.ndarray:
	m = np.eye(4)
	if "matrix" in node:
		return np.array(node["matrix"], dtype=np.float64).reshape(4, 4).T
	s = np.diag(list(node.get("scale", [1, 1, 1])) + [1.0])
	r = np.eye(4)
	r[:3, :3] = _quat_matrix(node.get("rotation", [0, 0, 0, 1]))
	t = np.eye(4)
	t[:3, 3] = node.get("translation", [0, 0, 0])
	m = t @ r @ s
	return m


def glb_mesh_nodes(gltf: dict) -> list[dict]:
	"""Mesh nodes with world matrices: [{name, mesh, matrix}] (scene 0, or all roots)."""
	nodes = gltf.get("nodes") or []
	scenes = gltf.get("scenes") or []
	if scenes:
		roots = scenes[gltf.get("scene", 0)].get("nodes") or []
	else:
		children = {c for n in nodes for c in n.get("children") or []}
		roots = [k for k in range(len(nodes)) if k not in children]
	out = []
	stack = [(k, np.eye(4)) for k in roots]
	seen = set()
	while stack:
		k, parent = stack.pop()
		if k in seen or k >= len(nodes):
			continue
		seen.add(k)
		n = nodes[k]
		w = parent @ _node_matrix(n)
		if "mesh" in n:
			out.append({"name": n.get("name", ""), "mesh": n["mesh"], "matrix": w})
		for c in n.get("children") or []:
			stack.append((c, w))
	return sorted(out, key=lambda d: d["name"])


def glb_godot_to_blender_bounds(mn, mx, matrix: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
	"""glTF/Godot AABB (+Y up) under a node matrix -> Blender-axes AABB (x, -z, y)."""
	corners = np.array([[x, y, z, 1.0] for x in (mn[0], mx[0]) for y in (mn[1], mx[1]) for z in (mn[2], mx[2])])
	w = (matrix @ corners.T).T[:, :3]
	b = np.stack([w[:, 0], -w[:, 2], w[:, 1]], axis=1)
	return b.min(axis=0), b.max(axis=0)


# --------------------------------------------------------------------------- checks


def check_inputs(d: MapData) -> Check:
	found = {
		"processed/features.json": d.features_doc is not None,
		"processed/terrain.npz": d.terrain_grid is not None,
		"processed/terrain.json": d.terrain_meta is not None,
		"processed/stats.json": d.stats is not None,
		"meshes/manifest.json": d.manifest is not None,
		"meshes/chunks": sum(1 for c in d.chunks if c.load_error is None),
		"output/map.json": d.map_json is not None,
		"output/map.tscn": (d.out_dir / "map.tscn").is_file(),
	}
	missing = [k for k, v in found.items() if not v]
	bad_chunks = [c.load_error for c in d.chunks if c.load_error]
	values = {"found": found, "load_errors": d.load_errors + bad_chunks}
	if d.features_doc is None and d.manifest is None:
		return Check("inputs", FAIL, "neither processed/features.json nor meshes/manifest.json exist; run the pipeline first", values)
	if d.load_errors or bad_chunks:
		return Check("inputs", FAIL, "; ".join(d.load_errors + bad_chunks), values)
	if missing:
		return Check("inputs", WARN, "missing: " + ", ".join(missing) + " (checks that need them are skipped)", values)
	return Check("inputs", PASS, f"all stage outputs present ({found['meshes/chunks']} chunks)", values)


def check_crs(d: MapData) -> Check:
	from pyproj import Transformer
	problems: list[str] = []
	values: dict[str, Any] = {}
	crs_seen = {
		"config": _cfg(d.cfg, "crs"),
		"features.json": (d.features_doc or {}).get("crs"),
		"map.json": (d.map_json or {}).get("crs"),
		"terrain.json": _find_key(d.terrain_meta, ("target_crs", "crs_target", "crs")),
		"manifest": (d.manifest or {}).get("crs"),
	}
	crs_seen = {k: v for k, v in crs_seen.items() if v}
	values["crs"] = crs_seen
	if len({str(v).upper() for v in crs_seen.values()}) > 1:
		problems.append(f"CRS disagree: {crs_seen}")
	crs = d.crs
	origins = {k: o for k, o in (
		("features.json", (d.features_doc or {}).get("origin")),
		("manifest", (d.manifest or {}).get("origin")),
		("map.json", (d.map_json or {}).get("origin")),
	) if o}
	values["origins"] = origins
	en = {(o.get("easting"), o.get("northing")) for o in origins.values()}
	if len(en) > 1:
		problems.append(f"origin easting/northing disagree between {', '.join(origins)}")
	vo = {k: v for k, v in (
		("features.json", (d.features_doc or {}).get("vertical_origin_m")),
		("manifest", (d.manifest or {}).get("vertical_origin_m")),
		("map.json", (d.map_json or {}).get("vertical_origin_m")),
		("terrain.json", (d.terrain_meta or {}).get("vertical_origin_m")),
	) if v is not None}
	values["vertical_origin_m"] = vo
	if len({round(float(v), 3) for v in vo.values()}) > 1:
		problems.append(f"vertical_origin_m disagree: {vo}")
	o = d.origin
	if not o or o.get("easting") is None:
		return Check("crs", SKIP if not problems else FAIL, "no origin recorded" + ("; " + "; ".join(problems) if problems else ""), values)
	E, N = float(o["easting"]), float(o["northing"])
	if abs(E - round(E)) > 1e-6 or abs(N - round(N)) > 1e-6:
		problems.append(f"projected origin ({E}, {N}) is not rounded to whole metres")
	fwd = Transformer.from_crs("EPSG:4326", crs, always_xy=True)
	inv = Transformer.from_crs(crs, "EPSG:4326", always_xy=True)
	lon0, lat0 = inv.transform(E, N)
	values["origin_lonlat_from_projected"] = [lon0, lat0]
	if o.get("lat") is not None:
		e1, n1 = fwd.transform(float(o["lon"]), float(o["lat"]))
		dev = (abs(e1 - E), abs(n1 - N))
		values["recorded_latlon_deviation_m"] = [_round(dev[0]), _round(dev[1])]
		if max(dev) > ORIGIN_TOL_M + 1e-6:
			problems.append(f"recorded origin lat/lon reprojects {max(dev):.2f} m from easting/northing")
	cfg_origin = _cfg(d.cfg, "origin")
	if d.cfg is not None:
		candidates: dict[str, tuple[float, float]] = {}
		if isinstance(cfg_origin, dict):
			candidates["config origin"] = fwd.transform(float(cfg_origin["lon"]), float(cfg_origin["lat"]))
		else:
			try:
				ll = d.cfg.area_polygon_lonlat()
				w, s, e, n = ll.bounds
				candidates["auto: lon/lat bbox centre"] = fwd.transform((w + e) / 2, (s + n) / 2)
				proj = _project(ll, fwd)
				pw, ps, pe, pn = proj.bounds
				candidates["auto: projected bbox centre"] = ((pw + pe) / 2, (ps + pn) / 2)
			except Exception as ex:  # noqa: BLE001
				values["auto_origin_error"] = str(ex)
		devs = {k: (abs(c[0] - E), abs(c[1] - N)) for k, c in candidates.items()}
		values["config_origin_deviation_m"] = {k: [_round(v[0]), _round(v[1])] for k, v in devs.items()}
		if devs and min(max(v) for v in devs.values()) > ORIGIN_TOL_M + 1e-6:
			problems.append(f"origin is {min(max(v) for v in devs.values()):.2f} m from the configured/auto origin")
		# area: config lon/lat polygon projected to local vs processed area
		try:
			ll = d.cfg.area_polygon_lonlat()
			local = _project(ll, fwd, (E, N))
			if d.core_area is not None:
				sym = local.symmetric_difference(d.core_area).area
				haus = local.hausdorff_distance(d.core_area)
				values["area_symdiff_m2"] = _round(sym, 2)
				values["area_hausdorff_m"] = _round(haus)
				if haus > 1.0 or sym > 0.01 * max(local.area, 1.0):
					problems.append(f"processed area differs from the configured area (Hausdorff {haus:.2f} m)")
			# the built extent = the configured area grown by content_margin_m
			cm = float((d.features_doc or {}).get("content_margin_m") or 0.0)
			if d.area is not None and cm > 0:
				from .process import content_area
				expect = content_area(local, cm)
				haus = expect.hausdorff_distance(d.area)
				values["content_margin_m"] = cm
				values["content_area_hausdorff_m"] = _round(haus)
				if haus > 1.0:
					problems.append(f"processed content area is not the area grown by {cm:g} m (Hausdorff {haus:.2f} m)")
		except Exception as ex:  # noqa: BLE001
			values["area_compare_error"] = str(ex)
	# vertical origin = terrain height at the origin
	if d.terrain_grid is not None and vo:
		z0 = _grid_bilinear(d.terrain_grid, 0.0, 0.0)
		values["terrain_height_at_origin_m"] = None if z0 is None else _round(z0)
		if z0 is not None and abs(z0) > 0.1:
			problems.append(f"terrain.npz height at the origin is {z0:.2f} m, expected ~0 (vertical origin)")
	if problems:
		return Check("crs", FAIL, "; ".join(problems), values)
	return Check("crs", PASS, f"{crs}, origin E{E:.0f} N{N:.0f} ({lat0:.6f}, {lon0:.6f}) consistent everywhere", values)


def _project(geom, transformer, offset=(0.0, 0.0)):
	"""Reproject a shapely geometry (lon/lat -> projected), minus an offset."""
	import shapely

	def fn(c):
		x, y = transformer.transform(c[:, 0], c[:, 1])
		return np.column_stack([np.asarray(x) - offset[0], np.asarray(y) - offset[1]])
	return shapely.transform(geom, fn)


def _find_key(obj: Any, keys: tuple[str, ...]) -> Any:
	if not isinstance(obj, dict):
		return None
	for k in keys:
		if k in obj and not isinstance(obj[k], (dict, list)):
			return obj[k]
	return None


def _grid_bilinear(g: dict, x: float, y: float) -> float | None:
	try:
		h = np.asarray(g["heights"], dtype=np.float64)
		x0, y0, dx, dy = (float(np.asarray(g[k])) for k in ("x0", "y0", "dx", "dy"))
	except Exception:  # noqa: BLE001
		return None
	c = (x - x0) / dx
	r = (y - y0) / dy
	if not (0 <= c <= h.shape[1] - 1 and 0 <= r <= h.shape[0] - 1):
		return None
	c0, r0 = min(int(c), h.shape[1] - 2), min(int(r), h.shape[0] - 2)
	fc, fr = c - c0, r - r0
	return float(h[r0, c0] * (1 - fc) * (1 - fr) + h[r0, c0 + 1] * fc * (1 - fr)
		+ h[r0 + 1, c0] * (1 - fc) * fr + h[r0 + 1, c0 + 1] * fc * fr)


def check_bounds(d: MapData) -> Check:
	if d.area is None or not d.chunks:
		return Check("geographic_bounds", SKIP, "needs processed area and meshes")
	margin = float(_cfg(d.cfg, "area.margin_m", 40.0))
	# the terrain grid snaps outwards to whole mesh cells
	tol = 1.0 + float(_cfg(d.cfg, "terrain.mesh_resolution_m", 4.0))
	ax0, ay0, ax1, ay1 = d.area.bounds
	lim = (ax0 - margin - tol, ay0 - margin - tol, ax1 + margin + tol, ay1 + margin + tol)
	S = d.chunk_size
	per_obj: dict[str, dict] = {}
	overflow: list[str] = []
	chunk_overflow: list[str] = []
	allmin = np.full(3, np.inf)
	allmax = np.full(3, -np.inf)
	for ch in d.chunks:
		for name, o in ch.objects.items():
			if not o.ok or not len(o.v):
				continue
			v = o.local_v
			finite = np.all(np.isfinite(v), axis=1)
			if not finite.any():
				continue
			v = v[finite]
			mn, mx = v.min(axis=0), v.max(axis=0)
			allmin = np.minimum(allmin, mn)
			allmax = np.maximum(allmax, mx)
			r = per_obj.setdefault(o.kind, {"min": mn.copy(), "max": mx.copy()})
			r["min"] = np.minimum(r["min"], mn)
			r["max"] = np.maximum(r["max"], mx)
			over = max(lim[0] - mn[0], lim[1] - mn[1], mx[0] - lim[2], mx[1] - lim[3])
			if over > 0:
				overflow.append(f"{ch.stem}/{name} {over:.1f} m outside")
			if o.kind in CLIPPED_OBJECTS:
				cl = np.asarray(o.v, dtype=np.float64)[finite]
				co = max(-cl[:, 0].min(), -cl[:, 1].min(), cl[:, 0].max() - S, cl[:, 1].max() - S)
				if co > 0.01:
					chunk_overflow.append(f"{ch.stem}/{name} {co:.2f} m past the chunk border")
	values: dict[str, Any] = {
		"area_local_bounds": [ax0, ay0, ax1, ay1],
		"allowed_bounds": list(lim),
		"margin_m": margin,
		"mesh_bounds_min": allmin, "mesh_bounds_max": allmax,
		"per_object": {k: {"min": v["min"], "max": v["max"]} for k, v in sorted(per_obj.items())},
	}
	problems = []
	if overflow:
		problems.append("vertices outside area bbox + margin: " + ", ".join(overflow[:8]))
	if chunk_overflow:
		problems.append("clipped objects past their chunk: " + ", ".join(chunk_overflow[:8]))
	t = per_obj.get("Terrain")
	if t is not None:
		cover = (t["min"][0] <= ax0 + 0.01, t["min"][1] <= ay0 + 0.01, t["max"][0] >= ax1 - 0.01, t["max"][1] >= ay1 - 0.01)
		values["terrain_covers_area"] = all(cover)
		if not all(cover):
			problems.append(f"terrain {np.round(t['min'][:2], 1).tolist()}..{np.round(t['max'][:2], 1).tolist()} does not cover the area bbox")
	mb = (d.manifest or {}).get("bounds")
	if mb and np.all(np.isfinite(allmin)):
		dev = max(np.abs(np.asarray(mb["min"]) - allmin).max(), np.abs(np.asarray(mb["max"]) - allmax).max())
		values["manifest_bounds_deviation_m"] = _round(dev)
		if dev > 0.05:
			problems.append(f"manifest bounds differ from the vertices by {dev:.2f} m")
	try:
		from pyproj import Transformer
		o = d.origin
		inv = Transformer.from_crs(d.crs, "EPSG:4326", always_xy=True)
		E, N = float(o["easting"]), float(o["northing"])
		lon_a, lat_a = inv.transform(E + ax0, N + ay0)
		lon_b, lat_b = inv.transform(E + ax1, N + ay1)
		values["area_lonlat_bounds"] = {"west": lon_a, "south": lat_a, "east": lon_b, "north": lat_b}
	except Exception:  # noqa: BLE001
		pass
	if problems:
		return Check("geographic_bounds", FAIL, "; ".join(problems), values)
	return Check("geographic_bounds", PASS,
		f"all vertices inside the area bbox + {margin:g} m margin; terrain covers the area", values)


def _sample_line(line, step: float) -> list:
	n = max(int(line.length // step), 1)
	return [line.interpolate(k * line.length / n) for k in range(n + 1)]


def _iter_lines(geom):
	if geom is None or geom.is_empty:
		return
	if geom.geom_type == "LineString":
		yield geom
	elif geom.geom_type in ("MultiLineString", "GeometryCollection"):
		for g in geom.geoms:
			yield from _iter_lines(g)


def measure_widths(d: MapData, kind: str, obj: str, step: float = 8.0, exclude: tuple[str, ...] = ()) -> dict | None:
	"""Width of the generated surface across each source centreline, away from junctions.

	`exclude`: objects that legitimately cut this surface (ground.py subtracts roads and
	sidewalks from paths); samples closer to them than the half width are skipped."""
	import shapely
	from shapely.geometry import LineString, shape
	from shapely.strtree import STRtree
	surf = d.surface_union(obj)
	if surf is None:
		return None
	feats = []
	for f in d.features_of(kind):
		p = f.get("props") or {}
		if p.get("area") or not p.get("width") or p.get("tunnel") or not f.get("geometry"):
			continue
		g = shape(f["geometry"])
		for ln in _iter_lines(g):
			feats.append((f["id"], float(p["width"]), p.get("highway", "?"), p.get("width_source", "?"), ln))
	if not feats:
		return None
	lines = [x[4] for x in feats]
	tree = STRtree(lines)
	parts = list(getattr(surf, "geoms", [surf]))
	ptree = STRtree(parts)
	inner = d.area.buffer(-2.0) if d.area is not None else None
	ex = [u for u in (d.surface_union(n) for n in exclude) if u is not None]
	ex_geom = shapely.union_all(ex) if ex else None
	per_feature: dict[str, list[float]] = {}
	info: dict[str, tuple] = {}
	for k, (fid, w, hw, src, ln) in enumerate(feats):
		info[fid] = (w, hw, src)
		L = ln.length
		if L < 2 * w + 2:
			continue
		n = max(int((L - 2 * w) // step), 1)
		for s in np.linspace(w, L - w, n + 1):
			pt = ln.interpolate(s)
			if inner is not None and not inner.contains(pt):
				continue
			if ex_geom is not None and ex_geom.distance(pt) < w / 2 + 0.5:
				continue
			near = tree.query(pt.buffer(w / 2 + 20.0))
			clash = False
			for q in near:
				if q == k:
					continue
				ow = feats[q][1]
				if lines[q].distance(pt) < w / 2 + ow / 2 + 3.0:
					clash = True
					break
			if clash:
				continue
			a = ln.interpolate(max(s - 0.5, 0))
			b = ln.interpolate(min(s + 0.5, L))
			dx, dy = b.x - a.x, b.y - a.y
			nrm = math.hypot(dx, dy)
			if nrm < 1e-9:
				continue
			px, py = -dy / nrm, dx / nrm
			h = 1.5 * w + 2.0
			seg = LineString([(pt.x - px * h, pt.y - py * h), (pt.x + px * h, pt.y + py * h)])
			hit = ptree.query(pt, predicate="intersects")
			if not len(hit):
				per_feature.setdefault(fid, []).append(0.0)
				continue
			cut = shapely.intersection(seg, parts[int(hit[0])])
			best = 0.0
			for piece in _iter_lines(cut):
				if piece.distance(pt) < 1e-6:
					best = max(best, piece.length)
			# a piece touching the probe end means the surface is wider than we looked
			per_feature.setdefault(fid, []).append(best)
	rows = []
	for fid, ws in sorted(per_feature.items()):
		w, hw, src = info[fid]
		m = float(np.median(ws))
		rows.append({"id": fid, "highway": hw, "width": w, "width_source": src, "measured": _round(m, 2),
			"samples": len(ws), "ratio": _round(m / w, 3)})
	if not rows:
		return {"features": 0, "samples": 0}
	ratios = np.array([r["ratio"] for r in rows])
	bad = [r for r in rows if abs(r["measured"] - r["width"]) > max(0.25, 0.1 * r["width"])]
	return {
		"features": len(rows), "samples": int(sum(r["samples"] for r in rows)),
		"median_ratio": _round(np.median(ratios), 3), "min_ratio": _round(ratios.min(), 3), "max_ratio": _round(ratios.max(), 3),
		"mismatched": len(bad),
		"worst": sorted(bad, key=lambda r: -abs(r["ratio"] - 1))[:8],
	}


def building_measurements(d: MapData) -> dict | None:
	"""Per source building: generated roof outline area/centroid/height, wall bottom vs ground."""
	def build():
		import shapely
		from shapely.geometry import shape
		from shapely.strtree import STRtree
		roofs = d.roof_triangles()
		blds = [f for f in d.features_of("building") if f.get("geometry")]
		if roofs is None or not blds:
			return None
		fps = [shape(f["geometry"]) for f in blds]
		tree = STRtree(shapely.points(roofs["centroids"]))
		pairs = tree.query(np.array([fp.buffer(0.05) for fp in fps], dtype=object), predicate="contains")
		groups: dict[int, list[int]] = {}
		for a, b in zip(pairs[0].tolist(), pairs[1].tolist()):
			groups.setdefault(a, []).append(b)
		bv = d.building_vertices()
		surf = d.terrain_surface()
		out = []
		for k, (f, fp) in enumerate(zip(blds, fps)):
			p = f.get("props") or {}
			ground = f.get("ground") or {}
			row: dict[str, Any] = {"id": f["id"], "source_area": fp.area, "height": p.get("height"),
				"height_source": p.get("height_source"), "min_height": p.get("min_height")}
			idx = groups.get(k)
			if not idx:
				row["missing"] = True
				out.append(row)
				continue
			idx = np.asarray(idx)
			u = shapely.union_all(roofs["polys"][idx])
			row["generated_area"] = u.area
			row["area_error"] = abs(u.area - fp.area) / max(fp.area, 1e-9)
			row["centroid_shift"] = u.centroid.distance(fp.centroid)
			z = roofs["z"][idx]
			wts = roofs["area"][idx]
			o = np.argsort(z)
			cw = np.cumsum(wts[o])
			roof_z = float(z[o][np.searchsorted(cw, cw[-1] / 2)])
			row["roof_z"] = roof_z
			# eave / parapet top: upward faces with a vertex ON the outline (a parapet insets the
			# slab; rooftop units sit inside), area-weighted median
			vx = roofs["xy"][idx].reshape(-1, 2)
			on = (shapely.distance(fp.boundary, shapely.points(vx)) < 0.02).reshape(-1, 3).any(axis=1)
			if on.any():
				ze, we = z[on], wts[on]
				oe = np.argsort(ze)
				ce = np.cumsum(we[oe])
				eave_z = float(ze[oe][np.searchsorted(ce, ce[-1] / 2)])
			else:
				eave_z = roof_z
			row["eave_z"] = eave_z
			if ground.get("mean") is not None:
				row["measured_height"] = eave_z - float(ground["mean"])
				row["slab_height"] = roof_z - float(ground["mean"])
			if bv is not None and surf is not None:
				x0, y0, x1, y1 = fp.bounds
				lo, hi = np.searchsorted(bv[:, 0], [x0 - 0.1, x1 + 0.1])
				cand = bv[lo:hi]
				cand = cand[(cand[:, 1] >= y0 - 0.1) & (cand[:, 1] <= y1 + 0.1)]
				if len(cand):
					inside = shapely.contains_xy(fp.buffer(0.05), cand[:, 0], cand[:, 1])
					cand = cand[inside]
				if len(cand):
					ring = shapely.segmentize(fp.exterior if fp.geom_type == "Polygon" else fp.convex_hull.exterior, 1.0)
					pts = np.asarray(ring.coords)
					gz = surf.height_at(pts[:, 0], pts[:, 1])
					gz = gz[np.isfinite(gz)]
					if len(gz):
						row["wall_bottom"] = float(cand[:, 2].min())
						row["ground_min"] = float(gz.min())
						row["ground_max"] = float(gz.max())
			out.append(row)
		return out
	return d.cached("buildings", build)


def check_unit_scale(d: MapData) -> Check:
	values: dict[str, Any] = {}
	problems_fail: list[str] = []
	problems_warn: list[str] = []
	# chunk size
	S = d.chunk_size
	sizes = {"manifest": (d.manifest or {}).get("chunk_size"), "config": _cfg(d.cfg, "chunk_size_m"),
		"map.json": (d.map_json or {}).get("chunk_size")}
	sizes = {k: float(v) for k, v in sizes.items() if v is not None}
	values["chunk_size"] = sizes
	if len(set(sizes.values())) > 1:
		problems_fail.append(f"chunk size disagree: {sizes}")
	ext = []
	for _, o in d.objects("Terrain"):
		if len(o.v):
			v = np.asarray(o.v, dtype=np.float64)
			ext.append(max(v[:, 0].max() - v[:, 0].min(), v[:, 1].max() - v[:, 1].min()))
	if ext:
		values["terrain_chunk_extent_max_m"] = _round(max(ext))
		if max(ext) > S + 0.01 or max(ext) < 0.25 * S:
			problems_fail.append(f"largest terrain chunk spans {max(ext):.2f} m, chunk size is {S:g} m")
	# terrain grid spacing vs native DEM resolution
	if d.terrain_grid is not None:
		try:
			dx, dy = float(np.asarray(d.terrain_grid["dx"])), float(np.asarray(d.terrain_grid["dy"]))
			values["terrain_grid_spacing_m"] = [dx, dy]
			native = _native_res_m(d.terrain_meta)
			values["dem_native_resolution_m"] = native
			if native:
				r = max(abs(dx), abs(dy)) / max(native)
				if not (0.25 <= r <= 4.0):
					problems_fail.append(f"terrain grid spacing {dx:g}x{dy:g} m vs native DEM {native} m")
		except Exception as e:  # noqa: BLE001
			values["terrain_grid_error"] = str(e)
	# road / path widths
	for kind, obj, ex in (("road", "Roads", ()), ("path", "Paths", ("Roads", "Sidewalks"))):
		m = measure_widths(d, kind, obj, exclude=ex)
		if m is None:
			continue
		values[f"{kind}_widths"] = m
		r = m.get("median_ratio")
		if r is None or m.get("samples", 0) < 3:
			continue
		if not (0.8 <= r <= 1.25):
			(problems_fail if kind == "road" else problems_warn).append(
				f"{obj} width / props width median {r:.2f} (unit mismatch?)")
		elif not (0.95 <= r <= 1.05):
			problems_warn.append(f"{obj} width / props width median {r:.2f}")
		elif kind == "road" and m["mismatched"] > max(1, 0.1 * m["features"]):
			problems_warn.append(f"{m['mismatched']} of {m['features']} roads off by > max(0.25 m, 10 %)")
	# building heights
	rows = building_measurements(d)
	if rows:
		hs = [(r["measured_height"], r["height"], r["id"]) for r in rows
			if r.get("measured_height") is not None and r.get("height") and not r.get("min_height")]
		if hs:
			ratio = np.array([a / b for a, b, _ in hs])
			err = np.array([a - b for a, b, _ in hs])
			off = [(i, a, b) for a, b, i in hs if abs(a - b) > 1.0]
			slab = [r["slab_height"] - r["height"] for r in rows if r.get("slab_height") is not None and r.get("height")]
			values["building_heights"] = {
				"buildings": len(hs), "median_ratio": _round(np.median(ratio)), "mean_error_m": _round(err.mean()),
				"max_abs_error_m": _round(np.abs(err).max()), "off_by_more_than_1m": len(off),
				"measured_at": "eave/parapet top along the outline minus ground.mean",
				"roof_slab_minus_height_median_m": _round(np.median(slab)) if slab else None,
				"worst": [{"id": i, "measured": _round(a, 2), "props": b} for i, a, b in
					sorted(off, key=lambda t: -abs(t[1] - t[2]))[:8]],
			}
			r = float(np.median(ratio))
			if not (0.8 <= r <= 1.25):
				problems_fail.append(f"building height (roof z - ground.mean) / props height median {r:.2f}")
			elif off:
				problems_warn.append(f"{len(off)} of {len(hs)} buildings' roof height differs > 1 m from props height")
	if problems_fail:
		return Check("unit_scale", FAIL, "; ".join(problems_fail + problems_warn), values)
	if problems_warn:
		return Check("unit_scale", WARN, "; ".join(problems_warn), values)
	parts = []
	if "road_widths" in values and values["road_widths"].get("median_ratio"):
		parts.append(f"road width ratio {values['road_widths']['median_ratio']:.3f}")
	if "building_heights" in values:
		parts.append(f"building height ratio {values['building_heights']['median_ratio']:.3f}")
	parts.append(f"chunk {S:g} m")
	return Check("unit_scale", PASS, "metres everywhere: " + ", ".join(parts), values)


def _native_res_m(meta: Any) -> list[float] | None:
	if not isinstance(meta, dict):
		return None
	for k in ("native_resolution_m", "resolution_m", "native_resolution_metres"):
		v = meta.get(k)
		if isinstance(v, (int, float)):
			return [float(v)]
		if isinstance(v, (list, tuple)) and v and all(isinstance(x, (int, float)) for x in v):
			return [float(x) for x in v]
		if isinstance(v, dict):
			nums = [float(x) for x in v.values() if isinstance(x, (int, float))]
			if nums:
				return nums
	nr = meta.get("native_resolution")
	if isinstance(nr, dict):
		for k in ("m", "metres", "meters"):
			if k in nr:
				return _native_res_m({"native_resolution_m": nr[k]})
	return None


def check_network_range(d: MapData) -> Check:
	if d.area is None:
		return Check("network_range", SKIP, "needs the processed area")
	ax0, ay0, ax1, ay1 = d.area.bounds
	zs = []
	surf = d.terrain_surface()
	if surf is not None and len(surf.t):
		pts = surf.t.reshape(-1, 3)
		import shapely
		inside = shapely.contains_xy(d.area.buffer(1.0), pts[:, 0], pts[:, 1])
		zs = pts[inside, 2]
	zmin = float(np.min(zs)) if len(zs) else 0.0
	zmax = float(np.max(zs)) if len(zs) else 0.0
	ext = {"x": max(abs(ax0), abs(ax1)), "y": max(abs(ay0), abs(ay1)), "z": max(abs(zmin), abs(zmax) + 2.0)}
	values = {"area_x": [ax0, ax1], "area_y": [ay0, ay1], "ground_z": [zmin, zmax], "max_abs": ext,
		"limit_m": NETWORK_LIMIT_M}
	spawns = (d.manifest or {}).get("spawn_points") or []
	bad_spawn = [s for s in spawns if max(abs(s[0]), abs(s[1]), abs(s[2])) >= NETWORK_LIMIT_M]
	values["spawn_points_out_of_range"] = len(bad_spawn)
	over = {k: v for k, v in ext.items() if v >= NETWORK_LIMIT_M}
	if not over and not bad_spawn:
		return Check("network_range", PASS,
			f"playable area within |x| {ext['x']:.0f}, |y| {ext['y']:.0f}, |z| {ext['z']:.0f} m (limit {NETWORK_LIMIT_M:g} m)", values)
	span_x, span_y = ax1 - ax0, ay1 - ay0
	side = 2 * NETWORK_LIMIT_M - 20.0       # keep 10 m of slack on each side
	nx, ny = math.ceil(span_x / side), math.ceil(span_y / side)
	if nx * ny == 1:
		cx, cy = (ax0 + ax1) / 2, (ay0 + ay1) / 2
		hint = (f"the area ({span_x:.0f} x {span_y:.0f} m) fits the limit if the origin moves to its centre "
			f"(offset {cx:+.0f}, {cy:+.0f} m: set `origin` in the config)")
	else:
		hint = (f"split into {nx} x {ny} maps of <= {side:.0f} m each, every one with its own origin, "
			f"or widen the position encoding in movement_replicator.gd")
	values["suggested_partition"] = [nx, ny]
	msg = "positions beyond the +-327 m network limit: " + ", ".join(f"|{k}| up to {v:.0f} m" for k, v in over.items())
	if bad_spawn:
		msg += f"; {len(bad_spawn)} spawn points out of range"
	return Check("network_range", WARN, msg + "; " + hint, values)


def check_geometry(d: MapData) -> Check:
	if d.features_doc is None:
		return Check("geometry_validity", SKIP, "needs processed/features.json")
	from shapely.geometry import shape
	from shapely.validation import explain_validity
	invalid, empty, nogeom = [], [], []
	by_kind: dict[str, int] = {}
	for f in d.features:
		by_kind[f.get("kind", "?")] = by_kind.get(f.get("kind", "?"), 0) + 1
		g = f.get("geometry")
		if not g:
			nogeom.append(f.get("id"))
			continue
		try:
			s = shape(g)
		except Exception as e:  # noqa: BLE001
			invalid.append(f"{f.get('id')}: {e}")
			continue
		if s.is_empty:
			empty.append(f.get("id"))
		elif not s.is_valid:
			invalid.append(f"{f.get('id')}: {explain_validity(s)}")
	ids = [f.get("id") for f in d.features]
	dups = sorted({i for i in ids if ids.count(i) > 1}) if len(ids) != len(set(ids)) else []
	unsorted = ids != sorted(ids)
	repaired = _sum_keys(d.stats, ("repair",))
	dropped = _sum_keys(d.stats, ("drop",))
	empty_objs = []
	for ch in d.chunks:
		for name, o in ch.objects.items():
			if int(o.entry.get("triangles", -1)) == 0 or (o.ok and len(o.f) == 0):
				empty_objs.append(f"{ch.stem}/{name}")
	no_parts = []
	if d.manifest is not None:
		# source features of drawable kinds that no object lists
		listed = set()
		for ch in d.chunks:
			for o in ch.objects.values():
				listed.update(o.entry.get("feature_ids") or [])
		for f in d.features_of("building"):
			if f["id"] not in listed:
				no_parts.append(f["id"])
	values = {"features_by_kind": by_kind, "invalid": invalid[:20], "invalid_count": len(invalid),
		"empty": empty[:20], "no_geometry": nogeom[:20], "duplicate_ids": dups[:20], "unsorted_ids": unsorted,
		"repaired": repaired, "dropped": dropped, "empty_objects": empty_objs,
		"buildings_not_in_any_object": len(no_parts), "buildings_not_in_any_object_ids": no_parts[:20]}
	if invalid or nogeom or dups:
		return Check("geometry_validity", FAIL,
			f"{len(invalid)} invalid, {len(nogeom)} without geometry, {len(dups)} duplicate ids in processed features", values)
	warns = []
	if empty:
		warns.append(f"{len(empty)} empty geometries")
	if unsorted:
		warns.append("features not sorted by id (determinism)")
	if empty_objs:
		warns.append(f"{len(empty_objs)} empty mesh objects")
	if no_parts:
		warns.append(f"{len(no_parts)} buildings listed by no mesh object")
	if dropped:
		warns.append(f"{dropped} features dropped by process")
	msg = f"{len(d.features)} features valid; repaired {repaired}, dropped {dropped}"
	return Check("geometry_validity", WARN if warns else PASS, msg + ("; " + "; ".join(warns) if warns else ""), values)


def _sum_keys(obj: Any, words: tuple[str, ...]) -> int:
	"""Sum every numeric value under keys containing one of `words` (stats.json schema is loose)."""
	total = 0
	if isinstance(obj, dict):
		for k, v in obj.items():
			if any(w in str(k).lower() for w in words):
				if isinstance(v, (int, float)) and not isinstance(v, bool):
					total += int(v)
				elif isinstance(v, dict):
					total += sum(int(x) for x in _flat_numbers(v))
				elif isinstance(v, list):
					total += len(v)
			elif isinstance(v, dict):
				total += _sum_keys(v, words)
	return total


def _flat_numbers(obj: Any):
	if isinstance(obj, dict):
		for v in obj.values():
			yield from _flat_numbers(v)
	elif isinstance(obj, (int, float)) and not isinstance(obj, bool):
		yield obj


def _explained_by_source_overlap(d: MapData, bad: list[dict]) -> set[str]:
	"""Ids in [bad] whose extra/missing roof area is no larger than the area their source
	footprint shares with other source footprints."""
	if not bad:
		return set()
	from shapely.geometry import shape
	from shapely.strtree import STRtree
	blds = [f for f in d.features_of("building") if f.get("geometry")]
	geoms = [shape(f["geometry"]) for f in blds]
	tree = STRtree(geoms)
	index = {f["id"]: i for i, f in enumerate(blds)}
	out = set()
	for r in bad:
		i = index.get(r["id"])
		if i is None or r.get("generated_area") is None:
			continue
		shared = sum(geoms[i].intersection(geoms[j]).area for j in tree.query(geoms[i]) if j != i)
		if shared > 0.01 and abs(r["generated_area"] - r["source_area"]) <= shared + 0.01 * r["source_area"]:
			out.add(r["id"])
	return out


def check_footprints(d: MapData) -> Check:
	rows = building_measurements(d)
	if rows is None:
		if d.features_of("building") and not any(True for _ in d.objects("Buildings")):
			return Check("building_footprints", FAIL, "processed buildings exist but no Buildings object was generated")
		return Check("building_footprints", SKIP, "no buildings in the source or the meshes")
	missing = [r["id"] for r in rows if r.get("missing")]
	measured = [r for r in rows if not r.get("missing")]
	bad = [r for r in measured if r["area_error"] > FOOTPRINT_AREA_TOL or r["centroid_shift"] > FOOTPRINT_CENTROID_TOL_M]
	errs = np.array([r["area_error"] for r in measured]) if measured else np.zeros(1)
	shifts = np.array([r["centroid_shift"] for r in measured]) if measured else np.zeros(1)
	values = {
		"buildings": len(rows), "measured": len(measured), "missing": len(missing), "missing_ids": missing[:20],
		"mismatched": len(bad), "max_area_error": _round(errs.max(), 5), "median_area_error": _round(np.median(errs), 5),
		"max_centroid_shift_m": _round(shifts.max()),
		"worst": [{"id": r["id"], "source_area": _round(r["source_area"], 2), "generated_area": _round(r["generated_area"], 2),
			"area_error": _round(r["area_error"], 4), "centroid_shift": _round(r["centroid_shift"])}
			for r in sorted(bad, key=lambda r: -r["area_error"])[:10]],
	}
	# Where source footprints overlap each other (an OSM data issue, reported by process
	# as "overlapping_buildings"), the neighbour's roof lies inside this footprint and the
	# measured outline grows by up to the overlap: a warning about the data, not a failure.
	explained = _explained_by_source_overlap(d, bad)
	values["explained_by_source_overlap"] = sorted(explained)
	bad_real = [r for r in bad if r["id"] not in explained]
	if missing or bad_real:
		return Check("building_footprints", FAIL,
			f"{len(bad)} of {len(measured)} roof outlines differ from the source footprint (> 1 % area or > 0.5 m centroid); "
			f"{len(missing)} buildings have no roof", values)
	if bad:
		return Check("building_footprints", WARN,
			f"{len(bad)} of {len(measured)} roof outlines differ only where source footprints overlap each other "
			f"(OSM data: {', '.join(sorted(explained))}); every other outline = footprint", values)
	return Check("building_footprints", PASS,
		f"{len(measured)} buildings: roof outline = footprint (max area error {errs.max() * 100:.3f} %, "
		f"max centroid shift {shifts.max():.3f} m)", values)


def check_roads(d: MapData) -> Check:
	from shapely.geometry import shape
	from shapely.strtree import STRtree
	import shapely
	include = set(_cfg(d.cfg, "roads.include", []) or [])
	cand = [f for f in d.features_of("road") if f.get("geometry") and (not include or (f.get("props") or {}).get("highway") in include)]
	# tunnels are not generated (no underground geometry): leave them out of both sides
	roads = [f for f in cand if not (f.get("props") or {}).get("tunnel")]
	tunnels = len(cand) - len(roads)
	if not roads:
		return Check("road_connectivity", SKIP, "no roads in the processed features")
	# source graph: every vertex is a node (OSM ways share node positions at junctions)
	parent: dict[tuple, tuple] = {}

	def find(a):
		while parent[a] != a:
			parent[a] = parent[parent[a]]
			a = parent[a]
		return a

	def union(a, b):
		ra, rb = find(a), find(b)
		if ra != rb:
			parent[max(ra, rb)] = min(ra, rb)

	feat_lines: list[tuple[str, Any]] = []
	for f in roads:
		for ln in _iter_lines(shape(f["geometry"])):
			feat_lines.append((f["id"], ln))
			keys = [(round(x * 100), round(y * 100)) for x, y in np.asarray(ln.coords)[:, :2]]
			for k in keys:
				parent.setdefault(k, k)
			for a, b in zip(keys, keys[1:]):
				union(a, b)
	comp_of_line = [find((round(ln.coords[0][0] * 100), round(ln.coords[0][1] * 100))) for _, ln in feat_lines]
	comps = sorted(set(comp_of_line))
	cidx = {c: k for k, c in enumerate(comps)}
	values: dict[str, Any] = {"source_roads": len(roads), "tunnels_skipped": tunnels, "source_components": len(comps)}
	surf = d.surface_union("Roads")
	if surf is None:
		return Check("road_connectivity", FAIL, f"{len(roads)} source roads but no generated Roads surface", values)
	parts = list(getattr(surf, "geoms", [surf]))
	values["generated_components"] = len(parts)
	values["generated_area_m2"] = _round(surf.area, 1)
	ptree = STRtree(parts)
	inner = d.area.buffer(-1.0) if d.area is not None else None
	comp_parts: dict[int, set] = {}
	covered = total = 0
	uncovered_ids: dict[str, int] = {}
	for (fid, ln), c in zip(feat_lines, comp_of_line):
		pts = _sample_line(ln, 2.0)
		if inner is not None:
			pts = [p for p in pts if inner.contains(p)]
		if not pts:
			continue
		arr = shapely.points([(p.x, p.y) for p in pts])
		hit = ptree.query(arr, predicate="intersects")
		got = set(hit[0].tolist())
		total += len(pts)
		covered += len(got)
		if len(got) < len(pts):
			uncovered_ids[fid] = uncovered_ids.get(fid, 0) + len(pts) - len(got)
		comp_parts.setdefault(cidx[c], set()).update(hit[1].tolist())
	split = {k: sorted(v) for k, v in comp_parts.items() if len(v) > 1}
	part_comps: dict[int, set] = {}
	for k, v in comp_parts.items():
		for p in v:
			part_comps.setdefault(p, set()).add(k)
	merged = sum(1 for v in part_comps.values() if len(v) > 1)
	coverage = covered / total if total else 1.0
	values.update({"centreline_samples": total, "coverage": _round(coverage, 4),
		"split_components": len(split), "generated_parts_joining_source_components": merged,
		"uncovered_roads": dict(sorted(uncovered_ids.items(), key=lambda kv: -kv[1])[:15])})
	msg = (f"source: {len(roads)} roads in {len(comps)} connected components; generated surface: "
		f"{len(parts)} pieces; {coverage * 100:.1f} % of centreline samples on the surface")
	warns = []
	if split:
		warns.append(f"{len(split)} source components split into several surface pieces")
	if coverage < 0.98:
		warns.append(f"{len(uncovered_ids)} roads partly without surface")
	if coverage < 0.8:
		return Check("road_connectivity", FAIL, msg + "; " + "; ".join(warns), values)
	return Check("road_connectivity", WARN if warns else PASS, msg + ("; " + "; ".join(warns) if warns else ""), values)


ROAD_BUILDING_TOL_M2 = 0.5      # per building: generated walkable surface allowed inside its footprint
OVERLAP_SURFACES = ("Roads", "Paths", "Sidewalks")


def check_road_building_overlap(d: MapData) -> Check:
	"""Generated Roads/Paths/Sidewalks surface inside the source building footprints.

	Excluded: canopies and raised parts (streets pass under them) and footprints a drawn
	road/path centreline runs through (passages). Overlap inside a real mapped shape
	(osm:width road/path, mapped path/road polygon) is a source conflict: a warning."""
	import shapely
	from shapely.geometry import shape
	from shapely.strtree import STRtree

	from .geometry.ground import CANOPY_BUILDINGS, PASSAGE_MIN_M

	name = "road_building_overlap"
	blds = [f for f in d.features_of("building") if f.get("geometry")]
	surfaces = {o: d.surface_union(o) for o in OVERLAP_SURFACES}
	surfaces = {o: g for o, g in surfaces.items() if g is not None and not g.is_empty}
	if not blds or not surfaces:
		return Check(name, SKIP, "no buildings or no generated road/path surfaces")
	include = set(_cfg(d.cfg, "roads.include", []) or [])
	lines, real = [], []
	for f in d.features_of("road", "path"):
		p = f.get("props") or {}
		if not f.get("geometry") or p.get("tunnel") or (include and p.get("highway") not in include):
			continue
		g = shape(f["geometry"])
		if g.geom_type in ("Polygon", "MultiPolygon") or p.get("area"):
			real.append(g)
			continue
		lines.extend(_iter_lines(g))
		if p.get("width") and not str(p.get("width_source") or "estimated").startswith("estimated"):
			real.append(g.buffer(float(p["width"]) / 2.0 + 0.05, cap_style="flat"))
	real_union = shapely.union_all(real) if real else None
	line_tree = STRtree(lines) if lines else None
	totals = {o: 0.0 for o in surfaces}
	checked, fps, open_below, passages = [], [], [], []
	for f in blds:
		p = f.get("props") or {}
		fp = shape(f["geometry"])
		if not fp.is_valid:
			fp = shapely.make_valid(fp)
		try:
			raised = float(p.get("min_height") or 0.0) > 0.0
		except (TypeError, ValueError):
			raised = False
		if raised or str(p.get("building") or "") in CANOPY_BUILDINGS:
			open_below.append(f["id"])
			continue
		if line_tree is not None and any(lines[int(i)].intersection(fp).length >= PASSAGE_MIN_M
				for i in line_tree.query(fp, predicate="intersects")):
			passages.append(f["id"])
			continue
		checked.append(f)
		fps.append(fp)
	# One overlay per surface, then the (small) pieces are shared out among the footprints.
	fp_tree = STRtree(fps) if fps else None
	per_b: dict[int, dict] = {}
	pieces_b: dict[int, list] = {}
	if fps:
		fp_union = shapely.union_all(fps)
		for o, g in surfaces.items():
			inter = shapely.intersection(g, fp_union)
			for piece in shapely.get_parts(np.asarray([inter])):
				if piece.area <= 0:
					continue
				for k in fp_tree.query(piece, predicate="intersects"):
					k = int(k)
					x = piece.intersection(fps[k])
					if x.area > 0:
						per_b.setdefault(k, {})[o] = per_b.get(k, {}).get(o, 0.0) + x.area
						pieces_b.setdefault(k, []).append(x)
						totals[o] += x.area
	rows = []
	for k in sorted(per_b):
		f, per, inter_all = checked[k], per_b[k], pieces_b[k]
		total = sum(per.values())
		explained = 0.0
		if real_union is not None and inter_all:
			explained = min(total, shapely.union_all(inter_all).intersection(real_union).area)
		rows.append({"id": f["id"], "area_m2": total, "unexplained_m2": total - explained, **{o: v for o, v in per.items()}})
	bad = [r for r in rows if r["unexplained_m2"] > ROAD_BUILDING_TOL_M2]
	conflicts = [r for r in rows if r["unexplained_m2"] <= ROAD_BUILDING_TOL_M2 and r["area_m2"] > ROAD_BUILDING_TOL_M2]
	values = {
		"buildings": len(blds), "tolerance_m2_per_building": ROAD_BUILDING_TOL_M2,
		"overlap_m2": {o: _round(v, 2) for o, v in totals.items()},
		"overlap_total_m2": _round(sum(totals.values()), 2),
		"buildings_touched": sum(1 for r in rows if r["area_m2"] > 0.01),
		"buildings_over_tolerance": len(bad), "source_conflicts": len(conflicts),
		"max_building_m2": _round(max((r["area_m2"] for r in rows), default=0.0), 3),
		"worst": [{k: (_round(v, 2) if isinstance(v, float) else v) for k, v in r.items()}
			for r in sorted(rows, key=lambda r: -r["unexplained_m2"])[:10]],
		"excluded_open_below": open_below[:20], "excluded_passages": passages[:20],
		"source_conflict_ids": [r["id"] for r in conflicts][:20],
	}
	msg = (f"{sum(totals.values()):.2f} m2 of road/path/sidewalk surface inside {values['buildings_touched']} of "
		f"{len(blds)} building footprints (max {values['max_building_m2']:.2f} m2 per building)")
	if bad:
		return Check(name, FAIL, msg + f"; {len(bad)} buildings over {ROAD_BUILDING_TOL_M2} m2: "
			+ ", ".join(r["id"] for r in sorted(bad, key=lambda r: -r["unexplained_m2"])[:5]), values)
	if conflicts:
		return Check(name, WARN, msg + f"; {len(conflicts)} only where a real mapped width/shape meets a footprint "
			"(source conflict, kept as mapped)", values)
	return Check(name, PASS, msg, values)


def check_terrain_alignment(d: MapData) -> Check:
	surf = d.terrain_surface()
	if surf is None:
		return Check("terrain_alignment", SKIP if not d.chunks else FAIL, "no Terrain object to compare against")
	values: dict[str, Any] = {}
	fails, warns = [], []
	for name, (lo, hi) in SURFACE_RANGES.items():
		vs = [o.local_v for _, o in d.objects(name) if len(o.v)]
		if not vs:
			continue
		v = np.concatenate(vs)
		g = surf.height_at(v[:, 0], v[:, 1])
		has = np.isfinite(g)
		dz = v[has, 2] - g[has]
		if not len(dz):
			warns.append(f"{name}: no vertex over the terrain")
			continue
		out_tight = int(np.sum((dz < lo) | (dz > hi)))
		floating = int(np.sum(dz > 0.5))
		buried = int(np.sum(dz < -0.5))
		values[name] = {"vertices": len(v), "off_terrain": int((~has).sum()), "min_dz": _round(dz.min()),
			"max_dz": _round(dz.max()), "p01_dz": _round(np.percentile(dz, 1)), "p99_dz": _round(np.percentile(dz, 99)),
			"outside_range": out_tight, "allowed": [lo, hi], "floating_gt_0_5m": floating, "buried_gt_0_5m": buried}
		if floating or buried:
			fails.append(f"{name}: {floating} vertices > 0.5 m above, {buried} > 0.5 m below the terrain")
		elif out_tight:
			warns.append(f"{name}: {out_tight} of {len(v)} vertices outside {lo:+.2f}..{hi:+.2f} m (range {dz.min():+.3f}..{dz.max():+.3f})")
		if (~has).sum():
			warns.append(f"{name}: {int((~has).sum())} vertices outside the terrain")
	rows = building_measurements(d) or []
	base = [r for r in rows if r.get("wall_bottom") is not None]
	if base:
		gap = np.array([r["wall_bottom"] - r["ground_min"] for r in base])
		floating = [r for r in base if r["wall_bottom"] > r["ground_min"] + 0.01]
		low_roof = [r for r in base if r.get("roof_z") is not None and r["roof_z"] < r["ground_max"] + 1.0]
		values["building_bases"] = {"buildings": len(base), "max_bottom_minus_lowest_ground_m": _round(gap.max()),
			"median_bottom_minus_lowest_ground_m": _round(np.median(gap)), "floating": len(floating),
			"floating_ids": [r["id"] for r in floating[:15]], "roof_below_ground_plus_1m": len(low_roof)}
		if floating:
			fails.append(f"{len(floating)} buildings' wall bottoms are above the ground somewhere along the footprint "
				f"(worst {gap.max():.2f} m)")
		if low_roof:
			warns.append(f"{len(low_roof)} buildings' roofs are < 1 m above the highest ground point")
	trees = [o.local_v for _, o in d.objects("Trees") if len(o.v)]
	if trees:
		v = np.concatenate(trees)
		g = surf.height_at(v[:, 0], v[:, 1])
		dz = v[np.isfinite(g), 2] - g[np.isfinite(g)]
		values["Trees"] = {"vertices": len(v), "min_dz": _round(dz.min()) if len(dz) else None}
		if len(dz) and dz.min() > 0.05:
			warns.append(f"Trees: lowest vertex {dz.min():.2f} m above the ground (floating trees?)")
	if fails:
		return Check("terrain_alignment", FAIL, "; ".join(fails + warns), values)
	if warns:
		return Check("terrain_alignment", WARN, "; ".join(warns), values)
	parts = [f"{k} {v['min_dz']:+.3f}..{v['max_dz']:+.3f} m" for k, v in values.items() if k in SURFACE_RANGES]
	if base:
		parts.append(f"{len(base)} building bases below ground")
	return Check("terrain_alignment", PASS, "surfaces on the terrain: " + ", ".join(parts), values)


def check_mesh_validity(d: MapData) -> Check:
	if not d.chunks:
		return Check("mesh_validity", SKIP, "no meshes/manifest.json chunks")
	fails, warns = [], []
	totals = {"objects": 0, "vertices": 0, "triangles": 0, "degenerate": 0, "unused_vertices": 0}
	per: dict[str, dict] = {}
	for ch in d.chunks:
		listed = set(ch.objects)
		in_npz = {k.split("/", 1)[0] for k in ch.npz_keys}
		extra = sorted(in_npz - listed)
		if extra:
			warns.append(f"{ch.stem}: npz objects not in the manifest: {extra}")
		for name, o in ch.objects.items():
			where = f"{ch.stem}/{name}"
			totals["objects"] += 1
			if o.kind not in RENDER_OBJECTS and o.kind not in COLLISION_OBJECTS:
				warns.append(f"{where}: unknown object kind {o.kind!r}")
			if not o.ok:
				fails.append(f"{where}: missing or malformed v/f arrays")
				continue
			nv, nf = len(o.v), len(o.f)
			totals["vertices"] += nv
			totals["triangles"] += nf
			if int(o.entry.get("vertices", nv)) != nv or int(o.entry.get("triangles", nf)) != nf:
				fails.append(f"{where}: manifest says {o.entry.get('vertices')} v / {o.entry.get('triangles')} t, npz has {nv} / {nf}")
			if not np.all(np.isfinite(o.v)):
				fails.append(f"{where}: {int((~np.isfinite(o.v)).any(axis=1).sum())} NaN/inf vertices")
				continue
			f = np.asarray(o.f, dtype=np.int64)
			if nf and (f.min() < 0 or f.max() >= nv):
				fails.append(f"{where}: face indices out of range 0..{nv - 1} ({f.min()}..{f.max()})")
				continue
			deg = 0
			if nf:
				t = np.asarray(o.v, dtype=np.float64)[f]
				area = 0.5 * np.linalg.norm(np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]), axis=1)
				deg = int(np.sum(area < 1e-6))
			unused = nv - len(np.unique(f)) if nf else nv
			totals["degenerate"] += deg
			totals["unused_vertices"] += unused
			r = per.setdefault(o.kind, {"objects": 0, "vertices": 0, "triangles": 0, "degenerate": 0, "unused_vertices": 0})
			r["objects"] += 1
			r["vertices"] += nv
			r["triangles"] += nf
			r["degenerate"] += deg
			r["unused_vertices"] += unused
			if not o.collision:
				if o.uv is None or o.uv.shape != (nv, 2):
					fails.append(f"{where}: render object without uv (N,2)")
				elif not np.all(np.isfinite(o.uv)):
					fails.append(f"{where}: NaN/inf uvs")
				if not o.materials:
					fails.append(f"{where}: render object without materials")
				if o.m is not None:
					if o.m.shape != (nf,):
						fails.append(f"{where}: m has shape {o.m.shape}, expected ({nf},)")
					elif nf and (o.m.min() < 0 or o.m.max() >= len(o.materials)):
						fails.append(f"{where}: material index out of range ({o.m.min()}..{o.m.max()} for {len(o.materials)} materials)")
				elif len(o.materials) > 1:
					fails.append(f"{where}: {len(o.materials)} materials but no per-face m")
		# collision twins
		kinds_here = {o.kind for o in ch.objects.values()}
		for render, (coll, required) in COLLISION_TWINS.items():
			has_render = any(o.kind == render and o.ok and len(o.f) for o in ch.objects.values())
			if has_render and coll not in kinds_here:
				(fails if required else warns).append(f"{ch.stem}: {render} without {coll}")
	# Far LOD: every building drawn in detail should also be in some BuildingsLod object.
	lod_ids = {i for ch in d.chunks for o in ch.objects.values() if o.kind == "BuildingsLod"
		for i in (o.entry.get("feature_ids") or [])}
	if any(o.kind == "BuildingsLod" for ch in d.chunks for o in ch.objects.values()):
		near_ids = {i for ch in d.chunks for o in ch.objects.values() if o.kind == "Buildings"
			for i in (o.entry.get("feature_ids") or [])}
		missing_lod = sorted(near_ids - lod_ids)
		totals["buildings_without_lod"] = len(missing_lod)
		if missing_lod:
			warns.append(f"{len(missing_lod)} buildings have no far LOD (e.g. {', '.join(missing_lod[:5])})")
	if totals["degenerate"]:
		warns.append(f"{totals['degenerate']} degenerate triangles (area < 1e-6 m2): "
			+ ", ".join(f"{k} {v['degenerate']}" for k, v in sorted(per.items()) if v["degenerate"]))
	if totals["unused_vertices"]:
		warns.append(f"{totals['unused_vertices']} unused vertices")
	values = {"totals": totals, "per_object": per, "problems": (fails + warns)[:40]}
	if fails:
		return Check("mesh_validity", FAIL, "; ".join(fails[:10]) + (f" (+{len(fails) - 10} more)" if len(fails) > 10 else ""), values)
	msg = f"{totals['objects']} objects, {totals['triangles']} triangles: finite, indices in range, uvs present, collision per chunk"
	return Check("mesh_validity", WARN if warns else PASS, msg + ("; " + "; ".join(warns[:6]) if warns else ""), values)


def check_materials(d: MapData) -> Check:
	if not d.chunks:
		return Check("materials", SKIP, "no meshes")
	used: dict[str, int] = {}
	for ch in d.chunks:
		for o in ch.objects.values():
			if o.collision:
				continue
			nf = len(o.f) if o.ok else 0
			if o.m is not None and o.ok and o.m.shape == (nf,):
				counts = np.bincount(np.asarray(o.m, dtype=np.int64), minlength=len(o.materials)) if nf else []
				for k, mname in enumerate(o.materials):
					used[mname] = used.get(mname, 0) + int(counts[k] if k < len(counts) else 0)
			else:
				for mname in o.materials:
					used[mname] = used.get(mname, 0) + (nf if mname == o.materials[0] else 0)
	unknown = sorted(m for m in used if m not in common.MATERIALS)
	no_tres = sorted(m for m in used if not (d.project_root / "assets" / "materials" / f"{m}.tres").is_file())
	values = {"triangles_per_material": dict(sorted(used.items())), "not_in_common_MATERIALS": unknown, "missing_tres": no_tres}
	if unknown or no_tres:
		return Check("materials", FAIL, f"unknown materials {unknown}; missing assets/materials/*.tres for {no_tres}", values)
	return Check("materials", PASS, f"{len(used)} materials, all in common.MATERIALS with a .tres", values)


def glb_path(d: MapData, ch: ChunkData) -> Path:
	return d.out_dir / "chunks" / f"{ch.stem}.glb"


def check_glb(d: MapData) -> Check:
	if not d.chunks:
		return Check("glb_integrity", SKIP, "no manifest chunks")
	fails, warns = [], []
	glbs = 0
	vert_split = vert_exact = meshes_checked = 0
	content: dict[str, str] = {}
	for ch in d.chunks:
		p = glb_path(d, ch)
		if not p.is_file():
			fails.append(f"{p.name} missing")
			continue
		glbs += 1
		gltf, binc, errs = read_glb(p)
		if errs:
			fails.append(f"{p.name}: " + "; ".join(errs))
		if gltf is None:
			continue
		if binc is not None:
			content[f"chunks/{p.name}"] = hashlib.sha256(binc).hexdigest()
		nodes = glb_mesh_nodes(gltf)
		by_name = {n["name"]: n for n in nodes}
		expected = {}
		for name, o in ch.objects.items():
			expected[name + COLLISION_HINT if o.collision else name] = o
		missing = sorted(set(expected) - set(by_name))
		extra = sorted(set(by_name) - set(expected))
		if missing:
			fails.append(f"{p.name}: nodes missing {missing}")
		if extra:
			warns.append(f"{p.name}: unexpected nodes {extra}")
		meshes = gltf.get("meshes") or []
		accessors = gltf.get("accessors") or []
		mats = gltf.get("materials") or []
		for nname, o in sorted(expected.items()):
			n = by_name.get(nname)
			if n is None or not o.ok:
				continue
			if o.collision and not nname.endswith(COLLISION_HINT):
				fails.append(f"{p.name}: collision node {nname} lacks {COLLISION_HINT}")
			mesh = meshes[n["mesh"]] if n["mesh"] < len(meshes) else None
			if mesh is None:
				fails.append(f"{p.name}/{nname}: mesh index out of range")
				continue
			if mesh.get("name") not in (None, o.name):
				warns.append(f"{p.name}/{nname}: mesh named {mesh.get('name')!r}")
			tris = verts = 0
			mn = np.full(3, np.inf)
			mx = np.full(3, -np.inf)
			mnames = set()
			for prim in mesh.get("primitives") or []:
				mode = prim.get("mode", 4)
				if mode != 4:
					fails.append(f"{p.name}/{nname}: primitive mode {mode}, expected triangles")
					continue
				pa = accessors[prim["attributes"]["POSITION"]]
				verts += int(pa["count"])
				if "min" in pa and "max" in pa:
					mn = np.minimum(mn, pa["min"])
					mx = np.maximum(mx, pa["max"])
				else:
					fails.append(f"{p.name}/{nname}: POSITION accessor without min/max")
				if "indices" in prim:
					tris += int(accessors[prim["indices"]]["count"]) // 3
				else:
					tris += int(pa["count"]) // 3
				if "material" in prim and prim["material"] < len(mats):
					mnames.add(mats[prim["material"]].get("name", "?"))
			if tris != len(o.f):
				fails.append(f"{p.name}/{nname}: {tris} triangles in the GLB, manifest {len(o.f)}")
			# exporters may split vertices (per material / normal / uv seams) or drop unused ones,
			# but can never have fewer than the vertices the faces use
			used = len(np.unique(o.f)) if len(o.f) else 0
			if verts < used:
				warns.append(f"{p.name}/{nname}: {verts} vertices in the GLB < {used} used in the npz")
			elif verts > len(o.v):
				vert_split += verts - len(o.v)
			else:
				vert_exact += int(verts == len(o.v))
			meshes_checked += 1
			if not o.collision:
				exp_m = set(o.materials) if o.m is None else {o.materials[k] for k in np.unique(o.m)} if len(o.f) else set()
				if mnames != exp_m:
					fails.append(f"{p.name}/{nname}: materials {sorted(mnames)}, expected {sorted(exp_m)}")
			if np.all(np.isfinite(mn)) and len(o.v):
				bmn, bmx = glb_godot_to_blender_bounds(mn, mx, n["matrix"])
				v = np.asarray(o.v, dtype=np.float64)
				dev = max(np.abs(bmn - v.min(axis=0)).max(), np.abs(bmx - v.max(axis=0)).max())
				if dev > 0.01:
					fails.append(f"{p.name}/{nname}: POSITION bounds differ from the chunk npz by {dev:.3f} m "
						f"(axis or offset error?)")
	values = {"glbs": glbs, "chunks": len(d.chunks), "meshes_checked": meshes_checked,
		"meshes_with_exact_vertex_count": vert_exact, "extra_vertices_from_split": vert_split, "bin_sha256": content}
	if fails:
		return Check("glb_integrity", FAIL, "; ".join(fails[:8]) + (f" (+{len(fails) - 8} more)" if len(fails) > 8 else ""), values)
	msg = f"{glbs} GLBs parse; nodes, -colonly hints, triangle counts, materials and bounds match the manifest"
	return Check("glb_integrity", WARN if warns else PASS, msg + ("; " + "; ".join(warns[:5]) if warns else ""), values)


def _res_to_path(d: MapData, res: str) -> Path:
	rel = res[len("res://"):]
	prefix = f"generated_maps/{d.map_id}/"
	if rel.startswith(prefix):
		return d.out_dir / rel[len(prefix):]
	return d.project_root / rel


def check_output(d: MapData) -> Check:
	if not d.out_dir.is_dir():
		return Check("output_consistency", SKIP if d.manifest is None else FAIL, f"{d.out_dir} does not exist")
	fails, warns = [], []
	values: dict[str, Any] = {}
	mj = d.map_json
	if mj is None:
		fails.append("map.json missing")
	else:
		files = mj.get("files") or {}
		values["hashed_files"] = len(files)
		bad, gone = [], []
		for rel, sha in sorted(files.items()):
			p = d.out_dir / rel
			if not p.is_file():
				gone.append(rel)
			elif common.file_sha256(p) != sha:
				bad.append(rel)
		if gone:
			fails.append(f"map.json lists missing files {gone[:6]}")
		if bad:
			fails.append(f"hash mismatch for {bad[:6]}")
		on_disk = sorted(p.relative_to(d.out_dir).as_posix() for p in (d.out_dir / "chunks").glob("*.glb")) \
			if (d.out_dir / "chunks").is_dir() else []
		unlisted = [r for r in on_disk if r not in files]
		if unlisted:
			warns.append(f"GLBs not in map.json: {unlisted[:6]}")
		if d.manifest is not None:
			if int((mj.get("counts") or {}).get("chunks", len(d.chunks))) != len(d.chunks):
				fails.append(f"map.json counts.chunks {mj['counts']['chunks']} != manifest {len(d.chunks)}")
	stems = {ch.stem for ch in d.chunks}
	glbs = {p.stem for p in (d.out_dir / "chunks").glob("*.glb")} if (d.out_dir / "chunks").is_dir() else set()
	if stems - glbs:
		fails.append(f"chunks without GLB: {sorted(stems - glbs)[:6]}")
	if glbs - stems:
		warns.append(f"GLBs without a manifest chunk: {sorted(glbs - stems)[:6]}")
	tscn = d.out_dir / "map.tscn"
	if not tscn.is_file():
		fails.append("map.tscn missing")
	else:
		text = tscn.read_text(encoding="utf-8", errors="replace")
		refs = re.findall(r'\[ext_resource[^\]]*path="([^"]+)"', text)
		missing = [r for r in refs if r.startswith("res://") and not _res_to_path(d, r).exists()]
		values["tscn_ext_resources"] = len(refs)
		if missing:
			fails.append(f"map.tscn references missing files {missing[:6]}")
		names = set(re.findall(r'\[node name="([^"]+)"', text))
		no_node = sorted(stems - names)
		if no_node:
			fails.append(f"map.tscn has no node for {no_node[:6]}")
		spawns = [n for n in names if re.fullmatch(r"Spawn\d+", n)]
		values["tscn_spawn_nodes"] = len(spawns)
		nsp = len((d.manifest or {}).get("spawn_points") or [])
		if d.manifest is not None and len(spawns) != nsp:
			fails.append(f"map.tscn has {len(spawns)} Spawn nodes, manifest {nsp} spawn points")
		if not re.search(r'\[node name="GeneratedMap" type="Node3D"\]', text):
			warns.append("map.tscn root is not GeneratedMap (Node3D)")
	if not (d.out_dir / "features.json").is_file():
		warns.append("features.json missing from the output")
	values["problems"] = fails + warns
	if fails:
		return Check("output_consistency", FAIL, "; ".join(fails), values)
	msg = f"map.json hashes match ({values.get('hashed_files', 0)} files), every chunk has a GLB, map.tscn references resolve"
	return Check("output_consistency", WARN if warns else PASS, msg + ("; " + "; ".join(warns) if warns else ""), values)


def check_spawns(d: MapData) -> Check:
	if d.manifest is None:
		return Check("spawn_points", SKIP, "no manifest")
	sp = (d.manifest or {}).get("spawn_points") or []
	values: dict[str, Any] = {"count": len(sp)}
	if len(sp) < 4:
		return Check("spawn_points", FAIL, f"{len(sp)} spawn points, need >= 4", values)
	import shapely
	walk = [u for u in (d.surface_union(n) for n in ("Roads", "Sidewalks", "Paths")) if u is not None]
	surf = d.terrain_surface()
	arr = np.asarray([s[:3] for s in sp], dtype=np.float64)
	problems = []
	if walk:
		w = shapely.union_all(walk).buffer(0.05)
		on = shapely.contains_xy(w, arr[:, 0], arr[:, 1])
		values["on_road_or_sidewalk"] = int(on.sum())
		if not on.all():
			problems.append(f"{int((~on).sum())} spawn points not on a road/sidewalk/path")
	if surf is not None:
		g = surf.height_at(arr[:, 0], arr[:, 1])
		dz = arr[:, 2] - g
		values["height_above_terrain"] = dz
		if np.any(~np.isfinite(g)):
			return Check("spawn_points", FAIL, f"{int((~np.isfinite(g)).sum())} spawn points outside the terrain", values)
		if np.any(dz < -0.05) or np.any(dz > 2.0):
			problems.append(f"spawn heights {dz.min():+.2f}..{dz.max():+.2f} m relative to the terrain")
	if problems:
		return Check("spawn_points", WARN, "; ".join(problems), values)
	return Check("spawn_points", PASS, f"{len(sp)} spawn points on walkable surfaces", values)


# --------------------------------------------------------------------------- determinism


def _content_sha(path: Path) -> str:
	"""sha256; for JSON, of the canonical document without generated_at (a timestamp)."""
	if path.suffix == ".json":
		try:
			doc = common.read_json(path)
			if isinstance(doc, dict):
				doc = {k: v for k, v in doc.items() if k != "generated_at"}
			return hashlib.sha256(json.dumps(doc, sort_keys=True, ensure_ascii=False).encode("utf-8")).hexdigest()
		except Exception:  # noqa: BLE001
			pass
	return common.file_sha256(path)


def stage_hashes(d: MapData) -> dict:
	out: dict[str, dict] = {"files": {}, "content": {}}
	for base, label in ((d.processed_dir, "processed"), (d.meshes_dir, "meshes")):
		if not base.is_dir():
			continue
		for p in sorted(base.rglob("*")):
			if p.is_file() and not p.name.endswith(".tmp"):
				rel = f"{label}/{p.relative_to(base).as_posix()}"
				out["files"][rel] = common.file_sha256(p)
				out["content"][rel] = _content_sha(p)
	return out


def inputs_fingerprint(d: MapData) -> str:
	src = json.dumps((d.features_doc or {}).get("source"), sort_keys=True, default=str)
	cfgsha = getattr(d.cfg, "config_sha256", "") if d.cfg is not None else ""
	return hashlib.sha256(f"{cfgsha}\n{src}".encode("utf-8")).hexdigest()


def check_determinism(d: MapData, history: Path | None, glb_content: dict) -> Check:
	cur = stage_hashes(d)
	cur["glb_bin"] = dict(sorted(glb_content.items()))
	cur["inputs"] = inputs_fingerprint(d)
	values: dict[str, Any] = {"hashes": cur}
	prev = None
	if history is not None and history.is_file():
		try:
			prev = common.read_json(history)
		except Exception:  # noqa: BLE001
			prev = None
	if prev is None:
		old = d.out_dir / "report.json"
		if old.is_file():
			try:
				prev = (common.read_json(old).get("determinism") or {}).get("hashes")
			except Exception:  # noqa: BLE001
				prev = None
	if not cur["files"]:
		return Check("determinism", SKIP, "no processed/ or meshes/ files", values)
	if not prev:
		return Check("determinism", PASS, f"recorded {len(cur['files'])} file hashes (no previous run to compare)", values)
	changed = sorted(k for k in set(cur["content"]) | set(prev.get("content", {}))
		if cur["content"].get(k) != prev.get("content", {}).get(k))
	raw_changed = sorted(k for k in set(cur["files"]) | set(prev.get("files", {}))
		if cur["files"].get(k) != prev.get("files", {}).get(k))
	glb_changed = []
	if cur["glb_bin"] and prev.get("glb_bin"):        # only when both runs could read the GLBs
		glb_changed = sorted(k for k in set(cur["glb_bin"]) | set(prev["glb_bin"])
			if cur["glb_bin"].get(k) != prev["glb_bin"].get(k))
	same_inputs = prev.get("inputs") == cur["inputs"]
	values.update({"same_inputs": same_inputs, "changed": changed, "changed_bytes_only_timestamps":
		sorted(set(raw_changed) - set(changed)), "glb_mesh_content_changed": glb_changed})
	if not changed and not glb_changed:
		note = "" if not raw_changed else f" ({len(raw_changed)} files differ only in generated_at)"
		return Check("determinism", PASS, f"{len(cur['files'])} stage files identical to the previous run{note}", values)
	if same_inputs:
		return Check("determinism", WARN, "same config and source data but different outputs than the previous "
			f"validate run (generator code changed, or non-deterministic): {(changed + glb_changed)[:8]}", values)
	return Check("determinism", PASS, f"inputs changed since the last run; {len(changed)} stage files differ (recorded)", values)


# --------------------------------------------------------------------------- Godot probe


def run_probe(d: MapData, godot: bool) -> dict:
	scene = d.project_root / PROBE_SCENE
	if not godot:
		return {"status": SKIP, "reason": "--no-godot"}
	if not scene.is_file():
		return {"status": SKIP, "reason": f"{PROBE_SCENE} does not exist yet"}
	if not GODOT_BIN.is_file():
		return {"status": SKIP, "reason": f"Godot binary not found at {GODOT_BIN}"}
	cmd = [str(GODOT_BIN), "--headless", "--path", str(d.project_root), "res://" + PROBE_SCENE, "--", f"--map={d.map_id}"]
	started = time.monotonic()
	try:
		proc = subprocess.run(cmd, capture_output=True, text=True, timeout=PROBE_TIMEOUT_S)
	except subprocess.TimeoutExpired:
		return {"status": FAIL, "reason": f"timed out after {PROBE_TIMEOUT_S} s", "command": cmd}
	return parse_probe_output(proc.stdout + "\n" + proc.stderr, proc.returncode, cmd, time.monotonic() - started)


def parse_probe_output(text: str, returncode: int, cmd: list | None = None, seconds: float = 0.0) -> dict:
	results: dict[str, Any] = {}
	reported: list[str] = []
	for line in text.splitlines():
		pm = re.search(r"\[MapProbe\]\s+problem:\s*(.*)$", line.strip())
		if pm:
			reported.append(pm.group(1))
			continue
		m = re.search(r"\[MapProbe\]\s+([A-Za-z0-9_.]+)=(.*)$", line.strip())
		if m:
			raw = m.group(2).strip()
			try:
				val: Any = int(raw)
			except ValueError:
				try:
					val = float(raw)
				except ValueError:
					val = raw
			results[m.group(1)] = val
	bad = []
	if returncode != 0:
		bad.append(f"exit code {returncode}")
	if str(results.get("result", "")).lower() == "fail" or str(results.get("ok", "")).lower() == "false":
		bad.append("result=fail")
	for k, v in results.items():
		if isinstance(v, (int, float)) and v > 0 and (k.endswith("_failed") or k in ("errors", "failed")
				or "unresolved" in k or "non_retro" in k or k == "chunks_without_collision"):
			bad.append(f"{k}={v}")
	if not results:
		bad.append("no [MapProbe] lines in the output")
	err_lines = [ln for ln in text.splitlines() if "ERROR" in ln or "SCRIPT ERROR" in ln][:20]
	return {"status": FAIL if bad else PASS, "results": results, "problems": bad + reported[:20], "exit_code": returncode,
		"seconds": round(seconds, 1), "command": cmd, "error_lines": err_lines}


def check_probe(probe: dict) -> Check:
	st = probe.get("status", SKIP)
	if st == SKIP:
		return Check("godot_probe", SKIP, "skipped: " + probe.get("reason", ""), probe)
	r = probe.get("results") or {}
	if st == FAIL:
		return Check("godot_probe", FAIL, "Godot probe failed: " + "; ".join(probe.get("problems") or [probe.get("reason", "")]), probe)
	keys = ("chunks", "collision_bodies", "grid_hit_ratio", "spawn_hits")
	return Check("godot_probe", PASS, "map.tscn loads in Godot: " + ", ".join(f"{k}={r[k]}" for k in keys if k in r), probe)


# --------------------------------------------------------------------------- run


CHECKS: list[tuple[str, Callable[[MapData], Check]]] = [
	("crs", check_crs),
	("geographic_bounds", check_bounds),
	("unit_scale", check_unit_scale),
	("network_range", check_network_range),
	("geometry_validity", check_geometry),
	("building_footprints", check_footprints),
	("road_connectivity", check_roads),
	("road_building_overlap", check_road_building_overlap),
	("terrain_alignment", check_terrain_alignment),
	("mesh_validity", check_mesh_validity),
	("materials", check_materials),
	("glb_integrity", check_glb),
	("output_consistency", check_output),
	("spawn_points", check_spawns),
]


def _guarded(name: str, fn: Callable[[], Check]) -> Check:
	started = time.monotonic()
	try:
		c = fn()
	except Exception as e:  # noqa: BLE001
		log.debug("check %s crashed:\n%s", name, traceback.format_exc())
		c = Check(name, FAIL, f"check crashed: {type(e).__name__}: {e}",
			{"traceback": traceback.format_exc().splitlines()[-6:]})
	c.values.setdefault("seconds", round(time.monotonic() - started, 2))
	return c


def validate_map(d: MapData, *, godot: bool = True, history: Path | None = None,
		previews: bool = True, write: bool = True) -> tuple[bool, dict]:
	"""Run every check on loaded data; write report + previews into d.out_dir. Returns (ok, report)."""
	from . import report as report_mod
	checks: list[Check] = [_guarded("inputs", lambda: check_inputs(d))]
	for name, fn in CHECKS:
		checks.append(_guarded(name, lambda fn=fn: fn(d)))
	glb = next((c for c in checks if c.name == "glb_integrity"), None)
	glb_content = (glb.values.get("bin_sha256") if glb else None) or {}
	checks.append(_guarded("determinism", lambda: check_determinism(d, history, glb_content)))
	probe = {"status": SKIP, "reason": "not run"}
	if d.out_dir.is_dir():
		try:
			probe = run_probe(d, godot)
		except Exception as e:  # noqa: BLE001
			probe = {"status": FAIL, "reason": f"{type(e).__name__}: {e}"}
	else:
		probe = {"status": SKIP, "reason": "no output directory"}
	checks.append(check_probe(probe))
	preview_files: dict[str, str] = {}
	if previews and write and d.out_dir.is_dir():
		def do_previews() -> Check:
			from . import preview
			files = preview.write_previews(d, d.out_dir)
			preview_files.update({k: Path(v).name for k, v in files.items()})
			return Check("previews", PASS, "wrote " + ", ".join(sorted(preview_files.values())), {"files": preview_files})
		pc = _guarded("previews", do_previews)
		if pc.status == FAIL:
			pc.status = WARN          # a broken preview never fails the map
		checks.append(pc)
	ok = not any(c.status == FAIL for c in checks)
	rep = report_mod.build_report(d, checks, probe, ok)
	if write and d.out_dir.is_dir():
		report_mod.write_report(rep, d.out_dir)
	if write and history is not None:
		det = next(c for c in checks if c.name == "determinism")
		if det.values.get("hashes", {}).get("files"):
			common.write_json(history, _jsonable(det.values["hashes"]))
	report_mod.log_summary(rep)
	return ok, rep


def run(cfg, godot: bool = True, *, processed_dir: Path | None = None, meshes_dir: Path | None = None,
		out_dir: Path | None = None, project_root: Path | None = None, history: Path | None = None) -> bool:
	"""CLI entry: validate work/<map>/ and generated_maps/<map>/; False if any check failed."""
	work = common.map_work_dir(cfg.map_id)
	d = MapData(
		cfg.map_id,
		processed_dir or work / "processed",
		meshes_dir or work / "meshes",
		out_dir or common.map_output_dir(cfg.map_id),
		cfg=cfg,
		project_root=project_root,
	)
	if history is None:
		history = work / "validate" / "hashes.json"
	ok, _ = validate_map(d, godot=godot, history=history)
	return ok
