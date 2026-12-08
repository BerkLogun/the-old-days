extends LocalTest
## Rendering: the RenderProfile is applied, and every surface of the player
## and the items uses the retro look (an asset rule; it will also check
## Blender imports).

const RETRO_SHADERS := ["res://shaders/retro_model.gdshader", "res://shaders/retro_world.gdshader"]


func module_name() -> String:
	return "rendering"


func run() -> void:
	print("Rendering (profile, retro materials)")
	var profile := RenderProfile.new()
	check(profile.shrink_for(720) == 3 and profile.shrink_for(480) == 2 and profile.shrink_for(100) == 1,
			"240p: a 720 px view is shrunk 3x, 480 px 2x, never below 1x")

	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	main.render_profile = main.render_profile.duplicate() as RenderProfile
	main.render_profile.color_levels = 64.0
	main.render_profile.vertex_snap = 320.0
	add_child(main)
	await get_tree().process_frame
	var screen := (main.get_node("%RetroScreen") as SubViewportContainer).material as ShaderMaterial
	check(is_equal_approx(screen.get_shader_parameter(&"color_levels"), 64.0), "screen pass uses the profile's colour levels")
	# The headless (dummy) renderer doesn't keep shader globals.
	if RenderingServer.global_shader_parameter_get(&"retro_vertex_snap") == null:
		print("  [skip] vertex snap global: not readable without a real renderer")
	else:
		check(is_equal_approx(RenderingServer.global_shader_parameter_get(&"retro_vertex_snap"), 320.0),
				"vertex snap set for every retro shader")
	main.render_profile.color_levels = 32.0
	main.render_profile.vertex_snap = 0.0
	main.apply_render_profile()
	check(is_equal_approx(screen.get_shader_parameter(&"color_levels"), 32.0), "profile changes apply again")
	main.queue_free()
	await get_tree().process_frame

	var scenes: Array[String] = [PLAYER_SCENE]
	for item: ItemDefinition in (load(ItemCatalog.PATH) as ItemCatalog).items:
		scenes.append(item.model_scene.resource_path)
	for path in scenes:
		var root := (load(path) as PackedScene).instantiate()
		var wrong := _non_retro_surfaces(root)
		check(wrong.is_empty(), "%s: every lit surface uses a retro shader%s" % [
				path.get_file(), "" if wrong.is_empty() else " (not: %s)" % ", ".join(wrong)])
		root.free()


## Mesh surfaces that are lit but not drawn with a retro shader. Unshaded
## materials (glows, smoke) are allowed.
func _non_retro_surfaces(node: Node) -> Array[String]:
	var wrong: Array[String] = []
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		var mesh_instance := node as MeshInstance3D
		for surface in mesh_instance.mesh.get_surface_count():
			var material := mesh_instance.get_active_material(surface)
			if not _is_retro(material):
				wrong.append("%s/%d" % [node.name, surface])
	for child in node.get_children():
		wrong.append_array(_non_retro_surfaces(child))
	return wrong


func _is_retro(material: Material) -> bool:
	if material is ShaderMaterial:
		var shader := (material as ShaderMaterial).shader
		return shader != null and shader.resource_path in RETRO_SHADERS
	if material is BaseMaterial3D:
		return (material as BaseMaterial3D).shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED
	return false
