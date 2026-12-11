extends LocalTest
## Holding the use key keeps drinking and smoking; drinking and smoking a lot
## makes the player tipsy and light-headed (Intoxication): the view sways, the
## screen wobbles, other players' bodies sway.

const BEER := &"beer"
const CIGARETTE := &"cigarette"


func module_name() -> String:
	return "intoxication"


func run() -> void:
	print("Holding use, drunkenness and head rush")
	_test_intake()
	_test_levels()
	_test_feelings()
	_test_animator_sway()
	await _test_follow_on()
	await _test_in_game()


## Holding keeps the can (or cigarette) at the lips: the next sip follows on
## before the hand would lower, at the real timings.
func _test_follow_on() -> void:
	var main := await start_hosting()
	var player := main.get_world().get_node("Players").get_child(0) as Player
	await place(player, Vector3(0, 0, 14), 0.0)
	var items := player.get_items()
	var controller := player.get_controls()
	var beer := ItemCatalog.find(BEER) as BeerDefinition
	var cig := ItemCatalog.find(CIGARETTE) as CigaretteDefinition
	var hand := player.get_node("CameraPivot/Camera3D/FirstPersonItems/RightHand") as Node3D
	var events: Array[StringName] = []
	items.event_played.connect(func(_item: StringName, e: StringName) -> void: events.append(e))
	check(beer.continue_after(BeerDefinition.SIP) < BeerCanModel.SIP_LOWER_AT - 0.3
			and cig.continue_after(CigaretteDefinition.DRAG) < CigaretteModel.DRAG_LOWER_AT - 0.3,
			"a sip or drag may follow on well before the hand lowers")
	check(beer.continue_after(BeerDefinition.OPEN) < 0.0 and cig.continue_after(CigaretteDefinition.LIGHT) < 0.0,
			"opening and lighting can't be followed on")

	controller.perform(ItemHolder.Action.EQUIP, BEER)
	await seconds(beer.equip_time + 0.05)
	controller.perform(ItemHolder.Action.USE)
	await seconds(beer.open_time + 0.05)
	var at_mouth := (items.get_node("..") as Player).get_node("CameraPivot/Camera3D/FirstPersonItems") as FirstPersonItems
	var mouth_pose := at_mouth.get_model(BEER).fp_hand_pose(&"mouth").origin

	# Host rule: too early is refused, while at the lips is accepted.
	items.request(ItemHolder.Action.USE)
	await seconds(0.5)
	items.request(ItemHolder.Action.USE)
	await get_tree().process_frame
	check(events.count(BeerDefinition.SIP) == 1, "a second sip half a second in is refused (hand on its way up)")
	await seconds(beer.sip_continue_at - 0.5 + 0.05)
	items.request(ItemHolder.Action.USE)
	await get_tree().process_frame
	check(events.count(BeerDefinition.SIP) == 2, "but follows on once the can is at the lips")
	items.request(ItemHolder.Action.EQUIP, BEER)
	await get_tree().process_frame
	check(items.get_equipped_id() == BEER, "putting it away still waits for the sip to end")
	await seconds(beer.sip_time + 0.1)

	# Holding: sip after sip without lowering.
	var sips := events.count(BeerDefinition.SIP)
	controller.set_use_held(true)
	controller.perform(ItemHolder.Action.USE)
	var furthest := 0.0
	var started := Time.get_ticks_msec()
	while Time.get_ticks_msec() - started < 3200:
		await get_tree().process_frame
		if Time.get_ticks_msec() - started > 500:
			furthest = maxf(furthest, hand.position.distance_to(mouth_pose))
	controller.set_use_held(false)
	var held_sips := events.count(BeerDefinition.SIP) - sips
	check(held_sips >= 3, "holding: a sip every ~%.1f s (%d in 3.2 s)" % [beer.sip_continue_at, held_sips])
	check(furthest < 0.01, "the can stays at the lips between sips (moved %.3f m)" % furthest)
	await seconds(beer.sip_time + 0.2)
	check(hand.position.distance_to(mouth_pose) > 0.05, "let go: the can comes down")

	await end_session(main)


func _test_intake() -> void:
	var beer := ItemCatalog.find(BEER) as BeerDefinition
	var cig := ItemCatalog.find(CIGARETTE) as CigaretteDefinition
	check(beer.intake(BeerDefinition.SIP) == {Intoxication.ALCOHOL: beer.alcohol_per_sip}
			and beer.intake(BeerDefinition.OPEN).is_empty(), "a sip of beer is alcohol, opening the can isn't")
	check(cig.intake(CigaretteDefinition.DRAG) == {Intoxication.NICOTINE: cig.nicotine_per_drag}
			and cig.intake(CigaretteDefinition.LIGHT).is_empty(), "a drag is nicotine, lighting up isn't")
	check(ItemCatalog.find(&"lighter").intake(&"equip").is_empty(), "other items put nothing in")


func _test_levels() -> void:
	var tox := Intoxication.new()
	check(tox.dizziness() == 0.0 and tox.head_rush() == 0.0, "sober to begin with")
	for i in 2:
		tox.take({Intoxication.ALCOHOL: 1.0})
	tox.advance(30.0)
	check(tox.alcohol_pending == 0.0 and tox.drunkenness() == 0.0, "two sips: nothing felt (alcohol %.2f)" % tox.alcohol)
	tox.sober_up()
	for i in 6:
		tox.take({Intoxication.ALCOHOL: 1.0})
	check(tox.drunkenness() == 0.0 and tox.alcohol_pending == 6.0, "a can goes in slowly: nothing felt at once")
	tox.advance(10.0)
	var early := tox.drunkenness()
	tox.advance(10.0)
	check(tox.drunkenness() > early and tox.drunkenness() > 0.15,
			"it kicks in over the next seconds (%.2f, then %.2f)" % [early, tox.drunkenness()])
	for i in 6:
		tox.take({Intoxication.ALCOHOL: 1.0})
	tox.advance(40.0)
	var two_cans := tox.drunkenness()
	check(two_cans > 0.5 and two_cans < 1.0, "two cans: properly tipsy, not falling over (%.2f)" % two_cans)
	for i in 100:
		tox.take({Intoxication.ALCOHOL: 1.0})
	check(tox.alcohol_pending + tox.alcohol <= tox.max_alcohol, "a binge is capped")
	tox.advance(1000.0)
	check(tox.dizziness() == 0.0 and tox.alcohol == 0.0, "sober again after a while")

	for i in 3:
		tox.take({Intoxication.NICOTINE: 1.0})
	check(tox.head_rush() == 0.0, "a few drags: no head rush")
	for i in 5:
		tox.take({Intoxication.NICOTINE: 1.0})
	check(tox.head_rush() > 0.5 and tox.dizziness() > 0.25 and tox.dizziness() < tox.head_rush(),
			"chain-smoking: a head rush at once (%.2f), a little dizzy (%.2f)" % [tox.head_rush(), tox.dizziness()])
	tox.advance(60.0)
	check(tox.head_rush() == 0.0, "the head rush is gone within a minute")
	tox.free()


func _test_feelings() -> void:
	var tox := Intoxication.new()
	var said: Array[String] = []
	tox.felt.connect(func(text: String) -> void: said.append(text))
	for i in 8:
		tox.take({Intoxication.ALCOHOL: 1.0})
	for i in 60:
		tox.advance(0.5)
	check(said.is_empty(), "only the local player is told how they feel")
	tox.sober_up()
	tox.set_local(true)
	for i in 8:
		tox.take({Intoxication.ALCOHOL: 1.0})
	for i in 60:
		tox.advance(0.5)
	check(said == ["You feel a bit tipsy."], "getting tipsy is said once: %s" % [said])
	for i in 8:
		tox.take({Intoxication.ALCOHOL: 1.0})
	for i in 80:
		tox.advance(0.5)
	check(said.back() == "You're getting drunk." and said.size() == 2, "and getting drunk: %s" % [said])
	tox.advance(1000.0)
	for i in 8:
		tox.take({Intoxication.ALCOHOL: 1.0})
	for i in 60:
		tox.advance(0.5)
	check(said.size() == 3 and said.back() == "You feel a bit tipsy.", "said again after sobering up: %s" % [said])
	said.clear()
	for i in 8:
		tox.take({Intoxication.NICOTINE: 1.0})
	tox.advance(0.1)
	check(said == ["Head rush..."], "a head rush is said: %s" % [said])
	tox.free()


func _test_animator_sway() -> void:
	var player := (load(PLAYER_SCENE) as PackedScene).instantiate() as Player
	add_child(player)
	var animator := player.get_node("VisualRoot") as PlayerAnimator
	for i in 30:
		animator.update_locomotion(0.0, true, 0.05)
	var sober := animator.get_bone_direction("chest")
	var foot := animator.get_bone_position("foot.L")
	animator.set_sway(1.0)
	var lean := 0.0
	for i in 200:
		animator.update_locomotion(0.0, true, 0.05)
		lean = maxf(lean, animator.get_bone_direction("chest").angle_to(sober))
	check(lean > deg_to_rad(2.0) and lean < deg_to_rad(12.0),
			"a dizzy body sways from the hips (up to %.1f deg)" % rad_to_deg(lean))
	check(animator.get_bone_position("foot.L").distance_to(foot) < 0.02, "feet stay planted")
	animator.set_sway(0.0)
	for i in 200:
		animator.update_locomotion(0.0, true, 0.05)
	check(animator.get_bone_direction("chest").angle_to(sober) < deg_to_rad(0.3), "and stands straight again when sober")
	player.free()


func _test_in_game() -> void:
	var main := await start_hosting()
	var world := main.get_world()
	var player := world.get_node("Players").get_child(0) as Player
	await place(player, Vector3(0, 0, 14), 0.0)
	var items := player.get_items()
	var controller := player.get_controls()
	var tox := player.get_intoxication()
	var camera := player.get_node("CameraPivot/Camera3D") as Camera3D
	var beer := ItemCatalog.find(BEER) as BeerDefinition
	var cig := ItemCatalog.find(CIGARETTE) as CigaretteDefinition
	var times := [beer.open_time, beer.sip_time, cig.light_time, cig.drag_time, beer.sip_continue_at, cig.drag_continue_at]
	beer.open_time = 0.2
	beer.sip_time = 0.3
	cig.light_time = 0.2
	cig.drag_time = 0.3
	beer.sip_continue_at = 0.2
	cig.drag_continue_at = 0.2
	var events: Array[StringName] = []
	items.event_played.connect(func(_item: StringName, e: StringName) -> void: events.append(e))

	check(tox != null and is_zero_approx(camera.global_rotation.z), "the local player starts sober, the view level")

	# Hold to keep drinking: one press opens the can and keeps sipping.
	controller.perform(ItemHolder.Action.EQUIP, BEER)
	await seconds(beer.equip_time + 0.05)
	controller.set_use_held(true)
	controller.perform(ItemHolder.Action.USE)
	await seconds(beer.open_time + 3 * (beer.sip_time + InteractionController.REPEAT_MARGIN) + 0.2)
	var sips := events.count(BeerDefinition.SIP)
	check(events.has(BeerDefinition.OPEN) and sips >= 3,
			"holding the key opens the can and keeps drinking (%d sips)" % sips)
	controller.set_use_held(false)
	await seconds(beer.sip_time + 0.3)
	var after_release := events.count(BeerDefinition.SIP)
	await seconds(1.0)
	check(events.count(BeerDefinition.SIP) == after_release, "letting go stops drinking")
	# Less what has worn off since (a few seconds of decay).
	check(tox.alcohol + tox.alcohol_pending >= after_release - tox.alcohol_decay * 10.0,
			"every sip went into the player (%.2f for %d sips)" % [tox.alcohol + tox.alcohol_pending, after_release])

	controller.set_use_held(true)
	await seconds(6 * (beer.sip_time + InteractionController.REPEAT_MARGIN))
	check(items.state_of(BEER).sips_left == 0, "held until the can is empty")
	var requests := events.size()
	await seconds(1.5)
	check(events.size() == requests and controller.is_use_held(), "holding on an empty can does nothing more")
	controller.set_use_held(false)

	# Hold to keep smoking: lights up, then drag after drag.
	controller.perform(ItemHolder.Action.EQUIP, BEER)
	await seconds(beer.equip_time + 0.05)
	controller.perform(ItemHolder.Action.EQUIP, CIGARETTE)
	await seconds(cig.equip_time + 0.05)
	controller.set_use_held(true)
	controller.perform(ItemHolder.Action.USE)
	await seconds(cig.light_time + 4 * (cig.drag_time + InteractionController.REPEAT_MARGIN) + 0.2)
	controller.set_use_held(false)
	check(events.has(CigaretteDefinition.LIGHT) and events.count(CigaretteDefinition.DRAG) >= 4,
			"holding the key lights the cigarette and keeps smoking (%d drags)" % events.count(CigaretteDefinition.DRAG))

	# Effects: as drunk as it gets.
	tox.alcohol = tox.max_alcohol
	var roll := 0.0
	var yaw_before := player.get_look().x
	for i in 40:
		await get_tree().process_frame
		roll = maxf(roll, absf(camera.global_rotation.z))
	check(roll > deg_to_rad(0.5), "drunk: the view sways (roll up to %.1f deg)" % rad_to_deg(roll))
	check(player.get_look().x == yaw_before, "only the view: where the player looks is untouched")
	var dizziness: Variant = RenderingServer.global_shader_parameter_get(&"screen_dizziness")
	if dizziness != null:
		check(float(dizziness) > 0.9, "the screen wobbles (screen_dizziness %.2f)" % float(dizziness))
	tox.sober_up()
	await get_tree().process_frame
	await get_tree().process_frame
	check(is_zero_approx(camera.global_rotation.z), "sober: the view is level again")

	beer.open_time = times[0]
	beer.sip_time = times[1]
	cig.light_time = times[2]
	cig.drag_time = times[3]
	beer.sip_continue_at = times[4]
	cig.drag_continue_at = times[5]
	await end_session(main)
	dizziness = RenderingServer.global_shader_parameter_get(&"screen_dizziness")
	check(dizziness == null or float(dizziness) == 0.0, "leaving the session clears the screen effects")
