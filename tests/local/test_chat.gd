extends LocalTest
## Chat core: the dispatcher (message or command), the command parser and
## registry, /help, and the server-authoritative paths on a listen host and a
## dedicated server. The chat box UI is tested in test_chat_ui.gd.

## Not TEST_PORT: other test runs may use that one at the same time.
const CHAT_PORT := 7822
const WORLD_SCENE := "res://game/world/world.tscn"

## Counts every error logged while it is added (engine and script errors).
class ErrorCounter extends Logger:
	var count := 0

	func _log_error(_function: String, _file: String, _line: int, _code: String, _rationale: String,
			_editor_notify: bool, _error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		count += 1

## Lines added to the chat under test since the last [method _clear_seen].
var _seen: Array[ChatMessage] = []


func module_name() -> String:
	return "chat"


func run() -> void:
	_test_parser()
	_test_registry()
	await _test_offline()
	await _test_listen_host()
	await _test_dedicated()


# --- Parser -------------------------------------------------------------------

func _test_parser() -> void:
	print("Chat parser")
	check(ChatCommandRegistry.is_command("/help") and ChatCommandRegistry.is_command("/"),
			"text starting with / is a command")
	check(not ChatCommandRegistry.is_command("hello /help") and not ChatCommandRegistry.is_command("a/b"),
			"a / later in the text is not a command")
	var parsed := ChatCommandRegistry.parse("/HeLp  a   b")
	check(parsed.name == "help", "name is lower-cased, without the slash")
	check(parsed.args == PackedStringArray(["a", "b"]), "args split on runs of spaces")
	check(parsed.raw_args == "a   b", "raw_args keeps the text after the name as typed")
	var bare := ChatCommandRegistry.parse("/help")
	check(bare.name == "help" and bare.args.is_empty() and bare.raw_args == "", "no args")
	check(ChatCommandRegistry.parse("/").name == "", "/ alone has no name")
	var tab := ChatCommandRegistry.parse("/me\twaves")
	check(tab.name == "me" and tab.raw_args == "waves", "a tab also ends the name")


# --- Registry -----------------------------------------------------------------

func _test_registry() -> void:
	print("Chat command registry")
	var registry := ChatCommandRegistry.new()
	var calls: Array[ChatCommand.Call] = []
	var echo := func(call: ChatCommand.Call) -> ChatCommand.Result:
		calls.append(call)
		return ChatCommand.ok("echo " + call.raw_args)

	var ping := ChatCommand.new("Ping", "Answers pong.", echo)
	check(ping.name == "ping" and ping.usage == "/ping", "name lower-cased; usage defaults to /name")
	check(registry.register(ping), "registers a command")
	check(registry.find("ping") == ping and registry.find("PING") == ping, "find is case-insensitive")
	check(registry.find("nope") == null, "find of an unknown name is null")
	check(not registry.register(ChatCommand.new("ping", "Other.", echo)), "a duplicate name is refused")
	check(registry.find("ping") == ping and registry.find("ping").description == "Answers pong.",
			"the first command is kept after a refused duplicate")
	for bad_name: String in ["", "two words", "/slash", "dot.ted", "ümlaut"]:
		check(not registry.register(ChatCommand.new(bad_name, "Bad.", echo)),
				"invalid name refused: \"%s\"" % bad_name)
	check(not registry.register(ChatCommand.new("nohandler", "No handler.", Callable())),
			"a command without a handler is refused")
	check(not registry.register(null), "null is refused")

	var admin_cmd := ChatCommand.new("kick", "Kicks someone.", echo, "/kick <name>") \
			.takes_args(1, 1).needs(ChatCommand.Permission.ADMIN).on_server()
	var server_cmd := ChatCommand.new("stop", "Stops the server.", echo).needs(ChatCommand.Permission.SERVER)
	var any_args := ChatCommand.new("me", "Acts.", echo, "/me <action>").takes_args(1, -1)
	check(admin_cmd.min_args == 1 and admin_cmd.max_args == 1 and admin_cmd.permission
			== ChatCommand.Permission.ADMIN and admin_cmd.where == ChatCommand.Where.SERVER,
			"builders set args, permission and where")
	check(ping.where == ChatCommand.Where.LOCAL and ping.permission == ChatCommand.Permission.PLAYER
			and ping.min_args == 0 and ping.max_args == 0, "defaults: local, every player, no args")
	registry.register(server_cmd)
	registry.register(admin_cmd)
	registry.register(any_args)

	check(_names_of(registry.get_commands(ChatCommand.Permission.PLAYER)) == ["me", "ping"],
			"a player sees only player commands, sorted")
	check(_names_of(registry.get_commands(ChatCommand.Permission.ADMIN)) == ["kick", "me", "ping"],
			"an admin also sees admin commands")
	check(_names_of(registry.get_commands()) == ["kick", "me", "ping", "stop"],
			"the server sees everything (the default)")

	check(registry.check(admin_cmd, ChatCommand.Permission.ADMIN, PackedStringArray([])) == "Usage: /kick <name>",
			"too few args: Usage: <usage>")
	check(registry.check(admin_cmd, ChatCommand.Permission.ADMIN, PackedStringArray(["a", "b"]))
			== "Usage: /kick <name>", "too many args: Usage: <usage>")
	check(registry.check(admin_cmd, ChatCommand.Permission.ADMIN, PackedStringArray(["a"])) == "",
			"the right number of args passes")
	check(registry.check(ping, ChatCommand.Permission.PLAYER, PackedStringArray(["x"])) == "Usage: /ping",
			"a command without args refuses one")
	var many := PackedStringArray()
	for i in 50:
		many.append("w%d" % i)
	check(registry.check(any_args, ChatCommand.Permission.PLAYER, many) == "", "max_args -1: no limit")
	var refused := registry.check(admin_cmd, ChatCommand.Permission.PLAYER, PackedStringArray(["a"]))
	check(not refused.is_empty() and not refused.begins_with("Usage"), "too low a permission is refused")
	check(not registry.check(server_cmd, ChatCommand.Permission.ADMIN, PackedStringArray()).is_empty(),
			"an admin can't run a SERVER command")

	var call := _make_call(ChatCommand.Permission.PLAYER, ["hi", "there"], "hi there")
	var result := registry.execute(ping, call)
	check(result is ChatCommand.Result and not result.ok and result.text == "Usage: /ping" and calls.is_empty(),
			"execute refuses bad usage without calling the handler")
	result = registry.execute(admin_cmd, _make_call(ChatCommand.Permission.PLAYER, ["bob"], "bob"))
	check(not result.ok and calls.is_empty(), "execute refuses a too-low permission without calling the handler")
	result = registry.execute(any_args, _make_call(ChatCommand.Permission.PLAYER, ["waves", "hi"], "waves  hi"))
	check(result.ok and result.text == "echo waves  hi" and calls.size() == 1 and calls[0].command == any_args,
			"execute runs the handler, which gets the call with its command")

	var broken := ChatCommand.new("broken", "Returns nothing useful.",
			func(_c: ChatCommand.Call) -> Variant: return 42)
	registry.register(broken)
	result = registry.execute(broken, _make_call(ChatCommand.Permission.PLAYER, [], ""))
	check(result != null and not result.ok and not result.text.is_empty(),
			"a handler that doesn't return a Result gives an error result")

	registry.unregister("PING")
	check(registry.find("ping") == null and not ("ping" in _names_of(registry.get_commands())),
			"unregister (case-insensitive) removes it")
	check(registry.register(ChatCommand.new("ping", "Again.", echo)), "the name can be registered again")
	registry.unregister("not-there")
	check(registry.get_commands().size() == 5, "unregistering an unknown name changes nothing")
	calls.clear()  # each Call holds its command, whose handler holds this array


# --- Offline (as a client would: no server needed for LOCAL commands) ---------

func _test_offline() -> void:
	print("Chat without a session (/help is local)")
	check(not Network.is_in_session(), "starts offline")
	var chat := ChatService.new()
	add_child(chat)
	_watch(chat)
	check(chat.local_permission() == ChatCommand.Permission.PLAYER, "offline, this machine is a PLAYER")

	# A system that isn't chat adds commands from outside the chat files.
	var said: Array[String] = []
	check(chat.commands.register(ChatCommand.new("wave", "Waves at everyone.",
			func(call: ChatCommand.Call) -> ChatCommand.Result:
				said.append(call.raw_args)
				return ChatCommand.ok("You wave %s." % call.raw_args), "/wave [at]").takes_args(0, -1)),
			"another system registers /wave")
	chat.commands.register(ChatCommand.new("ban", "Bans someone.", _never, "/ban <name>")
			.takes_args(1, 1).needs(ChatCommand.Permission.ADMIN).on_server())
	chat.commands.register(ChatCommand.new("shout", "Server-only.", _never)
			.needs(ChatCommand.Permission.SERVER))

	_clear_seen()
	check(chat.submit("/help"), "/help is handled offline")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_RESULT, "/help answers with one result")
	var help := _seen[0].text if not _seen.is_empty() else ""
	check(help.contains("/help [command]") and help.contains("Lists the commands you can use."),
			"/help lists itself with usage and description")
	check(help.contains("/wave [at] - Waves at everyone."), "/help lists a command another system registered")
	check(not help.contains("/ban") and not help.contains("/shout"),
			"/help hides commands a player may not use")
	check(help.find("/help") < help.find("/wave"), "/help lists commands in name order")

	_clear_seen()
	chat.submit("/help wave")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_RESULT
			and _seen[0].text == "/wave [at] - Waves at everyone.", "/help wave describes one command")
	_clear_seen()
	chat.submit("/help help")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_RESULT
			and _seen[0].text == "/help [command] - Lists the commands you can use.", "/help help describes /help")
	_clear_seen()
	chat.submit("/help /HELP")
	check(_seen.size() == 1 and _seen[0].text == "/help [command] - Lists the commands you can use.",
			"/help /HELP: a slash and any case are fine")
	_clear_seen()
	chat.submit("/help ban")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_ERROR,
			"/help of a command the caller may not use is an error")
	_clear_seen()
	chat.submit("/help nosuch")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_ERROR, "/help of an unknown command is an error")
	_clear_seen()
	chat.submit("/help a b")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_ERROR
			and _seen[0].text == "Usage: /help [command]", "/help with two args: usage error")

	_clear_seen()
	chat.submit("/WAVE  at   you")
	check(said == ["at   you"] and _seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_RESULT
			and _seen[0].text == "You wave at   you.", "a registered LOCAL command runs here, any case")

	_clear_seen()
	check(chat.submit("/nosuchcommand"), "an unknown command is handled (not sent)")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_ERROR
			and _seen[0].text == "Unknown command. Use /help to see available commands.",
			"unknown command: the exact error, as a COMMAND_ERROR")
	_clear_seen()
	chat.submit("/")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_ERROR
			and _seen[0].text.contains("/help"), "/ alone: a readable error")

	var size := chat.get_history().size()
	for blank: String in ["", "   ", "\n\t \r"]:
		check(not chat.submit(blank), "nothing sent for blank input %s" % JSON.stringify(blank))
	check(chat.get_history().size() == size, "blank input leaves the history unchanged")
	_clear_seen()
	check(not chat.submit("hello"), "a message can't be sent without a session")
	check(_seen.is_empty(), "and nothing is added")

	check(ChatService.clean_text("  a\nb\tc\r\u007fd  ") == "a b c  d", "control characters become spaces, ends trimmed")
	check(ChatService.clean_text("a\u0085b") == "a b", "C1 control characters become spaces")
	check(ChatService.clean_text("\u202Eevil\u200B\uFEFF x\u2066") == "evil x",
			"bidi overrides and zero-width characters are removed")
	check(ChatService.clean_text("Çay içelim ☕") == "Çay içelim ☕", "ordinary non-ASCII text is kept")
	var faked := "ok" + char(0x2028) + "Alice: hi" + char(0x2029) + "x"
	check(ChatService.clean_text(faked) == "ok Alice: hi x", "line and paragraph separators become spaces")
	var hidden := "a" + char(0x061C) + char(0x00AD) + char(0xFFF9) + char(0xE0041) + "b"
	check(ChatService.clean_text(hidden) == "ab", "other invisible format characters are removed")

	print("Player names")
	check(NetworkSession.sanitize_player_name("x\nAlice") == "x Alice", "a name can't hold a line break")
	check(NetworkSession.sanitize_player_name(char(0x202E) + "ecilA") == "ecilA", "or a direction override")
	var taken: Array[String] = ["Alice", "Bob"]
	check(NetworkSession.unique_player_name("Cem", taken) == "Cem", "a free name is kept")
	check(NetworkSession.unique_player_name("alice", taken) == "alice 2", "a taken name gets a number (any case)")
	taken.append("alice 2")
	check(NetworkSession.unique_player_name("Alice", taken) == "Alice 3", "and the next free number")
	var long_taken: Array[String] = ["x".repeat(NetworkSession.MAX_NAME_LENGTH)]
	var numbered := NetworkSession.unique_player_name(long_taken[0], long_taken)
	check(numbered.length() <= NetworkSession.MAX_NAME_LENGTH and numbered.ends_with(" 2"),
			"a numbered long name stays within the limit (%s)" % numbered)

	var gone := Node.new()
	var orphan := ChatCommand.new("orphan", "Its system is gone.", gone.get_child_count)
	chat.commands.register(orphan)
	gone.free()
	_clear_seen()
	chat.submit("/orphan")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_ERROR
			and _seen[0].text.contains("not available"), "a command whose handler was freed answers cleanly")
	chat.commands.unregister("orphan")

	var offline_command := ChatCommand.new("roll_offline", "Server dice.",
			func(_call: ChatCommand.Call) -> ChatCommand.Result: return ChatCommand.ok("rolled")).on_server()
	chat.commands.register(offline_command)
	_clear_seen()
	chat.submit("/roll_offline")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_ERROR
			and _seen[0].text.contains("not connected"), "a SERVER command typed offline says it needs a server")
	chat.commands.unregister("roll_offline")
	_clear_seen()
	check(not chat.submit("x".repeat(ChatService.MAX_MESSAGE_LENGTH + 1)), "a too long line is refused")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_ERROR,
			"and the reason is shown only here, as an error")
	_unwatch(chat)
	chat.queue_free()
	await get_tree().process_frame


# --- Listen host --------------------------------------------------------------

func _test_listen_host() -> void:
	print("Chat on a listen host")
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(main)
	await get_tree().process_frame
	main._host("Tester", CHAT_PORT)
	await get_tree().process_frame
	check(Network.is_host() and not Network.is_dedicated_server(), "hosting on port %d" % CHAT_PORT)
	var world := main.get_world()
	var chat := world.get_chat() if world != null else null
	check(chat != null and chat.name == "Chat" and chat.get_parent() == world, "World/Chat exists")
	if chat == null:
		await end_session(main)
		return
	chat.history_limit = 500
	_watch(chat)

	# Messages.
	_clear_seen()
	check(chat.submit("hello"), "submit(\"hello\") sends")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.PLAYER and _seen[0].text == "hello"
			and _seen[0].sender_id == 1 and _seen[0].sender_name == "Tester",
			"exactly one PLAYER message, from peer 1 named Tester")
	check(chat.get_history().back() == _seen.back() if not _seen.is_empty() else false, "it is in the history")
	for line: String in ["hello /help", "a/b", "  hi  ", "x\ny\tz"]:
		_clear_seen()
		chat.submit(line)
		var expected := ChatService.clean_text(line)
		check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.PLAYER and _seen[0].text == expected,
				"%s is a message: %s" % [JSON.stringify(line), JSON.stringify(expected)])
	_clear_seen()
	chat.submit("  /help  ")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_RESULT,
			"\"  /help  \" is a command (trimmed first)")
	_clear_seen()
	chat.submit("/nosuchcommand")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_ERROR
			and _seen[0].text == ChatCommandRegistry.UNKNOWN_TEXT, "unknown command: the exact error")
	check(_count_kind(_seen, ChatMessage.Kind.PLAYER) == 0, "an unknown command is not sent as a message")
	var size := chat.get_history().size()
	check(not chat.submit("   ") and chat.get_history().size() == size, "whitespace: nothing sent, history unchanged")
	_clear_seen()
	check(chat.submit("x".repeat(ChatService.MAX_MESSAGE_LENGTH)) and _seen.size() == 1
			and _seen[0].kind == ChatMessage.Kind.PLAYER, "a message of exactly MAX_MESSAGE_LENGTH is sent")
	_clear_seen()
	check(not chat.submit("x".repeat(ChatService.MAX_MESSAGE_LENGTH + 1)), "one character more is refused")
	check(_count_kind(_seen, ChatMessage.Kind.PLAYER) == 0, "and not sent")
	_clear_seen()
	check(not chat.submit("/" + "x".repeat(ChatService.MAX_MESSAGE_LENGTH)), "a too long command is refused")
	check(_count_kind(_seen, ChatMessage.Kind.COMMAND_RESULT) == 0, "and not run")

	# Notices.
	_clear_seen()
	chat.announce("Rain is coming.")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.SYSTEM and _seen[0].text == "Rain is coming."
			and _seen[0].sender_id == 0 and _seen[0].sender_name == "", "announce adds a SYSTEM notice")
	_clear_seen()
	chat._on_player_joined(5, "Bob")
	chat._on_player_left(5)
	check(_seen.size() == 2 and _seen[0].text == "Bob joined." and _seen[1].text == "Bob left."
			and _seen[0].kind == ChatMessage.Kind.SYSTEM, "join and leave notices")
	_clear_seen()
	chat._on_player_left(6)
	check(_seen.is_empty(), "no leave notice for someone who never joined")

	# The server decides who may do what.
	check(chat.permission_of(1) == ChatCommand.Permission.ADMIN, "the listen host is ADMIN")
	check(chat.permission_of(2) == ChatCommand.Permission.PLAYER and chat.permission_of(999)
			== ChatCommand.Permission.PLAYER, "every other peer is a PLAYER")
	check(chat.local_permission() == ChatCommand.Permission.ADMIN, "the host's own permission is ADMIN")

	var calls: Array[ChatCommand.Call] = []
	var record := func(call: ChatCommand.Call) -> ChatCommand.Result:
		calls.append(call)
		return ChatCommand.ok("ran by %d" % call.caller_id)
	chat.commands.register(ChatCommand.new("roll", "Rolls a die.", record, "/roll [sides]").takes_args(0, 1).on_server())
	chat.commands.register(ChatCommand.new("kick", "Kicks someone.", record, "/kick <name>")
			.takes_args(1, 1).needs(ChatCommand.Permission.ADMIN).on_server())
	chat.commands.register(ChatCommand.new("stop", "Stops.", record).needs(ChatCommand.Permission.SERVER).on_server())
	var local_calls: Array[int] = []
	chat.commands.register(ChatCommand.new("mine", "Local only.",
			func(_c: ChatCommand.Call) -> ChatCommand.Result:
				local_calls.append(1)
				return ChatCommand.ok("local")))

	_clear_seen()
	check(chat.submit("/roll 20"), "a SERVER command is submitted")
	check(calls.size() == 1 and calls[0].caller_id == 1 and calls[0].permission == ChatCommand.Permission.ADMIN
			and calls[0].args == PackedStringArray(["20"]) and calls[0].chat == chat,
			"it runs on the server for peer 1 with the server's decision (ADMIN)")
	check(_seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_RESULT and _seen[0].text == "ran by 1",
			"its answer is shown to the caller")
	check(_count_kind(_seen, ChatMessage.Kind.PLAYER) == 0, "a command is never a chat message")
	calls.clear()
	_clear_seen()
	chat.submit("/kick bob")
	check(calls.size() == 1 and _seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_RESULT,
			"an ADMIN server command is allowed for the host")
	calls.clear()
	_clear_seen()
	chat.submit("/kick")
	check(calls.is_empty() and _seen.size() == 1 and _seen[0].text == "Usage: /kick <name>",
			"a usage mistake is explained, the handler not called")
	_clear_seen()
	chat.submit("/stop")
	check(calls.is_empty() and _seen.size() == 1 and _seen[0].kind == ChatMessage.Kind.COMMAND_ERROR,
			"the host (ADMIN) can't run a SERVER-permission command")
	_clear_seen()
	var server_result := chat.run_as_server("/stop")
	check(server_result.ok and calls.size() == 1 and calls[0].permission == ChatCommand.Permission.SERVER,
			"run_as_server runs with SERVER permission")
	check(_seen.is_empty(), "run_as_server shows nothing")
	calls.clear()
	var direct := chat._execute_on_server(1, ChatCommand.Permission.SERVER, "/mine")
	check(not direct.ok and direct.text == ChatCommandRegistry.UNKNOWN_TEXT and local_calls.is_empty(),
			"a LOCAL command can't run through the server path")
	direct = chat._execute_on_server(1, ChatCommand.Permission.SERVER, "/help")
	check(not direct.ok and direct.text == ChatCommandRegistry.UNKNOWN_TEXT, "nor can /help (LOCAL)")
	direct = chat._execute_on_server(2, chat.permission_of(2), "/kick bob")
	check(not direct.ok and calls.is_empty(), "a PLAYER peer can't run an ADMIN server command")
	direct = chat._execute_on_server(2, chat.permission_of(2), "/roll")
	check(direct.ok and calls.size() == 1 and calls[0].caller_id == 2
			and calls[0].permission == ChatCommand.Permission.PLAYER, "a PLAYER peer can run a player server command")
	direct = chat._execute_on_server(2, ChatCommand.Permission.PLAYER, "hello")
	check(not direct.ok, "the server path only runs commands")
	_clear_seen()
	chat.submit("/mine")
	check(local_calls.size() == 1 and _seen.size() == 1 and _seen[0].text == "local", "a LOCAL command runs here")

	# A sender the server doesn't know (not in the roster, e.g. disconnected).
	_clear_seen()
	chat._accept_message(999, "I am someone")
	check(_seen.is_empty(), "a message from a peer not in the roster is refused")
	chat._accept_message(1, "   ")
	chat._accept_message(1, "y".repeat(ChatService.MAX_MESSAGE_LENGTH + 1))
	check(_seen.is_empty(), "the server refuses empty and too long messages itself")
	chat._accept_message(1, "tab\there")
	check(_seen.size() == 1 and _seen[0].text == "tab here" and _seen[0].sender_name == "Tester",
			"the server cleans what it accepts; the name is the roster's")

	# History limit.
	chat.history_limit = 3
	for i in 5:
		chat.submit("line %d" % i)
	var texts: Array[String] = []
	for message in chat.get_history():
		texts.append(message.text)
	check(texts == ["line 2", "line 3", "line 4"], "history keeps the newest history_limit lines, in order")

	_unwatch(chat)
	calls.clear()  # each Call holds its command, whose handler holds this array
	await end_session(main)
	check(not Network.is_in_session(), "session ended")


# --- Dedicated server ---------------------------------------------------------

func _test_dedicated() -> void:
	print("Chat on a dedicated server")
	check(Network.host_dedicated(CHAT_PORT, 3) == OK and Network.is_dedicated_server(), "dedicated server hosting")
	var world := (load(WORLD_SCENE) as PackedScene).instantiate() as World
	add_child(world)
	await get_tree().process_frame
	var chat := world.get_chat()
	check(chat != null, "World/Chat exists on a dedicated server")
	if chat == null:
		world.queue_free()
		await _leave()
		return
	var ui_nodes := chat.find_children("*", "Control", true, false) + chat.find_children("*", "CanvasLayer", true, false)
	check(ui_nodes.is_empty() and chat.get_child_count() == 0, "the chat has no UI")
	check(chat.permission_of(1) == ChatCommand.Permission.SERVER, "the server itself is SERVER")
	check(chat.permission_of(2) == ChatCommand.Permission.PLAYER, "a player is a PLAYER")
	check(chat.local_permission() == ChatCommand.Permission.SERVER, "local permission is SERVER")
	_watch(chat)
	_clear_seen()
	var size := chat.get_history().size()
	var errors := ErrorCounter.new()
	OS.add_logger(errors)
	chat.announce("Server restarting soon.")
	OS.remove_logger(errors)
	check(chat.get_history().size() == size and _seen.is_empty(), "announce adds nothing to the server's own history")
	check(errors.count == 0, "announce with no players logs no error")
	chat._accept_message(1, "I am the server")
	check(_seen.is_empty(), "the server isn't a player: it can't send a player message")

	var calls: Array[ChatCommand.Call] = []
	chat.commands.register(ChatCommand.new("stop", "Stops.",
			func(call: ChatCommand.Call) -> ChatCommand.Result:
				calls.append(call)
				return ChatCommand.ok()).needs(ChatCommand.Permission.SERVER).on_server())
	var result := chat.run_as_server("/stop")
	check(result.ok and calls.size() == 1 and calls[0].permission == ChatCommand.Permission.SERVER,
			"run_as_server runs a SERVER command")
	_unwatch(chat)
	calls.clear()  # each Call holds its command, whose handler holds this array
	world.queue_free()
	await get_tree().process_frame
	await _leave()
	check(not Network.is_in_session(), "dedicated server stopped")


# --- Helpers ------------------------------------------------------------------

func _watch(chat: ChatService) -> void:
	chat.message_added.connect(_on_message_added)


func _unwatch(chat: ChatService) -> void:
	if chat.message_added.is_connected(_on_message_added):
		chat.message_added.disconnect(_on_message_added)


func _on_message_added(message: ChatMessage) -> void:
	_seen.append(message)


func _clear_seen() -> void:
	_seen.clear()


func _count_kind(messages: Array[ChatMessage], kind: ChatMessage.Kind) -> int:
	return messages.filter(func(m: ChatMessage) -> bool: return m.kind == kind).size()


func _names_of(commands: Array[ChatCommand]) -> Array[String]:
	var names: Array[String] = []
	for command in commands:
		names.append(command.name)
	return names


func _make_call(permission: ChatCommand.Permission, args: Array, raw_args: String) -> ChatCommand.Call:
	var call := ChatCommand.Call.new()
	call.caller_id = 1
	call.permission = permission
	call.args = PackedStringArray(args)
	call.raw_args = raw_args
	return call


func _never(_c: ChatCommand.Call) -> ChatCommand.Result:
	return ChatCommand.error("should not run")


func _leave() -> void:
	Network.leave()
	if Network.is_closing():
		await Network.transport_closed
