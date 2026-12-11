## Walk a generated map yourself: hosts a local game (embedded Main, saves
## nothing) in tests/mapgen/mapgen_world.tscn with the normal controls.
##   godot --path . res://tests/mapgen/map_play.tscn -- --map=buca_prototype
## Esc menu > Leave quits. Uses its own settings file, never the player's.
extends Node

const MAIN_SCENE := "res://game/core/main.tscn"
const WORLD_SCENE := "res://tests/mapgen/mapgen_world.tscn"
const Loader := preload("res://tests/mapgen/generated_map_loader.gd")
const PORT := 7802


func _ready() -> void:
	Settings.path = "user://mapgen_play_settings.cfg"
	MainMenu.list_url = ""
	MainMenu.cache_path = "user://mapgen_play_servers_cache.json"
	var options := Main.parse_options(OS.get_cmdline_user_args())
	Loader.map_override = String(options.get("map", Loader.DEFAULT_MAP))
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	main.world_scene = load(WORLD_SCENE) as PackedScene
	add_child(main)
	await get_tree().process_frame
	main._host(String(options.get("name", "Berk")), PORT)
