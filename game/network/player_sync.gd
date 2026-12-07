class_name PlayerSync
extends MultiplayerSynchronizer
## Network state of one player: position, view direction and grounded flag.
##
## The player's owner writes its state with [method capture] every physics
## tick; this synchronizer sends it ~20 times a second (replication_interval)
## over an unreliable channel. Godot only accepts these updates from the
## node's multiplayer authority, so a client can't move someone else's player.
## The host relays each client's updates to the other clients.
##
## Everyone else turns the updates into smooth motion with snapshot
## interpolation: each update is stored with the sender's timestamp and the
## player is drawn [constant INTERPOLATION_DELAY] seconds in the past,
## blending between the two snapshots around that moment. Updates that arrive
## late or out of order are harmless; a lost update is simply skipped over.

## How far in the past remote players are drawn. Two send intervals (2 x 50 ms)
## hides one lost or late packet.
const INTERPOLATION_DELAY := 0.1
## Snapshots further apart than this are treated as a teleport, not motion.
const TELEPORT_DISTANCE := 5.0
const MAX_SNAPSHOTS := 32
## When the clock estimate changes, playback speeds up or slows down by at most
## this fraction until it catches up, instead of skipping (a visible jump).
const MAX_TIME_WARP := 0.1
## If drawing falls this far behind the newest update (e.g. after a long
## hitch), jump straight to the current estimate instead of easing.
const MAX_LAG := 0.5
## The send clock is steered towards real time by this fraction of the
## difference every physics tick, so drift is corrected without a visible step...
const SEND_CLOCK_CORRECTION := 0.02
## ...unless it is this far off (a real hitch), when it is reset at once.
const MAX_SEND_CLOCK_DRIFT := 0.25

# Replicated (see the replication config in player.tscn). Written by the owner.
var net_time := 0.0
var net_position := Vector3.ZERO
var net_yaw := 0.0
var net_pitch := 0.0
var net_on_floor := true

var _snapshots: Array[Dictionary] = []
## Estimated (local clock - sender clock), including the network delay.
var _target_clock_offset := 0.0
## The offset actually used for drawing; follows the target gently.
var _clock_offset := 0.0
var _has_clock_offset := false
var _last_sample_time := 0.0
## Owner side: timestamp clock for outgoing state (see capture).
var _send_clock := -1.0


func _ready() -> void:
	synchronized.connect(func() -> void: record_snapshot(_now()))


## Owner side: records the state to send with the next update. Call it once per
## physics tick, after moving.
##
## Timestamps advance by one physics tick per call, because physics steps
## sometimes run back-to-back to catch up and raw wall-clock stamps would make
## evenly spaced positions look unevenly timed. Physics time also drifts
## slowly from real time, so the clock is nudged towards real time a little
## every tick (and reset after a long hitch); receivers never fall behind and
## never see a sudden step in the timestamps.
func capture(position: Vector3, yaw: float, pitch: float, on_floor: bool) -> void:
	var now := _now()
	_send_clock += 1.0 / Engine.physics_ticks_per_second
	var drift := now - _send_clock
	if _send_clock < 0.0 or absf(drift) > MAX_SEND_CLOCK_DRIFT:
		_send_clock = now
	else:
		_send_clock += drift * SEND_CLOCK_CORRECTION
	net_time = _send_clock
	net_position = position
	net_yaw = yaw
	net_pitch = pitch
	net_on_floor = on_floor


## Remote side: true once at least one update has arrived.
func has_state() -> bool:
	return not _snapshots.is_empty()


## Remote side: the interpolated state to draw at local time [param now]
## (seconds, default: the current time), as a Dictionary with position, yaw,
## pitch and on_floor. Call [method has_state] first.
func sample(now := _now()) -> Dictionary:
	var elapsed := clampf(now - _last_sample_time, 0.0, 0.25)
	_last_sample_time = now
	_clock_offset = move_toward(_clock_offset, _target_clock_offset, elapsed * MAX_TIME_WARP)
	var render_time := now - _clock_offset - INTERPOLATION_DELAY
	if not _snapshots.is_empty() and _snapshots.back().time - render_time > MAX_LAG:
		_clock_offset = _target_clock_offset
		render_time = now - _clock_offset - INTERPOLATION_DELAY
	# Drop snapshots that are entirely in the past, keeping one before render_time.
	while _snapshots.size() >= 2 and _snapshots[1].time <= render_time:
		_snapshots.pop_front()
	var from: Dictionary = _snapshots[0]
	if _snapshots.size() == 1 or render_time <= from.time:
		return from
	var to: Dictionary = _snapshots[1]
	if from.position.distance_to(to.position) > TELEPORT_DISTANCE:
		return to
	var t := clampf((render_time - from.time) / maxf(to.time - from.time, 0.0001), 0.0, 1.0)
	return {
		"position": from.position.lerp(to.position, t),
		"yaw": lerp_angle(from.yaw, to.yaw, t),
		"pitch": lerpf(from.pitch, to.pitch, t),
		"on_floor": to.on_floor if t > 0.5 else from.on_floor,
		"time": render_time,
	}


## Remote side: stores the just-received net_* values, which arrived at local
## time [param now]. Called automatically when an update arrives.
func record_snapshot(now: float) -> void:
	# The smallest (local - sender) difference seen is the best estimate of the
	# clock offset plus the fastest delivery time. Let it creep up slowly so a
	# lasting increase in latency is eventually accepted instead of stuttering.
	var offset := now - net_time
	if not _has_clock_offset:
		_target_clock_offset = offset
		_clock_offset = offset
		_last_sample_time = now
		_has_clock_offset = true
	elif offset < _target_clock_offset:
		_target_clock_offset = offset
	else:
		_target_clock_offset = lerpf(_target_clock_offset, offset, 0.01)

	if not _snapshots.is_empty() and net_time <= _snapshots.back().time:
		return  # Out of order or duplicate.
	_snapshots.append({
		"time": net_time,
		"position": net_position,
		"yaw": net_yaw,
		"pitch": net_pitch,
		"on_floor": net_on_floor,
	})
	if _snapshots.size() > MAX_SNAPSHOTS:
		_snapshots.pop_front()


## Local clock used for interpolation, in seconds.
static func _now() -> float:
	return Time.get_ticks_usec() / 1_000_000.0
