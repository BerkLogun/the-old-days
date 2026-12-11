extends Node
## Player preferences that outlive a session (autoload "Settings", the second
## and last autoload next to Network). Anyone may read them; the pause menu
## changes them. Saved to [constant PATH] when the menu closes, not on every
## change, so dragging a slider doesn't write the file sixty times a second.
##
## Holds preferences only, never game state (that belongs to the session and,
## later, to persistence).

signal changed

const PATH := "user://settings.cfg"
const DEFAULT_PORT := 7777
const MIN_MOUSE_SENSITIVITY := 0.2
const MAX_MOUSE_SENSITIVITY := 3.0

## How the microphone is switched on (see docs/VOICE.md).
enum VoiceMode { PUSH_TO_TALK, OPEN_MIC }

## Input action held to talk in push-to-talk mode; its key is
## [member push_to_talk_keycode].
const PUSH_TO_TALK_ACTION := &"push_to_talk"
const DEFAULT_PUSH_TO_TALK_KEY := KEY_V
## AudioServer's name for "whatever the system uses".
const DEFAULT_INPUT_DEVICE := "Default"
const MAX_VOICE_VOLUME := 1.0
const MAX_MIC_GAIN := 2.0
## Actions whose keys push-to-talk may not take (it would fire both).
const RESERVED_ACTIONS: Array[StringName] = [&"move_forward", &"move_back", &"move_left",
		&"move_right", &"jump", &"sprint", &"item_slot_1", &"item_slot_2", &"drop_item",
		&"interact", &"open_chat"]

## Multiplies the base look speed (PlayerInput.LOOK_RADIANS_PER_PIXEL). 1 = default.
var mouse_sensitivity := 1.0:
	set(value):
		value = clampf(value, MIN_MOUSE_SENSITIVITY, MAX_MOUSE_SENSITIVITY)
		if not is_equal_approx(value, mouse_sensitivity):
			mouse_sensitivity = value
			changed.emit()

## Overall volume, 0..1 (linear), applied to the Master bus.
var master_volume := 1.0:
	set(value):
		value = clampf(value, 0.0, 1.0)
		if not is_equal_approx(value, master_volume):
			master_volume = value
			_apply_volume()
			changed.emit()

## Voice chat on at all: off means no microphone, no sending and nothing
## received (the server stops forwarding voice to this player).
var voice_enabled := true:
	set(value):
		if value != voice_enabled:
			voice_enabled = value
			changed.emit()

## Push-to-talk or open mic ([enum VoiceMode]).
var voice_mode := VoiceMode.PUSH_TO_TALK:
	set(value):
		value = clampi(value, VoiceMode.PUSH_TO_TALK, VoiceMode.OPEN_MIC) as VoiceMode
		if value != voice_mode:
			voice_mode = value
			changed.emit()

## Physical keycode held to talk. Only keys no other action uses are taken
## (see [method is_valid_push_to_talk_key]); anything else is ignored.
var push_to_talk_keycode: int = DEFAULT_PUSH_TO_TALK_KEY:
	set(value):
		if value != push_to_talk_keycode and is_valid_push_to_talk_key(value):
			push_to_talk_keycode = value
			_apply_push_to_talk_key()
			changed.emit()

## Microphone, by AudioServer's device name. A device that isn't connected
## (any more) means the default one; the saved name is kept so it is used
## again when it comes back.
var voice_input_device := DEFAULT_INPUT_DEVICE:
	set(value):
		value = value.strip_edges()
		if value.is_empty():
			value = DEFAULT_INPUT_DEVICE
		if value != voice_input_device:
			voice_input_device = value
			changed.emit()

## Other players' voices, 0..1 (linear), applied to the Voice bus.
var voice_volume := 1.0:
	set(value):
		value = clampf(value, 0.0, MAX_VOICE_VOLUME)
		if not is_equal_approx(value, voice_volume):
			voice_volume = value
			_apply_voice_volume()
			changed.emit()

## Microphone input level: a gain on our own voice before it is sent, 0..2.
var mic_gain := 1.0:
	set(value):
		value = clampf(value, 0.0, MAX_MIC_GAIN)
		if not is_equal_approx(value, mic_gain):
			mic_gain = value
			changed.emit()

## Open-mic sensitivity, 0..1: higher picks up quieter speech (the threshold
## is mapped by VoiceConfig.VAD_MIN_DB / VAD_MAX_DB).
var voice_activation_sensitivity := 0.6:
	set(value):
		value = clampf(value, 0.0, 1.0)
		if not is_equal_approx(value, voice_activation_sensitivity):
			voice_activation_sensitivity = value
			changed.emit()

## Main menu: the name last played with, and the address and port last typed
## by hand (the server list itself is not a setting, see ServerList).
var last_player_name := ""
var last_address := ""
var last_port := DEFAULT_PORT

## Where load()/save() read and write. Tests point this somewhere else so they
## never touch the player's own file.
var path := PATH


func _ready() -> void:
	load_from_disk()


## Reads [member path]; missing file or keys keep their defaults.
func load_from_disk() -> void:
	var file := ConfigFile.new()
	if file.load(path) == OK:
		mouse_sensitivity = file.get_value("input", "mouse_sensitivity", 1.0)
		master_volume = file.get_value("audio", "master_volume", 1.0)
		_load_voice(file)
		_load_menu(file)
	_apply_volume()
	_apply_voice_volume()
	_apply_push_to_talk_key()


func save() -> Error:
	var file := ConfigFile.new()
	file.set_value("input", "mouse_sensitivity", mouse_sensitivity)
	file.set_value("audio", "master_volume", master_volume)
	file.set_value("voice", "enabled", voice_enabled)
	file.set_value("voice", "mode", "open_mic" if voice_mode == VoiceMode.OPEN_MIC else "push_to_talk")
	file.set_value("voice", "push_to_talk_key", OS.get_keycode_string(push_to_talk_keycode))
	file.set_value("voice", "input_device", voice_input_device)
	file.set_value("voice", "volume", voice_volume)
	file.set_value("voice", "mic_gain", mic_gain)
	file.set_value("voice", "activation_sensitivity", voice_activation_sensitivity)
	file.set_value("menu", "player_name", last_player_name)
	file.set_value("menu", "address", last_address)
	file.set_value("menu", "port", last_port)
	var error := file.save(path)
	if error != OK:
		push_warning("Could not save settings to %s (%s)." % [path, error_string(error)])
	return error


## Back to defaults (does not save).
func reset() -> void:
	mouse_sensitivity = 1.0
	master_volume = 1.0
	voice_enabled = true
	voice_mode = VoiceMode.PUSH_TO_TALK
	push_to_talk_keycode = DEFAULT_PUSH_TO_TALK_KEY
	voice_input_device = DEFAULT_INPUT_DEVICE
	voice_volume = 1.0
	mic_gain = 1.0
	voice_activation_sensitivity = 0.6
	last_player_name = ""
	last_address = ""
	last_port = DEFAULT_PORT


## True if [param keycode] (a physical keycode) may be the push-to-talk key:
## a real key that isn't Esc and that no gameplay action already uses.
static func is_valid_push_to_talk_key(keycode: int) -> bool:
	if keycode == KEY_NONE or keycode == KEY_ESCAPE or keycode == KEY_UNKNOWN:
		return false
	if OS.get_keycode_string(keycode).is_empty():
		return false
	for action in RESERVED_ACTIONS:
		if not InputMap.has_action(action):
			continue
		for event in InputMap.action_get_events(action):
			var key := event as InputEventKey
			if key != null and (key.physical_keycode == keycode or key.keycode == keycode):
				return false
	return true


## The microphone to open: the chosen one if it is connected, else the
## default (the choice itself is kept for when it comes back).
func get_available_input_device() -> String:
	if voice_input_device in AudioServer.get_input_device_list():
		return voice_input_device
	return DEFAULT_INPUT_DEVICE

## Reads the [voice] section. Every value is checked; a wrong one (bad type,
## unknown mode or key) keeps the default instead of failing the rest.
func _load_voice(file: ConfigFile) -> void:
	var enabled: Variant = file.get_value("voice", "enabled", true)
	if enabled is bool:
		voice_enabled = enabled
	var mode: Variant = file.get_value("voice", "mode", "push_to_talk")
	if mode is String and mode in ["push_to_talk", "open_mic"]:
		voice_mode = VoiceMode.OPEN_MIC if mode == "open_mic" else VoiceMode.PUSH_TO_TALK
	var key: Variant = file.get_value("voice", "push_to_talk_key", "")
	if key is String and not key.is_empty():
		var keycode := OS.find_keycode_from_string(key)
		if is_valid_push_to_talk_key(keycode):
			push_to_talk_keycode = keycode
	var device: Variant = file.get_value("voice", "input_device", DEFAULT_INPUT_DEVICE)
	if device is String:
		voice_input_device = device
	for entry: Array in [["volume", "voice_volume"], ["mic_gain", "mic_gain"],
			["activation_sensitivity", "voice_activation_sensitivity"]]:
		var number: Variant = file.get_value("voice", entry[0], get(entry[1]))
		if number is float or number is int:
			set(entry[1], float(number))


## Reads the [menu] section; a value of the wrong kind keeps the default.
func _load_menu(file: ConfigFile) -> void:
	var player_name: Variant = file.get_value("menu", "player_name", "")
	if player_name is String:
		last_player_name = NetworkSession.sanitize_player_name(player_name)
	var address: Variant = file.get_value("menu", "address", "")
	if address is String and not (address as String).strip_edges().contains(" "):
		last_address = (address as String).strip_edges()
	var port: Variant = file.get_value("menu", "port", DEFAULT_PORT)
	if port is int and port >= ServerList.MIN_PORT and port <= ServerList.MAX_PORT:
		last_port = port


func _apply_voice_volume() -> void:
	var bus := AudioServer.get_bus_index(AudioBuses.VOICE)
	if bus < 0:
		return
	AudioServer.set_bus_volume_db(bus, linear_to_db(voice_volume))
	AudioServer.set_bus_mute(bus, voice_volume <= 0.0)


## Points the push-to-talk action at the chosen key.
func _apply_push_to_talk_key() -> void:
	if not InputMap.has_action(PUSH_TO_TALK_ACTION):
		InputMap.add_action(PUSH_TO_TALK_ACTION)
	InputMap.action_erase_events(PUSH_TO_TALK_ACTION)
	var event := InputEventKey.new()
	event.physical_keycode = push_to_talk_keycode as Key
	InputMap.action_add_event(PUSH_TO_TALK_ACTION, event)


func _apply_volume() -> void:
	var bus := AudioServer.get_bus_index(AudioBuses.MASTER)
	AudioServer.set_bus_volume_db(bus, linear_to_db(master_volume))
	AudioServer.set_bus_mute(bus, master_volume <= 0.0)
