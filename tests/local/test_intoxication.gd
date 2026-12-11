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
	_test_drunk_walk()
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

	# Smoke: one drag breathes out the usual puff, a long (held) drag more,
	# and the breath follows the mouth.
	var world := main.get_world()
	controller.perform(ItemHolder.Action.EQUIP, BEER)
	await seconds(beer.equip_time + 0.05)
	controller.perform(ItemHolder.Action.EQUIP, CIGARETTE)
	await seconds(cig.equip_time + 0.05)
	controller.perform(ItemHolder.Action.USE)
	await seconds(cig.light_time + 0.1)
	var base_amount := (load("res://game/items/cigarette/exhale_smoke.tscn") as PackedScene).instantiate() as ExhaleSmoke
	controller.perform(ItemHolder.Action.USE)
	await seconds(CigaretteModel.EXHALE_AT + 0.1)
	var one := _newest_smoke(world)
	check(one != null and one.amount == base_amount.amount, "one drag: one ordinary breath (%d puffs)" % (one.amount if one else 0))
	await seconds(cig.drag_time - CigaretteModel.EXHALE_AT + 0.1)
	var drags := events.count(CigaretteDefinition.DRAG)
	controller.set_use_held(true)
	controller.perform(ItemHolder.Action.USE)
	await seconds(2.0 * (cig.drag_continue_at + InteractionController.FOLLOW_ON_MARGIN) + 0.4)
	controller.set_use_held(false)
	var in_a_row := events.count(CigaretteDefinition.DRAG) - drags
	await seconds(CigaretteModel.EXHALE_AT + 0.1)
	var long_breath := _newest_smoke(world)
	check(in_a_row >= 3 and long_breath != one and long_breath.amount > base_amount.amount * 2,
			"%d drags in one go: a bigger breath (%d puffs, lasting %.1f s)" % [in_a_row, long_breath.amount, long_breath.lifetime])
	var mouth := player.get_node("CameraPivot/Camera3D/FirstPersonItems/Mouth") as Node3D
	player.teleport(Transform3D(Basis.IDENTITY, player.global_position + Vector3(3.0, 0.0, 0.0)))
	await get_tree().process_frame
	await get_tree().process_frame
	check(long_breath.global_position.distance_to(mouth.global_position) < 0.05,
			"walk away while breathing out: the smoke comes from where the mouth is now")
	base_amount.free()

	await end_session(main)


func _newest_smoke(world: Node) -> ExhaleSmoke:
	var found: ExhaleSmoke = null
	for node in world.get_children():
		if node is ExhaleSmoke:
			found = node
	return found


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
	tox.take({Intoxication.ALCOHOL: 1.0})
	tox.advance(30.0)
	check(tox.alcohol_pending == 0.0 and tox.drunkenness() == 0.0, "one sip: nothing felt (alcohol %.2f)" % tox.alcohol)
	tox.sober_up()
	for i in 6:
		tox.take({Intoxication.ALCOHOL: 1.0})
	check(tox.drunkenness() == 0.0 and tox.alcohol_pending == 6.0, "a can goes in slowly: nothing felt at once")
	tox.advance(8.0)
	var early := tox.drunkenness()
	tox.advance(12.0)
	var one_can := tox.drunkenness()
	check(one_can > early and one_can > 0.4 and one_can < 1.0,
			"it kicks in over the next seconds (%.2f, then %.2f)" % [early, one_can])
	for i in 6:
		tox.take({Intoxication.ALCOHOL: 1.0})
	tox.advance(25.0)
	var two_cans := tox.drunkenness()
	check(two_cans > 1.0, "two cans: past properly drunk (%.2f)" % two_cans)
	var levels: Array[float] = []
	for can in 4:
		for i in 6:
			tox.take({Intoxication.ALCOHOL: 1.0})
		tox.advance(25.0)
		levels.append(tox.drunkenness())
	check(levels[0] > two_cans and levels[1] > levels[0] and levels[2] > levels[1] and levels[3] > levels[2],
			"no ceiling: every can makes it worse (%s)" % [levels])
	check(levels[3] > 4.0 and is_finite(levels[3]) and tox.dizziness() >= levels[3], "six cans: absurd (%.1f)" % levels[3])
	tox.advance(3600.0)
	check(tox.dizziness() == 0.0 and tox.alcohol == 0.0, "sober again after a while")

	for i in 3:
		tox.take({Intoxication.NICOTINE: 1.0})
	check(tox.head_rush() == 0.0, "a few drags: no head rush")
	for i in 4:
		tox.take({Intoxication.NICOTINE: 1.0})
	var rush := tox.head_rush()
	check(rush > 1.0 and tox.dizziness() > 0.5 and tox.dizziness() < rush,
			"chain-smoking: a head rush at once (%.2f), dizzy (%.2f)" % [rush, tox.dizziness()])
	for i in 6:
		tox.take({Intoxication.NICOTINE: 1.0})
	check(tox.head_rush() > rush + 1.5, "no ceiling there either (%.2f)" % tox.head_rush())
	tox.advance(120.0)
	check(tox.head_rush() == 0.0, "the head rush is gone within a couple of minutes")
	tox.free()


func _test_feelings() -> void:
	var tox := Intoxication.new()
	var said: Array[String] = []
	tox.felt.connect(func(text: String) -> void: said.append(text))
	tox.alcohol = 30.0
	tox.advance(0.01)
	check(said.is_empty(), "only the local player is told how they feel")
	tox.sober_up()
	tox.set_local(true)
	var expected: Array[String] = []
	for feeling: Array in Intoxication.DRUNK_FEELINGS:
		expected.append(feeling[1])
	for alcohol in range(1, 60):
		tox.alcohol = alcohol
		tox.advance(0.01)
	check(said == expected, "drinking on, each feeling is said once, in order: %s" % [said])
	tox.alcohol = 0.0
	tox.advance(0.01)
	said.clear()
	tox.alcohol = 7.0
	tox.advance(0.01)
	check(said == ["You're getting drunk."], "a big jump says only the strongest: %s" % [said])
	said.clear()
	tox.alcohol = 0.0
	tox.nicotine = 7.0
	tox.advance(0.01)
	check(said == ["Head rush..."], "a head rush is said: %s" % [said])
	tox.nicotine = 15.0
	tox.advance(0.01)
	check(said.back() == "Your lungs are a chimney.", "and a worse one: %s" % [said])
	tox.free()


func _test_drunk_walk() -> void:
	var walk := DrunkWalk.new(1234)
	var forward := Vector2(0.0, -1.0)
	var sober := walk.steer(forward, 0.0, 1.0 / 60.0)
	check(sober.move == forward and sober.turn == 0.0, "sober: walks straight")
	check(walk.steer(forward, 0.2, 1.0 / 60.0).move == forward, "a little tipsy: still straight")
	var lefts := 0
	var rights := 0
	var turned := 0.0
	var stumbled := false
	var longest := 0.0
	for i in 60 * 20:
		var steered := walk.steer(forward, 1.5, 1.0 / 60.0)
		var move: Vector2 = steered.move
		longest = maxf(longest, move.length())
		if move.x < -0.2:
			lefts += 1
		elif move.x > 0.2:
			rights += 1
		turned += steered.turn
		stumbled = stumbled or walk.is_stumbling()
	check(lefts > 60 and rights > 60, "drunk: the feet drift left and right in turn (%d / %d ticks)" % [lefts, rights])
	check(stumbled, "and stumbles now and then")
	check(longest <= 1.0001, "never faster than walking allows (%.3f)" % longest)
	var heading := 0.0
	var wander := 0.0
	for i in 60 * 10:
		heading += walk.steer(Vector2.ZERO, 1.5, 1.0 / 60.0).turn
		wander = maxf(wander, absf(heading))
	check(wander > 0.1, "the heading wanders (up to %.0f deg)" % rad_to_deg(wander))
	var shuffled := 0.0
	for i in 60 * 5:
		shuffled = maxf(shuffled, (walk.steer(Vector2.ZERO, 4.0, 1.0 / 60.0).move as Vector2).length())
	check(shuffled > 0.3, "very drunk: shuffling about even standing still (%.2f)" % shuffled)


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
	check(lean > deg_to_rad(3.0) and lean < deg_to_rad(16.0),
			"a dizzy body sways from the hips (up to %.1f deg)" % rad_to_deg(lean))
	check(animator.get_bone_position("foot.L").distance_to(foot) < 0.02, "feet stay planted")
	var hanging := animator.get_bone_direction("upperarm.L").angle_to(Vector3.DOWN)
	animator.set_sway(3.0)
	for i in 200:
		animator.update_locomotion(0.0, true, 0.05)
	var balancing := animator.get_bone_direction("upperarm.L").angle_to(Vector3.DOWN)
	check(balancing > hanging + deg_to_rad(25.0), "very drunk: arms out for balance (%.0f deg from hanging)" % rad_to_deg(balancing))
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

	# Effects: very drunk.
	tox.alcohol = tox.alcohol_full + tox.alcohol_per_level * 3.0
	var roll := 0.0
	var yaw_before := player.get_look().x
	for i in 40:
		await get_tree().process_frame
		roll = maxf(roll, absf(camera.global_rotation.z))
	check(roll > deg_to_rad(0.5), "drunk: the view sways (roll up to %.1f deg)" % rad_to_deg(roll))
	check(not is_equal_approx(player.get_look().x, yaw_before), "the heading wanders off on its own (%.3f -> %.3f)" % [yaw_before, player.get_look().x])
	var start := player.global_position
	var start_yaw := player.get_look().x
	Input.action_press(&"move_forward")
	await seconds(3.0)
	Input.action_release(&"move_forward")
	var travelled := player.global_position - start
	var ahead := Vector3(-sin(start_yaw), 0.0, -cos(start_yaw))
	var sideways := Vector2(travelled.x, travelled.z) - Vector2(ahead.x, ahead.z) * travelled.dot(ahead)
	check(travelled.length() > 2.0 and sideways.length() > 0.4,
			"walking ahead drunk: ends up %.1f m off the line after %.1f m" % [sideways.length(), travelled.length()])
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
