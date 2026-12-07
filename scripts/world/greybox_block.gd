@tool
class_name GreyboxBlock
extends StaticBody3D
## A solid box with matching collision, for quick level blockout.
## Set [member size] and [member material] in the inspector; the mesh and
## collision shape are rebuilt automatically (also in the editor).
## The box's origin is at the centre of its bottom face, so blocks sit on
## the ground when placed at y = 0.

@export var size := Vector3(2.0, 2.0, 2.0):
	set(value):
		size = value.max(Vector3(0.01, 0.01, 0.01))
		_rebuild()

@export var material: Material:
	set(value):
		material = value
		_rebuild()

var _mesh_instance: MeshInstance3D
var _collision_shape: CollisionShape3D


func _ready() -> void:
	_rebuild()


func _rebuild() -> void:
	if not is_inside_tree():
		return
	if _mesh_instance == null:
		_mesh_instance = MeshInstance3D.new()
		_mesh_instance.name = "Mesh"
		add_child(_mesh_instance, false, Node.INTERNAL_MODE_FRONT)
	if _collision_shape == null:
		_collision_shape = CollisionShape3D.new()
		_collision_shape.name = "Collision"
		add_child(_collision_shape, false, Node.INTERNAL_MODE_FRONT)

	var mesh := BoxMesh.new()
	mesh.size = size
	mesh.material = material
	_mesh_instance.mesh = mesh
	_mesh_instance.position = Vector3(0.0, size.y * 0.5, 0.0)

	var shape := BoxShape3D.new()
	shape.size = size
	_collision_shape.shape = shape
	_collision_shape.position = _mesh_instance.position
