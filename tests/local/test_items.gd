extends LocalTest
## Items: cigarette, lighter and beer rules, host validation, first-person
## presentation, dropping and the dropped-item cap.


func module_name() -> String:
	return "items"


func _count_exhales(world: Node) -> int:
	return world.get_children().filter(func(n: Node) -> bool: return n is ExhaleSmoke).size()


func run() -> void:
	print("Items (cigarette, lighter, beer)")
	var main := await start_hosting()
	var world := main.get_world()
	var player := world.get_node("Players").get_child(0) as Player
	await place(player, Vector3(0, 0, 14), 0.0)
	var items := player.get_items()
	var controller := player.get_node("InteractionController") as InteractionController
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as Hud
	var first_person := player.get_node("CameraPivot/Camera3D/FirstPersonItems") as FirstPersonItems
	var events: Array[int] = []
	items.event_played.connect(func(e: PlayerItems.Event) -> void: events.append(e))

	check(items.get_multiplayer_authority() == 1 and player.get_multiplayer_authority() == 1,
			"items are host-authoritative")
	check(items.has_cigarette and items.has_lighter and items.has_beer and items.equipped == PlayerItems.Item.NONE,
			"starts with a cigarette, a lighter and a beer, hands empty")
	check(hud != null and hud.visible, "HUD shown for the local player")
	check(hud.get_session_info().begins_with("Hosting"), "host sees where friends can join: \"%s\"" % hud.get_session_info())
	check(not player.has_node("ThirdPersonItems"), "own third-person items removed (first person)")
	check(controller.hint_text().contains("[1] Cigarette") and controller.hint_text().contains("[2] Beer"),
			"hint lists what you can take out: \"%s\"" % controller.hint_text())

	controller.perform(PlayerItems.Action.USE)
	await get_tree().process_frame
	check(events.is_empty() and hud.get_message() == "Nothing in your hand.", "using an empty hand is refused with a reason")

	# --- Cigarette ---
	controller.perform(PlayerItems.Action.TOGGLE_CIGARETTE)
	await get_tree().process_frame
	check(items.equipped == PlayerItems.Item.CIGARETTE and events == [PlayerItems.Event.EQUIP], "1 takes out the cigarette")
	var cigarette := first_person.get_node("RightHand/Item").get_child(0) as CigaretteModel
	check(cigarette.visible, "cigarette shown in first person")
	items.request(PlayerItems.Action.TOGGLE_BEER)
	await get_tree().process_frame
	check(items.equipped == PlayerItems.Item.CIGARETTE and events.size() == 1, "host ignores requests while busy")
	await seconds(PlayerItems.EQUIP_TIME + 0.05)
	check(controller.hint_text().contains("[LMB] Light it"), "hint: LMB lights it")

	controller.perform(PlayerItems.Action.USE)
	await get_tree().process_frame
	check(items.cigarette_lit and events.back() == PlayerItems.Event.LIGHT, "LMB lights the cigarette")
	var lighter := first_person.get_node("LeftHand/Item").get_child(0) as LighterModel
	check(lighter.visible and not (cigarette.get_node("Body/Ember") as Node3D).visible,
			"lighter comes up; ember not lit before the flame reaches it")
	await seconds(HeldItemPresenter.CIGARETTE_CATCHES_AT + 0.1)
	check((cigarette.get_node("Body/Ember") as Node3D).visible and (lighter.get_node("Flame") as Node3D).visible,
			"the flame lights the cigarette")
	check((cigarette.get_node("Body/Ember/TipSmoke") as CPUParticles3D).emitting, "smoke rises from the tip")
	check(items.check(PlayerItems.Action.TOGGLE_CIGARETTE) != "" and items.check(PlayerItems.Action.TOGGLE_BEER) != "",
			"a lit cigarette can't be put away or swapped")
	await seconds(PlayerItems.LIGHT_TIME - HeldItemPresenter.CIGARETTE_CATCHES_AT)
	check(not lighter.visible and not (lighter.get_node("Flame") as Node3D).visible, "lighter closed and put away after lighting")

	# Somebody else tries to smoke our cigarette.
	var drags_before := items.drags_left
	items._handle_request(7, PlayerItems.Action.USE)
	check(items.drags_left == drags_before, "host ignores another peer's request for our items")

	controller.perform(PlayerItems.Action.USE)
	await get_tree().process_frame
	check(events.back() == PlayerItems.Event.DRAG and items.drags_left == PlayerItems.DRAGS_PER_CIGARETTE - 1,
			"LMB takes a drag (%d left)" % items.drags_left)
	var smoke_before := _count_exhales(world)
	await seconds(PlayerItems.EXHALE_AT + 0.1)
	check(_count_exhales(world) == smoke_before + 1, "smoke is breathed out after the drag")
	check(cigarette.get_node("Body/Paper").scale.y < 1.0, "cigarette burns down")
	await seconds(PlayerItems.DRAG_TIME - PlayerItems.EXHALE_AT)

	# Smoke it to the end (skip waiting for each animation).
	while items.drags_left > 0:
		items._busy_until_ms = 0
		items.request(PlayerItems.Action.USE)
	check(items.check(PlayerItems.Action.USE) == "It's finished.", "a cigarette lasts %d drags" % PlayerItems.DRAGS_PER_CIGARETTE)
	check(controller.hint_text().contains("[G] Flick it"), "hint: G flicks the butt away")
	items._busy_until_ms = 0
	controller.perform(PlayerItems.Action.DROP)
	await get_tree().process_frame
	var dropped := world.get_node("DroppedItems")
	check(dropped.get_child_count() == 1 and (dropped.get_child(0) as DroppedItem).kind == DroppedItem.Kind.BUTT,
			"G drops the butt into the world")
	check(items.equipped == PlayerItems.Item.NONE and not items.has_cigarette and not items.cigarette_lit,
			"cigarette is gone from the hand")
	await seconds(DroppedItem.FALL_TIME + 0.1)
	var butt := dropped.get_child(0) as DroppedItem
	var model := butt.get_child(0) as Node3D
	check(absf(model.global_position.y - player.global_position.y) < 0.05,
			"butt falls and lands on the ground (y=%.3f)" % model.global_position.y)
	check((model.get_node("Body/Ember") as Node3D).visible, "dropped butt is still smouldering")
	check(items.check(PlayerItems.Action.TOGGLE_CIGARETTE) == "No cigarettes left.", "only one cigarette")

	# --- Beer ---
	items._busy_until_ms = 0
	controller.perform(PlayerItems.Action.TOGGLE_BEER)
	await seconds(PlayerItems.EQUIP_TIME + 0.05)
	check(items.equipped == PlayerItems.Item.BEER and controller.hint_text().contains("[LMB] Open"), "2 takes out the beer")
	controller.perform(PlayerItems.Action.USE)
	await get_tree().process_frame
	check(items.beer_open and events.back() == PlayerItems.Event.OPEN, "LMB opens the can")
	controller.perform(PlayerItems.Action.USE)
	check(items.sips_left == PlayerItems.SIPS_PER_BEER, "can't drink while still opening it")
	await seconds(PlayerItems.OPEN_TIME + 0.05)
	controller.perform(PlayerItems.Action.USE)
	await get_tree().process_frame
	check(events.back() == PlayerItems.Event.SIP and items.sips_left == PlayerItems.SIPS_PER_BEER - 1, "LMB takes a sip")
	await seconds(PlayerItems.SIP_TIME + 0.05)
	controller.perform(PlayerItems.Action.TOGGLE_BEER)
	await seconds(PlayerItems.EQUIP_TIME + 0.05)
	check(items.equipped == PlayerItems.Item.NONE and items.has_beer and items.beer_open, "2 puts the open can away")
	controller.perform(PlayerItems.Action.TOGGLE_BEER)
	await seconds(PlayerItems.EQUIP_TIME + 0.05)
	while items.sips_left > 0:
		items._busy_until_ms = 0
		items.request(PlayerItems.Action.USE)
	check(items.check(PlayerItems.Action.USE) == "It's empty.", "a can holds %d sips" % PlayerItems.SIPS_PER_BEER)
	items._busy_until_ms = 0
	controller.perform(PlayerItems.Action.DROP)
	await get_tree().process_frame
	check(dropped.get_child_count() == 2 and (dropped.get_child(1) as DroppedItem).kind == DroppedItem.Kind.EMPTY_CAN,
			"G drops the empty can")
	check(not items.has_beer and controller.hint_text().is_empty(), "nothing left to take out")

	# The ground doesn't fill up forever.
	for i in DroppedItemSpawner.MAX_ITEMS + 5:
		world.drop_item(DroppedItem.Kind.CLOSED_CAN, Vector3(i * 0.2 - 5.0, 1.0, 12.0), 0.0)
	await get_tree().process_frame
	check(dropped.get_child_count() == DroppedItemSpawner.MAX_ITEMS,
			"at most %d dropped items (%d)" % [DroppedItemSpawner.MAX_ITEMS, dropped.get_child_count()])

	await end_session(main)
