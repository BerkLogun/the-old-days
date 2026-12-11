# Map report: buca_ataturk

Buca — Atatürk Mahallesi + Hasanağa Parkı

**Status: WARN** (0 failed, 2 warnings) - validated 2026-12-11T16:18:54+00:00 by olddays-mapgen 0.1.0

## Summary

| | |
|---|---|
| CRS / origin | EPSG:32635 E516011.0 N4247864.0 (lat 38.378828, lon 27.18331) |
| Area (WGS84) | S 38.372782 W 27.176065 N 38.384880 E 27.190552 |
| Area (local m) | x -631.6..631.1, y -672.1..672.9 (1263 x 1345 m) |
| Buildings | 1245 (height: real 1, from levels 0, estimated 1244) |
| Road segments | 252: living_street 49, primary 2, residential 160, secondary 9, secondary_link 1, service 26, unclassified 5 |
| Road width source | estimated:class_default 248, estimated:lanes 4 |
| Paths | 61: cycleway 2, footway 55, path 4 |
| Green spaces | 12: park 6, pitch 4, playground 2 |
| Trees | OSM 0, procedural 980 |
| Terrain | grid [49, 57] at [24.27, 30.83] m, elevation -36.83..36.59 m local ([88.17, 161.59] m abs), mesh 4.0 m |
| Meshes | 144 chunks, 642 meshes, 1261258 triangles (render 898672, collision 362586) |
| Output size | 54.8 MB (GLB 51.9 MB) |

## Estimated vs source-derived

| What | From source | Estimated |
|---|---|---|
| Building heights | 1 | 1244 |
| Road widths | 0 | 252 |
| Sidewalks | 0 | all (103082 triangles; beside 171 roads, 168 of them without a sidewalk tag) |
| Trees | 0 | 980 |

## Checks

| Check | Status | Result |
|---|---|---|
| building_footprints | WARN | 1 of 1245 roof outlines differ only where source footprints overlap each other (OSM data: way/895994709); every other outline = footprint |
| network_range | WARN | positions beyond the +-327 m network limit: \|x\| up to 632 m, \|y\| up to 673 m; split into 2 x 3 maps of <= 634 m each, every one with its own origin, or widen the position encoding in movement_replicator.gd |
| crs | PASS | EPSG:32635, origin E516011 N4247864 (38.378828, 27.183310) consistent everywhere |
| determinism | PASS | 149 stage files identical to the previous run |
| geographic_bounds | PASS | all vertices inside the area bbox + 40 m margin; terrain covers the area |
| geometry_validity | PASS | 1609 features valid; repaired 0, dropped 0 |
| glb_integrity | PASS | 144 GLBs parse; nodes, -colonly hints, triangle counts, materials and bounds match the manifest |
| godot_probe | PASS | map.tscn loads in Godot: chunks=144, collision_bodies=270, grid_hit_ratio=1.0, spawn_hits=8 |
| inputs | PASS | all stage outputs present (144 chunks) |
| materials | PASS | 10 materials, all in common.MATERIALS with a .tres |
| mesh_validity | PASS | 642 objects, 1261258 triangles: finite, indices in range, uvs present, collision per chunk |
| output_consistency | PASS | map.json hashes match (146 files), every chunk has a GLB, map.tscn references resolve |
| previews | PASS | wrote preview_compare.png, preview_generated.png, preview_source.png |
| road_connectivity | PASS | source: 251 roads in 15 connected components; generated surface: 13 pieces; 99.8 % of centreline samples on the surface |
| spawn_points | PASS | 8 spawn points on walkable surfaces |
| terrain_alignment | PASS | surfaces on the terrain: Roads +0.030..+0.030 m, Paths +0.030..+0.030 m, Green +0.020..+0.020 m, Sidewalks -0.050..+0.100 m, 1245 building bases below ground |
| unit_scale | PASS | metres everywhere: road width ratio 1.000, building height ratio 1.000, chunk 128 m |

## Triangles per object

| Object | Kind | Meshes | Vertices | Triangles |
|---|---|---|---|---|
| BuildingCollision | collision | 53 | 10540 | 13320 |
| Buildings | render | 53 | 854707 | 428700 |
| Green | render | 23 | 15628 | 20903 |
| Paths | render | 24 | 9377 | 10130 |
| Roads | render | 55 | 31058 | 37957 |
| SidewalkCollision | collision | 54 | 75978 | 103082 |
| Sidewalks | render | 54 | 104068 | 103082 |
| Terrain | render | 144 | 129434 | 239136 |
| TerrainCollision | collision | 144 | 126592 | 236384 |
| TreeCollision | collision | 19 | 7840 | 9800 |
| Trees | render | 19 | 73438 | 58764 |

## Warnings

- process: network_range: the area reaches 673 m from the origin (> ±327 m movement range)
- process: osm: 2 pair(s) of building footprints overlap in the source (2.9 m² in all); kept as mapped
- network_range: positions beyond the +-327 m network limit: |x| up to 632 m, |y| up to 673 m; split into 2 x 3 maps of <= 634 m each, every one with its own origin, or widen the position encoding in movement_replicator.gd
- building_footprints: 1 of 1245 roof outlines differ only where source footprints overlap each other (OSM data: way/895994709); every other outline = footprint

## Godot probe

Status: PASS
- map = buca_ataturk
- chunks = 144
- chunks_without_collision = 0
- collision_bodies = 270
- collision_shapes = 270
- trimesh_shapes = 270
- mesh_instances = 372
- mesh_surfaces = 482
- triangles = 898672
- materials = M_MapAsphalt,M_MapCurb,M_MapFacade,M_MapGrass,M_MapPath,M_MapPlaza,M_MapRoof,M_MapSidewalk,M_MapTerrain,M_MapTree
- materials_unresolved = 0
- materials_non_retro = 0
- grid_rays = 125993
- grid_hits = 125993
- grid_hit_ratio = 1.0
- hit_bodies = BuildingCollision:14067,SidewalkCollision:3348,TerrainCollision:108573,TreeCollision:5
- spawn_points = 8
- spawn_hits = 8
- spawn_max_drop = 0.1
- errors = 0
- result = pass

## Output files

| File | Bytes |
|---|---|
| chunks/chunk_-1_-1.glb | 197764 |
| chunks/chunk_-1_-1.glb.import | 1225 |
| chunks/chunk_-1_-2.glb | 1972644 |
| chunks/chunk_-1_-2.glb.import | 1225 |
| chunks/chunk_-1_-3.glb | 1988256 |
| chunks/chunk_-1_-3.glb.import | 1225 |
| chunks/chunk_-1_-4.glb | 641664 |
| chunks/chunk_-1_-4.glb.import | 1225 |
| chunks/chunk_-1_-5.glb | 74896 |
| chunks/chunk_-1_-5.glb.import | 1225 |
| chunks/chunk_-1_-6.glb | 53172 |
| chunks/chunk_-1_-6.glb.import | 1225 |
| chunks/chunk_-1_0.glb | 970508 |
| chunks/chunk_-1_0.glb.import | 1222 |
| chunks/chunk_-1_1.glb | 307156 |
| chunks/chunk_-1_1.glb.import | 1222 |
| chunks/chunk_-1_2.glb | 75896 |
| chunks/chunk_-1_2.glb.import | 1222 |
| chunks/chunk_-1_3.glb | 97472 |
| chunks/chunk_-1_3.glb.import | 1221 |
| chunks/chunk_-1_4.glb | 74896 |
| chunks/chunk_-1_4.glb.import | 1222 |
| chunks/chunk_-1_5.glb | 53172 |
| chunks/chunk_-1_5.glb.import | 1222 |
| chunks/chunk_-2_-1.glb | 1524524 |
| chunks/chunk_-2_-1.glb.import | 1225 |
| chunks/chunk_-2_-2.glb | 971092 |
| chunks/chunk_-2_-2.glb.import | 1225 |
| chunks/chunk_-2_-3.glb | 603436 |
| chunks/chunk_-2_-3.glb.import | 1225 |
| chunks/chunk_-2_-4.glb | 95384 |
| chunks/chunk_-2_-4.glb.import | 1225 |
| chunks/chunk_-2_-5.glb | 74896 |
| chunks/chunk_-2_-5.glb.import | 1224 |
| chunks/chunk_-2_-6.glb | 53180 |
| chunks/chunk_-2_-6.glb.import | 1224 |
| chunks/chunk_-2_0.glb | 1137988 |
| chunks/chunk_-2_0.glb.import | 1222 |
| chunks/chunk_-2_1.glb | 477824 |
| chunks/chunk_-2_1.glb.import | 1222 |
| chunks/chunk_-2_2.glb | 571016 |
| chunks/chunk_-2_2.glb.import | 1222 |
| chunks/chunk_-2_3.glb | 976344 |
| chunks/chunk_-2_3.glb.import | 1222 |
| chunks/chunk_-2_4.glb | 280628 |
| chunks/chunk_-2_4.glb.import | 1222 |
| chunks/chunk_-2_5.glb | 53172 |
| chunks/chunk_-2_5.glb.import | 1221 |
| chunks/chunk_-3_-1.glb | 1173576 |
| chunks/chunk_-3_-1.glb.import | 1225 |
| chunks/chunk_-3_-2.glb | 1164880 |
| chunks/chunk_-3_-2.glb.import | 1225 |
| chunks/chunk_-3_-3.glb | 649692 |
| chunks/chunk_-3_-3.glb.import | 1225 |
| chunks/chunk_-3_-4.glb | 74896 |
| chunks/chunk_-3_-4.glb.import | 1225 |
| chunks/chunk_-3_-5.glb | 74896 |
| chunks/chunk_-3_-5.glb.import | 1225 |
| chunks/chunk_-3_-6.glb | 53180 |
| chunks/chunk_-3_-6.glb.import | 1225 |
| chunks/chunk_-3_0.glb | 512056 |
| chunks/chunk_-3_0.glb.import | 1222 |
| chunks/chunk_-3_1.glb | 855424 |
| chunks/chunk_-3_1.glb.import | 1222 |
| chunks/chunk_-3_2.glb | 790016 |
| chunks/chunk_-3_2.glb.import | 1222 |
| chunks/chunk_-3_3.glb | 1134464 |
| chunks/chunk_-3_3.glb.import | 1221 |
| chunks/chunk_-3_4.glb | 1054696 |
| chunks/chunk_-3_4.glb.import | 1221 |
| chunks/chunk_-3_5.glb | 120692 |
| chunks/chunk_-3_5.glb.import | 1222 |
| chunks/chunk_-4_-1.glb | 932836 |
| chunks/chunk_-4_-1.glb.import | 1225 |
| chunks/chunk_-4_-2.glb | 758928 |
| chunks/chunk_-4_-2.glb.import | 1225 |
| chunks/chunk_-4_-3.glb | 149528 |
| chunks/chunk_-4_-3.glb.import | 1225 |
| chunks/chunk_-4_-4.glb | 74896 |
| chunks/chunk_-4_-4.glb.import | 1225 |
| chunks/chunk_-4_-5.glb | 74896 |
| chunks/chunk_-4_-5.glb.import | 1225 |
| chunks/chunk_-4_-6.glb | 53176 |
| chunks/chunk_-4_-6.glb.import | 1225 |
| chunks/chunk_-4_0.glb | 518468 |
| chunks/chunk_-4_0.glb.import | 1221 |
| chunks/chunk_-4_1.glb | 506880 |
| chunks/chunk_-4_1.glb.import | 1222 |
| chunks/chunk_-4_2.glb | 389128 |
| chunks/chunk_-4_2.glb.import | 1221 |
| chunks/chunk_-4_3.glb | 951424 |
| chunks/chunk_-4_3.glb.import | 1221 |
| chunks/chunk_-4_4.glb | 659868 |
| chunks/chunk_-4_4.glb.import | 1222 |
| chunks/chunk_-4_5.glb | 53176 |
| chunks/chunk_-4_5.glb.import | 1222 |
| chunks/chunk_-5_-1.glb | 1009996 |
| chunks/chunk_-5_-1.glb.import | 1225 |
| chunks/chunk_-5_-2.glb | 223308 |
| chunks/chunk_-5_-2.glb.import | 1224 |
| chunks/chunk_-5_-3.glb | 74872 |
| chunks/chunk_-5_-3.glb.import | 1224 |
| chunks/chunk_-5_-4.glb | 74896 |
| chunks/chunk_-5_-4.glb.import | 1225 |
| chunks/chunk_-5_-5.glb | 74896 |
| chunks/chunk_-5_-5.glb.import | 1224 |
| chunks/chunk_-5_-6.glb | 53180 |
| chunks/chunk_-5_-6.glb.import | 1225 |
| chunks/chunk_-5_0.glb | 980212 |
| chunks/chunk_-5_0.glb.import | 1221 |
| chunks/chunk_-5_1.glb | 337424 |
| chunks/chunk_-5_1.glb.import | 1222 |
| chunks/chunk_-5_2.glb | 630712 |
| chunks/chunk_-5_2.glb.import | 1221 |
| chunks/chunk_-5_3.glb | 523248 |
| chunks/chunk_-5_3.glb.import | 1222 |
| chunks/chunk_-5_4.glb | 128084 |
| chunks/chunk_-5_4.glb.import | 1222 |
| chunks/chunk_-5_5.glb | 53172 |
| chunks/chunk_-5_5.glb.import | 1222 |
| chunks/chunk_-6_-1.glb | 21788 |
| chunks/chunk_-6_-1.glb.import | 1225 |
| chunks/chunk_-6_-2.glb | 21780 |
| chunks/chunk_-6_-2.glb.import | 1225 |
| chunks/chunk_-6_-3.glb | 21784 |
| chunks/chunk_-6_-3.glb.import | 1225 |
| chunks/chunk_-6_-4.glb | 21784 |
| chunks/chunk_-6_-4.glb.import | 1225 |
| chunks/chunk_-6_-5.glb | 21784 |
| chunks/chunk_-6_-5.glb.import | 1225 |
| chunks/chunk_-6_-6.glb | 13728 |
| chunks/chunk_-6_-6.glb.import | 1225 |
| chunks/chunk_-6_0.glb | 21788 |
| chunks/chunk_-6_0.glb.import | 1221 |
| chunks/chunk_-6_1.glb | 21788 |
| chunks/chunk_-6_1.glb.import | 1222 |
| chunks/chunk_-6_2.glb | 21788 |
| chunks/chunk_-6_2.glb.import | 1221 |
| chunks/chunk_-6_3.glb | 21788 |
| chunks/chunk_-6_3.glb.import | 1222 |
| chunks/chunk_-6_4.glb | 21784 |
| chunks/chunk_-6_4.glb.import | 1222 |
| chunks/chunk_-6_5.glb | 13732 |
| chunks/chunk_-6_5.glb.import | 1222 |
| chunks/chunk_0_-1.glb | 680016 |
| chunks/chunk_0_-1.glb.import | 1221 |
| chunks/chunk_0_-2.glb | 1612236 |
| chunks/chunk_0_-2.glb.import | 1222 |
| chunks/chunk_0_-3.glb | 1549388 |
| chunks/chunk_0_-3.glb.import | 1222 |
| chunks/chunk_0_-4.glb | 1388644 |
| chunks/chunk_0_-4.glb.import | 1222 |
| chunks/chunk_0_-5.glb | 74896 |
| chunks/chunk_0_-5.glb.import | 1222 |
| chunks/chunk_0_-6.glb | 53180 |
| chunks/chunk_0_-6.glb.import | 1222 |
| chunks/chunk_0_0.glb | 533532 |
| chunks/chunk_0_0.glb.import | 1219 |
| chunks/chunk_0_1.glb | 74892 |
| chunks/chunk_0_1.glb.import | 1219 |
| chunks/chunk_0_2.glb | 74896 |
| chunks/chunk_0_2.glb.import | 1218 |
| chunks/chunk_0_3.glb | 74892 |
| chunks/chunk_0_3.glb.import | 1219 |
| chunks/chunk_0_4.glb | 74892 |
| chunks/chunk_0_4.glb.import | 1219 |
| chunks/chunk_0_5.glb | 53172 |
| chunks/chunk_0_5.glb.import | 1217 |
| chunks/chunk_1_-1.glb | 239928 |
| chunks/chunk_1_-1.glb.import | 1222 |
| chunks/chunk_1_-2.glb | 1195272 |
| chunks/chunk_1_-2.glb.import | 1222 |
| chunks/chunk_1_-3.glb | 1447064 |
| chunks/chunk_1_-3.glb.import | 1222 |
| chunks/chunk_1_-4.glb | 1604200 |
| chunks/chunk_1_-4.glb.import | 1221 |
| chunks/chunk_1_-5.glb | 878432 |
| chunks/chunk_1_-5.glb.import | 1222 |
| chunks/chunk_1_-6.glb | 53176 |
| chunks/chunk_1_-6.glb.import | 1222 |
| chunks/chunk_1_0.glb | 111776 |
| chunks/chunk_1_0.glb.import | 1219 |
| chunks/chunk_1_1.glb | 74896 |
| chunks/chunk_1_1.glb.import | 1219 |
| chunks/chunk_1_2.glb | 74892 |
| chunks/chunk_1_2.glb.import | 1218 |
| chunks/chunk_1_3.glb | 74892 |
| chunks/chunk_1_3.glb.import | 1218 |
| chunks/chunk_1_4.glb | 74896 |
| chunks/chunk_1_4.glb.import | 1219 |
| chunks/chunk_1_5.glb | 53172 |
| chunks/chunk_1_5.glb.import | 1218 |
| chunks/chunk_2_-1.glb | 189856 |
| chunks/chunk_2_-1.glb.import | 1221 |
| chunks/chunk_2_-2.glb | 503448 |
| chunks/chunk_2_-2.glb.import | 1222 |
| chunks/chunk_2_-3.glb | 1307772 |
| chunks/chunk_2_-3.glb.import | 1222 |
| chunks/chunk_2_-4.glb | 1364824 |
| chunks/chunk_2_-4.glb.import | 1222 |
| chunks/chunk_2_-5.glb | 1601208 |
| chunks/chunk_2_-5.glb.import | 1222 |
| chunks/chunk_2_-6.glb | 68712 |
| chunks/chunk_2_-6.glb.import | 1221 |
| chunks/chunk_2_0.glb | 74896 |
| chunks/chunk_2_0.glb.import | 1219 |
| chunks/chunk_2_1.glb | 74888 |
| chunks/chunk_2_1.glb.import | 1219 |
| chunks/chunk_2_2.glb | 74892 |
| chunks/chunk_2_2.glb.import | 1219 |
| chunks/chunk_2_3.glb | 74892 |
| chunks/chunk_2_3.glb.import | 1219 |
| chunks/chunk_2_4.glb | 74892 |
| chunks/chunk_2_4.glb.import | 1219 |
| chunks/chunk_2_5.glb | 53164 |
| chunks/chunk_2_5.glb.import | 1219 |
| chunks/chunk_3_-1.glb | 74892 |
| chunks/chunk_3_-1.glb.import | 1221 |
| chunks/chunk_3_-2.glb | 424532 |
| chunks/chunk_3_-2.glb.import | 1220 |
| chunks/chunk_3_-3.glb | 1082888 |
| chunks/chunk_3_-3.glb.import | 1221 |
| chunks/chunk_3_-4.glb | 1509064 |
| chunks/chunk_3_-4.glb.import | 1221 |
| chunks/chunk_3_-5.glb | 719344 |
| chunks/chunk_3_-5.glb.import | 1222 |
| chunks/chunk_3_-6.glb | 133624 |
| chunks/chunk_3_-6.glb.import | 1222 |
| chunks/chunk_3_0.glb | 74892 |
| chunks/chunk_3_0.glb.import | 1218 |
| chunks/chunk_3_1.glb | 74888 |
| chunks/chunk_3_1.glb.import | 1219 |
| chunks/chunk_3_2.glb | 74892 |
| chunks/chunk_3_2.glb.import | 1219 |
| chunks/chunk_3_3.glb | 74888 |
| chunks/chunk_3_3.glb.import | 1218 |
| chunks/chunk_3_4.glb | 74888 |
| chunks/chunk_3_4.glb.import | 1219 |
| chunks/chunk_3_5.glb | 53172 |
| chunks/chunk_3_5.glb.import | 1219 |
| chunks/chunk_4_-1.glb | 74892 |
| chunks/chunk_4_-1.glb.import | 1222 |
| chunks/chunk_4_-2.glb | 119924 |
| chunks/chunk_4_-2.glb.import | 1222 |
| chunks/chunk_4_-3.glb | 514112 |
| chunks/chunk_4_-3.glb.import | 1222 |
| chunks/chunk_4_-4.glb | 442204 |
| chunks/chunk_4_-4.glb.import | 1221 |
| chunks/chunk_4_-5.glb | 74888 |
| chunks/chunk_4_-5.glb.import | 1222 |
| chunks/chunk_4_-6.glb | 53176 |
| chunks/chunk_4_-6.glb.import | 1222 |
| chunks/chunk_4_0.glb | 74892 |
| chunks/chunk_4_0.glb.import | 1219 |
| chunks/chunk_4_1.glb | 74892 |
| chunks/chunk_4_1.glb.import | 1219 |
| chunks/chunk_4_2.glb | 74892 |
| chunks/chunk_4_2.glb.import | 1219 |
| chunks/chunk_4_3.glb | 74892 |
| chunks/chunk_4_3.glb.import | 1219 |
| chunks/chunk_4_4.glb | 74888 |
| chunks/chunk_4_4.glb.import | 1219 |
| chunks/chunk_4_5.glb | 53168 |
| chunks/chunk_4_5.glb.import | 1219 |
| chunks/chunk_5_-1.glb | 21780 |
| chunks/chunk_5_-1.glb.import | 1222 |
| chunks/chunk_5_-2.glb | 21776 |
| chunks/chunk_5_-2.glb.import | 1222 |
| chunks/chunk_5_-3.glb | 21776 |
| chunks/chunk_5_-3.glb.import | 1221 |
| chunks/chunk_5_-4.glb | 21776 |
| chunks/chunk_5_-4.glb.import | 1222 |
| chunks/chunk_5_-5.glb | 21776 |
| chunks/chunk_5_-5.glb.import | 1221 |
| chunks/chunk_5_-6.glb | 13728 |
| chunks/chunk_5_-6.glb.import | 1222 |
| chunks/chunk_5_0.glb | 21776 |
| chunks/chunk_5_0.glb.import | 1219 |
| chunks/chunk_5_1.glb | 21776 |
| chunks/chunk_5_1.glb.import | 1219 |
| chunks/chunk_5_2.glb | 21776 |
| chunks/chunk_5_2.glb.import | 1219 |
| chunks/chunk_5_3.glb | 21776 |
| chunks/chunk_5_3.glb.import | 1219 |
| chunks/chunk_5_4.glb | 21776 |
| chunks/chunk_5_4.glb.import | 1219 |
| chunks/chunk_5_5.glb | 13724 |
| chunks/chunk_5_5.glb.import | 1219 |
| features.json | 436295 |
| map.json | 61836 |
| map.tscn | 55565 |
| preview_compare.png | 1181527 |
| preview_generated.png | 919241 |
| preview_source.png | 209722 |

## Previews

![compare](preview_compare.png)
![source](preview_source.png)
![generated](preview_generated.png)

---

© OpenStreetMap contributors (ODbL)  
Copernicus DEM GLO-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018, provided under COPERNICUS by the European Union and ESA  
