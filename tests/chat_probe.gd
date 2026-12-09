extends Node
## Test harness for tests/run_chat_test.sh (not part of the game).
## Runs the real game (Main at /root/Main, with its usual --host / --join /
## --server / --name / --port flags) and:
##   --chat-players=N         starts the script once N players are in the roster
##   --chat-seq=S:I:C:K|...   says "<name> #k" C times, every I s from S s on,
##                            numbering from K (several blocks: "|")
##   --chat-say=T:line|...    submits each line at T s, like typing it in the
##                            chat box (a message or a /command)
##   --chat-forge=T           at T s: sends the server the authority-only chat
##                            RPCs a modified client could try (must be
##                            refused), then one real message through
##                            _send_message (must arrive under our own name)
##   --chat-report=SECONDS    prints this machine's chat history and whether
##                            it has a chat box
## Times are seconds after this process started; a step whose time has
## passed when the script starts runs at once.
## Logs every line added to this machine's chat as it arrives ("[Chat got]")
## and every message this probe sends ("[Chat sent]").
## Registers two TEST-ONLY server commands on every machine (never in game
## code): /probe_echo (anyone) and /probe_admin (ADMIN only).

const MAIN_SCENE := "res://game/core/main.tscn"
const SAY := "say"
const FORGE := "forge"

var _main: Main
var _options := {}
var _name := ""
var _chat: ChatService
var _started := false


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		var parts := arg.trim_prefix("--").split("=", true, 1)
		_options[parts[0]] = parts[1] if parts.size() > 1 else ""
	_name = NetworkSession.sanitize_player_name(_options.get("name", "Player"))
	_main = (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	# At /root/Main, like in the real game: RPCs address nodes by path, so a
	# probe must match the server's tree. (The root is busy adding this
	# probe: add it next frame.)
	get_tree().root.add_child.call_deferred(_main)
	if _options.has("chat-report"):
		get_tree().create_timer(float(_options["chat-report"])).timeout.connect(_report)


func _process(_delta: float) -> void:
	if not _main.is_inside_tree():
		return
	var world := _main.get_world()
	if world == null:
		return
	var chat := world.get_chat()
	if chat != _chat:
		_attach(chat)
	if _started or not Network.is_in_session():
		return
	if Network.get_player_ids().size() >= int(_options.get("chat-players", "0")):
		_started = true
		_run_script()


func _attach(chat: ChatService) -> void:
	_chat = chat
	chat.message_added.connect(func(message: ChatMessage) -> void:
		print("[Chat got] %s" % _describe(message)))
	chat.commands.register(ChatCommand.new("probe_echo", "Test only: echoes its words.", _echo,
			"/probe_echo [words]").takes_args(0, -1).on_server())
	chat.commands.register(ChatCommand.new("probe_admin", "Test only: needs ADMIN.", _admin)
			.needs(ChatCommand.Permission.ADMIN).on_server())


## Runs on the server.
func _echo(call: ChatCommand.Call) -> ChatCommand.Result:
	return ChatCommand.ok("echo: %s (from %s, %s)" % [call.raw_args,
			_caller_name(call.caller_id), ChatCommand.Permission.keys()[call.permission]])


## Runs on the server, for ADMIN callers only.
func _admin(call: ChatCommand.Call) -> ChatCommand.Result:
	return ChatCommand.ok("admin ok (%s, %s)" % [_caller_name(call.caller_id),
			ChatCommand.Permission.keys()[call.permission]])


func _caller_name(peer_id: int) -> String:
	var caller := Network.get_player_name(peer_id)
	return caller if not caller.is_empty() else "server"


func _run_script() -> void:
	print("[Chat self] id=%d name=%s" % [multiplayer.get_unique_id(), _name])
	var steps := []
	for block in _list("chat-seq"):
		var p := block.split(":")
		var first := int(p[3]) if p.size() > 3 else 1
		for k in int(p[2]):
			steps.append([float(p[0]) + k * float(p[1]), SAY, "%s #%d" % [_name, first + k]])
	for item in _list("chat-say"):
		var p := item.split(":", true, 1)
		steps.append([float(p[0]), SAY, p[1]])
	if _options.has("chat-forge"):
		steps.append([float(_options["chat-forge"]), FORGE, ""])
	steps.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	for step in steps:
		var wait: float = step[0] - Time.get_ticks_msec() / 1000.0
		if wait > 0.0:
			await get_tree().create_timer(wait).timeout
		if not is_instance_valid(_chat) or not Network.is_in_session():
			print("[Chat probe] session over, script stopped")
			return
		if step[1] == FORGE:
			_forge()
		else:
			_say(step[2])


func _list(option: String) -> PackedStringArray:
	return (_options.get(option, "") as String).split("|", false)


func _say(line: String) -> void:
	var is_command := ChatCommandRegistry.is_command(ChatService.clean_text(line))
	var accepted := _chat.submit(line)
	print("[Chat probe] submit \"%s\" -> %s" % [line, accepted])
	if accepted and not is_command:
		print("[Chat sent] %s" % line)


## What a modified client could send: the server-to-client RPCs, addressed to
## the server. Godot refuses them there (authority-only) before they run.
func _forge() -> void:
	print("[Chat probe] forging authority-only RPCs")
	_chat._deliver_message.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, 1, "Server", "forged message from %s" % _name)
	_chat._deliver_notice.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, "forged notice from %s" % _name)
	_chat._command_reply.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, true, "forged reply from %s" % _name)
	# The real entry point, called directly: the server must use our real name.
	var real := "%s forge-check, sent raw" % _name
	_chat._send_message.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, real)
	print("[Chat sent] %s" % real)


func _report() -> void:
	print("[Chat self] id=%d name=%s dedicated=%s" % [multiplayer.get_unique_id(), _name,
			Network.is_dedicated_server()])
	var history: Array[ChatMessage] = _chat.get_history() if is_instance_valid(_chat) else []
	print("[Chat report] n=%d" % history.size())
	for message in history:
		print("[Chat seen] %s" % _describe(message))
	print("[Chat ui] chatbox=%d" % _count_chat_boxes(get_tree().root))


## One line, text last: "kind=PLAYER id=… name=… text=…" (name "-" if none).
func _describe(message: ChatMessage) -> String:
	return "kind=%s id=%d name=%s text=%s" % [ChatMessage.Kind.keys()[message.kind], message.sender_id,
			message.sender_name if not message.sender_name.is_empty() else "-",
			message.text.replace("\n", "\\n")]


func _count_chat_boxes(node: Node) -> int:
	var count := 0
	var script := node.get_script() as Script
	if (script != null and script.get_global_name() == &"ChatBox") or String(node.name).contains("ChatBox"):
		count += 1
	for child in node.get_children():
		count += _count_chat_boxes(child)
	return count
