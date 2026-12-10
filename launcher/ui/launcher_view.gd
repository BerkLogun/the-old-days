class_name LauncherView
extends Control
## The launcher's window contents. Pure view: shows what it is told and emits
## a signal per button. It knows nothing about the network, files or installs;
## the controller (launcher.gd) decides the state and acts on the signals.
##
## Honesty rules this file keeps: the progress bar only ever shows numbers
## given to set_download_progress(); states without a real measure show moving
## dots that cannot be read as a percentage; a button that would do nothing in
## the current state is hidden. Nothing runs per frame: the only moving part
## is a 2.5 Hz Timer, stopped whenever no busy state is shown, so the launcher
## idles at ~0% CPU in low processor mode.

signal play_pressed
## Also used for "Install" and "Repair".
signal update_pressed
## Re-check for updates.
signal retry_pressed
## Open the page for a new launcher.
signal get_launcher_pressed
## Go back to the previous version.
signal rollback_pressed

enum State {
	CHECKING,             ## contacting the update service
	NOT_INSTALLED,        ## no game yet: primary button "Install"
	UP_TO_DATE,           ## primary "Play"
	UPDATE_AVAILABLE,     ## primary "Update", secondary "Play" (optional update)
	UPDATE_REQUIRED,      ## primary "Update", no Play; says why it is required
	DOWNLOADING,          ## real byte progress
	VERIFYING,            ## checking signature + checksum (indeterminate)
	INSTALLING,           ## extracting / validating / switching (indeterminate)
	LAUNCHING,            ## starting the game
	UPDATE_FAILED,        ## error text + "Retry"; "Play" if the old version is fine
	SERVICE_UNAVAILABLE,  ## offline: message + "Retry"; "Play" if allowed
	LAUNCHER_OUTDATED,    ## "Get the new launcher" button; "Play" if allowed
	GAME_RUNNING,         ## the game is open: updates wait; "Retry"
	UNSUPPORTED_PLATFORM, ## no build for this machine
}

# --- Text (everything the player reads; edit or translate here) ---------------

const TEXT_TITLES := {
	State.CHECKING: "Checking for updates",
	State.NOT_INSTALLED: "The game is not installed yet",
	State.UP_TO_DATE: "Up to date",
	State.UPDATE_AVAILABLE: "Update available",
	State.UPDATE_REQUIRED: "Update required",
	State.DOWNLOADING: "Downloading",
	State.VERIFYING: "Checking the download",
	State.INSTALLING: "Installing",
	State.LAUNCHING: "Starting the game",
	State.UPDATE_FAILED: "Update failed",
	State.SERVICE_UNAVAILABLE: "Can't reach the update service",
	State.LAUNCHER_OUTDATED: "This launcher is out of date",
	State.GAME_RUNNING: "The game is running",
	State.UNSUPPORTED_PLATFORM: "No version for this computer",
}
## Shown under the title when the controller passes no "message".
const TEXT_DEFAULT_MESSAGES := {
	State.CHECKING: "",
	State.NOT_INSTALLED: "Install the game to play.",
	State.UP_TO_DATE: "You have the latest version.",
	State.UPDATE_AVAILABLE: "A new version is ready to download. You can also keep playing the one you have.",
	State.UPDATE_REQUIRED: "You need the new version to play.",
	State.DOWNLOADING: "",
	State.VERIFYING: "Making sure the download is complete and really comes from us.",
	State.INSTALLING: "",
	State.LAUNCHING: "",
	State.UPDATE_FAILED: "The update could not be completed.",
	State.SERVICE_UNAVAILABLE: "Check your internet connection and try again.",
	State.LAUNCHER_OUTDATED: "This update needs a newer launcher.",
	State.GAME_RUNNING: "Close the game before updating.",
	State.UNSUPPORTED_PLATFORM: "There is no version of the game for this kind of computer yet.",
}
const TEXT_PLAY := "Play"
const TEXT_UPDATE := "Update"
const TEXT_INSTALL := "Install"
const TEXT_REPAIR := "Repair"
const TEXT_RETRY := "Retry"
const TEXT_CHECK_AGAIN := "Check again"
const TEXT_GET_LAUNCHER := "Get the new launcher"
const TEXT_ROLLBACK := "Go back to the previous version"
const TEXT_INSTALLED_CAPTION := "Installed"
const TEXT_LATEST_CAPTION := "Latest"
const TEXT_NOT_INSTALLED := "not installed"
const TEXT_UNKNOWN_VERSION := "unknown"
const TEXT_NOTES_TITLE := "Release notes"
## %s = the version the notes belong to.
const TEXT_NOTES_TITLE_VERSION := "What's new in %s"
const TEXT_NO_NOTES := "No release notes."
## Received and total, in megabytes.
const TEXT_PROGRESS := "%.1f / %.1f MB"
## Received only: the total size is not known.
const TEXT_PROGRESS_NO_TOTAL := "%.1f MB downloaded"
## %s = what set_launcher_version() was given.
const TEXT_FOOTER := "Launcher %s"
## The busy indicator steps through these. Dots, not a bar: they say "working",
## never "this far along".
const BUSY_FRAMES: Array[String] = [".", "..", "..."]

# --- Look ---------------------------------------------------------------------

const COLOR_TITLE := Color(0.91, 0.86, 0.75)
const COLOR_TITLE_ATTENTION := Color(0.93, 0.79, 0.45)
const COLOR_TITLE_ERROR := Color("ff8a7a")
const COLOR_NOTES := Color(0.91, 0.86, 0.75)
const COLOR_NOTES_EMPTY := Color(0.6, 0.53, 0.42)
const PRIMARY_VARIATION := &"PrimaryButton"
const PRIMARY_MIN_SIZE := Vector2(150, 40)
## A longer message scrolls inside this height instead of pushing the buttons
## and the release notes out of the (fixed size) window.
const MAX_MESSAGE_HEIGHT := 126.0
const BYTES_PER_MB := 1000000.0

## Nothing can be started or changed while one of these is shown: no buttons.
const WORKING_STATES: Array[State] = [
	State.CHECKING, State.DOWNLOADING, State.VERIFYING, State.INSTALLING, State.LAUNCHING,
]
const ATTENTION_STATES: Array[State] = [
	State.UPDATE_REQUIRED, State.SERVICE_UNAVAILABLE, State.LAUNCHER_OUTDATED,
	State.GAME_RUNNING, State.UNSUPPORTED_PLATFORM,
]

var _state := State.CHECKING
var _info: Dictionary = {}
var _installed := ""
var _latest := ""
var _notes_version := ""
var _notes_date := ""
var _notes := ""
var _launcher_version := ""
## -1 until set_download_progress() is called for the current download.
var _received := -1
var _total := 0
var _busy_frame := 0

@onready var _installed_caption: Label = %InstalledCaption
@onready var _installed_value: Label = %InstalledValue
@onready var _latest_caption: Label = %LatestCaption
@onready var _latest_value: Label = %LatestValue
@onready var _status_title: Label = %StatusTitle
@onready var _busy: Label = %Busy
@onready var _busy_timer: Timer = %BusyTimer
@onready var _message_scroll: ScrollContainer = %MessageScroll
@onready var _message: Label = %Message
@onready var _detail: Label = %Detail
@onready var _progress_row: HBoxContainer = %ProgressRow
@onready var _progress_bar: ProgressBar = %ProgressBar
@onready var _progress_text: Label = %ProgressText
@onready var _buttons: HBoxContainer = %Buttons
@onready var _play_button: Button = %PlayButton
@onready var _update_button: Button = %UpdateButton
@onready var _retry_button: Button = %RetryButton
@onready var _get_launcher_button: Button = %GetLauncherButton
@onready var _rollback_button: Button = %RollbackButton
@onready var _notes_title: Label = %NotesTitle
@onready var _notes_date_label: Label = %NotesDate
@onready var _notes_text: RichTextLabel = %NotesText
@onready var _footer: Label = %Footer


func _ready() -> void:
	_play_button.pressed.connect(play_pressed.emit)
	_update_button.pressed.connect(update_pressed.emit)
	_retry_button.pressed.connect(retry_pressed.emit)
	_get_launcher_button.pressed.connect(get_launcher_pressed.emit)
	_rollback_button.pressed.connect(rollback_pressed.emit)
	_busy_timer.timeout.connect(_on_busy_tick)
	# The wrapped height is only known once the label has its width.
	_message.resized.connect(_fit_message)
	_message.minimum_size_changed.connect(_fit_message)
	_installed_caption.text = TEXT_INSTALLED_CAPTION
	_latest_caption.text = TEXT_LATEST_CAPTION
	_play_button.text = TEXT_PLAY
	_get_launcher_button.text = TEXT_GET_LAUNCHER
	_rollback_button.text = TEXT_ROLLBACK
	# Everything below also works when the controller called the setters
	# before adding the view to the tree.
	_refresh_versions()
	_refresh_notes()
	_refresh_footer()
	_refresh_state()


## Switches the whole view. [param info] keys, all optional:
##   "message": String       one or two lines under the title (reason, error, hint)
##   "can_play": bool        show Play in the states where it is conditional
##                           (UPDATE_AVAILABLE: default true; UPDATE_FAILED,
##                           SERVICE_UNAVAILABLE, LAUNCHER_OUTDATED: default false)
##   "can_rollback": bool    show the rollback button (never while working)
##   "detail": String        small technical line (e.g. the current install phase)
##   "title": String         replaces the state's title (e.g. a failure that is not an update)
##   "can_update": bool      UPDATE_FAILED only: also offer the update button
##   "update_label": String  other text for the update button (e.g. TEXT_REPAIR)
func show_state(state: State, info: Dictionary = {}) -> void:
	_state = state
	_info = info.duplicate()
	if state != State.DOWNLOADING:
		# Old numbers must never show up under a later download.
		_received = -1
		_total = 0
	if is_node_ready():
		_refresh_state()


## "" is shown as "not installed" / "unknown".
func set_versions(installed: String, latest: String) -> void:
	_installed = installed
	_latest = latest
	if is_node_ready():
		_refresh_versions()


## Plain text (never parsed as BBCode). Empty notes show a short placeholder.
func set_release_notes(version: String, date: String, notes: String) -> void:
	_notes_version = version
	_notes_date = date
	_notes = notes
	if is_node_ready():
		_refresh_notes()


## The bar and the "12.3 / 148.0 MB" text show exactly these numbers.
## [param total] <= 0 means the size is unknown: text only, no bar.
func set_download_progress(received: int, total: int) -> void:
	_received = maxi(received, 0)
	_total = maxi(total, 0)
	if is_node_ready():
		_refresh_progress()
		_refresh_busy()


## Footer text; the controller passes the version and the platform key in one
## string, e.g. "1.0.0 · macos-arm64".
func set_launcher_version(version: String) -> void:
	_launcher_version = version
	if is_node_ready():
		_refresh_footer()


func current_state() -> State:
	return _state


## The button Enter/Space activates in the current state, or null.
func primary_button() -> Button:
	match _state:
		State.NOT_INSTALLED, State.UPDATE_AVAILABLE, State.UPDATE_REQUIRED:
			return _update_button
		State.UP_TO_DATE:
			return _play_button
		State.UPDATE_FAILED, State.GAME_RUNNING, State.UNSUPPORTED_PLATFORM:
			return _retry_button
		State.SERVICE_UNAVAILABLE:
			# Offline with a playable install: playing is what the player came for.
			return _play_button if _play_shown() else _retry_button
		State.LAUNCHER_OUTDATED:
			return _get_launcher_button
	return null


## "12.3 / 148.0 MB", or "12.3 MB downloaded" when the total is unknown.
static func format_progress(received: int, total: int) -> String:
	if total <= 0:
		return TEXT_PROGRESS_NO_TOTAL % (received / BYTES_PER_MB)
	return TEXT_PROGRESS % [received / BYTES_PER_MB, total / BYTES_PER_MB]


# --- Refreshing ---------------------------------------------------------------

func _refresh_state() -> void:
	_status_title.text = str(_info.get("title", TEXT_TITLES[_state]))
	_status_title.add_theme_color_override(&"font_color", _title_color())
	var message := str(_info.get("message", ""))
	if message.is_empty():
		message = TEXT_DEFAULT_MESSAGES[_state]
	_message.text = message
	_message_scroll.visible = not message.is_empty()
	_message_scroll.scroll_vertical = 0
	_fit_message()
	var detail := str(_info.get("detail", ""))
	_detail.text = detail
	_detail.visible = not detail.is_empty()
	_refresh_progress()
	_refresh_busy()
	_refresh_buttons()


func _title_color() -> Color:
	if _state == State.UPDATE_FAILED:
		return COLOR_TITLE_ERROR
	return COLOR_TITLE_ATTENTION if _state in ATTENTION_STATES else COLOR_TITLE


## Sizes the message area to its text, up to MAX_MESSAGE_HEIGHT (then it scrolls).
func _fit_message() -> void:
	var wanted := _message.get_minimum_size().y if _message_scroll.visible else 0.0
	var height := minf(wanted, MAX_MESSAGE_HEIGHT)
	if not is_equal_approx(_message_scroll.custom_minimum_size.y, height):
		_message_scroll.custom_minimum_size.y = height


func _refresh_progress() -> void:
	var downloading := _state == State.DOWNLOADING
	var has_numbers := downloading and _received >= 0
	var has_total := has_numbers and _total > 0
	_progress_row.visible = has_numbers
	_progress_bar.visible = has_total
	# A hidden bar is also an empty bar: nothing stale to flash up later.
	_progress_bar.max_value = _total if has_total else 1
	_progress_bar.value = mini(_received, _total) if has_total else 0
	_progress_text.text = format_progress(_received, _total) if has_numbers else ""


## Dots run only where there is no real measure to show.
func _refresh_busy() -> void:
	var busy := _state in WORKING_STATES
	if _state == State.DOWNLOADING and _received >= 0 and _total > 0:
		busy = false
	if busy and _busy_timer.is_stopped():
		_busy_frame = 0
		_busy.text = BUSY_FRAMES[0]
		_busy_timer.start()
	elif not busy:
		_busy_timer.stop()
		_busy.text = ""


func _on_busy_tick() -> void:
	_busy_frame = (_busy_frame + 1) % BUSY_FRAMES.size()
	_busy.text = BUSY_FRAMES[_busy_frame]


func _play_shown() -> bool:
	match _state:
		State.UP_TO_DATE:
			return true
		State.UPDATE_AVAILABLE:
			return bool(_info.get("can_play", true))
		State.UPDATE_FAILED, State.SERVICE_UNAVAILABLE, State.LAUNCHER_OUTDATED:
			return bool(_info.get("can_play", false))
	return false


func _update_shown() -> bool:
	match _state:
		State.NOT_INSTALLED, State.UPDATE_AVAILABLE, State.UPDATE_REQUIRED:
			return true
		State.UPDATE_FAILED:
			return bool(_info.get("can_update", false))
	return false


func _refresh_buttons() -> void:
	var working := _state in WORKING_STATES
	_play_button.visible = _play_shown()
	_update_button.visible = _update_shown()
	_retry_button.visible = _state in [State.UPDATE_FAILED, State.SERVICE_UNAVAILABLE,
			State.GAME_RUNNING, State.UNSUPPORTED_PLATFORM]
	_get_launcher_button.visible = _state == State.LAUNCHER_OUTDATED
	_rollback_button.visible = not working and bool(_info.get("can_rollback", false))

	var update_label := TEXT_INSTALL if _state == State.NOT_INSTALLED else TEXT_UPDATE
	_update_button.text = str(_info.get("update_label", update_label))
	_retry_button.text = TEXT_CHECK_AGAIN if _state == State.GAME_RUNNING else TEXT_RETRY

	var primary := primary_button()
	var any_visible := false
	for child in _buttons.get_children():
		var button := child as Button
		any_visible = any_visible or button.visible
		var is_primary := button == primary
		button.theme_type_variation = PRIMARY_VARIATION if is_primary else &""
		button.custom_minimum_size = PRIMARY_MIN_SIZE if is_primary else Vector2.ZERO
	_buttons.visible = any_visible
	if primary != null:
		# First in the row, so it is also first in Tab order.
		_buttons.move_child(primary, 0)
		if primary.is_visible_in_tree():
			primary.grab_focus()
	else:
		for child in _buttons.get_children():
			(child as Button).release_focus()


func _refresh_versions() -> void:
	_installed_value.text = TEXT_NOT_INSTALLED if _installed.is_empty() else _installed
	_latest_value.text = TEXT_UNKNOWN_VERSION if _latest.is_empty() else _latest


func _refresh_notes() -> void:
	_notes_title.text = TEXT_NOTES_TITLE if _notes_version.is_empty() \
			else TEXT_NOTES_TITLE_VERSION % _notes_version
	# "2026-12-10T00:00:00Z" (the manifest's form) is shown as "2026-12-10".
	_notes_date_label.text = _notes_date.get_slice("T", 0)
	var empty := _notes.strip_edges().is_empty()
	_notes_text.text = TEXT_NO_NOTES if empty else _notes
	_notes_text.add_theme_color_override(&"default_color", COLOR_NOTES_EMPTY if empty else COLOR_NOTES)
	_notes_text.scroll_to_line(0)


func _refresh_footer() -> void:
	_footer.text = TEXT_FOOTER % _launcher_version if not _launcher_version.is_empty() else ""
