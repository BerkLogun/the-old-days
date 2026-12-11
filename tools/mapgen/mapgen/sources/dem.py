"""Digital elevation models: pluggable sources, windowed download, small cached GeoTIFF.

	DEM_SOURCES = {"copernicus_glo30": CopernicusGlo30()}

Each source has fetch(bbox_wsen, *, force, offline) -> (tif_path, meta). The
cached GeoTIFF is in the source CRS (EPSG:4326 for Copernicus), on the source's
own pixel grid (no resampling on download), single band float32.
"""

from __future__ import annotations

import hashlib
import math
from pathlib import Path

from .. import common
from ..common import StageError, log


class CopernicusGlo30:
	"""Copernicus DEM GLO-30 (DSM, ~30 m, 1 arc-second at |lat| < 50°), public AWS COG bucket."""

	dataset = "copernicus_glo30"
	bucket = "https://copernicus-dem-30m.s3.amazonaws.com"
	license = "Copernicus DEM licence (free, worldwide, attribution required)"
	license_url = "https://registry.opendata.aws/copernicus-dem/"
	attribution = ("Produced using Copernicus WorldDEM-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space "
		"GmbH 2014-2018 provided under COPERNICUS by the European Union and ESA; all rights reserved")
	vertical_datum = "EGM2008"
	product = "DSM (digital surface model: includes buildings/vegetation, smoothed by the ~30 m grid)"

	@staticmethod
	def tile_id(lat_floor: int, lon_floor: int) -> str:
		ns = "N" if lat_floor >= 0 else "S"
		ew = "E" if lon_floor >= 0 else "W"
		return f"Copernicus_DSM_COG_10_{ns}{abs(lat_floor):02d}_00_{ew}{abs(lon_floor):03d}_00_DEM"

	def tile_url(self, tile: str) -> str:
		return f"{self.bucket}/{tile}/{tile}.tif"

	def tiles_for(self, bbox_wsen) -> list[str]:
		w, s, e, n = bbox_wsen
		out = []
		for lat in range(math.floor(s), math.floor(n - 1e-12) + 1):
			for lon in range(math.floor(w), math.floor(e - 1e-12) + 1):
				out.append(self.tile_id(lat, lon))
		return sorted(out)

	def cache_paths(self, bbox_wsen) -> tuple[Path, Path]:
		key = hashlib.sha1(",".join(f"{v:.6f}" for v in bbox_wsen).encode()).hexdigest()[:12]
		base = common.CACHE_DIR / "dem" / f"{self.dataset}-{key}"
		return base.with_suffix(".tif"), base.with_suffix(".meta.json")

	def fetch(self, bbox_wsen, *, force: bool = False, offline: bool = False) -> tuple[Path, dict]:
		tif, meta_path = self.cache_paths(bbox_wsen)
		if tif.is_file() and meta_path.is_file() and not force:
			log.info("dem: cached %s", tif.name)
			return tif, common.read_json(meta_path)
		if offline:
			raise StageError(f"--offline: DEM cache missing: {tif} (run download without --offline first)")
		import numpy as np
		import rasterio
		import requests
		from rasterio.enums import Resampling
		from rasterio.merge import merge

		tiles = self.tiles_for(bbox_wsen)
		present, missing = [], []
		for t in tiles:
			url = self.tile_url(t)
			try:
				r = requests.head(url, headers={"User-Agent": common.USER_AGENT}, timeout=30)
			except requests.RequestException as e:
				raise StageError(f"dem: cannot reach {url}: {e}") from None
			if r.status_code == 200:
				present.append(t)
			elif r.status_code in (403, 404):
				missing.append(t)  # Copernicus omits all-ocean tiles
			else:
				raise StageError(f"dem: HEAD {url} -> HTTP {r.status_code}")
		if not present:
			raise StageError(f"dem: none of the tiles {tiles} exist in {self.bucket}")
		env = dict(
			GDAL_DISABLE_READDIR_ON_OPEN="EMPTY_DIR",
			CPL_VSIL_CURL_ALLOWED_EXTENSIONS=".tif",
			GDAL_HTTP_USERAGENT=common.USER_AGENT,
			GDAL_HTTP_MAX_RETRY="4",
			GDAL_HTTP_RETRY_DELAY="2",
			VSI_CACHE="TRUE",
		)
		w, s, e, n = bbox_wsen
		with rasterio.Env(**env):
			srcs = [rasterio.open("/vsicurl/" + self.tile_url(t)) for t in present]
			try:
				ref = srcs[0]
				px, py = ref.transform.a, -ref.transform.e
				x0, y0 = ref.transform.c, ref.transform.f
				# Snap the window to the source pixel grid (no resampling).
				sw = x0 + math.floor((w - x0) / px) * px
				se = x0 + math.ceil((e - x0) / px) * px
				sn = y0 - math.floor((y0 - n) / py) * py
				ss = y0 - math.ceil((y0 - s) / py) * py
				nodata = ref.nodata
				log.info("dem: windowed read of %d tile(s) %s", len(present), ", ".join(present))
				arr, transform = merge(srcs, bounds=(sw, ss, se, sn), res=(px, py), nodata=nodata,
					dtype="float32", resampling=Resampling.nearest)
				crs = ref.crs
				tags = ref.tags()
				resolutions = sorted({(round(d.transform.a * 3600, 6), round(-d.transform.e * 3600, 6)) for d in srcs})
			finally:
				for d in srcs:
					d.close()
		band = arr[0].astype(np.float32)
		tif.parent.mkdir(parents=True, exist_ok=True)
		tmp = tif.with_name(tif.name + ".tmp.tif")
		profile = dict(driver="GTiff", width=band.shape[1], height=band.shape[0], count=1, dtype="float32",
			crs=crs, transform=transform, nodata=nodata, compress="deflate", predictor=3)
		with rasterio.open(tmp, "w", **profile) as dst:
			dst.write(band, 1)
			dst.update_tags(AREA_OR_POINT=tags.get("AREA_OR_POINT", "Area"))
		tmp.replace(tif)
		from pyproj import Geod
		geod = Geod(ellps="WGS84")
		mid_lat = (s + n) / 2.0
		_, _, dx_m = geod.inv(w, mid_lat, w + px, mid_lat)
		_, _, dy_m = geod.inv(w, mid_lat, w, mid_lat + py)
		meta = {
			"dataset": self.dataset,
			"product": self.product,
			"tile_ids": present,
			"missing_tiles": missing,
			"urls": [self.tile_url(t) for t in present],
			"requested_bbox_wsen": [round(v, 7) for v in bbox_wsen],
			"bounds_wsen": [round(v, 9) for v in (transform.c, transform.f + transform.e * band.shape[0],
				transform.c + transform.a * band.shape[1], transform.f)],
			"shape": [int(band.shape[0]), int(band.shape[1])],
			"crs": str(crs),
			"native_resolution_arcsec": [round(px * 3600, 6), round(py * 3600, 6)],
			"native_resolution_m": [round(dx_m, 2), round(dy_m, 2)],
			"tile_resolutions_arcsec": [list(r) for r in resolutions],
			"area_or_point": tags.get("AREA_OR_POINT"),
			"vertical_datum": self.vertical_datum,
			"vertical_unit": "metre",
			"nodata": nodata,
			"retrieved_at": common.utc_now(),
			"sha256": common.file_sha256(tif),
			"license": self.license,
			"license_url": self.license_url,
			"attribution": self.attribution,
		}
		common.write_json(meta_path, meta)
		log.info("dem: %dx%d px (%.2f\" x %.2f\", ~%.1f x %.1f m) -> %s", band.shape[1], band.shape[0],
			px * 3600, py * 3600, dx_m, dy_m, tif)
		return tif, meta


DEM_SOURCES = {"copernicus_glo30": CopernicusGlo30()}


def get_source(name: str):
	try:
		return DEM_SOURCES[name]
	except KeyError:
		raise StageError(f"unknown DEM source {name!r} (known: {', '.join(sorted(DEM_SOURCES))})") from None


def dem_bbox_for(cfg) -> tuple[float, float, float, float]:
	"""Area + margin + 100 m (so bilinear sampling of the terrain grid never runs off the raster)."""
	from .osm import margin_bbox
	return margin_bbox(cfg.area_polygon_lonlat().bounds, cfg.area.margin_m + 100.0, grid=1e-4)


def cache_paths_for(cfg) -> tuple[Path, Path]:
	return get_source(cfg.sources.dem.source).cache_paths(dem_bbox_for(cfg))


def load_cached(tif: Path, meta_path: Path):
	"""-> (heights float64 (rows, cols) north-up, rasterio Affine, meta, nodata_mask)."""
	if not tif.is_file() or not meta_path.is_file():
		raise StageError(f"DEM cache missing: {tif} (run the download stage first)")
	import numpy as np
	import rasterio
	meta = common.read_json(meta_path)
	with rasterio.open(tif) as src:
		band = src.read(1).astype(np.float64)
		transform = src.transform
		nodata = src.nodata
	mask = ~np.isfinite(band)
	if nodata is not None and not (isinstance(nodata, float) and math.isnan(nodata)):
		mask |= band == nodata
	return band, transform, meta, mask
