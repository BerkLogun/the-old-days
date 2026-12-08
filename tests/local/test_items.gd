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
