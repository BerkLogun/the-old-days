class_name PlayerSync
extends Node
## Smooth motion of a player someone else controls, from the server's
## snapshots (MovementReplicator): snapshot interpolation. Each snapshot is
## stored with the server's timestamp and the player is drawn
## [member interpolation_delay] seconds in the past, blending between the two
## snapshots around that moment. Snapshots that arrive late or out of order
## are harmless; a lost one is simply skipped over. When snapshots stop, the
## player stays at the last one (no guessing ahead).

## How far in the past remote players are drawn. Two snapshot intervals
## (2 x 50 ms at 20 Hz) hide one lost or late packet. Changeable for
## benchmarking (Main's --interp-delay).
static var interpolation_delay := 0.1
## Snapshots further apart than this are treated as a teleport, not motion.
const TELEPORT_DISTANCE := 5.0
const MAX_SNAPSHOTS := 32
## When the clock estimate changes, playback speeds up or slows down by at most
## this fraction until it catches up, instead of skipping (a visible jump).
const MAX_TIME_WARP := 0.1
## If drawing falls this far behind the newest update (e.g. after a long
## hitch), jump straight to the current estimate instead of easing.
const MAX_LAG := 0.5
## Snapshots that arrive later than the fastest ones (jitter; Wi-Fi often
## delivers in bursts), or gaps where some were lost, would leave nothing to
## blend towards: the player would freeze, then jump. The delay grows by up to
## this much to cover the lateness seen recently...
const MAX_EXTRA_DELAY := 0.4
## ...and forgets it at this many seconds per second once the connection is
## steady again, so a calm connection goes back to the base delay.
const LATENESS_FORGET_RATE := 0.02
## How fast the extra delay is taken up (slow motion at this fraction of
## normal speed less) and given back (fast forward), in seconds per second.
const DELAY_GROW_RATE := 0.5
const DELAY_SHRINK_RATE := 0.05

var _snapshots: Array[Dictionary] = []
## Estimated (local clock - sender clock), including the network delay.
var _target_clock_offset := 0.0
## The offset actually used for drawing; follows the target gently.
var _clock_offset := 0.0
var _has_clock_offset := false
var _last_sample_time := 0.0
## Largest recent lateness of a snapshot (seconds), decaying over time.
var _late_peak := 0.0
var _last_arrival := 0.0
## Usual time between snapshots (seconds, sender clock): the shortest seen
## recently. A longer step means snapshots were lost.
var _interval := 0.0
## Extra drawing delay (seconds) on top of interpolation_delay; eases towards
## what _late_peak calls for.
var _extra_delay := 0.0


## Remote side: true once at least one update has arrived.
func has_state() -> bool:
	return not _snapshots.is_empty()


## How far in the past (seconds) the player is drawn now: the base
## interpolation_delay plus whatever recent jitter called for.
func get_delay() -> float:
	return interpolation_delay + _extra_delay


## Remote side: the interpolated state to draw at local time [param now]
## (seconds, default: the current time), as a Dictionary with position, yaw,
## pitch and on_floor. Call [method has_state] first.
func sample(now := _now()) -> Dictionary:
	var elapsed := clampf(now - _last_sample_time, 0.0, 0.25)
	_last_sample_time = now
	_clock_offset = move_toward(_clock_offset, _target_clock_offset, elapsed * MAX_TIME_WARP)
	# The base delay already covers half its length of lateness.
	var wanted := clampf(_late_peak - interpolation_delay * 0.5, 0.0, MAX_EXTRA_DELAY)
	_extra_delay = move_toward(_extra_delay, wanted,
			elapsed * (DELAY_GROW_RATE if wanted > _extra_delay else DELAY_SHRINK_RATE))
	var render_time := now - _clock_offset - get_delay()
	if not _snapshots.is_empty() and _snapshots.back().time - render_time > MAX_LAG + _extra_delay:
		_clock_offset = _target_clock_offset
		render_time = now - _clock_offset - get_delay()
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


## Like add_snapshot with the same state as the newest one: the sender said
## nothing changed up to [param sent]. Nothing to repeat before the first.
func repeat_last(sent: float, now: float) -> void:
	if _snapshots.is_empty():
		return
	var last: Dictionary = _snapshots.back()
	add_snapshot(sent, now, last.position, last.yaw, last.pitch, last.on_floor)


## Stores a snapshot taken at server time [param sent] that arrived at local
## time [param now] (seconds).
func add_snapshot(sent: float, now: float, position: Vector3, yaw: float, pitch: float,
		on_floor: bool) -> void:
	# The smallest (local - sender) difference seen is the best estimate of the
	# clock offset plus the fastest delivery time. Let it creep up slowly so a
	# lasting increase in latency is eventually accepted instead of stuttering.
	var offset := now - sent
	if not _has_clock_offset:
		_target_clock_offset = offset
		_clock_offset = offset
		_last_sample_time = now
		_last_arrival = now
		_has_clock_offset = true
	var newer: bool = _snapshots.is_empty() or sent > _snapshots.back().time
	if newer:
		# How long the drawing had to wait for this one beyond the usual: its
		# own lateness, plus the gap left by any lost before it. (A stale one
		# that is dropped anyway doesn't call for more delay.)
		var late := offset - _target_clock_offset
		if not _snapshots.is_empty():
			var step: float = sent - _snapshots.back().time
			_interval = step if _interval <= 0.0 or step < _interval else lerpf(_interval, step, 0.02)
			if step < MAX_LAG:  # (a longer one is a pause, e.g. a server hitch)
				late += maxf(step - _interval, 0.0)
		_late_peak = maxf(late, _late_peak - maxf(now - _last_arrival, 0.0) * LATENESS_FORGET_RATE)
		_last_arrival = now
	if offset < _target_clock_offset:
		_target_clock_offset = offset
	else:
		_target_clock_offset = lerpf(_target_clock_offset, offset, 0.01)

	if not newer:
		return  # Out of order or duplicate.
	_snapshots.append({
		"time": sent,
		"position": position,
		"yaw": yaw,
		"pitch": pitch,
		"on_floor": on_floor,
	})
	if _snapshots.size() > MAX_SNAPSHOTS:
		_snapshots.pop_front()


## Local clock used for interpolation, in seconds.
static func _now() -> float:
	return Time.get_ticks_usec() / 1_000_000.0
