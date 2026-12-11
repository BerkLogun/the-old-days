# Map generator: existing tool evaluation

Date of research: 2026-12-11. Scope: four named tools, evaluated for a pipeline of
Python CLI (shapely, pyproj, rasterio, numpy) -> headless Blender 5.3 -> chunked GLB -> Godot 4.7.2.
Evidence = repo metadata via the GitHub API, shallow clones of the sources (inspected, not just READMEs),
and the vendor pages. Anything not confirmed is marked **unverified**.

## Name resolution (read this first)

| Name given | What was actually found | Evaluated |
|---|---|---|
| MOSAIQ OSM VR | `TUMFTM/MOSAIQ-OpenStreetMap-to-Blender-Add-On` (Technical University of Munich, Chair of Automotive Technology; README title "MOSAIQ OSM VR"). One repo, unambiguous. The GitHub user `MosaIQ` is an unrelated empty account. | That repo |
| gen-map | Several unrelated GitHub repos match "gen-map" (fantasy map generators etc.). The relevant one is the **web app `gen-map.tarapata.net`** ("generator terenu i budynkow 3D z OpenStreetMap"). Its page links `github.com/m82pl/web-map-generator` as the source (MIT), but that URL returns **404** (private, renamed or removed), so the code could not be inspected. | The hosted web app, from its own page only |
| BlenderGIS | `domlysz/BlenderGIS`, unambiguous. | That repo |
| Blosm | `vvoovv/blosm` (default branch `info`, README/links only) and `prochitecture/blosm` (identical `release` branch, commits identical, 2.9.0). Same code; the maintainer is Vladimir Elistratov (vvoovv, "prochitecture"). Formerly "blender-osm". | `prochitecture/blosm` branch `release`, cloned and read |

## Summary table

| | MOSAIQ OSM VR | gen-map | BlenderGIS | Blosm |
|---|---|---|---|---|
| Status | Created 2025-12-02, last push 2025-12-08, 3 commits, v1.0.0, 3 stars, no releases | Live web app; no versions/dates stated; source repo not reachable | Last commit 2025-12-20, ~9.8k stars, 323 open issues; last tagged release v2.2.4 (Oct 2020), `bl_info` 2.2.14 | Very active: commits 2026-12-08, release 2.9.0; 96 open issues |
| Licence | Apache-2.0 | Page says MIT (repo not verifiable); OSM output is ODbL | GPL-3.0 | GPL-3.0-or-later; Pro edition paid (see below) |
| Blender 5.x | Declares/tested 4.4 only. 5.x unverified | n/a (browser, no Blender) | Allows 2.83 up to 5.x (hard error on 6+). Open 5.x bug reports (see section) | `blender_version_min = 4.5.0`; release tests run on 4.5, 5.0, 5.1, 5.2; explicit 5.2 fixes. 5.3 not listed |
| OSM | Local `.osm`/`.pbf` (pyosmium), bbox clip | Overpass (or uploaded overpass-turbo JSON) | Overpass via bundled overpy; also `.osm` XML file | Overpass, local `.osm`, regional PBF |
| DEM | None (everything at z=0) | GUGiK (PL, 1 m), CUZK (CZ), Copernicus GLO-30, AWS Terrain Tiles | Import GeoTIFF/ASC; web download via OpenTopography (SRTM 30/90 m, API key); no Copernicus in the default list | AWS Terrain Tiles ("skadi", ~30 m) auto-download; local too |
| Buildings | Footprint extrusion, height/levels/min_height tags; roofs disabled in code (flat) | Footprints + heights + roofs from OSM tags | Extrude by height/levels; flat tops only; no roof shapes | Height/levels, building:part, ~11+ roof shapes (gabled, hipped, mansard, dome...) |
| Roads / sidewalks | Ribbon meshes, parking lanes, sidewalks (where mapped), crosswalks | Road meshes, lane markings, crossings, curbs | Roads imported as lines/edges, no width mesh | Curves with profile objects (width), terrain-projected; no real sidewalks/junctions in Base |
| GLB export | Imports GLB prefabs; no export code. Blender's own exporter would be needed | Native: GLB per material, plus heightmap, CityJSON, DXF | None built in (Blender's exporter) | Not built in (Blender's exporter); roads are curves, need convert |
| Headless / CLI | No (UI operators only) | No (browser app) | No | Not for the add-on API publicly; the tests drive it in background Blender; a separate non-Blender `command_line.py` exists |
| Unattended fit | Poor | Poor (manual browser, 16 x 16 km cap) | Poor | Fair-poor |
| Install | pyosmium into Blender's Python | none | GDAL optional; bundles its own libs | Extension zip |
| Paywall | none | none stated | none (OpenTopography key is free) | Pro: textures, UV, trees, baking; Base is pay-what-you-want |

## 1. MOSAIQ OSM VR

Sources: https://github.com/TUMFTM/MOSAIQ-OpenStreetMap-to-Blender-Add-On (README, `__init__.py`,
`src/addon_core.py`, `src/addon_io.py`, `src/addon_ui.py`, cloned and grepped).

- **Maintenance.** Three commits between 2025-12-02 and 2025-12-08; no releases, 0 issues, 3 stars. A research-project
  deliverable (funded by "MCube/MOSAIQ", code 03ZU2105AA). Expect no support.
- **Licence.** Apache-2.0 (LICENSE file present). Permissive; code could legally be reused with attribution and
  change notice.
- **Blender.** `bl_info` says (4, 4, 0); README: "Tested with Blender 4.4". Nothing says 5.x works. Unverified.
  The code is plain `bpy`/`bmesh` and uses `bpy.ops.import_scene.gltf`, which still exists, so breakage is plausible
  only in materials/node code. Unverified either way.
- **OSM.** `.osm` / `.osm.pbf` via pyosmium; clip to WGS84 bbox; also reports an Overpass-shaped dict internally. No
  Overpass downloader in the code beyond the description string.
- **DEM.** None. Grep for dem/elevation/terrain finds nothing. Ground is a flat quad at z=0; buildings, roads, trees
  are placed at tiny fixed z offsets (0.017 to 0.03).
- **Buildings.** Footprint extrusion from `height`, `min_height`, `building:levels`, `min_level` with configurable
  per-type metres-per-level. Handles `building:part` and multipolygon relations. Roof arguments exist in the function
  signature but every call site passes `use_roof=False`, so effectively flat roofs only.
- **Roads / sidewalks.** The most interesting part: ribbon road meshes from `highway=*`, parking lanes from
  `parking:*` tags, sidewalks (only where mapped), `highway=crossing` crosswalk meshes, underground-road handling,
  tree rows, GLB-prefab POIs (bench, lamp...). Roughly 2.6k lines in total, UI-heavy (`addon_ui.py` is 1.5k lines
  and holds much of the geometry logic).
- **Export / automation.** No GLB export. Everything runs from sidebar operators; no CLI, no argv handling.
  Not unattended without rewriting.
- **Install.** pip-install `osmium` into Blender's scripts/modules directory (Windows paths documented; macOS
  paths left to the user).
- **Paywall.** None.

## 2. gen-map

Sources: https://gen-map.tarapata.net/ (fetched; the page is the only evidence), claimed source
`https://github.com/m82pl/web-map-generator` (404 on 2026-12-11).

- **What it is.** A free in-browser tool: select a rectangle (max 16 x 16 km), it pulls OSM from Overpass servers,
  builds terrain, buildings with roofs, roads with lane markings/crossings/curbs, water, trees, fences, street
  furniture, bridges/tunnels, and downloads a ZIP. All computation runs in the browser.
- **Elevation.** Auto-selected: GUGiK NMT lidar (Poland, 1 m), CUZK DMR 5G (Czech Republic), Copernicus GLO-30
  elsewhere; AWS Terrain Tiles also selectable. The regional lidar sources are useful ideas but irrelevant to a
  non-Polish/Czech target unless the game area is there. Where the Old Days area sits is outside this document.
- **Export.** Preset A: GLB files merged per material plus a heightmap, aimed at UE5/Unity/Godot. Preset B: one
  object per building/street with OSM tags (Blender/Max/Maya). C: CityJSON + GeoJSON. D: DXF, LandXML, CSV.
- **Licence.** Page claims code is MIT; the linked repo is not reachable, so the claim is **unverified**. Output
  is ODbL-derived; presets C/D are noted as OSM derivative databases (attribution, share-alike when published).
- **Automation.** Browser UI only; no CLI/API documented. Manual per-area, capped at 16 x 16 km, depends on public
  Overpass/AWS availability at run time. Not deterministic/reproducible by our standard (no pinned inputs,
  no provenance).
- **Maintenance/versions.** Not stated. Blender version: not applicable. Paywalls: none stated.
- **Not verified:** roof shape coverage, sidewalk geometry specifics, GLB node/material layout, whether chunking
  exists (a 16 km cap suggests a single-area export).

## 3. BlenderGIS (domlysz)

Sources: https://github.com/domlysz/BlenderGIS (cloned: `__init__.py`, `prefs.py`, `operators/io_import_osm.py`,
`operators/io_get_dem.py`, README, issues).

- **Maintenance.** Active but low-intensity: last commit 2025-12-20 (Pillow fixes, "maintain Blender 4.x backward
  compat", "prevent future breaking changes on the next major release"). Latest GitHub tag is v2.2.4 (10/2020); users
  install from the master zip. 323 open issues.
- **Licence.** GPL-3.0. Code must not be copied into this project.
- **Blender.** `bl_info` min 2.83. `__init__.py` raises an error when `bpy.app.version[0] > 5`, so 5.3 loads; 6.x is
  refused. Open issues against 5.x: "error using GET OSM with Blender 5.2" (Overpass HTTP 406 through bundled
  overpy; likely a user-agent/server issue, cause unverified), "Blender 5.0 crashed after GDAL installed", a 5.0 cache-folder issue, an
  EnumProperty string-lifetime bug. I did not run it on 5.3.
- **OSM.** Overpass queries (overpy) or an `.osm` file, imported as bmesh geometry. Default building height 20 m,
  `building:levels` x 3 m, `height` tag; optional random height threshold.
- **DEM.** Imports GeoTIFF/ASC rasters (reads via bundled georaster code, GDAL optional) and downloads SRTM 30/90 m via
  OpenTopography (API key now required, free). Default server list in `prefs.py` has SRTM only, no Copernicus; the
  list is user-extensible JSON (a Copernicus endpoint could be added, unverified).
- **Buildings/roads.** Flat-top extrusion only; with a terrain object the roof is levelled at max vertex z
  ("Making flat roof"). No roof shapes. Roads are lines, not width meshes. Cartographic strengths (CRS handling,
  georeferenced scene, Delaunay, terrain analysis, basemaps) are outside our need.
- **Automation.** All operators are modal/UI operators with prompts for a georeferenced scene. No CLI. Not suitable.
- **Install.** Pure-python add-on; GDAL/pyproj optional and reported as a source of breakage on Blender 5.
- **Paywall.** None.

## 4. Blosm (prochitecture, formerly blender-osm)

Sources: https://github.com/prochitecture/blosm (branch `release`, cloned: `blender_manifest.toml`, `app/`,
`building/roof/`, `docs/`, `tests/`, `script/command_line.py`), https://github.com/vvoovv/blosm/wiki/Documentation.

- **Maintenance.** Strongest of the four. Last commit 2026-12-08 ("Prepare Blosm 2.9.0 release"); release notes for
  2.8.x; a large automated test suite. Distributed via Gumroad (Base free/pay-what-you-want, Pro paid) and as a Blender extension zip.
- **Licence.** GPL-3.0-or-later (manifest SPDX). The README says Pro buyers also receive source under GPL. Do not
  copy code; treating it as a design reference only.
- **Blender.** Manifest min 4.5.0; test plan runs full suite on 4.5 and 5.2, reduced on 5.0 and 5.1; release 2.8.2
  explicitly adds Blender 5.2 modifier-socket support. 5.3 is not listed, **unverified**.
- **OSM.** Overpass (several mirrors), local `.osm`, regional PBF snapshots (new in recent commits), progressive
  import.
- **DEM.** Downloads AWS Terrain Tiles ("skadi" HGT tiles, `s3.amazonaws.com/elevation-tiles-prod/skadi`), ~30 m;
  worldwide, no key. Not Copernicus-specific (the tiles are a Mapzen blend, mostly SRTM/lidar where available).
- **Buildings.** The best here: `height`, `building:levels`, `building:part` composition, roof shapes implemented in
  `building/roof/` (flat, skillion, pyramidal, hipped, half-hipped, mansard, profile-based) plus dome/onion/gabled/
  gambrel/saltbox per docs. Hipped roofs require quadrilateral outlines (documented limitation).
- **Roads.** Base version: curves with profile objects (width, no sidewalks as separate geometry; terrain-projected).
  The `prochitecture` fork has "streets/intersections" branches (`streets_*`) that are experimental, state unverified.
- **GLB.** No built-in GLB export. Pro has an "import for export" mode with baked textures; Base has no baking.
  Roads are curves and must be converted to meshes (Convert To mesh) before GLB.
- **Automation.** The documentation covers only the UI. `script/command_line.py` is a standalone Python entry
  (it imports `app.command_line`, not `bpy`) for 2D parsing. The tests do run the add-on in background Blender processes
  with isolated preferences, so scripted use is feasible but relies on internal, unversioned APIs. Unverified for
  public operators.
- **Install.** Extension zip; no external Python deps for Base.
- **Paywall.** Pro: texture baking, tileable textures/UV, forests/trees, satellite imagery overlay. Base: terrain,
  OSM buildings (untextured), roads, GPX, water, 3D Tiles. Base can be downloaded free.

## Alternatives (one line each, not evaluated in depth)

- **OSM2World** (tordanik/OSM2World): Java OSM to 3D (OBJ/glTF); GitHub metadata says MIT, pushed 2026-12-03; strong roof/road/sidewalk models; no DEM of its own beyond plugins. Worth reading for roof/road ideas. Licence per GitHub API, confirm before reuse.
- **osmnx** (gboeing): MIT, Python Overpass client + graph/footprint tools; useful as an OSM fetch/caching reference, not a 3D tool.
- **Overpass API**: the data source used by all of the above; rate limits and nondeterminism mean we should snapshot/cache requests.
- **ilu** (productreelabs/ilu): Python CLI, MIT per README badge (GitHub reports NOASSERTION), OSM + Copernicus GLO-30 + ESA WorldCover to GLB; v0.1 "early"; closest in spirit, standard-library only. Not evaluated beyond README.
- **egore/openstreetmap-racer**: Godot 4 OSM renderer using Copernicus GLO-30 or SRTM; no licence declared, reference only.
- **Osmundi**: commercial OSM importer for Unity/Godot 4; not evaluated.
- **MapGen (Superhive)**: paid Blender add-on, Overture + OSM; not evaluated.

## Decision

**The pipeline does not depend on any of the four tools.** Reasons common to all:
(1) every one is interactive (Blender UI operators or a browser), none has a supported CLI/headless API, so none
can run unattended; (2) none gives pinned inputs, deterministic output, or provenance (source snapshot hash, DEM tile
list, tool versions), which is a project requirement; (3) three of the four are Blender add-ons tied to a specific
Blender API generation and would be a maintenance risk against Blender 5.3; (4) none of them targets chunked,
Godot-ready GLB output.

Per tool:

| Tool | Reuse | Why not a dependency |
|---|---|---|
| MOSAIQ OSM VR (Apache-2.0) | **Ideas, and code with attribution if desired**: tag parsing for height/levels/min_height with per-type metres-per-level defaults; parking-lane / sidewalk-from-tags derivation; crossing meshes; GLB-prefab POI naming convention (`tag-value.glb`); pyosmium + bbox clip approach. | No DEM; roofs off; UI-bound; geometry logic mixed with UI; Blender 4.4 only; no maintenance. Apache-2.0 is the only licence here that permits copying code, but the code is small and written against bpy, so we would rewrite in shapely anyway. |
| gen-map | **Ideas only**: auto-selecting the best regional DEM (national lidar, else Copernicus GLO-30), merged-per-material GLB layout for game engines, curb/lane-marking details. | Closed/unreachable source (MIT claim unverified), browser-only, 16 km cap, no reproducibility. Could be a manual sanity-check reference for the same area. |
| BlenderGIS (GPL-3.0) | **Concepts only, no code**: CRS handling idea (local metric origin), OpenTopography DEM download pattern. Our own DEM source is Copernicus GLO-30 via rasterio, which BlenderGIS does not offer by default. | GPL: copying code would force the project to be GPL. Flat-top extrusion only, UI operators, open Blender 5.x/GDAL issues. |
| Blosm (GPL-3.0-or-later; Pro paid) | **Concepts only, no code**: the list of OSM roof shapes and their documented limitations (hipped needs quads), `building:part` composition, terrain-projected roads, AWS Terrain Tiles as a fallback DEM. Must write our own roof generator (skeleton/straight-skeleton via shapely or a small custom one) from the OSM wiki spec. | GPL: reading the algorithms for understanding is fine, copying is not. No CLI, depends on internal APIs, roads are curves not meshes, no GLB path, part of the value is behind Pro. The maintenance activity is a plus but does not change the fit. |

Practical consequences for the design:
- Fetch OSM via Overpass (or a PBF extract), snapshot it with a hash; DEM = Copernicus GLO-30 tiles read with rasterio.
  Record both in a provenance manifest (this is the thing none of the tools do).
- Write roof, road, and sidewalk generation in Python (shapely/numpy), emit plain mesh data, then headless Blender
  (`blender -b --python`) only assembles, applies materials, and exports GLB per chunk.
- Treat OSM2World (and Blosm docs) as read-only references for geometry rules; do not paste code from GPL projects.
  If a Blosm/OSM2World comparison is later wanted for QA, run them manually outside the repo.
- Items to check before relying on any claim above: OSM2World's current licence file, ilu's licence text,
  gen-map source availability, and anything marked unverified (notably Blender 5.3 behaviour of each add-on, which
  was not run).
