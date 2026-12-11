## Visual check of how drink and smoke feel (Intoxication): hosts a game and
## saves screenshots of the same view sober, drunk, wasted (twice each, as it
## sways), in a head rush and chain-smoked. Needs a window (not --headless); keep it on top:
##   godot --always-on-top --path . res://tests/drunk_shots.tscn -- --out=/some/folder
extends Node

const MAIN_SCENE := "res://game/core/main.tscn"
const PORT := 7799
const EYE := Vector3(-27.0, 0.02, 1.5)
const YAW := -PI * 0.5

var _out := "user://drunk_shots"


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
	player.teleport(Transform3D(Basis(Vector3.UP, YAW), EYE))
	player.set_look(YAW, 0.06)
	var tox := player.get_intoxication()
	await _shot("sober", 0.6)
	tox.alcohol = tox.alcohol_full
	await _shot("drunk_a", 1.0)
	await _shot("drunk_b", 1.7)
	tox.alcohol = tox.alcohol_full + tox.alcohol_per_level * 4.0
	await _shot("wasted_a", 1.5)
	await _shot("wasted_b", 2.3)
	tox.sober_up()
	tox.nicotine = tox.nicotine_full
	await _shot("head_rush", 0.3)
	tox.nicotine = tox.nicotine_full + tox.nicotine_per_level * 3.0
	await _shot("chimney", 0.4)
	print("[Drunk] saved to ", ProjectSettings.globalize_path(_out))
	main.quit()


func _shot(shot_name: String, wait: float) -> void:
	await get_tree().create_timer(wait).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(_out.path_join(shot_name + ".png"))
