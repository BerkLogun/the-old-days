"""Stage 1 — download: OSM (Overpass) + DEM into tools/mapgen/cache/ (DESIGN.md "Stage 1").

One Overpass query per map; reused unless --force. --offline never touches the
network and fails (StageError) when something is not cached.
"""

from __future__ import annotations

from .common import log
from .sources import dem, osm


def run(cfg, force: bool = False, offline: bool = False) -> dict:
	query = osm.query_for(cfg)
	json_path, meta_path = osm.cache_paths(cfg.map_id, query)
	osm_meta = osm.fetch_to_cache(json_path, meta_path, query, cfg.sources.osm.endpoints,
		cfg.sources.osm.timeout_s, force=force, offline=offline)
	source = dem.get_source(cfg.sources.dem.source)
	tif, dem_meta = source.fetch(dem.dem_bbox_for(cfg), force=force, offline=offline)
	log.info("download: OSM %d elements (base %s), DEM %s %s px at %s arcsec",
		osm_meta["element_count"], osm_meta.get("osm_base_timestamp"), dem_meta["dataset"],
		"x".join(str(v) for v in dem_meta["shape"]), dem_meta["native_resolution_arcsec"])
	return {"osm": {"path": str(json_path), "meta": osm_meta}, "dem": {"path": str(tif), "meta": dem_meta}}
