## Single-process tests: menu, world, hosting, player controller.
## Multi-instance networking is covered by tests/run_multiplayer_test.sh.
## Run headless from the project root:
##   godot --headless --path . res://tests/test_local.tscn
## (It's a scene rather than a --script main loop so autoloads are loaded.)
## Exits with code 0 when every check passes, 1 otherwise.
extends Node

const MAIN_SCENE := "res://scenes/main/main.tscn"
const TEST_PORT := 7795

const SECTIONS := 5

var _failures := 0
var _sections_finished := 0


func _ready() -> void:
	_test_menu_validation()
	await _test_player_sync()
	await _test_animator()
	await _test_menu_world_round_trip()
	await _test_player_controller()
	await _test_items()
	# A script error aborts a section silently; make sure all of them ran to the end.
	_check(_sections_finished == SECTIONS, "all %d test sections ran to the end (%d did)" % [SECTIONS, _sections_finished])
	print("\n%s (%d failure(s))" % ["PASS" if _failures == 0 else "FAIL", _failures])
	get_tree().quit(0 if _failures == 0 else 1)


func _check(condition: bool, description: String) -> void:
	print("  [%s] %s" % ["ok" if condition else "FAIL", description])
	if not condition:
		_failures += 1


func _test_menu_validation() -> void:
	print("Menu validation")
	_check(MainMenu.parse_port("7777") == 7777, "accepts port 7777")
	_check(MainMenu.parse_port(" 1024 ") == 1024, "accepts port 1024 with spaces")
	_check(MainMenu.parse_port("65535") == 65535, "accepts port 65535")
	_check(MainMenu.parse_port("80") == -1, "rejects privileged port 80")
	_check(MainMenu.parse_port("70000") == -1, "rejects port 70000")
	_check(MainMenu.parse_port("abc") == -1, "rejects non-numeric port")
	_check(MainMenu.parse_port("") == -1, "rejects empty port")
	_check(MainMenu.sanitize_player_name("  Berk  ") == "Berk", "trims player name")
	_check(MainMenu.sanitize_player_name("   ") == "", "rejects blank player name")
	_check(MainMenu.sanitize_player_name("x".repeat(40)).length() == MainMenu.MAX_NAME_LENGTH,
			"caps player name length")
	_check(MainMenu.is_valid_address("192.168.1.20"), "accepts LAN IP")
	_check(not MainMenu.is_valid_address(""), "rejects empty address")
	_check(not MainMenu.is_valid_address("1.2.3 .4"), "rejects address with spaces")
	_check(MainMenu.is_valid_address("fe80::1") and MainMenu.is_valid_address("myhost.example.net"),
			"accepts IPv6 addresses and host names")
	for lan in ["192.168.1.20", "10.0.0.5", "172.16.0.1", "172.31.255.2"]:
		_check(NetworkSession.is_lan_address(lan), "%s is a LAN address" % lan)
	for other in ["127.0.0.1", "169.254.1.1", "100.125.103.35", "172.32.0.1", "8.8.8.8", "fe80::1", "fd00::1"]:
		_check(not NetworkSession.is_lan_address(other), "%s is not shown as a LAN address" % other)
	var lan_list: Array[String] = ["192.168.1.7"]
	_check(Main.host_info_text(7777, lan_list) == "Hosting. Friends on your network join: 192.168.1.7",
			"host is told their LAN address")
	lan_list.append("10.0.0.2")
	_check(Main.host_info_text(7800, lan_list).ends_with("192.168.1.7:7800 or 10.0.0.2:7800"),
			"non-default port is included with every address")
	var no_lan: Array[String] = []
	_check(Main.host_info_text(7777, no_lan).contains("no local network"), "no network found is said plainly")


func _test_menu_world_round_trip() -> void:
	print("Menu -> world -> menu")
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(main)
	await get_tree().process_frame

	var menu := _menu_of(main)
	_check(menu != null, "main menu is shown on start")
	_check(not main.is_world_loaded(), "world not loaded on start")

	# Invalid input must not start the world.
	menu.get_node("%NameEdit").text = ""
	menu.get_node("%HostButton").emit_signal("pressed")
	await get_tree().process_frame
	_check(not main.is_world_loaded(), "Host with empty name is rejected")
	_check(not (menu.get_node("%StatusLabel") as Label).text.is_empty(), "error message is shown")

	menu.get_node("%NameEdit").text = "Tester"
	menu.get_node("%PortEdit").text = "99999"
	menu.get_node("%JoinButton").emit_signal("pressed")
	await get_tree().process_frame
	_check(not main.is_world_loaded(), "Join with bad port is rejected")

	# Host on a port that is already taken shows an error.
	var blocker := ENetMultiplayerPeer.new()
	blocker.create_server(TEST_PORT)
	menu.get_node("%PortEdit").text = str(TEST_PORT)
	menu.get_node("%HostButton").emit_signal("pressed")
	await get_tree().process_frame
	_check(not main.is_world_loaded() and Network.state == NetworkSession.State.OFFLINE,
			"Host on a busy port fails cleanly")
	_check((menu.get_node("%StatusLabel") as Label).text.contains("Could not host"), "busy-port error shown")
	blocker.close()

	# Valid Host loads the world and spawns the host's player.
	menu.get_node("%HostButton").emit_signal("pressed")
	await get_tree().process_frame
	await get_tree().process_frame
	_check(main.is_world_loaded(), "Host loads the world")
	_check(Network.is_host() and Network.get_player_ids() == [1], "host is peer 1 in the roster")
	_check(main.get_world().get_node("Players").get_child_count() == 1, "host player spawned")
	var world := main.get_node("%GameViewport").get_child(0)
	_check(world != null and world.name == "World", "world is inside the low-res viewport")
	_check(get_tree().get_nodes_in_group("spawn_points").size() == 4, "world has 4 spawn points")
	var blocks := world.get_node("Greybox").get_children()
	var collision_ok := blocks.all(func(b: Node) -> bool:
		return b is GreyboxBlock and b.get_child_count(true) == 2)
	_check(blocks.size() > 10 and collision_ok, "greybox blocks built mesh + collision (%d)" % blocks.size())
	_check((main.get_node("%RetroScreen") as SubViewportContainer).visible, "retro screen visible in world")

	# Physics sanity: a ray straight down at a spawn point hits ground.
	await get_tree().physics_frame
	await get_tree().physics_frame
	var spawn := get_tree().get_nodes_in_group("spawn_points")[0] as Node3D
	var space := (world as Node3D).get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(spawn.global_position + Vector3.UP,
			spawn.global_position + Vector3.DOWN * 5.0)
	var hit := space.intersect_ray(query)
	_check(not hit.is_empty() and absf(hit.position.y) < 0.05, "spawn point stands on ground collision")

	# Esc returns to the menu.
	var esc := InputEventAction.new()
	esc.action = "ui_cancel"
	esc.pressed = true
	Input.parse_input_event(esc)
	await get_tree().process_frame
	await get_tree().process_frame
	_check(not main.is_world_loaded(), "Esc unloads the world")
	_check(Network.state == NetworkSession.State.OFFLINE, "Esc closes the session")
	_check(_menu_of(main) != null and main.get_node("UI").get_child_count() == 1, "menu is back, HUD gone")
	_check(Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, "mouse released in menu")

	# Join with nobody listening: menu stays up and busy, Esc cancels.
	menu = _menu_of(main)
	menu.get_node("%NameEdit").text = "Tester"
	menu.get_node("%JoinButton").emit_signal("pressed")
	await get_tree().process_frame
	_check(Network.state == NetworkSession.State.CONNECTING, "Join starts connecting")
	_check(_menu_of(main) != null and (menu.get_node("%HostButton") as Button).disabled,
			"menu stays up with buttons disabled while connecting")
	Input.parse_input_event(esc)
	await get_tree().process_frame
	await get_tree().process_frame
	_check(Network.state == NetworkSession.State.OFFLINE and not main.is_world_loaded(), "Esc cancels connecting")
	_check(not (menu.get_node("%HostButton") as Button).disabled, "buttons enabled again")
	await get_tree().process_frame
	_check(main.get_node("%GameViewport").get_child_count() == 0, "world freed after returning to menu")

	await _end_session(main)


func _physics_steps(count: int) -> void:
	for i in count:
		await get_tree().physics_frame


func _hold(action: StringName, steps: int) -> void:
	Input.action_press(action)
	await _physics_steps(steps)
	Input.action_release(action)


func _place(player: Player, position: Vector3, yaw: float) -> void:
	player.teleport(Transform3D(Basis(Vector3.UP, yaw), position))
	await _physics_steps(30)  # settle on the ground


func _test_player_controller() -> void:
	print("Player controller")
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(main)
	await get_tree().process_frame
	main._host("Tester", TEST_PORT)
	await get_tree().process_frame

	var players := main.get_world().get_node("Players")
	_check(players.get_child_count() == 1, "exactly one player spawned")
	var player := players.get_child(0) as Player
	_check(player.is_local() and player.name == "1", "host's player is local and named after peer 1")
	_check(player.get_viewport().get_camera_3d() != null and
			player.get_viewport().get_camera_3d().get_parent().get_parent() == player,
			"player camera is the active camera")
	_check(not (player.get_node("VisualRoot") as Node3D).visible, "local body hidden in first person")

	# Gravity: dropped from 3 m, lands on the ground.
	player.teleport(Transform3D(Basis(), Vector3(0, 3, 14)))
	await _physics_steps(5)
	_check(player.global_position.y < 3.0, "gravity pulls the player down")
	await _physics_steps(90)
	_check(player.is_on_floor() and absf(player.global_position.y) < 0.05,
			"player lands on the ground (y=%.3f)" % player.global_position.y)

	# Walking (yaw 0 faces -Z).
	await _place(player, Vector3(0, 0, 14), 0.0)
	var start := player.global_position
	await _hold(&"move_forward", 60)
	var walked := start.distance_to(player.global_position)
	_check(walked > 2.5 and player.global_position.z < start.z, "W walks forward (%.2f m in 1 s)" % walked)

	await _place(player, Vector3(0, 0, 14), 0.0)
	start = player.global_position
	Input.action_press(&"sprint")
	await _hold(&"move_forward", 60)
	Input.action_release(&"sprint")
	var sprinted := start.distance_to(player.global_position)
	_check(sprinted > walked * 1.4, "sprint is faster (%.2f m vs %.2f m)" % [sprinted, walked])

	await _place(player, Vector3(0, 0, 14), 0.0)
	start = player.global_position
	await _hold(&"move_right", 60)
	_check(player.global_position.x > start.x + 2.0, "D strafes right")

	# Jumping.
	await _place(player, Vector3(0, 0, 14), 0.0)
	Input.action_press(&"jump")
	await _physics_steps(2)
	Input.action_release(&"jump")
	await _physics_steps(18)
	_check(player.global_position.y > 0.6, "Space jumps (y=%.2f after 0.33 s)" % player.global_position.y)
	await _physics_steps(60)
	_check(player.is_on_floor(), "player lands after jumping")

	# Collision: cannot walk through apartment B (front face at z = -7).
	await _place(player, Vector3(-3, 0, -4), 0.0)
	await _hold(&"move_forward", 120)
	_check(player.global_position.z > -7.0, "building blocks movement (z=%.2f)" % player.global_position.z)

	# Curb: can walk from the park onto the 0.1 m sidewalk and road.
	await _place(player, Vector3(0, 0, 9), 0.0)
	await _hold(&"move_forward", 90)
	_check(player.global_position.z < 4.5, "walks up the curb onto the sidewalk/road (z=%.2f)" % player.global_position.z)

	# Ramp: walk up to the 2 m platform (yaw PI faces +Z).
	await _place(player, Vector3(-22, 0, 8), PI)
	await _hold(&"move_forward", 240)
	_check(player.global_position.y > 1.9, "ramp leads up to the platform (y=%.2f)" % player.global_position.y)

	await _end_session(main)


func _feed(sync: PlayerSync, sent: float, arrived: float, position: Vector3, yaw := 0.0) -> void:
	sync.net_time = sent
	sync.net_position = position
	sync.net_yaw = yaw
	sync.net_pitch = 0.0
	sync.net_on_floor = true
	sync.record_snapshot(arrived)


func _test_player_sync() -> void:
	print("Remote interpolation (PlayerSync)")
	var sync := PlayerSync.new()
	add_child(sync)
	_check(not sync.has_state(), "no state before the first update")
	# Sender clock starts at 100 s; local clock at 500 s; 30 ms delivery.
	# Updates every 50 ms, moving 1 m each.
	for i in 6:
		_feed(sync, 100.0 + i * 0.05, 500.03 + i * 0.05, Vector3(i, 0, 0))
	# At local 500.28 the newest update (sent 100.25) just arrived; we draw
	# 100 ms behind it: sender time 100.15 -> x = 3.
	var x: float = sync.sample(500.28).position.x
	_check(is_equal_approx(x, 3.0), "draws the player 100 ms in the past (x=%.2f, expected 3)" % x)
	x = sync.sample(500.305).position.x
	_check(is_equal_approx(x, 3.5), "blends between updates (x=%.2f, expected 3.5)" % x)

	_feed(sync, 100.1, 500.31, Vector3(-50, 0, 0))
	x = sync.sample(500.31).position.x
	_check(x > 3.0, "late, out-of-order update is ignored (x=%.2f)" % x)

	x = sync.sample(501.0).position.x
	_check(is_equal_approx(x, 5.0), "holds the last position when updates stop (x=%.2f)" % x)

	# A faster packet lowers the delay estimate by 20 ms: playback catches up
	# gradually (at most 10%% faster) instead of jumping 20 ms ahead.
	_feed(sync, 101.0, 501.01, Vector3(5, 0, 0))
	_feed(sync, 101.05, 501.06, Vector3(6, 0, 0))
	var before: float = sync.sample(501.14).position.x
	var after: float = sync.sample(501.15).position.x
	_check(after - before < 0.25, "a better delay estimate doesn't cause a jump (%.2f m in 10 ms)" % (after - before))

	_feed(sync, 101.1, 501.11, Vector3(6, 0, 0), PI - 0.1)
	_feed(sync, 101.15, 501.16, Vector3(6, 0, 0), -PI + 0.1)
	var yaw: float = sync.sample(501.235).yaw
	_check(absf(yaw) > PI - 0.15, "yaw turns the short way across +-180 deg (yaw=%.2f)" % yaw)

	_feed(sync, 101.2, 501.21, Vector3(40, 0, 0))
	x = sync.sample(501.3).position.x
	_check(is_equal_approx(x, 6.0) or is_equal_approx(x, 40.0), "big jumps snap instead of sliding (x=%.1f)" % x)
	sync.queue_free()
	_sections_finished += 1


func _test_animator() -> void:
	print("Player animation states")
	var player := (load("res://scenes/player/player.tscn") as PackedScene).instantiate() as Player
	add_child(player)
	var animator := player.get_node("VisualRoot") as PlayerAnimator
	var changes: Array[int] = []
	animator.state_changed.connect(func(s: PlayerAnimator.State) -> void: changes.append(s))
	var leg := player.get_node("VisualRoot/LeftLeg") as Node3D

	animator.update_locomotion(0.0, true, 0.016)
	_check(animator.state == PlayerAnimator.State.IDLE, "standing still is IDLE")
	var swing := 0.0
	for i in 30:
		animator.update_locomotion(3.5, true, 0.016)
		swing = maxf(swing, absf(leg.rotation.x))
	_check(animator.state == PlayerAnimator.State.WALK, "3.5 m/s is WALK")
	_check(swing > deg_to_rad(5.0), "legs swing while walking (%.0f deg)" % rad_to_deg(swing))
	animator.update_locomotion(6.0, true, 0.016)
	_check(animator.state == PlayerAnimator.State.RUN, "6 m/s is RUN")
	animator.update_locomotion(6.0, false, 0.016)
	_check(animator.state == PlayerAnimator.State.AIR, "off the ground is AIR")
	_check(changes == [PlayerAnimator.State.WALK, PlayerAnimator.State.RUN, PlayerAnimator.State.AIR],
			"state_changed fires once per change")
	# Arm poses: the two-bone solve puts the right hand where each pose wants it.
	var hand := player.get_node("VisualRoot/RightArm/Elbow/Hand") as Node3D
	var mouth := player.get_node("VisualRoot/Head/Mouth") as Node3D
	var shoulder := player.get_node("VisualRoot/RightArm") as Node3D
	animator.set_upper_body(PlayerAnimator.UpperBody.HOLD)
	for i in 60:
		animator.update_locomotion(0.0, true, 0.016)
	var held := player.to_local(hand.global_position)
	_check(held.z < -0.2 and held.y > 0.85 and held.y < 1.2, "HOLD: hand in front at waist height (%s)" % held)
	var expected := shoulder.position + PlayerAnimator.RIGHT_HAND_TARGETS[PlayerAnimator.UpperBody.HOLD] as Vector3
	_check(held.distance_to(expected) < 0.02, "HOLD: arm reaches its target (off by %.3f m)" % held.distance_to(expected))
	animator.set_upper_body(PlayerAnimator.UpperBody.TO_MOUTH)
	for i in 60:
		animator.update_locomotion(0.0, true, 0.016)
	var to_mouth := hand.global_position.distance_to(mouth.global_position)
	_check(to_mouth < 0.2, "TO_MOUTH: hand at the mouth (%.2f m away)" % to_mouth)
	var upper := (player.get_node("VisualRoot/RightArm/Elbow") as Node3D).global_position.distance_to(shoulder.global_position)
	_check(is_equal_approx(snappedf(upper, 0.001), PlayerAnimator.UPPER_ARM), "arm keeps its length")
	animator.set_upper_body(PlayerAnimator.UpperBody.FREE)
	animator.set_look_pitch(0.8)
	_check((player.get_node("VisualRoot/Head") as Node3D).rotation.x > 0.3, "head tilts up with look pitch")
	player.queue_free()
	await get_tree().process_frame
	_sections_finished += 1


func _test_items() -> void:
	print("Items (cigarette, lighter, beer)")
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(main)
	await get_tree().process_frame
	main._host("Tester", TEST_PORT)
	await get_tree().process_frame
	var world := main.get_world()
	var player := world.get_node("Players").get_child(0) as Player
	await _place(player, Vector3(0, 0, 14), 0.0)
	var items := player.get_items()
	var controller := player.get_node("InteractionController") as InteractionController
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as Hud
	var first_person := player.get_node("CameraPivot/Camera3D/FirstPersonItems") as FirstPersonItems
	var events: Array[int] = []
	items.event_played.connect(func(e: PlayerItems.Event) -> void: events.append(e))

	_check(items.get_multiplayer_authority() == 1 and player.get_multiplayer_authority() == 1,
			"items are host-authoritative")
	_check(items.has_cigarette and items.has_lighter and items.has_beer and items.equipped == PlayerItems.Item.NONE,
			"starts with a cigarette, a lighter and a beer, hands empty")
	_check(hud != null and hud.visible, "HUD shown for the local player")
	_check(hud.get_session_info().begins_with("Hosting"), "host sees where friends can join: \"%s\"" % hud.get_session_info())
	_check(not player.has_node("ThirdPersonItems"), "own third-person items removed (first person)")
	_check(controller.hint_text().contains("[1] Cigarette") and controller.hint_text().contains("[2] Beer"),
			"hint lists what you can take out: \"%s\"" % controller.hint_text())

	controller.perform(PlayerItems.Action.USE)
	await get_tree().process_frame
	_check(events.is_empty() and hud.get_message() == "Nothing in your hand.", "using an empty hand is refused with a reason")

	# --- Cigarette ---
	controller.perform(PlayerItems.Action.TOGGLE_CIGARETTE)
	await get_tree().process_frame
	_check(items.equipped == PlayerItems.Item.CIGARETTE and events == [PlayerItems.Event.EQUIP], "1 takes out the cigarette")
	var cigarette := first_person.get_node("RightHand/Item").get_child(0) as CigaretteModel
	_check(cigarette.visible, "cigarette shown in first person")
	items.request(PlayerItems.Action.TOGGLE_BEER)
	await get_tree().process_frame
	_check(items.equipped == PlayerItems.Item.CIGARETTE and events.size() == 1, "host ignores requests while busy")
	await _seconds(PlayerItems.EQUIP_TIME + 0.05)
	_check(controller.hint_text().contains("[LMB] Light it"), "hint: LMB lights it")

	controller.perform(PlayerItems.Action.USE)
	await get_tree().process_frame
	_check(items.cigarette_lit and events.back() == PlayerItems.Event.LIGHT, "LMB lights the cigarette")
	var lighter := first_person.get_node("LeftHand/Item").get_child(0) as LighterModel
	_check(lighter.visible and not (cigarette.get_node("Body/Ember") as Node3D).visible,
			"lighter comes up; ember not lit before the flame reaches it")
	await _seconds(HeldItemPresenter.CIGARETTE_CATCHES_AT + 0.1)
	_check((cigarette.get_node("Body/Ember") as Node3D).visible and (lighter.get_node("Flame") as Node3D).visible,
			"the flame lights the cigarette")
	_check((cigarette.get_node("Body/Ember/TipSmoke") as CPUParticles3D).emitting, "smoke rises from the tip")
	_check(items.check(PlayerItems.Action.TOGGLE_CIGARETTE) != "" and items.check(PlayerItems.Action.TOGGLE_BEER) != "",
			"a lit cigarette can't be put away or swapped")
	await _seconds(PlayerItems.LIGHT_TIME - HeldItemPresenter.CIGARETTE_CATCHES_AT)
	_check(not lighter.visible and not (lighter.get_node("Flame") as Node3D).visible, "lighter closed and put away after lighting")

	# Somebody else tries to smoke our cigarette.
	var drags_before := items.drags_left
	items._handle_request(7, PlayerItems.Action.USE)
	_check(items.drags_left == drags_before, "host ignores another peer's request for our items")

	controller.perform(PlayerItems.Action.USE)
	await get_tree().process_frame
	_check(events.back() == PlayerItems.Event.DRAG and items.drags_left == PlayerItems.DRAGS_PER_CIGARETTE - 1,
			"LMB takes a drag (%d left)" % items.drags_left)
	var smoke_before := _count_exhales(world)
	await _seconds(PlayerItems.EXHALE_AT + 0.1)
	_check(_count_exhales(world) == smoke_before + 1, "smoke is breathed out after the drag")
	_check(cigarette.get_node("Body/Paper").scale.y < 1.0, "cigarette burns down")
	await _seconds(PlayerItems.DRAG_TIME - PlayerItems.EXHALE_AT)

	# Smoke it to the end (skip waiting for each animation).
	while items.drags_left > 0:
		items._busy_until_ms = 0
		items.request(PlayerItems.Action.USE)
	_check(items.check(PlayerItems.Action.USE) == "It's finished.", "a cigarette lasts %d drags" % PlayerItems.DRAGS_PER_CIGARETTE)
	_check(controller.hint_text().contains("[G] Flick it"), "hint: G flicks the butt away")
	items._busy_until_ms = 0
	controller.perform(PlayerItems.Action.DROP)
	await get_tree().process_frame
	var dropped := world.get_node("DroppedItems")
	_check(dropped.get_child_count() == 1 and (dropped.get_child(0) as DroppedItem).kind == DroppedItem.Kind.BUTT,
			"G drops the butt into the world")
	_check(items.equipped == PlayerItems.Item.NONE and not items.has_cigarette and not items.cigarette_lit,
			"cigarette is gone from the hand")
	await _seconds(DroppedItem.FALL_TIME + 0.1)
	var butt := dropped.get_child(0) as DroppedItem
	var model := butt.get_child(0) as Node3D
	_check(absf(model.global_position.y - player.global_position.y) < 0.05,
			"butt falls and lands on the ground (y=%.3f)" % model.global_position.y)
	_check((model.get_node("Body/Ember") as Node3D).visible, "dropped butt is still smouldering")
	_check(items.check(PlayerItems.Action.TOGGLE_CIGARETTE) == "No cigarettes left.", "only one cigarette")

	# --- Beer ---
	items._busy_until_ms = 0
	controller.perform(PlayerItems.Action.TOGGLE_BEER)
	await _seconds(PlayerItems.EQUIP_TIME + 0.05)
	_check(items.equipped == PlayerItems.Item.BEER and controller.hint_text().contains("[LMB] Open"), "2 takes out the beer")
	controller.perform(PlayerItems.Action.USE)
	await get_tree().process_frame
	_check(items.beer_open and events.back() == PlayerItems.Event.OPEN, "LMB opens the can")
	controller.perform(PlayerItems.Action.USE)
	_check(items.sips_left == PlayerItems.SIPS_PER_BEER, "can't drink while still opening it")
	await _seconds(PlayerItems.OPEN_TIME + 0.05)
	controller.perform(PlayerItems.Action.USE)
	await get_tree().process_frame
	_check(events.back() == PlayerItems.Event.SIP and items.sips_left == PlayerItems.SIPS_PER_BEER - 1, "LMB takes a sip")
	await _seconds(PlayerItems.SIP_TIME + 0.05)
	controller.perform(PlayerItems.Action.TOGGLE_BEER)
	await _seconds(PlayerItems.EQUIP_TIME + 0.05)
	_check(items.equipped == PlayerItems.Item.NONE and items.has_beer and items.beer_open, "2 puts the open can away")
	controller.perform(PlayerItems.Action.TOGGLE_BEER)
	await _seconds(PlayerItems.EQUIP_TIME + 0.05)
	while items.sips_left > 0:
		items._busy_until_ms = 0
		items.request(PlayerItems.Action.USE)
	_check(items.check(PlayerItems.Action.USE) == "It's empty.", "a can holds %d sips" % PlayerItems.SIPS_PER_BEER)
	items._busy_until_ms = 0
	controller.perform(PlayerItems.Action.DROP)
	await get_tree().process_frame
	_check(dropped.get_child_count() == 2 and (dropped.get_child(1) as DroppedItem).kind == DroppedItem.Kind.EMPTY_CAN,
			"G drops the empty can")
	_check(not items.has_beer and controller.hint_text().is_empty(), "nothing left to take out")

	# The ground doesn't fill up forever.
	for i in DroppedItemSpawner.MAX_ITEMS + 5:
		world.drop_item(DroppedItem.Kind.CLOSED_CAN, Vector3(i * 0.2 - 5.0, 1.0, 12.0), 0.0)
	await get_tree().process_frame
	_check(dropped.get_child_count() == DroppedItemSpawner.MAX_ITEMS,
			"at most %d dropped items (%d)" % [DroppedItemSpawner.MAX_ITEMS, dropped.get_child_count()])

	await _end_session(main)


## Leaves the session, waits until the port is free again, frees [param main].
func _end_session(main: Main) -> void:
	Network.leave()
	if Network.is_closing():
		await Network.transport_closed
	main.queue_free()
	await get_tree().process_frame
	_sections_finished += 1


func _count_exhales(world: Node) -> int:
	return world.get_children().filter(func(n: Node) -> bool: return n is ExhaleSmoke).size()


func _seconds(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


func _menu_of(main: Main) -> MainMenu:
	for child in main.get_node("UI").get_children():
		if child is MainMenu:
			return child
	return null
