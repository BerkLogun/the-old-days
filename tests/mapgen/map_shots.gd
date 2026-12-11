## Screenshots of a generated map through the game's own low-res retro view
## (hosts a game via an embedded Main with Main.world_scene =
## tests/mapgen/mapgen_world.tscn; saves nothing). Needs a window (not
## --headless); keep it on top, macOS stops drawing covered windows:
##   godot --always-on-top --path . res://tests/mapgen/map_shots.tscn -- --map=<id> --out=/some/folder
## Options: --map=<id> (default buca_prototype), --out=<folder> (default
## user://map_shots/<id>), --max-spawns=<n> eye-level views (default 6).
##
## Views: from each spawn point at eye level, looking along its yaw and back
## (spawn_N.png, spawn_N_back.png), then elevated overviews from a separate
## camera (overview_*.png) over the map's bounds, with thinner fog
## (OVERVIEW_FOG_DENSITY) so the whole map shows; eye-level views use the game's own. Prints per view:
##   [MapShots] <view>: <n> draw calls, <n> objects, <n> primitives, <ms> ms process, <n> fps
extends Node

const MAIN_SCENE := "res://game/core/main.tscn"
const WORLD_SCENE := "res://tests/mapgen/mapgen_world.tscn"
const Loader := preload("res://tests/mapgen/generated_map_loader.gd")
const PORT := 7802
const TEST_SETTINGS := "user://mapgen_test_settings.cfg"
const TEST_SERVERS_CACHE := "user://mapgen_test_servers_cache.json"
## Fog for the elevated overviews (the game's afternoon fog is 0.014).
const OVERVIEW_FOG_DENSITY := 0.003

var _out := ""


func _ready() -> void:
	Settings.path = TEST_SETTINGS  # never the player's own settings
	# Nor the menu's server list cache: fetch no list at all (like tests/test_local.gd).
	MainMenu.list_url = ""
	MainMenu.cache_path = TEST_SERVERS_CACHE
	var options := Main.parse_options(OS.get_cmdline_user_args())
	var map_id := String(options.get("map", Loader.DEFAULT_MAP))
	Loader.map_override = map_id
	_out = String(options.get("out", "user://map_shots/" + map_id))
	var max_spawns := int(options.get("max-spawns", "6"))
	DirAccess.make_dir_recursive_absolute(_out)
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	main.world_scene = load(WORLD_SCENE) as PackedScene
	add_child(main)
	await get_tree().process_frame
	main._host("Berk", PORT)
	await get_tree().process_frame
	var world := main.get_world()
	var player := world.get_local_player()
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as CanvasItem
	if hud != null:
		hud.hide()
	# Let the map settle (imports, shaders) before the first picture.
	await get_tree().create_timer(1.0).timeout

	var spawns := world.get_node("SpawnPoints").get_children()
	for k in mini(spawns.size(), max_spawns):
		var spawn := spawns[k] as Node3D
		var yaw := spawn.global_rotation.y
		for back: bool in [false, true]:
			var look := yaw + (PI if back else 0.0)
			player.teleport(Transform3D(Basis(Vector3.UP, look), spawn.global_position))
			player.set_look(look, 0.04)
			await _shot("spawn_%d%s" % [k + 1, "_back" if back else ""])

	# Elevated overviews: a camera of our own in the game viewport (the player's
	# camera would fall). Same retro screen pass, fog and far plane.
	var map_root: Node3D = (world.get_node("Map") as Node).get("map_root")
	var box := _map_bounds(map_root)
	var center := box.get_center()
	var reach := maxf(box.size.x, box.size.z)
	var camera := Camera3D.new()
	camera.far = 1000.0
	camera.near = 0.1
	world.add_child(camera)
	var views := [
		["overview_south", center + Vector3(0, reach * 0.45, reach * 0.75)],
		["overview_east", center + Vector3(reach * 0.75, reach * 0.35, 0)],
		["overview_top", center + Vector3(0.01, reach * 0.9, 0.0)],
		["overview_low", center + Vector3(-reach * 0.3, 25.0, reach * 0.35)],
	]
	camera.current = true
	# Overviews look across the whole map: thin the fog for them (a copy; the
	# playable environment resource is not changed).
	var env_node := world.get_node("WorldEnvironment") as WorldEnvironment
	var game_env := env_node.environment
	env_node.environment = game_env.duplicate() as Environment
	env_node.environment.fog_density = OVERVIEW_FOG_DENSITY
	# And draw the whole map from up there (game/world/generated_map.gd draws only
	# what the afternoon fog leaves visible from the player's eyes).
	if map_root != null and map_root.has_method(&"configure"):
		map_root.call(&"configure", {"draw_distance_m": 5000.0, "tree_distance_m": 5000.0})
	for view: Array in views:
		camera.global_position = view[1]
		camera.look_at(center, Vector3.UP if not String(view[0]).ends_with("top") else Vector3.FORWARD)
		await _shot(view[0])
	camera.queue_free()
	env_node.environment = game_env
	if map_root != null and map_root.has_method(&"configure"):
		map_root.call(&"configure")
	print("[MapShots] saved to ", ProjectSettings.globalize_path(_out))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SETTINGS))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SERVERS_CACHE))
	main.quit()


func _shot(view_name: String) -> void:
	await get_tree().create_timer(0.6).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(_out.path_join(view_name + ".png"))
	print("[MapShots] %s: %d draw calls, %d objects, %d primitives, %.1f ms process, %.0f fps" % [view_name,
			Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
			Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME),
			Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME),
			Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
			Performance.get_monitor(Performance.TIME_FPS)])


## Union of the chunks' metadata/bounds (Godot coordinates).
func _map_bounds(map_root: Node3D) -> AABB:
	var box := AABB()
	var first := true
	if map_root == null:
		return AABB(Vector3(-50, 0, -50), Vector3(100, 10, 100))
	for chunk in map_root.get_node("Chunks").get_children():
		var b: AABB = chunk.get_meta(&"bounds", AABB())
		box = b if first else box.merge(b)
		first = false
	return box
