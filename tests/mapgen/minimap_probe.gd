## The in-game map (M) on a real generated map: hosts a game in
## tests/mapgen/mapgen_world.tscn (embedded Main, saves nothing), presses M,
## and checks, at several spawn points and headings, that the player's arrow
## sits on the player's pixel of minimap.png (through minimap.json's
## world_rect, read here on its own) and points along their yaw; that typing
## "m" in the chat doesn't open the map; that M and Esc close it.
##   godot --headless --path . res://tests/mapgen/minimap_probe.tscn -- --map=buca_prototype
## With a window, --shots=<folder> also saves screenshots of the open map
## (keep the window on top: macOS stops drawing covered windows):
##   godot --always-on-top --path . res://tests/mapgen/minimap_probe.tscn -- --map=<id> --shots=<folder>
## --minimap-dir=<folder>: use the minimap.json/png there when the map's own
## folder has none yet (a map exported before minimap.py existed).
## Exits 0 when every check passes, 1 otherwise.
extends Node

const MAIN_SCENE := "res://game/core/main.tscn"
const WORLD_SCENE := "res://tests/mapgen/mapgen_world.tscn"
const Loader := preload("res://tests/mapgen/generated_map_loader.gd")
const PORT := 7803
const TEST_SETTINGS := "user://mapgen_test_settings.cfg"
const TEST_SERVERS_CACHE := "user://mapgen_test_servers_cache.json"
const MAX_SPAWNS := 4
## Headings tried at each spawn point (added to its own yaw).
const TURNS: Array[float] = [0.0, 1.9, -2.6]

var _failures := 0
var _main: Main
var _player: Player


func _ready() -> void:
	Settings.path = TEST_SETTINGS  # never the player's own settings
	MainMenu.list_url = ""
	MainMenu.cache_path = TEST_SERVERS_CACHE
	var options := Main.parse_options(OS.get_cmdline_user_args())
	var map_id := String(options.get("map", Loader.DEFAULT_MAP))
	var shots := String(options.get("shots", ""))
	Loader.map_override = map_id
	_main = (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	_main.world_scene = load(WORLD_SCENE) as PackedScene
	add_child(_main)
	await get_tree().process_frame
	_main._host("Berk", PORT)
	await get_tree().process_frame
	var world := _main.get_world()
	_player = world.get_local_player()
	await _physics(30)

	var json_path := "res://generated_maps/%s/minimap.json" % map_id
	if not FileAccess.file_exists(json_path) and options.has("minimap-dir"):
		json_path = String(options["minimap-dir"]).path_join("minimap.json")
		world._map_info = MapInfo.load_json(json_path)
		world._map_info_checked = true
		print("[MinimapProbe] using ", json_path)
	_check(FileAccess.file_exists(json_path), "%s exists" % json_path)
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(json_path))
	if not parsed is Dictionary:
		print("[MinimapProbe] FAIL: no minimap.json for %s (export it, or pass --minimap-dir)" % map_id)
		get_tree().quit(1)
		return
	var data := parsed as Dictionary
	var rect: Dictionary = data.world_rect
	var mpp := float(data.metres_per_pixel)
	_check(world.get_map_info() != null and world.get_map_info().map_id == map_id,
			"World.get_map_info() finds the map of %s" % map_id)
	_check(is_equal_approx(float(rect.x_max) - float(rect.x_min), float(data.width) * mpp)
			and is_equal_approx(float(rect.z_max) - float(rect.z_min), float(data.height) * mpp),
			"world_rect = image size x metres_per_pixel")

	var spawns := world.get_node("SpawnPoints").get_children()
	if not shots.is_empty():
		_add_puppets(world, spawns)
	var worst := 0.0
	for k in mini(spawns.size(), MAX_SPAWNS):
		var spawn := spawns[k] as Node3D
		for turn in TURNS:
			var yaw := wrapf(spawn.global_rotation.y + turn, -PI, PI)
			_player.teleport(Transform3D(Basis(Vector3.UP, yaw), spawn.global_position))
			_player.set_look(yaw, 0.0)
			await _physics(20)
			await _tap(KEY_M, "m".unicode_at(0))
			var view := _main.get_map_view()
			_check(view != null, "M opens the map (spawn %d)" % (k + 1))
			if view == null:
				continue
			await get_tree().process_frame
			var at := _player.get_visual_position()
			var expected := Vector2((at.x - float(rect.x_min)) / mpp, (at.z - float(rect.z_min)) / mpp)
			var on_map := view.canvas_to_map(view.get_marker_position())
			worst = maxf(worst, on_map.distance_to(expected))
			_check(on_map.distance_to(expected) <= 1.5, "spawn %d turn %.1f: arrow at map px %s, player at %s"
					% [k + 1, turn, on_map.round(), expected.round()])
			var facing := -_player.global_basis.z
			var tip := Vector2.UP.rotated(view.get_marker_rotation())
			_check(tip.distance_to(Vector2(facing.x, facing.z).normalized()) < 0.05,
					"spawn %d turn %.1f: arrow points along the facing" % [k + 1, turn])
			if not shots.is_empty() and turn == TURNS[0]:
				await _shot(shots, "%s_spawn%d" % [map_id, k + 1], view)
				await _top_down_shot(shots, "%s_spawn%d_topdown" % [map_id, k + 1], world, view)
			if k == 0 and turn == TURNS[0] and not shots.is_empty():
				for zoom_index in [1, 0, 4]:
					view.set_zoom_index(zoom_index)
					await _shot(shots, "%s_spawn1_zoom%s" % [map_id, str(view.get_zoom()).replace(".", "_")], view)
				view.set_zoom_index(MapView.DEFAULT_ZOOM_INDEX)
			await _tap(KEY_M, "m".unicode_at(0))
			_check(not _main.is_map_open(), "M closes it again")
	print("[MinimapProbe] worst arrow offset %.2f map px" % worst)

	# Chat: typing "m" goes into the field, not the map.
	await _tap(KEY_ENTER)
	for c in "mmm":
		_key(KEY_M, true, c.unicode_at(0))
		_key(KEY_M, false)
	await get_tree().process_frame
	await get_tree().process_frame
	var field := _main.get_chat_box().get_node("%Field") as LineEdit
	_check(_main.is_chat_open() and field.text == "mmm" and not _main.is_map_open(),
			"typing m in the chat types m (\"%s\") and doesn't open the map" % field.text)
	await _tap(KEY_ESCAPE)
	await _tap(KEY_M, "m".unicode_at(0))
	await _tap(KEY_ESCAPE)
	_check(not _main.is_map_open() and not _main.is_pause_menu_open(), "Esc closes the map, no pause menu")

	print("[MinimapProbe] %s" % ("PASS" if _failures == 0 else "FAIL (%d)" % _failures))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SETTINGS))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SERVERS_CACHE))
	Network.leave()
	if Network.is_closing():
		await Network.transport_closed
	get_tree().quit(0 if _failures == 0 else 1)


## Screenshots only: two stand-in players (never connected) so the pictures
## show other players' dots and names; MapView reads World/Players.
func _add_puppets(world: World, spawns: Array[Node]) -> void:
	var base := (spawns[0] as Node3D).global_position
	for k in 2:
		var puppet := (load("res://game/player/player.tscn") as PackedScene).instantiate() as Player
		puppet.name = "Puppet%d" % (k + 1)
		puppet.player_name = ["Ayşe", "Çağrı"][k]
		puppet.set_owner_peer(900 + k)
		puppet.position = base + [Vector3(14, 0, -22), Vector3(-30, 0, 9)][k]
		world.get_node("Players").add_child(puppet)


func _check(ok: bool, what: String) -> void:
	print("  [%s] %s" % ["ok" if ok else "FAIL", what])
	if not ok:
		_failures += 1


func _physics(steps: int) -> void:
	for i in steps:
		await get_tree().physics_frame


func _shot(folder: String, view_name: String, _view: MapView) -> void:
	DirAccess.make_dir_recursive_absolute(folder)
	await get_tree().create_timer(0.4).timeout
	await RenderingServer.frame_post_draw
	var path := folder.path_join(view_name + ".png")
	get_viewport().get_texture().get_image().save_png(path)
	print("[MinimapProbe] saved ", path)


## The real 3D world straight from above, centred on the player and north
## up, at the open map's scale (to compare with the map shot taken just before).
func _top_down_shot(folder: String, view_name: String, world: World, view: MapView) -> void:
	var camera := Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	# Orthogonal size = the window's height in metres at the map's zoom.
	var window_px := float(get_viewport().get_texture().get_size().y)
	camera.size = window_px / view.get_zoom() * view.get_info().metres_per_pixel
	camera.far = 400.0
	world.add_child(camera)
	var at := _player.global_position
	camera.global_position = at + Vector3(0, 150, 0)
	camera.look_at(at, Vector3.FORWARD)  # screen up = -z = north
	camera.current = true
	view.visible = false
	var env_node := world.get_node("WorldEnvironment") as WorldEnvironment
	var game_env := env_node.environment
	env_node.environment = game_env.duplicate() as Environment
	env_node.environment.fog_enabled = false
	await _shot(folder, view_name, view)
	env_node.environment = game_env
	view.visible = true
	camera.queue_free()
	(_player.get_node("CameraPivot/Camera3D") as Camera3D).make_current()


func _tap(keycode: Key, unicode := 0) -> void:
	_key(keycode, true, unicode)
	_key(keycode, false)
	await get_tree().process_frame
	await get_tree().process_frame


func _key(keycode: Key, pressed: bool, unicode := 0) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.physical_keycode = keycode
	event.unicode = unicode if pressed else 0
	event.pressed = pressed
	Input.parse_input_event(event)
