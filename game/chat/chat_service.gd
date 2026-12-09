class_name ChatService
extends Node
## Text chat and slash commands. Lives in the World as "Chat", so its path
## is the same on every machine (RPCs address nodes by path), and works the
## same on clients, the listen host and a dedicated server, which has no UI:
## nothing here draws anything. The UI ([ChatBox]) calls [method submit] and
## listens to [signal message_added].
##
## What a typed line becomes ([method submit], the dispatcher):
##   "/..."    a command: looked up in [member commands]; LOCAL ones run here,
##             SERVER ones are sent to the server, which runs them and
##             answers the caller only.
##   anything else, non-empty: a message to everyone, through the server.
##
## Messages:
##   client  submit("hi") -> _send_message("hi")          ---> server
##   server  sender = the connection's peer id, name = Network's roster;
##           not a player, empty or too long: refused
##           _deliver_message(id, name, "hi") to every player <---
##   every machine (the listen host directly): message_added
## A client never sends a name and can't call _deliver_message (only the
## server may), so nobody can speak as someone else.
##
## Chat traffic is a few reliable RPCs per line typed on channel 0; nothing
## runs per frame.

## A line was added to [method get_history] (a player's message, a notice or
## a command answer).
signal message_added(message: ChatMessage)

## Longest message or command, in characters.
const MAX_MESSAGE_LENGTH := 200
## The server doesn't even clean a line longer than this as it arrived
## (spaces at the ends can make a line a little longer than it shows).
const MAX_RECEIVED_LENGTH := MAX_MESSAGE_LENGTH * 2
const LOG_PREFIX := "[Chat]"

## Lines kept on this machine; older ones are dropped.
@export_range(1, 500) var history_limit := 50

## The slash commands (see [ChatCommandRegistry]). Systems add theirs here,
## on every machine: [code]world.get_chat().commands.register(...)[/code].
var commands := ChatCommandRegistry.new()

var _history: Array[ChatMessage] = []
## Server: names of the players who joined while the World was loaded, so
## their leaving can be announced (Network has already forgotten them then).
var _names: Dictionary[int, String] = {}
## Characters that break a line: control characters (new line, tab, C1)
## and the Unicode line and paragraph separators.
static var _breaks := RegEx.create_from_string("[\\p{Cc}\\p{Zl}\\p{Zp}]")
## Characters that show nothing but can hide or reorder text (Unicode
## "format" characters): zero-width spaces and joiners, direction marks and
## overrides, soft hyphens, the byte order mark, tag characters.
static var _invisible := RegEx.create_from_string("\\p{Cf}")


func _ready() -> void:
	commands.register(ChatCommand.new("help", "Lists the commands you can use.", _help,
			"/help [command]").takes_args(0, 1))
	Network.player_joined.connect(_on_player_joined)
	Network.player_left.connect(_on_player_left)


## Keeps only what can be shown on one line: anything that breaks a line
## (new lines, tabs, line separators) becomes a space, invisible characters
## that could hide or reorder text are removed, and the ends are trimmed.
## Also used for player names (NetworkSession.sanitize_player_name).
static func clean_text(text: String) -> String:
	return _invisible.sub(_breaks.sub(text, " ", true), "", true).strip_edges()


## The lines kept so far, oldest first (at most [member history_limit]).
## Read only.
func get_history() -> Array[ChatMessage]:
	return _history


## Handles a line typed by this machine's player: a command (starts with
## "/") or a message to everyone. Returns false if nothing was sent or run
## (empty, too long, or a message while not in a session).
func submit(text: String) -> bool:
	var line := clean_text(text)
	if line.is_empty():
		return false
	if line.length() > MAX_MESSAGE_LENGTH:
		_post(ChatMessage.new(ChatMessage.Kind.COMMAND_ERROR,
				"That is too long (at most %d characters)." % MAX_MESSAGE_LENGTH))
		return false
	if ChatCommandRegistry.is_command(line):
		_run_typed_command(line)
		return true
	if not Network.is_in_session():
		return false
	if Network.is_host():
		_accept_message(multiplayer.get_unique_id(), line)
	else:
		_send_message.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, line)
	return true


## Server only: shows [param text] to everyone as a notice from the server.
func announce(text: String) -> void:
	if not Network.is_host():
		return
	print("%s %s" % [LOG_PREFIX, text])
	for peer_id in _recipients():
		_deliver_notice.rpc_id(peer_id, text)
	if not Network.is_dedicated_server():
		_post(ChatMessage.new(ChatMessage.Kind.SYSTEM, text))


## Server only: runs a SERVER command as the server itself (the highest
## permission), e.g. from a console. Returns its result; nothing is shown.
func run_as_server(line: String) -> ChatCommand.Result:
	if not Network.is_host():
		return ChatCommand.error("Only the server can do that.")
	return _execute_on_server(multiplayer.get_unique_id(), ChatCommand.Permission.SERVER, line)


## Server: what [param peer_id] may do. The listen host is an admin; the
## server itself (dedicated) is SERVER; every other player is a PLAYER.
## Decided here only, never taken from a client.
func permission_of(peer_id: int) -> ChatCommand.Permission:
	if Network.is_host() and peer_id == multiplayer.get_unique_id():
		return ChatCommand.Permission.SERVER if Network.is_dedicated_server() else ChatCommand.Permission.ADMIN
	return ChatCommand.Permission.PLAYER


## What this machine's own player may do, as far as it knows (for LOCAL
## commands and /help). A client is a PLAYER; the server checks SERVER
## commands with its own [method permission_of].
func local_permission() -> ChatCommand.Permission:
	return permission_of(multiplayer.get_unique_id()) if Network.is_host() else ChatCommand.Permission.PLAYER


# --- Commands -----------------------------------------------------------------

func _run_typed_command(line: String) -> void:
	var parsed := ChatCommandRegistry.parse(line)
	if parsed.name.is_empty():
		_post_result(ChatCommand.error(ChatCommandRegistry.EMPTY_TEXT))
		return
	var command := commands.find(parsed.name)
	if command == null:
		_post_result(ChatCommand.error(ChatCommandRegistry.UNKNOWN_TEXT))
		return
	if command.where == ChatCommand.Where.LOCAL:
		_post_result(commands.execute(command, _make_call(multiplayer.get_unique_id(), local_permission(), parsed)))
		return
	if Network.is_host():
		_post_result(_execute_on_server(multiplayer.get_unique_id(), local_permission(), line))
		return
	# Usage mistakes are explained at once; the permission is the server's call.
	var reason := commands.check(command, ChatCommand.Permission.SERVER, parsed.args)
	if not reason.is_empty():
		_post_result(ChatCommand.error(reason))
	elif Network.is_in_session():
		_request_command.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, line)
	else:
		_post_result(ChatCommand.error("/%s needs a server: you are not connected." % command.name))


## Server: runs the SERVER command in [param line] for [param caller_id].
func _execute_on_server(caller_id: int, permission: ChatCommand.Permission, line: String) -> ChatCommand.Result:
	if line.length() > MAX_RECEIVED_LENGTH:
		return ChatCommand.error(ChatCommandRegistry.UNKNOWN_TEXT)
	var cleaned := clean_text(line)
	if cleaned.length() > MAX_MESSAGE_LENGTH or not ChatCommandRegistry.is_command(cleaned):
		return ChatCommand.error(ChatCommandRegistry.UNKNOWN_TEXT)
	var parsed := ChatCommandRegistry.parse(cleaned)
	var command := commands.find(parsed.name)
	# A LOCAL command is the caller's own business: not run here.
	if command == null or command.where != ChatCommand.Where.SERVER:
		return ChatCommand.error(ChatCommandRegistry.UNKNOWN_TEXT)
	var result := commands.execute(command, _make_call(caller_id, permission, parsed))
	print("%s %s ran %s: %s" % [LOG_PREFIX, _describe_peer(caller_id), cleaned,
			"ok" if result.ok else "refused (%s)" % result.text])
	return result


func _make_call(caller_id: int, permission: ChatCommand.Permission,
		parsed: ChatCommandRegistry.Parsed) -> ChatCommand.Call:
	var call := ChatCommand.Call.new()
	call.caller_id = caller_id
	call.permission = permission
	call.args = parsed.args
	call.raw_args = parsed.raw_args
	call.chat = self
	return call


func _help(call: ChatCommand.Call) -> ChatCommand.Result:
	if call.args.size() == 1:
		var wanted := call.args[0].trim_prefix(ChatCommandRegistry.PREFIX)
		var command := commands.find(wanted)
		if command == null or command.permission > call.permission:
			return ChatCommand.error("There is no /%s. Use /help to see available commands." % wanted)
		return ChatCommand.ok("%s - %s" % [command.usage, command.description])
	var lines := PackedStringArray(["Commands:"])
	for command in commands.get_commands(call.permission):
		lines.append("%s - %s" % [command.usage, command.description])
	return ChatCommand.ok("\n".join(lines))


func _post_result(result: ChatCommand.Result) -> void:
	if result.text.is_empty():
		return
	var kind := ChatMessage.Kind.COMMAND_RESULT if result.ok else ChatMessage.Kind.COMMAND_ERROR
	_post(ChatMessage.new(kind, result.text))


# --- Server side --------------------------------------------------------------

@rpc("any_peer", "call_remote", "reliable")
func _send_message(text: String) -> void:
	if Network.is_host():
		_accept_message(multiplayer.get_remote_sender_id(), text)


@rpc("any_peer", "call_remote", "reliable")
func _request_command(line: String) -> void:
	if not Network.is_host():
		return
	var caller_id := multiplayer.get_remote_sender_id()
	if Network.get_player_name(caller_id).is_empty():
		_log("refused a command from peer %d: not a player" % caller_id)
		return
	var result := _execute_on_server(caller_id, permission_of(caller_id), line)
	if caller_id in multiplayer.get_peers():
		_command_reply.rpc_id(caller_id, result.ok, result.text)


## Checks a message from [param sender_id] (known from the connection) and
## passes it on to every player.
func _accept_message(sender_id: int, text: String) -> void:
	var sender_name := Network.get_player_name(sender_id)
	if sender_name.is_empty():
		_log("refused a message from peer %d: not a player" % sender_id)
		return
	var line := clean_text(text) if text.length() <= MAX_RECEIVED_LENGTH else ""
	if line.is_empty() or line.length() > MAX_MESSAGE_LENGTH:
		_log("refused a message from %s: empty or longer than %d characters" % [sender_name, MAX_MESSAGE_LENGTH])
		return
	print("%s %s: %s" % [LOG_PREFIX, sender_name, line])
	for peer_id in _recipients():
		_deliver_message.rpc_id(peer_id, sender_id, sender_name, line)
	if not Network.is_dedicated_server():
		_post(ChatMessage.new(ChatMessage.Kind.PLAYER, line, sender_id, sender_name))


## Remote players who should get chat: in the roster and still connected.
func _recipients() -> Array[int]:
	var connected := multiplayer.get_peers()
	var ids: Array[int] = []
	for peer_id in Network.get_player_ids():
		if peer_id != multiplayer.get_unique_id() and peer_id in connected:
			ids.append(peer_id)
	return ids


func _on_player_joined(peer_id: int, player_name: String) -> void:
	if not Network.is_host() or peer_id == multiplayer.get_unique_id():
		return
	_names[peer_id] = player_name
	announce("%s joined." % player_name)


func _on_player_left(peer_id: int) -> void:
	if not Network.is_host() or not _names.has(peer_id):
		return
	var player_name: String = _names[peer_id]
	_names.erase(peer_id)
	announce("%s left." % player_name)


func _describe_peer(peer_id: int) -> String:
	if peer_id == multiplayer.get_unique_id():
		return "the server" if Network.is_dedicated_server() else "the host"
	return "%s (%d)" % [Network.get_player_name(peer_id), peer_id]


func _log(message: String) -> void:
	print("%s %s" % [LOG_PREFIX, message])


# --- Client side --------------------------------------------------------------

@rpc("authority", "call_remote", "reliable")
func _deliver_message(sender_id: int, sender_name: String, text: String) -> void:
	_post(ChatMessage.new(ChatMessage.Kind.PLAYER, text, sender_id, sender_name))


@rpc("authority", "call_remote", "reliable")
func _deliver_notice(text: String) -> void:
	_post(ChatMessage.new(ChatMessage.Kind.SYSTEM, text))


@rpc("authority", "call_remote", "reliable")
func _command_reply(ok: bool, text: String) -> void:
	_post_result(ChatCommand.Result.new(ok, text))


# --- Both ---------------------------------------------------------------------

func _post(message: ChatMessage) -> void:
	_history.append(message)
	while _history.size() > history_limit:
		_history.pop_front()
	message_added.emit(message)
