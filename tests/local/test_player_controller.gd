extends LocalTest
## The local player controller: camera, gravity, walking, sprint, strafe,
## jump, collision with the level (walls, curbs, ramp), and PlayerInput.


func module_name() -> String:
	return "controller"


func run() -> void:
	print("Player controller")
	var main := await start_hosting()

	var players := main.get_world().get_node("Players")
	check(players.get_child_count() == 1, "exactly one player spawned")
	var player := players.get_child(0) as Player
	check(player.is_local() and player.name == "1", "host's player is local and named after peer 1")
	check(player.get_viewport().get_camera_3d() != null and
			player.get_viewport().get_camera_3d().get_parent().get_parent() == player,
			"player camera is the active camera")
	check(not (player.get_node("VisualRoot") as Node3D).visible, "local body hidden in first person")

	# Gravity: dropped from 3 m, lands on the ground.
	player.teleport(Transform3D(Basis(), Vector3(0, 3, 14)))
	await physics_steps(5)
	check(player.global_position.y < 3.0, "gravity pulls the player down")
	await physics_steps(90)
	check(player.is_on_floor() and absf(player.global_position.y) < 0.05,
			"player lands on the ground (y=%.3f)" % player.global_position.y)

	# Walking (yaw 0 faces -Z).
	await place(player, Vector3(0, 0, 14), 0.0)
	var start := player.global_position
	await hold(&"move_forward", 60)
	var walked := start.distance_to(player.global_position)
	check(walked > 2.5 and player.global_position.z < start.z, "W walks forward (%.2f m in 1 s)" % walked)

	await place(player, Vector3(0, 0, 14), 0.0)
	start = player.global_position
	Input.action_press(&"sprint")
	await hold(&"move_forward", 60)
	Input.action_release(&"sprint")
	var sprinted := start.distance_to(player.global_position)
	check(sprinted > walked * 1.4, "sprint is faster (%.2f m vs %.2f m)" % [sprinted, walked])

	await place(player, Vector3(0, 0, 14), 0.0)
	start = player.global_position
	await hold(&"move_right", 60)
	check(player.global_position.x > start.x + 2.0, "D strafes right")

	# Jumping.
	await place(player, Vector3(0, 0, 14), 0.0)
	Input.action_press(&"jump")
	await physics_steps(2)
	Input.action_release(&"jump")
	await physics_steps(18)
	check(player.global_position.y > 0.6, "Space jumps (y=%.2f after 0.33 s)" % player.global_position.y)
	await physics_steps(60)
	check(player.is_on_floor(), "player lands after jumping")

	# Collision: cannot walk through apartment B (front face at z = -6.5, behind the sidewalk).
	await place(player, Vector3(-3, 0.11, -4), 0.0)
	await hold(&"move_forward", 120)
	check(player.global_position.z > -6.5, "building blocks movement (z=%.2f)" % player.global_position.z)
	check(player.global_position.z < -5.5, "walks up the kerb and along the sidewalk to the building (z=%.2f)"
			% player.global_position.z)

	# Kerb: can walk from the park onto the 0.11 m sidewalk (chamfered edge) and the road.
	await place(player, Vector3(0, 0, 9), 0.0)
	await hold(&"move_forward", 90)
	check(player.global_position.z < 4.5, "walks up the kerb onto the sidewalk and the road (z=%.2f)" % player.global_position.z)

	# Ramp: walk up to the 2 m platform (yaw PI faces +Z).
	await place(player, Vector3(-22, 0, 8), PI)
	await hold(&"move_forward", 240)
	check(player.global_position.y > 1.9, "ramp leads up to the platform (y=%.2f)" % player.global_position.y)

	await _test_input(player)
	await end_session(main)


## PlayerInput: the only reader of the keyboard and mouse for gameplay.
func _test_input(player: Player) -> void:
	var input := player.get_input()
	check(input != null, "local player has a PlayerInput")
	check(PlayerInput.key_label(&"use_item") == "LMB" and PlayerInput.key_label(&"interact") == "E"
			and PlayerInput.key_label(&"drop_item") == "G" and PlayerInput.key_label(&"item_slot_2") == "2",
			"hint labels come from the InputMap (LMB, E, G, 2)")
	check(PlayerInput.slot_of(&"item_slot_3") == 3 and PlayerInput.slot_of(&"interact") == 0, "slot actions map to slots")
	check(player.get_controls().hint_text().contains("[1] Cigarette"), "item hints use those labels")

	# Switched off (as by the pause menu): no walking, no jumping.
	input.enabled = false
	await place(player, Vector3(0, 0, 14), 0.0)
	var start := player.global_position
	Input.action_press(&"jump")
	await hold(&"move_forward", 30)
	Input.action_release(&"jump")
	check(start.distance_to(player.global_position) < 0.01, "disabled input moves nothing")
	input.enabled = true
	await hold(&"move_forward", 30)
	check(start.distance_to(player.global_position) > 1.0, "enabled again, W walks")

	# Looking is set through the Player, clamped like the mouse.
	player.set_look(0.5, 3.0)
	check(is_equal_approx(player.get_look().x, 0.5)
			and is_equal_approx(player.get_look().y, deg_to_rad(player.max_pitch_degrees)), "set_look clamps the pitch")
	player.set_look(0.0, 0.0)
