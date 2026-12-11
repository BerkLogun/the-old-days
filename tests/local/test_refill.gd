extends LocalTest
## Refilling at the shop (the RefillPoints in Buildings/Bakkal): a smoked
## cigarette, a drunk or dropped beer comes back the way the player started
## with it, only for the player who asked, and only after the host's checks
## (InteractionService, ItemHolder.check_refill).

const CIGARETTE := &"cigarette"
const BEER := &"beer"
const PUPPET_ID := 2
## Not LocalTest.TEST_PORT: other test runs may use that one meanwhile.
const PORT := 7825

var _cig: CigaretteDefinition
var _beer: BeerDefinition
## [item_id, event] pairs played on the host player's own holder.
var _events: Array = []


func module_name() -> String:
	return "refill"


func run() -> void:
	print("Refill (fresh cigarette and beer at the shop)")
	_cig = ItemCatalog.find(CIGARETTE) as CigaretteDefinition
	_beer = ItemCatalog.find(BEER) as BeerDefinition
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(main)
	await get_tree().process_frame
	main._host("Tester", PORT)
	await get_tree().process_frame
	var world := main.get_world()
	var player := world.get_node("Players").get_child(0) as Player
	var items := player.get_items()
	var controller := player.get_node("InteractionController") as InteractionController
	var interactor := player.get_node("Interactor") as Interactor
	var service := world.get_interactions()
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as Hud
	items.event_played.connect(func(item_id: StringName, event: StringName) -> void: _events.append([item_id, event]))

	# The shop, wherever the stand is: positions are read from the nodes.
	var shop := world.get_node("Buildings/Bakkal") as Node3D
	var cig_point := shop.get_node("Cigarettes") as RefillPoint
	var beer_point := shop.get_node("Beer") as RefillPoint
	check(cig_point.item == _cig and beer_point.item == _beer, "the Bakkal offers cigarettes and beer")
	var cig_area := cig_point.get_node("Interactable") as Interactable
	var beer_area := beer_point.get_node("Interactable") as Interactable
	check(cig_area != null and beer_area != null, "each product has an Interactable")
	var cig_path := world.get_path_to(cig_area)
	var beer_path := world.get_path_to(beer_area)
	var front := Vector3(shop.global_basis.z.x, 0, shop.global_basis.z.z).normalized()
	var side := Vector3(shop.global_basis.x.x, 0, shop.global_basis.x.z).normalized()
	var floor_y := shop.global_position.y + 0.05
	var host_spot := _flat(cig_point.global_position, floor_y) + front * 1.0 - side * 0.3
	var puppet_spot := _flat(beer_point.global_position, floor_y) + front * 1.0 + side * 0.4
	await place(player, host_spot, _yaw_towards(-front))

	# --- Full items: nothing to refill ---
	check(items.check_refill(CIGARETTE) == "You already have a fresh cigarette.",
			"fresh cigarette: \"%s\"" % items.check_refill(CIGARETTE))
	check(items.check_refill(BEER) == "You already have a fresh beer.", "fresh beer: \"%s\"" % items.check_refill(BEER))
	var bytes := items.net_bytes
	service._handle_request(1, cig_path)
	service._handle_request(1, beer_path)
	await get_tree().process_frame
	check(items.net_bytes == bytes and _refills() == 0 and not items.is_busy(),
			"host refuses refills of full items: net_state byte-for-byte unchanged, no REFILL event")

	# --- Partly used items, through the real request path ---
	controller.perform(ItemHolder.Action.EQUIP, BEER)
	await _wait(_beer.equip_time)
	controller.perform(ItemHolder.Action.USE)  # open
	await _wait(_beer.open_time)
	for i in 2:
		controller.perform(ItemHolder.Action.USE)  # sip
		await _wait(_beer.sip_time)
	controller.perform(ItemHolder.Action.EQUIP, BEER)  # put away
	await _wait(_beer.equip_time)
	check(items.state_of(BEER) == {"open": true, "sips_left": _beer.sips - 2} and items.get_equipped() == null,
			"opened the beer, two sips, put it away: %s" % items.state_of(BEER))
	controller.perform(ItemHolder.Action.EQUIP, CIGARETTE)
	await _wait(_cig.equip_time)
	controller.perform(ItemHolder.Action.USE)  # light
	await _wait(_cig.light_time)
	for i in 2:
		controller.perform(ItemHolder.Action.USE)  # drag
		await _wait(_cig.drag_time)
	check(items.state_of(CIGARETTE) == {"lit": true, "drags_left": _cig.drags - 2} and items.get_equipped_id() == CIGARETTE,
			"lit the cigarette, two drags, still in hand: %s" % items.state_of(CIGARETTE))
	check(items.check_refill(CIGARETTE) == "" and items.check_refill(BEER) == "", "both can be refilled now")

	# Cigarette (lit, in hand): fresh and unlit, still in hand; beer untouched.
	var beer_before := items.state_of(BEER).duplicate(true)
	var equipped_index: int = items.net_state.equipped
	_events.clear()
	service._handle_request(1, cig_path)
	await get_tree().process_frame
	check(items.state_of(CIGARETTE) == _cig.initial_state(),
			"smoked cigarette comes back fresh (unlit, %d drags): %s" % [_cig.drags, items.state_of(CIGARETTE)])
	check(items.get_equipped_id() == CIGARETTE and items.net_state.equipped == equipped_index,
			"the lit cigarette in hand is replaced by a fresh unlit one, still in hand")
	check(items.state_of(BEER) == beer_before, "refilling the cigarette leaves the beer as it was: %s" % items.state_of(BEER))
	check(items.get_item_ids() == [CIGARETTE, &"lighter", BEER], "still one of each: %s" % [items.get_item_ids()])
	check(_events == [[CIGARETTE, ItemDefinition.REFILL]], "the owner gets one REFILL event: %s" % [_events])
	check(hud.get_message() == "Got a fresh cigarette.", "HUD: \"%s\"" % hud.get_message())
	check(not items.is_busy() and items.check_refill(BEER) == "", "no busy lock after a refill: the beer can be refilled right away")
	await _wait(_cig.duration_of(ItemDefinition.REFILL))

	# The refilled cigarette works as before.
	check(controller.hint_text().contains("Light it"), "hint offers to light it again: \"%s\"" % controller.hint_text())
	controller.perform(ItemHolder.Action.USE)
	await get_tree().process_frame
	check(_events.back() == [CIGARETTE, CigaretteDefinition.LIGHT] and items.state_of(CIGARETTE).lit,
			"the refilled cigarette can be lit (LIGHT event)")
	await _wait(_cig.light_time)
	controller.perform(ItemHolder.Action.USE)
	await get_tree().process_frame
	check(_events.back() == [CIGARETTE, CigaretteDefinition.DRAG] and items.state_of(CIGARETTE).drags_left == _cig.drags - 1,
			"and smoked (DRAG event, %d left)" % items.state_of(CIGARETTE).drags_left)
	await _wait(_cig.drag_time)

	# Beer (partly drunk, in the pocket): closed and full; cigarette untouched.
	var cig_before := items.state_of(CIGARETTE).duplicate(true)
	_events.clear()
	service._handle_request(1, beer_path)
	await get_tree().process_frame
	check(items.state_of(BEER) == _beer.initial_state(),
			"half-drunk beer comes back closed with %d sips: %s" % [_beer.sips, items.state_of(BEER)])
	check(items.state_of(CIGARETTE) == cig_before and items.get_equipped_id() == CIGARETTE,
			"refilling the beer leaves the lit cigarette in hand as it was: %s" % items.state_of(CIGARETTE))
	check(_events == [[BEER, ItemDefinition.REFILL]] and hud.get_message() == "Got a fresh beer.",
			"REFILL event for the beer; HUD: \"%s\"" % hud.get_message())
	await _wait(_beer.duration_of(ItemDefinition.REFILL))

	# Swap a fresh cigarette in again so it can be put away, then the beer works as before.
	service._handle_request(1, cig_path)
	await get_tree().process_frame
	check(items.state_of(CIGARETTE) == _cig.initial_state() and items.get_equipped_id() == CIGARETTE,
			"a lit cigarette in hand is refilled again: fresh, still in hand")
	await _wait(_cig.duration_of(ItemDefinition.REFILL))
	controller.perform(ItemHolder.Action.EQUIP, CIGARETTE)
	await _wait(_cig.equip_time)
	check(items.get_equipped() == null and _events.back() == [CIGARETTE, ItemDefinition.PUT_AWAY],
			"the fresh cigarette can be put away")
	controller.perform(ItemHolder.Action.EQUIP, BEER)
	await _wait(_beer.equip_time)
	controller.perform(ItemHolder.Action.USE)
	await get_tree().process_frame
	check(_events.back() == [BEER, BeerDefinition.OPEN] and items.state_of(BEER).open, "the refilled beer can be opened (OPEN event)")
	await _wait(_beer.open_time)
	controller.perform(ItemHolder.Action.USE)
	await get_tree().process_frame
	check(_events.back() == [BEER, BeerDefinition.SIP] and items.state_of(BEER).sips_left == _beer.sips - 1,
			"and sipped (SIP event, %d left)" % items.state_of(BEER).sips_left)
	await _wait(_beer.sip_time)

	# --- A dropped beer: one fresh one back, never more ---
	await place(player, host_spot + front * 0.8, _yaw_towards(front))  # drop it away from the stand
	controller.perform(ItemHolder.Action.DROP)
	await _wait(_beer.drop_time + DroppedItem.FALL_TIME)
	var can := world.get_node("DroppedItems").get_children().back() as DroppedItem
	check(can != null and can.item_id == BEER and not items.has_item(BEER), "dropped the open beer")
	await place(player, host_spot, _yaw_towards(-front))
	check(items.check_refill(BEER) == "", "a dropped beer can be refilled: \"%s\"" % items.check_refill(BEER))
	_events.clear()
	service._handle_request(1, beer_path)
	service._handle_request(1, beer_path)  # same frame
	await get_tree().process_frame
	check(items.get_item_ids().count(BEER) == 1 and items.state_of(BEER) == _beer.initial_state(),
			"exactly one fresh beer back, even when asked twice at once: %s" % [items.get_item_ids()])
	check(items.get_equipped() == null, "it goes into the pockets")
	check(_events == [[BEER, ItemDefinition.REFILL]], "one REFILL event: %s" % [_events])
	await _wait(_beer.duration_of(ItemDefinition.REFILL))
	service._handle_request(1, beer_path)
	await get_tree().process_frame
	check(items.get_item_ids().count(BEER) == 1 and items.check_refill(BEER) == "You already have a fresh beer.",
			"a second refill later is refused: no duplicates")
	check(is_instance_valid(can) and not can.is_queued_for_deletion() and can.item_state == {"open": true, "sips_left": _beer.sips - 1},
			"the dropped can stays on the ground as it was")

	# --- Drop-and-refill loops are limited (2 at once, then one per 30 s) ---
	var dropped_before := world.get_node("DroppedItems").get_child_count()
	for i in 2:
		await place(player, host_spot + front * 0.8, _yaw_towards(front))
		controller.perform(ItemHolder.Action.EQUIP, BEER)
		await _wait(_beer.equip_time)
		controller.perform(ItemHolder.Action.DROP)
		await _wait(_beer.drop_time + DroppedItem.FALL_TIME)
		await place(player, host_spot, _yaw_towards(-front))
		service._handle_request(1, beer_path)
		await get_tree().process_frame
	check(not items.has_item(BEER) and world.get_node("DroppedItems").get_child_count() == dropped_before + 2,
			"the third missing beer in a row is not replaced (restock limit): %s" % [items.get_item_ids()])
	ItemHolder._restocks = RateLimiter.new("shop restocks", 1.0 / 30.0, 2.0)  # as if time had passed
	service._handle_request(1, beer_path)
	await get_tree().process_frame
	check(items.get_item_ids().count(BEER) == 1 and items.state_of(BEER) == _beer.initial_state(),
			"after the wait a dropped beer is replaced again")

	# --- A second player (Alice, peer 2) on the host ---
	var puppet := (load(PLAYER_SCENE) as PackedScene).instantiate() as Player
	puppet.name = str(PUPPET_ID)
	puppet.player_name = "Alice"
	puppet.set_owner_peer(PUPPET_ID)
	world.get_node("Players").add_child(puppet)
	puppet.teleport(Transform3D(Basis(), puppet_spot))
	await physics_steps(2)
	var theirs := puppet.get_items()
	check(theirs.state_of(CIGARETTE) == _cig.initial_state() and theirs.state_of(BEER) == _beer.initial_state(),
			"Alice starts with her own fresh cigarette and beer")
	theirs.net_state = _with_states(theirs.net_state, {"lit": true, "drags_left": 3}, {"open": true, "sips_left": 2})
	var theirs_events: Array = []
	theirs.event_played.connect(func(item_id: StringName, event: StringName) -> void: theirs_events.append([item_id, event]))
	var theirs_changes := [0]
	theirs.state_changed.connect(func() -> void: theirs_changes[0] += 1)

	# Alice refills: only her items change, and only she hears about it.
	var host_bytes := items.net_bytes
	_events.clear()
	hud.flash("(marker)")
	service._handle_request(PUPPET_ID, cig_path)
	await get_tree().process_frame
	check(theirs.state_of(CIGARETTE) == _cig.initial_state(), "Alice's cigarette is refilled")
	check(theirs.state_of(BEER) == {"open": true, "sips_left": 2}, "Alice's beer is left alone")
	check(items.net_bytes == host_bytes, "the host player's items are byte-for-byte unchanged")
	check(_events.is_empty() and theirs_events.is_empty() and hud.get_message() == "(marker)",
			"no REFILL event or HUD message on the host for Alice's refill (it goes to peer %d only)" % PUPPET_ID)

	# The reverse: the host player refills, Alice's items stay as they are.
	items.net_state = _with_states(items.net_state, _cig.initial_state(), {"open": true, "sips_left": 3})
	var their_bytes := theirs.net_bytes
	_events.clear()
	service._handle_request(1, beer_path)
	await get_tree().process_frame
	check(items.state_of(BEER) == _beer.initial_state(), "the host player's beer is refilled")
	check(theirs.net_bytes == their_bytes and theirs_events.is_empty(), "Alice's items are unchanged, and she gets no event")
	check(_events == [[BEER, ItemDefinition.REFILL]] and hud.get_message() == "Got a fresh beer.",
			"the host player gets the REFILL event and the HUD message")

	# --- The host's checks ---
	await _wait(_cig.duration_of(ItemDefinition.REFILL))
	their_bytes = theirs.net_bytes
	host_bytes = items.net_bytes
	service._handle_request(99, beer_path)
	await get_tree().process_frame
	check(theirs.net_bytes == their_bytes and items.net_bytes == host_bytes, "host ignores a peer without a player")
	puppet.teleport(Transform3D(Basis(), puppet_spot + front * 8.0))
	check(service.check(puppet, beer_area, InteractionService.REACH + InteractionService.TARGET_SIZE
			+ InteractionService.LAG_TOLERANCE) == "Too far away.", "8 m from the stand is out of reach")
	service._handle_request(PUPPET_ID, beer_path)
	check(theirs.net_bytes == their_bytes, "host refuses a refill from 8 m away")
	puppet.teleport(Transform3D(Basis(), puppet_spot))
	theirs._busy_until_ms = Time.get_ticks_msec() + 1000
	check(theirs.check_refill(BEER) == "Your hands are busy.", "busy: \"%s\"" % theirs.check_refill(BEER))
	service._handle_request(PUPPET_ID, beer_path)
	check(theirs.net_bytes == their_bytes, "host refuses a refill while the player's hands are busy")
	theirs._busy_until_ms = 0
	theirs_changes[0] = 0
	service._handle_request(PUPPET_ID, beer_path)
	service._handle_request(PUPPET_ID, beer_path)
	check(theirs_changes[0] == 1 and theirs.state_of(BEER) == _beer.initial_state() and theirs.get_item_ids().count(BEER) == 1,
			"two requests in the same frame: only the first applies (%d change(s))" % theirs_changes[0])
	check(theirs.check_refill(BEER) == "You already have a fresh beer.", "the second is refused as already fresh")
	# The lighter is a starting item, but not one the shop has.
	check(theirs.check_refill(&"lighter") == "You can't take that.", "the lighter can't be refilled: \"%s\"" % theirs.check_refill(&"lighter"))
	check(theirs.check_refill(&"caviar") == "You can't take that.", "unknown item: \"%s\"" % theirs.check_refill(&"caviar"))
	puppet.queue_free()
	await physics_steps(2)

	# --- Through the real Interactor: prompt, E, HUD ---
	await place(player, host_spot, _yaw_towards(-front))
	await _wait(_cig.duration_of(ItemDefinition.REFILL))
	await _aim_at(player, cig_area.global_position)
	interactor.refresh()
	check(interactor.get_focus() == cig_area, "the crosshair finds the cigarettes on the stand")
	check(hud.get_prompt() == "You already have a fresh cigarette.", "full: prompt says why: \"%s\"" % hud.get_prompt())
	bytes = items.net_bytes
	interactor.interact()
	await get_tree().process_frame
	check(hud.get_message() == "You already have a fresh cigarette." and items.net_bytes == bytes,
			"E with a full cigarette is refused with the reason")

	controller.perform(ItemHolder.Action.EQUIP, CIGARETTE)
	await _wait(_cig.equip_time)
	controller.perform(ItemHolder.Action.USE)  # light
	await _wait(_cig.light_time)
	check(items.state_of(CIGARETTE).lit, "lit a cigarette again")
	await _aim_at(player, cig_area.global_position)
	interactor.refresh()
	var prompt := "[%s] Get a fresh cigarette" % PlayerInput.key_label(&"interact")
	check(interactor.get_focus() == cig_area and hud.get_prompt() == prompt, "partial: prompt \"%s\"" % hud.get_prompt())
	interactor.interact()
	await get_tree().process_frame
	check(items.state_of(CIGARETTE) == _cig.initial_state() and items.get_equipped_id() == CIGARETTE,
			"E gives a fresh unlit cigarette, still in hand")
	check(hud.get_message() == "Got a fresh cigarette.", "HUD: \"%s\"" % hud.get_message())
	await _wait(_cig.duration_of(ItemDefinition.REFILL))
	await _aim_at(player, cig_area.global_position)
	interactor.refresh()
	check(hud.get_prompt() == "You already have a fresh cigarette.", "prompt after: \"%s\"" % hud.get_prompt())
	bytes = items.net_bytes
	interactor.interact()
	await get_tree().process_frame
	check(hud.get_message() == "You already have a fresh cigarette." and items.net_bytes == bytes,
			"E again is refused with the reason")

	await end_session(main)


## Number of REFILL events the host player got.
func _refills() -> int:
	return _events.filter(func(e: Array) -> bool: return e[1] == ItemDefinition.REFILL).size()


func _wait(time: float) -> void:
	await seconds(time + 0.05)


static func _flat(position: Vector3, y: float) -> Vector3:
	return Vector3(position.x, y, position.z)


## The yaw that faces [param direction].
static func _yaw_towards(direction: Vector3) -> float:
	return atan2(-direction.x, -direction.z)


## [param state] (a net_state) with the cigarette and the beer in the given states.
static func _with_states(state: Dictionary, cigarette: Dictionary, beer: Dictionary) -> Dictionary:
	var next := state.duplicate(true)
	for entry: Dictionary in next.carried:
		if entry.item == CIGARETTE:
			entry.state = cigarette.duplicate()
		elif entry.item == BEER:
			entry.state = beer.duplicate()
	return next


## Turns the player's view (body yaw and head pitch) to look at [param target].
func _aim_at(player: Player, target: Vector3) -> void:
	var to := target - player.get_eye_position()
	var yaw := atan2(-to.x, -to.z)
	player.set_look(yaw, atan2(to.y, Vector2(to.x, to.z).length()))
	player.rotation.y = yaw
	# process_frame fires before nodes' _process: wait for the next one too,
	# so the Player has moved the camera.
	await get_tree().process_frame
	await get_tree().process_frame
