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
	await _test_in_game()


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
	var times := [beer.open_time, beer.sip_time, cig.light_time, cig.drag_time]
	beer.open_time = 0.2
	beer.sip_time = 0.3
	cig.light_time = 0.2
	cig.drag_time = 0.3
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
	check(tox.alcohol + tox.alcohol_pending >= after_release - 0.1, "every sip went into the player (%.1f)" % (tox.alcohol + tox.alcohol_pending))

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
	await end_session(main)
	dizziness = RenderingServer.global_shader_parameter_get(&"screen_dizziness")
	check(dizziness == null or float(dizziness) == 0.0, "leaving the session clears the screen effects")
