extends LocalTest
## The in-game map (M, game/ui/map_view.gd), driven by real key events: on
## the street (no map) M only says so; with a map M opens it over the world
## and M or Esc closes it (Esc without opening the pause menu); no walking and
## a free mouse meanwhile; typing "m" in the chat doesn't open it; the player's
## arrow sits on the player's pixel of the map and points along their yaw;
## zoom keeps whole screen pixels per map pixel.
##
## The street has no generated map, so the map here is a synthetic MapInfo
## handed to the World (tests/mapgen/minimap_probe.gd checks the real ones).

## Not LocalTest.TEST_PORT: other test runs may use that one meanwhile.
const PORT := 7823
## Synthetic map: 400 x 300 px at 0.5 m/px over x -100..100, z -80..70.
const RECT := Rect2(-100.0, -80.0, 200.0, 150.0)
const MPP := 0.5

var _main: Main
var _world: World
var _player: Player


func module_name() -> String:
	return "map_view"


func run() -> void:
	_main = (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(_main)
	await get_tree().process_frame
	_main._host("Tester", PORT)
	await get_tree().process_frame
	await physics_steps(30)  # let the player land
	_world = _main.get_world()
	_player = _world.get_local_player()

	await _test_no_map()
	_install_map()
	await _test_open_close()
	await _test_marker()
	await _test_zoom()
	await _test_chat()
	await _test_pause_menu()
	await _test_unload()


func _test_no_map() -> void:
	print("The street has no map")
	check(_world.get_map_info() == null, "World.get_map_info() is null on the street")
	await _tap(KEY_M, "m".unicode_at(0))
	check(not _main.is_map_open(), "M opens nothing")
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as Hud
	check(hud.get_message() == Main.NO_MAP_TEXT, "the HUD says \"%s\" (\"%s\")" % [Main.NO_MAP_TEXT, hud.get_message()])
	check(_player.get_input().enabled, "player input stays on")


func _install_map() -> void:
	var image := Image.create(int(RECT.size.x / MPP), int(RECT.size.y / MPP), false, Image.FORMAT_RGB8)
	image.fill(Color(0.8, 0.75, 0.6))
	var info := MapInfo.new()
	info.map_id = "test"
	info.title = "Test map — Şehir"
	info.attribution = "© OpenStreetMap contributors"
	info.texture = ImageTexture.create_from_image(image)
	info.metres_per_pixel = MPP
	info.world_rect = RECT
	_world._map_info = info
	_world._map_info_checked = true


func _test_open_close() -> void:
	print("M opens and closes the map")
	await _tap(KEY_M, "m".unicode_at(0))
	check(_main.is_map_open(), "M opens the map")
	var view := _main.get_map_view()
	check(view != null and view.is_visible_in_tree(), "the map view is on screen")
	check((view.get_node("%Title") as Label).text == "Test map — Şehir", "it shows the map's title")
	check(not _player.get_input().enabled, "player input is off while the map is open")
	check(Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, "the mouse is free")
	var walked := await _walk()
	check(walked < 0.01, "holding W doesn't walk while the map is open (%.2f m)" % walked)
	await _tap(KEY_M, "m".unicode_at(0))
	check(not _main.is_map_open(), "M again closes it")
	check(_player.get_input().enabled, "player input is back")
	walked = await _walk()
	check(walked > 0.3, "holding W walks again (%.2f m)" % walked)
	await _tap(KEY_M, "m".unicode_at(0))
	await _tap(KEY_ESCAPE)
	check(not _main.is_map_open(), "Esc closes it")
	check(not _main.is_pause_menu_open(), "that Esc doesn't open the pause menu")
	check(_player.get_input().enabled, "player input is back after Esc")


func _test_marker() -> void:
	print("The arrow is where the player is, pointing where they look")
	var start := _player.global_position
	for pose: Array in [[Vector3(1.3, 0.0, -2.1), 0.7], [Vector3(-2.6, 0.0, 1.4), -2.4], [Vector3(0.8, 0.0, 2.9), PI]]:
		var offset: Vector3 = pose[0]
		var yaw: float = pose[1]
		await place(_player, start + offset + Vector3(0, 0.5, 0), yaw)
		_player.set_look(yaw, 0.0)
		await _tap(KEY_M, "m".unicode_at(0))
		var view := _main.get_map_view()
		await get_tree().process_frame
		var where := _player.global_position
		# Through the map's rectangle, independently of MapInfo's own maths.
		var expected := Vector2((where.x - RECT.position.x) / MPP, (where.z - RECT.position.y) / MPP)
		var marker := view.get_marker_position()
		var on_map := view.canvas_to_map(marker)
		check(on_map.distance_to(expected) <= 1.0, "arrow on map pixel %s, player at pixel %s" % [on_map, expected])
		# In screen pixels: the map is placed on whole screen pixels, so it may be off by under one.
		var screen := view.get_map_canvas().get_viewport().get_final_transform() \
				* view.get_map_canvas().get_global_transform_with_canvas()
		var centre := view.get_map_canvas().size / 2.0
		check((screen * marker).distance_to(screen * centre) <= 1.0,
				"the map opens centred on the player (%s vs %s screen px)" % [screen * marker, screen * centre])
		var step := (screen * view.map_to_canvas(expected + Vector2.ONE)) - (screen * view.map_to_canvas(expected))
		check(step.is_equal_approx(Vector2.ONE * view.get_zoom()),
				"one map pixel is %s screen pixels (zoom %s)" % [step, view.get_zoom()])
		check(is_equal_approx(view.get_marker_rotation(), -_player.get_look().x),
				"arrow turned %.3f rad for yaw %.3f" % [view.get_marker_rotation(), _player.get_look().x])
		# Pointing up on the map = north = -z: the arrow's tip direction matches the facing.
		var facing := -_player.global_basis.z
		var tip := Vector2.UP.rotated(view.get_marker_rotation())
		check(tip.distance_to(Vector2(facing.x, facing.z).normalized()) < 0.05,
				"arrow points along the facing (%s vs %s)" % [tip, Vector2(facing.x, facing.z)])
		await _tap(KEY_M, "m".unicode_at(0))


func _test_zoom() -> void:
	print("Zoom and pan")
	await _tap(KEY_M, "m".unicode_at(0))
	var view := _main.get_map_view()
	var before := view.get_zoom()
	await _tap(KEY_EQUAL, "=".unicode_at(0))
	check(view.get_zoom() > before, "+ zooms in (%s -> %s)" % [before, view.get_zoom()])
	await _tap(KEY_MINUS, "-".unicode_at(0))
	await _tap(KEY_MINUS, "-".unicode_at(0))
	check(view.get_zoom() < before, "- zooms out (%s)" % view.get_zoom())
	check(view.get_map_canvas().texture_filter == CanvasItem.TEXTURE_FILTER_LINEAR if view.get_zoom() < 1.0
			else view.get_map_canvas().texture_filter == CanvasItem.TEXTURE_FILTER_NEAREST, "filter fits the zoom")
	view.set_zoom_index(MapView.DEFAULT_ZOOM_INDEX, view.get_map_canvas().size / 2.0 + Vector2(40, 0))
	check(not view.is_following(), "zooming at the mouse stops following the player")
	await _tap(KEY_SPACE, " ".unicode_at(0))
	var expected := Vector2((_player.global_position.x - RECT.position.x) / MPP,
			(_player.global_position.z - RECT.position.y) / MPP)
	check(view.is_following() and view.get_center().distance_to(expected) < 1.0, "Space centres on the player again")
	await _tap(KEY_M, "m".unicode_at(0))
	check(not _main.is_map_open(), "closed")


func _test_chat() -> void:
	print("Typing m in the chat")
	await _tap(KEY_ENTER)
	check(_main.is_chat_open(), "Enter opens the chat")
	await _type("map me")
	var field := _main.get_chat_box().get_node("%Field") as LineEdit
	check(field.text == "map me", "the m keys go into the field (\"%s\")" % field.text)
	check(not _main.is_map_open(), "typing m doesn't open the map")
	await _tap(KEY_ESCAPE)
	check(not _main.is_chat_open() and _player.get_input().enabled, "Esc closes the chat, input back")
	await _tap(KEY_M, "m".unicode_at(0))
	await _tap(KEY_ENTER)
	check(_main.is_map_open() and not _main.is_chat_open(), "Enter doesn't open the chat over the map")
	await _tap(KEY_M, "m".unicode_at(0))


func _test_pause_menu() -> void:
	print("Pause menu and map")
	await _tap(KEY_ESCAPE)
	check(_main.is_pause_menu_open(), "Esc with the map closed opens the pause menu")
	get_viewport().gui_release_focus()
	await _tap(KEY_M, "m".unicode_at(0))
	check(not _main.is_map_open(), "M doesn't open the map behind the pause menu")
	await _tap(KEY_ESCAPE)
	check(not _main.is_pause_menu_open() and _player.get_input().enabled, "Esc closes the pause menu, input back")
	await _tap(KEY_M, "m".unicode_at(0))
	_main.open_pause_menu()
	check(_main.is_pause_menu_open() and not _main.is_map_open(), "opening the pause menu closes the map")
	_main.close_pause_menu()
	check(_player.get_input().enabled, "input back after that menu closes")


func _test_unload() -> void:
	print("Leaving with the map open")
	await _tap(KEY_M, "m".unicode_at(0))
	var view := _main.get_map_view()
	_main.leave_session()
	await get_tree().process_frame
	check(not _main.is_map_open() and not is_instance_valid(view), "leaving frees the map")
	check(Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, "mouse free in the menu")
	await end_session(_main)


# --- Helpers ------------------------------------------------------------------

func _walk() -> float:
	var before := _player.global_position
	Input.action_press(&"move_forward")
	await physics_steps(30)
	Input.action_release(&"move_forward")
	var after := _player.global_position
	return Vector2(after.x - before.x, after.z - before.z).length()


func _tap(keycode: Key, unicode := 0) -> void:
	_key(keycode, true, unicode)
	_key(keycode, false, unicode)
	await get_tree().process_frame
	await get_tree().process_frame


func _type(text: String) -> void:
	for c in text:
		var code := OS.find_keycode_from_string(c.to_upper()) if c != " " else KEY_SPACE
		_key(code, true, c.unicode_at(0))
		_key(code, false, c.unicode_at(0))
	await get_tree().process_frame
	await get_tree().process_frame


func _key(keycode: Key, pressed: bool, unicode := 0) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.physical_keycode = keycode
	event.unicode = unicode if pressed else 0
	event.pressed = pressed
	Input.parse_input_event(event)
