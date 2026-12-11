extends Node
## Visual check of the main menu with a server list of two. Needs a window
## (not --headless); touches neither the player's settings nor the network:
##   godot --always-on-top --path . res://tests/menu_shots.tscn -- --out=/some/folder

var _out := "user://menu_shots"


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--out="):
			_out = arg.trim_prefix("--out=")
	DirAccess.make_dir_recursive_absolute(_out)
	MainMenu.list_url = ""
	MainMenu.cache_path = ""
	Settings.path = "user://menu_shots_settings.cfg"
	Settings.reset()
	var menu := (load("res://game/ui/main_menu.tscn") as PackedScene).instantiate() as MainMenu
	add_child(menu)
	await get_tree().process_frame
	var servers: Array[Dictionary] = [{"name": "The Old Days", "address": "92.5.57.199", "port": 7777},
		{"name": "Mahalle (test)", "address": "10.0.0.2", "port": 7800}]
	menu.show_servers(servers)
	(menu.get_node("%NameEdit") as LineEdit).text = "berk"
	await get_tree().create_timer(0.5).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(_out.path_join("menu.png"))
	print("[Menu] saved to ", ProjectSettings.globalize_path(_out))
	get_tree().quit()
