extends Node
## Visual check of the launcher view: shows every state with realistic sample
## data and saves one PNG per state. Needs a real window (not --headless):
##   godot --path launcher res://tests/view_shots.tscn -- --out=/some/folder
## Default folder: /tmp/olddays_launcher_shots/. Nothing here talks to the
## network or the disk apart from writing the PNGs.

const VIEW_SCENE := "res://ui/launcher_view.tscn"
const DEFAULT_OUT := "/tmp/olddays_launcher_shots"
## A broken script would otherwise leave the window open forever.
const TIMEOUT_SEC := 60.0
const S := LauncherView.State

const NOTES := """Voice chat is here.

- Talk to people near you: hold V, or switch to open mic in Settings.
- Voices get quieter with distance and come from where the speaker stands.
- New microphone test and level meter in the pause menu.
- The kiosk sells matches now.
- Fixed: a dropped cup could fall through the pavement.
- Fixed: chat box kept the keyboard after closing with Esc."""

var _out := DEFAULT_OUT
var _view: LauncherView
var _count := 0


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--out="):
			_out = arg.trim_prefix("--out=")
	if DisplayServer.get_name() == "headless":
		print("[Shots] FAIL: no window (headless display); screenshots need a real one.")
		get_tree().quit(1)
		return
	get_tree().create_timer(TIMEOUT_SEC).timeout.connect(func() -> void:
		print("[Shots] FAIL: timed out after %d s" % TIMEOUT_SEC)
		get_tree().quit(1))
	# In low processor mode a frame is only drawn when something changed, and
	# _save() waits for a drawn frame.
	OS.low_processor_usage_mode = false
	DirAccess.make_dir_recursive_absolute(_out)
	_view = (load(VIEW_SCENE) as PackedScene).instantiate() as LauncherView
	add_child(_view)
	_view.set_launcher_version("1.0.0 · macos-arm64")

	_view.set_versions("0.5.0", "")
	_view.set_release_notes("", "", "")
	_view.show_state(S.CHECKING)
	await _save("checking")

	_view.set_versions("", "0.6.0")
	_view.set_release_notes("0.6.0", "2026-12-10T00:00:00Z", NOTES)
	_view.show_state(S.NOT_INSTALLED, {"message": "Version 0.6.0 will be downloaded (148.0 MB)."})
	await _save("not_installed")

	_view.set_versions("0.6.0", "0.6.0")
	_view.show_state(S.UP_TO_DATE)
	await _save("up_to_date")

	_view.set_versions("0.5.0", "0.6.0")
	_view.show_state(S.UPDATE_AVAILABLE, {"message": "Version 0.6.0 is ready to download (148.0 MB). You can also keep playing 0.5.0."})
	await _save("update_available")

	_view.show_state(S.UPDATE_REQUIRED, {"message": "Version 0.5.0 can no longer join the servers. Update to 0.6.0 to play."})
	await _save("update_required")

	_view.show_state(S.DOWNLOADING, {"message": "Version 0.6.0", "detail": "TheOldDays-0.6.0-macos-arm64.zip"})
	_view.set_download_progress(12300000, 148000000)
	await _save("downloading")

	_view.show_state(S.DOWNLOADING, {"message": "Version 0.6.0"})
	_view.set_download_progress(12300000, 0)
	await _save("downloading_unknown_size")

	_view.show_state(S.VERIFYING, {"detail": "signature ok, checking sha256"})
	await _save("verifying")

	_view.show_state(S.INSTALLING, {"message": "Your current version stays in place until the new one is ready.", "detail": "extracting"})
	await _save("installing")

	_view.set_versions("0.6.0", "0.6.0")
	_view.show_state(S.LAUNCHING)
	await _save("launching")

	_view.set_versions("0.5.0", "0.6.0")
	_view.show_state(S.UPDATE_FAILED, {
		"message": "The download did not match what was published, so it was thrown away. Version 0.5.0 is untouched and you can keep playing it.",
		"detail": "sha256 mismatch after 148000000 bytes", "can_play": true, "can_rollback": true})
	await _save("update_failed")

	_view.show_state(S.UPDATE_FAILED, {"message": "Not enough disk space: 370 MB needed, 212 MB free."})
	await _save("update_failed_no_play")

	_view.set_versions("0.5.0", "")
	_view.show_state(S.SERVICE_UNAVAILABLE, {"message": "You seem to be offline. You can still play version 0.5.0.", "can_play": true})
	await _save("service_unavailable")

	_view.set_versions("", "")
	_view.set_release_notes("", "", "")
	_view.show_state(S.SERVICE_UNAVAILABLE)
	await _save("service_unavailable_no_game")

	_view.set_versions("0.5.0", "0.6.0")
	_view.set_release_notes("0.6.0", "2026-12-10T00:00:00Z", NOTES)
	_view.show_state(S.LAUNCHER_OUTDATED, {"message": "Version 0.6.0 needs launcher 1.1.0 or newer. You can keep playing 0.5.0 until you get it.", "can_play": true})
	await _save("launcher_outdated")

	_view.show_state(S.GAME_RUNNING, {"message": "Version 0.6.0 is ready, but the game is open. Close it, then check again."})
	await _save("game_running")

	_view.set_versions("", "0.6.0")
	_view.show_state(S.UNSUPPORTED_PLATFORM, {"message": "The game is available for Windows (64-bit) and Macs with Apple silicon.", "detail": "linux-x86_64"})
	await _save("unsupported_platform")

	# Worst case for the layout: a 600 character error, every button, 40 lines of notes.
	var long_notes := ""
	for i in 40:
		long_notes += "- Line %d of the release notes: something changed, was fixed or got a little better.\n" % (i + 1)
	var long_error := "Could not write to the install folder. "
	while long_error.length() < 600:
		long_error += "/Users/someone/Library/Application Support/TheOldDays/versions/0.6.0 is not writable. "
	_view.set_versions("0.5.0", "0.6.0")
	_view.set_release_notes("0.6.0", "2026-12-10T00:00:00Z", long_notes)
	_view.show_state(S.UPDATE_FAILED, {"message": long_error.left(600),
		"detail": "phase=staged target=0.6.0 errno=13 path=/Users/someone/Library/Application Support/TheOldDays/staging/0.6.0/TheOldDays.app/Contents/MacOS",
		"can_play": true, "can_rollback": true, "can_update": true, "update_label": LauncherView.TEXT_REPAIR})
	await _save("long_text")

	print("[Shots] saved %d screenshots to %s" % [_count, _out])
	get_tree().quit(0)


func _save(shot: String) -> void:
	# Two layout passes (the message area sizes itself after the first), then
	# whatever the window really drew.
	await get_tree().create_timer(0.3).timeout
	await RenderingServer.frame_post_draw
	_count += 1
	var path := _out.path_join("%02d_%s.png" % [_count, shot])
	var error := get_viewport().get_texture().get_image().save_png(path)
	if error != OK:
		print("[Shots] FAIL: could not write %s (error %d)" % [path, error])
		get_tree().quit(1)
