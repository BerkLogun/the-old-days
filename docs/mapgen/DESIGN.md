# Real-world map generator — design and stage contracts

Status: contract for the implementation (v0.1). Owners per module are listed at the end.
Everything below is binding between modules: change it here first, then in code.

## Goal

`OSM + Copernicus DEM → geographic processing → 3D geometry → headless Blender → GLB → Godot`,
fully from the command line, deterministic for the same cached inputs and config.
Output is isolated in `res://generated_maps/<map_id>/`; the playable map
(`game/world/world.tscn`) is never touched.

## Layout

```
tools/mapgen/                 .gdignore (Godot skips it); Python 3.12, venv in .venv/
  map_generator.py            CLI (inspect, download, process, generate, export, validate, build, clean)
  setup_env.sh, requirements.txt
  maps/<map_id>.yaml          one config per map (+ optional <map_id>_area.geojson)
  mapgen/
    common.py                 paths, logging, JSON, atomic_dir, stable_seed, MATERIALS
    meshdata.py               MeshPart, TerrainSampler, GenerationContext
    config.py                 load_config() -> MapConfig
    sources/osm.py, dem.py    fetch + cache
    download.py, inspect_stage.py, process.py
    geometry/terrain.py       DEM -> terrain mesh + TerrainSampler
    geometry/ground.py        roads, intersections, sidewalks+curbs, paths, green/plaza areas (draped)
    geometry/buildings.py     extruded footprints, facade UVs, roofs, collision prisms
    geometry/vegetation.py    trees (OSM natural=tree + seeded procedural in parks)
    geometry/chunks.py        split/merge parts into chunks
    generate.py               orchestrates geometry -> work/<map>/meshes/
    art/paint_textures.py     paints assets/textures/mapgen/T_Map*.png, writes assets/materials/M_Map*.tres
    blender/build_chunk.py    runs INSIDE Blender: chunk npz -> .blend -> .glb
    export.py                 runs Blender headless per chunk, writes map.tscn, runs Godot --import
    validate.py, report.py, preview.py
  tests/                      pytest
  cache/  work/               gitignored
generated_maps/<map_id>/      Godot output (gitignored, reproducible)
tests/mapgen/                 Godot test world, walk/collision probe, screenshot harness
docs/mapgen/                  DESIGN.md, TOOL_EVALUATION.md, reports
```

## Coordinates (all modules)

- Projected CRS from config (default **EPSG:32635**, UTM 35N, metres). İzmir (27.1–27.2°E) is inside zone 35 (24–30°E).
- **Local origin**: config `origin` (lat/lon) or `auto` = centre of the area's bounding box; the projected
  origin is rounded to whole metres → `origin_easting`, `origin_northing`. Deterministic.
- **Vertical origin**: `vertical_origin_m` = DEM height (bilinear) at the origin, rounded to 0.1 m.
  All z are metres above this. Absolute height = z + vertical_origin_m (EGM2008 geoid heights from the DEM).
- Python/Blender local axes: **x = east, y = north, z = up** (metres). Godot: x = east, y = up, z = **south**
  (Blender glTF +Y-up export maps (x, y, z) → (x, z, −y)). **1 m = 1 Godot unit.**
- Network limit: positions travel as signed 16-bit centimetres (±327.67 m per axis,
  `game/network/movement_replicator.gd`). Players must stay inside |x|, |y|, |z| < 327 m of the origin.
  The generator reports areas beyond that (`validate`: warning `network_range`); it never changes networking.

## Chunks

- Square grid anchored at the local origin, `chunk_size` metres (default 128). Chunk `(i, j)` covers
  east ∈ [i·S, (i+1)·S), north ∈ [j·S, (j+1)·S). File stem `chunk_{i}_{j}` (e.g. `chunk_-1_0`).
- Vertices in a chunk file are **chunk-local**: local metric minus (i·S, j·S, 0).
  In Godot the chunk node sits at `(i·S, 0, −j·S)`.
- Terrain and ground surfaces are clipped exactly on chunk borders (shared border vertices, no gaps).
  Buildings and trees go whole into the chunk of their footprint centroid (`MeshPart.chunk_key`).

## Stage 1 — download (`cache/`)

- OSM: one Overpass query per map for the area bbox + max(`margin_m`, `content_margin_m`) (config), saved raw as
  `cache/osm/<map_id>-<sha1(query)[:12]>.json` with a sidecar `.meta.json`
  `{url, query, retrieved_at, osm_base_timestamp (Overpass "osm3s.timestamp_osm_base"), element_count, sha256}`.
  Reused unless `--force`. Mirrors tried in order; generic User-Agent (`common.USER_AGENT`).
- DEM: Copernicus GLO-30 COG tiles from the public AWS bucket
  `https://copernicus-dem-30m.s3.amazonaws.com/Copernicus_DSM_COG_10_N38_00_E027_00_DEM/...tif`,
  read **windowed** (rasterio /vsicurl/) for the area + margin and cached as a small GeoTIFF
  `cache/dem/<dataset>-<bbox hash>.tif` + `.meta.json` (dataset, tile ids, URLs, native resolution, CRS EPSG:4326,
  vertical datum EGM2008, retrieved_at, license/attribution). Source modules are pluggable:
  `sources/dem.py` has a registry `DEM_SOURCES = {"copernicus_glo30": ...}`.
- Building fill sources (only those in `buildings.fill_sources`; registry `sources.FILL_SOURCES`):
  `microsoft` = Microsoft Global ML Building Footprints (`sources/msbuildings.py`). The index
  `https://minedbuildings.z5.web.core.windows.net/global-buildings/dataset-links.csv` lists one gzipped
  GeoJSON-lines file per (region, zoom-9 quadkey); every row for the quadkeys of the OSM bbox is fetched
  (Buca: `Turkey` + `Asia` for `122100310`), the raw tile cached as `cache/msbuildings/<region>_<quadkey>.csv.gz`
  (reused unless `--force`), and the footprints whose bbox meets the OSM bbox are written to
  `cache/msbuildings/<map_id>-<sha1(bbox)[:12]>.geojson` + `.meta.json`
  `{dataset, release (from the URL, e.g. 2026-02-03), index_url, tiles [{region, quadkey, url, bytes, sha256,
  features_in_bbox}], bbox_wsen, feature_count, retrieved_at, sha256, license ODbL-1.0, attribution}`.
  Footprints have no ids: `msft/<sha1 of the WGS84 coordinates at 1e-7°>[:12]` (stable within a release;
  a footprint listed in two regions counts once).
- `--offline`: only the cache, a missing file is a `StageError`.

## Stage 2 — process (`work/<map_id>/processed/`)

`features.json`:
```json
{"crs": "EPSG:32635", "origin": {"lat":..,"lon":..,"easting":..,"northing":..}, "vertical_origin_m": 112.3,
 "area": {"type": "Polygon", "coordinates": [...]},          // local metric: the BUILT extent (core + content margin)
 "core_area": {...}, "content_margin_m": 40,                 // the configured area (stats, map outline)
 "source": {"osm": {...meta...}, "dem": {...meta...}, "microsoft": {...meta...}}, "generated_at": "...",
 "attribution": ["© OpenStreetMap contributors", "<DEM>", "Building footprints © Microsoft ..."],
 "features": [ FEATURE, ... ]}                               // sorted by id
```
FEATURE:
```json
{"id": "way/123", "kind": "building|road|path|area|tree|poi|barrier|water|railway",
 "geometry": {"type": "Polygon|MultiPolygon|LineString|Point", "coordinates": [...]},  // local metric x,y
 "props": {...normalised, see below...},
 "provenance": {"source": "openstreetmap", "osm_type": "way", "osm_id": 123, "tags": {...all original...},
                "retrieved_at": "...", "osm_base_timestamp": "..."},
 "estimated": ["height", ...],                               // props whose value is NOT from the source
 "ground": {"min": .., "mean": .., "max": ..}}               // z from the DEM (local, metres), buildings/areas
```
- Clipped to the built extent `area` (buildings: kept whole if their centroid is inside, else dropped;
  lines/areas: clipped) — see "Content margin" below. Invalid polygons repaired with `shapely.make_valid` (counted in stats);
  unrepairable dropped (counted). Duplicates (same OSM id) and degenerate features (area < 1 m², length < 0.5 m) dropped.
- `props` per kind:
  - building: `building` (type tag), `height`, `min_height`, `levels`, `roof_shape`, `roof_levels`,
    `height_source` ∈ `osm:height`, `osm:building:levels`, `estimated:type_default`, `estimated:global_default`,
    `estimated:fill_small`, `name`, `address`. Fill buildings (see "Building fill") have `provenance.source`
    `microsoft_ml_footprints` and `tags: {}`.
  - road: `highway`, `width`, `width_source` ∈ `osm:width`, `estimated:lanes`, `estimated:class_default`,
    `estimated:fitted_to_buildings`, `lanes`, `oneway`, `surface`, `sidewalk` (both|left|right|no|separate|unknown),
    `layer`, `bridge`, `tunnel`, `name`; fitted roads also `width_left`, `width_right` (surface extent left/right of
    the centreline, sum = `width`), `width_unfitted` + `width_unfitted_source`, `width_fit` (measurements).
  - path: `highway` (footway|path|pedestrian|steps|cycleway|track), `width`, `width_source`, `surface`, `area` (bool).
  - area: `area_type` ∈ park|grass|garden|playground|pitch|parking|plaza|forest|scrub|water|construction|other, `name`.
  - tree: `{}` (point). poi: `amenity`/`shop`/..., `name`.
- Height rule (config `buildings`): `height` tag (metres) → else `levels × level_height + roof_extra` →
  else `default_levels[building_type]` (fallback `default_levels.default`) × level_height. Estimated values are
  listed in `estimated` and never written back as if real.
- `terrain.npz`: `heights` float32 (rows, cols) on a regular **local metric** grid,
  `x0, y0, dx, dy` (cell centres: x = x0 + c·dx, y = y0 + r·dy, r grows **north**), resampled
  bilinearly from the DEM at its native spacing (~30 m; no fake detail) **after the ground filter** (v0.3);
  `dsm` float32 = the same grid from the unfiltered DEM (diagnostics, not used by generate). `terrain.json`:
  dataset, native resolution (arc-seconds and metres), source CRS, target CRS, vertical datum, nodata handling,
  min/max, `vertical_origin_m`, `ground_filter` (method, why, parameters, lowered mean/max, raised max, cells
  lowered > 1 m).
- **Ground filter** (v0.3, `geometry/terrain.ground_filter`, called by process on the native raster after nodata
  fill): Copernicus GLO-30 is a DSM, so roofs and tree crowns raise cells by metres, and the cubic surface through
  those cells drew bumps, ramps and facets between streets. Grey morphological opening with a disc of
  `GROUND_OPENING_RADIUS_M` = 45 m (removes raised blobs narrower than ~90 m: blocks of flats, tree clumps) then a
  Gaussian of `GROUND_SMOOTH_SIGMA_M` = 25 m (removes the opening's kinks and per-cell noise); the raster is padded
  by odd reflection first, so planes stay planes to the edge. Measured on the Atatürk area (raw DSM → ground
  model): building sites > 1.5 m above the roads within 40 m 150 → 47 (max 4.97 → 4.26 m), road cross-slope p95
  9.2° → 6.1° (max 19.8° → 12.1°), 4 m-grid slope p95 12.6° → 8.2° (max 26.7° → 14.3°), curvature (Laplacian) p99
  0.36 → 0.06; mean lowering 0.79 m, max 9.65 m; the foot of steep slopes is rounded up by ≤ 4.1 m. Radii 30–75 m
  and sigmas 15–30 m were compared; smaller radii leave block bumps, larger ones flatten real spurs. FABDEM
  (bare-earth Copernicus) is CC BY-NC-SA 4.0 (non-commercial) and is **not** used.
- `stats.json`: counts per kind, repaired/dropped/estimated counts, warnings; `content` (core vs band:
  areas, buildings count/m²/by source, road and path length) and `building_fill` (per source: candidates, added,
  added_m2, clipped, rejected by reason, small_or_in_green, the filter values).

### Content margin (v0.3)

The configured area of a real map follows administrative lines, which run along street centrelines; clipping
to it halved the boundary streets and dropped the buildings across them. So process builds everything for
`area` = the configured area grown by `area.content_margin_m` (default 40 m, round joins, holes left after
growing filled — an enclave surrounded by content is not a hole in the ground) and keeps the configured
area as `core_area`. Roads, paths and areas are clipped to `area`, buildings kept whole if their centroid is
in it; the terrain grid is `area` bounds + `margin_m`. Generate, export and the ground stage use `area` (the
built extent) unchanged; stats (`content`), validate's `crs` check (configured polygon vs `core_area`, and
`area` = `core_area` grown by the margin), the minimap outline and the preview's dark outline use `core_area`.
`content_margin_m` <= 60 (the DEM window is the area bbox + `margin_m` + 100 m); the OSM / Microsoft
downloads cover max(`margin_m`, `content_margin_m`). Maps processed before v0.3 have no `core_area`:
readers fall back to `area`.

### Building fill (v0.3)

`buildings.fill_sources: [microsoft]` adds footprints OSM lacks; OSM stays primary (`process.fill_buildings`,
after all OSM features, before the road-width fit so fill buildings count as facades). Candidates (sorted by
id, centroid in `area`) are rejected, in this order, for: confidence < `fill_min_confidence` (unknown passes);
area < `fill_min_area_m2` (12); > `fill_max_osm_overlap` (0.2) under OSM buildings; > `fill_max_road_overlap`
(0.25) inside the minimum road corridor (included, non-tunnel road centrelines buffered by
`roads.min_width_m / 2 + roads.building_clearance_m` = 1.7 m: a detection across a street is a merged blob or
a false positive); > `fill_max_area_overlap` (0.5) inside pitch/playground/water/parking areas; >
`fill_max_osm_overlap` under fill footprints accepted before it. A survivor is clipped off OSM buildings, the
corridor and earlier fill footprints, opened by 0.4 m (no slivers), parts < the minimum area dropped; rejected
(`clipped_away`) if it lost > 50 %. Props: the `building=yes` height rule (global default), except footprints
< 50 m² or with the centroid in a park/garden/grass/playground: one storey (`default_levels.kiosk`,
`height_source: estimated:fill_small`; around İzmir OSM buildings < 50 m² tagged with levels have median 1).
Always `estimated: [height, levels]`. Provenance: `{source: microsoft_ml_footprints, dataset, release, region,
quadkey, confidence, source_height_m (null: the dataset says -1 = unknown), retrieved_at, license: ODbL-1.0,
tags: {}, footprint: {source_area_m2, clipped_m2, clipped_by: [osm_buildings|road_corridor|fill_buildings]}}`.
The source's attribution goes into `features.json` `attribution` (export copies it to map.json, the minimap
names it). Deterministic: the result does not depend on the input order (tested).

### Building heights: sources evaluated (v0.3, not adopted)

Heights stay the OSM tags or the default rule. Evaluated against 802 OSM buildings with `building:levels` in
38.33–38.48 N, 27.05–27.27 E (Overpass, 2026-12-11): for buildings <= 8 storeys (n = 529) the type defaults
have MAE 1.53 storeys (55 % within ±1); GHSL GHS-BUILT-H R2023A ANBH (JRC, 100 m / 3″ average net building
height, CC BY 4.0, tile R6_C21 12 MB) rounded to 3 m storeys has MAE 1.83–1.86 (46–48 % within ±1;
correlation with the true levels 0.16), on residential types 1.83–1.93 vs 1.56. A footprint-area model
(r = 0.36) ties the defaults on a held-out half (MAE 1.54 vs 1.54). The İzmir open data portal has no
per-building height or floor data for Buca (only per-district floor-count histograms, CC BY: Buca 57,628
buildings, 4 storeys most common at 23.8 %, mean 3.24; and building counts per mahalle: Atatürk 1,425
"yapı"). Overture buildings would need duckdb/pyarrow (not installed); in Turkey its heights come mainly from
OSM, so they add little over the OSM tags already used.

## Stage 3 — generate (`work/<map_id>/meshes/`)

Builders take a `GenerationContext` and return `list[MeshPart]` (see `meshdata.py`). Then
`chunks.py` clips/merges them into chunks.

- Terrain: bicubic/bilinear interpolation of `heights` onto a grid of `terrain.mesh_resolution_m`
  (default 8 m; the ground-filtered DEM is smooth), optional decimation of flat areas (`terrain.simplify_tolerance_m`). `TerrainSampler.height_at`
  must reproduce the drawn surface exactly (same triangles). Collision: `TerrainCollision`
  (same or coarser grid). The terrain covers the area bbox (+ margin).
- Ground surfaces (roads, sidewalks, paths, green, plaza) are 2D polygons draped on the terrain:
  split along the terrain triangles (so they follow it exactly) and lifted by a small offset
  (`roads.surface_offset_m`, default 0.03 m; areas 0.02 m). Roads: each centreline buffered by width/2
  (flat caps), all unioned → intersections without gaps. Sidewalks (estimated, never claimed as OSM):
  ring of `sidewalk_width_m` around roads where `sidewalk` ≠ no, minus buildings, raised by `curb_height_m`
  (≤ 0.10 m so the player capsule steps up) with vertical curb faces (`M_MapCurb`) and its own collision.
- Buildings: walls extruded from the real footprint (holes included) from `ground.min − foundation_m`
  to `ground.mean + height`; flat roof (+ low parapet) triangulated with constrained Delaunay;
  facade UVs per wall bay into the `T_MapFacade` atlas (see art); collision = plain prism (no bays) in `BuildingCollision`.
- Every part keeps `feature_ids` so chunk metadata can list what is where.

`meshes/manifest.json`:
```json
{"map_id": "...", "chunk_size": 128, "vertical_origin_m": .., "origin": {...},
 "bounds": {"min": [x,y,z], "max": [x,y,z]},
 "spawn_points": [[x, y, z, yaw_radians], ...],              // local metric, on a road/sidewalk, >= 4
 "chunks": [{"i": 0, "j": 0, "file": "chunk_0_0.npz",
             "objects": [{"name": "Terrain", "collision": false, "materials": ["M_MapTerrain"],
                          "vertices": 123, "triangles": 200, "feature_ids": [...]}, ...]}],
 "stats": {...}, "warnings": [...]}
```
`chunk_i_j.npz` keys per object `NAME`: `NAME/v` float32 (N,3) chunk-local, `NAME/f` int32 (M,3),
and for render objects `NAME/uv` float32 (N,2), `NAME/m` int16 (M,) material index into the
manifest's `materials` list for that object. Collision objects have no uv/m.

## Stage 4 — export (`generated_maps/<map_id>/`, atomic)

- Blender 5.3 headless (`blender -b --factory-startup --python mapgen/blender/build_chunk.py -- <npz> <manifest> <chunk> <out.glb> <out.blend>`):
  one Blender object per manifest object; collision objects named `<Name>-colonly`
  (Godot imports a trimesh `StaticBody3D`, not drawn); Blender materials named exactly as the game
  materials (`M_Map*`, viewport colour only — `assets/import/model_post_import.gd` swaps them for
  `assets/materials/M_Map*.tres`). glTF options as `assets/source/scripts/export_all.py`
  (GLB, +Y up, no images, no cameras/lights, no animations). `.blend` files stay in `work/<map>/blender/`
  (generated, never hand-edited; hand-authored assets under `assets/source/` are untouched).
- Output (built in a temp dir, swapped in by `common.atomic_dir`):
  ```
  generated_maps/<map_id>/
    chunks/chunk_i_j.glb
    map.tscn        root "GeneratedMap" (Node3D): Chunks/chunk_i_j (GLB instances at (i·S, 0, −j·S)),
                    SpawnPoints/Spawn1..N (Marker3D), metadata (set via [node] metadata/...)
    map.json        CRS, origin, vertical origin, chunk size, bounds, sources + attribution, counts, file hashes
    features.json   per-feature provenance + chunk + estimated flags (copied/condensed from processed)
    minimap.png     the in-game map (M key, game/ui/map_view.gd): top-down, north up, from the processed
                    features (mapgen/minimap.py; 0.5 m/px, coarser in 0.05 steps so no side > 2048 px)
    minimap.json    image size, metres_per_pixel, world_rect {x_min, x_max, z_min, z_max} (Godot; image
                    right = +x, down = +z, up = north = −z), map_id, title, attribution, street labels
    report.json, report.md, preview_source.png, preview_generated.png   (written by validate)
  ```
- Then `Godot --headless --path <project> --import` (unless `--no-godot-import`).

## Stage 5 — validate

Python checks (`validate.py`) + an optional headless Godot probe (`tests/mapgen/map_probe.gd`):
CRS, bounds inside area, unit scale, invalid/missing geometry, footprint integrity (generated vs source area),
road connectivity (components source vs generated), terrain alignment (building bases/roads vs sampler),
mesh validity (NaN, degenerate, index range), materials (each has a `.tres`), collision present per chunk,
GLB integrity (parse header + JSON chunk, nodes/meshes/materials as manifest), output consistency (hashes).
Godot probe: map.tscn loads, colliders exist, downward raycasts hit ground over roads/sidewalks/terrain,
materials are retro ShaderMaterials. Report (`report.json` + `report.md`) with the counts from the brief.

## Materials and textures (game assets, shared by all maps)

`common.MATERIALS` lists them. Textures in `assets/textures/mapgen/T_Map*.png` (power of two, ≤ 256 px,
mipmaps on, lossless import), materials in `assets/materials/M_Map*.tres` using `shaders/retro_world.gdshader`
(world-projected, `meters_per_tile`) or `shaders/retro_model.gdshader` (facade/tree atlas UVs). Painted by
`mapgen/art/paint_textures.py` (numpy, deterministic, palette matched to the existing T_Street/T_Plaster/T_Facade).
No photographic textures. No shader changes.

## Determinism

Same cache + same config ⇒ byte-identical `processed/` and `meshes/`; GLBs compared by mesh content.
All randomness via `common.stable_seed(map_seed, feature_id, ...)`; features sorted by id; no `hash()`, no set ordering in outputs.

## Ownership (v0.1 build)

| Area | Files |
|---|---|
| Contract, CLI, common, meshdata | `DESIGN.md`, `map_generator.py`, `common.py`, `meshdata.py` (lead) |
| Tool research | `docs/mapgen/TOOL_EVALUATION.md` |
| Data | `config.py`, `sources/*`, `download.py`, `inspect_stage.py`, `process.py`, `maps/*.yaml` |
| Terrain + ground + chunks | `geometry/terrain.py`, `geometry/ground.py`, `geometry/chunks.py`, `generate.py` |
| Buildings + art | `geometry/buildings.py`, `geometry/vegetation.py`, `art/paint_textures.py`, `assets/textures/mapgen/`, `assets/materials/M_Map*.tres` |
| Blender export | `blender/build_chunk.py`, `export.py` |
| Godot integration | `tests/mapgen/*`, the `Main.world_scene` hook in `game/core/main.gd` |
| Validation + report | `validate.py`, `report.py`, `preview.py` |

## Config schema (`maps/<map_id>.yaml`)

`config.load_config(path)` returns a `MapConfig` dataclass; nested sections are dataclasses with
exactly these attribute names (`cfg.roads.sidewalk_width_m`, ...). Unknown keys are an error;
missing keys take these defaults. `cfg.path` is the YAML path, `cfg.raw` the parsed dict,
`cfg.config_sha256` its hash (goes into provenance).

```yaml
map_id: buca_prototype            # [a-z0-9_]+, names work/ and generated_maps/ dirs
title: "Buca — <street> prototype"
seed: 1                           # all procedural choices derive from this
area:                             # exactly one of bbox / polygon / polygon_file
  bbox: {south: 38.38, west: 27.18, north: 38.382, east: 27.183}   # WGS84 degrees
  # polygon: [[lon, lat], ...]    # WGS84 ring
  # polygon_file: buca_ataturk_area.geojson   (relative to the yaml)
  margin_m: 40                    # extra data fetched around the area (terrain, clipping context)
  content_margin_m: 40            # everything is built this far past the area (<= 60); the area stays the "core"
crs: EPSG:32635
origin: auto                      # or {lat: .., lon: ..}
chunk_size_m: 128
sources:
  osm: {endpoints: ["https://overpass-api.de/api/interpreter", "https://overpass.kumi.systems/api/interpreter"], timeout_s: 120}
  dem: {source: copernicus_glo30}
terrain:
  mesh_resolution_m: 8.0         # smooth ground model: 8 m deviates <= 6.6 cm from the cubic surface
  simplify_tolerance_m: 0.0       # 0 = keep the full grid
  collision_resolution_m: 8.0
  skirt_depth_m: 2.0              # vertical skirt on the outer edge of the map
buildings:
  level_height_m: 3.0
  roof_extra_m: 0.6               # parapet / roof slab above the last level
  foundation_m: 0.5               # walls reach this far below the lowest ground point
  min_height_m: 2.5
  default_levels: {default: 4, apartments: 5, residential: 4, house: 2, detached: 2, commercial: 3, retail: 2,
                   school: 3, mosque: 3, garage: 1, garages: 1, shed: 1, roof: 1, kiosk: 1, construction: 4}
  facade_bay_m: 3.0
  fill_sources: []                # [microsoft]: Microsoft ML footprints where OSM has none ("Building fill")
  fill_min_confidence: 0.0        # Microsoft confidence (-1 = unknown passes)
  fill_min_area_m2: 12.0
  fill_max_osm_overlap: 0.2       # shares 0..1 of the candidate footprint
  fill_max_road_overlap: 0.25
  fill_max_area_overlap: 0.5
roads:
  widths_m: {motorway: 14, trunk: 12, primary: 12, secondary: 10, tertiary: 8, residential: 6.5,
             unclassified: 6, living_street: 5, service: 4, pedestrian: 6, footway: 2, path: 1.5,
             steps: 2, cycleway: 2, track: 3}
  lane_width_m: 3.0
  sidewalk_width_m: 2.0
  curb_height_m: 0.10
  surface_offset_m: 0.03
  include: [motorway, trunk, primary, secondary, tertiary, residential, unclassified, living_street,
            service, pedestrian, footway, path, steps, cycleway, track]
  fit_to_buildings: true          # fit estimated widths to the street space + clip estimated surfaces at facades
  min_width_m: 3.0                # a fitted road is never narrower (a car-width lane)
  building_clearance_m: 0.2       # gap kept between an estimated road/path surface and a facade
  fit_sidewalk_min_m: 1.0         # room kept for each sidewalk before the road keeps its estimated width
green:
  include: [park, grass, garden, playground, pitch, forest, scrub]
vegetation:
  osm_trees: true
  park_tree_spacing_m: 9.0        # 0 disables procedural trees
export:
  godot_import: true

## Implementation notes (v0.1, as built — these refine the contract above)

- Spawn points in `meshes/manifest.json`: `[x, y, z, heading]`, heading counter-clockwise from east
  (`atan2(dy, dx)`), z = walkable surface. Godot yaw = heading − π/2; markers sit 0.1 m above the surface.
- `processed/`: lines clipped into pieces stay one feature (MultiLineString). `generated_at` = newest source
  `retrieved_at` (so reruns are byte-identical). `terrain.npz` heights are local z at the DEM's native spacing
  (dx ≠ dy). Water polygons are `area` with `area_type: water`; `kind: water` is waterway lines only;
  pedestrian highway polygons are `path` with `area: true`. `stats.json` lists `overlapping_buildings`
  (source footprints that overlap; kept as mapped). npz files are written with fixed zip timestamps
  (`process.write_npz`, chunks' own writer) — never `np.savez` (wall-clock timestamps).
- Height rule: type/global defaults are levels × level_height (no roof_extra); levels-derived heights add
  roof_extra. Unknown `sidewalk` tag = both sides for trunk…residential (+ `_link`), a module constant in ground.py.
- `generate` exposes `ctx.ground_layers` (shapely: roads, sidewalks, pedestrian, paths, plazas, green,
  buildings, road_lines) to the building/vegetation builders. Layer priority roads > sidewalks > pedestrian/paths
  > plazas/parking > green; lower layers have the higher ones (and buildings) subtracted. Plazas/parking go into
  the `Paths` object. Faces < 1e-6 m² are dropped after welding. Terrain simplification is uniform coarsening
  (no chunk-border cracks); collision grid is refined until it deviates ≤ 0.05 m from the render surface.
- Buildings: balcony bays get a 1 m balcony box; exposed basement storeys where the ground drops ≥ 2 m;
  rooftop solar heaters (decoration). Trees (v0.3) are one `Trees` and one `TreesLod` part per tree (anchor =
  trunk) and one `TreeCollision` part per chunk.
- Trees (v0.3, `geometry/vegetation.py` docstring has the details): species plane (broadleaf), olive, pine
  (umbrella) and cypress, each a closed low-poly crown (shared vertices, outward faces) with the trunk running into
  it — the v0.2 trees were 2–3 separate lumps with see-through gaps, flat-shaded, small crowns on a 9 m grid.
  Triangles: plane 98, olive 100, pine 96, cypress 58 (stand-in 26 / 16). Procedural trees (ids
  `procedural/tree/<n>`, `placement` park | alley | street, never claimed as OSM): park interior on the jittered
  grid, species by 36 m grove; alleys along footways inside parks every 10 m; street trees only on the sidewalks of
  trunk/primary/secondary/tertiary roads (half of the 45 m runs) and along streets bordering a park. Spawn points
  keep `SPAWN_TREE_CLEARANCE_M` (1.5 m) from trunks.
- Export writes a `.glb.import` per chunk (`generate_lods=false`: an LOD of the terrain would poke through
  roads 3 cm above it). `features.json` lists `chunks` (a clipped feature spans several), not `chunk`.
  `map.json` `files` = sha256 per output file (relative paths, excluding itself and `.import` files).
- Validate keeps determinism hashes in `work/<map>/validate/hashes.json` (export replaces the output dir).
  A footprint mismatch explained by overlapping source footprints is a warning, not a failure.
- Roads vs buildings (v0.2). Estimated widths must yield to the real footprints:
  - process (`process.fit_road_widths`): for every drawn road whose width is estimated (never `osm:width`), the
    centreline is sampled every 1 m and a perpendicular ray per side finds the nearest solid footprint; a side's
    clearance is the 10th percentile of its samples (open if fewer than 10 % of the samples see a footprint within
    reach). Canopies (`building=roof|carport`), raised parts (`min_height > 0`) and footprints the centreline itself
    runs through for >= 1 m (passages / covered ways / mapping errors) are ignored. `process.fit_sides` turns the
    two clearances (minus `building_clearance_m`) into the surface's extent left and right of the centreline:
    (1) >= `min_width_m`; (2) `fit_sidewalk_min_m` kept on each sidewalk side; (3) the estimated width, centred
    unless a side lacks room - then it shifts into the free side (OSM centrelines are often off-centre between
    the facades). Never wider than the estimate; each side >= 0.5 m so the centreline stays covered; 5 cm steps.
    Roads whose surface changes (narrowed or only shifted) get `width_source: estimated:fitted_to_buildings` plus
    `width_left/right`, `width_unfitted(_source)`, `width_fit {clearance_left_m, clearance_right_m, percentile,
    samples, ...}`; `stats.json` `roads.width_fit` counts them.
  - ground: roads with `width_left/right` are drawn asymmetrically (single-sided buffers; shared ends get a disc
    across the band). After the union, the estimated road and path surfaces lose the solid footprints buffered by
    `building_clearance_m` (detached specks < 1 m² dropped); real shapes (osm:width, mapped polygons) lose only
    what lies inside a footprint (a real width overlapping a footprint is a source conflict: validate warns).
    Sidewalks: the band, plus every gap of <= 1.5 m between band and facade (closing of band + facades), minus
    roads and solid footprints; pieces narrower than 0.3 m are dropped (a 0.2 m road-to-wall gap stays terrain);
    no curb face where a sidewalk meets a wall. `ground_layers.solid_buildings` = footprints that cut surfaces.
    `fit_to_buildings: false` restores the v0.1 behaviour (symmetric widths, no clipping, no wall fill).
  - buildings: wall quads hidden by an adjoining solid building are not drawn (render mesh only; the collision
    prism keeps every wall): every sample point 0.3 m in front of the bay lies in a neighbour whose walls span the
    quad's height. Touching/overlapping neighbours (<= 0.05 m) hide it from both sides; across a slit up to
    0.3 m only the building with the larger id drops its wall. Balcony boxes that would intersect a building
    (or the own footprint) or hang < 2.5 m above the ground under them where they reach over a road, sidewalk,
    path or plaza become a plain window module. Stats: `party_wall_triangles_removed`, `balconies`,
    `balconies_dropped_blocked`, `balconies_dropped_low`.
  - validate `road_building_overlap`: generated Roads + Paths + Sidewalks surface inside source footprints
    (canopies/raised parts/passages excluded) - FAIL if any building has > 0.5 m² not explained by a real mapped
    shape, WARN for source conflicts. Validate matches manifest objects by `kind` (cells `Kind_a_b`).

## Rendering (v0.2: cells, far building LODs, draw distance)

Binding for generate/export/validate and the Godot side; measured in `docs/mapgen/perf/` (`tests/mapgen/map_bench.gd`).

- **Object kinds and render cells.** `meshdata.RENDER_OBJECTS` / `COLLISION_OBJECTS` are object *kinds*. Kinds in
  `geometry/lod.py CELL_SIZES` (`Buildings` 64 m, `BuildingsLod` 64 m, `Trees` 64 m, `TreesLod` 64 m; each divides `chunk_size`, and
  a `BuildingsLod` cell holds whole `Buildings` cells) are split inside each chunk into square cells: object
  `"<Kind>_<a>_<b>"` holds cell (a, b) = (east, north) index from the chunk's south-west corner. Other kinds stay
  one object per chunk named after the kind. Every manifest object entry has `"kind"`; cell objects also
  `"cell": [a, b]`. The manifest has `"cell_sizes"` and `"render"` (below). npz keys and GLB node names are the
  object names, as before. A part goes whole into the cell of its `MeshPart.anchor` (building: footprint centroid,
  the point that also picks its chunk; clamped into the chunk); a part without anchor is split into connected
  pieces, each into the cell of its bounding-box centre (trees). Collision objects are never split.
- **BuildingsLod** (geometry/lod.py, from the processed building features + `ctx.terrain` through
  `buildings.make_plan`, so heights, colours, bays and storeys equal the detailed mesh): per building one quad per
  footprint edge and storey group (ground floor stretched over the foundation; upper storeys in groups of <= 6;
  parapet band), a flat roof at `z_top` (`M_MapRoof`); canopies only their roof slab. Walls use `M_MapFacadeFar`
  (retro_model, `T_MapFacadeFar`: 256 px, one band of 8 storey rows of 8 px per plaster colour, 32 bays of 8 px,
  u wraps; painted from the facade atlas by `paint_textures.paint_facade_far`). ~28 triangles a building
  (detailed: ~335). No collision twin; validate excludes it from roofs/footprints/heights (it matches by kind).
- **map.tscn** root carries `script = res://game/world/generated_map.gd` and `metadata/render`
  (= manifest `render` + `cells`). At `_ready` the script, per chunk: turns shadow casting off for the kinds in
  `no_shadow` (Terrain, Roads, Sidewalks, Paths, Green, BuildingsLod); gives every `BuildingsLod_a_b`
  `visibility_range_begin = lod_distance_m` (110), `end = draw_distance_m` (260), margins `lod_margin_m` (8, hysteresis);
  makes every `Buildings_a_b` a visibility child (`visibility_parent`) of its far cell, so exactly one of the two is
  drawn (hierarchical LOD; distances are from the far cell's AABB centre); gives `TreesLod_a_b`
  `begin = tree_lod_distance_m` (90), `end = tree_distance_m` (220) and makes `Trees_a_b` its visibility child
  (v0.3; without a TreesLod cell `Trees_a_b` gets `end = tree_distance_m`). The detailed trees cast no shadow: a
  shadow-only copy of the cell's stand-ins (`TreesShadow_a_b`, created at `_ready`, `end = tree_lod_distance_m`)
  casts it — the stand-in lies inside the tree, so it never shades the tree's own surface, and a park view's
  shadow pass drops from ~100k to ~20k primitives. `camera_far` (`camera_far_m`, 300) is the far plane a camera showing the map should use
  (`tests/mapgen/generated_map_loader.gd` applies it). `configure(extra)` re-applies with overrides (tests' overview
  cameras). Old map.tscn files without the script still load (the test loader attaches it).
- Why these numbers: the afternoon fog (exponential, density 0.014) leaves `exp(-0.014 d)` of a surface's colour:
  6 % at 200 m, 2.6 % at 260 m — under one step of the 32-level retro colour. With 64 m cells (half diagonal 45 m)
  the far LOD is never closer than ~65 m, where the fog already covers ~60 %.
- Trees v0.3, measured (map_bench, scratch Atatürk build, same data; v0.2 trees and 4 m terrain → v0.3 trees,
  TreesLod at 90 m and the 8 m terrain): 32 town views 110 → 128 draw calls, 93k → 54k primitives (+26k → +34k
  shadow), frame 1.62 → 1.88 ms; 8 park views 82 → 114 draw calls, 82k → 62k primitives (+30k → +18k shadow),
  frame 1.61 → 1.86 ms; video memory 55.5 → 65.5 MiB; 980 → 1948 trees. Without the stand-ins a park view drew
  240–285k primitives. The draw calls are the per-cell TreesLod/TreesShadow objects.
- Not used: Godot occlusion culling (OccluderInstance3D/ArrayOccluder3D per building prism, `use_occlusion_culling`
  on the game SubViewport) — measured on buca_ataturk in the Compatibility renderer: no fewer objects drawn with
  per-building occluders and +0.1 ms CPU, so dropped. Mesh auto-LOD (`generate_lods`) stays off (terrain LOD
  would poke through the roads).
