# Real-world map generator — report (2026-12-11)

Branch `feature/real-world-mapgen`. Usage: `tools/mapgen/README.md`. Design and file formats:
`docs/mapgen/DESIGN.md`. Validation reports (snapshots): `docs/mapgen/reports/`.

**Implemented and verified:** the whole pipeline OSM + Copernicus DEM → processing → 3D geometry →
headless Blender → GLB → Godot, unattended, from one command, deterministic, with validation, previews
and a Godot test world. The Phase 1 street prototype passes every acceptance criterion; the full
Atatürk Mahallesi + Hasanağa Parkı area was then generated with the same pipeline and config schema.
**Not done:** integration into the playable game (needs your approval and a network-range decision,
below), pitched roofs, bare-earth terrain.

![Prototype: source data (left) and generated meshes (right)](reports/buca_prototype_preview_compare.png)

| Prototype in the game (retro view) | |
|---|---|
| ![](screenshots/prototype/spawn_1.png) | ![](screenshots/prototype/spawn_3.png) |
| ![](screenshots/prototype/spawn_5.png) | ![](screenshots/prototype/overview_low.png) |

## 1. Existing tools evaluated

MOSAIQ OSM VR, gen-map, BlenderGIS, Blosm (plus one-line notes on OSM2World, osmnx, ilu and others):
`docs/mapgen/TOOL_EVALUATION.md`. In short: MOSAIQ (Apache-2.0) has no DEM, no roofs, no GLB, no CLI;
gen-map is a closed web app (source repo 404); BlenderGIS (GPL-3) is UI-operator driven, flat extrusions
only, has open Blender 5.x bugs; Blosm (GPL-3, most capable) has no GLB path, no documented CLI, Pro
features are paid, tested to Blender 5.2. None of the add-ons was run on Blender 5.3 (unverified).

## 2. Selected tools and why

None of the four as a dependency: none is unattended, deterministic and provenance-preserving, and
GPL code may not be copied into the project. Ideas reused (no code): tag-driven road/sidewalk rules
(MOSAIQ), Copernicus GLO-30 as the DEM (gen-map, ilu). The core is plain Python on standard geospatial
libraries; Blender is used headless only to build the scene and export GLB, as the existing asset
pipeline does.

## 3. Dependencies introduced

All in a project-local venv (`tools/mapgen/.venv`, created by `tools/mapgen/setup_env.sh`, pinned in
`tools/mapgen/requirements.txt`): numpy 2.5.5, shapely 2.2.0 (GEOS 3.14, constrained Delaunay),
pyproj 3.8.0, rasterio 1.5.2 (bundles GDAL 3.12), scipy 1.18.1, PyYAML 6.0.4, requests 2.34.2,
Pillow 13.0.0, pytest 9.2.0. GeoPandas, Fiona, osmnx and matplotlib were not needed. Nothing is added to
the game or to Blender. External services: Overpass API (OSM) and the public Copernicus DEM bucket on
AWS, only during `download`, with a generic User-Agent.

## 4. New scripts and modules

| Where | What |
|---|---|
| `tools/mapgen/map_generator.py` | CLI: inspect, download, process, generate, export, validate, build, clean |
| `tools/mapgen/mapgen/common.py`, `meshdata.py`, `config.py` | paths, atomic output, seeds, mesh contract, YAML config |
| `mapgen/sources/osm.py`, `sources/dem.py`, `download.py`, `inspect_stage.py`, `process.py` | fetch + cache, multipolygon assembly, repair, projection, normalisation, height/width rules, DEM grid |
| `mapgen/geometry/terrain.py`, `ground.py`, `chunks.py`, `generate.py` | terrain + sampler, draped roads/sidewalks/curbs/paths/green, chunking |
| `mapgen/geometry/buildings.py`, `vegetation.py`, `art/paint_textures.py` | footprint buildings with facade bays, trees, textures/materials |
| `mapgen/blender/build_chunk.py`, `export.py` | headless Blender → `.blend` + GLB, `map.tscn`, `map.json`, `features.json`, Godot import |
| `mapgen/validate.py`, `report.py`, `preview.py` | 18 checks, `report.json/md`, source/generated previews |
| `tools/mapgen/tests/` | 171 pytest tests (170 pass, 1 Godot test opt-in: `MAPGEN_GODOT_TESTS=1`, passes) |
| `tests/mapgen/` | Godot: test world, map loader, `map_probe`, `map_walk_test`, `map_shots`, `map_play`, `coord_probe` |
| `assets/textures/mapgen/T_Map*.png`, `assets/materials/M_Map*.tres` | 10 game materials on the existing retro shaders (no shader changes) |
| `game/core/main.gd` | one line: `var world_scene := WORLD_SCENE` so tests can load another world (default unchanged) |

## 5. Geographic datasets used

- **OpenStreetMap** via Overpass, one query per map, cached raw with query, `retrieved_at` and the
  Overpass `osm_base` timestamp. ODbL, © OpenStreetMap contributors.
- **Copernicus DEM GLO-30** (tile N38 E027, AWS open data), read windowed into a small cached GeoTIFF.
  1″ × 1″ ≈ 24.3 m (E-W) × 30.8 m (N-S) here, EGM2008 heights, WGS84. It is a **surface** model (DSM):
  smoothed, and partly raised by buildings and trees — not bare earth. Since v0.3 process derives a ground
  model from it (grey opening with a 45 m disc + 25 m Gaussian, `geometry/terrain.ground_filter`; the raw DSM is
  kept as `dsm` in `terrain.npz`). FABDEM (bare-earth Copernicus) would be better but is CC BY-NC-SA 4.0
  (non-commercial), so it is not used.
- Every feature keeps OSM type, id, all original tags, source and timestamps (`processed/features.json`,
  condensed into `generated_maps/<map>/features.json`); terrain keeps dataset, resolution, CRS,
  vertical datum and tile URLs (`terrain.json`, `map.json`).

## 6. Area covered

| Map | Area | Size | Origin (EPSG:32635) |
|---|---|---|---|
| `buca_prototype` | bbox S 38.37297 W 27.18536 N 38.37521 E 27.18822: Hoca Ahmet Yesevi Caddesi (secondary, the only sidewalk-tagged street) and the 201/202/206. Sokak grid, ~35 intersections | 250 × 249 m | E 516316 N 4247339 (38.374091, 27.186790), vertical origin 125.3 m |
| `buca_ataturk` | Atatürk Mahallesi (OSM relation 10553874) ∪ Hasanağa Parkı (way 168867642) + the ~11 m street strip between them (they don't touch) | 1263 × 1345 m, 741,253 m² | E 516011 N 4247864 (38.378828, 27.183310), vertical origin 125.0 m |

The combined outline encloses a pocket of 18,450 m² that belongs to neither the mahalle nor the park; it
is left out (literal union) — see the decisions at the end.

## 7. Generated counts

| | Prototype | Full area |
|---|---|---|
| Buildings | 178 | 1245 |
| Road segments | 41 (residential 32, living_street 7, secondary 1, service 1) | 252 (+ 61 paths/footways) |
| Green features | 3 parks | 12 (6 parks, 4 pitches, 2 playgrounds) |
| Trees | 38 (procedural, in parks) | 980 (procedural); OSM maps no trees here |
| Terrain | DEM grid 15 × 13, mesh 4 m, relief 109–144 m | DEM grid 57 × 49, mesh 4 m, relief 88–162 m |
| Chunks (128 m) | 16 | 144 |
| Triangles (render / collision) | 93,960 / 27,824 | 898,672 / 362,586 |
| Output | 6.6 MB | 54.8 MB |
| Time (`build --offline`) | ~8 s | ~30 s |

Buildings average 344 triangles (largest 2,404) and ~11 collision triangles each.

## 8. Missing data

The neighbourhood is thinly tagged: **1 of 1,245 buildings has a height or level count, no road has a
width tag, 3 roads have sidewalk tags, no trees are mapped.** Nothing is invented silently:

- Building height: `height` tag → else `building:levels` × 3 m + 0.6 m → else a configured default per
  building type (`buildings.default_levels`: 4 levels for `building=yes`, 5 apartments, 3 mosques, …).
  `height_source` (`osm:height`, `osm:building:levels`, `estimated:type_default`,
  `estimated:global_default`) and an `estimated` list travel with every feature to the output.
- Road width: `width` tag → else lanes × 3 m → else a per-class default (`roads.widths_m`); `width_source` kept.
- Sidewalks and curbs are procedural (labelled so everywhere): 2 m beside roads tagged `sidewalk`
  both/left/right, and beside untagged trunk…residential roads; `sidewalk=no/separate` gets none.
- Trees: only `natural=tree` points are real; park trees are procedural (`procedural/tree/<n>`).
  `natural=tree_row` is skipped (positions unknown).
- Source problems are reported, not fixed: invalid polygons repaired with `make_valid` (0 needed),
  2 pairs of overlapping building footprints in the full area (2.9 m², kept as mapped),
  tunnels skipped (the metro line under construction), bridges/layers draped with a warning.

## 9. Blender integration

Blender 5.3 runs headless (`blender -b --factory-startup`), up to 4 processes in parallel, each
building several chunks: one object per mesh layer (Terrain, Roads, Sidewalks, Paths, Green,
Buildings, Trees) and collision twins named `<Name>-colonly`; materials named exactly like the game
materials. Each chunk is saved as a `.blend` in `tools/mapgen/work/<map>/blender/` (generated, not hand
edited) and exported with the same glTF options as `assets/source/scripts/export_all.py`. Hand-authored
sources under `assets/source/` are untouched; `tools/export_assets.sh` is unaffected. ~1–3 s per map.

## 10. Godot integration

- `res://generated_maps/<map>/`: `chunks/chunk_i_j.glb`, `map.tscn` (chunks at their grid positions,
  spawn markers, metadata), `map.json`, `features.json`, reports and previews. Gitignored (reproducible)
  and excluded from all export presets.
- The existing post-import script (`assets/import/model_post_import.gd`) maps `M_Map*` to the game's
  `.tres` materials (retro_world / retro_model shaders, so the RenderProfile — 240p, 15-bit colour,
  dithering, fog — applies unchanged). `-colonly` objects become trimesh `StaticBody3D`s. Import: 0 errors.
- Coordinates: 1 m = 1 unit, +X east, −Z north, Y up; verified by a marker test (chunk-local (10, 20, 3)
  in chunk (1, −1) lands at exactly (42, 3, 12)).
- `tests/mapgen/mapgen_world.tscn` is a copy of the playable World's gameplay nodes (spawner, movement,
  chat, voice, persistence…) without the street, loading a generated map by `--map=<id>`.
  `game/world/world.tscn` and the playable map are unchanged; the game starts as before.

## 11. Validation results

`validate` runs 18 checks (CRS, bounds, unit scale, network range, geometry validity, footprints, road
connectivity, terrain alignment, mesh validity, materials, GLB integrity, output consistency, spawn
points, determinism, Godot probe, previews). Full reports: `docs/mapgen/reports/`.

- **Prototype: PASS, 0 warnings.** 178/178 roof outlines equal their footprints (0.000 % area error,
  0.000 m shift); road widths measured on the mesh = source widths (ratio 1.000); roads +0.03 m, green
  +0.02 m, sidewalks +0.10 m on the exact terrain surface; 3 road components → 3 surface pieces, 99.9 %
  of centrelines covered; GLBs match the manifest; Godot probe: 16 chunks with collision, 6,996/6,996
  ground rays hit, 8/8 spawns on ground.
- **Full area: WARN (0 failures).** Warnings: the source footprint overlap above (1 outline measures
  1.3 % larger where two OSM buildings overlap) and the network range (below).
- **Determinism:** reprocessing and regenerating from the cache give byte-identical `processed/` and
  `meshes/`; GLB contents compare equal (verified on a clean `--offline` rebuild).
- **Game tests:** `tests/test_local.tscn` passes (20 modules) with the `main.gd` hook; the player's save,
  identity and settings files are unchanged by all runs.
- **Walk test (real player controller):** prototype — 30 m along a street and up the 0.10 m kerb, on the
  floor 100 % of the time, never below ground; full area — passes from two spawns (y from −4.2 to +1.7 m
  over the slope).

## 12. Previews and screenshots

- Source vs generated, top-down: `docs/mapgen/reports/buca_prototype_preview_compare.png`,
  `docs/mapgen/reports/buca_ataturk_preview_compare.png` (regenerated by `validate` next to each map).
- In game, through the retro view: `docs/mapgen/screenshots/prototype/` (8 spawns × 2 directions,
  4 overviews), `docs/mapgen/screenshots/ataturk/`.
- Blender renders of the building kit: `docs/mapgen/renders/`.
- Performance (this Mac): prototype 38–136 draw calls, ~105–120 fps at eye level; full area 112–204
  draw calls at eye level, ~106–118 fps, 434 draw calls in the low overview.

## 13. Known limitations

1. **Network range:** the full area reaches 632 m (x) / 673 m (z) from its origin; player positions are
   sent as signed 16-bit centimetres (±327 m). Beyond that, positions clamp. Not changed (see proposal).
2. **Heights are estimates** for 1,244 of 1,245 buildings (uniform 4 storeys for `building=yes`), so the
   skyline is plausible but not measured. Better data (OSM tagging, a building-height dataset) drops
   straight in through the same rule.
3. **Terrain is a 30 m DSM**: no detail below ~30 m, smoothed by interpolation (no added noise), and
   partly biased upward by buildings. A bare-earth source can be added as a new `DEM_SOURCES` entry.
4. **Flat roofs only** (`roof:shape` ignored); no domes/minarets (the two mosques are plain 3-storey halls).
5. **Sidewalks are estimated**: some streets get sidewalks on one side only (where the band runs into
   buildings), and there are no crossings or ramps; kerbs are a 0.10 m step.
6. Terrain covers the area's whole bounding box, so the full map has open ground outside the outline,
   and there are no boundary walls: players can walk off the populated part.
7. Roads have no collision of their own (players stand on the terrain 3 cm below the asphalt — not
   visible). Bridges/layers are draped on the ground.
8. Draw calls: ~1 per material per chunk; the full area keeps every chunk loaded (no streaming, as
   instructed). The top-down overview camera of `map_shots` is above the 300 m far plane (blank image).
9. Facade details (shops, balconies, entrances) are deterministic procedural choices, not surveyed facts.

## 14. Regenerate

```bash
tools/mapgen/setup_env.sh                                   # once
tools/mapgen/.venv/bin/python tools/mapgen/map_generator.py build --config tools/mapgen/maps/buca_prototype.yaml
tools/mapgen/.venv/bin/python tools/mapgen/map_generator.py build --config tools/mapgen/maps/buca_ataturk.yaml
```

Add `--offline` to rebuild only from the cache. Walk it:
`/Applications/Godot.app/Contents/MacOS/Godot --path . res://tests/mapgen/map_play.tscn -- --map=buca_prototype`.

## 15. Prototype acceptance

| # | Criterion | Result | Evidence |
|---|---|---|---|
| 1 | Positions match the real location | pass | origin reprojects to its lat/lon within 0.5 m; previews overlay; footprint centroids shift 0.000 m |
| 2 | 1 m = 1 Godot unit | pass | unit_scale check; marker coordinate test in Godot |
| 3 | Road widths and footprints preserved | pass | width ratio 1.000 (150 samples); 178/178 outlines exact |
| 4 | Terrain within DEM limits | pass | surfaces exactly on the interpolated GLO-30 surface; 33 m relief kept; no fake detail |
| 5 | Buildings from real footprints | pass | constrained-Delaunay roofs of the real polygons (holes kept) |
| 6 | Estimated heights distinguished | pass | `height_source` + `estimated` per building; report counts 1 real / 177 estimated |
| 7 | GLB imports into Godot 4.7.2 | pass | 0 import errors |
| 8 | Existing materials and RenderProfile | pass | post-import maps all `M_Map*`; probe: 0 unresolved, 0 non-retro materials; screenshots |
| 9 | Usable collision | pass | 27 trimesh bodies; 6,996/6,996 ground rays hit |
| 10 | Existing player walks through | pass | walk test with the real controller, kerb included |
| 11 | No gaps, major overlaps or shifts | pass | generated area = source area per layer; 0 degenerate faces; no z-fighting (layers subtract each other) |

**Is full-area generation approved by the criteria? Yes** — the prototype meets all 11, and the full area
was generated with the same pipeline (no separate code path). **It is not playable as one map** until
the network range is solved, and it is not integrated into the game.

## Decisions for you

1. **Network range.** Options, none implemented:
   - (a) *Play zones* (no protocol change): generate several maps of ≤ 640 m from the same config, each
     with its own origin (e.g. 2 × 3 zones for this area; validate already suggests the split). Needs
     only a small config addition (clip the area polygon to a zone bbox). Players are in one zone at a time.
   - (b) *Coarser encoding*: 2 cm instead of 1 cm in the same 16 bits gives ±655 m — just short of 673 m
     (the origin could be moved so the area fits). A protocol bump; precision 2 cm.
   - (c) *Wider encoding*: 24-bit positions (±83 km at 1 cm), +3 bytes per player per snapshot. Protocol bump.
2. **The 18,450 m² pocket** inside the full outline: leave it out (literal union, current) or include it.
3. **Integration**: whether and how a generated map replaces or sits beside the current street.

## v0.2 (2026-12-11): roads vs buildings, rendering, in-game map

**Roads no longer run through buildings.** No road here has a width tag, so class defaults (6.5 m for
residential) were wider than Buca's sokaks; road surfaces ran into 73 of 178 prototype buildings
(501 m²) and 446 of 1,245 in the full area (3,183 m²). Now:
- `process` fits each *estimated* width to the measured clearance to the buildings on each side
  (10th percentile, 1 m samples), never below 3 m, keeping ≥ 1 m for sidewalks where possible, shifting
  the surface toward the free side when the centreline isn't centred. Recorded as
  `width_source: estimated:fitted_to_buildings` with the original estimate and clearances. Tagged widths are
  never changed. Config: `roads.fit_to_buildings`, `min_width_m`, `building_clearance_m`, `fit_sidewalk_min_m`.
- `generate` also subtracts footprints (+0.2 m) from estimated road/path surfaces; sidewalks run to the
  facades (gaps ≤ 1.5 m filled, slivers < 0.3 m dropped); hidden party walls and balconies that would hang
  low over the street or into a neighbour are removed.
- New check `road_building_overlap`: now 0 m² of road inside any footprint (prototype and full area).
  Median fitted width: 4.15 m (prototype), 4.95 m (full area).

**Rendering** (`tests/mapgen/map_bench.tscn`, 32 eye-level views, VSync off, M2 Pro):

| Map | Draw calls | Primitives (+ shadow pass) | Frame time |
|---|---|---|---|
| Full area before → after | 150 → 110 | 205k (+141k) → 93k (+26k) | 1.95 → 1.65 ms |
| Prototype before → after | 96 → 75 | 66k (+232k) → 48k (+80k) | 1.53 → 1.41 ms |

Flat ground layers cast no shadows; nothing is drawn beyond the fog (260 m, trees 220 m); buildings and
trees are split into 64 m cells and buildings switch to a ~28-triangle far LOD (`BuildingsLod`,
`M_MapFacadeFar`) beyond 110 m. Occlusion culling was tried and dropped (culled nothing once cells were in,
cost CPU). Near the player the picture is unchanged (≤ 0.73 % pixel difference, kerb shadow lines).
Details: `docs/mapgen/perf/` (numbers), `docs/mapgen/screenshots/perf/compare/` (side-by-side sheets; the raw frames are re-made by `tests/mapgen/map_bench.tscn`). Next saving: sidewalk kerb geometry
(~120k triangles on the full area).

**In-game map (M).** The generator draws `minimap.png` + `minimap.json` from the real OSM data (buildings,
roads at their fitted widths, paths, parks, street names in the kit's pixel font with Turkish letters).
In the game, M opens it (M/Esc closes; like the pause menu, the mouse is freed and walking stops):
your arrow and facing, other players with names, zoom (wheel/+/-), drag, Space to re-centre, north arrow,
scale bar. On the normal street (no generated map) M says "No map for this place." Code:
`game/ui/map_view.*`, `game/world/map_info.gd`, `World.get_map_info()`, `Main.toggle_map()`, input action
`toggle_map`. Tests: `tests/local/test_map_view.gd`, `tests/mapgen/minimap_probe.tscn` (arrow within 0 px
of the player on both maps).

Validation now: prototype PASS (0 warnings); full area WARN (the OSM footprint overlap, the network range).

## v0.3 (2026-12-11): map edges, missing buildings, terrain, trees

After playing the full map the user reported missing buildings, roads cut off, gappy trees, and asked
for more accurate building data. Causes found and fixed:
- **Edges.** The area is the neighbourhood boundary, which runs along street centrelines; everything was
  clipped to it, so edge streets were half-wide or ended and the buildings across them were missing.
  Now everything is built `area.content_margin_m` (40 m) past the boundary (the true area stays the
  "core" for reports and the minimap outline). Road graph: 15 → 2 connected components; the rest are
  OSM dead ends and unconnected service ways (not invented).
- **Missing buildings.** OSM lacks buildings here: Microsoft Global ML Building Footprints (2026-02-03,
  ODbL) fill places no OSM building covers (113 footprints, 32,279 m² on the full map), with provenance
  `source: microsoft_ml_footprints`. Full map: 1,245 → 1,681 buildings (1,331 inside the true area;
  İzmir open data counts 1,425 there).
- **Heights.** No better source found: on 802 İzmir OSM buildings with `building:levels`, the current
  defaults err 1.53 storeys on average, GHSL GHS-BUILT-H 1.85; İzmir open data has no per-building floors;
  Overture needs packages not installed. Defaults kept (small fill footprints and park kiosks get 1 storey).
- **Terrain.** Copernicus GLO-30 is a surface model; roofs and crowns made bumps and ramps. A ground filter
  (45 m grey opening + 25 m Gaussian) removes them: building sites > 1.5 m above nearby roads 150 → 47,
  road cross-slope p95 9.2° → 6.1°. Terrain mesh 8 m. The dark "ledges" seen in game were building shadows.
  FABDEM (bare-earth Copernicus) would be better but is non-commercial, so it is not used.
- **Trees.** Crowns were separate see-through lumps on a sparse grid. Now closed crowns, four species
  (plane, olive, umbrella pine, cypress), groves and rows along park paths, sparse street trees on main
  roads; a far LOD from 90 m. Full map 980 → 1,948 trees, all marked procedural.

Cost (full map, 32 town views): draw calls 110 → 128, primitives 93k → 54k (+ shadow 26k → 34k),
frame 1.62 → 1.88 ms on an M2 Pro. Validation: prototype PASS; full area WARN (one OSM footprint
overlap, network range |x| 672 / |y| 713 m). Screenshots: `docs/mapgen/screenshots/terrain/`.
