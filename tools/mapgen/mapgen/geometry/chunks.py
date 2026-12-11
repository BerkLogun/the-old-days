"""Split / merge MeshParts into the chunk grid and write the Stage 3 files.

Chunk (i, j) covers east in [i*S, (i+1)*S), north in [j*S, (j+1)*S) (DESIGN.md
"Chunks"). Parts with a chunk_key go whole into that chunk; the others are
assigned per triangle, and triangles that cross a chunk border are clipped
exactly on it (Sutherland-Hodgman on x = i*S / y = j*S, attributes interpolated
linearly, so both sides share the same border vertices).

Per chunk and object the parts are concatenated, materials deduplicated (sorted
by name), vertices welded on a WELD_M grid (position + uv), degenerate faces
dropped, and vertices made chunk-local (float32). Files:
	chunk_i_j.npz: NAME/v float32 (N,3), NAME/f int32 (M,3), render objects also
		NAME/uv float32 (N,2), NAME/m int16 (M,)
written as a zip with fixed timestamps so the bytes are deterministic.
"""

from __future__ import annotations

import io
import math
import zipfile
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

from ..common import log
from ..meshdata import COLLISION_OBJECTS, RENDER_OBJECTS, MeshPart

WELD_M = 1e-4          # vertices closer than 0.1 mm (and with the same uv) are merged
MIN_FACE_AREA_M2 = 1e-6  # faces smaller than 1 mm2 after welding are dropped
_EPS = 1e-7
_OBJECT_ORDER = {n: k for k, n in enumerate(RENDER_OBJECTS + COLLISION_OBJECTS)}


@dataclass
class _Bucket:
	verts: list = field(default_factory=list)
	faces: list = field(default_factory=list)
	uvs: list = field(default_factory=list)
	mats: list = field(default_factory=list)      # per face material NAME arrays
	feature_ids: set = field(default_factory=set)
	count: int = 0


def chunk_of(x: float, y: float, size: float) -> tuple[int, int]:
	return (int(math.floor(x / size)), int(math.floor(y / size)))


def _face_material_names(part: MeshPart) -> np.ndarray:
	mats = np.asarray(part.materials if part.materials else [""], dtype=object)
	if part.face_materials is None:
		return np.full(len(part.faces), mats[0], dtype=object)
	return mats[np.asarray(part.face_materials, dtype=np.int64)]


def _clip_poly(poly: np.ndarray, axis: int, value: float, keep_greater: bool) -> np.ndarray:
	"""Sutherland-Hodgman against one axis-aligned line; poly (n, k) rows = attrs."""
	if len(poly) == 0:
		return poly
	d = poly[:, axis] - value
	if not keep_greater:
		d = -d
	out = []
	n = len(poly)
	for a in range(n):
		b = (a + 1) % n
		pa, pb, da, db = poly[a], poly[b], d[a], d[b]
		if da >= 0:
			out.append(pa)
		if (da >= 0) != (db >= 0):
			t = da / (da - db)
			p = pa + t * (pb - pa)
			p[axis] = value  # exact on the border
			out.append(p)
	return np.asarray(out) if out else np.zeros((0, poly.shape[1]))


def _clip_triangle(attrs: np.ndarray, size: float):
	"""Yield ((i, j), polygon attrs) for every chunk the triangle overlaps."""
	i0 = math.floor(attrs[:, 0].min() / size)
	i1 = math.floor(attrs[:, 0].max() / size)
	j0 = math.floor(attrs[:, 1].min() / size)
	j1 = math.floor(attrs[:, 1].max() / size)
	for j in range(j0, j1 + 1):
		for i in range(i0, i1 + 1):
			p = attrs
			p = _clip_poly(p, 0, i * size, True)
			p = _clip_poly(p, 0, (i + 1) * size, False)
			p = _clip_poly(p, 1, j * size, True)
			p = _clip_poly(p, 1, (j + 1) * size, False)
			if len(p) >= 3:
				yield (i, j), p


def assign_parts(parts: list[MeshPart], size: float) -> dict:
	"""{(i, j): {object_name: _Bucket}} with world-space vertices."""
	chunks: dict = {}
	clipped_tris = 0

	def bucket(key, name) -> _Bucket:
		return chunks.setdefault(key, {}).setdefault(name, _Bucket())

	def add(key, part, v, f, uv, mats):
		b = bucket(key, part.object_name)
		b.faces.append(np.asarray(f, dtype=np.int64) + b.count)
		b.verts.append(np.asarray(v, dtype=np.float64))
		if not part.is_collision:
			b.uvs.append(np.asarray(uv, dtype=np.float64))
			b.mats.append(mats)
		b.count += len(v)
		b.feature_ids.update(part.feature_ids)

	for part in parts:
		v = np.asarray(part.vertices, dtype=np.float64)
		f = np.asarray(part.faces, dtype=np.int64)
		if len(f) == 0:
			continue
		uv = None if part.is_collision else (np.asarray(part.uvs, dtype=np.float64) if part.uvs is not None
			else v[:, :2].copy())
		mats = None if part.is_collision else _face_material_names(part)
		if part.chunk_key is not None:
			add(tuple(int(k) for k in part.chunk_key), part, v, f, uv, mats)
			continue
		tv = v[f]
		mn = tv.min(axis=1)
		mx = tv.max(axis=1)
		i_lo = np.floor((mn[:, 0] + _EPS) / size)
		i_hi = np.floor((mx[:, 0] - _EPS) / size)
		j_lo = np.floor((mn[:, 1] + _EPS) / size)
		j_hi = np.floor((mx[:, 1] - _EPS) / size)
		single = (i_hi <= i_lo) & (j_hi <= j_lo)
		cen = tv.mean(axis=1)
		ci = np.floor(cen[:, 0] / size).astype(np.int64)
		cj = np.floor(cen[:, 1] / size).astype(np.int64)
		sidx = np.nonzero(single)[0]
		if len(sidx):
			keys = np.stack([ci[sidx], cj[sidx]], axis=1)
			ukeys, inv = np.unique(keys, axis=0, return_inverse=True)
			inv = inv.reshape(-1)
			for k, (i, j) in enumerate(ukeys.tolist()):
				fi = sidx[inv == k]
				sub = f[fi]
				used, remap = np.unique(sub.reshape(-1), return_inverse=True)
				add((i, j), part, v[used], remap.reshape(-1, 3), None if uv is None else uv[used],
					None if mats is None else mats[fi])
		# Triangles across a chunk border: clip.
		xidx = np.nonzero(~single)[0]
		clipped_tris += len(xidx)
		for t in xidx:
			ids = f[t]
			attrs = v[ids] if uv is None else np.concatenate([v[ids], uv[ids]], axis=1)
			for key, poly in _clip_triangle(attrs, size):
				n = len(poly)
				fan = np.column_stack([np.zeros(n - 2, np.int64), np.arange(1, n - 1), np.arange(2, n)])
				add(key, part, poly[:, :3], fan, None if uv is None else poly[:, 3:5],
					None if mats is None else np.full(n - 2, mats[t], dtype=object))
	if clipped_tris:
		log.info("chunks: clipped %d triangles on chunk borders", clipped_tris)
	return chunks


def merge_bucket(b: _Bucket, collision: bool, origin_xy: tuple[float, float]):
	"""-> dict(v, f, uv, m, materials, bounds) or None when empty."""
	v = np.concatenate(b.verts)
	f = np.concatenate(b.faces)
	q = np.round(v / WELD_M).astype(np.int64)
	if not collision:
		uv = np.concatenate(b.uvs)
		q = np.concatenate([q, np.round(uv / WELD_M).astype(np.int64)], axis=1)
	ukeys, first, inv = np.unique(q, axis=0, return_index=True, return_inverse=True)
	inv = inv.reshape(-1)
	f = inv[f]
	ok = (f[:, 0] != f[:, 1]) & (f[:, 1] != f[:, 2]) & (f[:, 0] != f[:, 2])
	# Drop sub-mm slivers left by clipping/welding (trimesh colliders can snag on them).
	wq = ukeys[:, :3].astype(np.float64) * WELD_M
	t = wq[f]
	area = 0.5 * np.linalg.norm(np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]), axis=1)
	ok &= area >= MIN_FACE_AREA_M2
	f = f[ok]
	if len(f) == 0:
		return None
	# Drop vertices no longer referenced (keep the sorted, deterministic order).
	used, f2 = np.unique(f.reshape(-1), return_inverse=True)
	f = f2.reshape(-1, 3)
	wv = ukeys[used, :3].astype(np.float64) * WELD_M
	out = {"world_min": wv.min(axis=0), "world_max": wv.max(axis=0)}
	local = wv - np.array([origin_xy[0], origin_xy[1], 0.0])
	out["v"] = local.astype(np.float32)
	out["f"] = f.astype(np.int32)
	if not collision:
		out["uv"] = (ukeys[used, 3:5].astype(np.float64) * WELD_M).astype(np.float32)
		names = np.concatenate(b.mats)[ok]
		materials = sorted(set(names.tolist()))
		index = {n: k for k, n in enumerate(materials)}
		out["m"] = np.asarray([index[n] for n in names], dtype=np.int16)
		out["materials"] = materials
	else:
		out["materials"] = []
	return out


def write_npz(path: Path, arrays: dict) -> None:
	"""Deterministic .npz (fixed zip timestamps, sorted entries, deflate)."""
	with zipfile.ZipFile(path, "w") as zf:
		for name in sorted(arrays):
			buf = io.BytesIO()
			np.lib.format.write_array(buf, np.ascontiguousarray(arrays[name]), allow_pickle=False)
			info = zipfile.ZipInfo(name + ".npy", date_time=(1980, 1, 1, 0, 0, 0))
			info.compress_type = zipfile.ZIP_DEFLATED
			info.external_attr = 0o644 << 16
			zf.writestr(info, buf.getvalue(), compresslevel=6)


def _object_sort_key(name: str):
	return (_OBJECT_ORDER.get(name, len(_OBJECT_ORDER)), name)


def write_chunks(out_dir: Path, parts: list[MeshPart], size: float) -> dict:
	"""Write chunk_i_j.npz files into out_dir. Returns {"chunks": [...manifest
	entries...], "bounds": {...}, "totals": {object: {vertices, triangles}}}."""
	chunks = assign_parts(parts, size)
	entries = []
	gmin = np.full(3, np.inf)
	gmax = np.full(3, -np.inf)
	totals: dict = {}
	for (i, j) in sorted(chunks):
		objs = chunks[(i, j)]
		arrays = {}
		objects = []
		for name in sorted(objs, key=_object_sort_key):
			collision = name in COLLISION_OBJECTS
			m = merge_bucket(objs[name], collision, (i * size, j * size))
			if m is None:
				continue
			gmin = np.minimum(gmin, m["world_min"])
			gmax = np.maximum(gmax, m["world_max"])
			arrays[f"{name}/v"] = m["v"]
			arrays[f"{name}/f"] = m["f"]
			if not collision:
				arrays[f"{name}/uv"] = m["uv"]
				arrays[f"{name}/m"] = m["m"]
			objects.append({"name": name, "collision": collision, "materials": m["materials"],
				"vertices": int(len(m["v"])), "triangles": int(len(m["f"])),
				"feature_ids": sorted(objs[name].feature_ids)})
			t = totals.setdefault(name, {"vertices": 0, "triangles": 0})
			t["vertices"] += int(len(m["v"]))
			t["triangles"] += int(len(m["f"]))
		if not objects:
			continue
		fname = f"chunk_{i}_{j}.npz"
		write_npz(Path(out_dir) / fname, arrays)
		entries.append({"i": i, "j": j, "file": fname, "objects": objects})
	if not entries:
		gmin = gmax = np.zeros(3)
	bounds = {"min": [round(float(x), 3) for x in gmin], "max": [round(float(x), 3) for x in gmax]}
	return {"chunks": entries, "bounds": bounds, "totals": dict(sorted(totals.items(), key=lambda kv: _object_sort_key(kv[0])))}
