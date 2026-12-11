## Single-process tests, one module per file in tests/local/ (see LocalTest).
## Multi-instance networking is covered by the tests/run_*_test.sh scripts.
## Run headless from the project root:
##   godot --headless --path . res://tests/test_local.tscn
##   godot --headless --path . res://tests/test_local.tscn -- --only=items
## (It's a scene rather than a --script main loop so autoloads are loaded.)
## Exits with code 0 when every check passes, 1 otherwise.
extends Node

## Run in this order; modules that host a session free the port at the end.
const MODULES: Array[String] = [
	"res://tests/local/test_menu.gd",
	"res://tests/local/test_server_list.gd",
	"res://tests/local/test_server.gd",
	"res://tests/local/test_handshake.gd",
	"res://tests/local/test_player_sync.gd",
	"res://tests/local/test_animator.gd",
	"res://tests/local/test_player_controller.gd",
	"res://tests/local/test_items.gd",
	"res://tests/local/test_interaction.gd",
	"res://tests/local/test_refill.gd",
	"res://tests/local/test_intoxication.gd",
	"res://tests/local/test_chat.gd",
	"res://tests/local/test_chat_ui.gd",
	"res://tests/local/test_map_view.gd",
	"res://tests/local/test_voice.gd",
	"res://tests/local/test_voice_client.gd",
	"res://tests/local/test_voice_ui.gd",
	"res://tests/local/test_rendering.gd",
	"res://tests/local/test_assets.gd",
	"res://tests/local/test_persistence_store.gd",
	"res://tests/local/test_persistence.gd",
]
## A script error inside an awaited module stops it without returning, which
## would hang a headless run; give up after this long.
const TIMEOUT_SEC := 180.0
const TEST_SETTINGS := "user://test_settings.cfg"
## The menu's server list cache in tests; and they fetch no list at all.
const TEST_SERVERS_CACHE := "user://test_servers_cache.json"
## Where saves and identities go when a test turns persistence on without
## saying where (Main already saves nothing when a test scene embeds it).
const TEST_DATA_DIR := "user://test_data"
## The player's own files, which no test may write: checked before and after.
const PLAYER_FILES: Array[String] = ["user://save.json", "user://save.json.bak", "user://identity.cfg"]


## Counts script errors (a failed call stops a module part-way without failing
## a check). Engine errors are not counted: some tests provoke them on purpose.
class ScriptErrorCounter extends Logger:
	var count := 0

	func _log_error(_function: String, _file: String, _line: int, _code: String, _rationale: String,
			_editor_notify: bool, error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == ERROR_TYPE_SCRIPT:
			count += 1


func _ready() -> void:
	# Never read or overwrite the player's own settings file.
	Settings.path = TEST_SETTINGS
	Settings.reset()
	MainMenu.list_url = ""
	MainMenu.cache_path = TEST_SERVERS_CACHE
	# Nor the player's own save and identity.
	PersistenceService.default_data_dir = TEST_DATA_DIR
	PersistenceService.default_identity_path = TEST_DATA_DIR.path_join("identity.cfg")
	var player_files := _fingerprint(PLAYER_FILES)
	var errors := ScriptErrorCounter.new()
	OS.add_logger(errors)
	get_tree().create_timer(TIMEOUT_SEC).timeout.connect(func() -> void:
		print("\nFAIL (timed out after %d s: a module stopped, probably a script error)" % TIMEOUT_SEC)
		get_tree().quit(1))
	var only := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--only="):
			only = arg.trim_prefix("--only=")

	var failures := 0
	var ran := 0
	for path in MODULES:
		var module := (load(path) as GDScript).new() as LocalTest
		if not only.is_empty() and module.module_name() != only:
			module.free()
			continue
		add_child(module)
		var errors_before := errors.count
		await module.run()
		ran += 1
		failures += module.failures
		if errors.count > errors_before:
			print("  [FAIL] %d script error(s) in this module" % (errors.count - errors_before))
			failures += errors.count - errors_before
		module.queue_free()
		await get_tree().process_frame

	if ran == 0:
		print("No module named \"%s\"." % only)
		failures += 1
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SETTINGS))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SERVERS_CACHE))
	_remove_tree(ProjectSettings.globalize_path(TEST_DATA_DIR))
	if _fingerprint(PLAYER_FILES) != player_files:
		print("  [FAIL] a test changed the player's own save or identity (%s)" % ", ".join(PLAYER_FILES))
		failures += 1
	print("\n%s (%d module(s), %d failure(s))" % ["PASS" if failures == 0 else "FAIL", ran, failures])
	get_tree().quit(0 if failures == 0 else 1)


func _remove_tree(dir: String) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for sub in DirAccess.get_directories_at(dir):
		_remove_tree(dir.path_join(sub))
	for file in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(file))
	DirAccess.remove_absolute(dir)


## Each file's MD5, or "" if it doesn't exist.
func _fingerprint(paths: Array[String]) -> Array[String]:
	var sums: Array[String] = []
	for path in paths:
		sums.append(FileAccess.get_md5(path) if FileAccess.file_exists(path) else "")
	return sums
