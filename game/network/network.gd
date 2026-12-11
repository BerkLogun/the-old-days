class_name NetworkSession
extends Node
## Session management. Runs as the autoload "Network".
##
## Host-authoritative: the host owns the player roster. The host is either a
## player too (listen server, [method host]) or a headless dedicated server
## that plays no character ([method host_dedicated]); everything else in the
## game asks [method is_host] / [code]multiplayer.is_server()[/code] and works the same
## for both. Clients ask to join
## with their name and a handshake string (game version + network protocol,
## see [constant PROTOCOL_VERSION]); the host validates the request and is the
## only one that adds or removes roster entries and tells everyone else.
##
## Peer ids always come from the transport ([method MultiplayerAPI.get_remote_sender_id]),
## never from RPC arguments, so a client cannot speak for another player.
##
## Transport: ENet is only touched in the "Transport" section at the bottom.
## Swapping in Steam networking or a relay later means replacing those
## functions; nothing else in the game references ENet.
##
## Join sequence:
##   client                         host
##   join() -> ENet connect   --->  peer_connected (pending, register timeout starts)
##   connected_to_server
##   _request_join(name, "0.8.0+proto.3")
##                            --->  same protocol? free slot? -> roster add
##                            <---  _accept_join(roster)        (to the new client)
##                            <---  _add_roster_entry(id, name) (to everyone else)
##   session_started                player_joined -> PlayerSpawner spawns the player

signal session_started
signal connection_failed(reason: String)
## Emitted when the session ends without this machine asking for it
## (host closed, connection lost, rejected). Not emitted by [method leave].
signal session_ended(reason: String)
signal player_joined(peer_id: int, player_name: String)
signal player_left(peer_id: int)
## Emitted when a connection being shut down has finished closing (see
## [method is_closing]). Quit the app only after this, or goodbyes are lost.
signal transport_closed

enum State { OFFLINE, HOSTING, CONNECTING, CONNECTED }

## Network protocol version: peers can play together only if theirs are
## equal. The game version (project.godot config/version) is not compared, so
## a patch release that leaves this alone still plays with the release before.
## Bump it in any change after which old and new peers cannot play together:
## an @rpc function added, removed, renamed or given other arguments (in any
## script), the replicated scene tree (node names/paths, spawners,
## synchronizer properties), or a packet format (movement, voice, item state).
## The server must then be redeployed when the client release is published
## (docs/DEDICATED_SERVER.md). 1 was every release up to 0.5.0 (no protocol
## in the handshake), 2 was 0.6.x and 0.7.0, 3 added World/Persistence (0.8.0). The
## release tooling reads this line; keep its form.
const PROTOCOL_VERSION := 3
## What a handshake without a protocol means: a 0.5.0 or older client.
const LEGACY_PROTOCOL := 1
## Between game version and protocol in the handshake: "0.8.0+proto.3".
const HANDSHAKE_SEPARATOR := "+proto."
## Longest game version a client may report (it is written to the log).
const MAX_LOGGED_VERSION_LENGTH := 32
## Players in a listen-server session (the host included).
const MAX_PLAYERS := 4
## Upper limit for a dedicated server's --max-players (its default is 4).
## The world's PlayerSpawner has the same spawn_limit; raise both together.
## Measured up to this in tests/bench_scale.sh (docs/DEDICATED_SERVER.md).
const MAX_DEDICATED_PLAYERS := 32
const MAX_NAME_LENGTH := 16
const HOST_PEER_ID := 1
## Seconds a client may take to connect and be accepted.
const CONNECT_TIMEOUT_SEC := 8.0
## Seconds a connected peer has to send its join request before it is kicked.
const REGISTER_TIMEOUT_SEC := 5.0
## Unresponsive peers are dropped within this many milliseconds.
const PEER_TIMEOUT_MS := 8000
## Channels for RPCs (the last argument of @rpc). Godot already keeps
## reliable and unreliable messages apart; but unreliable *ordered* ones on
## the same channel drop anything older than the newest that arrived, so
## each stream of them gets its own: movement (inputs and snapshots) here,
## voice chat (CHANNEL_VOICE) next. Channel 0 is everything else.
## (ENetMultiplayerPeer is created with Godot's default channel count, the
## most ENet allows. Don't pass a count to create_server/create_client: it is
## the total, including the channels Godot itself uses, and a small one there
## silently dropped a third of the movement inputs.)
const CHANNEL_MOVEMENT := 1
## Voice chat packets (VoiceService), unreliable and unsequenced: never
## resent, never dropped for being older than another, apart from movement.
const CHANNEL_VOICE := 2
## ENet packet compression, for benchmarking only (Main's --compression):
## both ends must use the same. Off by default; see docs/DEDICATED_SERVER.md
## for why.
static var compression := ENetConnection.COMPRESS_NONE
## ENet's throttle measuring interval (its default); see _configure_peer.
const THROTTLE_INTERVAL_MS := 5000
## How long a closing connection keeps running so final messages (like the
## host's goodbye) are delivered before the disconnect itself.
const CLOSE_GRACE_SEC := 0.3
## How long a rejected client has to hang up before the host disconnects it.
const REJECT_HANG_UP_SEC := 3.0

var state := State.OFFLINE
var local_player_name := ""
## Most players this session accepts (the host counts on a listen server).
var max_players := MAX_PLAYERS
## Tests only: sent instead of [method handshake_version] when joining, to
## play a client of another version (tests/local/test_handshake.gd).
var handshake_override := ""

var _roster: Dictionary[int, String] = {}
var _pending_peers: Dictionary[int, bool] = {}
## Set when the host tells us why we are being disconnected, so the following
## server_disconnected reports the real reason.
var _disconnect_reason := ""
var _connect_attempt := 0
## A connection that has been detached from the game but is still being
## serviced until its final packets are out (see _close_transport).
var _closing_peer: MultiplayerPeer
var _closing_time_left := 0.0
var _dedicated := false


func _ready() -> void:
	# Clients talk only to the server (every client message is an rpc_id to
	# it; synchronizers and spawners belong to the server), so Godot's server
	# relay is off. With it on, the server would forward any client's messages
	# to the others, and its own "peer left" notices, sent while ENet delivers
	# a batch of disconnects, fail for players whose disconnect is in the same
	# batch ("Unable to send packet on channel 0, max channels: 0").
	(multiplayer as SceneMultiplayer).server_relay = false
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)


func _process(delta: float) -> void:
	if _closing_peer == null:
		return
	_closing_time_left -= delta
	if _closing_time_left <= 0.0 \
			or _closing_peer.get_connection_status() == MultiplayerPeer.CONNECTION_DISCONNECTED:
		_finish_closing()
		return
	_closing_peer.poll()


## Last resort when the app exits without going through leave(): close at
## once. Goodbye messages may be lost; peers then see a timeout instead.
func _exit_tree() -> void:
	leave()
	if _closing_peer != null:
		_finish_closing()


## True while a connection is still flushing its final packets.
func is_closing() -> bool:
	return _closing_peer != null


## The game version shown to players and in logs (project.godot). Peers need
## not share it: see [constant PROTOCOL_VERSION].
static func game_version() -> String:
	return ProjectSettings.get_setting("application/config/version", "0")


## What a client sends when joining: "<game version>+proto.<protocol>".
## One string, because [method _request_join] must keep its arguments: 0.5.0
## sends and expects exactly (name, version).
static func handshake_version() -> String:
	return "%s%s%d" % [game_version(), HANDSHAKE_SEPARATOR, PROTOCOL_VERSION]


## Reads a client's handshake string (untrusted text from the network).
## Returns {"game_version": String, "protocol": int}.
## Protocol: the number after "+proto."; LEGACY_PROTOCOL if there is no
## "+proto." (0.5.0 and older sent the bare game version); 0, which no server
## has, for anything malformed: a number that is not plain digits from 1 to
## 999999, or a game version that is longer than MAX_LOGGED_VERSION_LENGTH or
## has anything but letters, digits and ".-_+" in it.
## The game version is only for logs, so it comes back cut to that length
## with every other character as "?": it cannot break or forge a log line.
static func parse_handshake(text: String) -> Dictionary:
	var at := text.find(HANDSHAKE_SEPARATOR)
	var game := text if at < 0 else text.left(at)
	var protocol := LEGACY_PROTOCOL
	if at >= 0:
		var digits := text.substr(at + HANDSHAKE_SEPARATOR.length())
		protocol = int(digits) if digits.length() <= 6 else 0
		if protocol < 1 or str(protocol) != digits:
			protocol = 0
	var logged := ""
	for character in game.left(MAX_LOGGED_VERSION_LENGTH):
		var code := character.unicode_at(0)
		var plain := (code >= 0x30 and code <= 0x39) or (code >= 0x41 and code <= 0x5A) \
				or (code >= 0x61 and code <= 0x7A) or character in ".-_+"
		logged += character if plain else "?"
	if logged != game:
		protocol = 0
	return {"game_version": logged, "protocol": protocol}


## Why a client with [param client_protocol] cannot join this machine, as
## shown in that client's menu; "" if it can.
static func protocol_reject_reason(client_protocol: int) -> String:
	if client_protocol == PROTOCOL_VERSION:
		return ""
	if client_protocol < 1:
		return "This server could not read your game's version. Please update with the launcher."
	if client_protocol < PROTOCOL_VERSION:
		return "This server needs a newer game (network protocol %d, yours %d). Please update with the launcher." \
				% [PROTOCOL_VERSION, client_protocol]
	return "This server is out of date: it needs an older game (network protocol %d, yours %d). The host needs to update." \
			% [PROTOCOL_VERSION, client_protocol]


## This machine's addresses on local networks (home Wi-Fi / LAN), for telling
## friends where to connect. Private IPv4 ranges only: no loopback, link-local
## or VPN addresses.
static func get_lan_addresses() -> Array[String]:
	var found: Array[String] = []
	for address in IP.get_local_addresses():
		if is_lan_address(address):
			found.append(address)
	found.sort()
	return found


## True for private IPv4 addresses (10.x, 172.16-31.x, 192.168.x).
static func is_lan_address(address: String) -> bool:
	if not address.is_valid_ip_address() or address.contains(":"):
		return false
	var octets := address.split(".")
	var a := int(octets[0])
	var b := int(octets[1])
	return a == 10 or (a == 172 and b >= 16 and b <= 31) or (a == 192 and b == 168)


## Cleans a player name; returns "" if nothing usable is left. Names are
## shown on one line (name plates, chat), so line breaks and invisible
## characters go, as in chat messages.
static func sanitize_player_name(text: String) -> String:
	return ChatService.clean_text(text).left(MAX_NAME_LENGTH).strip_edges()


## [param wanted], or with a number added if a player in [param taken]
## already has that name (ignoring case), so nobody can pass for someone else.
static func unique_player_name(wanted: String, taken: Array[String]) -> String:
	var lower: Array[String] = []
	for taken_name in taken:
		lower.append(taken_name.to_lower())
	var candidate := wanted
	var number := 2
	while candidate.to_lower() in lower:
		var suffix := " %d" % number
		candidate = wanted.left(MAX_NAME_LENGTH - suffix.length()).strip_edges() + suffix
		number += 1
	return candidate


func is_host() -> bool:
	return state == State.HOSTING


## True on a dedicated server: hosting, with no player of its own.
func is_dedicated_server() -> bool:
	return state == State.HOSTING and _dedicated


func is_in_session() -> bool:
	return state == State.HOSTING or state == State.CONNECTED


func get_player_ids() -> Array[int]:
	var ids: Array[int] = []
	ids.assign(_roster.keys())
	ids.sort()
	return ids


func get_player_name(peer_id: int) -> String:
	return _roster.get(peer_id, "")


## Starts hosting on [param port] as a player. Returns an error if the port
## can't be opened.
func host(port: int, player_name: String) -> Error:
	leave()
	# The host is a player too, so MAX_PLAYERS - 1 remote players fit. One
	# extra connection slot lets a would-be extra player connect just long
	# enough to be told "the game is full"; ENet silently ignores connections
	# beyond its limit, which would look like a network problem to that player.
	var error := _start_server(port, MAX_PLAYERS, "*")
	if error != OK:
		_log("could not host on port %d: %s" % [port, error_string(error)])
		return error
	local_player_name = player_name
	max_players = MAX_PLAYERS
	_dedicated = false
	_roster = {HOST_PEER_ID: player_name}
	state = State.HOSTING
	_log("hosting on port %d, version %s, protocol %d" % [port, game_version(), PROTOCOL_VERSION])
	session_started.emit()
	player_joined.emit(HOST_PEER_ID, player_name)
	return OK


## Starts a dedicated server: hosts on [param port] (listening on
## [param bind_address], "*" for all) for up to [param player_limit] players,
## without a player of its own.
func host_dedicated(port: int, player_limit: int, bind_address := "*") -> Error:
	leave()
	player_limit = clampi(player_limit, 1, MAX_DEDICATED_PLAYERS)
	# One extra slot, as in host(), to tell a would-be extra player it's full.
	var error := _start_server(port, player_limit + 1, bind_address)
	if error != OK:
		_log("could not host on %s:%d: %s" % [bind_address, port, error_string(error)])
		return error
	local_player_name = ""
	max_players = player_limit
	_dedicated = true
	_roster.clear()
	state = State.HOSTING
	_log("dedicated server on %s:%d, up to %d players, version %s, protocol %d"
			% [bind_address, port, player_limit, game_version(), PROTOCOL_VERSION])
	session_started.emit()
	return OK


## Starts connecting to a host. Success is reported by [signal session_started],
## failure by [signal connection_failed].
func join(address: String, port: int, player_name: String) -> Error:
	leave()
	var error := _start_client(address, port)
	if error != OK:
		_log("could not start connecting to %s:%d: %s" % [address, port, error_string(error)])
		return error
	local_player_name = player_name
	state = State.CONNECTING
	_log("connecting to %s:%d" % [address, port])
	_connect_attempt += 1
	var attempt := _connect_attempt
	get_tree().create_timer(CONNECT_TIMEOUT_SEC).timeout.connect(func() -> void:
		if state == State.CONNECTING and attempt == _connect_attempt:
			_fail_connection("No answer from %s:%d. Check the IP, port and the host's firewall." % [address, port]))
	return OK


## Leaves the session (as host: closes it for everyone). Safe to call any time.
func leave() -> void:
	if state == State.OFFLINE and not _has_transport():
		return
	if state == State.HOSTING and not multiplayer.get_peers().is_empty():
		_host_closing.rpc()
	if state != State.OFFLINE:
		_log("leaving the session")
	_close_transport()
	state = State.OFFLINE
	_roster.clear()
	_pending_peers.clear()
	_disconnect_reason = ""
	_dedicated = false


# --- Host side ----------------------------------------------------------------

func _on_peer_connected(peer_id: int) -> void:
	if state != State.HOSTING:
		return
	_configure_peer(peer_id)
	_pending_peers[peer_id] = true
	_log("peer %d connected, waiting for join request" % peer_id)
	get_tree().create_timer(REGISTER_TIMEOUT_SEC).timeout.connect(func() -> void:
		if state == State.HOSTING and _pending_peers.has(peer_id):
			_log("peer %d never sent a join request, disconnecting" % peer_id)
			_kick(peer_id))


func _on_peer_disconnected(peer_id: int) -> void:
	if state != State.HOSTING:
		return
	# Not now: we are inside ENet's update. When several players leave at
	# once, ENet has already wiped the others' connections, but Godot lists
	# them as connected until it reaches their disconnects later in this same
	# update; anything sent to them now fails ("Unable to send packet ...
	# max channels: 0"). Once the update is over they are gone.
	_remove_player.call_deferred(peer_id)


func _remove_player(peer_id: int) -> void:
	if state != State.HOSTING:
		return
	_pending_peers.erase(peer_id)
	if _roster.erase(peer_id):
		_log("player %d left" % peer_id)
		_remove_roster_entry.rpc(peer_id)
		player_left.emit(peer_id)


@rpc("any_peer", "call_remote", "reliable")
func _request_join(requested_name: String, version: String) -> void:
	if state != State.HOSTING:
		return
	var peer_id := multiplayer.get_remote_sender_id()
	if not _pending_peers.has(peer_id):
		return  # Already registered, or unknown: ignore duplicates.
	_pending_peers.erase(peer_id)

	# Protocol first: a full server still tells an old client to update. The
	# game version is logged, never compared.
	var client := parse_handshake(version)
	var client_game: String = client.game_version
	var refusal := protocol_reject_reason(client.protocol)
	if not refusal.is_empty():
		_reject(peer_id, refusal, client_game)
		return
	if _roster.size() >= max_players:
		_reject(peer_id, "The game is full (%d players)." % max_players, client_game)
		return
	var player_name := sanitize_player_name(requested_name)
	if player_name.is_empty():
		player_name = "Player %d" % (_roster.size() + 1)
	var taken: Array[String] = []
	taken.assign(_roster.values())
	player_name = unique_player_name(player_name, taken)

	_roster[peer_id] = player_name
	_log("player %d joined as \"%s\" (%d/%d), game version %s"
			% [peer_id, player_name, _roster.size(), max_players, client_game])
	_accept_join.rpc_id(peer_id, _roster)
	for other_id in multiplayer.get_peers():
		if other_id != peer_id and _roster.has(other_id):
			_add_roster_entry.rpc_id(other_id, peer_id, player_name)
	player_joined.emit(peer_id, player_name)


func _reject(peer_id: int, reason: String, client_game_version: String) -> void:
	_log("rejecting peer %d (game version %s): %s" % [peer_id, client_game_version, reason])
	# The client hangs up when it gets this. Hanging up from here instead
	# would leave it listed as connected but unreachable until it confirms,
	# and everything sent to it meanwhile fails. Kick it only if it doesn't.
	_rejected.rpc_id(peer_id, reason)
	get_tree().create_timer(REJECT_HANG_UP_SEC).timeout.connect(func() -> void:
		if state == State.HOSTING and peer_id in multiplayer.get_peers() and not _roster.has(peer_id):
			_kick(peer_id))


# --- Client side --------------------------------------------------------------

func _on_connected_to_server() -> void:
	_configure_peer(HOST_PEER_ID)
	_log("connected, sending join request")
	_request_join.rpc_id(HOST_PEER_ID, local_player_name,
			handshake_override if not handshake_override.is_empty() else handshake_version())


func _on_connection_failed() -> void:
	if state == State.CONNECTING:
		_fail_connection("Could not connect. The host may be offline, full, or blocked by a firewall.")


func _on_server_disconnected() -> void:
	var reason := _disconnect_reason if not _disconnect_reason.is_empty() \
			else "Lost connection to the host."
	if state == State.CONNECTING:
		_fail_connection(reason)
		return
	_log("disconnected: %s" % reason)
	_close_transport()
	state = State.OFFLINE
	_roster.clear()
	_disconnect_reason = ""
	session_ended.emit(reason)


@rpc("authority", "call_remote", "reliable")
func _accept_join(roster: Dictionary) -> void:
	if state != State.CONNECTING:
		return
	_roster.clear()
	for peer_id: int in roster:
		_roster[peer_id] = str(roster[peer_id])
	state = State.CONNECTED
	_log("joined, players: %s" % [get_player_ids()])
	session_started.emit()
	for peer_id in get_player_ids():
		player_joined.emit(peer_id, _roster[peer_id])


@rpc("authority", "call_remote", "reliable")
func _add_roster_entry(peer_id: int, player_name: String) -> void:
	if state != State.CONNECTED:
		return
	_roster[peer_id] = player_name
	_log("player %d joined as \"%s\"" % [peer_id, player_name])
	player_joined.emit(peer_id, player_name)


@rpc("authority", "call_remote", "reliable")
func _remove_roster_entry(peer_id: int) -> void:
	if state != State.CONNECTED:
		return
	if _roster.erase(peer_id):
		_log("player %d left" % peer_id)
		player_left.emit(peer_id)


@rpc("authority", "call_remote", "reliable")
func _rejected(reason: String) -> void:
	# After this message has been handled: hanging up swaps the connection out.
	(func() -> void:
		if state == State.CONNECTING:
			_fail_connection(reason)).call_deferred()


@rpc("authority", "call_remote", "reliable")
func _host_closing() -> void:
	_disconnect_reason = "The host closed the game."


func _fail_connection(reason: String) -> void:
	_log("connection failed: %s" % reason)
	_close_transport()
	state = State.OFFLINE
	_roster.clear()
	_disconnect_reason = ""
	connection_failed.emit(reason)


func _log(message: String) -> void:
	var role: String = ["offline", "server" if _dedicated else "host", "connecting", "client"][state]
	var peer := multiplayer.multiplayer_peer
	var peer_id := 0
	if peer != null and peer.get_connection_status() != MultiplayerPeer.CONNECTION_DISCONNECTED:
		peer_id = peer.get_unique_id()
	print("[Network %s %d] %s" % [role, peer_id, message])


# --- Transport (ENet) ---------------------------------------------------------
# The only ENet-specific code in the project.

func _start_server(port: int, max_clients: int, bind_address: String) -> Error:
	var peer := ENetMultiplayerPeer.new()
	peer.set_bind_ip(bind_address)
	var error := peer.create_server(port, max_clients)
	if error != OK:
		return error
	peer.host.compress(compression)
	multiplayer.multiplayer_peer = peer
	return OK


func _start_client(address: String, port: int) -> Error:
	var peer := ENetMultiplayerPeer.new()
	var error := peer.create_client(address, port)
	if error != OK:
		return error
	peer.host.compress(compression)
	multiplayer.multiplayer_peer = peer
	return OK


func _has_transport() -> bool:
	return multiplayer.multiplayer_peer is ENetMultiplayerPeer


## Detaches the connection from the game immediately, but keeps servicing it
## for CLOSE_GRACE_SEC before closing. ENet reports a disconnect before any
## packets that arrived in the same update, and Godot drops those packets, so
## closing right after an RPC would lose it on the other side.
func _close_transport() -> void:
	if not _has_transport():
		return
	var peer := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	if _closing_peer != null:
		_finish_closing()
	if peer.get_connection_status() == MultiplayerPeer.CONNECTION_DISCONNECTED:
		peer.close()
		return
	if peer.host != null:
		peer.host.flush()
	_closing_peer = peer
	_closing_time_left = CLOSE_GRACE_SEC


func _finish_closing() -> void:
	_closing_peer.close()
	_closing_peer = null
	transport_closed.emit()


## Disconnects a peer after its queued packets (e.g. a rejection reason) are sent.
func _kick(peer_id: int) -> void:
	var peer := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if peer != null:
		peer.disconnect_peer(peer_id)


## Per-connection ENet settings:
## - drops a silent peer after about PEER_TIMEOUT_MS instead of ENet's ~30 s
##   default (can take longer: see "crashed player" in docs/KNOWN_ISSUES.md);
## - turns off ENet's packet throttle. Whenever the round trip time rises
##   above its recent average, ENet starts discarding unreliable packets
##   (movement inputs and snapshots) and only slowly stops again. Measured on
##   one loaded machine: a client lost 23% of its snapshots with no real loss
##   on the wire, and remote players stuttered. The game sends a few KB/s per
##   player and replaces every snapshot within 50 ms, so there is nothing to
##   gain from throttling.
func _configure_peer(peer_id: int) -> void:
	var peer := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if peer == null:
		return
	var packet_peer := peer.get_peer(peer_id)
	if packet_peer != null:
		packet_peer.set_timeout(32, PEER_TIMEOUT_MS / 2, PEER_TIMEOUT_MS)
		packet_peer.throttle_configure(THROTTLE_INTERVAL_MS, 2, 0)
