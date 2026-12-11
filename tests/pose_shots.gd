## Visual check of the character animation: poses a remote player (walk and
## run cycles, jump, holding, hand to mouth) and saves side-on screenshots,
## then drunk (Intoxication sway) from the front.
## Needs a window (not --headless); keep it on top, macOS stops drawing
## covered windows:
##   godot --always-on-top --resolution 480x540 --path . res://tests/pose_shots.tscn -- --out=/some/folder
extends Node

const PLAYER_SCENE := "res://game/player/player.tscn"
const ENVIRONMENT := "res://game/world/afternoon_environment.tres"
## [name, speed m/s, on the ground, upper-body pose, frames]
const POSES := [
	["walk", 3.5, true, PlayerAnimator.UpperBody.FREE, 4],
	["run", 6.0, true, PlayerAnimator.UpperBody.FREE, 4],
	["air", 0.0, false, PlayerAnimator.UpperBody.FREE, 1],
	["hold", 0.0, true, PlayerAnimator.UpperBody.HOLD, 1],
	["mouth", 0.0, true, PlayerAnimator.UpperBody.TO_MOUTH, 1],
]
const STEP := 1.0 / 60.0

var _out := "user://pose_shots"


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--out="):
			_out = arg.trim_prefix("--out=")
	DirAccess.make_dir_recursive_absolute(_out)
	var environment := WorldEnvironment.new()
	environment.environment = load(ENVIRONMENT)
	add_child(environment)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50.0, -30.0, 0.0)
	add_child(sun)
	var camera := Camera3D.new()
	camera.position = Vector3(3.2, 1.0, 0.0)
	camera.rotation_degrees = Vector3(0.0, 90.0, 0.0)
	camera.fov = 40.0
	add_child(camera)
	camera.make_current()
	_run.call_deferred()


func _run() -> void:
	var player := (load(PLAYER_SCENE) as PackedScene).instantiate() as Player
	player.set_owner_peer(2)  # someone else's player: the body is shown
	add_child(player)
	player.set_process(false)  # driven from here instead of by network updates
	var animator := player.get_node("VisualRoot") as PlayerAnimator
	for pose: Array in POSES:
		animator.set_upper_body(pose[3])
		for frame in pose[4]:
			# Settle into the pose first, then step through the cycle.
			for i in (40 if frame == 0 else 9 if pose[0] == "walk" else 6):
				animator.update_locomotion(pose[1], pose[2], STEP)
			await RenderingServer.frame_post_draw
			get_viewport().get_texture().get_image().save_png(_out.path_join("%s_%d.png" % [pose[0], frame]))
	# Drunk, from the front: [name, dizziness, speed, frames].
	var camera := get_viewport().get_camera_3d()
	camera.position = Vector3(0.0, 1.0, -3.6)
	camera.rotation_degrees = Vector3(0.0, 180.0, 0.0)
	animator.set_upper_body(PlayerAnimator.UpperBody.FREE)
	for drunk: Array in [["drunk", 1.2, 0.0, 2], ["wasted", 4.0, 0.0, 3], ["wasted_walk", 4.0, 2.5, 2]]:
		animator.set_sway(drunk[1])
		for frame in drunk[3]:
			for i in (200 if frame == 0 else 40):
				animator.update_locomotion(drunk[2], true, STEP)
			await RenderingServer.frame_post_draw
			get_viewport().get_texture().get_image().save_png(_out.path_join("%s_%d.png" % [drunk[0], frame]))
	print("[Poses] saved to ", ProjectSettings.globalize_path(_out))
	get_tree().quit()
