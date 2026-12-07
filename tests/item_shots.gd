## Visual check of the item animations: hosts a game, adds a second
## (puppet) player, plays the cigarette and beer actions and saves
## screenshots of your own view and of the other player.
## Needs a window (not --headless):
##   godot --path . res://tests/item_shots.tscn -- --out=/some/folder
extends Node

const MAIN_SCENE := "res://scenes/main/main.tscn"
const PLAYER_SCENE := "res://scenes/player/player.tscn"
const PORT := 7797
const PUPPET_ID := 2

var _out := "user://item_shots"
var _main: Main
var _player: Player
var _puppet: Player


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--out="):
			_out = arg.trim_prefix("--out=")
	DirAccess.make_dir_recursive_absolute(_out)
	_main = (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(_main)
	await _wait(0.5)
	await _shot("menu")
	_main._host("Berk", PORT)
	await get_tree().process_frame
	var world := _main.get_world()
	_player = world.get_node("Players/1") as Player
	_puppet = (load(PLAYER_SCENE) as PackedScene).instantiate() as Player
	_puppet.name = str(PUPPET_ID)
	_puppet.player_name = "Alice"
	_puppet.set_owner_peer(PUPPET_ID)
	world.get_node("Players").add_child(_puppet)

	await _real_input()
	await _overview()
	await _first_person()
	await _third_person(1.7, 70.0, "tp")
	await _third_person(1.1, 28.0, "tp_close")
	await _dropped()
	print("[Shots] saved to ", ProjectSettings.globalize_path(_out))
	_main.quit()


## Real key / mouse events through the window and the low-res viewport.
func _real_input() -> void:
	_look(Vector3(0, 0, 14), 0.0, 0.0)
	var items := _player.get_items()
	await _click(MOUSE_BUTTON_LEFT)
	print("[Input] first click captures the mouse: %s, nothing used: %s" % [
			Input.mouse_mode == Input.MOUSE_MODE_CAPTURED, items.equipped == PlayerItems.Item.NONE])
	await _key(KEY_1)
	print("[Input] key 1 takes out the cigarette: %s" % (items.equipped == PlayerItems.Item.CIGARETTE))
	await _click(MOUSE_BUTTON_LEFT)
	print("[Input] click lights it: %s" % items.cigarette_lit)
	await _wait(PlayerItems.LIGHT_TIME)
	await _key(KEY_G)
	print("[Input] G flicks it away: %s" % (items.equipped == PlayerItems.Item.NONE and not items.has_cigarette))
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as Hud
	print("[Input] HUD hint: \"%s\"" % hud.get_hint())
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	await _wait(0.4)
	items.set("has_cigarette", true)
	items.set("cigarette_lit", false)
	items.set("drags_left", PlayerItems.DRAGS_PER_CIGARETTE)


func _key(keycode: Key) -> void:
	for pressed in [true, false]:
		var event := InputEventKey.new()
		event.physical_keycode = keycode
		event.keycode = keycode
		event.pressed = pressed
		Input.parse_input_event(event)
	await _wait(0.4)


func _click(button: MouseButton) -> void:
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = button
		event.pressed = pressed
		event.position = get_viewport().get_visible_rect().size / 2.0
		event.global_position = event.position
		Input.parse_input_event(event)
	await _wait(0.4)


## Wide shots of a session: you with a beer, a friend smoking / drinking.
func _overview() -> void:
	var mine := _player.get_items()
	var theirs := _puppet.get_items()
	_look(Vector3(0, 0, 14), 0.0, -0.06)
	_puppet.teleport(Transform3D(Basis(Vector3.UP, PI - 0.45), Vector3(0.9, 0, 10.6)))
	await _wait(0.3)
	await _act(mine, 1, PlayerItems.Action.TOGGLE_BEER, 0.4)
	await _act(mine, 1, PlayerItems.Action.USE, 1.0)
	await _act(theirs, PUPPET_ID, PlayerItems.Action.TOGGLE_CIGARETTE, 0.4)
	await _act(theirs, PUPPET_ID, PlayerItems.Action.USE, 1.2)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	await _wait(0.8)
	await _act(theirs, PUPPET_ID, PlayerItems.Action.USE, 0.8)
	await _shot("overview")
	await _wait(2.0)
	# Along the sidewalk; the friend has a beer now.
	await _act(theirs, PUPPET_ID, PlayerItems.Action.DROP, 0.4)
	await _act(theirs, PUPPET_ID, PlayerItems.Action.TOGGLE_BEER, 0.4)
	await _act(theirs, PUPPET_ID, PlayerItems.Action.USE, 1.0)
	_look(Vector3(-7.5, 0.1, 5.4), -PI / 2.0, -0.05)
	_puppet.teleport(Transform3D(Basis(Vector3.UP, PI / 2.0 + 0.5), Vector3(-4.6, 0.1, 5.0)))
	await _act(theirs, PUPPET_ID, PlayerItems.Action.USE, 0.9)
	await _shot("street")
	await _wait(1.5)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	# Reset both for the close-up shots.
	for items in [mine, theirs]:
		items.set("equipped", PlayerItems.Item.NONE)
		items.set("has_cigarette", true)
		items.set("cigarette_lit", false)
		items.set("drags_left", PlayerItems.DRAGS_PER_CIGARETTE)
		items.set("has_beer", true)
		items.set("beer_open", false)
		items.set("sips_left", PlayerItems.SIPS_PER_BEER)
	await _wait(0.5)


func _first_person() -> void:
	_puppet.teleport(Transform3D(Basis(), Vector3(30, 0, 30)))  # out of the way
	_look(Vector3(0, 0, 14), 0.0, 0.0)
	await _wait(0.5)
	var items := _player.get_items()
	await _shot("fp_0_empty")
	await _act(items, 1, PlayerItems.Action.TOGGLE_CIGARETTE, 0.4)
	await _shot("fp_1_cigarette")
	await _act(items, 1, PlayerItems.Action.USE, 0.25)
	await _shot("fp_2_lighter_up")
	await _wait(0.85)
	await _shot("fp_3_lighting")
	await _wait(0.8)
	await _act(items, 1, PlayerItems.Action.USE, 0.7)
	await _shot("fp_4_drag")
	await _wait(1.15)
	await _shot("fp_5_exhale")
	await _wait(1.0)
	await _act(items, 1, PlayerItems.Action.DROP, 0.5)
	await _act(items, 1, PlayerItems.Action.TOGGLE_BEER, 0.4)
	await _shot("fp_6_beer")
	await _act(items, 1, PlayerItems.Action.USE, 0.5)
	await _shot("fp_7_opening")
	await _wait(0.5)
	await _act(items, 1, PlayerItems.Action.USE, 0.8)
	await _shot("fp_8_sip")
	await _wait(1.6)


func _third_person(distance: float, fov: float, prefix: String) -> void:
	var at := Vector3(4, 0, 14)
	# Puppet faces +Z (towards us), slightly turned so the right hand shows.
	_puppet.teleport(Transform3D(Basis(Vector3.UP, PI - (0.5 if distance > 1.5 else 1.1)), at))
	_puppet.get_items().set("has_cigarette", true)
	_puppet.get_items().set("cigarette_lit", false)
	_puppet.get_items().set("drags_left", PlayerItems.DRAGS_PER_CIGARETTE)
	_puppet.get_items().set("equipped", PlayerItems.Item.NONE)
	_look(at + Vector3(0, 0, distance + 0.3), 0.0, -0.05 if distance > 1.5 else 0.0)
	(_player.get_node("CameraPivot/Camera3D") as Camera3D).fov = fov
	_player.get_items().set("equipped", PlayerItems.Item.NONE)
	await _wait(0.6)
	var items := _puppet.get_items()
	await _act(items, PUPPET_ID, PlayerItems.Action.TOGGLE_CIGARETTE, 0.6)
	await _shot(prefix + "_1_cigarette")
	await _act(items, PUPPET_ID, PlayerItems.Action.USE, 1.2)
	await _shot(prefix + "_2_lighting")
	await _wait(0.7)
	await _act(items, PUPPET_ID, PlayerItems.Action.USE, 0.9)
	await _shot(prefix + "_3_drag")
	await _wait(1.0)
	await _shot(prefix + "_4_exhale")
	await _wait(1.0)
	await _act(items, PUPPET_ID, PlayerItems.Action.DROP, 0.5)
	items.set("has_beer", true)
	items.set("beer_open", false)
	items.set("sips_left", PlayerItems.SIPS_PER_BEER)
	await _act(items, PUPPET_ID, PlayerItems.Action.TOGGLE_BEER, 0.6)
	await _shot(prefix + "_5_beer")
	await _act(items, PUPPET_ID, PlayerItems.Action.USE, 1.0)
	await _act(items, PUPPET_ID, PlayerItems.Action.USE, 0.9)
	await _shot(prefix + "_6_sip")
	await _wait(1.5)
	(_player.get_node("CameraPivot/Camera3D") as Camera3D).fov = 75.0


func _dropped() -> void:
	_puppet.teleport(Transform3D(Basis(), Vector3(30, 0, 30)))
	var world := _main.get_world()
	var kinds := [DroppedItem.Kind.CIGARETTE, DroppedItem.Kind.BUTT, DroppedItem.Kind.CLOSED_CAN,
			DroppedItem.Kind.OPEN_CAN, DroppedItem.Kind.EMPTY_CAN]
	for i in kinds.size():
		world.drop_item(kinds[i], Vector3(-0.6 + i * 0.3, 1.1, 12.8), 0.4 * i)
	_look(Vector3(0, 0, 14.0), 0.0, -0.7)
	await _wait(0.6)
	await _shot("dropped_all")
	_look(Vector3(4, 0, 15.6), 0.0, -1.0)
	await _wait(0.5)
	await _shot("dropped")


func _act(items: PlayerItems, sender: int, action: PlayerItems.Action, then_wait: float) -> void:
	items._busy_until_ms = 0
	items._handle_request(sender, action)
	await _wait(then_wait)


func _look(position: Vector3, yaw: float, pitch: float) -> void:
	_player.teleport(Transform3D(Basis(Vector3.UP, yaw), position))
	_player.set("_yaw", yaw)
	_player.set("_pitch", pitch)


func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


func _shot(shot_name: String) -> void:
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	image.save_png(_out.path_join(shot_name + ".png"))
