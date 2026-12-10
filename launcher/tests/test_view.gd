extends Node
## Headless checks of the launcher view (ui/launcher_view.tscn): for every
## state, which buttons are offered and what they emit, that progress shows
## exactly the numbers it was given, and that long text stays inside the
## window. Run from the repository root:
##   godot --headless --path launcher res://tests/test_view.tscn
## (or launcher/tests/run_view_test.sh). One line per check; exits with code 0
## only when every check passes.

const VIEW_SCENE := "res://ui/launcher_view.tscn"
## A script error inside an awaited step stops it without returning, which
## would hang a headless run; give up after this long.
const TIMEOUT_SEC := 30.0
const S := LauncherView.State
const BUTTONS: Array[String] = ["PlayButton", "UpdateButton", "RetryButton", "GetLauncherButton", "RollbackButton"]
const SIGNALS: Array[String] = ["play_pressed", "update_pressed", "retry_pressed", "get_launcher_pressed", "rollback_pressed"]
const WORKING: Array[int] = [S.CHECKING, S.DOWNLOADING, S.VERIFYING, S.INSTALLING, S.LAUNCHING]

## [state, info, visible buttons (primary first), update button text or ""]
var CASES: Array = [
	[S.CHECKING, {}, [], ""],
	[S.CHECKING, {"can_play": true, "can_rollback": true}, [], ""],
	[S.NOT_INSTALLED, {}, ["UpdateButton"], "Install"],
	[S.NOT_INSTALLED, {"can_play": true}, ["UpdateButton"], "Install"],
	[S.NOT_INSTALLED, {"update_label": "Repair"}, ["UpdateButton"], "Repair"],
	[S.UP_TO_DATE, {}, ["PlayButton"], ""],
	[S.UP_TO_DATE, {"can_rollback": true}, ["PlayButton", "RollbackButton"], ""],
	[S.UPDATE_AVAILABLE, {}, ["UpdateButton", "PlayButton"], "Update"],
	[S.UPDATE_AVAILABLE, {"can_play": false}, ["UpdateButton"], "Update"],
	[S.UPDATE_REQUIRED, {}, ["UpdateButton"], "Update"],
	[S.UPDATE_REQUIRED, {"can_play": true}, ["UpdateButton"], "Update"],
	[S.DOWNLOADING, {"can_play": true, "can_rollback": true}, [], ""],
	[S.VERIFYING, {"can_play": true, "can_rollback": true}, [], ""],
	[S.INSTALLING, {"can_play": true, "can_rollback": true}, [], ""],
	[S.LAUNCHING, {"can_play": true, "can_rollback": true}, [], ""],
	[S.UPDATE_FAILED, {}, ["RetryButton"], ""],
	[S.UPDATE_FAILED, {"can_play": true}, ["RetryButton", "PlayButton"], ""],
	[S.UPDATE_FAILED, {"can_rollback": true}, ["RetryButton", "RollbackButton"], ""],
	[S.UPDATE_FAILED, {"can_play": true, "can_rollback": true}, ["RetryButton", "PlayButton", "RollbackButton"], ""],
	[S.UPDATE_FAILED, {"can_update": true, "update_label": "Repair"}, ["RetryButton", "UpdateButton"], "Repair"],
	[S.SERVICE_UNAVAILABLE, {}, ["RetryButton"], ""],
	[S.SERVICE_UNAVAILABLE, {"can_play": false}, ["RetryButton"], ""],
	[S.SERVICE_UNAVAILABLE, {"can_play": true}, ["PlayButton", "RetryButton"], ""],
	[S.LAUNCHER_OUTDATED, {}, ["GetLauncherButton"], ""],
	[S.LAUNCHER_OUTDATED, {"can_play": true}, ["GetLauncherButton", "PlayButton"], ""],
	[S.GAME_RUNNING, {}, ["RetryButton"], ""],
	[S.GAME_RUNNING, {"can_play": true}, ["RetryButton"], ""],
	[S.UNSUPPORTED_PLATFORM, {}, ["RetryButton"], ""],
	[S.UNSUPPORTED_PLATFORM, {"can_play": true}, ["RetryButton"], ""],
]

var _failures := 0
var _view: LauncherView
## Signal name -> times emitted since the last _reset_counts().
var _counts := {}


## Counts script errors (a failed call stops the run part-way without failing
## a check).
class ScriptErrorCounter extends Logger:
	var count := 0

	func _log_error(_function: String, _file: String, _line: int, _code: String, _rationale: String,
			_editor_notify: bool, error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == ERROR_TYPE_SCRIPT:
			count += 1


func _ready() -> void:
	var errors := ScriptErrorCounter.new()
	OS.add_logger(errors)
	get_tree().create_timer(TIMEOUT_SEC).timeout.connect(func() -> void:
		print("\nFAIL (timed out after %d s: a step stopped, probably a script error)" % TIMEOUT_SEC)
		get_tree().quit(1))

	await _test_setters_before_ready()
	_view = (load(VIEW_SCENE) as PackedScene).instantiate() as LauncherView
	add_child(_view)
	for signal_name in SIGNALS:
		_view.connect(signal_name, _count.bind(signal_name))
	await get_tree().process_frame

	_test_all_states_covered()
	_test_buttons_per_state()
	_test_signals()
	_test_keyboard()
	_test_text()
	_test_versions_and_notes()
	_test_progress()
	_test_busy_indicator()
	await _test_layout()

	if errors.count > 0:
		_check(false, "%d script error(s) during the run" % errors.count)
	print("\n%s (%d failure(s))" % ["PASS" if _failures == 0 else "FAIL", _failures])
	get_tree().quit(0 if _failures == 0 else 1)


# --- Tests --------------------------------------------------------------------

## The controller may fill the view before adding it to the tree.
func _test_setters_before_ready() -> void:
	print("Setters before the view is in the tree")
	var view := (load(VIEW_SCENE) as PackedScene).instantiate() as LauncherView
	view.set_versions("0.5.0", "0.6.0")
	view.set_release_notes("0.6.0", "2026-12-10", "Notes.")
	view.set_launcher_version("1.0.0 · macos-arm64")
	view.show_state(S.UPDATE_AVAILABLE, {"message": "Hello."})
	add_child(view)
	await get_tree().process_frame
	_check(view.current_state() == S.UPDATE_AVAILABLE, "state kept")
	_check((view.get_node("%StatusTitle") as Label).text == "Update available", "title shown")
	_check((view.get_node("%Message") as Label).text == "Hello.", "message shown")
	_check((view.get_node("%InstalledValue") as Label).text == "0.5.0", "versions shown")
	_check((view.get_node("%NotesText") as RichTextLabel).text == "Notes.", "notes shown")
	_check((view.get_node("%UpdateButton") as Button).has_focus(), "primary button has focus")
	view.free()
	await get_tree().process_frame


func _test_all_states_covered() -> void:
	print("Every state")
	var seen := {}
	for case in CASES:
		seen[case[0]] = true
	_check(seen.size() == S.size(), "the button table covers all %d states" % S.size())
	for state: int in S.values():
		_view.show_state(state)
		var title := _label("StatusTitle").text
		_check(_view.current_state() == state and not title.is_empty() and title == LauncherView.TEXT_TITLES[state],
				"%s: current_state() and title \"%s\"" % [S.keys()[state], title])


func _test_buttons_per_state() -> void:
	print("Buttons per state")
	for case in CASES:
		var state: int = case[0]
		var info: Dictionary = case[1]
		var expected: Array = case[2]
		var name := "%s %s" % [S.keys()[state], str(info) if not info.is_empty() else ""]
		_view.show_state(state, info)
		var shown: Array = []
		var enabled := true
		for button_name in BUTTONS:
			var button := _button(button_name)
			if button.is_visible_in_tree():
				shown.append(button_name)
				enabled = enabled and not button.disabled
		var same := shown.size() == expected.size()
		for button_name: String in expected:
			same = same and shown.has(button_name)
		_check(same and enabled, "%s: shows %s, all enabled (got %s)" % [name, str(expected), str(shown)])
		if expected.is_empty():
			_check(not _view.get_node("%Buttons").visible and _view.primary_button() == null
					and get_viewport().gui_get_focus_owner() == null,
					"%s: no button row, nothing focused" % name)
		else:
			var primary := _button(expected[0])
			_check(_view.primary_button() == primary and primary.has_focus()
					and primary.get_index() == 0 and primary.theme_type_variation == &"PrimaryButton",
					"%s: %s is primary, first in the row and focused" % [name, expected[0]])
		if not (case[3] as String).is_empty():
			_check(_button("UpdateButton").text == case[3], "%s: update button says \"%s\"" % [name, case[3]])
		if state in WORKING:
			_check(not _button("PlayButton").is_visible_in_tree() and not _button("UpdateButton").is_visible_in_tree(),
					"%s: no Play and no Update while working" % name)


func _test_signals() -> void:
	print("Signals")
	for i in BUTTONS.size():
		# Each button is pressed in a state that shows it.
		if BUTTONS[i] in ["RetryButton", "UpdateButton"]:
			_view.show_state(S.UPDATE_FAILED, {"can_update": true})
		else:
			_view.show_state(S.LAUNCHER_OUTDATED, {"can_play": true, "can_rollback": true})
		_reset_counts()
		_button(BUTTONS[i]).pressed.emit()
		var only := true
		for signal_name in SIGNALS:
			only = only and _counts[signal_name] == (1 if signal_name == SIGNALS[i] else 0)
		_check(only, "%s emits %s once and nothing else" % [BUTTONS[i], SIGNALS[i]])
	_view.show_state(S.NOT_INSTALLED)
	_reset_counts()
	_button("UpdateButton").pressed.emit()
	_check(_counts["update_pressed"] == 1, "\"Install\" emits update_pressed")


func _test_keyboard() -> void:
	print("Keyboard")
	_view.show_state(S.UP_TO_DATE)
	_reset_counts()
	_key(KEY_ENTER)
	_check(_counts["play_pressed"] == 1, "Enter presses the primary button (Play)")
	_key(KEY_SPACE)
	_check(_counts["play_pressed"] == 2, "Space presses the primary button (Play)")
	_view.show_state(S.UPDATE_AVAILABLE)
	_reset_counts()
	_key(KEY_ENTER)
	_check(_counts["update_pressed"] == 1 and _counts["play_pressed"] == 0, "UPDATE_AVAILABLE: Enter updates, does not play")
	_key(KEY_TAB)
	_check(_button("PlayButton").has_focus(), "Tab moves from Update to Play")
	_key(KEY_ENTER)
	_check(_counts["play_pressed"] == 1 and _counts["update_pressed"] == 1, "Enter on the focused Play plays")
	_view.show_state(S.UPDATE_FAILED, {"can_play": true, "can_rollback": true})
	_key(KEY_TAB)
	var second := _button("PlayButton").has_focus()
	_key(KEY_TAB)
	_check(second and _button("RollbackButton").has_focus(), "UPDATE_FAILED: Tab goes Retry, Play, rollback")
	_view.show_state(S.INSTALLING)
	_reset_counts()
	_key(KEY_ENTER)
	_key(KEY_SPACE)
	var total := 0
	for signal_name in SIGNALS:
		total += _counts[signal_name]
	_check(total == 0, "INSTALLING: Enter and Space do nothing")


func _test_text() -> void:
	print("Message and detail")
	_view.show_state(S.SERVICE_UNAVAILABLE, {"message": "You seem to be offline.", "detail": "dns failure"})
	_check(_label("StatusTitle").text == "Can't reach the update service", "SERVICE_UNAVAILABLE title")
	_check(_label("Message").text == "You seem to be offline." and _label("Message").is_visible_in_tree(), "message shown")
	_check(_label("Detail").text == "dns failure" and _label("Detail").is_visible_in_tree(), "detail shown")
	_view.show_state(S.UPDATE_REQUIRED)
	_check(_label("StatusTitle").text == "Update required", "UPDATE_REQUIRED title")
	_check(_label("Message").text == LauncherView.TEXT_DEFAULT_MESSAGES[S.UPDATE_REQUIRED]
			and not _label("Message").text.is_empty(), "no message given: the state's default hint")
	_check(not _label("Detail").is_visible_in_tree(), "no detail given: the detail line is hidden")
	_view.show_state(S.CHECKING)
	_check(not _label("Message").is_visible_in_tree(), "CHECKING without a message: no message area")
	var info := {"message": "kept"}
	_view.show_state(S.UPDATE_FAILED, info)
	info["message"] = "changed later"
	_view.set_versions("1.0.0", "1.0.0")
	_check(_label("Message").text == "kept", "the info dictionary is copied, later edits by the caller do not leak in")


func _test_versions_and_notes() -> void:
	print("Versions, release notes, footer")
	_view.set_versions("0.5.0", "0.6.0")
	_check(_label("InstalledValue").text == "0.5.0" and _label("LatestValue").text == "0.6.0", "installed 0.5.0, latest 0.6.0")
	_view.set_versions("", "")
	_check(_label("InstalledValue").text == "not installed" and _label("LatestValue").text == "unknown",
			"empty versions read \"not installed\" and \"unknown\"")
	var notes := _view.get_node("%NotesText") as RichTextLabel
	_view.set_release_notes("0.6.0", "2026-12-10T00:00:00Z", "Voice chat.\n[b]not bold[/b]")
	_check(_label("NotesTitle").text == "What's new in 0.6.0", "notes title names the version")
	_check(_label("NotesDate").text == "2026-12-10", "manifest date shown as 2026-12-10")
	_check(notes.get_parsed_text() == "Voice chat.\n[b]not bold[/b]", "notes shown as plain text (no BBCode)")
	_view.set_release_notes("0.6.0", "10 December 2026", "x")
	_check(_label("NotesDate").text == "10 December 2026", "any other date string is shown as given")
	_view.set_release_notes("", "", "")
	_check(_label("NotesTitle").text == "Release notes" and _label("NotesDate").text.is_empty()
			and notes.text == LauncherView.TEXT_NO_NOTES and (_view.get_node("%NotesPanel") as Control).visible,
			"empty notes: placeholder text, panel stays")
	_view.set_launcher_version("1.0.0 · macos-arm64")
	_check(_label("Footer").text == "Launcher 1.0.0 · macos-arm64", "footer shows the launcher version and platform")
	_check((_view.get_node("%Title") as Label).text == "THE OLD DAYS", "branding: THE OLD DAYS")


func _test_progress() -> void:
	print("Download progress")
	var bar := _view.get_node("%ProgressBar") as ProgressBar
	var text := _label("ProgressText")
	_view.show_state(S.UPDATE_AVAILABLE)
	_view.show_state(S.DOWNLOADING)
	_check(not bar.is_visible_in_tree() and not text.is_visible_in_tree() and bar.value == 0.0,
			"DOWNLOADING before any numbers: no bar, no text")
	_view.set_download_progress(12300000, 148000000)
	_check(bar.is_visible_in_tree() and bar.value == 12300000.0 and bar.max_value == 148000000.0 and bar.min_value == 0.0,
			"12300000 of 148000000: bar at exactly that")
	_check(text.text == "12.3 / 148.0 MB" and text.is_visible_in_tree(), "text \"12.3 / 148.0 MB\" (got \"%s\")" % text.text)
	_view.set_download_progress(0, 148000000)
	_check(bar.value == 0.0 and text.text == "0.0 / 148.0 MB", "0 received: empty bar, \"0.0 / 148.0 MB\"")
	_view.set_download_progress(148000000, 148000000)
	_check(bar.value == bar.max_value and text.text == "148.0 / 148.0 MB", "all received: full bar")
	_check(_view.current_state() == S.DOWNLOADING and _label("StatusTitle").text == "Downloading",
			"a full bar does not change the state or claim success")
	_view.set_download_progress(74000000, 148000000)
	_view.show_state(S.DOWNLOADING, {"message": "Version 0.6.0"})
	_check(bar.value == 74000000.0 and text.text == "74.0 / 148.0 MB", "showing DOWNLOADING again keeps the numbers")
	_view.set_download_progress(5500000, 0)
	_check(not bar.is_visible_in_tree() and bar.value == 0.0 and text.text == "5.5 MB downloaded" and text.is_visible_in_tree(),
			"unknown total: no bar, text \"5.5 MB downloaded\"")
	_view.set_download_progress(5500000, -1)
	_check(not bar.is_visible_in_tree() and text.text == "5.5 MB downloaded", "negative total: same as unknown")
	_view.set_download_progress(74000000, 148000000)
	for state: int in S.values():
		if state == S.DOWNLOADING:
			continue
		_view.set_download_progress(74000000, 148000000)
		_view.show_state(state)
		var hidden := not bar.is_visible_in_tree() and bar.value == 0.0 and not text.is_visible_in_tree()
		# Numbers that arrive late (after the state moved on) must not bring the bar back.
		_view.set_download_progress(100000000, 148000000)
		hidden = hidden and not bar.is_visible_in_tree() and not text.is_visible_in_tree()
		_check(hidden, "%s: no progress bar, no fill, no progress text" % S.keys()[state])
	_view.show_state(S.UPDATE_FAILED)
	_view.show_state(S.DOWNLOADING)
	_check(not bar.is_visible_in_tree() and bar.value == 0.0 and text.text.is_empty(),
			"a new download starts without the previous download's numbers")
	_check(LauncherView.format_progress(1048576, 0) == "1.0 MB downloaded" and LauncherView.format_progress(999999, 2000000) == "1.0 / 2.0 MB",
			"megabytes are decimal, one digit")


func _test_busy_indicator() -> void:
	print("Busy indicator (dots on a Timer, no per-frame work)")
	var timer := _view.get_node("%BusyTimer") as Timer
	var dots := _label("Busy")
	for state: int in S.values():
		_view.show_state(state)
		var running := not timer.is_stopped()
		if state in WORKING:
			_check(running and not dots.text.is_empty(), "%s: dots running" % S.keys()[state])
		else:
			_check(not running and dots.text.is_empty(), "%s: timer stopped, no dots" % S.keys()[state])
	_view.show_state(S.DOWNLOADING)
	_view.set_download_progress(1, 10)
	_check(timer.is_stopped() and dots.text.is_empty(), "DOWNLOADING with a real total: the bar speaks, dots off")
	_view.set_download_progress(1, 0)
	_check(not timer.is_stopped(), "DOWNLOADING with unknown total: dots on")
	_view.show_state(S.VERIFYING)
	var frames := {}
	for i in 6:
		timer.timeout.emit()
		frames[dots.text] = true
	var only_dots := true
	for frame: String in frames:
		only_dots = only_dots and not frame.is_empty() and frame.replace(".", "").is_empty()
	_check(frames.size() == LauncherView.BUSY_FRAMES.size() and only_dots, "the indicator cycles through dots only (no digits, no percent)")
	_check(timer.wait_time >= 0.2, "the timer ticks at a few Hz (%.1f Hz)" % (1.0 / timer.wait_time))
	_check(not _view.is_processing() and not _view.is_physics_processing(), "the view has no per-frame processing")
	_view.show_state(S.UP_TO_DATE)


## A 600 character error, the widest button row and 40 lines of notes still fit.
func _test_layout() -> void:
	print("Layout with long text (window %s)" % str(get_viewport().get_visible_rect().size))
	var error_text := ""
	while error_text.length() < 600:
		error_text += "/Users/someone/Library/Application Support/TheOldDays/versions/0.6.0 is not writable. "
	error_text = error_text.left(600)
	var notes_text := ""
	for i in 40:
		notes_text += "- Line %d of the release notes: something changed, was fixed or got a little better.\n" % (i + 1)
	_view.set_versions("0.5.0", "0.6.0")
	_view.set_release_notes("0.6.0", "2026-12-10T00:00:00Z", notes_text)
	_view.show_state(S.UPDATE_FAILED, {"message": error_text, "detail": error_text,
		"can_play": true, "can_rollback": true, "can_update": true, "update_label": "Repair"})
	for i in 4:
		await get_tree().process_frame
	var window := get_viewport().get_visible_rect()
	_check(window.size == Vector2(760, 520), "the test window is 760x520")
	var inside := true
	var outside := ""
	for node_name: String in ["Title", "InstalledValue", "LatestValue", "StatusPanel", "StatusTitle", "MessageScroll",
			"Detail", "Buttons", "NotesPanel", "NotesText", "Footer",
			"RetryButton", "PlayButton", "UpdateButton", "RollbackButton"]:
		var control := _view.get_node("%" + node_name) as Control
		if not control.is_visible_in_tree() or not window.encloses(control.get_global_rect()):
			inside = false
			outside += node_name + " "
	_check(inside, "title, versions, status, message, detail, 4 buttons, notes and footer are inside the window %s" % outside)
	var scroll := _view.get_node("%MessageScroll") as ScrollContainer
	var message := _label("Message")
	_check(message.text.length() == 600 and message.get_line_count() > 3, "the 600 character message wraps (%d lines)" % message.get_line_count())
	_check(scroll.size.y <= LauncherView.MAX_MESSAGE_HEIGHT + 0.5 and message.size.y > scroll.size.y,
			"the message area stops at %d px and scrolls (text is %d px)" % [scroll.size.y, message.size.y])
	var order: Array[Control] = [_view.get_node("%Title"), _view.get_node("%StatusPanel"), _view.get_node("%NotesPanel"), _view.get_node("%Footer")]
	var stacked := true
	for i in order.size() - 1:
		stacked = stacked and order[i].get_global_rect().end.y <= order[i + 1].get_global_rect().position.y
	_check(stacked, "title, status panel, notes panel and footer do not overlap")
	var inner: Array[Control] = [_view.get_node("%StatusTitle"), scroll, _view.get_node("%Detail"), _view.get_node("%Buttons")]
	var inner_ok := true
	for i in inner.size() - 1:
		inner_ok = inner_ok and inner[i].get_global_rect().end.y <= inner[i + 1].get_global_rect().position.y
	inner_ok = inner_ok and (_view.get_node("%StatusPanel") as Control).get_global_rect().encloses(inner[3].get_global_rect())
	_check(inner_ok, "status title, message, detail and buttons do not overlap and stay in their panel")
	var notes := _view.get_node("%NotesText") as RichTextLabel
	_check(notes.get_line_count() >= 40 and notes.get_content_height() > notes.size.y and notes.scroll_active
			and notes.size.y >= 40.0,
			"40 lines of notes scroll inside a %d px tall area (content %d px)" % [notes.size.y, notes.get_content_height()])

	# The usual case: short text must not leave the message area tall.
	_view.show_state(S.UP_TO_DATE)
	for i in 4:
		await get_tree().process_frame
	_check(scroll.size.y < 40.0 and scroll.size.y >= message.get_minimum_size().y,
			"a one line message takes one line (%d px)" % scroll.size.y)


# --- Helpers ------------------------------------------------------------------

func _check(condition: bool, description: String) -> void:
	print("  [%s] %s" % ["ok" if condition else "FAIL", description])
	if not condition:
		_failures += 1


func _button(button_name: String) -> Button:
	return _view.get_node("%" + button_name) as Button


func _label(label_name: String) -> Label:
	return _view.get_node("%" + label_name) as Label


func _count(signal_name: String) -> void:
	_counts[signal_name] = int(_counts.get(signal_name, 0)) + 1


func _reset_counts() -> void:
	for signal_name in SIGNALS:
		_counts[signal_name] = 0


## A key press and release, delivered the way the window delivers them.
func _key(keycode: Key) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventKey.new()
		event.keycode = keycode
		event.physical_keycode = keycode
		event.pressed = pressed
		get_viewport().push_input(event)
