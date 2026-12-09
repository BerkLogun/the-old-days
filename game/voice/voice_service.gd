class_name VoiceService
extends Node
## Proximity voice chat over the network: who receives whose voice. Lives in
## the World as "Voice", so its path is the same on every machine (RPCs
## address nodes by path), like World/Chat. Plays nothing and opens no
## microphone: on a dedicated server this node is all of voice chat, and the
## Opus data passes through it as opaque bytes. Clients and the listen host
## also have a VoiceClient (game/voice/voice_client.gd) that records, encodes
## and plays; it talks to the network only through this node.
##
##   speaker's client  send_voice(packet)  -- _submit_voice, ch 2 -->  server
##   server            speaker = the connection's peer id; refused unless
##                     within the rate limit, a spawned player and a
##                     well-formed packet; then to every other player within
##                     hearing distance who receives voice:
##                     <-- _deliver_voice([speaker id] + packet), ch 2 --
##   listener          voice_received(speaker_id, packet)  (listen host: directly)
##
## A client never names itself or its listeners, so it can't speak as someone
## else or reach anyone out of range; _deliver_voice and _set_config are
## authority-only, so the engine refuses them from a client. Voice is
## unreliable (never resent, never waits behind anything) on its own ENet
## channel, apart from movement (channel 1) and the reliable RPCs (channel 0).
## See docs/VOICE.md (wire format: VoicePacket).

## A voice packet arrived for this machine. [param packet] is in the
## server's format: the speaker id, then the speaker's client packet at
## VoicePacket.SPEAKER_BYTES.
signal voice_received(speaker_id: int, packet: PackedByteArray)
## The server's hearing distances changed (see [method get_max_distance]).
signal config_changed

const LOG_PREFIX := "[Voice]"
## Refused packets are summed up in the log at most this often, so a flood
## doesn't flood the log too.
const LOG_EVERY_MS := 5000
## Why the server refused a packet (keys of [method get_stats]).
const REFUSED_RATE := "refused_rate"
const REFUSED_SENDER := "refused_sender"
const REFUSED_INVALID := "refused_invalid"

var _min_distance := VoiceConfig.MIN_DISTANCE
var _max_distance := VoiceConfig.MAX_DISTANCE
## Whether this machine wants voice (Settings.voice_enabled, via VoiceClient).
var _receiving := true
## Server: players who said they don't want voice (voice chat off).
var _muted_listeners: Dictionary[int, bool] = {}
var _limiter := RateLimiter.new("voice packets", VoiceConfig.RATE_PER_SECOND, VoiceConfig.RATE_BURST)
## Server: limits only the log lines about voice on/off. The change itself is
## always applied (the server must never disagree with the client), but a
## client toggling it in a loop can't fill the log.
var _toggle_log_limiter := RateLimiter.new("voice on/off log", 1.0, 5.0)
## Server: packets forwarded to each listener, for tests and diagnostics; a
## player's entry goes when they leave, so it stays bounded.
var _forwarded_to: Dictionary[int, int] = {}
## Server: refusals since the last log line, by reason.
var _refused_since_log: Dictionary[String, int] = {}
var _last_refusal_log_ms := -LOG_EVERY_MS

# Diagnostics (server: routing; clients: what arrived and left).
var packets_received := 0
var bytes_received := 0
var packets_forwarded := 0
var bytes_forwarded := 0
## Every refusal; split by reason in the three counters after it.
var packets_refused := 0
var refused_rate := 0
var refused_sender := 0
var refused_invalid := 0
var packets_sent := 0
var bytes_sent := 0
## Client: _deliver_voice calls that arrived, before any check; equals
## packets_delivered unless something was dropped here (voice off, our own
## id, malformed): what the server really sent us.
var packets_arrived := 0
var packets_delivered := 0


func _ready() -> void:
	Network.player_joined.connect(_on_player_joined)
	Network.player_left.connect(_on_player_left)
	Network.session_started.connect(_on_session_started)


## Full volume within this many metres (the server's value).
func get_min_distance() -> float:
	return _min_distance


## Nothing is heard (or sent) beyond this many metres (the server's value).
func get_max_distance() -> float:
	return _max_distance


## Sends one of this machine's client packets (VoicePacket format) to the
## server, which passes it on to the players in range. Nothing happens
## outside a session.
func send_voice(packet: PackedByteArray) -> void:
	if not Network.is_in_session():
		return
	packets_sent += 1
	bytes_sent += packet.size()
	if Network.is_host():
		_accept_voice(multiplayer.get_unique_id(), packet)
	else:
		_submit_voice.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, packet)


## Whether this machine wants to receive voice at all (voice chat on). Off:
## the server stops forwarding voice here, which also saves the bandwidth.
func set_receiving(enabled: bool) -> void:
	if enabled == _receiving:
		return
	_receiving = enabled
	if not Network.is_in_session():
		return  # sent when the session starts (_on_session_started)
	if Network.is_host():
		_set_listener(multiplayer.get_unique_id(), enabled)
	else:
		_set_receiving.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, enabled)


func is_receiving() -> bool:
	return _receiving


## Server: sets the hearing distance (clamped to VoiceConfig's limits) and
## tells every player. Not a number: ignored.
func set_hearing_distance(max_distance: float) -> void:
	if not Network.is_host() and Network.is_in_session():
		return
	if not is_finite(max_distance):
		push_warning("%s ignoring hearing distance %s" % [LOG_PREFIX, max_distance])
		return
	_max_distance = clampf(max_distance, VoiceConfig.MIN_HEARING_DISTANCE, VoiceConfig.MAX_HEARING_DISTANCE)
	_min_distance = minf(VoiceConfig.MIN_DISTANCE, _max_distance * 0.5)
	config_changed.emit()
	if Network.is_host():
		for peer_id in _remote_players():
			_set_config.rpc_id(peer_id, _min_distance, _max_distance)


## Counters for metrics and tests. "forwarded_to" maps each listener's peer
## id to the packets the server sent them (players still in the session).
func get_stats() -> Dictionary:
	return {"received": packets_received, "bytes_received": bytes_received,
			"forwarded": packets_forwarded, "bytes_forwarded": bytes_forwarded,
			"refused": packets_refused, REFUSED_RATE: refused_rate,
			REFUSED_SENDER: refused_sender, REFUSED_INVALID: refused_invalid,
			"sent": packets_sent, "bytes_sent": bytes_sent,
			"arrived": packets_arrived, "delivered": packets_delivered,
			"forwarded_to": _forwarded_to.duplicate()}


## Server: whether voice is forwarded to [param peer_id] (false once that
## player turned voice chat off).
func is_listener_receiving(peer_id: int) -> bool:
	return not _muted_listeners.has(peer_id)


## True if a listener at [param listener_position] gets the voice of a
## speaker at [param speaker_position] when the hearing distance is
## [param max_distance]: within it plus VoiceConfig.ROUTE_MARGIN, the
## boundary included.
static func is_within_reach(listener_position: Vector3, speaker_position: Vector3, max_distance: float) -> bool:
	var reach := max_distance + VoiceConfig.ROUTE_MARGIN
	return listener_position.distance_squared_to(speaker_position) <= reach * reach


# --- Server side --------------------------------------------------------------

## Untyped, with a default, on purpose: Godot sends a lone PackedByteArray
## argument raw, so an empty one arrives as no argument at all, and with a
## typed parameter the engine would log an error for that (or for any other
## type) on every such call from a broken or hostile client, at voice rates.
## This way they are refused and counted like any malformed packet.
@rpc("any_peer", "call_remote", "unreliable", Network.CHANNEL_VOICE)
func _submit_voice(packet: Variant = null) -> void:
	if Network.is_host():
		_accept_voice(multiplayer.get_remote_sender_id(),
				packet if packet is PackedByteArray else PackedByteArray())


## Untyped for the same reason as _submit_voice: a wrong type is ignored.
@rpc("any_peer", "call_remote", "reliable")
func _set_receiving(enabled: Variant = true) -> void:
	if Network.is_host() and enabled is bool:
		_set_listener(multiplayer.get_remote_sender_id(), enabled)


## Checks a packet from [param sender_id] (known from the connection) and
## passes it on to the players who can hear them.
func _accept_voice(sender_id: int, packet: PackedByteArray) -> void:
	packets_received += 1
	bytes_received += packet.size()
	# The rate first: then a flood costs a dictionary lookup per packet.
	if not _limiter.allow(sender_id):
		refused_rate += 1
		_refuse(sender_id, REFUSED_RATE)
		return
	var speaker := _player(sender_id)
	if speaker == null or Network.get_player_name(sender_id).is_empty():
		refused_sender += 1
		_refuse(sender_id, REFUSED_SENDER)
		return
	if not VoicePacket.is_valid_client_packet(packet):
		refused_invalid += 1
		_refuse(sender_id, REFUSED_INVALID)
		return
	var listeners := _listeners_of(speaker, sender_id)
	if listeners.is_empty():
		return
	var wrapped := VoicePacket.wrap_for_listener(sender_id, packet)
	var own_id := multiplayer.get_unique_id()
	for peer_id in listeners:
		if peer_id == own_id:
			_deliver_locally(wrapped)
		else:
			_deliver_voice.rpc_id(peer_id, wrapped)
			packets_forwarded += 1
			bytes_forwarded += wrapped.size()
			_forwarded_to[peer_id] = _forwarded_to.get(peer_id, 0) + 1


## Counts a refused packet; sums refusals up in the log at most every
## LOG_EVERY_MS (the metrics line has the totals).
func _refuse(sender_id: int, reason: String) -> void:
	packets_refused += 1
	_refused_since_log[reason] = _refused_since_log.get(reason, 0) + 1
	var now := Time.get_ticks_msec()
	if now - _last_refusal_log_ms < LOG_EVERY_MS:
		return
	_last_refusal_log_ms = now
	var parts: Array[String] = []
	var total := 0
	for key: String in _refused_since_log:
		parts.append("%d %s" % [_refused_since_log[key], key.trim_prefix("refused_")])
		total += _refused_since_log[key]
	_refused_since_log.clear()
	_log("refused %d packet(s) (%s), latest from peer %d" % [total, ", ".join(parts), sender_id])


## Server: everyone who should get [param speaker]'s voice: players other
## than the speaker who receive voice and stand within hearing distance (plus
## a margin) of the speaker's simulated position. The listen host's own id
## is included when it qualifies; a dedicated server never hears anything.
func _listeners_of(speaker: Player, speaker_id: int) -> Array[int]:
	var listeners: Array[int] = []
	var origin := speaker.global_position
	var connected := multiplayer.get_peers()
	var own_id := multiplayer.get_unique_id()
	for peer_id in Network.get_player_ids():
		if peer_id == speaker_id or _muted_listeners.has(peer_id):
			continue
		if peer_id == own_id:
			if Network.is_dedicated_server():
				continue
		elif not peer_id in connected:
			continue
		var listener := _player(peer_id)
		if listener != null and is_within_reach(listener.global_position, origin, _max_distance):
			listeners.append(peer_id)
	return listeners


func _set_listener(peer_id: int, enabled: bool) -> void:
	if Network.get_player_name(peer_id).is_empty() or enabled == is_listener_receiving(peer_id):
		return
	if enabled:
		_muted_listeners.erase(peer_id)
	else:
		_muted_listeners[peer_id] = true
	if _toggle_log_limiter.allow(peer_id):
		_log("%s %s voice" % [Network.get_player_name(peer_id), "receives" if enabled else "turned off"])


func _on_player_joined(peer_id: int, _player_name: String) -> void:
	if Network.is_host() and peer_id != multiplayer.get_unique_id() and peer_id in multiplayer.get_peers():
		_set_config.rpc_id(peer_id, _min_distance, _max_distance)


func _on_player_left(peer_id: int) -> void:
	_muted_listeners.erase(peer_id)
	_forwarded_to.erase(peer_id)


## Remote players who are still connected.
func _remote_players() -> Array[int]:
	var connected := multiplayer.get_peers()
	var ids: Array[int] = []
	for peer_id in Network.get_player_ids():
		if peer_id != multiplayer.get_unique_id() and peer_id in connected:
			ids.append(peer_id)
	return ids


func _player(peer_id: int) -> Player:
	var player := get_parent().get_node_or_null("Players/%d" % peer_id) as Player
	return player if player != null and not player.is_queued_for_deletion() else null


func _log(message: String) -> void:
	print("%s %s" % [LOG_PREFIX, message])


# --- Client side --------------------------------------------------------------

@rpc("authority", "call_remote", "unreliable", Network.CHANNEL_VOICE)
func _deliver_voice(packet: PackedByteArray) -> void:
	packets_arrived += 1
	_deliver_locally(packet)


@rpc("authority", "call_remote", "reliable")
func _set_config(min_distance: float, max_distance: float) -> void:
	if not is_finite(min_distance) or not is_finite(max_distance):
		return
	_max_distance = clampf(max_distance, VoiceConfig.MIN_HEARING_DISTANCE, VoiceConfig.MAX_HEARING_DISTANCE)
	_min_distance = clampf(min_distance, 0.1, _max_distance)
	config_changed.emit()


func _on_session_started() -> void:
	if _receiving:
		return
	if Network.is_host():
		_set_listener(multiplayer.get_unique_id(), false)
	else:
		_set_receiving.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, false)


## Checks the server's packet shape (speaker id + a valid client packet; the
## server checked it already, but nothing from the network is trusted to
## index into) and hands it to the VoiceClient. Never our own voice.
func _deliver_locally(packet: PackedByteArray) -> void:
	if not _receiving or not VoicePacket.is_valid_listener_packet(packet):
		return
	var speaker_id := packet.decode_u32(0)
	if speaker_id == multiplayer.get_unique_id():
		return
	packets_delivered += 1
	voice_received.emit(speaker_id, packet)
