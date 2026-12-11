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

- OSM: one Overpass query per map for the area bbox + `margin_m` (config), saved raw as
  `cache/osm/<map_id>-<sha1(query)[:12]>.json` with a sidecar `.meta.json`
  `{url, query, retrieved_at, osm_base_timestamp (Overpass "osm3s.timestamp_osm_base"), element_count, sha256}`.
  Reused unless `--force`. Mirrors tried in order; generic User-Agent (`common.USER_AGENT`).
- DEM: Copernicus GLO-30 COG tiles from the public AWS bucket
  `https://copernicus-dem-30m.s3.amazonaws.com/Copernicus_DSM_COG_10_N38_00_E027_00_DEM/...tif`,
  read **windowed** (rasterio /vsicurl/) for the area + margin and cached as a small GeoTIFF
  `cache/dem/<dataset>-<bbox hash>.tif` + `.meta.json` (dataset, tile ids, URLs, native resolution, CRS EPSG:4326,
  vertical datum EGM2008, retrieved_at, license/attribution). Source modules are pluggable:
  `sources/dem.py` has a registry `DEM_SOURCES = {"copernicus_glo30": ...}`.
- `--offline`: only the cache, a missing file is a `StageError`.

## Stage 2 — process (`work/<map_id>/processed/`)

`features.json`:
```json
{"crs": "EPSG:32635", "origin": {"lat":..,"lon":..,"easting":..,"northing":..}, "vertical_origin_m": 112.3,
 "area": {"type": "Polygon", "coordinates": [...]},          // local metric
 "source": {"osm": {...meta...}, "dem": {...meta...}}, "generated_at": "...",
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
- Clipped to the map area (buildings: kept whole if their centroid is inside, else dropped;
  lines/areas: clipped). Invalid polygons repaired with `shapely.make_valid` (counted in stats);
  unrepairable dropped (counted). Duplicates (same OSM id) and degenerate features (area < 1 m², length < 0.5 m) dropped.
- `props` per kind:
  - building: `building` (type tag), `height`, `min_height`, `levels`, `roof_shape`, `roof_levels`,
    `height_source` ∈ `osm:height`, `osm:building:levels`, `estimated:type_default`, `estimated:global_default`,
    `name`, `address`.
  - road: `highway`, `width`, `width_source` ∈ `osm:width`, `estimated:lanes`, `estimated:class_default`,
    `lanes`, `oneway`, `surface`, `sidewalk` (both|left|right|no|separate|unknown), `layer`, `bridge`, `tunnel`, `name`.
  - path: `highway` (footway|path|pedestrian|steps|cycleway|track), `width`, `width_source`, `surface`, `area` (bool).
  - area: `area_type` ∈ park|grass|garden|playground|pitch|parking|plaza|forest|scrub|water|construction|other, `name`.
  - tree: `{}` (point). poi: `amenity`/`shop`/..., `name`.
- Height rule (config `buildings`): `height` tag (metres) → else `levels × level_height + roof_extra` →
  else `default_levels[building_type]` (fallback `default_levels.default`) × level_height. Estimated values are
  listed in `estimated` and never written back as if real.
- `terrain.npz`: `heights` float32 (rows, cols) on a regular **local metric** grid,
  `x0, y0, dx, dy` (cell centres: x = x0 + c·dx, y = y0 + r·dy, r grows **north**), resampled
  bilinearly from the DEM at its native spacing (~30 m; no fake detail). `terrain.json`: dataset,
  native resolution (arc-seconds and metres), source CRS, target CRS, vertical datum, nodata handling,
  min/max, `vertical_origin_m`.
- `stats.json`: counts per kind, repaired/dropped/estimated counts, warnings.

## Stage 3 — generate (`work/<map_id>/meshes/`)

Builders take a `GenerationContext` and return `list[MeshPart]` (see `meshdata.py`). Then
`chunks.py` clips/merges them into chunks.

- Terrain: bicubic/bilinear interpolation of `heights` onto a grid of `terrain.mesh_resolution_m`
  (default 4 m), optional decimation of flat areas (`terrain.simplify_tolerance_m`). `TerrainSampler.height_at`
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
crs: EPSG:32635
origin: auto                      # or {lat: .., lon: ..}
chunk_size_m: 128
sources:
  osm: {endpoints: ["https://overpass-api.de/api/interpreter", "https://overpass.kumi.systems/api/interpreter"], timeout_s: 120}
  dem: {source: copernicus_glo30}
terrain:
  mesh_resolution_m: 4.0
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
  rooftop solar heaters (decoration). Trees are one `Trees`/`TreeCollision` part per chunk.
- Export writes a `.glb.import` per chunk (`generate_lods=false`: an LOD of the terrain would poke through
  roads 3 cm above it). `features.json` lists `chunks` (a clipped feature spans several), not `chunk`.
  `map.json` `files` = sha256 per output file (relative paths, excluding itself and `.import` files).
- Validate keeps determinism hashes in `work/<map>/validate/hashes.json` (export replaces the output dir).
  A footprint mismatch explained by overlapping source footprints is a warning, not a failure.
