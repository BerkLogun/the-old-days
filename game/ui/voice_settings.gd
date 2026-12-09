class_name VoiceSettings
extends VBoxContainer
## The Voice page of the pause menu (docs/VOICE.md "Settings and UI"): voice
## on/off, push-to-talk or open mic, the push-to-talk key, microphone,
## input level with a live meter, open-mic sensitivity, mic mute, voice volume
## and every other player in the session with their own mute and volume.
##
## Saved preferences live in [code]Settings[/code]: every control writes its
## setter at once (which clamps, applies and emits [signal Settings.changed]),
## and the pause menu saves them when it closes. Session-only things (mic mute,
## per-player mute and volume) go to the [VoiceClient], which may be null (no
## session) or unavailable: the page then says why, and the preferences stay
## editable so they apply once voice works.
##
## While the page is shown it keeps the microphone open for the meter
## ([method VoiceClient.set_monitoring]) without sending anything.

## Esc (or Back) on this page: the pause menu shows its main page again.
signal back_requested

const NO_SESSION_TEXT := "Voice chat starts when you are in a session."
const VOICE_OFF_TEXT := "Voice chat is off: no microphone, and you hear nobody."
const MISSING_DEVICE_SUFFIX := " (not connected)"
const DEFAULT_DEVICE_TEXT := "System default"
const CAPTURE_TEXT := "Press a key..."
const CAPTURE_HINT := "Press the key to hold while talking. Esc cancels."
const TAKEN_TEXT := "%s is already used by the game. Press another key, or Esc to cancel."
const MAX_PEER_VOLUME := 2.0
const SPEAKING_COLOR := Color(1.0, 0.72, 0.42, 1)
const SILENT_COLOR := Color(0.79, 0.69, 0.53, 0.25)
## Rows of a control that doesn't apply right now (e.g. the key in open mic).
const INACTIVE_ALPHA := 0.45


## One other player: speaking dot, name, mute, volume.
class PeerRow extends HBoxContainer:
	var peer_id := 0
	var dot := Panel.new()
	var name_label := Label.new()
	var mute := CheckBox.new()
	var volume := HSlider.new()
	var volume_value := Label.new()

	func _init(id: int, player_name: String) -> void:
		peer_id = id
		name = "Peer%d" % id
		add_theme_constant_override(&"separation", 8)
		# A drawn dot: the default font has no reliable circle glyph.
		var round_box := StyleBoxFlat.new()
		round_box.set_corner_radius_all(5)
		dot.add_theme_stylebox_override(&"panel", round_box)
		dot.custom_minimum_size = Vector2(10, 10)
		dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		dot.tooltip_text = "Lights up while this player talks"
		name_label.text = player_name
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_label.clip_text = true
		name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		mute.text = "Mute"
		volume.min_value = 0.0
		volume.max_value = MAX_PEER_VOLUME
		volume.step = 0.05
		volume.custom_minimum_size = Vector2(120, 0)
		volume.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		volume.tooltip_text = "Volume for this player only (up to 200%)"
		volume_value.custom_minimum_size = Vector2(52, 0)
		volume_value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		for child: Control in [dot, name_label, mute, volume, volume_value]:
			add_child(child)

	func show_speaking(speaking: bool) -> void:
		(dot.get_theme_stylebox(&"panel") as StyleBoxFlat).bg_color = SPEAKING_COLOR if speaking else SILENT_COLOR

	func is_showing_speaking() -> bool:
		return (dot.get_theme_stylebox(&"panel") as StyleBoxFlat).bg_color == SPEAKING_COLOR

	func show_volume(value: float) -> void:
		volume.set_value_no_signal(value)
		volume_value.text = "%d%%" % roundi(value * 100.0)


var _voice: VoiceClient
var _capturing := false
var _active := false
## peer id -> PeerRow
var _rows: Dictionary[int, PeerRow] = {}

@onready var _status: Label = %Status
@onready var _scroll: ScrollContainer = %Scroll
@onready var _enabled: CheckButton = %EnabledCheck
@onready var _mode: OptionButton = %ModeOption
@onready var _key_row: Control = %KeyRow
@onready var _key_button: Button = %KeyButton
@onready var _key_message: Label = %KeyMessage
@onready var _device: OptionButton = %DeviceOption
@onready var _device_note: Label = %DeviceNote
@onready var _gain: HSlider = %GainSlider
@onready var _gain_value: Label = %GainValue
@onready var _meter: VoiceLevelMeter = %LevelMeter
@onready var _sensitivity_row: Control = %SensitivityRow
@onready var _sensitivity: HSlider = %SensitivitySlider
@onready var _sensitivity_value: Label = %SensitivityValue
@onready var _mute: CheckButton = %MuteCheck
@onready var _volume: HSlider = %VoiceVolumeSlider
@onready var _volume_value: Label = %VoiceVolumeValue
@onready var _players: VBoxContainer = %Players
@onready var _no_players: Label = %NoPlayers
@onready var _back: Button = %BackButton


func _ready() -> void:
	_mode.add_item("Push-to-talk", Settings.VoiceMode.PUSH_TO_TALK)
	_mode.add_item("Open mic", Settings.VoiceMode.OPEN_MIC)
	_gain.max_value = Settings.MAX_MIC_GAIN
	_volume.max_value = Settings.MAX_VOICE_VOLUME
	_enabled.toggled.connect(_on_enabled_toggled)
	_mode.item_selected.connect(_on_mode_selected)
	_key_button.pressed.connect(_on_key_button_pressed)
	_device.item_selected.connect(_on_device_selected)
	_gain.value_changed.connect(func(value: float) -> void: Settings.mic_gain = value)
	_sensitivity.value_changed.connect(func(value: float) -> void: Settings.voice_activation_sensitivity = value)
	_volume.value_changed.connect(func(value: float) -> void: Settings.voice_volume = value)
	_mute.toggled.connect(_on_mute_toggled)
	_back.pressed.connect(_on_back_pressed)
	Settings.changed.connect(_show_settings)
	Network.player_joined.connect(_on_player_joined)
	Network.player_left.connect(_on_player_left)
	visibility_changed.connect(_update_active)
	set_process(false)
	set_process_input(false)
	set_process_unhandled_input(false)
	_fill_devices()
	_show_settings()
	_show_voice_state()
	_rebuild_players()
	_update_active()


func _exit_tree() -> void:
	# Removing the menu doesn't hide the page, so stop the meter's microphone here.
	_set_active(false)


## The session's voice chat (null: none, e.g. not in a session).
func set_voice(voice: VoiceClient) -> void:
	if _voice == voice:
		return
	if _valid_voice():
		if _active:
			_voice.set_monitoring(false)
		_voice.state_changed.disconnect(_show_voice_state)
		_voice.speaking_changed.disconnect(_on_speaking_changed)
	_voice = voice
	if _valid_voice():
		_voice.state_changed.connect(_show_voice_state)
		_voice.speaking_changed.connect(_on_speaking_changed)
		if _active:
			_voice.set_monitoring(true)
	if is_node_ready():
		_show_voice_state()
		_rebuild_players()


func get_voice() -> VoiceClient:
	return _voice if _valid_voice() else null


## Puts the keyboard on the first control (when the page opens).
func focus_first() -> void:
	_enabled.grab_focus()
	_scroll.scroll_vertical = 0


## Waiting for the next key press to become the push-to-talk key.
func is_capturing_key() -> bool:
	return _capturing


## The row for [param peer_id] (null if there is none).
func get_peer_row(peer_id: int) -> PeerRow:
	return _rows.get(peer_id)


func _process(delta: float) -> void:
	if _valid_voice() and _voice.is_available():
		_meter.update_level(_voice.get_input_level(), delta)
		_meter.set_mark(_voice.get_activation_level()
				if Settings.voice_mode == Settings.VoiceMode.OPEN_MIC else -1.0)
	else:
		_meter.clear()
		_meter.set_mark(-1.0)


func _input(event: InputEvent) -> void:
	# Only while capturing (see _start_capture): before the GUI and Main, so
	# the key neither presses a button nor closes the menu nor reaches the game.
	var key := event as InputEventKey
	if not _capturing or key == null:
		return
	get_viewport().set_input_as_handled()
	if not key.pressed or key.echo:
		return
	var code := key.physical_keycode if key.physical_keycode != KEY_NONE else key.keycode
	if code == KEY_ESCAPE or key.keycode == KEY_ESCAPE:
		_stop_capture()
		return
	if not Settings.is_valid_push_to_talk_key(code):
		var shown := key.keycode if key.keycode != KEY_NONE else code
		_show_key_message(TAKEN_TEXT % OS.get_keycode_string(shown))
		return
	Settings.push_to_talk_keycode = code
	_stop_capture()


func _unhandled_input(event: InputEvent) -> void:
	# Esc on this page goes back one step, not out of the whole menu (Main
	# would close it: this node sees the event first, being deeper in the tree).
	if _active and event.is_action_pressed(&"ui_cancel"):
		get_viewport().set_input_as_handled()
		_on_back_pressed()


func _valid_voice() -> bool:
	return _voice != null and is_instance_valid(_voice)


func _update_active() -> void:
	_set_active(is_inside_tree() and is_visible_in_tree())


## Shown: microphone open for the meter, values fresh. Hidden: all off.
func _set_active(active: bool) -> void:
	if active == _active:
		return
	_active = active
	set_process(active)
	set_process_unhandled_input(active)
	if _valid_voice():
		_voice.set_monitoring(active)
	if active:
		_fill_devices()
		_show_settings()
		_show_voice_state()
		_rebuild_players()
	else:
		_stop_capture()
		_meter.clear()


# --- Settings ---------------------------------------------------------------

## Every control shows the current Settings (without writing them back).
func _show_settings() -> void:
	if not is_node_ready():
		return
	_enabled.set_pressed_no_signal(Settings.voice_enabled)
	_mode.select(_mode.get_item_index(Settings.voice_mode))
	if not _capturing:
		_key_button.text = PlayerInput.key_label(Settings.PUSH_TO_TALK_ACTION)
	_gain.set_value_no_signal(Settings.mic_gain)
	_gain_value.text = "%d%%" % roundi(Settings.mic_gain * 100.0)
	_sensitivity.set_value_no_signal(Settings.voice_activation_sensitivity)
	_sensitivity_value.text = "%d%%" % roundi(Settings.voice_activation_sensitivity * 100.0)
	_volume.set_value_no_signal(Settings.voice_volume)
	_volume_value.text = "%d%%" % roundi(Settings.voice_volume * 100.0)
	if _selected_device() != Settings.voice_input_device:
		_fill_devices()
	var push_to_talk := Settings.voice_mode == Settings.VoiceMode.PUSH_TO_TALK
	_key_button.disabled = not push_to_talk
	_key_row.modulate.a = 1.0 if push_to_talk else INACTIVE_ALPHA
	if not push_to_talk:
		_stop_capture()
	_sensitivity.editable = not push_to_talk
	_sensitivity_row.modulate.a = INACTIVE_ALPHA if push_to_talk else 1.0
	_show_voice_state()


func _on_enabled_toggled(on: bool) -> void:
	Settings.voice_enabled = on


func _on_mode_selected(index: int) -> void:
	Settings.voice_mode = _mode.get_item_id(index) as Settings.VoiceMode


# --- Push-to-talk key ---------------------------------------------------------

func _on_key_button_pressed() -> void:
	if _capturing:
		_stop_capture()  # a second click cancels
	else:
		_start_capture()


func _start_capture() -> void:
	_capturing = true
	set_process_input(true)
	_key_button.text = CAPTURE_TEXT
	_show_key_message(CAPTURE_HINT)


func _stop_capture() -> void:
	if not _capturing:
		return
	_capturing = false
	set_process_input(false)
	_key_button.text = PlayerInput.key_label(Settings.PUSH_TO_TALK_ACTION)
	_show_key_message("")


func _show_key_message(text: String) -> void:
	_key_message.text = text
	_key_message.visible = not text.is_empty()


# --- Input device -------------------------------------------------------------

## Lists the microphones AudioServer knows, plus the saved one if it isn't
## connected (selected, marked, and noted: the default is used meanwhile).
func _fill_devices() -> void:
	_device.clear()
	var wanted := Settings.voice_input_device
	var devices := AudioServer.get_input_device_list()
	if not Settings.DEFAULT_INPUT_DEVICE in devices:
		devices.insert(0, Settings.DEFAULT_INPUT_DEVICE)
	var missing := not wanted in devices
	if missing:
		devices.append(wanted)
	for device in devices:
		var text := DEFAULT_DEVICE_TEXT if device == Settings.DEFAULT_INPUT_DEVICE else device
		if missing and device == wanted:
			text += MISSING_DEVICE_SUFFIX
		_device.add_item(text)
		_device.set_item_metadata(_device.item_count - 1, device)
		_device.set_item_tooltip(_device.item_count - 1, text)
		if device == wanted:
			_device.select(_device.item_count - 1)
	_device.tooltip_text = _device.get_item_text(_device.selected)
	_device_note.visible = missing


func _selected_device() -> String:
	if _device.selected < 0:
		return ""
	return str(_device.get_item_metadata(_device.selected))


func _on_device_selected(index: int) -> void:
	Settings.voice_input_device = str(_device.get_item_metadata(index))
	# The list may have changed since it was filled (a microphone plugged in).
	_fill_devices()


# --- Voice client state -------------------------------------------------------

## Status line, mic mute and the per-player controls follow the VoiceClient.
func _show_voice_state() -> void:
	if not is_node_ready():
		return
	var voice := get_voice()
	var status := ""
	if not Settings.voice_enabled:
		status = VOICE_OFF_TEXT
	elif voice == null:
		status = NO_SESSION_TEXT
	elif not voice.is_available():
		status = voice.get_unavailable_reason()
	_status.text = status
	_status.visible = not status.is_empty()
	_mute.disabled = voice == null
	_mute.set_pressed_no_signal(voice != null and voice.is_mic_muted())
	for row: PeerRow in _rows.values():
		_show_row(row)


func _on_mute_toggled(muted: bool) -> void:
	if _valid_voice():
		_voice.set_mic_muted(muted)


# --- Players ------------------------------------------------------------------

## One row per other player in the session, in roster order.
func _rebuild_players() -> void:
	if not is_node_ready():
		return
	for row: PeerRow in _rows.values():
		_players.remove_child(row)
		row.queue_free()
	_rows.clear()
	var own_id := multiplayer.get_unique_id() if multiplayer.has_multiplayer_peer() else 0
	for peer_id in Network.get_player_ids():
		if peer_id != own_id:
			_add_row(peer_id, Network.get_player_name(peer_id))
	_no_players.visible = _rows.is_empty()


func _add_row(peer_id: int, player_name: String) -> void:
	var row := PeerRow.new(peer_id, player_name)
	row.mute.toggled.connect(_on_peer_mute_toggled.bind(peer_id))
	row.volume.value_changed.connect(_on_peer_volume_changed.bind(peer_id))
	_rows[peer_id] = row
	_players.add_child(row)
	_show_row(row)


func _show_row(row: PeerRow) -> void:
	var voice := get_voice()
	row.mute.disabled = voice == null
	row.volume.editable = voice != null
	row.mute.set_pressed_no_signal(voice != null and voice.is_peer_muted(row.peer_id))
	row.show_volume(voice.get_peer_volume(row.peer_id) if voice != null else 1.0)
	row.show_speaking(voice != null and voice.is_peer_speaking(row.peer_id))


func _on_player_joined(_peer_id: int, _player_name: String) -> void:
	if _active:
		_rebuild_players()


func _on_player_left(_peer_id: int) -> void:
	if _active:
		_rebuild_players()


func _on_peer_mute_toggled(muted: bool, peer_id: int) -> void:
	if _valid_voice():
		_voice.set_peer_muted(peer_id, muted)


func _on_peer_volume_changed(value: float, peer_id: int) -> void:
	if _valid_voice():
		_voice.set_peer_volume(peer_id, value)
	var row := get_peer_row(peer_id)
	if row != null:
		row.show_volume(_voice.get_peer_volume(peer_id) if _valid_voice() else value)


func _on_speaking_changed(peer_id: int, speaking: bool) -> void:
	var row := get_peer_row(peer_id)
	if row != null:
		row.show_speaking(speaking)


func _on_back_pressed() -> void:
	_stop_capture()
	back_requested.emit()
