## Visual check of the street: hosts a game and saves screenshots of the level
## from a few places, through the game's own low-res retro view. Needs a window
## (not --headless); keep it on top, macOS stops drawing covered windows:
##   godot --always-on-top --path . res://tests/street_shots.tscn -- --out=/some/folder
extends Node

const MAIN_SCENE := "res://game/core/main.tscn"
const PORT := 7798
## [name, eye position on the ground, yaw (0 looks along -Z), pitch]
const VIEWS := [
	["street", Vector3(-27.0, 0.02, 1.5), -PI * 0.5, 0.06],
	["shops", Vector3(-21.0, 0.11, 4.6), 0.0, 0.2],
	["bakkal", Vector3(-26.5, 0.11, -5.1), 0.0, -0.6],
	["entrance", Vector3(-6.2, 0.11, -3.6), 0.25, 0.12],
	["kiosk", Vector3(14.0, 0.0, 5.5), -2.1, 0.0],
	["park", Vector3(-14.0, 0.0, 22.0), -0.8, 0.08],
	["platform", Vector3(-22.0, 2.0, 20.0), 0.3, 0.12],
]

var _out := "user://street_shots"


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--out="):
			_out = arg.trim_prefix("--out=")
	DirAccess.make_dir_recursive_absolute(_out)
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(main)
	await get_tree().process_frame
	main._host("Berk", PORT)
	await get_tree().process_frame
	var player := main.get_world().get_node("Players/1") as Player
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as CanvasItem
	if hud != null:
		hud.hide()
	for view: Array in VIEWS:
		player.teleport(Transform3D(Basis(Vector3.UP, view[2]), view[1]))
		player.set_look(view[2], view[3])
		await get_tree().create_timer(0.6).timeout
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(_out.path_join(view[0] + ".png"))
		print("[Street] %s: %d draw calls, %d objects, %.1f ms a frame" % [view[0],
				Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
				Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME),
				Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0])
	print("[Street] saved to ", ProjectSettings.globalize_path(_out))
	main.quit()
