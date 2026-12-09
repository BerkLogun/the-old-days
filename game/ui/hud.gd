class_name Hud
extends Control
## In-game overlay: crosshair, what the keys do right now, what the interact
## key does with the thing under the crosshair, and short messages
## ("No lighter."). Shown while the local player exists.
##
## The HUD follows the local player (Main calls [method bind_player] when the
## World reports it) and only listens: gameplay code never calls the HUD.

const GROUP := "hud"
const MESSAGE_TIME := 2.0
const NOT_LOOKING_HINT := "Click to look around"

@onready var _crosshair: Control = $Crosshair
@onready var _hint: Label = $Hint
@onready var _prompt: Label = $Prompt
@onready var _message: Label = $Message
@onready var _session_info: Label = $SessionInfo

var _message_timer: SceneTreeTimer
var _player: Player
var _item_hint := ""


func _enter_tree() -> void:
	add_to_group(GROUP)


func _ready() -> void:
	visible = false
	_message.text = ""
	_prompt.text = ""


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
	if interactor != null and interactor.prompt_changed.is_connected(set_prompt):
		interactor.prompt_changed.disconnect(set_prompt)
		interactor.refused.disconnect(flash)


func _clear_message(timer: SceneTreeTimer) -> void:
	# Only the latest message's timer clears it.
	if timer == _message_timer:
		_message.text = ""


## STUB (docs/VOICE.md): shows the local microphone state of [param voice]
## (null: no voice chat, e.g. no world). Filled in by the voice chat UI work.
func bind_voice(_voice: VoiceClient) -> void:
	pass
