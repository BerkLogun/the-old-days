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
##   f64 server time (seconds)
##   u8  1 if the receiver's own player follows, else 0
##       own: u32 ack (0xFFFFFFFF = none yet), 3 x f32 position, 3 x f32 velocity, u8 grounded
##   u8  number of other players, then each:
##       u32 peer id, 3 x f32 position, f32 yaw, f32 pitch, u8 flags (1 = on floor)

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
const OTHER_BYTES := 4 + 12 + 4 + 4 + 1

## Server: seconds since the session started, stamped on snapshots.
var server_time := 0.0
## Diagnostics: snapshots sent (server) / received (client).
var snapshots_sent := 0
var snapshots_received := 0
## Server: input batches refused (malformed, or from someone without a player).
var batches_refused := 0

var _ticks_since_snapshot := 0
## Real time (seconds) when server_time was 0.
var _clock_start := -1.0


func _ready() -> void:
	# After the players have moved this tick.
	process_physics_priority = 100


## Client: sends a batch from MoveInput.encode_batch to the server.
func send_inputs(batch: PackedByteArray) -> void:
	if not multiplayer.is_server() and multiplayer.has_multiplayer_peer():
		_submit_inputs.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, batch)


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
	for peer_id in _recipients():
		_send_snapshot(peer_id, players)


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


func _send_snapshot(peer_id: int, players: Array[Player]) -> void:
	var own: Player = null
	for player in players:
		if player.get_multiplayer_authority() == peer_id:
			own = player
	var bytes := PackedByteArray()
	bytes.resize(8 + 1 + (OWN_BYTES if own != null else 0) + 1
			+ (players.size() - (1 if own != null else 0)) * OTHER_BYTES)
	bytes.encode_double(0, server_time)
	var at := 8
	bytes.encode_u8(at, 1 if own != null else 0)
	at += 1
	if own != null:
		var state := own.get_owner_state()
		bytes.encode_u32(at, state.ack if state.ack >= 0 else NO_ACK)
		at = _encode_vector(bytes, at + 4, state.position)
		at = _encode_vector(bytes, at, state.velocity)
		bytes.encode_u8(at, 1 if state.grounded else 0)
		at += 1
	bytes.encode_u8(at, players.size() - (1 if own != null else 0))
	at += 1
	for player in players:
		if player == own:
			continue
		var look := player.get_look()
		bytes.encode_u32(at, player.get_multiplayer_authority())
		at = _encode_vector(bytes, at + 4, player.global_position)
		bytes.encode_float(at, look.x)
		bytes.encode_float(at + 4, look.y)
		bytes.encode_u8(at + 8, 1 if player.is_on_floor() else 0)
		at += 9
	_receive_snapshot.rpc_id(peer_id, bytes)
	snapshots_sent += 1


@rpc("any_peer", "call_remote", "unreliable_ordered")
func _submit_inputs(batch: PackedByteArray) -> void:
	if not multiplayer.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	var player := _player(sender)
	var inputs := MoveInput.decode_batch(batch)
	if player == null or inputs.is_empty():
		batches_refused += 1
		return
	player.receive_inputs(inputs)


@rpc("authority", "call_remote", "unreliable_ordered")
func _receive_snapshot(bytes: PackedByteArray) -> void:
	if bytes.size() < 10:
		return
	snapshots_received += 1
	var time := bytes.decode_double(0)
	var at := 8
	var has_own := bytes.decode_u8(at) == 1
	at += 1
	if has_own:
		if bytes.size() < at + OWN_BYTES + 1:
			return
		var ack := bytes.decode_u32(at)
		var position := _decode_vector(bytes, at + 4)
		var velocity := _decode_vector(bytes, at + 16)
		var grounded := bytes.decode_u8(at + 28) == 1
		at += OWN_BYTES
		var me := _player(multiplayer.get_unique_id())
		if me != null and ack != NO_ACK:
			me.receive_server_state({"ack": ack, "position": position, "velocity": velocity,
					"grounded": grounded})
	var count := bytes.decode_u8(at)
	at += 1
	if bytes.size() < at + count * OTHER_BYTES:
		return
	for i in count:
		var player := _player(bytes.decode_u32(at))
		if player != null:
			player.receive_snapshot(time, _decode_vector(bytes, at + 4), bytes.decode_float(at + 16),
					bytes.decode_float(at + 20), bytes.decode_u8(at + 24) & 1 == 1)
		at += OTHER_BYTES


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
