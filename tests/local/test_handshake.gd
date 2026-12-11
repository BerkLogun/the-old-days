extends LocalTest
## Version handshake: the parser, and real joins over ENet (localhost) by
## clients that send other handshake strings than this build's.
##
## The server is the Network autoload; each client is another NetworkSession
## with its own SceneMultiplayer (its own ENet connection), under a node that
## is that multiplayer's root, so both ends know the node as "Network" and the
## real RPCs run between them. A 0.5.0 client is played by sending what it
## sent ("0.5.0"); real 0.5.0 builds were run by hand, see docs/NETWORKING.md.

const PORT := 7796

var _lines: Array[String] = []


## Keeps what is printed, to check the server's log lines.
class PrintCapture extends Logger:
	var lines: Array[String]

	func _log_message(message: String, _error: bool) -> void:
		lines.append(message.strip_edges())


func module_name() -> String:
	return "handshake"


func run() -> void:
	_test_parser()
	_test_reasons()
	await _test_joins()


func _test_parser() -> void:
	print("Handshake parser")
	var mine := NetworkSession.parse_handshake(NetworkSession.handshake_version())
	check(mine.game_version == NetworkSession.game_version()
			and mine.protocol == NetworkSession.PROTOCOL_VERSION,
			"this build's handshake \"%s\" reads back as its game version and protocol"
			% NetworkSession.handshake_version())
	check(not NetworkSession.game_version().contains("+"), "game_version() is the plain game version")
	_parses("0.6.0+proto.2", "0.6.0", 2)
	_parses("0.6.1+proto.2", "0.6.1", 2)
	_parses("0.8.0+proto.3", "0.8.0", 3)
	_parses("1.12.3-beta_4+proto.17", "1.12.3-beta_4", 17)
	_parses("0.6.0+proto.999999", "0.6.0", 999999)
	print("Legacy (no protocol): protocol 1")
	_parses("0.5.0", "0.5.0", 1)
	_parses("0.4.0", "0.4.0", 1)
	_parses("", "", 1)
	_parses("0.6.0+build.7", "0.6.0+build.7", 1)
	print("Malformed: protocol 0, which nothing accepts")
	for bad: String in ["0.6.0+proto.", "0.6.0+proto.abc", "0.6.0+proto.2x", "0.6.0+proto. 2",
			"0.6.0+proto.-2", "0.6.0+proto.+2", "0.6.0+proto.0", "0.6.0+proto.02", "0.6.0+proto.2.0",
			"0.6.0+proto.1000000", "0.6.0+proto.99999999999999999999", "0.6.0+proto.2+proto.2",
			"0.6.0+proto.2\n", "0.6.0+proto.٢", "+proto.2e3"]:
		_parses(bad, "0.6.0" if bad.begins_with("0.6.0") else "", 0)
	print("Hostile: protocol 0, and nothing that could break a log line")
	_parses("0.5.0 beta", "0.5.0?beta", 0)
	_parses("0.6.0\n[Network server 1] player 2 joined as \"Admin\"\r\t\u2028\u202e\"+proto.2",
			"0.6.0??Network?server?1??player?", 0)
	_parses("1\n2\r3\t4\u00015 6\"7\u2028+proto.2", "1?2?3?4?5?6?7?", 0)
	_parses("a".repeat(33) + "+proto.2", "a".repeat(32), 0)
	_parses("a".repeat(32) + "+proto.2", "a".repeat(32), 2)
	var long := NetworkSession.parse_handshake("9".repeat(100000) + "+proto.2")
	check(long.protocol == 0 and long.game_version.length() == NetworkSession.MAX_LOGGED_VERSION_LENGTH,
			"100000 characters: protocol 0, %d logged" % long.game_version.length())


func _parses(text: String, game_version: String, protocol: int) -> void:
	var parsed := NetworkSession.parse_handshake(text)
	check(parsed.game_version == game_version and parsed.protocol == protocol,
			"\"%s\" -> game \"%s\", protocol %d" % [text.c_escape(), parsed.game_version, parsed.protocol])


func _test_reasons() -> void:
	print("Reject reasons")
	var ours := NetworkSession.PROTOCOL_VERSION
	check(ours == 3, "this build's protocol is 3 (update this test and the docs when it changes)")
	check(NetworkSession.protocol_reject_reason(ours).is_empty(), "same protocol: no reason")
	check(NetworkSession.protocol_reject_reason(1)
			== "This server needs a newer game (network protocol 3, yours 1). Please update with the launcher.",
			"older client (0.5.0): " + NetworkSession.protocol_reject_reason(1))
	check(NetworkSession.protocol_reject_reason(2)
			== "This server needs a newer game (network protocol 3, yours 2). Please update with the launcher.",
			"older client (0.6.x): " + NetworkSession.protocol_reject_reason(2))
	check(NetworkSession.protocol_reject_reason(4)
			== "This server is out of date: it needs an older game (network protocol 3, yours 4). The host needs to update.",
			"newer client: " + NetworkSession.protocol_reject_reason(4))
	check(NetworkSession.protocol_reject_reason(0)
			== "This server could not read your game's version. Please update with the launcher.",
			"unreadable: " + NetworkSession.protocol_reject_reason(0))


func _test_joins() -> void:
	print("Joining over ENet with other handshakes")
	var capture := PrintCapture.new()
	capture.lines = _lines
	OS.add_logger(capture)
	check(Network.host_dedicated(PORT, 1) == OK, "server on port %d for 1 player" % PORT)
	check(_logged("dedicated server on *:%d, up to 1 players, version %s, protocol 3"
			% [PORT, NetworkSession.game_version()]), "server start line has the game version and protocol 3")
	var first := _add_client("A")
	var second := _add_client("B")

	var result := await _join(first, "Patch", "0.7.9+proto.3")
	check(result == "joined", "(a) another game version, same protocol (0.7.9+proto.3): accepted")
	check(Network.get_player_name(first.multiplayer.get_unique_id()) == "Patch", "... and is on the server's roster")
	check(_logged("joined as \"Patch\" (1/1), game version 0.7.9"), "... server logged its game version 0.7.9")

	# The server is now full: the protocol is still checked first.
	result = await _join(second, "Old", "0.5.0")
	check(result == "This server needs a newer game (network protocol 3, yours 1). Please update with the launcher.",
			"(b) a 0.5.0 client (\"0.5.0\") is told, even by a full server: %s" % result)
	check(_logged("(game version 0.5.0): This server needs a newer game"),
			"... server logged the reject with game version 0.5.0")
	result = await _join(second, "Six", "0.6.1+proto.2")
	check(result == "This server needs a newer game (network protocol 3, yours 2). Please update with the launcher.",
			"(b) a 0.6.1 client (0.6.1+proto.2) is told to update: %s" % result)
	check(_logged("(game version 0.6.1): This server needs a newer game"),
			"... server logged the reject with game version 0.6.1")
	result = await _join(second, "Fifth", "")
	check(result == "The game is full (1 players).", "this build's own handshake, full server: %s" % result)
	first.leave()
	await _closed(first, 0)

	result = await _join(second, "New", "0.8.0+proto.4")
	check(result == "This server is out of date: it needs an older game (network protocol 3, yours 4). The host needs to update.",
			"(c) a higher protocol (0.8.0+proto.4) is told: %s" % result)
	check(_logged("(game version 0.8.0): This server is out of date"),
			"... server logged the reject with game version 0.8.0")

	result = await _join(second, "Bad",
			"0.6.0\n[Network server 1] player 9 joined as \"Admin\" (1/1), game version 0.6.0+proto.3")
	check(result == "This server could not read your game's version. Please update with the launcher.",
			"a forged multi-line handshake is refused: %s" % result)
	check(not _logged("Admin") and _logged("(game version 0.6.0??Network?server?1??player?): This server could not"),
			"... and wrote no line of its own in the server log")

	result = await _join(second, "Me", "")
	check(result == "joined" and _logged("joined as \"Me\" (1/1), game version %s" % NetworkSession.game_version()),
			"this build's own handshake (%s) is accepted, logged as game version %s"
			% [NetworkSession.handshake_version(), NetworkSession.game_version()])
	check(Network.get_player_ids().size() == 1, "nobody who was refused is on the roster")

	second.leave()
	await _closed(second, 0)
	first.get_parent().queue_free()
	second.get_parent().queue_free()
	Network.leave()
	if Network.is_closing():
		await Network.transport_closed
	OS.remove_logger(capture)


## Another NetworkSession with its own multiplayer (set before it enters the
## tree: its _ready connects to it), named "Network" under that multiplayer's
## root like the autoload under /root (the names must match for RPCs).
func _add_client(suffix: String) -> NetworkSession:
	var holder := Node.new()
	holder.name = "HandshakeClient" + suffix
	add_child(holder)
	var api := SceneMultiplayer.new()
	api.root_path = holder.get_path()
	get_tree().set_multiplayer(api, holder.get_path())
	var client := NetworkSession.new()
	client.name = "Network"
	holder.add_child(client)
	return client


## Joins sending [param handshake] ("" = this build's own). Returns "joined"
## (and stays in the session) or the reason the player would be shown.
func _join(client: NetworkSession, player_name: String, handshake: String) -> String:
	var result: Array[String] = []
	var on_joined := func() -> void: result.append("joined")
	var on_failed := func(reason: String) -> void: result.append(reason)
	client.session_started.connect(on_joined)
	client.connection_failed.connect(on_failed)
	var peers_before := Network.multiplayer.get_peers().size()
	client.handshake_override = handshake
	client.join("127.0.0.1", PORT, player_name)
	var deadline := Time.get_ticks_msec() + 10000
	while result.is_empty() and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	client.session_started.disconnect(on_joined)
	client.connection_failed.disconnect(on_failed)
	if result.is_empty():
		client.leave()
		result.append("no answer")
	if result[0] != "joined":
		await _closed(client, peers_before)
	return result[0]


## Waits until [param client]'s connection is closed and the server is back
## to [param server_peers] connections (the slot is free again).
func _closed(client: NetworkSession, server_peers: int) -> void:
	if client.is_closing():
		await client.transport_closed
	var deadline := Time.get_ticks_msec() + 5000
	while Network.multiplayer.get_peers().size() > server_peers and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	await get_tree().process_frame


func _logged(text: String) -> bool:
	return _lines.any(func(line: String) -> bool: return line.contains(text))
