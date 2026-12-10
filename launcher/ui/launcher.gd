extends Control
## The launcher: checks for an update once at startup, installs or updates
## the game when asked, and starts it. This script only joins the parts:
## UpdateManifest/UpdatePolicy/Downloader (what to install), Installer (how),
## LauncherView (what the player sees). Contract: docs/UPDATE_SYSTEM.md.
##
## User arguments (after "--"):
##   --auto        install/update if there is one, then start the game; no
##                 clicks. Exits 1 if the game could not be started.
##   --no-play     with --auto: stop after the update instead of starting.
##   --game:<arg>  pass <arg> to the game.
## Each state change prints a "LAUNCHER <state> ..." line for the tests.

const SIGNATURE_MAX_BYTES := 4096
## Long enough for the player to read "Starting the game".
const QUIT_AFTER_LAUNCH_SEC := 1.5

@onready var _view: LauncherView = $View

var _installer: Installer
var _downloader := Downloader.new()
var _manifest: UpdateManifest
var _online := false
## Why the server's manifest was refused although the server answered (too
## new a format, no build for this platform, bad signature); "" otherwise.
var _service_note := ""
var _prepared := false
var _decision := {}
var _busy := false
## What recovery did at startup (e.g. a rollback); shown once.
var _notes := ""
var _auto := false
var _auto_play := true
var _game_arguments := PackedStringArray()


func _ready() -> void:
	for argument in OS.get_cmdline_user_args():
		if argument == "--auto":
			_auto = true
		elif argument == "--no-play":
			_auto_play = false
		elif argument.begins_with("--game:"):
			_game_arguments.append(argument.trim_prefix("--game:"))
	add_child(_downloader)
	_downloader.progress.connect(_view.set_download_progress)
	_downloader.hashing.connect(func() -> void:
		if _view.current_state() == LauncherView.State.DOWNLOADING:
			_show(LauncherView.State.VERIFYING))
	_view.play_pressed.connect(_play)
	_view.update_pressed.connect(_update)
	_view.retry_pressed.connect(_start)
	_view.rollback_pressed.connect(_roll_back)
	_view.get_launcher_pressed.connect(_open_launcher_page)
	_view.set_launcher_version("Launcher %s  %s" % [LauncherConfig.launcher_version(),
			LauncherConfig.platform_key()])

	_start()


func _exit_tree() -> void:
	if _prepared:
		_installer.release_lock()


## Claims and repairs the install folder, then checks for an update. Also
## what Retry does, so a start that failed early is tried again in full.
func _start() -> void:
	if _busy:
		return
	if _prepared:
		_check()
		return
	if LauncherConfig.platform_key().is_empty():
		_show(LauncherView.State.UNSUPPORTED_PLATFORM, {"message":
				"The Old Days runs on Windows (x86_64) and Apple Silicon Macs."})
		_finish_auto(false)
		return
	_installer = Installer.new(LauncherConfig.install_root(), Installer.default_adapter())
	var error := _installer.prepare()
	if error.is_empty() and not _installer.acquire_lock():
		_show(LauncherView.State.UPDATE_FAILED, {"title": "The launcher is already open",
				"message": "Another launcher window is using the install folder. Use that one, or close it and try again."})
		_finish_auto(false)
		return
	if not error.is_empty():
		_show(LauncherView.State.UPDATE_FAILED, {"title": "Can't use the install folder", "message": error})
		_finish_auto(false)
		return
	_prepared = true
	# Deferred: install() runs on a thread, the view belongs to this one.
	_installer.phase_changed.connect(_on_install_phase, CONNECT_DEFERRED)
	_notes = "\n".join(_installer.recover())
	if OS.is_debug_build():
		_installer.fail_at = OS.get_environment("OLDDAYS_FAIL_AT")
	_check()


# --- Checking -----------------------------------------------------------------

func _check() -> void:
	if _busy:
		return
	_busy = true
	_show(LauncherView.State.CHECKING)
	_view.set_versions(_installer.installed_version(), "")
	await _load_manifest()
	_busy = false
	_decide()
	if not _auto:
		return
	if _installer.is_game_running():
		_finish_auto(false)
	elif _decision.can_update:
		_update()
	elif _decision.can_play:
		_play()
	else:
		_finish_auto(false)


## Sets _manifest from the server, or from the cached copy when the server
## can't be reached or what it sent doesn't verify.
func _load_manifest() -> void:
	var url := LauncherConfig.manifest_url()
	var cache := LauncherConfig.install_root().path_join("cache")
	var allow_http := OS.is_debug_build()
	_manifest = null
	_online = false
	_service_note = ""
	var reason := ""
	var body := await _downloader.fetch(url, LauncherConfig.MAX_MANIFEST_BYTES)
	var signature := {"error": body.error, "body": PackedByteArray()}
	if body.error.is_empty():
		signature = await _downloader.fetch(url + ".sig", SIGNATURE_MAX_BYTES)
	reason = signature.error
	if reason.is_empty():
		var loaded := UpdateManifest.load_verified(body.body, signature.body, LauncherConfig.public_key_pem(),
				LauncherConfig.platform_key(), url, allow_http)
		reason = loaded.error
		_manifest = loaded.manifest
		_online = _manifest != null
		_service_note = reason
	var cached := UpdateManifest.load_verified(
			FileAccess.get_file_as_bytes(cache.path_join("manifest.json")),
			FileAccess.get_file_as_bytes(cache.path_join("manifest.json.sig")), LauncherConfig.public_key_pem(),
			LauncherConfig.platform_key(), url, allow_http)
	if _manifest == null:
		print("LAUNCHER manifest unavailable: ", reason)
		_manifest = cached.manifest
	else:
		# What the server says now is the authority, also when it is an older
		# release than the cached one: that is how a bad release is withdrawn.
		# Installed games are never downgraded either way (UpdatePolicy).
		_write_file(cache.path_join("manifest.json.sig"), signature.body)
		_write_file(cache.path_join("manifest.json"), body.body)


func _write_file(path: String, bytes: PackedByteArray) -> void:
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file == null:
		return  # The cache is an optimisation for offline starts, not required.
	file.store_buffer(bytes)
	file.close()
	DirAccess.remove_absolute(path)
	DirAccess.rename_absolute(path + ".tmp", path)


## Works out what the player may do now and shows it.
func _decide(failure := "", failure_title := "") -> void:
	var installed := _installer.installed_version()
	_decision = UpdatePolicy.decide(installed, LauncherConfig.launcher_version(), _manifest)
	_view.set_versions(installed, _manifest.version if _manifest != null else "")
	if _manifest != null:
		_view.set_release_notes(_manifest.version, _manifest.release_date, _manifest.release_notes)
	var message: String = _decision.message
	if not _notes.is_empty():
		message = _notes + "\n" + message
		_notes = ""
	var info := {"message": message, "can_play": _decision.can_play,
			"can_update": _decision.can_update and _online,
			"can_rollback": not _installer.previous_version().is_empty()}
	if not failure.is_empty():
		info.message = failure
		if not failure_title.is_empty():
			info.title = failure_title
		_show(LauncherView.State.UPDATE_FAILED, info)
	elif _installer.is_game_running():
		_decision.can_play = false
		_decision.can_update = false
		info.message = "The game is running. Close it before updating."
		_show(LauncherView.State.GAME_RUNNING, info)
	elif not _online:
		_decision.can_update = false
		if installed.is_empty():
			info.message = "The game is not installed yet, and installing needs the update service."
		if not _service_note.is_empty():
			# The server answered; the problem is what it sent.
			info.title = "Can't use the update service"
			info.message = _service_note + "\n" + info.message
		_show(LauncherView.State.SERVICE_UNAVAILABLE, info)
	else:
		_show(_view_state(_decision.status), info)


func _view_state(status: UpdatePolicy.Status) -> LauncherView.State:
	match status:
		UpdatePolicy.Status.NOT_INSTALLED:
			return LauncherView.State.NOT_INSTALLED
		UpdatePolicy.Status.UPDATE_AVAILABLE:
			return LauncherView.State.UPDATE_AVAILABLE
		UpdatePolicy.Status.UPDATE_REQUIRED:
			return LauncherView.State.UPDATE_REQUIRED
		UpdatePolicy.Status.LAUNCHER_OUTDATED:
			return LauncherView.State.LAUNCHER_OUTDATED
	return LauncherView.State.UP_TO_DATE  # UP_TO_DATE and AHEAD


# --- Updating -----------------------------------------------------------------

func _update() -> void:
	if _busy or _manifest == null or not _online or not _decision.get("can_update", false):
		return
	_busy = true
	var error := await _run_update()
	_busy = false
	_decide(error)
	if _auto:
		if error.is_empty() and _auto_play:
			_play()
		else:
			_finish_auto(error.is_empty())


## Downloads, verifies and installs the manifest's package. "" or what went
## wrong; either way the previous install is intact.
func _run_update() -> String:
	if _installer.is_game_running():
		return "The game is running. Close it before updating."
	var error := _installer.check_disk_space(_manifest.package_size)
	if not error.is_empty():
		return error
	var zip := _installer.download_path(_manifest.package_file)
	_installer.begin_download(_manifest.version, _manifest.package_file,
			_manifest.package_sha256, _manifest.package_size)
	if _installer.fail_at == Installer.PHASE_DOWNLOADING:
		return Installer.INJECTED_FAILURE % _installer.fail_at
	_show(LauncherView.State.DOWNLOADING)
	_view.set_download_progress(0, _manifest.package_size)
	var result := await _downloader.download(_manifest.package_url, zip,
			_manifest.package_size, _manifest.package_sha256)
	if not result.error.is_empty():
		print("LAUNCHER download failed: ", result.code)
		return result.error
	_show(LauncherView.State.VERIFYING)
	# Hashing and unpacking take seconds: off the main thread, so the window
	# stays responsive and never looks hung.
	var thread := Thread.new()
	thread.start(_installer.install.bind(zip, _manifest.version,
			_manifest.package_sha256, _manifest.package_size))
	while thread.is_alive():
		await get_tree().create_timer(0.1).timeout
	return thread.wait_to_finish()


func _on_install_phase(phase: String) -> void:
	if _busy and phase != "idle" and phase != "downloading":
		_show(LauncherView.State.INSTALLING, {"detail": phase})


func _roll_back() -> void:
	if _busy:
		return
	var error := _installer.rollback()
	_decide(error)


# --- Starting -----------------------------------------------------------------

func _play() -> void:
	if _busy or not _decision.get("can_play", false):
		return
	_busy = true
	_show(LauncherView.State.LAUNCHING)
	var error := _installer.launch_game(_game_arguments)
	_busy = false
	if not error.is_empty():
		_decide(error, "Could not start the game")
		_finish_auto(false)
		return
	# The game runs on its own from here; the launcher has nothing left to do.
	await get_tree().create_timer(QUIT_AFTER_LAUNCH_SEC).timeout
	get_tree().quit(0)


func _open_launcher_page() -> void:
	if _manifest != null and not _manifest.launcher_url.is_empty():
		OS.shell_open(_manifest.launcher_url)


func _show(state: LauncherView.State, info := {}) -> void:
	print("LAUNCHER %s installed=%s latest=%s %s" % [LauncherView.State.keys()[state],
			_installer.installed_version() if _installer != null else "",
			_manifest.version if _manifest != null else "",
			str(info.get("message", info.get("detail", ""))).replace("\n", " | ")])
	_view.show_state(state, info)


## In --auto mode nobody is there to click: leave, saying how it went.
func _finish_auto(succeeded: bool) -> void:
	if _auto:
		get_tree().quit(0 if succeeded else 1)
