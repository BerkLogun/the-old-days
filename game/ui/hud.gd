class_name Hud
extends Control
## In-game overlay: crosshair, what the keys do right now, what E does with
## the thing under the crosshair, and short messages ("No lighter."). Shown while the local player exists.

const GROUP := "hud"
const MESSAGE_TIME := 2.0

@onready var _crosshair: Control = $Crosshair
@onready var _hint: Label = $Hint
@onready var _prompt: Label = $Prompt
@onready var _message: Label = $Message
@onready var _session_info: Label = $SessionInfo

var _message_timer: SceneTreeTimer


func _enter_tree() -> void:
	add_to_group(GROUP)


func _ready() -> void:
	visible = false
	_message.text = ""
	_prompt.text = ""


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


func _clear_message(timer: SceneTreeTimer) -> void:
	# Only the latest message's timer clears it.
	if timer == _message_timer:
		_message.text = ""
