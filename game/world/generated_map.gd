extends Node3D
## Root of a generated real-world map (res://generated_maps/<map_id>/map.tscn,
## written by tools/mapgen export; docs/mapgen/DESIGN.md "Rendering"). Sets up,
## once, how the map is drawn; nothing here runs per frame:
##
## - Shadows: flat ground layers (terrain, roads, sidewalks, paths, green) and
##   the far building LODs never cast shadows (they can't shade anything the
##   player sees; the sun's shadow distance is short anyway).
## - Distance: nothing is drawn beyond draw_distance_m (the afternoon fog has
##   hidden it by then); [member camera_far] is the matching camera far plane.
## - Building LODs (hierarchical): every BuildingsLod_<a>_<b> mesh (walls + flat
##   roof per building of one cell) is drawn from lod_distance_m to
##   draw_distance_m; the detailed Buildings_<a>_<b> cells inside it are its
##   visibility children, drawn exactly when it is not (closer than
##   lod_distance_m, with lod_margin_m of hysteresis). Trees the same way: every
##   Trees_<a>_<b> cell (detailed trees) is a visibility child of its
##   TreesLod_<a>_<b> cell (16-26 triangle stand-ins), drawn from
##   tree_lod_distance_m to tree_distance_m. Maps without TreesLod (before
##   v0.3): Trees_<a>_<b> cells stop at tree_distance_m.
##
## Mesh names (from the GLB, one node per manifest object): "<Kind>" for whole
## chunk objects, "<Kind>_<a>_<b>" for cell <a>, <b> of the chunk (cell size per
## kind in metadata/render.cells). Settings: metadata/render (written by the
## generator), falling back to DEFAULT_RENDER key by key; [member overrides]
## (tests and benchmarks only) win over both.

const DEFAULT_RENDER := {
	"no_shadow": ["Terrain", "Roads", "Sidewalks", "Paths", "Green", "BuildingsLod", "TreesLod"],
	"draw_distance_m": 260.0,
	"lod_distance_m": 110.0,
	"lod_margin_m": 8.0,
	"tree_distance_m": 200.0,
	"tree_lod_distance_m": 90.0,
	"camera_far_m": 300.0,
	"cells": {},
}

## Tests/benchmarks: settings that win over the map's own (set before the map
## enters the tree). Extra keys: "lod" (false = detailed buildings everywhere, no
## far LODs) and "shadows_all" (true = every mesh casts shadows, as before).
static var overrides := {}

## The settings in use (after _ready).
var render := {}
## Camera far plane matching the draw distance (metres).
var camera_far := 300.0


func _ready() -> void:
	configure()


## (Re)applies the settings: the map's own, then [member overrides], then [param extra]
## (e.g. a test's overview camera far above the map: a longer draw distance).
func configure(extra: Dictionary = {}) -> void:
	render = DEFAULT_RENDER.duplicate(true)
	var own: Variant = get_meta(&"render", {})
	if own is Dictionary:
		render.merge(own, true)
	render.merge(overrides, true)
	render.merge(extra, true)
	camera_far = float(render.camera_far_m)
	var chunks := get_node_or_null("Chunks")
	if chunks != null:
		for chunk in chunks.get_children():
			_set_up_chunk(chunk)


## The kind of a mesh node: "Buildings_1_0" -> "Buildings".
static func kind_of(node_name: String) -> String:
	var cut := node_name.find("_")
	return node_name if cut < 0 else node_name.substr(0, cut)


## The cell of a mesh node: "Buildings_1_0" -> (1, 0); (-1, -1) for whole-chunk objects.
static func cell_of(node_name: String) -> Vector2i:
	var parts := node_name.split("_")
	if parts.size() != 3 or not parts[1].is_valid_int() or not parts[2].is_valid_int():
		return Vector2i(-1, -1)
	return Vector2i(int(parts[1]), int(parts[2]))


func _set_up_chunk(chunk: Node) -> void:
	var no_shadow: Array = render.no_shadow
	var shadows_all := bool(render.get("shadows_all", false))
	var use_lod := bool(render.get("lod", true))
	var draw := float(render.draw_distance_m)
	var margin := float(render.lod_margin_m)
	var cells: Dictionary = render.cells
	var lods := {}  # Vector2i cell -> MeshInstance3D
	var tree_lods := {}  # Vector2i cell -> MeshInstance3D
	var meshes: Array[MeshInstance3D] = []
	for child in chunk.get_children():
		var mesh := child as MeshInstance3D
		if mesh == null or kind_of(mesh.name) == "TreesShadow":
			continue
		meshes.append(mesh)
		var kind := kind_of(mesh.name)
		mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		if not shadows_all and kind in no_shadow:
			mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if kind == "BuildingsLod":
			lods[cell_of(mesh.name)] = mesh
		elif kind == "TreesLod":
			tree_lods[cell_of(mesh.name)] = mesh
	for mesh in meshes:
		var kind := kind_of(mesh.name)
		var cell := cell_of(mesh.name)
		match kind:
			"BuildingsLod":
				mesh.visible = use_lod
				if not use_lod:
					continue
				mesh.visibility_range_begin = float(render.lod_distance_m)
				mesh.visibility_range_begin_margin = margin
				mesh.visibility_range_end = draw
				mesh.visibility_range_end_margin = margin
			"Buildings":
				var lod: MeshInstance3D = null
				if use_lod and cell.x >= 0:
					var ratio := float(cells.get("Buildings", 1.0)) / float(cells.get("BuildingsLod", 1.0))
					lod = lods.get(Vector2i(floori(cell.x * ratio), floori(cell.y * ratio)))
				mesh.visibility_parent = NodePath()
				mesh.visibility_range_end = 0.0
				if lod != null:
					mesh.visibility_parent = mesh.get_path_to(lod)
				elif cell.x >= 0:
					mesh.visibility_range_end = draw
					mesh.visibility_range_end_margin = margin
			"TreesLod":
				mesh.visible = use_lod
				if not use_lod:
					continue
				mesh.visibility_range_begin = float(render.tree_lod_distance_m)
				mesh.visibility_range_begin_margin = margin
				mesh.visibility_range_end = float(render.tree_distance_m)
				mesh.visibility_range_end_margin = margin
			"Trees":
				var tree_lod: MeshInstance3D = null
				if use_lod and cell.x >= 0:
					var tree_ratio := float(cells.get("Trees", 1.0)) / float(cells.get("TreesLod", 1.0))
					tree_lod = tree_lods.get(Vector2i(floori(cell.x * tree_ratio), floori(cell.y * tree_ratio)))
				mesh.visibility_parent = NodePath()
				mesh.visibility_range_end = 0.0
				var proxy := _tree_shadow(chunk, mesh, tree_lod)
				if tree_lod != null:
					mesh.visibility_parent = mesh.get_path_to(tree_lod)
					# The detailed trees' shadow comes from their stand-ins (a quarter of the
					# triangles in every shadow split; the stand-in sits inside the tree).
					if not shadows_all and mesh.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
						mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
						proxy.visible = true
						proxy.visibility_range_end = float(render.tree_lod_distance_m)
						proxy.visibility_range_end_margin = margin
				elif cell.x >= 0:
					mesh.visibility_range_end = float(render.tree_distance_m)
					mesh.visibility_range_end_margin = margin


## The shadow-only twin of a Trees_<a>_<b> cell ("TreesShadow_<a>_<b>": the cell's
## TreesLod mesh, cast_shadow = shadows only), created once, hidden unless used.
func _tree_shadow(chunk: Node, trees: MeshInstance3D, tree_lod: MeshInstance3D) -> MeshInstance3D:
	var name := "TreesShadow" + String(trees.name).substr(5)
	var proxy := chunk.get_node_or_null(NodePath(name)) as MeshInstance3D
	if proxy == null:
		proxy = MeshInstance3D.new()
		proxy.name = name
		proxy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		chunk.add_child(proxy)
	proxy.visible = false
	if tree_lod != null:
		proxy.mesh = tree_lod.mesh
		proxy.transform = tree_lod.transform
	return proxy

