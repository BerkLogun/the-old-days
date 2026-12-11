"""Validation report: generated_maps/<map>/report.json + report.md and a compact log summary.

Built by validate.validate_map() from the loaded MapData and the check results.
Counts come from processed/features.json (source side) and the chunk npz /
manifest (generated side), so the report says what is real and what is estimated.
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

import numpy as np

from . import common
from .common import log

STATUS_ORDER = {"fail": 0, "warn": 1, "pass": 2, "skip": 3}
REPORT_FILES = ("report.json", "report.md")


def _count(items) -> dict:
	out: dict[str, int] = {}
	for k in items:
		k = "unknown" if k is None else str(k)
		out[k] = out.get(k, 0) + 1
	return dict(sorted(out.items()))


def height_class(source: str | None) -> str:
	"""Buildings: real (osm:height) / levels (osm:building:levels) / estimated (anything else)."""
	if source == "osm:height":
		return "real"
	if source == "osm:building:levels":
		return "levels"
	return "estimated"


def _find_number(obj: Any, must: tuple[str, ...], path: str = "") -> float | None:
	"""First numeric value whose key path contains every word in `must` (loose stats schemas)."""
	if isinstance(obj, dict):
		for k in sorted(obj):
			p = f"{path}.{k}".lower()
			v = obj[k]
			if isinstance(v, (int, float)) and not isinstance(v, bool) and all(w in p for w in must):
				return v
			r = _find_number(v, must, p)
			if r is not None:
				return r
	return None


def source_counts(d) -> dict:
	from shapely.geometry import shape
	feats = d.features
	kinds = _count(f.get("kind") for f in feats)
	b = d.features_of("building")
	roads = d.features_of("road")
	paths = d.features_of("path")
	areas = d.features_of("area")
	green_types = set(getattr(getattr(d.cfg, "green", None), "include", None) or
		["park", "grass", "garden", "playground", "pitch", "forest", "scrub"])
	road_len: dict[str, float] = {}
	for f in roads:
		try:
			hw = (f.get("props") or {}).get("highway", "unknown")
			road_len[hw] = road_len.get(hw, 0.0) + shape(f["geometry"]).length
		except Exception:  # noqa: BLE001
			pass
	height_sources = _count((f.get("props") or {}).get("height_source") for f in b)
	hc = _count(height_class((f.get("props") or {}).get("height_source")) for f in b)
	return {
		"features_by_kind": kinds,
		"buildings": {
			"total": len(b),
			"by_height_class": {k: hc.get(k, 0) for k in ("real", "levels", "estimated")},
			"by_height_source": height_sources,
			"by_footprint_source": _count((f.get("provenance") or {}).get("source") for f in b),
			"footprint_m2_by_source": _footprint_m2(b),
			"by_type": _count((f.get("props") or {}).get("building") for f in b),
		},
		"roads": {
			"segments": len(roads),
			"by_class": _count((f.get("props") or {}).get("highway") for f in roads),
			"by_width_source": _count((f.get("props") or {}).get("width_source") for f in roads),
			"length_m_by_class": {k: round(v, 1) for k, v in sorted(road_len.items())},
		},
		"paths": {
			"segments": len(paths),
			"by_class": _count((f.get("props") or {}).get("highway") for f in paths),
			"by_width_source": _count((f.get("props") or {}).get("width_source") for f in paths),
		},
		"green_spaces": {
			"total": sum(1 for f in areas if (f.get("props") or {}).get("area_type") in green_types),
			"by_type": _count((f.get("props") or {}).get("area_type") for f in areas
				if (f.get("props") or {}).get("area_type") in green_types),
		},
		"other_areas": _count((f.get("props") or {}).get("area_type") for f in areas
			if (f.get("props") or {}).get("area_type") not in green_types),
		"trees_osm": len(d.features_of("tree")),
	}


def _footprint_m2(buildings) -> dict:
	from shapely.geometry import shape
	out: dict[str, float] = {}
	for f in buildings:
		try:
			k = str((f.get("provenance") or {}).get("source"))
			out[k] = out.get(k, 0.0) + shape(f["geometry"]).area
		except Exception:  # noqa: BLE001
			pass
	return {k: round(v, 1) for k, v in sorted(out.items())}


def mesh_counts(d) -> dict:
	per: dict[str, dict] = {}
	render = {"objects": 0, "vertices": 0, "triangles": 0}
	coll = {"objects": 0, "vertices": 0, "triangles": 0}
	for ch in d.chunks:
		for name, o in ch.objects.items():
			nv = len(o.v) if o.ok else int(o.entry.get("vertices", 0))
			nf = len(o.f) if o.ok else int(o.entry.get("triangles", 0))
			kind = o.entry.get("kind") or name   # render cells "<kind>_<a>_<b>" count under their kind
			r = per.setdefault(kind, {"collision": o.collision, "meshes": 0, "vertices": 0, "triangles": 0})
			r["meshes"] += 1
			r["vertices"] += nv
			r["triangles"] += nf
			t = coll if o.collision else render
			t["objects"] += 1
			t["vertices"] += nv
			t["triangles"] += nf
	return {
		"chunks": len(d.chunks),
		"meshes": render["objects"] + coll["objects"],
		"render": render, "collision": coll,
		"triangles_total": render["triangles"] + coll["triangles"],
		"per_object": dict(sorted(per.items())),
	}


def tree_counts(d) -> dict:
	stats = (d.manifest or {}).get("stats") or {}
	osm = len(d.features_of("tree"))
	veg = stats.get("vegetation") if isinstance(stats.get("vegetation"), dict) else {}
	proc = veg.get("trees_procedural")
	gen_osm = veg.get("trees_real")
	if proc is None:                       # older / other stats layouts
		proc = _find_number(stats, ("tree", "procedural"))
	if gen_osm is None:
		gen_osm = _find_number(stats, ("tree", "osm"))
	total = None if proc is None or gen_osm is None else proc + gen_osm
	return {"osm_source": osm, "osm_generated": gen_osm, "procedural": proc, "generated_total": total,
		"by_kind": veg.get("by_kind")}


def terrain_summary(d) -> dict:
	out: dict[str, Any] = {}
	g = d.terrain_grid
	if g is not None and "heights" in g:
		h = np.asarray(g["heights"], dtype=np.float64)
		out["grid_rows_cols"] = list(h.shape)
		out["grid_spacing_m"] = [float(np.asarray(g["dx"])), float(np.asarray(g["dy"]))] if "dx" in g else None
		out["elevation_min_m"] = round(float(np.nanmin(h)), 2)
		out["elevation_max_m"] = round(float(np.nanmax(h)), 2)
	vo = (d.features_doc or {}).get("vertical_origin_m")
	if vo is None:
		vo = (d.manifest or {}).get("vertical_origin_m")
	out["vertical_origin_m"] = vo
	if vo is not None and "elevation_min_m" in out:
		out["absolute_elevation_m"] = [round(out["elevation_min_m"] + vo, 2), round(out["elevation_max_m"] + vo, 2)]
	meta = d.terrain_meta or {}
	for k in ("dataset", "native_resolution", "native_resolution_arcsec", "native_resolution_m", "vertical_datum",
			"source_crs", "target_crs", "nodata"):
		if k in meta:
			out[k] = meta[k]
	tr = getattr(d.cfg, "terrain", None)
	if tr is not None:
		out["mesh_resolution_m"] = getattr(tr, "mesh_resolution_m", None)
		out["collision_resolution_m"] = getattr(tr, "collision_resolution_m", None)
	ts = d.terrain_surface()
	if ts is not None and len(ts.t):
		out["mesh_triangles_top"] = int(len(ts.t))
	return out


def output_sizes(out_dir: Path) -> dict:
	files = {}
	if out_dir.is_dir():
		for p in sorted(out_dir.rglob("*")):
			if p.is_file() and p.name not in REPORT_FILES and not p.name.endswith(".tmp"):
				files[p.relative_to(out_dir).as_posix()] = p.stat().st_size
	return {"files": files, "total_bytes": sum(files.values()),
		"glb_bytes": sum(v for k, v in files.items() if k.endswith(".glb"))}


def _width_fit(d, ground: dict) -> dict:
	"""process.fit_road_widths stats (stats.json roads.width_fit) + the ground stage's clipping."""
	st = (d.stats or {}).get("roads", {}) if isinstance(d.stats, dict) else {}
	out = dict((st or {}).get("width_fit") or {})
	if out:
		out["roads_clipped_by_buildings_m2"] = ground.get("roads_clipped_by_buildings_m2")
	return out


def build_report(d, checks: list, probe: dict, ok: bool) -> dict:
	from .validate import _jsonable
	by = {c.name: c for c in checks}
	bounds = by.get("geographic_bounds")
	src = source_counts(d) if d.features_doc is not None else {}
	meshes = mesh_counts(d)
	trees = tree_counts(d)
	b = src.get("buildings", {})
	r = src.get("roads", {})
	est_w = sum(v for k, v in (r.get("by_width_source") or {}).items() if str(k).startswith("estimated"))
	sidewalk_tris = (meshes["per_object"].get("Sidewalks") or {}).get("triangles", 0)
	ground = ((d.manifest or {}).get("stats") or {}).get("ground") or {}
	if not isinstance(ground, dict):
		ground = {}
	warnings = []
	for w in (d.manifest or {}).get("warnings") or []:
		warnings.append(f"generate: {w}")
	sw = (d.stats or {}).get("warnings") if isinstance(d.stats, dict) else None
	for w in sw or []:
		warnings.append(f"process: {w}")
	for c in checks:
		if c.status == "warn":
			warnings.append(f"{c.name}: {c.message}")
	errors = [f"{c.name}: {c.message}" for c in checks if c.status == "fail"]
	rep = {
		"map_id": d.map_id,
		"title": getattr(d.cfg, "title", "") if d.cfg is not None else "",
		"status": "pass" if ok and not any(c.status == "warn" for c in checks) else ("warn" if ok else "fail"),
		"ok": ok,
		"validated_at": common.utc_now(),
		"generator": {"name": common.GENERATOR_NAME, "version": common.GENERATOR_VERSION},
		"crs": d.crs,
		"origin": d.origin,
		"geographic_bounds": {
			"lonlat": (bounds.values.get("area_lonlat_bounds") if bounds else None),
			"local_area": (bounds.values.get("area_local_bounds") if bounds else None),
			"local_meshes": ({"min": bounds.values.get("mesh_bounds_min"), "max": bounds.values.get("mesh_bounds_max")}
				if bounds and "mesh_bounds_min" in bounds.values else None),
		},
		"counts": {
			"buildings": b,
			"roads": r,
			"paths": src.get("paths"),
			"green_spaces": src.get("green_spaces"),
			"other_areas": src.get("other_areas"),
			"trees": trees,
			"features_by_kind": src.get("features_by_kind"),
		},
		"estimated_vs_source": {
			"building_heights": {"source": b.get("by_height_class", {}).get("real", 0) + b.get("by_height_class", {}).get("levels", 0),
				"estimated": b.get("by_height_class", {}).get("estimated", 0)},
			"road_widths": {"source": r.get("segments", 0) - est_w, "estimated": est_w},
			"road_width_fit": _width_fit(d, ground),
			"sidewalks": {"source": 0, "estimated_triangles": sidewalk_tris,
				"roads_with_sidewalks": ground.get("sidewalk_roads"),
				"roads_with_sidewalks_assumed": ground.get("sidewalk_roads_assumed"),
				"curb_length_m": ground.get("curb_length_m"),
				"note": "sidewalks are generated from roads' sidewalk tags/defaults, never from OSM geometry"},
			"trees": {"source": trees.get("osm_source"), "estimated": trees.get("procedural")},
		},
		"terrain": terrain_summary(d),
		"meshes": meshes,
		"output_size": output_sizes(d.out_dir),
		"checks": [c.to_dict() for c in sorted(checks, key=lambda c: (STATUS_ORDER.get(c.status, 9), c.name))],
		"check_order": [c.name for c in checks],
		"warnings": warnings,
		"errors": errors,
		"godot_probe": probe,
		"determinism": (by["determinism"].values if "determinism" in by else {}),
		"previews": (by["previews"].values.get("files") if "previews" in by else {}),
		"content": (d.stats or {}).get("content") if isinstance(d.stats, dict) else None,
		"building_fill": (d.stats or {}).get("building_fill") if isinstance(d.stats, dict) else None,
		"attribution": ((d.features_doc or {}).get("attribution") or ["© OpenStreetMap contributors (ODbL)",
			"Copernicus DEM GLO-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018, provided under COPERNICUS by the European Union and ESA"]),
	}
	return _jsonable(rep)


def write_report(rep: dict, out_dir: Path) -> None:
	common.write_json(Path(out_dir) / "report.json", rep)
	tmp = Path(out_dir) / "report.md.tmp"
	tmp.write_text(to_markdown(rep), encoding="utf-8")
	tmp.replace(Path(out_dir) / "report.md")


def _fmt_dict(d: dict | None) -> str:
	if not d:
		return "-"
	return ", ".join(f"{k} {v}" for k, v in d.items())


def _bytes(n: int) -> str:
	for unit in ("B", "KB", "MB", "GB"):
		if n < 1024 or unit == "GB":
			return f"{n:.0f} {unit}" if unit == "B" else f"{n:.1f} {unit}"
		n /= 1024
	return str(n)


def to_markdown(rep: dict) -> str:
	c = rep.get("counts") or {}
	b = c.get("buildings") or {}
	r = c.get("roads") or {}
	t = rep.get("terrain") or {}
	m = rep.get("meshes") or {}
	gb = rep.get("geographic_bounds") or {}
	ll = gb.get("lonlat") or {}
	o = rep.get("origin") or {}
	lines = [
		f"# Map report: {rep['map_id']}",
		"",
		f"{rep.get('title') or ''}",
		"",
		f"**Status: {rep['status'].upper()}** ({sum(1 for x in rep['checks'] if x['status'] == 'fail')} failed, "
		f"{sum(1 for x in rep['checks'] if x['status'] == 'warn')} warnings) - validated {rep['validated_at']} "
		f"by {rep['generator']['name']} {rep['generator']['version']}",
		"",
		"## Summary",
		"",
		"| | |",
		"|---|---|",
		f"| CRS / origin | {rep.get('crs')} E{o.get('easting')} N{o.get('northing')} (lat {o.get('lat')}, lon {o.get('lon')}) |",
	]
	if ll:
		lines.append(f"| Area (WGS84) | S {ll.get('south'):.6f} W {ll.get('west'):.6f} N {ll.get('north'):.6f} E {ll.get('east'):.6f} |")
	if gb.get("local_area"):
		a = gb["local_area"]
		lines.append(f"| Area (local m) | x {a[0]:.1f}..{a[2]:.1f}, y {a[1]:.1f}..{a[3]:.1f} ({a[2] - a[0]:.0f} x {a[3] - a[1]:.0f} m) |")
	hc = b.get("by_height_class") or {}
	lines += [
		f"| Buildings | {b.get('total', 0)} (height: real {hc.get('real', 0)}, from levels {hc.get('levels', 0)}, estimated {hc.get('estimated', 0)}) |",
		f"| Building footprints | {_fmt_dict(b.get('by_footprint_source'))} (m²: {_fmt_dict(b.get('footprint_m2_by_source'))}) |",
		f"| Road segments | {r.get('segments', 0)}: {_fmt_dict(r.get('by_class'))} |",
		f"| Road width source | {_fmt_dict(r.get('by_width_source'))} |",
		f"| Paths | {(c.get('paths') or {}).get('segments', 0)}: {_fmt_dict((c.get('paths') or {}).get('by_class'))} |",
		f"| Green spaces | {(c.get('green_spaces') or {}).get('total', 0)}: {_fmt_dict((c.get('green_spaces') or {}).get('by_type'))} |",
		f"| Trees | OSM {(c.get('trees') or {}).get('osm_source')}, procedural {(c.get('trees') or {}).get('procedural')} |",
		f"| Terrain | grid {t.get('grid_rows_cols')} at {t.get('grid_spacing_m')} m, elevation {t.get('elevation_min_m')}..{t.get('elevation_max_m')} m local "
		f"({t.get('absolute_elevation_m')} m abs), mesh {t.get('mesh_resolution_m')} m |",
		f"| Meshes | {m.get('chunks', 0)} chunks, {m.get('meshes', 0)} meshes, {m.get('triangles_total', 0)} triangles "
		f"(render {(m.get('render') or {}).get('triangles', 0)}, collision {(m.get('collision') or {}).get('triangles', 0)}) |",
		f"| Output size | {_bytes((rep.get('output_size') or {}).get('total_bytes', 0))} "
		f"(GLB {_bytes((rep.get('output_size') or {}).get('glb_bytes', 0))}) |",
		"",
	]
	cs = rep.get("content") or {}
	if cs:
		bc, bb = cs.get("buildings_core") or {}, cs.get("buildings_band") or {}
		lines.append(f"| Content margin | {cs.get('content_margin_m')} m around the area ({cs.get('core_area_m2')} m² core, "
			f"{cs.get('band_area_m2')} m² band): buildings core {bc.get('count')} / band {bb.get('count')}, roads core "
			f"{(cs.get('road_length_m') or {}).get('core')} m / band {(cs.get('road_length_m') or {}).get('band')} m |")
	for name, fs in sorted((rep.get("building_fill") or {}).items()):
		lines.append(f"| Building fill ({name}) | {fs.get('added')} of {fs.get('candidates')} candidates added "
			f"({fs.get('added_m2')} m², {fs.get('clipped')} clipped), rejected {_fmt_dict(fs.get('rejected'))} |")
	lines += [
		"",
		"## Estimated vs source-derived",
		"",
		"| What | From source | Estimated |",
		"|---|---|---|",
	]
	ev = rep.get("estimated_vs_source") or {}
	lines.append(f"| Building heights | {ev.get('building_heights', {}).get('source')} | {ev.get('building_heights', {}).get('estimated')} |")
	lines.append(f"| Road widths | {ev.get('road_widths', {}).get('source')} | {ev.get('road_widths', {}).get('estimated')} |")
	wf = ev.get("road_width_fit") or {}
	if wf.get("enabled"):
		lines.append(f"| Road widths fitted to buildings | - | {wf.get('fitted', 0)} of {wf.get('candidates', 0)} estimated "
			f"({wf.get('narrowed', 0)} narrowed, {wf.get('shifted_only', 0)} only shifted off-centre, {wf.get('at_min_width', 0)} at the "
			f"minimum; median {wf.get('width_before_median_m')} -> {wf.get('width_after_median_m')} m; "
			f"{wf.get('roads_clipped_by_buildings_m2', 0)} m2 more clipped at facades) |")
	sw = ev.get("sidewalks", {})
	lines.append(f"| Sidewalks | 0 | all ({sw.get('estimated_triangles')} triangles; beside {sw.get('roads_with_sidewalks')} roads, "
		f"{sw.get('roads_with_sidewalks_assumed')} of them without a sidewalk tag) |")
	lines.append(f"| Trees | {ev.get('trees', {}).get('source')} | {ev.get('trees', {}).get('estimated')} |")
	lines += ["", "## Checks", "", "| Check | Status | Result |", "|---|---|---|"]
	for ch in rep["checks"]:
		msg = ch["message"].replace("|", "\\|").replace("\n", " ")
		lines.append(f"| {ch['name']} | {ch['status'].upper()} | {msg} |")
	lines += ["", "## Triangles per object", "", "| Object | Kind | Meshes | Vertices | Triangles |", "|---|---|---|---|---|"]
	for name, v in (m.get("per_object") or {}).items():
		lines.append(f"| {name} | {'collision' if v.get('collision') else 'render'} | {v['meshes']} | {v['vertices']} | {v['triangles']} |")
	if rep.get("errors"):
		lines += ["", "## Errors", ""] + [f"- {e}" for e in rep["errors"]]
	if rep.get("warnings"):
		lines += ["", "## Warnings", ""] + [f"- {w}" for w in rep["warnings"]]
	p = rep.get("godot_probe") or {}
	lines += ["", "## Godot probe", "", f"Status: {str(p.get('status', 'skip')).upper()}"
		+ (f" ({p.get('reason')})" if p.get("reason") else "")]
	for k, v in (p.get("results") or {}).items():
		lines.append(f"- {k} = {v}")
	lines += ["", "## Output files", "", "| File | Bytes |", "|---|---|"]
	for k, v in ((rep.get("output_size") or {}).get("files") or {}).items():
		lines.append(f"| {k} | {v} |")
	pv = rep.get("previews") or {}
	if pv:
		lines += ["", "## Previews", ""]
		for k in ("compare", "source", "generated"):
			if k in pv:
				lines.append(f"![{k}]({pv[k]})")
	lines += ["", "---", ""] + [f"{a}  " for a in rep.get("attribution") or []]
	return "\n".join(lines) + "\n"


def log_summary(rep: dict) -> None:
	c = rep.get("counts") or {}
	m = rep.get("meshes") or {}
	hc = (c.get("buildings") or {}).get("by_height_class") or {}
	log.info("map %s: %s", rep["map_id"], rep["status"].upper())
	log.info("  buildings %s (real %s / levels %s / estimated %s), roads %s, green %s, trees osm %s + procedural %s",
		(c.get("buildings") or {}).get("total", 0), hc.get("real", 0), hc.get("levels", 0), hc.get("estimated", 0),
		(c.get("roads") or {}).get("segments", 0), (c.get("green_spaces") or {}).get("total", 0),
		(c.get("trees") or {}).get("osm_source"), (c.get("trees") or {}).get("procedural"))
	log.info("  %s chunks, %s meshes, %s triangles (render %s, collision %s), output %s",
		m.get("chunks", 0), m.get("meshes", 0), m.get("triangles_total", 0), (m.get("render") or {}).get("triangles", 0),
		(m.get("collision") or {}).get("triangles", 0), _bytes((rep.get("output_size") or {}).get("total_bytes", 0)))
	for ch in rep["checks"]:
		fn = log.error if ch["status"] == "fail" else log.warning if ch["status"] == "warn" else log.info
		msg = ch["message"]
		fn("  [%s] %s: %s", ch["status"].upper(), ch["name"], msg if len(msg) < 300 else msg[:297] + "...")
