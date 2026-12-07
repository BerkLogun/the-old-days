extends LocalTest
## PlayerAnimator: movement states, leg and arm bones of the character rig,
## two-bone arm poses.


func module_name() -> String:
	return "animator"


func run() -> void:
	print("Player animation states")
	var player := (load(PLAYER_SCENE) as PackedScene).instantiate() as Player
	add_child(player)
	var animator := player.get_node("VisualRoot") as PlayerAnimator
	var changes: Array[int] = []
	animator.state_changed.connect(func(s: PlayerAnimator.State) -> void: changes.append(s))
	animator.update_locomotion(0.0, true, 0.016)
	check(animator.state == PlayerAnimator.State.IDLE, "standing still is IDLE")
	var swing := 0.0
	var knee := 0.0
	for i in 30:
		animator.update_locomotion(3.5, true, 0.016)
		var thigh := animator.get_bone_direction("thigh.L")
		swing = maxf(swing, thigh.angle_to(Vector3.DOWN))
		knee = maxf(knee, thigh.angle_to(animator.get_bone_direction("shin.L")))
	check(animator.state == PlayerAnimator.State.WALK, "3.5 m/s is WALK")
	check(swing > deg_to_rad(5.0), "legs swing while walking (%.0f deg)" % rad_to_deg(swing))
	check(knee > deg_to_rad(10.0), "knees bend while walking (%.0f deg)" % rad_to_deg(knee))
	animator.update_locomotion(6.0, true, 0.016)
	check(animator.state == PlayerAnimator.State.RUN, "6 m/s is RUN")
	animator.update_locomotion(6.0, false, 0.016)
	check(animator.state == PlayerAnimator.State.AIR, "off the ground is AIR")
	check(changes == [PlayerAnimator.State.WALK, PlayerAnimator.State.RUN, PlayerAnimator.State.AIR],
			"state_changed fires once per change")
	# Arm poses: the two-bone solve puts the right hand marker where each pose wants it.
	var hand := animator.right_hand
	var mouth := animator.mouth
	check(hand != null and animator.left_hand != null and mouth != null, "hand and mouth markers come from the model")
	check(is_equal_approx(snappedf(animator.upper_arm_length, 0.01), 0.3)
			and is_equal_approx(snappedf(animator.forearm_length, 0.01), 0.33),
			"arm lengths measured from the rig (%.3f, %.3f m)" % [animator.upper_arm_length, animator.forearm_length])
	animator.set_upper_body(PlayerAnimator.UpperBody.HOLD)
	for i in 60:
		animator.update_locomotion(0.0, true, 0.016)
	var held := animator.to_local(hand.global_position)
	check(held.z < -0.2 and held.y > 0.85 and held.y < 1.2, "HOLD: hand in front at waist height (%s)" % held)
	var expected: Vector3 = PlayerAnimator.RIGHT_HAND_TARGETS[PlayerAnimator.UpperBody.HOLD]
	check(held.distance_to(expected) < 0.02, "HOLD: arm reaches its target (off by %.3f m)" % held.distance_to(expected))
	animator.set_upper_body(PlayerAnimator.UpperBody.TO_MOUTH)
	for i in 60:
		animator.update_locomotion(0.0, true, 0.016)
	var to_mouth := hand.global_position.distance_to(mouth.global_position)
	check(to_mouth < 0.2, "TO_MOUTH: hand at the mouth (%.2f m away)" % to_mouth)
	var upper := animator.get_bone_position("forearm.R").distance_to(animator.get_bone_position("upperarm.R"))
	check(is_equal_approx(snappedf(upper, 0.001), snappedf(animator.upper_arm_length, 0.001)), "arm keeps its length")
	animator.set_upper_body(PlayerAnimator.UpperBody.FREE)
	animator.set_look_pitch(0.8)
	animator.update_locomotion(0.0, true, 0.016)
	var face := animator.get_bone_direction("head")
	check(face.z > 0.3, "head tilts back to look up (head axis %s)" % face)
	player.queue_free()
	await get_tree().process_frame
