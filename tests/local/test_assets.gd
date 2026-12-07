extends LocalTest
## Asset contract (docs/ASSET_PIPELINE.md): every item model is a Blender
## export (a scene inherited from a .glb under assets/models), draws with the
## game's M_ materials, has no primitive meshes, stays inside the prop triangle
## budget, and its textures are imported as crisp, uncompressed pixels.

const MODELS_DIR := "res://assets/models/"
const MATERIALS_DIR := "res://assets/materials/"
const PROP_TEXTURES_DIR := "res://assets/textures/props/"
const PROP_TRIANGLES := 400


func module_name() -> String:
	return "assets"


func run() -> void:
	print("Assets (Blender models, materials, budgets)")
	for item: ItemDefinition in (load(ItemCatalog.PATH) as ItemCatalog).items:
		var scene := item.model_scene
		var file := scene.resource_path.get_file()
		var base := scene.get_state().get_node_instance(0)
		check(base != null and base.resource_path.begins_with(MODELS_DIR) and base.resource_path.ends_with(".glb"),
				"%s is built on a Blender model (%s)" % [file, base.resource_path if base else "none"])
		var root := scene.instantiate()
		var found := {"triangles": 0, "primitives": [], "foreign": []}
		_scan(root, found)
		check(found.primitives.is_empty(), "%s: no primitive meshes%s" % [file, _list(found.primitives)])
		check(found.foreign.is_empty(), "%s: materials come from assets/materials%s" % [file, _list(found.foreign)])
		check(found.triangles <= PROP_TRIANGLES, "%s: %d triangles (budget %d)" % [file, found.triangles, PROP_TRIANGLES])
		root.free()

	for file in DirAccess.get_files_at(PROP_TEXTURES_DIR):
		if file.get_extension() != "png":
			continue
		var settings := ConfigFile.new()
		settings.load(PROP_TEXTURES_DIR + file + ".import")
		check(settings.get_value("params", "compress/mode", -1) == 0
				and settings.get_value("params", "detect_3d/compress_to", -1) == 0,
				"%s is imported lossless and stays that way when used in 3D" % file)


func _scan(node: Node, found: Dictionary) -> void:
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		var mesh := (node as MeshInstance3D).mesh
		if mesh is PrimitiveMesh:
			found.primitives.append(node.name)
		for surface in mesh.get_surface_count():
			found.triangles += mesh.surface_get_array_index_len(surface) / 3
			var material := (node as MeshInstance3D).get_active_material(surface)
			if material == null or not material.resource_path.begins_with(MATERIALS_DIR):
				found.foreign.append("%s/%d" % [node.name, surface])
	for child in node.get_children():
		_scan(child, found)


func _list(names: Array) -> String:
	return "" if names.is_empty() else " (%s)" % ", ".join(names)
