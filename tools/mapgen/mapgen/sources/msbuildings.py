"""Microsoft Global ML Building Footprints: tile lookup by quadkey, download, cached per-map extract.

The dataset is published as one gzipped GeoJSON-lines file per (region, zoom-9 quadkey),
listed in an index CSV (`Location,QuadKey,Url,Size,UploadDate`). Each line is a Feature
(WGS84 Polygon) with properties `height` (metres, -1 = unknown) and `confidence`
(0..1, -1 = unknown). No ids: the generator names a footprint `msft/<sha1 of its
coordinates>[:12]`, stable for the same release.

Cache layout (DESIGN.md "Stage 1"):
	cache/msbuildings/<region>_<quadkey>.csv.gz              raw tile, as published (reused unless --force)
	cache/msbuildings/<map_id>-<sha1(bbox)[:12]>.geojson     footprints whose bbox meets the download bbox
	cache/msbuildings/<map_id>-<sha1(bbox)[:12]>.meta.json   {dataset, release, index_url, tiles [{region, quadkey,
	                                                         url, bytes, sha256}], bbox, feature_count, retrieved_at,
	                                                         sha256, license, attribution}

Data © Microsoft, available under the Open Data Commons Open Database License (ODbL).
"""

from __future__ import annotations

import csv
import gzip
import hashlib
import io
import json
import math
import re
from pathlib import Path

from .. import common
from ..common import StageError, log

NAME = "microsoft"                       # value in buildings.fill_sources
SOURCE = "microsoft_ml_footprints"       # provenance.source of the features it adds
DATASET = "Microsoft Global ML Building Footprints"
INDEX_URL = "https://minedbuildings.z5.web.core.windows.net/global-buildings/dataset-links.csv"
LICENSE = "ODbL-1.0"
LICENSE_URL = "https://github.com/microsoft/GlobalMLBuildingFootprints"
ATTRIBUTION = "Building footprints © Microsoft (Global ML Building Footprints), ODbL"
QUADKEY_ZOOM = 9
ID_PREFIX = "msft/"
_RELEASE_RE = re.compile(r"/global-buildings/(\d{4}-\d{2}-\d{2})/")


# ---------------------------------------------------------------- tiles


def _tile_xy(lon: float, lat: float, zoom: int) -> tuple[int, int]:
	"""Web-Mercator (Bing) tile of a WGS84 point."""
	lat = max(min(lat, 85.05112878), -85.05112878)
	n = 1 << zoom
	x = int(math.floor((lon + 180.0) / 360.0 * n))
	s = math.sin(math.radians(lat))
	y = int(math.floor((0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)) * n))
	return min(max(x, 0), n - 1), min(max(y, 0), n - 1)


def quadkey(x: int, y: int, zoom: int) -> str:
	out = []
	for i in range(zoom, 0, -1):
		mask = 1 << (i - 1)
		out.append(str((1 if x & mask else 0) + (2 if y & mask else 0)))
	return "".join(out)


def quadkeys_for(bbox_wsen, zoom: int = QUADKEY_ZOOM) -> list[str]:
	"""Sorted quadkeys of every zoom-`zoom` tile the (west, south, east, north) bbox touches."""
	w, s, e, n = bbox_wsen
	x0, y0 = _tile_xy(w, n, zoom)
	x1, y1 = _tile_xy(e, s, zoom)
	return sorted(quadkey(x, y, zoom) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1))


def parse_index(text: str, quadkeys: list[str]) -> list[dict]:
	"""Rows of the index CSV for the given quadkeys (every region that has the tile), sorted."""
	want = set(quadkeys)
	rows = []
	for r in csv.DictReader(io.StringIO(text)):
		qk = (r.get("QuadKey") or "").strip()
		if qk in want:
			url = r["Url"].strip()
			m = _RELEASE_RE.search(url)
			rows.append({"region": r["Location"].strip(), "quadkey": qk, "url": url, "size": (r.get("Size") or "").strip(),
				"upload_date": (r.get("UploadDate") or "").strip(), "release": m.group(1) if m else None})
	return sorted(rows, key=lambda r: (r["quadkey"], r["region"]))


def tile_path(region: str, qk: str) -> Path:
	slug = re.sub(r"[^a-z0-9]+", "_", region.lower()).strip("_") or "region"
	return common.CACHE_DIR / "msbuildings" / f"{slug}_{qk}.csv.gz"


# ---------------------------------------------------------------- per-map extract


def bbox_for(cfg) -> tuple[float, float, float, float]:
	"""Same bbox as the OSM query (area + max(margin_m, content_margin_m))."""
	from .osm import download_margin_m, margin_bbox
	return margin_bbox(cfg.area_polygon_lonlat().bounds, download_margin_m(cfg))


def cache_paths(map_id: str, bbox_wsen) -> tuple[Path, Path]:
	key = hashlib.sha1(",".join(f"{v:.6f}" for v in bbox_wsen).encode()).hexdigest()[:12]
	base = common.CACHE_DIR / "msbuildings" / f"{map_id}-{key}"
	return base.with_suffix(".geojson"), base.with_suffix(".meta.json")


def cache_paths_for(cfg) -> tuple[Path, Path]:
	return cache_paths(cfg.map_id, bbox_for(cfg))


def footprint_id(coords) -> str:
	"""Stable id from the footprint's WGS84 coordinates (1e-7 degrees)."""
	text = ";".join(f"{float(x):.7f},{float(y):.7f}" for ring in coords for x, y in ring)
	return ID_PREFIX + hashlib.sha1(text.encode("ascii")).hexdigest()[:12]


def extract(lines, bbox_wsen, region: str, qk: str) -> list[dict]:
	"""Features of a GeoJSON-lines tile whose bbox meets bbox_wsen, as compact dicts."""
	w, s, e, n = bbox_wsen
	out = []
	for k, line in enumerate(lines):
		line = line.strip()
		if not line:
			continue
		f = json.loads(line)
		g = f.get("geometry") or {}
		if g.get("type") != "Polygon" or not g.get("coordinates"):
			continue
		ring = g["coordinates"][0]
		xs = [p[0] for p in ring]
		ys = [p[1] for p in ring]
		if max(xs) < w or min(xs) > e or max(ys) < s or min(ys) > n:
			continue
		p = f.get("properties") or {}
		out.append({"type": "Feature", "id": footprint_id(g["coordinates"]),
			"properties": {"confidence": p.get("confidence"), "height": p.get("height"), "region": region, "quadkey": qk,
				"line": k + 1},
			"geometry": {"type": "Polygon", "coordinates": g["coordinates"]}})
	return out


def _http_get(url: str, timeout: float = 600):
	import requests
	try:
		r = requests.get(url, headers={"User-Agent": common.USER_AGENT}, timeout=timeout)
	except requests.RequestException as e:
		raise StageError(f"msbuildings: GET {url} failed: {e}") from None
	if r.status_code != 200:
		raise StageError(f"msbuildings: GET {url} -> HTTP {r.status_code}")
	return r.content


def fetch(cfg, *, force: bool = False, offline: bool = False) -> dict:
	"""Make sure the per-map extract exists; returns its meta."""
	bbox = bbox_for(cfg)
	gj, meta_path = cache_paths(cfg.map_id, bbox)
	if gj.is_file() and meta_path.is_file() and not force:
		log.info("msbuildings: cached %s", gj.name)
		return common.read_json(meta_path)
	if offline:
		raise StageError(f"--offline: Microsoft building cache missing: {gj} (run download without --offline first)")
	qks = quadkeys_for(bbox)
	log.info("msbuildings: index %s (quadkeys %s)", INDEX_URL, ", ".join(qks))
	rows = parse_index(_http_get(INDEX_URL, 120).decode("utf-8-sig"), qks)
	if not rows:
		raise StageError(f"msbuildings: no tile for quadkey(s) {qks} in {INDEX_URL}")
	features: dict[str, dict] = {}
	tiles = []
	for r in rows:
		path = tile_path(r["region"], r["quadkey"])
		if not path.is_file() or force:
			log.info("msbuildings: GET %s (%s)", r["url"], r["size"])
			data = _http_get(r["url"])
			path.parent.mkdir(parents=True, exist_ok=True)
			tmp = path.with_name(path.name + ".tmp")
			tmp.write_bytes(data)
			tmp.replace(path)
		else:
			log.info("msbuildings: cached tile %s", path.name)
		with gzip.open(path, "rt", encoding="utf-8") as fh:
			got = extract(fh, bbox, r["region"], r["quadkey"])
		for f in got:
			features.setdefault(f["id"], f)  # the same footprint listed in two regions counts once
		tiles.append({**r, "file": path.name, "bytes": path.stat().st_size, "sha256": common.file_sha256(path),
			"features_in_bbox": len(got)})
	releases = sorted({r["release"] for r in rows if r["release"]})
	ordered = [features[k] for k in sorted(features)]
	gj.parent.mkdir(parents=True, exist_ok=True)
	common.write_json(gj, {"type": "FeatureCollection", "features": ordered})
	meta = {
		"dataset": DATASET,
		"release": releases[-1] if releases else None,
		"index_url": INDEX_URL,
		"tiles": tiles,
		"bbox_wsen": [round(v, 7) for v in bbox],
		"feature_count": len(ordered),
		"retrieved_at": common.utc_now(),
		"sha256": common.file_sha256(gj),
		"license": LICENSE,
		"license_url": LICENSE_URL,
		"attribution": ATTRIBUTION,
	}
	common.write_json(meta_path, meta)
	log.info("msbuildings: %d footprints in the bbox -> %s", len(ordered), gj)
	return meta


def load_cached(cfg) -> tuple[list[dict], dict]:
	gj, meta_path = cache_paths_for(cfg)
	if not gj.is_file() or not meta_path.is_file():
		raise StageError(f"Microsoft building cache missing: {gj} (run the download stage first)")
	meta = common.read_json(meta_path)
	if common.file_sha256(gj) != meta.get("sha256"):
		raise StageError(f"Microsoft building cache {gj} does not match its sha256; run download --force")
	return common.read_json(gj).get("features") or [], meta
