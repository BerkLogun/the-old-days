@tool
class_name KitAssembly
extends Node3D
## Base for level pieces put together from Blender kit modules (ApartmentBlock,
## KitRow). A subclass lists which module scenes go where in [method _layout];
## this node merges their meshes into one mesh (one surface per material, so a
## whole building is a handful of draw calls) and their colliders into one
## StaticBody3D. Rebuilt whenever a setting changes, also in the editor. The
## built nodes are internal children, not saved with the scene.
##
## Only the modules' meshes and collision shapes are used; anything else in a
## module scene (scripts, markers) is ignored, so modules stay plain models.

var _mesh_instance: MeshInstance3D
var _body: StaticBody3D
var _rebuild_queued := false


func _ready() -> void:
	_rebuild()


## Asks for a rebuild at the end of the frame (setters call this, so changing
## several settings at once rebuilds once).
func queue_rebuild() -> void:
	if is_inside_tree() and not _rebuild_queued:
		_rebuild_queued = true
		_rebuild.call_deferred()


## Override: the parts, as [[PackedScene, Transform3D], ...] in this node's space.
func _layout() -> Array:
	return []


## Override to change a module material in this assembly (e.g. tint the plaster).
func _material_for(material: Material) -> Material:
	return material


func _rebuild() -> void:
	_rebuild_queued = false
	if _mesh_instance == null:
		_mesh_instance = MeshInstance3D.new()
		_mesh_instance.name = "Mesh"
		add_child(_mesh_instance, false, Node.INTERNAL_MODE_FRONT)
		_body = StaticBody3D.new()
		_body.name = "Collision"
		add_child(_body, false, Node.INTERNAL_MODE_FRONT)
	for shape in _body.get_children():
		shape.free()

	var tools := {}  # Material -> SurfaceTool
	var shapes: Array = []  # [Shape3D, Transform3D]
	for part: Array in _layout():
		var scene := part[0] as PackedScene
		if scene == null:
			continue
		var root := scene.instantiate()
		_collect(root, part[1], tools, shapes)
		root.free()

	var mesh := ArrayMesh.new()
	for material: Material in tools:
		(tools[material] as SurfaceTool).commit(mesh)
		mesh.surface_set_material(mesh.get_surface_count() - 1, _material_for(material))
	_mesh_instance.mesh = mesh
	for entry: Array in shapes:
		var collision := CollisionShape3D.new()
		collision.shape = entry[0]
		collision.transform = entry[1]
		_body.add_child(collision)


func _collect(node: Node, parent: Transform3D, tools: Dictionary, shapes: Array) -> void:
	var xform := parent * (node as Node3D).transform if node is Node3D else parent
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		var instance := node as MeshInstance3D
		for surface in instance.mesh.get_surface_count():
			var material := instance.get_active_material(surface)
			if not tools.has(material):
				tools[material] = SurfaceTool.new()
			(tools[material] as SurfaceTool).append_from(instance.mesh, surface, xform)
	elif node is CollisionShape3D and (node as CollisionShape3D).shape != null:
		shapes.append([(node as CollisionShape3D).shape, xform])
	for child in node.get_children():
		_collect(child, xform, tools, shapes)
