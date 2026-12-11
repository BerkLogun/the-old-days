# Map report: buca_prototype

Buca — Hoca Ahmet Yesevi Caddesi / 202. Sokak prototype

**Status: PASS** (0 failed, 0 warnings) - validated 2026-12-11T16:18:26+00:00 by olddays-mapgen 0.1.0

## Summary

| | |
|---|---|
| CRS / origin | EPSG:32635 E516316.0 N4247339.0 (lat 38.374091, lon 27.18679) |
| Area (WGS84) | S 38.372970 W 27.185354 N 38.375210 E 27.188226 |
| Area (local m) | x -125.1..125.2, y -124.6..124.4 (250 x 249 m) |
| Buildings | 178 (height: real 1, from levels 0, estimated 177) |
| Road segments | 41: living_street 7, residential 32, secondary 1, service 1 |
| Road width source | estimated:class_default 40, estimated:lanes 1 |
| Paths | 1: path 1 |
| Green spaces | 3: park 3 |
| Trees | OSM 0, procedural 38 |
| Terrain | grid [13, 15] at [24.27, 30.83] m, elevation -16.18..18.92 m local ([109.12, 144.22] m abs), mesh 4.0 m |
| Meshes | 16 chunks, 62 meshes, 121784 triangles (render 93960, collision 27824) |
| Output size | 6.6 MB (GLB 5.8 MB) |

## Estimated vs source-derived

| What | From source | Estimated |
|---|---|---|
| Building heights | 1 | 177 |
| Road widths | 0 | 41 |
| Sidewalks | 0 | all (12663 triangles; beside 33 roads, 32 of them without a sidewalk tag) |
| Trees | 0 | 38 |

## Checks

| Check | Status | Result |
|---|---|---|
| building_footprints | PASS | 178 buildings: roof outline = footprint (max area error 0.000 %, max centroid shift 0.000 m) |
| crs | PASS | EPSG:32635, origin E516316 N4247339 (38.374091, 27.186790) consistent everywhere |
| determinism | PASS | 21 stage files identical to the previous run |
| geographic_bounds | PASS | all vertices inside the area bbox + 40 m margin; terrain covers the area |
| geometry_validity | PASS | 223 features valid; repaired 0, dropped 0 |
| glb_integrity | PASS | 16 GLBs parse; nodes, -colonly hints, triangle counts, materials and bounds match the manifest |
| godot_probe | PASS | map.tscn loads in Godot: chunks=16, collision_bodies=27, grid_hit_ratio=1.0, spawn_hits=8 |
| inputs | PASS | all stage outputs present (16 chunks) |
| materials | PASS | 9 materials, all in common.MATERIALS with a .tres |
| mesh_validity | PASS | 62 objects, 121784 triangles: finite, indices in range, uvs present, collision per chunk |
| network_range | PASS | playable area within \|x\| 125, \|y\| 125, \|z\| 16 m (limit 327 m) |
| output_consistency | PASS | map.json hashes match (18 files), every chunk has a GLB, map.tscn references resolve |
| previews | PASS | wrote preview_compare.png, preview_generated.png, preview_source.png |
| road_connectivity | PASS | source: 41 roads in 3 connected components; generated surface: 3 pieces; 99.9 % of centreline samples on the surface |
| spawn_points | PASS | 8 spawn points on walkable surfaces |
| terrain_alignment | PASS | surfaces on the terrain: Roads +0.030..+0.030 m, Paths +0.030..+0.030 m, Green +0.020..+0.020 m, Sidewalks -0.050..+0.100 m, 178 building bases below ground |
| unit_scale | PASS | metres everywhere: road width ratio 1.000, building height ratio 1.000, chunk 128 m |

## Triangles per object

| Object | Kind | Meshes | Vertices | Triangles |
|---|---|---|---|---|
| BuildingCollision | collision | 4 | 1558 | 1981 |
| Buildings | render | 4 | 120551 | 60465 |
| Green | render | 3 | 540 | 724 |
| Paths | render | 1 | 14 | 13 |
| Roads | render | 4 | 3537 | 4391 |
| SidewalkCollision | collision | 4 | 8753 | 12663 |
| Sidewalks | render | 4 | 12734 | 12663 |
| Terrain | render | 16 | 7722 | 13440 |
| TerrainCollision | collision | 16 | 7056 | 12800 |
| TreeCollision | collision | 3 | 304 | 380 |
| Trees | render | 3 | 2842 | 2264 |

## Godot probe

Status: PASS
- map = buca_prototype
- chunks = 16
- chunks_without_collision = 0
- collision_bodies = 27
- collision_shapes = 27
- trimesh_shapes = 27
- mesh_instances = 35
- mesh_surfaces = 43
- triangles = 93960
- materials = M_MapAsphalt,M_MapCurb,M_MapFacade,M_MapGrass,M_MapPath,M_MapRoof,M_MapSidewalk,M_MapTerrain,M_MapTree
- materials_unresolved = 0
- materials_non_retro = 0
- grid_rays = 6996
- grid_hits = 6996
- grid_hit_ratio = 1.0
- hit_bodies = BuildingCollision:1678,SidewalkCollision:314,TerrainCollision:5004
- spawn_points = 8
- spawn_hits = 8
- spawn_max_drop = 0.1
- errors = 0
- result = pass

## Output files

| File | Bytes |
|---|---|
| chunks/chunk_-1_-1.glb | 1503416 |
| chunks/chunk_-1_-1.glb.import | 1226 |
| chunks/chunk_-1_-2.glb | 27016 |
| chunks/chunk_-1_-2.glb.import | 1227 |
| chunks/chunk_-1_0.glb | 1566856 |
| chunks/chunk_-1_0.glb.import | 1224 |
| chunks/chunk_-1_1.glb | 27012 |
| chunks/chunk_-1_1.glb.import | 1224 |
| chunks/chunk_-2_-1.glb | 27016 |
| chunks/chunk_-2_-1.glb.import | 1227 |
| chunks/chunk_-2_-2.glb | 9152 |
| chunks/chunk_-2_-2.glb.import | 1227 |
| chunks/chunk_-2_0.glb | 27020 |
| chunks/chunk_-2_0.glb.import | 1224 |
| chunks/chunk_-2_1.glb | 9144 |
| chunks/chunk_-2_1.glb.import | 1224 |
| chunks/chunk_0_-1.glb | 1465288 |
| chunks/chunk_0_-1.glb.import | 1224 |
| chunks/chunk_0_-2.glb | 27016 |
| chunks/chunk_0_-2.glb.import | 1224 |
| chunks/chunk_0_0.glb | 1260300 |
| chunks/chunk_0_0.glb.import | 1221 |
| chunks/chunk_0_1.glb | 27008 |
| chunks/chunk_0_1.glb.import | 1221 |
| chunks/chunk_1_-1.glb | 27008 |
| chunks/chunk_1_-1.glb.import | 1224 |
| chunks/chunk_1_-2.glb | 9144 |
| chunks/chunk_1_-2.glb.import | 1224 |
| chunks/chunk_1_0.glb | 27008 |
| chunks/chunk_1_0.glb.import | 1221 |
| chunks/chunk_1_1.glb | 9136 |
| chunks/chunk_1_1.glb.import | 1221 |
| features.json | 61366 |
| map.json | 10946 |
| map.tscn | 7619 |
| preview_compare.png | 414154 |
| preview_generated.png | 292002 |
| preview_source.png | 108569 |

## Previews

![compare](preview_compare.png)
![source](preview_source.png)
![generated](preview_generated.png)

---

© OpenStreetMap contributors (ODbL)  
Copernicus DEM GLO-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018, provided under COPERNICUS by the European Union and ESA  
