class_name Main
extends Node
## Application root. Owns the low-resolution 3D view and the UI layer, and
## moves between the main menu and the world in response to the menu and to
## the Network autoload.
##
## Input ownership: menus (main menu, Esc pause menu), the chat and the map
## are UI and get the keyboard and mouse; while none is open the local
## player's PlayerInput has them. Main switches that input off while the pause
## menu, the chat (open_chat key, Enter) or the map (toggle_map key, M; closed
## by M or Esc) is open, and points the HUD at the local player when the World
## reports one.
##
## Scene layout:
##   Main
##   ├── RetroScreen (SubViewportContainer, upscales with nearest filtering)
##   │   └── GameViewport (SubViewport) <- world scene lives here
##   └── UI (CanvasLayer)               <- HUD and menus live here (full resolution)
##
## Dedicated server: with --server (or in a dedicated-server export) Main
## shows no menu or HUD and draws nothing; it hosts through a DedicatedServer
## node and loads the world at the same node path as on every client (RPCs and
## synchronizers address nodes by path). See docs/DEDICATED_SERVER.md.
##
## Command line (after "--"), for testing several instances quickly:
##   --server               run as a dedicated server (options: DedicatedServer.OPTIONS)
##   --host                 host immediately
##   --join=ADDRESS         join ADDRESS immediately
##   --port=PORT            port for --host / --join (default 7777)
##   --name=NAME            player name (default "Player")
##   --quit-after-seconds=N quit normally (like closing the window) after N s
## Saving (docs/PERSISTENCE.md):
##   --data-dir=DIR         where a host keeps its save (default user://; on a
##                          dedicated server this is its data-dir option)
##   --identity-file=PATH   this machine's identity (default user://identity.cfg)
##   --no-persistence       save nothing and read no identity
## A Main that is not the scene the game started with (a test or probe scene
## put it there) saves nothing unless --data-dir or --identity-file says where,
## and then uses only what was named: a host with no --data-dir saves nothing,
## a player with no --identity-file doesn't identify. Tests never touch the
## player's own save or identity.
## Network tuning, for benchmarks (every machine in a session must use the
## same --physics-hz; the others only matter where noted):
##   --physics-hz=N         physics ticks per second (default 60)
##   --snapshot-hz=N        server: movement snapshots per second (default 20)
##   --interp-delay=S       clients: how far in the past others are drawn (default 0.1)

const MAIN_MENU_SCENE: PackedScene = preload("res://game/ui/main_menu.tscn")
const WORLD_SCENE: PackedScene = preload("res://game/world/world.tscn")
const HUD_SCENE: PackedScene = preload("res://game/ui/hud.tscn")
const PAUSE_MENU_SCENE: PackedScene = preload("res://game/ui/pause_menu.tscn")
const CHAT_BOX_SCENE: PackedScene = preload("res://game/chat/chat_box.tscn")
const MAP_VIEW_SCENE: PackedScene = preload("res://game/ui/map_view.tscn")
## Said by the HUD when M is pressed where there is no map.
const NO_MAP_TEXT := "No map for this place."

## How the game looks on screen (resolution, colour depth, dither, vertex
## wobble). Applied on start; call apply_render_profile() after changing it.
@export var render_profile: RenderProfile = preload("res://game/core/render_profile.tres")

## The world scene _load_world instances. Tests may point it at another
## level (tests/mapgen/mapgen_world.tscn) before hosting; the game never does.
var world_scene: PackedScene = WORLD_SCENE

var _menu: MainMenu
var _world: World
var _hud: Hud
var _pause_menu: PauseMenu
var _chat_box: ChatBox
var _map_view: MapView
## Microphone and other players' voices (null without a world, and always on
## a dedicated server, which never records or plays sound).
var _voice: VoiceClient
var _server: DedicatedServer
## Persistence settings for every World this Main loads (persistence_settings).
var _persistence := {}

@onready var _retro_screen: SubViewportContainer = %RetroScreen
@onready var _game_viewport: SubViewport = %GameViewport
@onready var _ui: CanvasLayer = %UI


func _ready() -> void:
	# Closing the window goes through quit() so the session ends cleanly.
	get_tree().auto_accept_quit = false
	var options := parse_options(OS.get_cmdline_user_args())
	_apply_tuning(options)
	_persistence = persistence_settings(options, get_tree().current_scene != self)
	if options.has("quit-after-seconds"):
		get_tree().create_timer(float(options["quit-after-seconds"])).timeout.connect(quit)
	if DedicatedServer.is_requested(options):
		_start_dedicated_server(options)
		return
	_retro_screen.resized.connect(_update_render_scale)
	apply_render_profile()
	Network.session_started.connect(_on_session_started)
	Network.connection_failed.connect(_on_connection_failed)
	Network.session_ended.connect(_on_session_ended)
	show_main_menu()
	_apply_command_line(options)


## Command-line arguments ("--name=value" or "--flag") as a Dictionary.
static func parse_options(args: PackedStringArray) -> Dictionary:
	var options := {}
	for arg in args:
		var parts := arg.trim_prefix("--").split("=", true, 1)
		options[parts[0]] = parts[1] if parts.size() > 1 else ""
	return options


## What the World's PersistenceService gets (see the header):
## {enabled, data_dir, identity_path, autosave_interval}. [param embedded]: Main
## is not the scene the game started with. On a dedicated server,
## [param server_config] (DedicatedServer.config_from) gives the folder and the
## autosave interval, and [param environment] (DedicatedServer.read_environment)
## counts as asking too.
static func persistence_settings(options: Dictionary, embedded: bool, server_config := {},
		environment := {}) -> Dictionary:
	var settings := {
		"enabled": true,
		"data_dir": PersistenceService.default_data_dir,
		"identity_path": PersistenceService.default_identity_path,
		"autosave_interval": PersistenceService.DEFAULT_AUTOSAVE_INTERVAL,
	}
	if options.has("data-dir"):
		settings.data_dir = str(options["data-dir"]).strip_edges()
	if options.has("identity-file"):
		settings.identity_path = str(options["identity-file"]).strip_edges()
	if not server_config.is_empty():
		settings.data_dir = server_config["data-dir"]
		settings.autosave_interval = server_config["autosave-interval"]
	var data_dir_named := options.has("data-dir") \
			or (not server_config.is_empty() and environment.has("OLDDAYS_DATA_DIR"))
	var asked := data_dir_named or options.has("identity-file")
	if options.has("no-persistence") or (embedded and not asked):
		settings.enabled = false
		return settings
	if embedded:
		# Only what the command line named: the default of the other one is
		# the player's own file. "" = that part stays off (PersistenceService).
		if not data_dir_named:
			settings.data_dir = ""
		if not options.has("identity-file"):
			settings.identity_path = ""
		return settings
	if String(settings.data_dir).is_empty() or String(settings.identity_path).is_empty():
		push_warning("--data-dir and --identity-file need a path; nothing is saved.")
		settings.enabled = false
	return settings


## Applies the network tuning options (see the header).
static func _apply_tuning(options: Dictionary) -> void:
	if options.has("physics-hz"):
		Engine.physics_ticks_per_second = clampi(int(options["physics-hz"]), 10, 240)
	if options.has("snapshot-hz"):
		MovementReplicator.snapshot_hz = clampf(float(options["snapshot-hz"]), 1.0, 120.0)
	if options.has("compression"):
		var modes := {"none": ENetConnection.COMPRESS_NONE, "range": ENetConnection.COMPRESS_RANGE_CODER,
				"fastlz": ENetConnection.COMPRESS_FASTLZ, "zlib": ENetConnection.COMPRESS_ZLIB,
				"zstd": ENetConnection.COMPRESS_ZSTD}
		Network.compression = modes.get(options["compression"], ENetConnection.COMPRESS_NONE)
	if options.has("interp-delay"):
		PlayerSync.interpolation_delay = clampf(float(options["interp-delay"]), 0.0, 1.0)


## True when running as a dedicated server.
func is_dedicated_server() -> bool:
	return _server != null

func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		quit()


## Leaves any session, lets the goodbye reach the other players, then exits.
func quit() -> void:
	if _server != null:
		print("[Server] shutting down")
	_save_hosted_world()
	Network.leave()
	if Network.is_closing():
		await Network.transport_closed
	get_tree().quit()


func _unhandled_input(event: InputEvent) -> void:
	if _server != null or Network.state == NetworkSession.State.OFFLINE:
		return
	if event.is_action_pressed(&"toggle_map"):
		toggle_map()
		return
	if event.is_action_pressed(&"open_chat"):
		_open_chat()
		return
	if not event.is_action_pressed(&"ui_cancel"):
		return
	get_viewport().set_input_as_handled()
	if _map_view != null:
		close_map()  # Esc closes the map, without opening the pause menu
	elif _menu != null:
		leave_session()  # still connecting: Esc gives up
	elif _pause_menu != null:
		close_pause_menu()
	else:
		open_pause_menu()


## Opens the Esc menu over the world; the player's input is off meanwhile.
func open_pause_menu() -> void:
	if _pause_menu != null or _world == null:
		return
	# The menu needs the keyboard, which the chat's field would keep.
	if _chat_box != null and _chat_box.is_open():
		_chat_box.close()
	_free_map_view()
	_pause_menu = PAUSE_MENU_SCENE.instantiate() as PauseMenu
	_pause_menu.resume_requested.connect(close_pause_menu)
	_pause_menu.leave_requested.connect(leave_session)
	_pause_menu.quit_requested.connect(quit)
	_ui.add_child(_pause_menu)
	_pause_menu.set_leave_text("Close session" if Network.is_host() else "Leave")
	_pause_menu.set_voice(_voice)
	_set_player_input(false)


## Closes the Esc menu and gives the mouse back to the player.
func close_pause_menu() -> void:
	if _free_pause_menu():
		_set_player_input(not is_chat_open())


func is_pause_menu_open() -> bool:
	return _pause_menu != null


## The chat on screen (null on a dedicated server or without a world).
func get_chat_box() -> ChatBox:
	return _chat_box


func is_chat_open() -> bool:
	return _chat_box != null and _chat_box.is_open()


## Opens the map over the world (M), or closes it. Where there is no map
## ([method World.get_map_info] is null: the street) the HUD says so.
func toggle_map() -> void:
	if _map_view != null:
		close_map()
	else:
		open_map()


## Opens the map (in play only: not behind a menu or while typing); the
## player's input is off meanwhile, like under the pause menu.
func open_map() -> void:
	if _map_view != null or _world == null or _menu != null or _pause_menu != null or is_chat_open():
		return
	get_viewport().set_input_as_handled()
	var info := _world.get_map_info()
	if info == null:
		if _hud != null:
			_hud.flash(NO_MAP_TEXT)
		return
	_map_view = MAP_VIEW_SCENE.instantiate() as MapView
	_ui.add_child(_map_view)
	_map_view.setup(info, _world)
	_set_player_input(false)


## Closes the map and gives the mouse back to the player.
func close_map() -> void:
	if _free_map_view():
		get_viewport().set_input_as_handled()
		_set_player_input(_pause_menu == null and not is_chat_open())


func is_map_open() -> bool:
	return _map_view != null


## The open map (null when closed).
func get_map_view() -> MapView:
	return _map_view


## Opens the chat field over the world (in play only: not behind a menu).
func _open_chat() -> void:
	if _chat_box == null or _menu != null or _pause_menu != null or _map_view != null or _chat_box.is_open():
		return
	get_viewport().set_input_as_handled()
	_chat_box.open()


## Leaves (or, as host, closes) the session and returns to the menu.
func leave_session() -> void:
	_save_hosted_world()
	Network.leave()
	show_main_menu()


## Unloads the world (if any) and shows the main menu.
func show_main_menu(message := "", is_error := false) -> void:
	_unload_world()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if _menu == null:
		_menu = MAIN_MENU_SCENE.instantiate() as MainMenu
		_menu.host_requested.connect(_on_host_requested)
		_menu.join_requested.connect(_on_join_requested)
		_menu.quit_requested.connect(_on_quit_requested)
		_ui.add_child(_menu)
	_menu.set_busy(false)
	if not message.is_empty():
		_menu.show_message(message, is_error)


## Host: saves everyone before the session closes. Network.leave() on a host
## tells nobody's player_left, so the players still in the game would
## otherwise be saved only as of the last autosave.
func _save_hosted_world() -> void:
	if _world != null and Network.is_host():
		_world.get_persistence().save_all()


func is_world_loaded() -> bool:
	return _world != null


func get_world() -> World:
	return _world


func _host(player_name: String, port: int) -> void:
	var error := Network.host(port, player_name)
	if error != OK:
		show_main_menu("Could not host on port %d (%s). Is another game using it?"
				% [port, error_string(error)], true)
		return
	_load_world()
	_hide_menu()
	_hud.set_session_info(host_info_text(port, NetworkSession.get_lan_addresses()))


## What the host is told about where friends can connect.
static func host_info_text(port: int, lan_addresses: Array[String]) -> String:
	if lan_addresses.is_empty():
		return "Hosting on port %d (no local network found)" % port
	var where := " or ".join(lan_addresses)
	if port != MainMenu.DEFAULT_PORT:
		where = " or ".join(lan_addresses.map(func(a: String) -> String: return "%s:%d" % [a, port]))
	return "Hosting. Friends on your network join: %s" % where


func _join(player_name: String, address: String, port: int) -> void:
	# The world must exist before connecting: the host starts replicating
	# players as soon as we connect, and they need the spawner to land in.
	_load_world()
	if _menu != null:
		_menu.set_busy(true)
		_menu.show_message("Connecting to %s:%d..." % [address, port])
	var error := Network.join(address, port, player_name)
	if error != OK:
		show_main_menu("Could not connect (%s)." % error_string(error), true)


func _load_world() -> void:
	_unload_world()
	if _server == null:
		# HUD first: the host's own player is created as soon as the world loads,
		# and looks the HUD up. Under the menu, so the "Connecting..." menu covers it.
		_hud = HUD_SCENE.instantiate() as Hud
		_ui.add_child(_hud)
		_ui.move_child(_hud, 0)
		_chat_box = CHAT_BOX_SCENE.instantiate() as ChatBox
		_chat_box.opened.connect(_set_player_input.bind(false))
		_chat_box.closed.connect(_on_chat_closed)
		_ui.add_child(_chat_box)
		_ui.move_child(_chat_box, 1)
	_world = world_scene.instantiate() as World
	# Before adding it: a host's save is opened as the world enters the tree.
	_world.get_persistence().configure(_persistence)
	# Before adding it: the host's own player appears while the world enters the tree.
	_world.local_player_changed.connect(_on_local_player_changed)
	_game_viewport.add_child(_world)
	if _server == null:
		_chat_box.bind_chat(_world.get_chat())
		_start_voice()
		_retro_screen.visible = true
		_game_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS


## Hosts as a dedicated server, or exits with an error code (so a supervisor
## such as Docker restarts it or shows the failure).
func _start_dedicated_server(options: Dictionary) -> void:
	_retro_screen.visible = false
	_game_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var config := DedicatedServer.config_from(options, DedicatedServer.read_environment())
	if config.has("error"):
		printerr("[Server] bad configuration: %s" % config.error)
		get_tree().quit(2)
		return
	_persistence = persistence_settings(options, get_tree().current_scene != self, config,
			DedicatedServer.read_environment())
	_server = DedicatedServer.new()
	_server.name = "DedicatedServer"
	add_child(_server)
	_server.stop_requested.connect(quit.unbind(1))
	var error := _server.start(config)
	if error != OK:
		printerr("[Server] could not start: %s" % error_string(error))
		get_tree().quit(1)
		return
	_load_world()


## Clients and the listen host: voice chat for this world. A child of the
## World, so it goes when the world does.
func _start_voice() -> void:
	_voice = VoiceClient.new()
	_voice.name = "VoiceClient"
	_world.add_child(_voice)
	_voice.setup(_world.get_voice())
	_hud.bind_voice(_voice)


## Voice chat of the loaded world (null if none). For tests and diagnostics.
func get_voice_client() -> VoiceClient:
	return _voice


func _unload_world() -> void:
	_free_pause_menu()
	_free_map_view()
	_voice = null
	if _world != null:
		_world.queue_free()
		_world = null
	if _hud != null:
		_ui.remove_child(_hud)
		_hud.queue_free()
		_hud = null
	if _chat_box != null:
		_ui.remove_child(_chat_box)
		_chat_box.queue_free()
		_chat_box = null
	_retro_screen.visible = false
	_game_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED


func _free_pause_menu() -> bool:
	if _pause_menu == null:
		return false
	_ui.remove_child(_pause_menu)
	_pause_menu.queue_free()
	_pause_menu = null
	return true


func _free_map_view() -> bool:
	if _map_view == null:
		return false
	_ui.remove_child(_map_view)
	_map_view.queue_free()
	_map_view = null
	return true


func _set_player_input(enabled: bool) -> void:
	var player := _world.get_local_player() if _world != null else null
	if player != null:
		player.get_input().enabled = enabled


func _on_local_player_changed(player: Player) -> void:
	if _hud != null:
		_hud.bind_player(player)
	if player != null and (_pause_menu != null or is_chat_open() or _map_view != null):
		player.get_input().enabled = false


func _on_chat_closed() -> void:
	if _pause_menu == null and _map_view == null:
		_set_player_input(true)


func _hide_menu() -> void:
	if _menu != null:
		_menu.queue_free()
		_menu = null


## Applies [member render_profile] to the screen pass and the retro shaders.
func apply_render_profile() -> void:
	var screen := _retro_screen.material as ShaderMaterial
	screen.set_shader_parameter(&"color_levels", render_profile.color_levels)
	screen.set_shader_parameter(&"dither_strength", render_profile.dither_strength)
	RenderingServer.global_shader_parameter_set(&"retro_vertex_snap", render_profile.vertex_snap)
	_update_render_scale()


func _update_render_scale() -> void:
	var height := _retro_screen.size.y
	if height > 0.0:
		_retro_screen.stretch_shrink = render_profile.shrink_for(height)


func _apply_command_line(options: Dictionary) -> void:
	var player_name := NetworkSession.sanitize_player_name(options.get("name", "Player"))
	var port := MainMenu.parse_port(options.get("port", str(MainMenu.DEFAULT_PORT)))
	if port < 0:
		push_error("Invalid --port; using %d." % MainMenu.DEFAULT_PORT)
		port = MainMenu.DEFAULT_PORT
	if options.has("host"):
		_host(player_name, port)
	elif options.has("join"):
		_join(player_name, options["join"], port)


func _on_host_requested(player_name: String, port: int) -> void:
	_host(player_name, port)


func _on_join_requested(player_name: String, address: String, port: int) -> void:
	_join(player_name, address, port)


func _on_session_started() -> void:
	_hide_menu()


func _on_connection_failed(reason: String) -> void:
	show_main_menu(reason, true)


func _on_session_ended(reason: String) -> void:
	show_main_menu(reason, true)


func _on_quit_requested() -> void:
	quit()
