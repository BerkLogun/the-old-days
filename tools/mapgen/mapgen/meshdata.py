"""Mesh data passed between the geometry builders, the chunker and the Blender stage.

Coordinates everywhere in Python are LOCAL METRIC, Blender axes:
	x = metres east of the map origin, y = metres north, z = metres above the
	map's vertical origin (map.json "vertical_origin_m", a DEM elevation).
Blender's glTF exporter (+Y up) turns (x, y, z) into Godot (x, z, -y), so in
Godot +X is east, +Y is up and -Z is north; 1 unit = 1 metre.

See docs/mapgen/DESIGN.md for the full contract.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, Protocol

import numpy as np

# Render objects (one per chunk, merged by material inside) and their collision
# twins. Collision objects get Godot's "-colonly" import hint (trimesh StaticBody3D,
# not drawn). Names are PascalCase; the Godot node name is the name without the hint.
# These are object KINDS: kinds in geometry/lod.py CELL_SIZES are split into render
# cells inside each chunk, one object "<Kind>_<a>_<b>" per cell (DESIGN.md "Rendering").
# BuildingsLod: the far stand-in of Buildings (geometry/lod.py), drawn instead of them
# beyond the LOD distance; it has no collision twin.
RENDER_OBJECTS = ("Terrain", "Roads", "Sidewalks", "Paths", "Green", "Buildings", "BuildingsLod", "Trees", "TreesLod", "Urban")
COLLISION_OBJECTS = ("TerrainCollision", "SidewalkCollision", "BuildingCollision", "TreeCollision", "UrbanCollision")
COLLISION_HINT = "-colonly"
LAYERS = ("terrain", "roads", "buildings", "green", "urban", "collision")


@dataclass
class MeshPart:
	"""Triangles a builder produced for one object, in local metric coordinates.

	object_name: one of RENDER_OBJECTS or COLLISION_OBJECTS.
	vertices: (N, 3) float64 local metric (x east, y north, z up).
	faces: (M, 3) int indices into vertices, counter-clockwise seen from outside
		(normals point out / up).
	uvs: (N, 2) float per vertex for render parts; None for collision parts.
		retro_world materials ignore UVs (they project in world space) but
		every render part still carries them (planar x/y in metres is fine).
	materials: material names (keys of common.MATERIALS) used by this part.
	face_materials: (M,) int index into `materials` per face; None = all faces use materials[0].
	feature_ids: ids (e.g. "way/123") of the source features this part was built from.
	chunk_key: (i, j) to force a chunk (buildings/trees: chunk of their centroid);
		None = the chunker clips the part along chunk borders (terrain, ground surfaces).
	anchor: (x, y) local metric point that picks the render cell of a part of a celled
		kind (geometry/lod.py CELL_SIZES); None = each connected piece of the part goes
		to the cell of its own bounding-box centre (e.g. the trees of a chunk).
	"""

	object_name: str
	vertices: np.ndarray
	faces: np.ndarray
	uvs: np.ndarray | None = None
	materials: list[str] = field(default_factory=list)
	face_materials: np.ndarray | None = None
	feature_ids: list[str] = field(default_factory=list)
	chunk_key: tuple[int, int] | None = None
	anchor: tuple[float, float] | None = None

	@property
	def is_collision(self) -> bool:
		return self.object_name in COLLISION_OBJECTS

	def triangle_count(self) -> int:
		return int(len(self.faces))


class TerrainSampler(Protocol):
	"""Ground height lookup built by geometry/terrain.py (bilinear over the terrain mesh grid).

	height_at must return EXACTLY the height of the generated terrain surface at
	(x, y) (the same interpolation the terrain mesh uses), so draped surfaces and
	building bases sit on the drawn ground.
	"""

	def height_at(self, xs: np.ndarray, ys: np.ndarray) -> np.ndarray: ...


@dataclass
class GenerationContext:
	"""Everything a geometry builder needs. Built by generate.py."""

	config: Any                      # mapgen.config.MapConfig
	features: list[dict]             # processed features (see DESIGN.md "processed/features.json")
	area: Any                        # shapely Polygon/MultiPolygon, local metric: the map area
	terrain: TerrainSampler | None = None
	warnings: list[str] = field(default_factory=list)
	stats: dict[str, Any] = field(default_factory=dict)

	def warn(self, message: str) -> None:
		self.warnings.append(message)

	def features_of(self, *kinds: str) -> list[dict]:
		return [f for f in self.features if f["kind"] in kinds]
