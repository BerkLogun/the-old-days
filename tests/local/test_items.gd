extends LocalTest
## Items: cigarette, lighter and beer rules, host validation, first-person
## presentation, dropping and the dropped-item cap.

const CIGARETTE := &"cigarette"
const BEER := &"beer"


func module_name() -> String:
	return "items"


func _count_exhales(world: Node) -> int:
	return world.get_children().filter(func(n: Node) -> bool: return n is ExhaleSmoke).size()


func run() -> void:
	print("Items (cigarette, lighter, beer)")
	_test_catalog()
	_test_state_encoding()
	var main := await start_hosting()
	var world := main.get_world()
	var player := world.get_node("Players").get_child(0) as Player
	await place(player, Vector3(0, 0, 14), 0.0)
	var items := player.get_items()
	var controller := player.get_node("InteractionController") as InteractionController
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as Hud
	var first_person := player.get_node("CameraPivot/Camera3D/FirstPersonItems") as FirstPersonItems
	var cig := ItemCatalog.find(CIGARETTE) as CigaretteDefinition
	var beer := ItemCatalog.find(BEER) as BeerDefinition
	var events: Array[StringName] = []
	items.event_played.connect(func(_item: StringName, e: StringName) -> void: events.append(e))

	check(items.get_multiplayer_authority() == 1 and player.get_multiplayer_authority() == 1,
			"items are host-authoritative")
	check(items.get_item_ids() == [CIGARETTE, &"lighter", BEER] and items.get_equipped() == null,
			"starts with a cigarette, a lighter and a beer, hands empty")
	check(hud != null and hud.visible, "HUD shown for the local player")
	check(hud.get_session_info().begins_with("Hosting"), "host sees where friends can join: \"%s\"" % hud.get_session_info())
	check(not player.has_node("ThirdPersonItems"), "own third-person items removed (first person)")
	check(controller.hint_text().contains("[1] Cigarette") and controller.hint_text().contains("[2] Beer"),
			"hint lists what you can take out: \"%s\"" % controller.hint_text())

	controller.perform(ItemHolder.Action.USE)
	await get_tree().process_frame
	check(events.is_empty() and hud.get_message() == "Nothing in your hand.", "using an empty hand is refused with a reason")
	controller.perform(ItemHolder.Action.EQUIP, &"lighter")
	await get_tree().process_frame
	check(events.is_empty() and items.get_equipped() == null, "the lighter can't be held on its own")

	# --- Cigarette ---
	controller.perform(ItemHolder.Action.EQUIP, CIGARETTE)
	await get_tree().process_frame
	check(items.get_equipped_id() == CIGARETTE and events == [ItemDefinition.EQUIP], "1 takes out the cigarette")
	var cigarette := first_person.get_node("RightHand/Item").get_child(0) as CigaretteModel
	check(cigarette.visible, "cigarette shown in first person")
	items.request(ItemHolder.Action.EQUIP, BEER)
	await get_tree().process_frame
	check(items.get_equipped_id() == CIGARETTE and events.size() == 1, "host ignores requests while busy")
	await seconds(cig.equip_time + 0.05)
	check(controller.hint_text().contains("[LMB] Light it"), "hint: LMB lights it")

	controller.perform(ItemHolder.Action.USE)
	await get_tree().process_frame
	check(items.state_of(CIGARETTE).lit and events.back() == CigaretteDefinition.LIGHT, "LMB lights the cigarette")
	var lighter := first_person.get_node("LeftHand/Item").get_child(0) as LighterModel
	check(lighter.visible and not (cigarette.get_node("Body/Ember") as Node3D).visible,
			"lighter comes up; ember not lit before the flame reaches it")
	await seconds(CigaretteModel.CATCHES_AT + 0.1)
	check((cigarette.get_node("Body/Ember") as Node3D).visible and (lighter.get_node("Flame") as Node3D).visible,
			"the flame lights the cigarette")
	check((cigarette.get_node("Body/Ember/TipSmoke") as CPUParticles3D).emitting, "smoke rises from the tip")
	check(items.check(ItemHolder.Action.EQUIP, CIGARETTE) != "" and items.check(ItemHolder.Action.EQUIP, BEER) != "",
			"a lit cigarette can't be put away or swapped")
	await seconds(cig.light_time - CigaretteModel.CATCHES_AT)
	check(not lighter.visible and not (lighter.get_node("Flame") as Node3D).visible, "lighter closed and put away after lighting")

	# Somebody else tries to smoke our cigarette.
	var drags_before: int = items.state_of(CIGARETTE).drags_left
	items._handle_request(7, ItemHolder.Action.USE, &"")
	check(items.state_of(CIGARETTE).drags_left == drags_before, "host ignores another peer's request for our items")

	controller.perform(ItemHolder.Action.USE)
	await get_tree().process_frame
	check(events.back() == CigaretteDefinition.DRAG and items.state_of(CIGARETTE).drags_left == cig.drags - 1,
			"LMB takes a drag (%d left)" % items.state_of(CIGARETTE).drags_left)
	var smoke_before := _count_exhales(world)
	await seconds(CigaretteModel.EXHALE_AT + 0.1)
	check(_count_exhales(world) == smoke_before + 1, "smoke is breathed out after the drag")
	check(cigarette.get_node("Body/Paper").scale.y < 1.0, "cigarette burns down")
	await seconds(cig.drag_time - CigaretteModel.EXHALE_AT)

	# Smoke it to the end (skip waiting for each animation).
	while items.state_of(CIGARETTE).drags_left > 0:
		items._busy_until_ms = 0
		items.request(ItemHolder.Action.USE)
	check(items.check(ItemHolder.Action.USE) == "It's finished.", "a cigarette lasts %d drags" % cig.drags)
	check(controller.hint_text().contains("[G] Flick it"), "hint: G flicks the butt away")
	items._busy_until_ms = 0
	controller.perform(ItemHolder.Action.DROP)
	await get_tree().process_frame
	var dropped := world.get_node("DroppedItems")
	var first_drop := dropped.get_child(0) as DroppedItem
	check(dropped.get_child_count() == 1 and first_drop.item_id == CIGARETTE and first_drop.item_state.lit,
			"G drops the butt into the world")
	check(items.get_equipped() == null and not items.has_item(CIGARETTE), "cigarette is gone from the hand")
	await seconds(DroppedItem.FALL_TIME + 0.1)
	var model := first_drop.get_child(0) as Node3D
	check(absf(model.global_position.y - player.global_position.y) < 0.05,
			"butt falls and lands on the ground (y=%.3f)" % model.global_position.y)
	check((model.get_node("Body/Ember") as Node3D).visible, "dropped butt is still smouldering")
	check(items.check(ItemHolder.Action.EQUIP, CIGARETTE) == "No cigarettes left.", "only one cigarette")

	# --- Beer ---
	items._busy_until_ms = 0
	controller.perform(ItemHolder.Action.EQUIP, BEER)
	await seconds(beer.equip_time + 0.05)
	check(items.get_equipped_id() == BEER and controller.hint_text().contains("[LMB] Open"), "2 takes out the beer")
	controller.perform(ItemHolder.Action.USE)
	await get_tree().process_frame
	check(items.state_of(BEER).open and events.back() == BeerDefinition.OPEN, "LMB opens the can")
	controller.perform(ItemHolder.Action.USE)
	check(items.state_of(BEER).sips_left == beer.sips, "can't drink while still opening it")
	await seconds(beer.open_time + 0.05)
	controller.perform(ItemHolder.Action.USE)
	await get_tree().process_frame
	check(events.back() == BeerDefinition.SIP and items.state_of(BEER).sips_left == beer.sips - 1, "LMB takes a sip")
	await seconds(beer.sip_time + 0.05)
	controller.perform(ItemHolder.Action.EQUIP, BEER)
	await seconds(beer.equip_time + 0.05)
	check(items.get_equipped() == null and items.has_item(BEER) and items.state_of(BEER).open, "2 puts the open can away")
	controller.perform(ItemHolder.Action.EQUIP, BEER)
	await seconds(beer.equip_time + 0.05)
	while items.state_of(BEER).sips_left > 0:
		items._busy_until_ms = 0
		items.request(ItemHolder.Action.USE)
	check(items.check(ItemHolder.Action.USE) == "It's empty.", "a can holds %d sips" % beer.sips)
	items._busy_until_ms = 0
	controller.perform(ItemHolder.Action.DROP)
	await get_tree().process_frame
	var can_drop := dropped.get_child(1) as DroppedItem
	check(dropped.get_child_count() == 2 and can_drop.item_id == BEER and can_drop.item_state.sips_left == 0,
			"G drops the empty can")
	check(not items.has_item(BEER) and controller.hint_text().is_empty(), "nothing left to take out")

	# The ground doesn't fill up forever.
	for i in DroppedItemSpawner.MAX_ITEMS + 5:
		world.drop_item(BEER, beer.initial_state(), Vector3(i * 0.2 - 5.0, 1.0, 12.0), 0.0)
	await get_tree().process_frame
	check(dropped.get_child_count() == DroppedItemSpawner.MAX_ITEMS,
			"at most %d dropped items (%d)" % [DroppedItemSpawner.MAX_ITEMS, dropped.get_child_count()])

	await _test_saved_state(world, player)
	await end_session(main)


## Every item in the catalog is complete: unique id, a model with the base
## class, and the markers its presentation needs.
func _test_catalog() -> void:
	var catalog := load(ItemCatalog.PATH) as ItemCatalog
	var ids := {}
	for item in catalog.items:
		check(not item.id.is_empty() and not ids.has(item.id), "item \"%s\" has a unique id" % item.id)
		ids[item.id] = true
		var model := item.create_model()
		check(model is ItemModel, "%s: model scene's root is an ItemModel" % item.id)
		check(ItemCatalog.find(item.id) == item, "%s: found by id" % item.id)
		model.free()
	var markers := {CIGARETTE: ["Tip"], &"lighter": ["FlameTip"], BEER: ["Grip", "Top"]}
	for item_id: StringName in markers:
		var model := ItemCatalog.find(item_id).create_model()
		for marker_name: String in markers[item_id]:
			check(model.find_child(marker_name) is Marker3D, "%s has a \"%s\" marker" % [item_id, marker_name])
		model.free()


func _test_state_encoding() -> void:
	var state := {"carried": [
		{"item": CIGARETTE, "state": {"lit": true, "drags_left": 7}},
		{"item": &"lighter", "state": {}},
		{"item": BEER, "state": {"open": true, "sips_left": 5}},
	], "equipped": 0}
	var bytes := ItemHolder.encode_state(state)
	check(bytes.size() <= 20 and bytes[0] != 0xFF,
			"carried items travel compactly (%d bytes; Godot's own encoding: %d)" % [bytes.size(), var_to_bytes(state).size()])
	var back := ItemHolder.decode_state(bytes)
	check(back == state and typeof(back.carried[0].state.lit) == TYPE_BOOL, "and decode to the same state, types included")
	check(ItemHolder.decode_state(ItemHolder.encode_state({"carried": [], "equipped": -1})) == {"carried": [], "equipped": -1},
			"empty pockets survive the trip")
	var odd := {"carried": [{"item": BEER, "state": {"open": true, "sips_left": 5, "label": "x"}}], "equipped": -1}
	var odd_bytes := ItemHolder.encode_state(odd)
	check(odd_bytes[0] == 0xFF and ItemHolder.decode_state(odd_bytes) == odd, "a state that doesn't fit still travels (fallback)")
	var junk_ok := true
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	for trial in 200:
		var junk := PackedByteArray()
		junk.resize(rng.randi_range(0, 24))
		for i in junk.size():
			junk[i] = rng.randi_range(0, 254)
		var decoded := ItemHolder.decode_state(junk)
		junk_ok = junk_ok and decoded.has("carried") and decoded.has("equipped") \
				and int(decoded.equipped) < decoded.carried.size()
	check(junk_ok, "garbage decodes to a valid (possibly empty) state, never a crash")


# --- Saving and restoring (the state contract) -----------------------------------

## What the persistence layer relies on: pockets, the ground and a player's pose
## turn into plain data and back, however the data got hurt in between.
func _test_saved_state(world: World, player: Player) -> void:
	print("Saved state")
	_test_holder_round_trip(player)
	_test_holder_hostile_input(player)
	await _test_dropped_items(world)
	await _test_player_state(world, player)


## The copy a file would hand back: every number a float.
func _through_json(data: Variant) -> Variant:
	return JSON.parse_string(JSON.stringify(data))


func _holder_state(items: Array, equipped: Variant) -> Dictionary:
	return {"equipped": equipped, "carried": items}


func _test_holder_round_trip(player: Player) -> void:
	var items := player.get_items()
	var original := {"carried": [
		{"item": CIGARETTE, "state": {"lit": true, "drags_left": 4}},
		{"item": &"lighter", "state": {}},
		{"item": BEER, "state": {"open": true, "sips_left": 3}},
	], "equipped": 2}
	items.net_state = original
	var bytes_before := items.net_bytes
	var saved := items.get_state()
	check(saved.keys() == ["equipped", "carried"] and saved.equipped == 2 and saved.carried[0].id is String,
			"pockets save as {equipped, carried: [{id, state}]} with ids as strings")
	check(not (saved.carried[0].state as Dictionary).is_read_only() and saved.carried[0].state.drags_left == 4,
			"the saved states are copies")
	var restored: Dictionary = _through_json(saved)
	check(typeof(restored.carried[0].state.drags_left) == TYPE_FLOAT, "(after JSON the numbers are floats)")
	items.net_state = {"carried": [], "equipped": -1}
	items.apply_state(restored)
	check(items.net_state == original and typeof(items.net_state.carried[0].state.drags_left) == TYPE_INT
			and typeof(items.net_state.carried[0].state.lit) == TYPE_BOOL and typeof(items.net_state.equipped) == TYPE_INT,
			"pockets come back from JSON exactly, ints and bools again")
	check(items.net_bytes == bytes_before and items.net_bytes[0] != 0xFF,
			"and still travel compactly, byte for byte as before (%d bytes)" % items.net_bytes.size())
	check(items.get_equipped_id() == BEER, "the can is back in the hand")
	items._busy_until_ms = Time.get_ticks_msec() + 5000
	check(not JSON.stringify(items.get_state()).contains("busy"), "a half-played action saves only its state, not the timer")
	items._busy_until_ms = 0


func _test_holder_hostile_input(player: Player) -> void:
	var items := player.get_items()
	var cig := ItemCatalog.find(CIGARETTE) as CigaretteDefinition
	var beer := ItemCatalog.find(BEER) as BeerDefinition

	items.apply_state({})
	check(items.net_state == {"carried": [], "equipped": -1}, "an empty save leaves empty pockets, not the starting items")
	items._ready()
	check(items.net_state.carried.is_empty(), "an empty list stays empty (nothing refills it)")
	items.apply_state({"carried": "x", "equipped": "y"})
	check(items.net_state == {"carried": [], "equipped": -1}, "wrong types for carried and equipped are ignored")
	items.apply_state({"carried": [5, "beer", null, {"state": {}}, {"id": 7}, {"id": ["beer"]}], "equipped": null})
	check(items.net_state.carried.is_empty(), "entries that are not {id, state} are ignored")

	items.apply_state(_holder_state([{"id": "nope", "state": {}}, {"id": "beer", "state": {}}], 1))
	check(items.get_item_ids() == [BEER] and items.net_state.equipped == 0 and items.state_of(BEER) == beer.initial_state(),
			"unknown ids are dropped silently, equipped follows its item, missing state takes initial values")
	items.apply_state(_holder_state([{"id": "cigarette", "state": {"lit": true, "drags_left": 2.0}},
			{"id": "cigarette", "state": {"lit": false, "drags_left": 6.0}}], 0))
	check(items.net_state.carried.size() == 1 and items.state_of(CIGARETTE) == {"lit": true, "drags_left": 2},
			"a duplicate id is dropped, the first wins")

	items.apply_state(_holder_state([{"id": "cigarette", "state": {"drags_left": 999.0, "bogus": 1.0}},
			{"id": "beer", "state": {"sips_left": -4.0, "open": 1.0}}], -1))
	check(items.state_of(CIGARETTE) == {"lit": false, "drags_left": cig.drags} and items.state_of(CIGARETTE).keys() == ["lit", "drags_left"],
			"too many drags are clamped, unknown keys ignored, missing ones initial, key order the definition's")
	check(items.state_of(BEER) == {"open": true, "sips_left": 0}, "negative sips are clamped to 0, 1.0 is a true")
	var junk := {"lit": "yes", "drags_left": "many"}
	items.apply_state(_holder_state([{"id": "cigarette", "state": junk}], -1))
	check(items.state_of(CIGARETTE) == cig.initial_state(), "values of the wrong type take the initial value")
	items.apply_state(_holder_state([{"id": "cigarette", "state": {"drags_left": 2.5}}, {"id": "beer", "state": [1, 2]}], -1))
	check(items.state_of(CIGARETTE).drags_left == cig.drags and items.state_of(BEER) == beer.initial_state(),
			"a fractional count and a state that is not a dictionary fall back to initial values")
	check(items.net_bytes[0] != 0xFF, "whatever came in, the result takes the compact path")

	var three := [{"id": "cigarette", "state": {}}, {"id": "lighter", "state": {}}, {"id": "beer", "state": {}}]
	for bad: Variant in [7.0, -3.0, 1.0, 1.5, "0", null, 3, true]:
		items.apply_state(_holder_state(three, bad))
		check(items.net_state.equipped == -1, "equipped %s is refused (out of range, not whole, or the lighter)" % str(bad))
	items.apply_state(_holder_state(three, 2.0))
	check(items.net_state.equipped == 2 and typeof(items.net_state.equipped) == TYPE_INT, "equipped 2.0 is the can")
	items.apply_state(_holder_state([{"id": "lighter", "state": {}}, {"id": "beer", "state": {}}], 0))
	check(items.net_state.equipped == -1, "an item that can't be held is not put in the hand")

	items.apply_state(_holder_state([], 0))
	check(items.net_state == {"carried": [], "equipped": -1}, "equipped with nothing carried is an empty hand")
	items.apply_state({"carried": [{"id": &"beer", "state": {}}], "equipped": 0})
	check(items.get_equipped_id() == BEER, "a StringName id works as well as a String")


func _test_dropped_items(world: World) -> void:
	var dropped := world.get_node("DroppedItems")
	var spawner := world.get_node("DroppedItemSpawner") as DroppedItemSpawner
	for child in dropped.get_children():
		child.free()
	check(spawner.get_state() == [], "nothing on the ground saves as an empty list")
	world.drop_item(BEER, {"open": true, "sips_left": 2}, Vector3(3.5, 1.0, -2.25), 1.25)
	world.drop_item(CIGARETTE, {"lit": true, "drags_left": 1}, Vector3(-7.0, 1.0, 4.5), -2.0)
	world.drop_item(&"lighter", {}, Vector3(0.5, 1.0, 9.0), 0.0)
	await get_tree().process_frame
	(dropped.get_child(1) as Node).queue_free()  # about to go: not saved
	var saved := spawner.get_state()
	check(saved.size() == 2 and saved[0].id == "beer" and saved[1].id == "lighter",
			"a save lists what lies there, oldest first, without items about to be removed")
	var restored: Array = _through_json(saved)
	for child in dropped.get_children():
		child.free()
	spawner.apply_state(restored)
	await get_tree().process_frame
	var back := dropped.get_children()
	check(back.size() == 2, "the same number of items are put back (%d)" % back.size())
	var same := back.size() == 2
	for i in mini(back.size(), saved.size()):
		var item := back[i] as DroppedItem
		same = same and String(item.item_id) == saved[i].id and item.item_state == saved[i].state \
				and item.global_position.distance_to(Vector3(saved[i].position[0], saved[i].position[1], saved[i].position[2])) < 0.001 \
				and absf(item.rotation.y - saved[i].yaw) < 0.001 and not item.fell() \
				and typeof(item.item_state.get("sips_left", 0)) == TYPE_INT
	check(same, "ids, states (ints again), positions and yaw match, and they lie there already landed")
	check(spawner.get_state() == saved, "saving them again gives the same list")

	for child in dropped.get_children():
		child.free()
	var bad_records: Array = [
		{"id": "nope", "state": {}, "position": [0, 0, 0], "yaw": 0},
		{"id": "beer", "state": {}, "position": [0, 0], "yaw": 0},
		{"id": "beer", "state": {}, "position": [0, 0, 0, 0], "yaw": 0},
		{"id": "beer", "state": {}, "position": ["1", 0, 0], "yaw": 0},
		{"id": "beer", "state": {}, "position": [NAN, 0, 0], "yaw": 0},
		{"id": "beer", "state": {}, "position": [0, INF, 0], "yaw": 0},
		{"id": "beer", "state": {}, "position": [320.5, 0, 0], "yaw": 0},
		{"id": "beer", "state": {}, "position": [0, 0, -400.0], "yaw": 0},
		{"id": "beer", "state": {}, "position": "here", "yaw": 0},
		{"id": 5, "state": {}, "position": [0, 0, 0], "yaw": 0},
		{"state": {}, "position": [0, 0, 0]},
		"junk", null, 7,
		{"id": "beer", "position": [320.0, -320.0, 0.0]},
	]
	spawner.apply_state(bad_records)
	await get_tree().process_frame
	check(dropped.get_child_count() == 1 and (dropped.get_child(0) as DroppedItem).item_state == beer_initial(),
			"records with unknown ids or bad positions are skipped; the edge of the map and a missing state are fine")

	for child in dropped.get_children():
		child.free()
	var many: Array = []
	for i in DroppedItemSpawner.MAX_ITEMS + 12:
		many.append({"id": "beer", "state": {}, "position": [i * 0.1, 0.0, 1.0], "yaw": 0.0})
	spawner.apply_state(many)
	await get_tree().process_frame
	var kept := dropped.get_children()
	check(kept.size() == DroppedItemSpawner.MAX_ITEMS and absf((kept[0] as Node3D).position.x - 1.2) < 0.001
			and absf((kept[-1] as Node3D).position.x - 5.9) < 0.001,
			"too many records: at most %d, the newest kept" % DroppedItemSpawner.MAX_ITEMS)
	spawner.apply_state(many.slice(0, 5))
	await get_tree().process_frame
	check(dropped.get_child_count() == DroppedItemSpawner.MAX_ITEMS, "applying onto a full ground adds nothing")
	for child in dropped.get_children():
		child.free()


func beer_initial() -> Dictionary:
	return (ItemCatalog.find(BEER) as BeerDefinition).initial_state()


func _test_player_state(world: World, player: Player) -> void:
	var items := player.get_items()
	var max_pitch := deg_to_rad(player.max_pitch_degrees)
	var saved_items := _holder_state([{"id": "cigarette", "state": {"lit": true, "drags_left": 3}},
			{"id": "lighter", "state": {}}], 0)
	var saved := {"position": [10.5, 0.25, -8.75], "yaw": 1.0, "pitch": 0.5, "items": saved_items}

	var pose := Player.pose_from_state(saved)
	check(pose.position == Vector3(10.5, 0.25, -8.75) and is_equal_approx(pose.yaw, 1.0) and is_equal_approx(pose.pitch, 0.5),
			"pose_from_state reads a valid pose")
	check(Player.pose_from_state(_through_json(saved)).position == Vector3(10.5, 0.25, -8.75),
			"also after a trip through JSON")
	var bad_poses: Array = [
		{}, {"position": [1, 2], "yaw": 0, "pitch": 0}, {"position": [1, 2, 3, 4], "yaw": 0, "pitch": 0},
		{"position": [1, 2, "3"], "yaw": 0, "pitch": 0}, {"position": "x", "yaw": 0, "pitch": 0},
		{"position": [320.1, 0, 0], "yaw": 0, "pitch": 0}, {"position": [0, 0, -1000], "yaw": 0, "pitch": 0},
		{"position": [NAN, 0, 0], "yaw": 0, "pitch": 0}, {"position": [0, INF, 0], "yaw": 0, "pitch": 0},
		{"position": [0, 0, 0], "yaw": NAN, "pitch": 0}, {"position": [0, 0, 0], "yaw": 0, "pitch": INF},
		{"position": [0, 0, 0], "yaw": "up", "pitch": 0}, {"position": [0, 0, 0], "yaw": 0},
		{"position": [0, 0, 0], "pitch": 0}, {"position": [true, 0, 0], "yaw": 0, "pitch": 0},
	]
	var all_refused := true
	for bad in bad_poses:
		all_refused = all_refused and Player.pose_from_state(bad).is_empty()
	check(all_refused, "pose_from_state refuses a missing, malformed, non-finite or out-of-range pose")
	check(Player.pose_from_state({"position": [320, -320, 0], "yaw": 7.0, "pitch": 9.0}).yaw <= PI,
			"the edge of the map is allowed, the yaw is wrapped")

	items.net_state = {"carried": [], "equipped": -1}
	# Sober: a drunk player's heading wanders (DrunkWalk) and would move the look.
	player.get_intoxication().sober_up()
	check(player.apply_state(_through_json(saved)) == true, "apply_state reports that a pose was applied")
	await physics_steps(2)
	check(player.global_position.distance_to(Vector3(10.5, 0.25, -8.75)) < 0.1
			and absf(player.get_look().x - 1.0) < 0.001 and absf(player.get_look().y - 0.5) < 0.001,
			"the player stands and looks where they were saved: %s, %s" % [player.global_position, player.get_look()])
	check(items.get_item_ids() == [CIGARETTE, &"lighter"] and items.get_equipped_id() == CIGARETTE
			and items.state_of(CIGARETTE) == {"lit": true, "drags_left": 3}, "and carries what they carried")

	player.apply_state({"position": [0, 0, 0], "yaw": 0.0, "pitch": 9.0})
	check(absf(player.get_look().y - max_pitch) < 0.0001, "a look straight past the limit is held at the player's own limit")

	player.teleport(Transform3D(Basis(), Vector3(2, 0, 2)))
	var state := player.get_state()
	check(state.keys().size() == 4 and state.position is Array and state.items.keys() == ["equipped", "carried"]
			and JSON.stringify(state) != "", "get_state is {position, yaw, pitch, items}, plain data")
	player.apply_state({"position": [-20.0, 0.25, 30.0], "yaw": -1.5, "pitch": -0.25, "items": saved_items})
	await physics_steps(2)
	var snapshot := player.get_state()
	var round_trip: Dictionary = _through_json(snapshot)
	player.teleport(Transform3D(Basis(), Vector3(2, 0, 2)))
	items.net_state = {"carried": [], "equipped": -1}
	check(player.apply_state(round_trip) == true and player.global_position.distance_to(Vector3(snapshot.position[0], snapshot.position[1], snapshot.position[2])) < 0.01
			and absf(player.get_look().x - snapshot.yaw) < 0.001 and absf(player.get_look().y - snapshot.pitch) < 0.001
			and player.get_items().get_state() == snapshot.items, "get_state then apply_state (through JSON) restores everything")

	# An invalid pose leaves the player alone, but the items are still applied.
	player.teleport(Transform3D(Basis(), Vector3(4, 0, 4)))
	player.set_look(0.3, 0.1)
	for bad in [{"position": [1, 2], "yaw": 0.0, "pitch": 0.0}, {"position": [900.0, 0, 0], "yaw": 0.0, "pitch": 0.0},
			{"position": [0, 0, 0], "yaw": NAN, "pitch": 0.0}, {}]:
		var data: Dictionary = bad.duplicate()
		data["items"] = _holder_state([{"id": "beer", "state": {"open": true, "sips_left": 1}}], -1)
		check(player.apply_state(data) == false and player.global_position.distance_to(Vector3(4, 0, 4)) < 0.001
				and is_equal_approx(player.get_look().x, 0.3) and items.state_of(BEER).sips_left == 1,
				"an unusable pose is refused (false), the player stays put, the items still apply")
	check(player.apply_state({"items": 5, "position": [1, 0, 1], "yaw": 0.0, "pitch": 0.0}) and items.state_of(BEER).sips_left == 1,
			"items that are not a dictionary are ignored without disturbing the pockets")

	# Someone else's player on the server: inputs queued before the restore must
	# not undo the look direction.
	var puppet := (load(PLAYER_SCENE) as PackedScene).instantiate() as Player
	puppet.name = "2"
	puppet.player_name = "Alice"
	puppet.set_owner_peer(2)
	world.get_node("Players").add_child(puppet)
	puppet.teleport(Transform3D(Basis(), Vector3(30, 0, 30)))
	var old_inputs: Array[MoveInput] = []
	for seq in range(3, 9):
		old_inputs.append(MoveInput.create(seq, Vector2.ZERO, false, false, 2.5, -0.5))
	puppet.receive_inputs(old_inputs)
	puppet.restore_pose(Vector3(40, 0.2, 40), 0.5, 0.25)
	await physics_steps(10)
	check(absf(puppet.get_look().x - 0.5) < 0.001 and absf(puppet.get_look().y - 0.25) < 0.001,
			"queued inputs from before the restore don't overwrite the look direction: %s" % puppet.get_look())
	var resent: Array[MoveInput] = [old_inputs[-1]]
	puppet.receive_inputs(resent)
	await physics_steps(10)
	check(absf(puppet.get_look().x - 0.5) < 0.001 and puppet.last_processed_input() == -1,
			"nor do copies of them that arrive afterwards (last input %d)" % puppet.last_processed_input())
	var fresh: Array[MoveInput] = []
	for seq in range(9, 13):
		fresh.append(MoveInput.create(seq, Vector2.ZERO, false, false, 1.0, 0.0))
	puppet.receive_inputs(fresh)
	await physics_steps(10)
	check(absf(puppet.get_look().x - 1.0) < 0.001, "new inputs from the owner steer the look again")
	puppet.free()
