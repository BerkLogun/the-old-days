class_name ChatBox
extends Control
## The chat on screen: the last few lines in the bottom-left corner and, while
## open, a field to type in. Presentation only: it shows what a [ChatService]
## reports ([signal ChatService.message_added]) and hands typed lines to
## [method ChatService.submit]; the service decides what they become.
##
## Main opens it (the open_chat key) and switches the player's input off
## while it is open ([signal opened], [signal closed]). Enter sends and
## closes; Esc closes without sending (and is kept from the pause menu).
##
## Lines are a fixed pool of [member visible_lines] labels, reused oldest
## first. Each line fades out [member fade_delay] seconds after it arrived;
## while the chat is open every line shows in full.
##
## Player text is never parsed as BBCode: "[color=red]" shows as typed.

signal opened
signal closed

const NAME_COLOR := Color(1.0, 0.72, 0.42)
const TEXT_COLOR := Color(1.0, 0.95, 0.82)
const KIND_COLORS := {
	ChatMessage.Kind.SYSTEM: Color(0.9, 0.82, 0.45),
	ChatMessage.Kind.COMMAND_RESULT: Color(0.68, 0.86, 1.0),
	ChatMessage.Kind.COMMAND_ERROR: Color(1.0, 0.56, 0.5),
}
## Line metadata: when its message arrived (Time.get_ticks_msec).
const META_TIME := &"chat_time_ms"
## Line metadata: the Tween fading it out.
const META_TWEEN := &"chat_fade"

## How many lines are shown (the size of the label pool).
@export_range(1, 30) var visible_lines := 8
## Seconds a line stays fully visible before it starts fading.
@export var fade_delay := 10.0
## Seconds a line takes to fade out.
@export var fade_time := 2.0

var _chat: ChatService
var _open := false

@onready var _history: Control = %History
@onready var _lines: VBoxContainer = %Lines
@onready var _field: LineEdit = %Field


func _ready() -> void:
	_field.max_length = ChatService.MAX_MESSAGE_LENGTH
	_field.text_submitted.connect(_on_text_submitted)
	_field.focus_exited.connect(_on_focus_exited)
	for i in visible_lines:
		_lines.add_child(_make_line())
	_show_open_state()


## Shows [param chat]'s history and follows its new lines.
func bind_chat(chat: ChatService) -> void:
	if not is_node_ready():
		await ready
	if _chat != null and _chat.message_added.is_connected(_add_message):
		_chat.message_added.disconnect(_add_message)
	_chat = chat
	if chat == null:
		return
	chat.message_added.connect(_add_message)
	var history := chat.get_history()
	for message in history.slice(maxi(0, history.size() - visible_lines)):
		_add_message(message)


## Shows the field and takes the keyboard (Main switches gameplay input off).
func open() -> void:
	if _open:
		return
	_open = true
	_show_open_state()
	_focus_field()
	opened.emit()


## Hides the field, forgets what was typed, lets the lines fade again.
func close() -> void:
	if not _open:
		return
	_open = false
	_field.clear()
	_show_open_state()
	closed.emit()


func is_open() -> bool:
	return _open


## The line labels, oldest first (hidden ones have not been used yet).
func get_lines() -> Array[RichTextLabel]:
	var lines: Array[RichTextLabel] = []
	lines.assign(_lines.get_children())
	return lines


func _input(event: InputEvent) -> void:
	# Before the GUI and Main see it: Esc closes the chat, not the game.
	# (Only called while the chat is open: see _show_open_state.)
	if _open and event.is_action_pressed(&"ui_cancel"):
		get_viewport().set_input_as_handled()
		close()


func _make_line() -> RichTextLabel:
	var line := RichTextLabel.new()
	line.bbcode_enabled = false
	line.fit_content = true
	line.scroll_active = false
	line.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.focus_mode = Control.FOCUS_NONE
	line.visible = false
	return line


## Reuses the oldest line for [param message] and puts it at the bottom.
func _add_message(message: ChatMessage) -> void:
	var line := _lines.get_child(0) as RichTextLabel
	_lines.move_child(line, -1)
	_write(line, message)
	line.set_meta(META_TIME, message.time_ms)
	line.visible = true
	_show_line(line)


func _write(line: RichTextLabel, message: ChatMessage) -> void:
	line.clear()
	if message.kind == ChatMessage.Kind.PLAYER:
		line.push_color(NAME_COLOR)
		line.add_text(message.sender_name + ": ")
		line.pop()
		line.push_color(TEXT_COLOR)
	else:
		line.push_color(KIND_COLORS.get(message.kind, TEXT_COLOR))
	line.add_text(message.text)
	line.pop()


func _show_open_state() -> void:
	set_process_input(_open)
	_field.visible = _open
	if not _open:
		_field.release_focus()
	# The faint panel behind the lines shows only while open.
	_history.self_modulate.a = 1.0 if _open else 0.0
	for line in get_lines():
		if line.visible:
			_show_line(line)


## Full while open; otherwise fades out according to the line's age.
func _show_line(line: RichTextLabel) -> void:
	if line.has_meta(META_TWEEN):
		(line.get_meta(META_TWEEN) as Tween).kill()
	line.modulate.a = 1.0
	if _open:
		return
	var age := (Time.get_ticks_msec() - int(line.get_meta(META_TIME, 0))) / 1000.0
	var tween := line.create_tween()
	tween.tween_interval(maxf(0.0, fade_delay - age))
	tween.tween_property(line, "modulate:a", 0.0, fade_time)
	line.set_meta(META_TWEEN, tween)


func _on_text_submitted(text: String) -> void:
	# The field accepts this Enter, so it does not reach Main to reopen the chat.
	if _chat != null and not text.strip_edges().is_empty():
		_chat.submit(text)
	close()


func _focus_field() -> void:
	# Not after leaving the tree (the world being unloaded takes focus too).
	if _open and is_inside_tree():
		_field.grab_focus()
		_field.edit()


func _on_focus_exited() -> void:
	# A stray click while typing must not leave the chat open without a field.
	if _open:
		_focus_field.call_deferred()
