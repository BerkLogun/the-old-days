"""Stage 4: headless Blender -> GLB chunks + Godot scene -> generated_maps/<map_id>/ (atomic).

Reads work/<map_id>/meshes/manifest.json and the chunk npz files (DESIGN.md Stage 3),
builds every chunk in Blender (mapgen/blender/build_chunk.py; .blend files kept in
work/<map_id>/blender/), and writes, inside common.atomic_dir (the previous output
stays if anything fails):

	generated_maps/<map_id>/
		chunks/chunk_i_j.glb   (+ chunk_i_j.glb.import: Godot import options, see IMPORT_PARAMS)
		map.tscn               root "GeneratedMap" (script game/world/generated_map.gd, metadata/render):
		                       Chunks/chunk_i_j at (i*S, 0, -j*S), SpawnPoints/SpawnN
		map.json               CRS, origin, bounds, sources + attribution, counts, sha256 of every file
		features.json          per-feature provenance, estimated flags, chunks (compact)

Then Godot imports the project headless (unless godot_import is off).

Coordinates: local metric (x east, y north, z up) -> Godot (x, z, -y).
Spawn yaw in the manifest is a heading counter-clockwise from east (atan2(dy, dx));
Godot yaw (0 faces -Z = north) = heading - pi/2.
"""

from __future__ import annotations

import json
import math
import os
import shutil
import subprocess
import time
from pathlib import Path

import numpy as np

from . import common
from .common import StageError, log
from .meshdata import COLLISION_HINT

BUILD_CHUNK = Path(__file__).resolve().parent / "blender" / "build_chunk.py"
DEFAULT_GODOT = "/Applications/Godot.app/Contents/MacOS/Godot"
DEFAULT_BLENDER_MAC = "/Applications/Blender.app/Contents/MacOS/Blender"
# Spawn markers sit this far above the walkable surface (like world.tscn's spawns),
# so the player capsule never starts touching a curb or the ground.
SPAWN_LIFT_M = 0.1
# Blender processes run in parallel; each builds a share of the chunks.
MAX_BLENDER_PROCESSES = 4
OSM_ATTRIBUTION = "\u00a9 OpenStreetMap contributors (ODbL)"
DEM_ATTRIBUTION_DEFAULT = (
	"Contains modified Copernicus DEM GLO-30 data (\u00a9 DLR e.V. 2010-2014 and \u00a9 Airbus Defence and "
	"Space GmbH 2014-2018, provided under COPERNICUS by the European Union and ESA)"
)
# Runtime set-up of the map (shadows, draw distance, building LODs): DESIGN.md "Rendering".
MAP_SCRIPT = "res://game/world/generated_map.gd"
# Godot import options written next to every chunk GLB (merged with the project's
# importer defaults by Godot). LODs off: a simplified terrain LOD would poke through
# the roads draped 3 cm above it.
IMPORT_PARAMS = {
	"nodes/use_name_suffixes": "true",
	"meshes/ensure_tangents": "false",
	"meshes/generate_lods": "false",
	"meshes/create_shadow_meshes": "true",
	"meshes/light_baking": "0",
	"import_script/path": '"res://assets/import/model_post_import.gd"',
}


def blender_binary() -> str:
	found = os.environ.get("BLENDER") or shutil.which("blender")
	if found:
		return found
	if Path(DEFAULT_BLENDER_MAC).exists():
		return DEFAULT_BLENDER_MAC
	raise StageError("Blender not found: put `blender` on the PATH or set BLENDER")


def godot_binary() -> str | None:
	found = os.environ.get("GODOT") or shutil.which("godot")
	if found:
		return found
	return DEFAULT_GODOT if Path(DEFAULT_GODOT).exists() else None


def chunk_stem(c: dict) -> str:
	return "chunk_%d_%d" % (int(c["i"]), int(c["j"]))


def to_godot(x: float, y: float, z: float) -> tuple[float, float, float]:
	return (float(x), float(z), float(-y))


def godot_yaw(heading: float) -> float:
	yaw = float(heading) - math.pi / 2.0
	return math.atan2(math.sin(yaw), math.cos(yaw))


# --- Blender ------------------------------------------------------------------

def run_blender(manifest_path: Path, jobs: list[dict], scratch: Path) -> None:
	"""Builds every job (npz -> glb + blend) in up to MAX_BLENDER_PROCESSES Blender processes."""
	if not jobs:
		return
	blender = blender_binary()
	n_proc = max(1, min(MAX_BLENDER_PROCESSES, os.cpu_count() or 1, len(jobs)))
	groups = [jobs[k::n_proc] for k in range(n_proc)]
	procs = []
	for k, group in enumerate(groups):
		spec = scratch / ("jobs_%d.json" % k)
		spec.write_text(json.dumps({"manifest": str(manifest_path), "jobs": group}), encoding="utf-8")
		logf = scratch / ("blender_%d.log" % k)
		cmd = [blender, "-b", "--factory-startup", "--python-exit-code", "1",
			"--python", str(BUILD_CHUNK), "--", "--batch", str(spec)]
		log.debug("blender: %s", " ".join(cmd))
		fh = open(logf, "w", encoding="utf-8")
		procs.append((subprocess.Popen(cmd, stdout=fh, stderr=subprocess.STDOUT), fh, logf, group))
	failed = []
	for proc, fh, logf, group in procs:
		code = proc.wait()
		fh.close()
		text = logf.read_text(encoding="utf-8", errors="replace")
		for line in text.splitlines():
			if line.startswith("[build_chunk]"):
				log.info("%s", line[len("[build_chunk] "):])
		if code != 0:
			tail = "\n".join(text.splitlines()[-25:])
			failed.append("Blender exit %d for %s:\n%s" % (code, ", ".join(j["chunk"] for j in group), tail))
	if failed:
		raise StageError("Blender failed:\n" + "\n".join(failed))
	for job in jobs:
		if not Path(job["glb"]).is_file():
			raise StageError("Blender wrote no %s" % job["glb"])


# --- Output files -------------------------------------------------------------

def _num(v: float) -> str:
	"""A float for .tscn text: short, never scientific for normal map sizes."""
	r = round(float(v), 6)
	if r == 0:
		r = 0.0
	s = repr(r)
	return s[:-2] if s.endswith(".0") else s


def _variant(value) -> str:
	"""A JSON-like value as Godot variant text (for [node] metadata)."""
	if isinstance(value, bool):
		return "true" if value else "false"
	if isinstance(value, (int, np.integer)):
		return str(int(value))
	if isinstance(value, (float, np.floating)):
		return _num(value)
	if isinstance(value, str):
		return json.dumps(value, ensure_ascii=False)
	if isinstance(value, dict):
		return "{" + ", ".join("%s: %s" % (json.dumps(str(k)), _variant(v)) for k, v in sorted(value.items())) + "}"
	if isinstance(value, (list, tuple)):
		return "[" + ", ".join(_variant(v) for v in value) + "]"
	if value is None:
		return "null"
	raise TypeError("no Godot text for %r" % (value,))


def _transform(yaw: float, origin: tuple[float, float, float]) -> str:
	c, s = math.cos(yaw), math.sin(yaw)
	# Basis(Vector3.UP, yaw) rows: (c, 0, s), (0, 1, 0), (-s, 0, c); Transform3D text lists columns' rows.
	basis = (c, 0.0, s, 0.0, 1.0, 0.0, -s, 0.0, c)
	return "Transform3D(%s)" % ", ".join(_num(v) for v in (*basis, *origin))


def write_map_tscn(path: Path, map_id: str, meta: dict, chunks: list[dict], spawns: list[tuple],
		render: dict | None = None) -> None:
	"""render: metadata/render for game/world/generated_map.gd (None = no script, no settings)."""
	lines = ["[gd_scene load_steps=%d format=3]" % (len(chunks) + 1 + (render is not None)), ""]
	if render is not None:
		lines.append('[ext_resource type="Script" path="%s" id="0_map"]' % MAP_SCRIPT)
	for n, c in enumerate(chunks):
		lines.append('[ext_resource type="PackedScene" path="res://generated_maps/%s/chunks/%s.glb" id="%d_%s"]'
			% (map_id, c["stem"], n + 1, c["stem"]))
	lines += ["", '[node name="GeneratedMap" type="Node3D"]']
	if render is not None:
		lines.append('script = ExtResource("0_map")')
	for key in ("map_id", "crs", "origin", "vertical_origin_m", "chunk_size"):
		lines.append("metadata/%s = %s" % (key, _variant(meta[key])))
	if render is not None:
		lines.append("metadata/render = %s" % _variant(render))
	lines += ["", '[node name="Chunks" type="Node3D" parent="."]']
	for n, c in enumerate(chunks):
		lines += ["", '[node name="%s" parent="Chunks" instance=ExtResource("%d_%s")]' % (c["stem"], n + 1, c["stem"]),
			"transform = %s" % _transform(0.0, c["position"]),
			"metadata/chunk_i = %d" % c["i"],
			"metadata/chunk_j = %d" % c["j"],
			"metadata/bounds = AABB(%s)" % ", ".join(_num(v) for v in (*c["aabb_min"], *(np.subtract(c["aabb_max"], c["aabb_min"]))))]
	lines += ["", '[node name="SpawnPoints" type="Node3D" parent="."]']
	for n, (pos, yaw) in enumerate(spawns):
		lines += ["", '[node name="Spawn%d" type="Marker3D" parent="SpawnPoints"]' % (n + 1),
			"transform = %s" % _transform(yaw, pos)]
	path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def render_settings(manifest: dict) -> dict:
	"""metadata/render of map.tscn: the manifest's render settings + cell sizes."""
	render = dict(manifest.get("render") or {})
	render["cells"] = {k: float(v) for k, v in sorted((manifest.get("cell_sizes") or {}).items())}
	return render


def write_import_file(glb: Path) -> None:
	"""Godot import options for one chunk (Godot completes the rest on import)."""
	text = ['[remap]', '', 'importer="scene"', 'importer_version=1', 'type="PackedScene"', '', '[params]', '']
	text += ["%s=%s" % kv for kv in IMPORT_PARAMS.items()]
	glb.with_name(glb.name + ".import").write_text("\n".join(text) + "\n", encoding="utf-8")


def compact_features(features: list[dict], feature_chunks: dict[str, list[str]]) -> list[dict]:
	out = []
	for f in features:
		prov = f.get("provenance") or {}
		props = f.get("props") or {}
		item = {
			"id": f["id"],
			"kind": f.get("kind"),
			"provenance": {k: prov[k] for k in ("source", "osm_type", "osm_id", "release", "confidence") if k in prov},
			"estimated": list(f.get("estimated") or []),
			"chunks": feature_chunks.get(f["id"], []),
		}
		for key in ("name", "building", "highway", "area_type", "height", "height_source", "width", "width_source"):
			if props.get(key) not in (None, ""):
				item[key] = props[key]
		out.append(item)
	return out


def _dem_attribution(dem_meta: dict) -> str:
	for key in ("attribution", "license_attribution"):
		if isinstance(dem_meta.get(key), str) and dem_meta[key]:
			return dem_meta[key]
	lic = dem_meta.get("license")
	if isinstance(lic, dict) and isinstance(lic.get("attribution"), str):
		return lic["attribution"]
	return DEM_ATTRIBUTION_DEFAULT


# --- Godot --------------------------------------------------------------------

def run_godot_import() -> None:
	godot = godot_binary()
	if godot is None:
		log.warning("Godot not found (set GODOT): skipped the import; open the project in Godot to import the map")
		return
	log.info("Godot --headless --import ...")
	started = time.monotonic()
	proc = subprocess.run([godot, "--headless", "--path", str(common.PROJECT_ROOT), "--import"],
		capture_output=True, text=True, timeout=1800)
	out = (proc.stdout or "") + (proc.stderr or "")
	errors = [l for l in out.splitlines() if "ERROR" in l or "SCRIPT ERROR" in l]
	for line in errors[:20]:
		log.warning("godot: %s", line.strip())
	if proc.returncode != 0:
		raise StageError("Godot import failed (exit %d)" % proc.returncode)
	log.info("Godot import done in %.1f s (%d error lines)", time.monotonic() - started, len(errors))


# --- Stage --------------------------------------------------------------------

def run(cfg, godot_import: bool = True) -> Path:
	map_id = cfg.map_id
	work = common.map_work_dir(map_id)
	meshes = work / "meshes"
	manifest_path = meshes / "manifest.json"
	if not manifest_path.is_file():
		raise StageError("no %s: run `generate` first" % manifest_path)
	manifest = common.read_json(manifest_path)
	size = float(manifest.get("chunk_size") or getattr(cfg, "chunk_size_m", 128))
	chunks_in = sorted(manifest.get("chunks") or [], key=lambda c: (int(c["i"]), int(c["j"])))
	if not chunks_in:
		raise StageError("manifest lists no chunks")

	processed = work / "processed" / "features.json"
	if processed.is_file():
		proc_data = common.read_json(processed)
	else:
		log.warning("no %s: features.json and sources will be empty", processed)
		proc_data = {"features": [], "source": {}}

	# Check the npz files against the manifest before starting Blender.
	chunk_info = []
	feature_chunks: dict[str, set] = {}
	n_vertices = n_triangles = n_objects = 0
	for c in chunks_in:
		stem = chunk_stem(c)
		npz = meshes / c.get("file", stem + ".npz")
		if not npz.is_file():
			raise StageError("missing %s" % npz)
		data = np.load(npz)
		lo = np.array([np.inf] * 3)
		hi = np.array([-np.inf] * 3)
		has_collision = False
		for obj in c.get("objects") or []:
			name = obj["name"]
			if name.endswith(COLLISION_HINT):
				raise StageError("%s: object names must not carry the hint (%s)" % (stem, name))
			for key in ("/v", "/f") if obj.get("collision") else ("/v", "/f", "/uv"):
				if name + key not in data.files:
					raise StageError("%s: %s has no %s" % (npz.name, name, name + key))
			v = data[name + "/v"]
			if len(v):
				lo = np.minimum(lo, v.min(axis=0))
				hi = np.maximum(hi, v.max(axis=0))
			n_vertices += len(v)
			n_triangles += len(data[name + "/f"])
			n_objects += 1
			has_collision |= bool(obj.get("collision"))
			for fid in obj.get("feature_ids") or []:
				feature_chunks.setdefault(fid, set()).add(stem)
		if not has_collision:
			log.warning("%s has no collision object", stem)
		i, j = int(c["i"]), int(c["j"])
		if not np.all(np.isfinite(lo)):
			lo = hi = np.zeros(3)
		# Godot AABB of the chunk in map coordinates.
		g_lo = (i * size + lo[0], lo[2], -(j * size + hi[1]))
		g_hi = (i * size + hi[0], hi[2], -(j * size + lo[1]))
		chunk_info.append({"stem": stem, "i": i, "j": j, "npz": npz, "position": (i * size, 0.0, -j * size),
			"aabb_min": g_lo, "aabb_max": g_hi, "objects": len(c.get("objects") or [])})

	out_dir = common.map_output_dir(map_id)
	blend_dir = work / "blender"
	blend_dir.mkdir(parents=True, exist_ok=True)
	started = time.monotonic()
	with common.atomic_dir(out_dir) as tmp:
		os.chmod(tmp, 0o755)   # mkdtemp makes it private; the output is an ordinary folder
		(tmp / "chunks").mkdir()
		scratch = tmp / ".scratch"
		scratch.mkdir()
		jobs = [{"npz": str(ci["npz"]), "chunk": ci["stem"], "glb": str(tmp / "chunks" / (ci["stem"] + ".glb")),
			"blend": str(blend_dir / (ci["stem"] + ".blend"))} for ci in chunk_info]
		log.info("building %d chunk(s) in Blender ...", len(jobs))
		run_blender(manifest_path, jobs, scratch)
		shutil.rmtree(scratch)
		log.info("Blender done in %.1f s", time.monotonic() - started)
		for ci in chunk_info:
			write_import_file(tmp / "chunks" / (ci["stem"] + ".glb"))

		# Spawn points -> Godot.
		spawns = []
		for sp in manifest.get("spawn_points") or []:
			x, y, z = sp[0], sp[1], sp[2]
			heading = sp[3] if len(sp) > 3 else math.pi / 2.0
			spawns.append((to_godot(x, y, z + SPAWN_LIFT_M), godot_yaw(heading)))
		if not spawns:
			raise StageError("manifest has no spawn_points")

		origin = manifest.get("origin") or proc_data.get("origin") or {}
		crs = proc_data.get("crs") or getattr(cfg, "crs", "EPSG:32635")
		vorigin = manifest.get("vertical_origin_m", proc_data.get("vertical_origin_m"))
		meta = {"map_id": map_id, "crs": crs, "origin": origin, "vertical_origin_m": vorigin, "chunk_size": size}
		write_map_tscn(tmp / "map.tscn", map_id, meta, chunk_info, spawns, render_settings(manifest))

		features = sorted(proc_data.get("features") or [], key=lambda f: f["id"])
		compact = compact_features(features, {k: sorted(v) for k, v in feature_chunks.items()})
		source = proc_data.get("source") or {}
		# processed/features.json lists every credit its sources need (OSM, DEM, building fills);
		# older processed output has none: credit OSM and the DEM.
		# The OSM credit always names the licence (ODbL), whatever wording process used.
		attribution = [OSM_ATTRIBUTION if "OpenStreetMap" in str(a) else str(a)
			for a in (proc_data.get("attribution") or [])] \
			or [OSM_ATTRIBUTION, _dem_attribution(source.get("dem") or {})]
		if OSM_ATTRIBUTION not in attribution:
			attribution.insert(0, OSM_ATTRIBUTION)
		common.write_json(tmp / "features.json", {
			"map_id": map_id, "crs": crs, "origin": origin,
			"source": {k: {kk: vv for kk, vv in (v or {}).items() if kk in
				("url", "retrieved_at", "osm_base_timestamp", "dataset", "sha256", "license")} for k, v in source.items()},
			"attribution": attribution,
			"features": compact,
		}, indent=None)
		# In-game map image (mapgen/minimap.py, owned by the minimap work); optional until it lands.
		try:
			from . import minimap
		except ImportError:
			minimap = None
		if minimap is not None:
			minimap.write_minimap(cfg, proc_data, tmp)

		bounds = manifest.get("bounds") or {}
		b_lo = bounds.get("min")
		b_hi = bounds.get("max")
		files = {}
		for p in sorted(tmp.rglob("*")):
			if p.is_file() and not p.name.endswith(".import"):
				files[p.relative_to(tmp).as_posix()] = common.file_sha256(p)
		kinds: dict[str, int] = {}
		for f in features:
			kinds[f.get("kind", "?")] = kinds.get(f.get("kind", "?"), 0) + 1
		common.write_json(tmp / "map.json", {
			"map_id": map_id,
			"title": getattr(cfg, "title", "") or "",
			"crs": crs,
			"origin": origin,
			"vertical_origin_m": vorigin,
			"chunk_size": size,
			"axes": {"local": "x east, y north, z up (metres)", "godot": "x east, y up, z south; godot = (x, z, -y)"},
			"chunks": [{"i": ci["i"], "j": ci["j"], "file": "chunks/%s.glb" % ci["stem"],
				"position_godot": list(ci["position"]), "aabb_godot": {"min": list(map(float, ci["aabb_min"])),
				"max": list(map(float, ci["aabb_max"]))}} for ci in chunk_info],
			"bounds_local": {"min": b_lo, "max": b_hi},
			"bounds_godot": {"min": [b_lo[0], b_lo[2], -b_hi[1]], "max": [b_hi[0], b_hi[2], -b_lo[1]]}
				if b_lo and b_hi else None,
			"spawn_points_godot": [[*pos, yaw] for pos, yaw in spawns],
			"sources": source,
			"attribution": attribution,
			"counts": {"chunks": len(chunk_info), "objects": n_objects, "vertices": n_vertices,
				"triangles": n_triangles, "features": len(features), "features_by_kind": kinds,
				"spawn_points": len(spawns)},
			"files": files,
			"generator": {"name": common.GENERATOR_NAME, "version": common.GENERATOR_VERSION},
			"config_sha256": getattr(cfg, "config_sha256", None),
			"generated_at": common.utc_now(),
		})
	log.info("wrote %s (%d chunks, %d triangles, %d spawn points)", out_dir, len(chunk_info), n_triangles, len(spawns))
	if godot_import and getattr(getattr(cfg, "export", None), "godot_import", True):
		run_godot_import()
	return out_dir

