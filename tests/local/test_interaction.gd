extends LocalTest
## Interaction: aiming at things (Interactor), the host's checks
## (InteractionService) and the first user of it, picking up dropped items.

const CIGARETTE := &"cigarette"
const BEER := &"beer"
const PUPPET_ID := 2


func module_name() -> String:
	return "interaction"


func run() -> void:
	print("Interaction (aiming, host checks, picking up)")
	var main := await start_hosting()
	var world := main.get_world()
	var player := world.get_node("Players").get_child(0) as Player
	await place(player, Vector3(0, 0, 14), 0.0)
	var items := player.get_items()
	var interactor := player.get_node("Interactor") as Interactor
	var controller := player.get_node("InteractionController") as InteractionController
	var service := world.get_interactions()
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as Hud
	var beer := ItemCatalog.find(BEER) as BeerDefinition

	# --- Aiming and the prompt ---
	world.drop_item(CIGARETTE, {"lit": false, "drags_left": 4}, Vector3(0, 1.1, 13.2), 0.0)
	var cigarette := _last_drop(world)
	await physics_steps(2)
	await _aim_at(player, cigarette.global_position)
	interactor.refresh()
	check(interactor.get_focus() == cigarette.get_node("Interactable"), "the crosshair finds the cigarette on the ground")
	check(hud.get_prompt() == "You already have one.", "prompt says why it can't be taken: \"%s\"" % hud.get_prompt())
	interactor.interact()
	await get_tree().process_frame
	check(is_instance_valid(cigarette) and not cigarette.is_queued_for_deletion() and hud.get_message() == "You already have one.",
			"E is refused with the reason; the cigarette stays")
	interactor.refresh(false)
	check(interactor.get_focus() == null and hud.get_prompt() == "", "no prompt while the mouse is free (menus)")
	await _aim_at(player, cigarette.global_position + Vector3(0, 0, -3.0))
	interactor.refresh()
	check(interactor.get_focus() == null, "nothing in focus when looking past it")

	# --- Drop our own beer and pick it up again ---
	controller.perform(ItemHolder.Action.EQUIP, BEER)
	await seconds(beer.equip_time + 0.05)
	controller.perform(ItemHolder.Action.USE)  # open
	await seconds(beer.open_time + 0.05)
	controller.perform(ItemHolder.Action.DROP)
	await seconds(beer.drop_time + 0.05)
	var can := _last_drop(world)
	check(can != cigarette and can.item_id == BEER and not items.has_item(BEER), "dropped our open beer")
	await physics_steps(2)
	await _aim_at(player, can.global_position)
	interactor.refresh()
	check(hud.get_prompt() == "[E] Pick up the beer", "prompt: \"%s\"" % hud.get_prompt())
	interactor.interact()
	await get_tree().process_frame
	check(items.has_item(BEER) and items.state_of(BEER) == {"open": true, "sips_left": beer.sips},
			"E picks it up, still open with every sip left: %s" % items.state_of(BEER))
	check(items.get_equipped() == null, "it goes into the pockets, not the hand")
	check(not is_instance_valid(can) or can.is_queued_for_deletion(), "it is gone from the ground")
	check(controller.hint_text().contains("[2] Beer"), "hint offers it again: \"%s\"" % controller.hint_text())

	# --- The host's checks, with a second player ---
	var puppet := (load(PLAYER_SCENE) as PackedScene).instantiate() as Player
	puppet.name = str(PUPPET_ID)
	puppet.player_name = "Alice"
	puppet.set_owner_peer(PUPPET_ID)
	world.get_node("Players").add_child(puppet)
	puppet.teleport(Transform3D(Basis(), Vector3(1.0, 0, 13.2)))
	puppet.get_items().net_state = {"carried": [], "equipped": -1}  # empty pockets
	var theirs := puppet.get_items()
	var path := world.get_path_to(cigarette.get_node("Interactable"))

	puppet.teleport(Transform3D(Basis(), Vector3(8.0, 0, 13.2)))
	service._handle_request(PUPPET_ID, path)
	check(not theirs.has_item(CIGARETTE) and not cigarette.is_queued_for_deletion(), "host refuses a pickup from 8 m away")
	service._handle_request(99, path)
	check(not cigarette.is_queued_for_deletion(), "host ignores a peer without a player")
	service._handle_request(PUPPET_ID, NodePath("Players/1"))
	service._handle_request(PUPPET_ID, NodePath("Nowhere/At/All"))
	check(not theirs.has_item(CIGARETTE), "host ignores targets that aren't interactable")
	puppet.teleport(Transform3D(Basis(), Vector3(2.4, 0, 13.2)))
	check(service.check(puppet, cigarette.get_node("Interactable"),
			InteractionService.REACH + InteractionService.TARGET_SIZE) == "Too far away.",
			"2.4 m away is out of reach for the player's own check")
	theirs._busy_until_ms = Time.get_ticks_msec() + 1000
	service._handle_request(PUPPET_ID, path)
	check(not theirs.has_item(CIGARETTE), "host refuses while the player's hands are busy")
	theirs._busy_until_ms = 0
	service._handle_request(PUPPET_ID, path)
	check(theirs.has_item(CIGARETTE) and theirs.state_of(CIGARETTE) == {"lit": false, "drags_left": 4},
			"host allows it within reach plus lag tolerance; the cigarette keeps its state")
	service._handle_request(1, path)
	check(items.state_of(CIGARETTE).drags_left == (ItemCatalog.find(CIGARETTE) as CigaretteDefinition).drags,
			"a second pickup of the same item in the same frame is refused")

	# A flicked butt stays on the ground.
	world.drop_item(BEER, {"open": true, "sips_left": 0}, Vector3(1.0, 1.1, 12.6), 0.0)
	var empty_can := _last_drop(world)
	world.drop_item(CIGARETTE, {"lit": true, "drags_left": 2}, Vector3(1.3, 1.1, 12.6), 0.0)
	var butt := _last_drop(world)
	theirs.net_state = {"carried": [], "equipped": -1}
	await physics_steps(2)
	check((butt.get_node("Interactable") as Interactable).check(puppet) == "Leave it, it's a butt.",
			"a lit cigarette on the ground can't be picked up")
	service._handle_request(PUPPET_ID, world.get_path_to(butt.get_node("Interactable")))
	check(not theirs.has_item(CIGARETTE) and not butt.is_queued_for_deletion(), "host refuses the butt too")
	service._handle_request(PUPPET_ID, world.get_path_to(empty_can.get_node("Interactable")))
	check(theirs.has_item(BEER) and theirs.state_of(BEER).sips_left == 0, "an empty can can be picked up")
	await physics_steps(2)
	check(world.get_node("DroppedItems").get_children().filter(
			func(n: Node) -> bool: return not n.is_queued_for_deletion()) == [butt], "only the butt is left on the ground")

	puppet.queue_free()
	await end_session(main)


func _last_drop(world: World) -> DroppedItem:
	return world.get_node("DroppedItems").get_children().back() as DroppedItem


## Turns the player's view (body yaw and head pitch) to look at [param target].
func _aim_at(player: Player, target: Vector3) -> void:
	var to := target - player.get_eye_position()
	var yaw := atan2(-to.x, -to.z)
	player.set("_yaw", yaw)
	player.rotation.y = yaw
	player.set("_pitch", atan2(to.y, Vector2(to.x, to.z).length()))
	# process_frame fires before nodes' _process: wait for the next one too,
	# so the Player has moved the camera.
	await get_tree().process_frame
	await get_tree().process_frame
