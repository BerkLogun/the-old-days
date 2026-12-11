# Real-world map generator

OpenStreetMap + Copernicus GLO-30 DEM → Python (shapely / pyproj / rasterio) → headless Blender 5.3
→ chunked GLB → Godot 4.7.2. Output goes to `res://generated_maps/<map_id>/` (gitignored, excluded from
game exports); the playable map is never touched. Design and file formats: `docs/mapgen/DESIGN.md`.
Results: `docs/mapgen/REPORT.md`.

## Setup (once)

```bash
tools/mapgen/setup_env.sh
```

Needs `uv` (or Python 3.12), Blender 5.3 as `blender` on the PATH (or `BLENDER=`), Godot 4.7.2 at
`/Applications/Godot.app/Contents/MacOS/Godot` (or `GODOT=`).

## Regenerate a map

```bash
tools/mapgen/.venv/bin/python tools/mapgen/map_generator.py build --config tools/mapgen/maps/buca_prototype.yaml
```

`build` = download (skipped when cached) → process → generate → export → validate. Add `--offline` to
guarantee no network access (fails if the cache is missing). Same cache + config ⇒ identical output.

| Command | What it does | Writes |
|---|---|---|
| `inspect` | area, cache and stage status, tag statistics | nothing |
| `download [--force] [--offline]` | Overpass query + windowed DEM read (+ Microsoft building tiles if `buildings.fill_sources`), cached with metadata | `tools/mapgen/cache/` |
| `process` | clip to the area + `content_margin_m`, project to EPSG:32635, repair, normalise, fill missing buildings, height/width rules, DEM grid | `tools/mapgen/work/<map>/processed/` |
| `generate` | terrain, draped roads/sidewalks/paths/green, buildings, trees, chunks | `tools/mapgen/work/<map>/meshes/` |
| `export [--no-godot-import]` | Blender → `.blend` + GLB per chunk, `map.tscn`, `map.json`, `features.json`, Godot import | `generated_maps/<map>/` (atomic swap) |
| `validate [--no-godot]` | 19 checks, report, previews, Godot probe | `generated_maps/<map>/report.*`, `preview_*.png` |
| `clean [--output] [--cache]` | delete work (and output / all caches) | |

A failed stage never touches the previous output: `export` builds in a temporary folder and swaps it in.

## Look at it in Godot

```bash
# headless: loads the map, checks collision/materials, raycasts the ground
/Applications/Godot.app/Contents/MacOS/Godot --headless --path . res://tests/mapgen/map_probe.tscn -- --map=buca_prototype
# headless: the real player walks 30 m along a street and over a kerb
/Applications/Godot.app/Contents/MacOS/Godot --headless --path . res://tests/mapgen/map_walk_test.tscn -- --map=buca_prototype
# window: screenshots through the game's retro view
/Applications/Godot.app/Contents/MacOS/Godot --always-on-top --path . res://tests/mapgen/map_shots.tscn -- --map=buca_prototype --out=/tmp/shots
# window: rendering benchmark (VSync off; draw calls, primitives incl. shadows, frame/CPU ms, video memory)
/Applications/Godot.app/Contents/MacOS/Godot --always-on-top --path . res://tests/mapgen/map_bench.tscn -- --map=buca_ataturk --out=/tmp/bench.json
```

Both take `--views=<file.json>` for fixed eye-level views, so before/after shots and numbers compare the same
places: `[{"name": "park", "x": -325, "y": 464, "heading": 90, "pitch": 0.04}, ...]` (local metres east/north,
heading in degrees counter-clockwise from east). map_shots also takes `"up"` (metres above the ground, free
camera) and `"shadows": false`, and prints the drawn and shadow primitives per view.
`docs/mapgen/screenshots/terrain/views.json` holds the views of the v0.3 terrain/tree shots.

Walk it yourself (normal controls; hosts a local game that saves nothing):

```bash
/Applications/Godot.app/Contents/MacOS/Godot --path . res://tests/mapgen/map_play.tscn -- --map=buca_prototype
```

The game itself still starts in `game/world/world.tscn`.

## A new map

Copy `maps/buca_prototype.yaml`, change `map_id`, `title` and `area` (a `bbox`, a `polygon` ring or a
`polygon_file`; build an area file from OSM ids with
`.venv/bin/python -m mapgen.sources.osm area --relation <id> --way <id> --out maps/<name>.geojson`
from `tools/mapgen/`). Everything else has defaults (`docs/mapgen/DESIGN.md`, "Config schema").
The map is built `area.content_margin_m` (default 40 m) past the area so boundary streets are whole and the
buildings across them exist; `buildings.fill_sources: [microsoft]` adds Microsoft ML footprints where OSM
has no building (both Buca maps use it; DESIGN.md "Content margin", "Building fill").
Keep the playable part within ±327 m of the origin (network position limit).

## Tests

```bash
cd tools/mapgen && .venv/bin/python -m pytest -q tests
MAPGEN_GODOT_TESTS=1 .venv/bin/python -m pytest -q tests/test_export.py   # also checks Godot coordinates
```

Textures/materials for generated maps: `tools/mapgen/.venv/bin/python tools/mapgen/mapgen/art/paint_textures.py`
repaints `assets/textures/mapgen/T_Map*.png` (deterministic).

## Licences of the data

- OpenStreetMap data © OpenStreetMap contributors, ODbL 1.0. A game that ships a generated map must
  credit OSM and offer the ODbL terms for the derived database.
- Copernicus DEM GLO-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018, provided under
  COPERNICUS by the European Union and ESA; all rights reserved (free licence, attribution required).
  It is a surface model (roofs, tree crowns); process turns it into a ground model itself
  (`geometry/terrain.ground_filter`, DESIGN.md "Ground filter"). FABDEM (bare-earth Copernicus) is
  CC BY-NC-SA 4.0, non-commercial: not used.

- Microsoft Global ML Building Footprints (only with `buildings.fill_sources: [microsoft]`) © Microsoft,
  ODbL 1.0 (https://github.com/microsoft/GlobalMLBuildingFootprints): credit "Building footprints © Microsoft".

The attributions in use are written into `processed/features.json` and every `map.json` (the minimap names
the footprint source too).

## In-game map

`export` also writes `minimap.png` + `minimap.json` (`mapgen/minimap.py`): the map the game shows on **M**
(roads at their width, buildings, parks, water, street names, north up; World.get_map_info() finds it next
to `map.tscn`). Redraw it alone (e.g. into another folder) without re-exporting:

```bash
cd tools/mapgen && .venv/bin/python -m mapgen.minimap --config maps/buca_prototype.yaml [--out DIR]
# check it in the game, from the project root (headless; with a window, --shots=DIR saves pictures of the open map)
/Applications/Godot.app/Contents/MacOS/Godot --headless --path . res://tests/mapgen/minimap_probe.tscn -- --map=buca_prototype
```
