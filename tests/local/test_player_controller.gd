extends LocalTest
## The local player controller: camera, gravity, walking, sprint, strafe,
## jump, and collision with the level (walls, curbs, ramp).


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

	await end_session(main)
