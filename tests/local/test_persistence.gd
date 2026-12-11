extends LocalTest
## PersistenceService in one process: who gets their things back, who plays
## unsaved, what is written and when. Saves go to a scratch folder.
##
## The host is the Network autoload (a dedicated server, or a listen host
## through Main). Other players are fake peers, as in test_voice: on the
## host's roster with a player node, but no connection, and they "send"
## their identity by calling the handler the _identify RPC calls, with the
## peer id the connection would give. Over real connections, with a server
## restart in between, see tests/run_persistence_test.sh.

const PORT := 7825
const WORLD_SCENE := "res://game/world/world.tscn"
const DIR := "user://test_persistence"
const STARTING_ITEMS: Array[StringName] = [&"cigarette", &"lighter", &"beer"]

var _next_peer := 100


func module_name() -> String:
	return "persistence"


func run() -> void:
	_clean()
	_test_settings()
	await _test_returning()
	await _test_refusals()
	await _test_world_and_autosave()
	await _test_leaving_saves_everything()
	await _test_floods()
	await _test_bad_files()
	await _test_main_saves_before_leaving()
	await _test_off()
	await _test_client_pose()
	_clean()


# --- Settings -------------------------------------------------------------------

func _test_settings() -> void:
	print("Persistence settings from the command line")
	var game := Main.persistence_settings({}, false)
	check(game.enabled and game.data_dir == PersistenceService.default_data_dir
			and game.identity_path == PersistenceService.default_identity_path
			and is_equal_approx(game.autosave_interval, PersistenceService.DEFAULT_AUTOSAVE_INTERVAL),
			"the game itself: on, the default folder and identity, autosave every 60 s")
	check(PersistenceService.default_data_dir != "user://" and PersistenceService.default_identity_path
			!= PlayerIdentity.PATH, "(the test runner has pointed the defaults away from the player's files)")
	check(not Main.persistence_settings({}, true).enabled,
			"Main inside a test or probe scene: off unless asked")
	var asked := Main.persistence_settings({"data-dir": "/tmp/a", "identity-file": "/tmp/b/id.cfg"}, true)
	check(asked.enabled and asked.data_dir == "/tmp/a" and asked.identity_path == "/tmp/b/id.cfg",
			"--data-dir and --identity-file turn it on there, with those paths")
	var client := Main.persistence_settings({"identity-file": "/tmp/b/id.cfg"}, true)
	check(client.enabled and client.identity_path == "/tmp/b/id.cfg" and client.data_dir == "",
			"--identity-file alone (a client): that identity, and no save folder, not the default one")
	var server_only := Main.persistence_settings({"data-dir": "/tmp/a"}, true)
	check(server_only.enabled and server_only.data_dir == "/tmp/a" and server_only.identity_path == "",
			"--data-dir alone: that folder, and no identity file, not the default one")
	check(not Main.persistence_settings({"no-persistence": ""}, false).enabled
			and not Main.persistence_settings({"no-persistence": "", "data-dir": "/tmp/a"}, true).enabled,
			"--no-persistence wins over everything")
	check(not Main.persistence_settings({"data-dir": ""}, false).enabled
			and not Main.persistence_settings({"identity-file": " "}, false).enabled,
			"an empty path turns it off rather than guessing")
	var server_config := DedicatedServer.config_from({}, {"OLDDAYS_DATA_DIR": "/data", "OLDDAYS_AUTOSAVE_INTERVAL": "15"})
	var server := Main.persistence_settings({}, false, server_config, {"OLDDAYS_DATA_DIR": "/data"})
	check(server.enabled and server.data_dir == "/data" and is_equal_approx(server.autosave_interval, 15.0),
			"dedicated server: its data-dir and autosave-interval")
	check(Main.persistence_settings({}, true, server_config, {"OLDDAYS_DATA_DIR": "/data"}).enabled,
			"OLDDAYS_DATA_DIR counts as asking")
	check(not Main.persistence_settings({}, true, DedicatedServer.config_from({}, {})).enabled,
			"a dedicated server in a probe scene with no folder named: off")
	check(Main.persistence_settings({}, true, server_config, {"OLDDAYS_DATA_DIR": "/data"}).identity_path == "",
			"and one with OLDDAYS_DATA_DIR reads no identity file")


# --- Returning players ---------------------------------------------------------

func _test_returning() -> void:
	print("A returning identity")
	var dir := DIR.path_join("returning")
	var world := await _host(dir)
	var service := world.get_persistence()
	check(service.is_saving() and service.get_store().player_count() == 0, "a dedicated server opens an empty save")

	var alice := _identity(1)
	var peer := _join(world, "Alice")
	var results: Array[int] = []
	var on_identified := func(_peer_id: int, result: PersistenceService.Result) -> void: results.append(result)
	service.identified.connect(on_identified)
	check(_identify(world, peer, alice) == PersistenceService.Result.NEW and results.size() == 1
			and results[0] == PersistenceService.Result.NEW,
			"a new identity is NEW (and the identified signal says so)")
	service.identified.disconnect(on_identified)
	check(service.get_bound_id(peer) == alice.id, "and is bound to the player")
	_check_fresh(world, peer, "a new identity keeps the fresh spawn and the starting items")

	var expected := _change(world, peer, Vector3(-3.5, 0.6, 9.25), 1.2, -0.4,
			[{"item": &"beer", "state": {"open": true, "sips_left": 2}}, {"item": &"lighter", "state": {}}], 0)
	await _leave(world, peer)
	check(service.get_bound_id(peer) == "", "leaving unbinds")
	var on_disk := _read_store(dir)
	check(on_disk.has_player(alice.id) and _same_state(on_disk.get_player_state(alice.id), expected),
			"leaving writes the player's state to disk")

	peer = _join(world, "Alice")
	check(_identify(world, peer, alice) == PersistenceService.Result.RETURNING, "rejoining: RETURNING")
	check(_same_state(_player(world, peer).get_state(), expected),
			"back where she stood, looking the same way, with the same items: %s" % _player(world, peer).get_state())

	var bob := _identity(2)
	var bob_peer := _join(world, "Bob")
	check(_identify(world, bob_peer, bob) == PersistenceService.Result.NEW, "a second identity is NEW")
	var bob_expected := _change(world, bob_peer, Vector3(6.0, 0.5, 2.0), -2.0, 0.3,
			[{"item": &"cigarette", "state": {"lit": true, "drags_left": 4}}], 0)
	expected = _change(world, peer, Vector3(12.5, 0.4, -1.0), 0.25, 0.1,
			[{"item": &"lighter", "state": {}}], -1)

	print("A simulated server restart (a new World and SaveStore reading the file)")
	await _shut_down(world)
	world = await _host(dir)
	check(world.get_persistence().get_store().player_count() == 2, "the new server knows both players")
	peer = _join(world, "Alice")
	bob_peer = _join(world, "Bob")
	check(_identify(world, peer, alice) == PersistenceService.Result.RETURNING
			and _same_state(_player(world, peer).get_state(), expected),
			"Alice is restored after the restart (saved by save_all as the server stopped)")
	check(_identify(world, bob_peer, bob) == PersistenceService.Result.RETURNING
			and _same_state(_player(world, bob_peer).get_state(), bob_expected), "so is Bob")
	var cem_peer := _join(world, "Cem")
	check(_identify(world, cem_peer, _identity(3)) == PersistenceService.Result.NEW, "a third identity is NEW")
	_check_fresh(world, cem_peer, "and starts fresh after the restart too")
	check(_read_store(dir).get_player_name(alice.id) == "Alice", "the save keeps the name used last")
	await _shut_down(world)


# --- Refusals ---------------------------------------------------------------------

func _test_refusals() -> void:
	print("Wrong secrets, malformed and repeated identities, a shared identity file")
	var dir := DIR.path_join("refusals")
	var world := await _host(dir)
	var service := world.get_persistence()
	var alice := _identity(1)
	var peer := _join(world, "Alice")
	_identify(world, peer, alice)
	var saved := _change(world, peer, Vector3(1.0, 0.5, 1.0), 0.5, 0.0, [{"item": &"lighter", "state": {}}], -1)
	await _leave(world, peer)
	var file_before := FileAccess.get_file_as_string(dir.path_join(SaveStore.FILE_NAME))

	var thief := PlayerIdentity.new()
	thief.id = alice.id
	thief.secret = _identity(99).secret
	var mallory := _join(world, "Mallory")
	check(_identify(world, mallory, thief) == PersistenceService.Result.ANONYMOUS
			and service.get_bound_id(mallory) == "", "Alice's id with the wrong secret: anonymous")
	_check_fresh(world, mallory, "the impostor gets a fresh spawn and the starting items, not Alice's")
	check(_identify(world, mallory, alice) == PersistenceService.Result.IGNORED and service.get_bound_id(mallory) == "",
			"a second identify from the same player is ignored, even with the right secret")
	_change(world, mallory, Vector3(20.0, 0.5, 20.0), 3.0, 0.0, [], -1)
	await _leave(world, mallory)
	check(FileAccess.get_file_as_string(dir.path_join(SaveStore.FILE_NAME)) == file_before
			and _same_state(_read_store(dir).get_player_state(alice.id), saved),
			"Alice's record is untouched, on disk too, after the impostor played and left")

	var bad: Array = [
		[alice.id.to_upper(), alice.secret], [alice.id.left(31), alice.secret], [alice.id + "0", alice.secret],
		[alice.id, alice.secret.left(63)], [alice.id, alice.secret + "a"], ["", ""], [alice.id, ""],
		[alice.id.left(31) + "g", alice.secret], [alice.id.left(31) + "\n", alice.secret],
		[alice.id, alice.secret.left(63) + " "], ["x".repeat(100000), alice.secret],
	]
	var all_anonymous := true
	var none_restored := true
	for pair: Array in bad:
		var someone := _join(world, "Malformed")
		all_anonymous = all_anonymous and _handle(world, someone, pair[0], pair[1]) == PersistenceService.Result.ANONYMOUS
		# The one identify is used up: the real thing afterwards is ignored.
		none_restored = none_restored and _identify(world, someone, alice) == PersistenceService.Result.IGNORED \
				and service.get_bound_id(someone) == ""
		await _leave(world, someone)
	check(all_anonymous, "malformed ids and secrets (case, length, characters, empty, huge): anonymous")
	check(none_restored, "and a valid identify after a malformed one is ignored")
	check(_handle(world, 4242, alice.id, alice.secret) == PersistenceService.Result.IGNORED,
			"an identity from a peer that is not a player is ignored")
	check(FileAccess.get_file_as_string(dir.path_join(SaveStore.FILE_NAME)) == file_before,
			"none of that wrote anything")

	var first := _join(world, "Alice")
	var second := _join(world, "Alice 2")
	check(_identify(world, first, alice) == PersistenceService.Result.RETURNING, "Alice joins (first window)")
	check(_identify(world, second, alice) == PersistenceService.Result.ANONYMOUS and service.get_bound_id(second) == "",
			"the same identity again while it plays (second window): anonymous")
	_check_fresh(world, second, "the second window plays from a fresh spawn")
	_change(world, second, Vector3(-20.0, 0.5, -20.0), -1.0, 0.0, [], -1)
	await _leave(world, second)
	check(_same_state(_read_store(dir).get_player_state(alice.id), saved), "its leaving doesn't overwrite Alice")
	var first_state := _change(world, first, Vector3(2.0, 0.5, 3.0), 0.75, 0.2, [{"item": &"beer", "state": {}}], 0)
	await _leave(world, first)
	check(_same_state(_read_store(dir).get_player_state(alice.id), first_state), "the first window's leaving does")
	await _shut_down(world)


# --- The ground, and autosaves -----------------------------------------------------

func _test_world_and_autosave() -> void:
	print("Dropped items and autosaves")
	var dir := DIR.path_join("world")
	var file := dir.path_join(SaveStore.FILE_NAME)
	var world := await _host(dir, false, 0.25)
	var spawner := world.get_node("DroppedItemSpawner") as DroppedItemSpawner
	world.drop_item(&"beer", {"open": true, "sips_left": 3}, Vector3(3.5, 1.0, -2.25), 1.25)
	world.drop_item(&"cigarette", {"lit": true, "drags_left": 2}, Vector3(-7.0, 1.0, 4.5), -2.0)
	await get_tree().process_frame
	var dropped := spawner.get_state()
	var peer := _join(world, "Alice")
	_identify(world, peer, _identity(1))
	var expected := _change(world, peer, Vector3(5.0, 0.5, 5.0), 1.0, 0.0, [], -1)
	await seconds(0.5)
	check(FileAccess.file_exists(file) and _same_state(_read_store(dir).get_player_state(_identity(1).id), expected)
			and _read_store(dir).get_world_state().get("dropped_items", []).size() == 2,
			"the autosave wrote the player and what lies on the ground")
	DirAccess.remove_absolute(file)
	await seconds(0.6)
	check(not FileAccess.file_exists(file), "nothing changed: the next autosaves write nothing")
	check(world.get_persistence().save_all() == OK and not FileAccess.file_exists(file), "nor does save_all")
	_change(world, peer, Vector3(5.5, 0.5, 5.0), 1.0, 0.0, [], -1)
	await seconds(0.5)
	check(FileAccess.file_exists(file), "a change is written by the next autosave")

	await _shut_down(world)
	world = await _host(dir)
	spawner = world.get_node("DroppedItemSpawner") as DroppedItemSpawner
	var back := spawner.get_state()
	var same := back.size() == dropped.size()
	for i in mini(back.size(), dropped.size()):
		same = same and back[i].id == dropped[i].id and back[i].state == dropped[i].state \
				and _vector(back[i].position).distance_to(_vector(dropped[i].position)) < 0.001
	check(same, "after a restart the same items lie in the same places, the lit butt still lit: %s" % [back])
	await _shut_down(world)
	world = await _host(dir)
	check(world.get_node("DroppedItems").get_child_count() == 2,
			"applied once per World: a restart doesn't double them")
	await _shut_down(world)


# --- A leave writes the ground and everyone with it ---------------------------------

func _test_leaving_saves_everything() -> void:
	print("A leave saves the ground and the others too, and nothing when nothing changed")
	var dir := DIR.path_join("leaving")
	DirAccess.make_dir_recursive_absolute(dir)
	_write(dir.path_join(SaveStore.FILE_NAME), '{"version": 1, "players": {}, "world": {"future": "kept"}}')
	var world := await _host(dir)  # no autosave
	var alice := _join(world, "Alice")
	var bob := _join(world, "Bob")
	_identify(world, alice, _identity(1))
	_identify(world, bob, _identity(2))
	check(not world.get_persistence().get_store().has_player(_identity(1).id),
			"a NEW identity has no record before its first save")
	world.drop_item(&"beer", {"open": true, "sips_left": 1}, Vector3(2.0, 1.0, 2.0), 0.0)
	await get_tree().process_frame
	var bob_state := _change(world, bob, Vector3(4.0, 0.5, 4.0), 0.5, 0.0, [], -1)
	await _leave(world, alice)
	var store := _read_store(dir)
	check(store.get_world_state().get("dropped_items", []).size() == 1,
			"Alice leaving wrote the beer on the ground (not the ground of the last autosave)")
	check(_same_state(store.get_player_state(_identity(2).id), bob_state), "and Bob, still playing, as he is now")
	check(store.get_world_state().get("future") == "kept", "world keys this version doesn't know survive")
	var file := dir.path_join(SaveStore.FILE_NAME)
	DirAccess.remove_absolute(file)
	DirAccess.remove_absolute(file + ".bak")
	alice = _join(world, "Alice")
	check(_identify(world, alice, _identity(1)) == PersistenceService.Result.RETURNING, "Alice comes back")
	await _leave(world, alice)
	check(not FileAccess.file_exists(file), "and leaves again unchanged: nothing is written")
	await _shut_down(world)


# --- Floods: made-up identities, repeated identifies ---------------------------------

func _test_floods() -> void:
	print("A flood of made-up identities can't push real players out")
	var dir := DIR.path_join("floods")
	var world := await _host(dir)
	var service := world.get_persistence()
	var store := service.get_store()
	var alice := _join(world, "Alice")
	_identify(world, alice, _identity(1))
	var alice_state := _change(world, alice, Vector3(3.0, 0.5, 3.0), 1.0, 0.0, [], -1)
	service.save_all()
	store.max_players = 3
	var made_up := 0
	for n in 30:
		var peer := _join(world, "Bot")
		var fake := _identity(1000 + n)
		if _identify(world, peer, fake) == PersistenceService.Result.NEW:
			made_up += 1
		_change(world, peer, Vector3(float(n), 0.5, 0.0), 0.0, 0.0, [], -1)
		await _leave(world, peer)
	check(made_up == 30, "(30 made-up identities joined and left)")
	check(store.player_count() <= 3 and store.has_player(_identity(1).id)
			and _same_state(store.get_player_state(_identity(1).id), alice_state),
			"Alice, in the game the whole time, keeps her record (%d known)" % store.player_count())

	print("Repeated identifies are rate-limited and logged once")
	var lines := service.log_lines
	for i in 20:
		_handle(world, 4242, _identity(1).id, _identity(1).secret)
	check(service.log_lines - lines == 1, "20 identifies from a peer that isn't a player: one log line (%d)"
			% (service.log_lines - lines))
	lines = service.log_lines
	for i in 20:
		_identify(world, alice, _identity(1))
	check(service.log_lines - lines == 1, "20 more from a player who already identified: one log line (%d)"
			% (service.log_lines - lines))
	var refused := service._identify_limiter.refused
	for i in 10:
		service._identify(_identity(1).id, _identity(1).secret)  # the RPC itself
	check(service._identify_limiter.refused - refused == 10 - int(PersistenceService.IDENTIFY_BURST),
			"the _identify RPC lets a burst of %d through, then refuses" % int(PersistenceService.IDENTIFY_BURST))
	await _shut_down(world)

	print("A host with no save folder named saves nothing")
	Network.host_dedicated(PORT, 8)
	world = (load(WORLD_SCENE) as PackedScene).instantiate() as World
	world.get_persistence().configure({"enabled": true, "data_dir": "", "identity_path": ""})
	add_child(world)
	_quiet(world)
	await get_tree().process_frame
	check(not world.get_persistence().is_saving(), "data_dir \"\" (only --identity-file named): not saving")
	await _shut_down(world)


# --- Files that can't be used ------------------------------------------------------

func _test_bad_files() -> void:
	print("Save files that can't be used")
	var dir := DIR.path_join("newer")
	DirAccess.make_dir_recursive_absolute(dir)
	var newer := '{"version": 99, "players": {}, "world": {"something": "new"}}'
	_write(dir.path_join(SaveStore.FILE_NAME), newer)
	var world := await _host(dir)
	var service := world.get_persistence()
	check(not service.is_saving(), "a save from a newer version: nothing is saved this session")
	var peer := _join(world, "Alice")
	check(_identify(world, peer, _identity(1)) == PersistenceService.Result.IGNORED
			and _player(world, peer) != null, "players still join and play (unsaved)")
	await _leave(world, peer)
	await _shut_down(world)
	check(FileAccess.get_file_as_string(dir.path_join(SaveStore.FILE_NAME)) == newer, "and the newer file is left alone")

	dir = DIR.path_join("corrupt")
	DirAccess.make_dir_recursive_absolute(dir)
	_write(dir.path_join(SaveStore.FILE_NAME), "{ not json")
	world = await _host(dir)
	check(world.get_persistence().is_saving(), "a corrupt save: moved aside, a new one is started")
	peer = _join(world, "Alice")
	check(_identify(world, peer, _identity(1)) == PersistenceService.Result.NEW, "everyone is new again")
	await _shut_down(world)
	var corrupt := Array(DirAccess.get_files_at(dir)).filter(func(f: String) -> bool: return f.begins_with("save.corrupt-"))
	check(corrupt.size() == 1 and _read_store(dir).has_player(_identity(1).id),
			"the bad file is kept beside the new save")

	world = await _host("/dev/null/olddays")
	check(not world.get_persistence().is_saving(), "a folder that can't be created: nothing is saved, no crash")
	peer = _join(world, "Alice")
	check(_identify(world, peer, _identity(1)) == PersistenceService.Result.IGNORED, "players play unsaved")
	await _shut_down(world)


# --- Main: saving before the host leaves -------------------------------------------

func _test_main_saves_before_leaving() -> void:
	print("Main saves everyone before it closes a hosted session")
	var dir := DIR.path_join("listen")
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(main)
	await get_tree().process_frame
	main._persistence = Main.persistence_settings({"data-dir": dir, "identity-file": dir.path_join("me.cfg")}, true)
	main._host("Host", PORT)
	await get_tree().process_frame
	var world := main.get_world()
	_quiet(world)
	var service := world.get_persistence()
	var me := PlayerIdentity.load_or_create(dir.path_join("me.cfg"))
	check(service.get_bound_id(1) == me.id, "the listen host's own player is identified directly, from its identity file")
	var host_player := _player(world, 1)
	await place(host_player, Vector3(-4.0, 0.2, 11.0), 0.0)
	host_player.set_look(2.0, -0.3)
	await physics_steps(2)
	var host_expected := host_player.get_state()
	var peer := _join(world, "Alice")
	_identify(world, peer, _identity(1))
	var alice_expected := _change(world, peer, Vector3(7.0, 0.5, 3.0), -0.5, 0.2, [{"item": &"lighter", "state": {}}], -1)
	world.drop_item(&"lighter", {}, Vector3(1.0, 1.0, 1.0), 0.0)
	main.leave_session()
	if Network.is_closing():
		await Network.transport_closed
	await get_tree().process_frame
	var store := _read_store(dir)
	check(_same_state(store.get_player_state(me.id), host_expected, 0.05)
			and _same_state(store.get_player_state(_identity(1).id), alice_expected)
			and store.get_world_state().get("dropped_items", []).size() == 1,
			"leave_session saved the host, the player still in the game and the ground (no player_left on a host)")

	main._host("Host", PORT)
	await get_tree().process_frame
	world = main.get_world()
	_quiet(world)
	host_player = _player(world, 1)
	check(_same_state(host_player.get_state(), host_expected, 0.05),
			"hosting again: the host is back where it stood, looking the same way: %s" % host_player.get_state())
	check(world.get_node("DroppedItems").get_child_count() == 1, "with the lighter on the ground")
	await end_session(main)


# --- Off ---------------------------------------------------------------------------

func _test_off() -> void:
	print("Nothing is written when persistence is off")
	var main := await start_hosting()
	check(not main._persistence.enabled, "Main in a test scene, nothing on the command line: off")
	var world := main.get_world()
	_quiet(world)
	var peer := _join(world, "Alice")
	check(_identify(world, peer, _identity(1)) == PersistenceService.Result.IGNORED
			and world.get_persistence().get_bound_id(1) == "", "nobody is identified, the host neither")
	await _leave(world, peer)
	main.leave_session()
	if Network.is_closing():
		await Network.transport_closed
	main.queue_free()
	await get_tree().process_frame
	check(not FileAccess.file_exists(PersistenceService.default_data_dir.path_join(SaveStore.FILE_NAME))
			and not FileAccess.file_exists(PersistenceService.default_identity_path),
			"no save and no identity file were made")

	var dir := DIR.path_join("off")
	Network.host_dedicated(PORT, 8)
	world = (load(WORLD_SCENE) as PackedScene).instantiate() as World
	world.get_persistence().configure({"enabled": false, "data_dir": dir, "identity_path": dir.path_join("id.cfg")})
	add_child(world)
	_quiet(world)
	await get_tree().process_frame
	peer = _join(world, "Alice")
	_identify(world, peer, _identity(1))
	world.drop_item(&"beer", {}, Vector3(1.0, 1.0, 1.0), 0.0)
	await _leave(world, peer)
	await _shut_down(world)
	check(not DirAccess.dir_exists_absolute(dir), "a World configured off doesn't even make its folder")


# --- The client side of a restore --------------------------------------------------

func _test_client_pose() -> void:
	print("The owner applies a restored pose")
	check(not Network.is_in_session(), "(offline, like a client)")
	var world := (load(WORLD_SCENE) as PackedScene).instantiate() as World
	add_child(world)
	await get_tree().process_frame
	var service := world.get_persistence()
	service._restore_pose(Vector3(3.0, 0.5, 4.0), 0.7, -0.3)
	var player := (load(PLAYER_SCENE) as PackedScene).instantiate() as Player
	player.name = str(multiplayer.get_unique_id())
	player.set_owner_peer(multiplayer.get_unique_id())
	world.get_node("Players").add_child(player)
	check(player.is_local() and world.get_local_player() == player, "our own player appears after the message")
	check(player.global_position.distance_to(Vector3(3.0, 0.5, 4.0)) < 0.001
			and absf(player.get_look().x - 0.7) < 0.001 and absf(player.get_look().y + 0.3) < 0.001,
			"a pose that came first is applied when our player appears: %s %s" % [player.global_position, player.get_look()])
	service._restore_pose(Vector3(-2.0, 0.5, 6.0), -1.0, 0.2)
	check(player.global_position.distance_to(Vector3(-2.0, 0.5, 6.0)) < 0.001
			and absf(player.get_look().x + 1.0) < 0.001 and absf(player.get_look().y - 0.2) < 0.001,
			"later ones at once")
	service._restore_pose(Vector3(NAN, 0.0, 0.0), INF, 0.0)
	check(player.global_position.distance_to(Vector3(-2.0, 0.5, 6.0)) < 0.001, "a non-finite pose is ignored")
	world.queue_free()
	await get_tree().process_frame


# --- Helpers -------------------------------------------------------------------------

## Hosts (a dedicated server unless [param listen]) and loads a World that
## saves to [param dir], as Main would after hosting.
func _host(dir: String, listen := false, autosave := 0.0) -> World:
	if listen:
		Network.host(PORT, "Host")
	else:
		Network.host_dedicated(PORT, 8)
	var world := (load(WORLD_SCENE) as PackedScene).instantiate() as World
	world.get_persistence().configure({"enabled": true, "data_dir": dir,
			"identity_path": dir.path_join("host.cfg"), "autosave_interval": autosave})
	add_child(world)
	_quiet(world)
	await get_tree().process_frame
	return world


## Fake peers have no connection: don't send them movement snapshots.
func _quiet(world: World) -> void:
	world.get_movement().set_physics_process(false)


## As Main.quit() does on a host: save everyone, then close the session.
func _shut_down(world: World) -> void:
	world.get_persistence().save_all()
	Network.leave()
	if Network.is_closing():
		await Network.transport_closed
	world.queue_free()
	await get_tree().process_frame


## A fake player joins: on the roster, and spawned by the World's PlayerSpawner.
func _join(world: World, player_name: String) -> int:
	var peer := _next_peer
	_next_peer += 1
	Network._roster[peer] = player_name
	Network.player_joined.emit(peer, player_name)
	assert(_player(world, peer) != null)
	return peer


## As Network does: the roster entry goes first, then player_left.
func _leave(world: World, peer: int) -> void:
	Network._roster.erase(peer)
	Network.player_left.emit(peer)
	await get_tree().process_frame
	assert(_player(world, peer) == null)


func _identify(world: World, peer: int, identity: PlayerIdentity) -> PersistenceService.Result:
	return _handle(world, peer, identity.id, identity.secret)


func _handle(world: World, peer: int, id: String, secret: String) -> PersistenceService.Result:
	return world.get_persistence()._handle_identify(peer, id, secret)


func _identity(n: int) -> PlayerIdentity:
	var identity := PlayerIdentity.new()
	identity.id = "%032x" % (n * 7919)
	identity.secret = "%064x" % (n * 104729 + 17)
	return identity


func _player(world: World, peer: int) -> Player:
	return world.get_node_or_null("Players/%d" % peer) as Player


## Puts a (remote, so unsimulated without inputs) player somewhere with
## other items; returns its state as it will be saved.
func _change(world: World, peer: int, at: Vector3, yaw: float, pitch: float, carried: Array,
		equipped: int) -> Dictionary:
	var player := _player(world, peer)
	player.restore_pose(at, yaw, pitch)
	player.get_items().net_state = {"carried": carried, "equipped": equipped}
	return player.get_state()


func _check_fresh(world: World, peer: int, description: String) -> void:
	var player := _player(world, peer)
	var items := player.get_items()
	var fresh_items := items.get_item_ids() == STARTING_ITEMS and items.get_equipped_id() == &""
	for id in STARTING_ITEMS:
		fresh_items = fresh_items and items.state_of(id) == ItemCatalog.find(id).initial_state()
	var at_spawn := false
	for index in 16:
		at_spawn = at_spawn or player.global_position.distance_to(world.get_spawn_transform(index).origin) < 0.01
	check(fresh_items and at_spawn and player.get_look() == Vector2.ZERO,
			"%s (%s at %s)" % [description, items.get_item_ids(), player.global_position])


## Same place (within [param tolerance] metres), look and items.
func _same_state(a: Dictionary, b: Dictionary, tolerance := 0.001) -> bool:
	if not (a.get("position") is Array and b.get("position") is Array):
		return false
	return _vector(a.position).distance_to(_vector(b.position)) < tolerance \
			and absf(float(a.get("yaw", NAN)) - float(b.get("yaw", NAN))) < 0.001 \
			and absf(float(a.get("pitch", NAN)) - float(b.get("pitch", NAN))) < 0.001 \
			and PersistenceService._canonical(a.get("items")) == PersistenceService._canonical(b.get("items"))


func _vector(raw: Array) -> Vector3:
	return Vector3(float(raw[0]), float(raw[1]), float(raw[2]))


func _read_store(dir: String) -> SaveStore:
	var store := SaveStore.new(dir)
	store.load_from_disk()
	return store


func _write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _clean() -> void:
	_remove_tree(ProjectSettings.globalize_path(DIR))


func _remove_tree(dir: String) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for sub in DirAccess.get_directories_at(dir):
		_remove_tree(dir.path_join(sub))
	for file in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(file))
	DirAccess.remove_absolute(dir)
