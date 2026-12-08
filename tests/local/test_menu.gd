extends LocalTest
## Main menu input validation, LAN address display, and the
## menu -> world -> menu round trip (hosting, busy port, HUD binding, Esc pause
## menu with saved settings, leaving, connecting).


func module_name() -> String:
	return "menu"


func run() -> void:
	_test_validation()
	await _test_round_trip()


func _test_validation() -> void:
	print("Menu validation")
	check(MainMenu.parse_port("7777") == 7777, "accepts port 7777")
	check(MainMenu.parse_port(" 1024 ") == 1024, "accepts port 1024 with spaces")
	check(MainMenu.parse_port("65535") == 65535, "accepts port 65535")
	check(MainMenu.parse_port("80") == -1, "rejects privileged port 80")
	check(MainMenu.parse_port("70000") == -1, "rejects port 70000")
	check(MainMenu.parse_port("abc") == -1, "rejects non-numeric port")
	check(MainMenu.parse_port("") == -1, "rejects empty port")
	check(MainMenu.sanitize_player_name("  Berk  ") == "Berk", "trims player name")
	check(MainMenu.sanitize_player_name("   ") == "", "rejects blank player name")
	check(MainMenu.sanitize_player_name("x".repeat(40)).length() == MainMenu.MAX_NAME_LENGTH,
			"caps player name length")
	var buses := range(AudioServer.bus_count).map(func(i: int) -> StringName: return AudioServer.get_bus_name(i))
	var sends_ok := AudioBuses.ALL.all(func(bus: StringName) -> bool:
		var index := AudioServer.get_bus_index(bus)
		return index > 0 and AudioServer.get_bus_send(index) == AudioBuses.MASTER)
	check(sends_ok and buses.size() == AudioBuses.ALL.size() + 1, "audio buses %s all send to Master" % str(buses))
	check(MainMenu.is_valid_address("192.168.1.20"), "accepts LAN IP")
	check(not MainMenu.is_valid_address(""), "rejects empty address")
	check(not MainMenu.is_valid_address("1.2.3 .4"), "rejects address with spaces")
	check(MainMenu.is_valid_address("fe80::1") and MainMenu.is_valid_address("myhost.example.net"),
			"accepts IPv6 addresses and host names")
	for lan in ["192.168.1.20", "10.0.0.5", "172.16.0.1", "172.31.255.2"]:
		check(NetworkSession.is_lan_address(lan), "%s is a LAN address" % lan)
	for other in ["127.0.0.1", "169.254.1.1", "100.125.103.35", "172.32.0.1", "8.8.8.8", "fe80::1", "fd00::1"]:
		check(not NetworkSession.is_lan_address(other), "%s is not shown as a LAN address" % other)
	var lan_list: Array[String] = ["192.168.1.7"]
	check(Main.host_info_text(7777, lan_list) == "Hosting. Friends on your network join: 192.168.1.7",
			"host is told their LAN address")
	lan_list.append("10.0.0.2")
	check(Main.host_info_text(7800, lan_list).ends_with("192.168.1.7:7800 or 10.0.0.2:7800"),
			"non-default port is included with every address")
	var no_lan: Array[String] = []
	check(Main.host_info_text(7777, no_lan).contains("no local network"), "no network found is said plainly")


func _test_round_trip() -> void:
	print("Menu -> world -> menu")
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(main)
	await get_tree().process_frame

	var menu := menu_of(main)
	check(menu != null, "main menu is shown on start")
	check(not main.is_world_loaded(), "world not loaded on start")

	# Invalid input must not start the world.
	menu.get_node("%NameEdit").text = ""
	menu.get_node("%HostButton").emit_signal("pressed")
	await get_tree().process_frame
	check(not main.is_world_loaded(), "Host with empty name is rejected")
	check(not (menu.get_node("%StatusLabel") as Label).text.is_empty(), "error message is shown")

	menu.get_node("%NameEdit").text = "Tester"
	menu.get_node("%PortEdit").text = "99999"
	menu.get_node("%JoinButton").emit_signal("pressed")
	await get_tree().process_frame
	check(not main.is_world_loaded(), "Join with bad port is rejected")

	# Host on a port that is already taken shows an error.
	var blocker := ENetMultiplayerPeer.new()
	blocker.create_server(TEST_PORT)
	menu.get_node("%PortEdit").text = str(TEST_PORT)
	menu.get_node("%HostButton").emit_signal("pressed")
	await get_tree().process_frame
	check(not main.is_world_loaded() and Network.state == NetworkSession.State.OFFLINE,
			"Host on a busy port fails cleanly")
	check((menu.get_node("%StatusLabel") as Label).text.contains("Could not host"), "busy-port error shown")
	blocker.close()

	# Valid Host loads the world and spawns the host's player.
	menu.get_node("%HostButton").emit_signal("pressed")
	await get_tree().process_frame
	await get_tree().process_frame
	check(main.is_world_loaded(), "Host loads the world")
	check(Network.is_host() and Network.get_player_ids() == [1], "host is peer 1 in the roster")
	check(main.get_world().get_node("Players").get_child_count() == 1, "host player spawned")
	var world := main.get_node("%GameViewport").get_child(0)
	check(world != null and world.name == "World", "world is inside the low-res viewport")
	check(get_tree().get_nodes_in_group("spawn_points").size() == 4, "world has 4 spawn points")
	var blocks := world.get_node("Greybox").get_children()
	var collision_ok := blocks.all(func(b: Node) -> bool:
		return b is GreyboxBlock and b.get_child_count(true) == 2)
	check(blocks.size() >= 5 and collision_ok, "greybox blocks (ground, test area) built mesh + collision (%d)" % blocks.size())
	# The street: every kit assembly (buildings, rows of road, sidewalk, walls) merged
	# its modules into a mesh and a body with collision shapes.
	var assemblies := world.find_children("*", "KitAssembly", true, false)
	var built := assemblies.all(func(a: Node) -> bool:
		var parts := a.get_children(true)
		return parts.size() == 2 and (parts[0] as MeshInstance3D).mesh.get_surface_count() > 0 \
				and parts[1].get_child_count() > 0)
	check(assemblies.size() >= 10 and built, "street kit assemblies built mesh + collision (%d)" % assemblies.size())
	check((main.get_node("%RetroScreen") as SubViewportContainer).visible, "retro screen visible in world")

	# Physics sanity: a ray straight down at a spawn point hits ground.
	await get_tree().physics_frame
	await get_tree().physics_frame
	var spawn := get_tree().get_nodes_in_group("spawn_points")[0] as Node3D
	var space := (world as Node3D).get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(spawn.global_position + Vector3.UP,
			spawn.global_position + Vector3.DOWN * 5.0)
	var hit := space.intersect_ray(query)
	check(not hit.is_empty() and absf(hit.position.y) < 0.05, "spawn point stands on ground collision")

	# The HUD follows the local player.
	var player := (world as World).get_local_player()
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as Hud
	check(player != null and player.is_local(), "world knows the local player")
	check(hud.get_player() == player and hud.visible, "HUD is bound to the local player")
	check(hud.get_hint() == Hud.NOT_LOOKING_HINT, "HUD asks for a click while the mouse is free")

	# Esc opens the pause menu; the session and the world go on.
	var esc := InputEventAction.new()
	esc.action = "ui_cancel"
	esc.pressed = true
	Input.parse_input_event(esc)
	await get_tree().process_frame
	await get_tree().process_frame
	var pause := _pause_menu_of(main)
	check(main.is_pause_menu_open() and pause != null, "Esc opens the pause menu")
	check(main.is_world_loaded() and Network.state == NetworkSession.State.HOSTING, "the session goes on behind it")
	check(not player.get_input().enabled and player.get_input().get_move() == Vector2.ZERO,
			"player input is off while the menu is open")
	Input.action_press(&"move_forward")
	var before := player.global_position
	await physics_steps(20)
	Input.action_release(&"move_forward")
	var walked := Vector2(player.global_position.x - before.x, player.global_position.z - before.z).length()
	check(walked < 0.01, "W doesn't walk behind the menu (%.2f m)" % walked)
	check((pause.get_node("%LeaveButton") as Button).text == "Close session", "host's button closes the session")

	# Sensitivity: the slider changes the setting, and it is saved when the menu closes.
	(pause.get_node("%SensitivitySlider") as HSlider).value = 1.5
	check(is_equal_approx(Settings.mouse_sensitivity, 1.5), "slider sets mouse sensitivity")
	(pause.get_node("%VolumeSlider") as HSlider).value = 0.5
	var master := AudioServer.get_bus_index(AudioBuses.MASTER)
	check(is_equal_approx(AudioServer.get_bus_volume_db(master), linear_to_db(0.5)), "volume slider sets the Master bus")
	Input.parse_input_event(esc)
	await get_tree().process_frame
	await get_tree().process_frame
	check(not main.is_pause_menu_open() and player.get_input().enabled, "Esc again closes it and gives input back")
	var saved := ConfigFile.new()
	check(saved.load(Settings.path) == OK and is_equal_approx(saved.get_value("input", "mouse_sensitivity", 0.0), 1.5),
			"sensitivity saved when the menu closes")
	Settings.mouse_sensitivity = 1.0
	Settings.load_from_disk()
	check(is_equal_approx(Settings.mouse_sensitivity, 1.5), "and loaded back")
	Settings.reset()

	# Leave (from the pause menu) returns to the main menu.
	Input.parse_input_event(esc)
	await get_tree().process_frame
	await get_tree().process_frame
	(_pause_menu_of(main).get_node("%LeaveButton") as Button).emit_signal("pressed")
	await get_tree().process_frame
	await get_tree().process_frame
	check(not main.is_world_loaded(), "Leave unloads the world")
	check(Network.state == NetworkSession.State.OFFLINE, "Leave closes the session")
	check(menu_of(main) != null and main.get_node("UI").get_child_count() == 1, "menu is back, HUD and pause menu gone")
	check(Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, "mouse released in menu")

	# Join with nobody listening: menu stays up and busy, Esc cancels.
	menu = menu_of(main)
	menu.get_node("%NameEdit").text = "Tester"
	menu.get_node("%JoinButton").emit_signal("pressed")
	await get_tree().process_frame
	check(Network.state == NetworkSession.State.CONNECTING, "Join starts connecting")
	check(menu_of(main) != null and (menu.get_node("%HostButton") as Button).disabled,
			"menu stays up with buttons disabled while connecting")
	Input.parse_input_event(esc)
	await get_tree().process_frame
	await get_tree().process_frame
	check(Network.state == NetworkSession.State.OFFLINE and not main.is_world_loaded(), "Esc cancels connecting")
	check(not (menu.get_node("%HostButton") as Button).disabled, "buttons enabled again")
	await get_tree().process_frame
	check(main.get_node("%GameViewport").get_child_count() == 0, "world freed after returning to menu")

	await end_session(main)


func _pause_menu_of(main: Main) -> PauseMenu:
	for child in main.get_node("UI").get_children():
		if child is PauseMenu:
			return child
	return null
