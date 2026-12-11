class_name DrunkWalk
extends RefCounted
## Local player only: how a dizzy player (Intoxication) fails to walk straight.
##
## It bends the player's own movement intent before it becomes a MoveInput:
## the feet drift sideways in slow waves (a zigzag), the heading wanders off on
## its own, every now and then the player lurches (a stumble), and very drunk
## they shuffle about even standing still. The server simulates those inputs
## like any others, so everyone sees the player stagger, the prediction stays
## exact (the inputs are what was simulated) and nothing new goes over the
## network. A cheat could walk straight; nobody would want to.
##
## Strength grows with dizziness without a ceiling, like the other effects.

## Below this dizziness the walk is straight.
const STAGGER_FROM := 0.3
## Per unit of dizziness past STAGGER_FROM:
## sideways drift while walking (fraction of the walking input) ...
const DRIFT := 0.55
## ... how fast the heading wanders (radians per second) ...
const WANDER := 0.3
## ... and how hard a stumble pushes (fraction of full input).
const STUMBLE := 0.45
## Standing still, the shuffle starts this far past STAGGER_FROM.
const SHUFFLE_FROM := 0.7
const SHUFFLE := 0.2
## Never more than this (the heading turns at most this fast).
const MAX_WANDER := 2.5

var _clock := 0.0
var _stumble_in := 3.0
var _stumble_left := 0.0
var _stumble_direction := Vector2.ZERO
var _rng := RandomNumberGenerator.new()


func _init(seed_value := 0) -> void:
	if seed_value != 0:
		_rng.seed = seed_value
	else:
		_rng.randomize()
	_clock = _rng.randf() * 100.0


## One physics tick: [param move] is what the player asks for (as
## PlayerInput.get_move: x right, y back), [param dizziness] from
## Intoxication. Returns { "move": Vector2, "turn": float } where turn is how
## much the heading wanders this tick (radians, added to the yaw).
func steer(move: Vector2, dizziness: float, delta: float) -> Dictionary:
	var f := maxf(dizziness - STAGGER_FROM, 0.0)
	if f <= 0.0:
		_stumble_left = 0.0
		return {"move": move, "turn": 0.0}
	_clock += delta * (1.0 + 0.2 * f)
	var t := _clock
	var walking := clampf(move.length(), 0.0, 1.0)
	var steered := move
	# Feet drift sideways in uneven waves while walking.
	var drift := (0.7 * sin(t * 1.3) + 0.3 * sin(t * 3.1 + 2.0)) * DRIFT * f
	steered.x += drift * walking
	# Lurching forward and holding back.
	steered.y *= 1.0 + 0.3 * minf(f, 2.0) * sin(t * 2.2 + 0.7)
	# Standing still, very drunk: shuffling about.
	if f > SHUFFLE_FROM:
		var shuffle := minf((f - SHUFFLE_FROM) * SHUFFLE, 0.7) * (1.0 - walking)
		steered += Vector2(sin(t * 0.9 + 1.0), cos(t * 0.7)) * shuffle
	# Every now and then, a stumble.
	_stumble_in -= delta
	if _stumble_in <= 0.0:
		_stumble_left = _rng.randf_range(0.3, 0.6)
		var side := -1.0 if _rng.randf() < 0.5 else 1.0
		_stumble_direction = Vector2(side, _rng.randf_range(-0.6, 0.4)).normalized()
		_stumble_in = _rng.randf_range(4.0, 9.0) / (1.0 + f)
	if _stumble_left > 0.0:
		_stumble_left -= delta
		steered += _stumble_direction * minf(STUMBLE * f, 1.2)
	var turn := clampf((0.6 * sin(t * 0.55 + 0.3) + 0.4 * sin(t * 1.7)) * WANDER * f, -MAX_WANDER, MAX_WANDER) * delta
	return {"move": steered.limit_length(1.0), "turn": turn}


## True while a stumble is pushing (for tests).
func is_stumbling() -> bool:
	return _stumble_left > 0.0
