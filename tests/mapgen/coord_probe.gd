## Coordinate check for tools/mapgen/tests/test_export.py (synthetic map):
## loads res://generated_maps/<map>/map.tscn and prints, on one line,
##   [CoordProbe] center=x,y,z size=x,y,z trimesh_bodies=N spawn1_yaw=Y spawn1=x,y,z
## center/size: the global AABB of the MeshInstance3D at --node (relative to
## the map root); trimesh_bodies: StaticBody3D nodes whose shape is a
## ConcavePolygonShape3D (the "-colonly" imports); spawn1_yaw: Godot yaw of Spawn1.
##   godot --headless --path . res://tests/mapgen/coord_probe.tscn -- --map=<id> --node=Chunks/chunk_1_-1/Marker
## Exit 0, or 1 if something is missing.
extends Node


func _ready() -> void:
	var options := {}
	for arg in OS.get_cmdline_user_args():
		var parts := arg.trim_prefix("--").split("=", true, 1)
		options[parts[0]] = parts[1] if parts.size() > 1 else ""
	var path := "res://generated_maps/%s/map.tscn" % options.get("map", "mapgen_selftest")
	if not ResourceLoader.exists(path):
		printerr("[CoordProbe] no ", path)
		get_tree().quit(1)
		return
	var map := (load(path) as PackedScene).instantiate() as Node3D
	add_child(map)
	await get_tree().process_frame
	var node := map.get_node_or_null(NodePath(options.get("node", ""))) as MeshInstance3D
	if node == null:
		printerr("[CoordProbe] no MeshInstance3D at ", options.get("node", ""))
		get_tree().quit(1)
		return
	var box := node.global_transform * node.get_aabb()
	var spawn := map.get_node("SpawnPoints/Spawn1") as Node3D
	print("[CoordProbe] center=%s size=%s trimesh_bodies=%d spawn1_yaw=%.6f spawn1=%s" % [
			_vec(box.get_center()), _vec(box.size), _trimesh_bodies(map), spawn.global_rotation.y,
			_vec(spawn.global_position)])
	get_tree().quit(0)


func _vec(v: Vector3) -> String:
	return "%.5f,%.5f,%.5f" % [v.x, v.y, v.z]


func _trimesh_bodies(node: Node) -> int:
	var count := 0
	if node is StaticBody3D:
		for child in node.get_children():
			if child is CollisionShape3D and (child as CollisionShape3D).shape is ConcavePolygonShape3D:
				count += 1
				break
	for child in node.get_children():
		count += _trimesh_bodies(child)
	return count
