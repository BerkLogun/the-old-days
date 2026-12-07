extends LocalTest
## PlayerAnimator: movement states and two-bone arm poses.


func module_name() -> String:
	return "animator"


func run() -> void:
	print("Player animation states")
	var player := (load(PLAYER_SCENE) as PackedScene).instantiate() as Player
	add_child(player)
	var animator := player.get_node("VisualRoot") as PlayerAnimator
	var changes: Array[int] = []
	animator.state_changed.connect(func(s: PlayerAnimator.State) -> void: changes.append(s))
	var leg := player.get_node("VisualRoot/LeftLeg") as Node3D

	animator.update_locomotion(0.0, true, 0.016)
	check(animator.state == PlayerAnimator.State.IDLE, "standing still is IDLE")
	var swing := 0.0
	for i in 30:
		animator.update_locomotion(3.5, true, 0.016)
		swing = maxf(swing, absf(leg.rotation.x))
	check(animator.state == PlayerAnimator.State.WALK, "3.5 m/s is WALK")
	check(swing > deg_to_rad(5.0), "legs swing while walking (%.0f deg)" % rad_to_deg(swing))
	animator.update_locomotion(6.0, true, 0.016)
	check(animator.state == PlayerAnimator.State.RUN, "6 m/s is RUN")
	animator.update_locomotion(6.0, false, 0.016)
	check(animator.state == PlayerAnimator.State.AIR, "off the ground is AIR")
	check(changes == [PlayerAnimator.State.WALK, PlayerAnimator.State.RUN, PlayerAnimator.State.AIR],
			"state_changed fires once per change")
	# Arm poses: the two-bone solve puts the right hand where each pose wants it.
	var hand := player.get_node("VisualRoot/RightArm/Elbow/Hand") as Node3D
	var mouth := player.get_node("VisualRoot/Head/Mouth") as Node3D
	var shoulder := player.get_node("VisualRoot/RightArm") as Node3D
	animator.set_upper_body(PlayerAnimator.UpperBody.HOLD)
	for i in 60:
		animator.update_locomotion(0.0, true, 0.016)
	var held := player.to_local(hand.global_position)
	check(held.z < -0.2 and held.y > 0.85 and held.y < 1.2, "HOLD: hand in front at waist height (%s)" % held)
	var expected := shoulder.position + PlayerAnimator.RIGHT_HAND_TARGETS[PlayerAnimator.UpperBody.HOLD] as Vector3
	check(held.distance_to(expected) < 0.02, "HOLD: arm reaches its target (off by %.3f m)" % held.distance_to(expected))
	animator.set_upper_body(PlayerAnimator.UpperBody.TO_MOUTH)
	for i in 60:
		animator.update_locomotion(0.0, true, 0.016)
	var to_mouth := hand.global_position.distance_to(mouth.global_position)
	check(to_mouth < 0.2, "TO_MOUTH: hand at the mouth (%.2f m away)" % to_mouth)
	var upper := (player.get_node("VisualRoot/RightArm/Elbow") as Node3D).global_position.distance_to(shoulder.global_position)
	check(is_equal_approx(snappedf(upper, 0.001), PlayerAnimator.UPPER_ARM), "arm keeps its length")
	animator.set_upper_body(PlayerAnimator.UpperBody.FREE)
	animator.set_look_pitch(0.8)
	check((player.get_node("VisualRoot/Head") as Node3D).rotation.x > 0.3, "head tilts up with look pitch")
	player.queue_free()
	await get_tree().process_frame
