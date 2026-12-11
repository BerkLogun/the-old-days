"""`inspect`: show the area, the cached inputs and what each stage has produced. Read-only, no network."""

from __future__ import annotations

import json
import math
from collections import Counter

from . import common
from .sources import dem as dem_src
from .sources import osm as osm_src


def _p(line: str = "") -> None:
	print(line)


def area_summary(cfg) -> dict:
	import numpy as np
	import shapely
	from pyproj import Transformer
	area_ll = cfg.area_polygon_lonlat()
	fwd = Transformer.from_crs("EPSG:4326", cfg.crs, always_xy=True)
	proj = shapely.transform(area_ll, lambda xy: np.column_stack(fwd.transform(xy[:, 0], xy[:, 1])))
	minx, miny, maxx, maxy = proj.bounds
	return {
		"wgs84_bounds": area_ll.bounds,
		"size_m": (maxx - minx, maxy - miny),
		"area_m2": proj.area,
		"half_extent_m": max(maxx - minx, maxy - miny) / 2.0,
		"type": area_ll.geom_type,
	}


def osm_summary(data: dict) -> dict:
	"""Quick tag statistics of a raw Overpass response (used to choose prototype areas)."""
	osm = osm_src.OsmData(data)
	c: Counter = Counter()
	hw: Counter = Counter()
	for w in osm.ways.values():
		t = w.get("tags") or {}
		if "building" in t:
			c["buildings"] += 1
			c["buildings with building:levels"] += "building:levels" in t
			c["buildings with height"] += "height" in t
		if "building:part" in t:
			c["building:part"] += 1
		if "highway" in t:
			hw[t["highway"]] += 1
			c["highways with width"] += "width" in t
			c["highways with lanes"] += "lanes" in t
			c["highways with sidewalk*"] += any(k.startswith("sidewalk") for k in t)
		for k in ("leisure", "landuse", "natural", "barrier", "railway", "amenity"):
			if k in t:
				c[f"ways {k}=*"] += 1
	for n in osm.nodes.values():
		t = n.get("tags") or {}
		if t.get("natural") == "tree":
			c["tree nodes"] += 1
		if any(k in t for k in ("amenity", "shop")):
			c["amenity/shop nodes"] += 1
	for r in osm.relations.values():
		c[f"relations type={(r.get('tags') or {}).get('type')}"] += 1
	return {"counts": dict(sorted(c.items())), "highways": dict(sorted(hw.items()))}


def run(cfg) -> None:
	_p(f"map {cfg.map_id}: {cfg.title}")
	_p(f"  config {cfg.path} (sha256 {cfg.config_sha256[:12]})")
	a = area_summary(cfg)
	w, s, e, n = a["wgs84_bounds"]
	_p(f"  area ({a['type']}): lat {s:.5f}..{n:.5f}, lon {w:.5f}..{e:.5f}; "
		f"{a['size_m'][0]:.0f} x {a['size_m'][1]:.0f} m, {a['area_m2'] / 1e4:.2f} ha, margin {cfg.area.margin_m:g} m")
	_p(f"  crs {cfg.crs}, origin {cfg.origin}, chunk {cfg.chunk_size_m:g} m "
		f"(~{math.ceil(a['size_m'][0] / cfg.chunk_size_m)} x {math.ceil(a['size_m'][1] / cfg.chunk_size_m)} chunks)")
	if a["half_extent_m"] > 327:
		_p(f"  WARNING network_range: half extent {a['half_extent_m']:.0f} m > 327 m movement range")

	_p("cache:")
	osm_json, osm_meta = osm_src.cache_paths_for(cfg)
	if osm_json.is_file() and osm_meta.is_file():
		meta = common.read_json(osm_meta)
		_p(f"  osm  {osm_json.relative_to(common.TOOL_ROOT)}: {meta['element_count']} elements, "
			f"retrieved {meta['retrieved_at']}, osm base {meta.get('osm_base_timestamp')}")
		summ = osm_summary(json.loads(osm_json.read_text(encoding="utf-8")))
		for k, v in summ["counts"].items():
			_p(f"       {k}: {v}")
		_p("       highway classes: " + ", ".join(f"{k} {v}" for k, v in summ["highways"].items()))
	else:
		_p(f"  osm  missing ({osm_json.name}) -> run download")
	tif, dem_meta = dem_src.cache_paths_for(cfg)
	if tif.is_file() and dem_meta.is_file():
		meta = common.read_json(dem_meta)
		_p(f"  dem  {tif.relative_to(common.TOOL_ROOT)}: {meta['dataset']} tiles {', '.join(meta['tile_ids'])}, "
			f"{meta['shape'][1]}x{meta['shape'][0]} px, {meta['native_resolution_arcsec']} arcsec "
			f"(~{meta['native_resolution_m'][0]} x {meta['native_resolution_m'][1]} m), {meta['vertical_datum']}")
	else:
		_p(f"  dem  missing ({tif.name}) -> run download")

	work = common.map_work_dir(cfg.map_id)
	_p("stages:")
	processed = work / "processed"
	if (processed / "stats.json").is_file():
		st = common.read_json(processed / "stats.json")
		b = st["buildings"]
		_p(f"  processed: {', '.join(f'{k} {v}' for k, v in st['counts'].items())}")
		_p(f"    buildings: {b['total']} (height tag {b['with_height_tag']}, levels tag {b['with_levels_tag']}, "
			f"estimated height {b['estimated_height']}); height_source {b['height_source']}")
		_p(f"    roads: {st['roads']['by_class']}; sidewalk {st['roads']['sidewalk']}")
		_p(f"    paths: {st['paths']['by_class']}; areas: {st['areas']['by_type']}; trees {st['trees']}")
		_p(f"    repaired {st['repaired']}, dropped {st['dropped']}")
		t = st["terrain"]
		_p(f"    terrain {t['cols']}x{t['rows']} @ {t['dx']}x{t['dy']} m, z {t['min']}..{t['max']} m "
			f"(vertical origin {t['vertical_origin_m']} m)")
		for wmsg in st.get("warnings", []):
			_p(f"    warning: {wmsg}")
	else:
		_p("  processed: -")
	manifest = work / "meshes" / "manifest.json"
	_p(f"  meshes: {'%d chunk(s)' % len(common.read_json(manifest).get('chunks', [])) if manifest.is_file() else '-'}")
	out = common.map_output_dir(cfg.map_id)
	_p(f"  output: {out if (out / 'map.tscn').is_file() else '-'}")
