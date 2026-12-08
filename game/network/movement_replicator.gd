class_name MovementReplicator
extends Node
## Player movement over the network, for all players at once. Lives in the
## World (same path everywhere; the server is its authority).
##
## Client -> server: each player's MoveInput batches ([method send_inputs]),
## unreliable and ordered: they are repeated in later batches anyway, so a
## lost one needs no resend and a late one is useless.
##
## Server -> each client: one snapshot per [member snapshot_hz] tick with every
## player's position, facing and grounded flag, and for the receiving client's
## own player also the last input the server applied and the resulting
## velocity (for correcting its prediction). One packet per client instead of
## one per player per client; also unreliable and ordered (a newer snapshot
## replaces a lost one).
##
## This is also where "who needs to hear about whom" is decided
## ([method _recipients]): today everyone hears about everyone (4 players);
## distance-based relevance would go here.
##
## Snapshot format (little-endian):
##   u32 server time in milliseconds (wraps after 49 days; clients unwrap it)
##   u8  flags: HAS_OWN (the receiver's own player follows), FULL (every
##       other player is listed; otherwise a missing one hasn't changed)
##       own: u32 ack (0xFFFFFFFF = none yet), 3 x f32 position, 3 x f32
##            velocity, u8 grounded. Exact: the client replays from it.
##   u8  number of other players listed, then each (14 bytes):
##       u32 peer id, 3 x s16 position in cm (+-327 m), u16 yaw (a turn in
##       65536 steps), s8 head pitch, u8 flags (1 = on floor)
##
## Others are only listed while they change (and for RECENT_SNAPSHOTS after,
## so one lost packet doesn't leave them short of where they stopped), in
## every FULL snapshot (each KEYFRAME_EVERY-th, and the first few a client
## gets). Someone standing still costs nothing between keyframes.

## Snapshots per second. Changeable for benchmarking (Main's --snapshot-hz).
## Sent every whole number of physics ticks (see ticks_per_snapshot), so the
## rate actually used is the nearest the tick rate allows.
static var snapshot_hz := 20.0

const NO_ACK := 0xFFFFFFFF
## Server time advances one tick per physics tick, but physics can fall behind
## real time (a long frame runs at most 8 ticks): it is nudged towards real
## time by this fraction of the difference every tick, so clients' clock
## estimates don't drift and their buffers don't run dry...
const CLOCK_CORRECTION := 0.02
## ...unless it is this far off (a real hitch), when it is reset at once.
const MAX_CLOCK_DRIFT := 0.25
const OWN_BYTES := 4 + 12 + 12 + 1
const OTHER_BYTES := 4 + 6 + 2 + 1 + 1
const HEADER_BYTES := 4 + 1
const HAS_OWN := 1
const FULL := 2
## Positions travel in centimetres as 16-bit numbers: the level must fit in
## +-327 m (it is 128 m across).
const POSITION_SCALE := 100.0
## Every this many snapshots (1 s at 20 Hz) all players are listed.
const KEYFRAME_EVERY := 20
## A player keeps being listed for this many snapshots after their last change.
const RECENT_SNAPSHOTS := 4
## A new client gets this many full snapshots first.
const FIRST_FULL := 3

## Server: seconds since the session started, stamped on snapshots.
var server_time := 0.0
## Diagnostics: snapshots sent (server) / received (client).
var snapshots_sent := 0
var snapshots_received := 0
## Server: input batches refused (malformed, or from someone without a player).
var batches_refused := 0
## Diagnostics: payload bytes (before RPC and ENet headers) of snapshots sent
## and input batches received (server), and how many batches arrived.
var snapshot_bytes_sent := 0
var input_bytes_received := 0
var batches_received := 0
## Client: input batches sent.
var batches_sent := 0

var _ticks_since_snapshot := 0
## Server: snapshot rounds so far; per player peer id, the 10-byte encoded
## state last sent and the round it last changed; per client, rounds sent.
var _round := 0
var _encoded := {}
var _changed_round := {}
var _rounds_sent := {}
## Server: input batches per client. The game sends 30 a second; twice that
## (with a burst for a connection catching up) is never reached in play.
var _input_limiter := RateLimiter.new("input batches", 60.0, 30.0)
## Client: newest server time seen, in (unwrapped) milliseconds.
var _last_time_ms := -1
## Real time (seconds) when server_time was 0.
var _clock_start := -1.0


func _ready() -> void:
	# After the players have moved this tick.
	process_physics_priority = 100


## Client: sends a batch from MoveInput.encode_batch to the server.
func send_inputs(batch: PackedByteArray) -> void:
	if not multiplayer.is_server() and multiplayer.has_multiplayer_peer():
		_submit_inputs.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, batch)
		batches_sent += 1


func _physics_process(delta: float) -> void:
	if not multiplayer.is_server() or not Network.is_host():
		return
	_advance_clock(delta)
	if not Network.is_dedicated_server():
		for player in _players():
			if not player.is_local():
				player.record_simulated_state(server_time)
	_ticks_since_snapshot += 1
	if _ticks_since_snapshot < ticks_per_snapshot():
		return
	_ticks_since_snapshot = 0
	var players := _players()
	if players.is_empty():
		return
	_round += 1
	var records := _encode_players(players)
	var recipients := _recipients()
	for peer_id in _rounds_sent.keys():
		if not recipients.has(peer_id):
			_rounds_sent.erase(peer_id)
	for peer_id in recipients:
		_send_snapshot(peer_id, players, records)


## Physics ticks between snapshots: evenly spaced, which is what the clients'
## interpolation wants (3 at 60 Hz physics and 20 Hz snapshots).
static func ticks_per_snapshot() -> int:
	return maxi(1, roundi(Engine.physics_ticks_per_second / snapshot_hz))


func _advance_clock(delta: float) -> void:
	var real := Time.get_ticks_usec() / 1_000_000.0
	if _clock_start < 0.0:
		_clock_start = real
	server_time += delta
	var drift := (real - _clock_start) - server_time
	if absf(drift) > MAX_CLOCK_DRIFT:
		server_time += drift
	else:
		server_time += drift * CLOCK_CORRECTION


## Peers that get snapshots: every connected player except the server itself.
func _recipients() -> Array[int]:
	var peers: Array[int] = []
	for peer_id in Network.get_player_ids():
		if peer_id != multiplayer.get_unique_id():
			peers.append(peer_id)
	return peers


## Each player's 14-byte record for this round (peer id -> bytes), and
## which of them changed recently (key "changed": Array of peer ids).
func _encode_players(players: Array[Player]) -> Dictionary:
	var records := {}
	var changed: Array[int] = []
	var present := {}
	for player in players:
		var id := player.get_multiplayer_authority()
		present[id] = true
		var look := player.get_look()
		var record := PackedByteArray()
		record.resize(OTHER_BYTES)
		record.encode_u32(0, id)
		var cm := (player.global_position * POSITION_SCALE).round().clamp(Vector3.ONE * -32767.0, Vector3.ONE * 32767.0)
		record.encode_s16(4, int(cm.x))
		record.encode_s16(6, int(cm.y))
		record.encode_s16(8, int(cm.z))
		record.encode_u16(10, int(roundf(wrapf(look.x, -PI, PI) / TAU * 65536.0)) & 0xFFFF)
		record.encode_s8(12, int(roundf(clampf(look.y, -MoveInput.MAX_PITCH, MoveInput.MAX_PITCH) / MoveInput.MAX_PITCH * 127.0)))
		record.encode_u8(13, 1 if player.is_on_floor() else 0)
		records[id] = record
		if _encoded.get(id, PackedByteArray()) != record:
			_encoded[id] = record
			_changed_round[id] = _round
		if _round - int(_changed_round[id]) < RECENT_SNAPSHOTS:
			changed.append(id)
	for id in _encoded.keys():
		if not present.has(id):
			_encoded.erase(id)
			_changed_round.erase(id)
	return {"records": records, "changed": changed}


func _send_snapshot(peer_id: int, players: Array[Player], encoded: Dictionary) -> void:
	var own: Player = null
	for player in players:
		if player.get_multiplayer_authority() == peer_id:
			own = player
	var sent := int(_rounds_sent.get(peer_id, 0))
	_rounds_sent[peer_id] = sent + 1
	var full := sent < FIRST_FULL or _round % KEYFRAME_EVERY == 0
	var listed: Array = encoded.records.keys() if full else encoded.changed
	listed = listed.filter(func(id: int) -> bool: return id != peer_id)
	var bytes := PackedByteArray()
	bytes.resize(HEADER_BYTES + (OWN_BYTES if own != null else 0) + 1 + listed.size() * OTHER_BYTES)
	bytes.encode_u32(0, int(roundf(server_time * 1000.0)) & 0xFFFFFFFF)
	bytes.encode_u8(4, (HAS_OWN if own != null else 0) | (FULL if full else 0))
	var at := HEADER_BYTES
	if own != null:
		var state := own.get_owner_state()
		bytes.encode_u32(at, state.ack if state.ack >= 0 else NO_ACK)
		at = _encode_vector(bytes, at + 4, state.position)
		at = _encode_vector(bytes, at, state.velocity)
		bytes.encode_u8(at, 1 if state.grounded else 0)
		at += 1
	bytes.encode_u8(at, listed.size())
	at += 1
	for id: int in listed:
		var record: PackedByteArray = encoded.records[id]
		for i in OTHER_BYTES:
			bytes[at + i] = record[i]
		at += OTHER_BYTES
	_receive_snapshot.rpc_id(peer_id, bytes)
	snapshots_sent += 1
	snapshot_bytes_sent += bytes.size()


@rpc("any_peer", "call_remote", "unreliable_ordered", Network.CHANNEL_MOVEMENT)
func _submit_inputs(batch: PackedByteArray) -> void:
	if not multiplayer.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	batches_received += 1
	if not _input_limiter.allow(sender):
		batches_refused += 1
		return
	input_bytes_received += batch.size()
	var player := _player(sender)
	var inputs := MoveInput.decode_batch(batch)
	if player == null or inputs.is_empty():
		batches_refused += 1
		return
	player.receive_inputs(inputs)


@rpc("authority", "call_remote", "unreliable_ordered", Network.CHANNEL_MOVEMENT)
func _receive_snapshot(bytes: PackedByteArray) -> void:
	if bytes.size() < HEADER_BYTES + 1:
		return
	var time_ms := _unwrap_time(bytes.decode_u32(0))
	var flags := bytes.decode_u8(4)
	var at := HEADER_BYTES
	var own_state := {}
	if flags & HAS_OWN:
		if bytes.size() < at + OWN_BYTES + 1:
			return
		own_state = {"ack": bytes.decode_u32(at), "position": _decode_vector(bytes, at + 4),
				"velocity": _decode_vector(bytes, at + 16), "grounded": bytes.decode_u8(at + 28) == 1}
		at += OWN_BYTES
	var count := bytes.decode_u8(at)
	at += 1
	if bytes.size() != at + count * OTHER_BYTES:
		return
	if time_ms <= _last_time_ms:
		return  # late, older than one already used
	_last_time_ms = time_ms
	snapshots_received += 1
	var time := time_ms / 1000.0
	var me := _player(multiplayer.get_unique_id())
	if me != null and not own_state.is_empty() and own_state.ack != NO_ACK:
		me.receive_server_state(own_state)
	var listed := {}
	for i in count:
		var id := bytes.decode_u32(at)
		listed[id] = true
		var player := _player(id)
		if player != null:
			var position := Vector3(bytes.decode_s16(at + 4), bytes.decode_s16(at + 6),
					bytes.decode_s16(at + 8)) / POSITION_SCALE
			player.receive_snapshot(time, position, wrapf(bytes.decode_u16(at + 10) / 65536.0 * TAU, -PI, PI),
					bytes.decode_s8(at + 12) / 127.0 * MoveInput.MAX_PITCH, bytes.decode_u8(at + 13) & 1 == 1)
		at += OTHER_BYTES
	# Not listed: unchanged since the last snapshot.
	for player in _players():
		if player != me and not listed.has(player.get_multiplayer_authority()):
			player.hold_snapshot(time)


## Client: the snapshot's 32-bit millisecond time as a number that keeps
## growing past the wrap (49.7 days), relative to the newest one seen.
func _unwrap_time(low: int) -> int:
	if _last_time_ms < 0:
		return low
	var wrap := 1 << 32
	var candidate := (_last_time_ms - (_last_time_ms % wrap)) + low
	if candidate < _last_time_ms - (wrap >> 1):
		candidate += wrap
	elif candidate > _last_time_ms + (wrap >> 1):
		candidate -= wrap
	return candidate


func _players() -> Array[Player]:
	var found: Array[Player] = []
	for child in get_parent().get_node("Players").get_children():
		if child is Player and not child.is_queued_for_deletion():
			found.append(child)
	return found


func _player(peer_id: int) -> Player:
	return get_parent().get_node_or_null("Players/%d" % peer_id) as Player


static func _encode_vector(bytes: PackedByteArray, at: int, value: Vector3) -> int:
	bytes.encode_float(at, value.x)
	bytes.encode_float(at + 4, value.y)
	bytes.encode_float(at + 8, value.z)
	return at + 12


static func _decode_vector(bytes: PackedByteArray, at: int) -> Vector3:
	return Vector3(bytes.decode_float(at), bytes.decode_float(at + 4), bytes.decode_float(at + 8))
