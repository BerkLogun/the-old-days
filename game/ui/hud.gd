class_name Hud
extends Control
## In-game overlay: crosshair, what the keys do right now, what the interact
## key does with the thing under the crosshair, and short messages
## ("No lighter."). Shown while the local player exists.
##
## The HUD follows the local player (Main calls [method bind_player] when the
## World reports it) and only listens: gameplay code never calls the HUD.
##
## Top right: the local microphone state for voice chat ([method bind_voice]),
## quiet while idle and highlighted while this player is being heard.

const GROUP := "hud"
const MESSAGE_TIME := 2.0
const NOT_LOOKING_HINT := "Click to look around"
const VOICE_OFF_TEXT := "VOICE OFF"
const MIC_MUTED_TEXT := "MIC MUTED"
const OPEN_MIC_TEXT := "OPEN MIC"
const TALKING_TEXT := "TALKING"
const PUSH_TO_TALK_TEXT := "PUSH %s TO TALK"
## Longer unavailable reasons are cut: the corner is not the place to explain
## (the Voice page of the pause menu shows the whole text).
const MAX_REASON_LENGTH := 48

## Mic state while idle (the same look as the session line).
@export var idle_voice_text: LabelSettings
## Mic state while transmitting: warm and a little larger.
@export var talking_voice_text: LabelSettings
## Mic state while the microphone is muted.
@export var muted_voice_text: LabelSettings

@onready var _crosshair: Control = $Crosshair
@onready var _hint: Label = $Hint
@onready var _prompt: Label = $Prompt
@onready var _message: Label = $Message
@onready var _session_info: Label = $SessionInfo
@onready var _voice_state: Control = $VoiceState
@onready var _talk_dot: Control = $VoiceState/TalkDot
@onready var _mic_state: Label = $VoiceState/MicState

var _message_timer: SceneTreeTimer
var _player: Player
var _item_hint := ""
var _voice: VoiceClient


func _enter_tree() -> void:
	add_to_group(GROUP)


func _ready() -> void:
	visible = false
	_message.text = ""
	_prompt.text = ""
	# The key, the mode or voice on/off may change in the pause menu.
	Settings.changed.connect(_show_voice_state)
	_show_voice_state()


## Starts following [param player]'s controls (null: hide the HUD).
func bind_player(player: Player) -> void:
	if is_instance_valid(_player) and _player != player:
		_disconnect(_player)
	_player = player
	visible = player != null
	if player == null:
		set_prompt("")
		return
	var input := player.get_input()
	var controls := player.get_controls()
	var interactor := player.get_interactor()
	input.looking_changed.connect(_on_looking_changed)
	controls.hint_changed.connect(_on_item_hint_changed)
	controls.refused.connect(flash)
	controls.notified.connect(flash)
	interactor.prompt_changed.connect(set_prompt)
	interactor.refused.connect(flash)
	_item_hint = controls.hint_text()
	set_prompt(interactor.get_prompt())
	_on_looking_changed(input.is_looking())


## The player the HUD follows (null if none).
func get_player() -> Player:
	return _player


## The key hints line.
func set_hint(text: String) -> void:
	_hint.text = text


func get_hint() -> String:
	return _hint.text


## The line under the crosshair: what E does with what you look at ("" for none).
func set_prompt(text: String) -> void:
	if _prompt.text != text:
		_prompt.text = text


func get_prompt() -> String:
	return _prompt.text


## Shows [param text] briefly above the hints.
func flash(text: String) -> void:
	_message.text = text
	_message_timer = get_tree().create_timer(MESSAGE_TIME)
	_message_timer.timeout.connect(_clear_message.bind(_message_timer))


func get_message() -> String:
	return _message.text


## A line in the corner about the session (e.g. the host's LAN address).
func set_session_info(text: String) -> void:
	_session_info.text = text


func get_session_info() -> String:
	return _session_info.text


func set_crosshair_visible(shown: bool) -> void:
	_crosshair.visible = shown


func _on_looking_changed(looking: bool) -> void:
	set_crosshair_visible(looking)
	set_hint(_item_hint if looking else NOT_LOOKING_HINT)


func _on_item_hint_changed(hint: String) -> void:
	_item_hint = hint
	_on_looking_changed(_player.get_input().is_looking())


func _disconnect(player: Player) -> void:
	var input := player.get_input()
	var controls := player.get_controls()
	var interactor := player.get_interactor()
	if input != null and input.looking_changed.is_connected(_on_looking_changed):
		input.looking_changed.disconnect(_on_looking_changed)
	if controls != null and controls.hint_changed.is_connected(_on_item_hint_changed):
		controls.hint_changed.disconnect(_on_item_hint_changed)
		controls.refused.disconnect(flash)
		controls.notified.disconnect(flash)
	if interactor != null and interactor.prompt_changed.is_connected(set_prompt):
		interactor.prompt_changed.disconnect(set_prompt)
		interactor.refused.disconnect(flash)


func _clear_message(timer: SceneTreeTimer) -> void:
	# Only the latest message's timer clears it.
	if timer == _message_timer:
		_message.text = ""


## Shows the local microphone state of [param voice] (null: no voice chat,
## e.g. no world: the indicator is hidden).
func bind_voice(voice: VoiceClient) -> void:
	if _voice != null and is_instance_valid(_voice) and _voice.state_changed.is_connected(_show_voice_state):
		_voice.state_changed.disconnect(_show_voice_state)
	_voice = voice
	if voice != null:
		voice.state_changed.connect(_show_voice_state)
	_show_voice_state()


## The mic state text ("" while hidden).
func get_voice_state_text() -> String:
	return _mic_state.text if _voice_state.visible else ""


## True while the indicator shows that this player is being heard.
func is_showing_talking() -> bool:
	return _voice_state.visible and _talk_dot.visible


## Recomputes the indicator; only touches the labels when something changed
## (it runs on state and settings changes, never per frame).
func _show_voice_state() -> void:
	if not is_node_ready():
		return
	var voice := _voice if _voice != null and is_instance_valid(_voice) else null
	var text := ""
	var style := idle_voice_text
	var talking := false
	if voice == null:
		pass
	elif not Settings.voice_enabled:
		text = VOICE_OFF_TEXT
	elif not voice.is_available():
		text = voice.get_unavailable_reason()
		if text.length() > MAX_REASON_LENGTH:
			text = text.left(MAX_REASON_LENGTH - 1).strip_edges() + "…"
	elif voice.is_mic_muted():
		text = MIC_MUTED_TEXT
		style = muted_voice_text
	elif voice.is_transmitting():
		text = TALKING_TEXT
		style = talking_voice_text
		talking = true
	elif Settings.voice_mode == Settings.VoiceMode.PUSH_TO_TALK:
		text = PUSH_TO_TALK_TEXT % PlayerInput.key_label(Settings.PUSH_TO_TALK_ACTION).to_upper()
	else:
		text = OPEN_MIC_TEXT
	_voice_state.visible = voice != null
	if _mic_state.text != text:
		_mic_state.text = text
	if _mic_state.label_settings != style:
		_mic_state.label_settings = style
	_talk_dot.visible = talking
