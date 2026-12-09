extends Node
## Visual check of the chat box: hosts a game, adds a few lines of each kind
## and saves a screenshot with the chat closed and one with it open. Needs a
## window (not --headless):
##   godot --always-on-top --path . res://tests/chat_shots.tscn -- --out=/some/folder

const MAIN_SCENE := "res://game/core/main.tscn"
const PORT := 7829

var _out := "user://chat_shots"


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--out="):
			_out = arg.trim_prefix("--out=")
	DirAccess.make_dir_recursive_absolute(_out)
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(main)
	await get_tree().process_frame
	main._host("Ayla", PORT)
	await get_tree().process_frame
	var chat := main.get_world().get_chat()
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as Hud
	chat.announce("Alice joined.")
	chat.submit("hello, anyone at the kiosk?")
	chat.submit("[color=red]not red[/color] and a rather long line that has to wrap onto a second line in the box")
	chat.submit("/help")
	chat.submit("/nope")
	hud.flash("No lighter.")
	await _save("closed")
	main.get_chat_box().open()
	(main.get_chat_box().get_node("%Field") as LineEdit).text = "typing something"
	await _save("open")
	print("[Chat] saved to ", ProjectSettings.globalize_path(_out))
	main.quit()


func _save(shot: String) -> void:
	await get_tree().create_timer(0.5).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(_out.path_join(shot + ".png"))
