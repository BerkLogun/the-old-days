@tool
extends EditorScenePostImport
## Runs when Godot imports a model exported from Blender (set as the default
## import script for scenes in project.godot, so every .glb gets it).
##
## - Each material named M_Name is replaced by res://assets/materials/M_Name.tres,
##   so the game's retro materials are the source of truth and restyling never
##   needs a re-export.
## - Each empty named SOCKET_Name becomes a Marker3D called Name, which is what
##   ItemModel.marker() and friends look for.
## See docs/ASSET_PIPELINE.md.

const MATERIALS_DIR := "res://assets/materials/"
const SOCKET_PREFIX := "SOCKET_"


func _post_import(scene: Node) -> Object:
	_process_node(scene, scene)
	return scene


func _process_node(node: Node, root: Node) -> void:
	for child in node.get_children():
		_process_node(child, root)
	if node is ImporterMeshInstance3D or node is MeshInstance3D:
		_map_materials(node)
	if node != root and node.name.begins_with(SOCKET_PREFIX):
		_make_marker(node as Node3D, root)


func _map_materials(node: Node) -> void:
	var mesh: Resource = node.get(&"mesh")
	if mesh == null:
		return
	for i in mesh.get_surface_count():
		var current: Material = mesh.call(&"get_surface_material" if mesh is ImporterMesh else &"surface_get_material", i)
		var mat_name := current.resource_name if current != null else ""
		var path := MATERIALS_DIR + mat_name + ".tres"
		if not mat_name.begins_with("M_") or not ResourceLoader.exists(path):
			push_error("%s: material \"%s\" has no %s (see docs/ASSET_PIPELINE.md)." % [
				get_source_file(), mat_name, path])
			continue
		mesh.call(&"set_surface_material" if mesh is ImporterMesh else &"surface_set_material", i, load(path))


func _make_marker(node: Node3D, root: Node) -> void:
	var marker := Marker3D.new()
	marker.name = String(node.name).trim_prefix(SOCKET_PREFIX)
	marker.transform = node.transform
	marker.gizmo_extents = 0.02
	var parent := node.get_parent()
	var index := node.get_index()
	parent.remove_child(node)
	parent.add_child(marker)
	parent.move_child(marker, index)
	marker.owner = root
	for child in node.get_children():
		node.remove_child(child)
		marker.add_child(child)
		_set_owner(child, root)
	node.free()


func _set_owner(node: Node, root: Node) -> void:
	node.owner = root
	for child in node.get_children():
		_set_owner(child, root)
