extends LocalTest
## The chat box on screen and Main's input switching around it, driven by
## real key events: Enter opens it, typing + Enter sends, Esc closes without
## reaching the pause menu, the player can't walk while typing, lines are a
## fixed pool, fade, and show player text without BBCode.

## Not LocalTest.TEST_PORT: other test runs may use that one meanwhile.
const PORT := 7821

var _main: Main
var _box: ChatBox
var _chat: ChatService
var _player: Player


func module_name() -> String:
	return "chat_ui"


func run() -> void:
	_main = (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(_main)
	await get_tree().process_frame
	_main._host("Tester", PORT)
	await get_tree().process_frame
	await physics_steps(30)  # let the player land
	_box = _main.get_chat_box()
	_chat = _main.get_world().get_chat()
	_player = _main.get_world().get_local_player()

	_test_setup()
	await _test_open_blocks_gameplay()
	await _test_send()
	await _test_empty_and_escape()
	await _test_pause_menu()
	await _test_commands_and_literal_text()
	await _test_pool()
	await _test_fade()
	await _test_unload()


func _test_setup() -> void:
	print("Chat box setup")
	check(_box != null and _chat != null, "Main made a chat box for the world's chat")
	check(not _main.is_chat_open() and not _field().visible, "chat starts closed, field hidden")
	var lines := _box.get_lines()
	check(lines.size() == _box.visible_lines and lines.all(func(l: RichTextLabel) -> bool: return not l.visible),
			"%d pooled lines, none used yet" % lines.size())
	check(_field().max_length == ChatService.MAX_MESSAGE_LENGTH, "field takes at most %d characters" % ChatService.MAX_MESSAGE_LENGTH)
	var blocking := _controls(_box).filter(func(c: Control) -> bool:
		return c != _field() and c.mouse_filter != Control.MOUSE_FILTER_IGNORE)
	check(blocking.is_empty(), "nothing but the field takes mouse clicks (%s)" % str(blocking))
	var hud_message := (get_tree().get_first_node_in_group(Hud.GROUP) as Hud).get_node("Message") as Control
	var history := _box.get_node("%History") as Control
	check(history.get_global_rect().end.y <= hud_message.get_global_rect().position.y
			and _field().get_global_rect().end.y <= hud_message.get_global_rect().position.y,
			"chat sits above the HUD's message and hint lines")


func _test_open_blocks_gameplay() -> void:
	print("Enter opens the chat; no walking while typing")
	var before := _chat.get_history().size()
	await _tap(KEY_ENTER)
	check(_main.is_chat_open() and _field().visible, "Enter opens the chat")
	check(_field().has_focus() and _field().is_editing(), "the field has the keyboard")
	check(not _player.get_input().enabled, "player input is off while typing")
	check(_field().text.is_empty() and _chat.get_history().size() == before and _main.is_chat_open(),
			"the Enter that opened it sent nothing")
	var walked := await _walk()
	check(walked < 0.01, "holding W doesn't walk while the chat is open (%.2f m)" % walked)
	var ground_y := _player.global_position.y
	Input.action_press(&"jump")
	await physics_steps(10)
	var rise := _player.global_position.y - ground_y
	Input.action_release(&"jump")
	await physics_steps(60)  # land again if it did jump
	check(rise < 0.01, "no jump while typing (rose %.2f m)" % rise)


func _test_send() -> void:
	print("Typing and Enter sends")
	await _type("hi all")
	check(_field().text == "hi all", "typed keys go into the field (\"%s\")" % _field().text)
	await _tap(KEY_ENTER)
	var last := _last_message()
	check(last != null and last.kind == ChatMessage.Kind.PLAYER and last.sender_name == "Tester"
			and last.text == "hi all", "Enter sends a player message from Tester")
	check(_newest_line().get_parsed_text() == "Tester: hi all", "the box shows \"Tester: hi all\"")
	await get_tree().process_frame
	check(not _main.is_chat_open() and not _field().visible, "sending closes the chat (and doesn't reopen it)")
	check(_player.get_input().enabled, "player input is back")
	var walked := await _walk()
	check(walked > 0.3, "holding W walks again after closing (%.2f m)" % walked)


func _test_empty_and_escape() -> void:
	print("Empty Enter and Esc")
	var before := _chat.get_history().size()
	await _tap(KEY_ENTER)
	await _tap(KEY_ENTER)
	check(not _main.is_chat_open() and _chat.get_history().size() == before, "Enter on an empty field just closes")
	check(_player.get_input().enabled, "input back after the empty Enter")

	await _tap(KEY_ENTER)
	await _type("abc")
	await _tap(KEY_ESCAPE)
	check(not _main.is_chat_open(), "Esc closes the chat")
	check(not _main.is_pause_menu_open(), "that Esc doesn't open the pause menu")
	check(_chat.get_history().size() == before and _field().text.is_empty(), "nothing sent, typed text dropped")
	check(_player.get_input().enabled, "input back after Esc")


func _test_pause_menu() -> void:
	print("Pause menu and chat")
	await _tap(KEY_ESCAPE)
	check(_main.is_pause_menu_open(), "Esc with the chat closed still opens the pause menu")
	# The pause menu's focused Resume button takes the Enter (ui_accept).
	await _tap(KEY_ENTER)
	check(not _main.is_chat_open(), "Enter doesn't open the chat behind the pause menu")
	check(not _main.is_pause_menu_open() and _player.get_input().enabled,
			"that Enter pressed Resume instead: menu closed, input back")
	await _tap(KEY_ESCAPE)
	# Nothing focused in the menu: the Enter reaches Main, which must not
	# open the chat while the menu is up.
	get_viewport().gui_release_focus()
	await _tap(KEY_ENTER)
	check(_main.is_pause_menu_open() and not _main.is_chat_open(),
			"Main doesn't open the chat while the pause menu is open")
	await _tap(KEY_ESCAPE)
	check(not _main.is_pause_menu_open() and not _main.is_chat_open() and _player.get_input().enabled,
			"Esc opens and closes the pause menu again, input back")
	await _tap(KEY_ENTER)
	_main.open_pause_menu()
	await get_tree().process_frame
	check(_main.is_pause_menu_open() and not _main.is_chat_open() and not _field().has_focus(),
			"opening the pause menu closes the chat and frees the keyboard")
	_main.close_pause_menu()
	check(_player.get_input().enabled, "input back after that menu closes")


func _test_commands_and_literal_text() -> void:
	print("Commands and literal text")
	await _send("/help")
	var last := _last_message()
	check(last != null and last.kind == ChatMessage.Kind.COMMAND_RESULT and last.text.contains("/help"),
			"/help answers with a command result listing /help")
	var help_line := _newest_line()
	check(help_line.get_parsed_text() == last.text and help_line.get_line_count() >= 2,
			"its lines show as separate lines (%d)" % help_line.get_line_count())
	await _send("/nope")
	last = _last_message()
	check(last.kind == ChatMessage.Kind.COMMAND_ERROR and last.text == ChatCommandRegistry.UNKNOWN_TEXT,
			"an unknown command is an error")
	check(_newest_line().get_parsed_text() == "Unknown command. Use /help to see available commands.",
			"the box shows the unknown-command text")
	await _send("[color=red]x")
	check(_newest_line().get_parsed_text() == "Tester: [color=red]x", "BBCode typed by a player shows literally")
	check(not _main.is_chat_open() and _player.get_input().enabled, "chat closed after sending")


func _test_pool() -> void:
	print("Line pool")
	for i in 12:
		_chat.submit("line %d" % i)
	await get_tree().process_frame
	var lines := _box.get_lines()
	var shown := lines.filter(func(l: RichTextLabel) -> bool: return l.visible)
	check(lines.size() == _box.visible_lines and shown.size() == _box.visible_lines,
			"still %d line nodes, %d shown" % [lines.size(), shown.size()])
	var in_order := true
	for i in lines.size():
		in_order = in_order and lines[i].get_parsed_text() == "Tester: line %d" % (12 - lines.size() + i)
	check(in_order and _newest_line().get_parsed_text() == "Tester: line 11", "oldest at the top, newest last")


func _test_fade() -> void:
	print("Fading")
	check(_newest_line().modulate.a > 0.99, "a new line is fully visible")
	_box.fade_delay = 0.05
	_box.fade_time = 0.05
	await _tap(KEY_ENTER)
	await _tap(KEY_ESCAPE)  # closing restarts every line's fade with the new times
	await seconds(0.4)
	check(_box.get_lines().all(func(l: RichTextLabel) -> bool: return l.modulate.a < 0.05), "old lines fade out")
	await _tap(KEY_ENTER)
	check(_box.get_lines().all(func(l: RichTextLabel) -> bool: return is_equal_approx(l.modulate.a, 1.0)),
			"opening the chat shows every line again")
	check(is_equal_approx((_box.get_node("%History") as Control).self_modulate.a, 1.0), "with a panel behind them")
	await seconds(0.3)
	check(_box.get_lines().all(func(l: RichTextLabel) -> bool: return is_equal_approx(l.modulate.a, 1.0)),
			"and they don't fade while it is open")
	await _tap(KEY_ESCAPE)
	await seconds(0.4)
	check(_box.get_lines().all(func(l: RichTextLabel) -> bool: return l.modulate.a < 0.05), "closing lets them fade again")
	_chat.submit("fresh")
	await get_tree().process_frame
	check(_newest_line().modulate.a > 0.5, "a new line shows while the old ones stay faded")


func _test_unload() -> void:
	print("Chat box goes with the world")
	await _tap(KEY_ENTER)
	_main.leave_session()
	await get_tree().process_frame
	check(_main.get_chat_box() == null and not is_instance_valid(_box), "leaving frees the chat box")
	check(Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, "mouse free in the menu after leaving with the chat open")
	await end_session(_main)


# --- Helpers ------------------------------------------------------------------

func _field() -> LineEdit:
	return _box.get_node("%Field") as LineEdit


func _last_message() -> ChatMessage:
	var history := _chat.get_history()
	return history.back() if not history.is_empty() else null


func _newest_line() -> RichTextLabel:
	return _box.get_lines().back()


## Opens the chat, types [param text] into the field and presses Enter.
func _send(text: String) -> void:
	await _tap(KEY_ENTER)
	_field().text = text
	await _tap(KEY_ENTER)


## Holds W for 30 physics frames; how far the player walked (m, ground plane).
func _walk() -> float:
	var before := _player.global_position
	Input.action_press(&"move_forward")
	await physics_steps(30)
	Input.action_release(&"move_forward")
	var after := _player.global_position
	return Vector2(after.x - before.x, after.z - before.z).length()


func _tap(keycode: Key, unicode := 0) -> void:
	_key(keycode, true, unicode)
	_key(keycode, false, unicode)
	await get_tree().process_frame
	await get_tree().process_frame


func _type(text: String) -> void:
	for c in text:
		var code := OS.find_keycode_from_string(c.to_upper()) if c != " " else KEY_SPACE
		_key(code, true, c.unicode_at(0))
		_key(code, false, c.unicode_at(0))
	await get_tree().process_frame
	await get_tree().process_frame


func _key(keycode: Key, pressed: bool, unicode := 0) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.physical_keycode = keycode
	event.unicode = unicode if pressed else 0
	event.pressed = pressed
	Input.parse_input_event(event)


func _controls(node: Node) -> Array[Control]:
	var found: Array[Control] = []
	if node is Control:
		found.append(node)
	for child in node.get_children():
		found.append_array(_controls(child))
	return found
