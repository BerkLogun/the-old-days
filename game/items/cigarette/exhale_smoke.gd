class_name ExhaleSmoke
extends CPUParticles3D
## One breath of smoke. Emits once and frees itself when the smoke has faded.
##
## While it is still breathing out, the emitter follows the mouth it came from
## ([member follow]): walk or turn and the stream comes from where the mouth
## is now, while the puffs already out stay in the air (world coordinates).
## A longer drag breathes out more smoke ([method set_strength]).

## The base breath (strength 1) is the scene's own settings; each extra
## strength step adds this much of it.
const MORE_PER_STRENGTH := 0.6
const MAX_AMOUNT := 240
const MAX_LIFETIME := 6.0

## Where the smoke comes from (the mouth), followed while breathing out; null
## to stay put.
var follow: Node3D
## Seconds the stream lasts (the rest of the lifetime the puffs just drift).
var breath_time := 0.0

var _elapsed := 0.0


func _ready() -> void:
	# Started on the next frame, so set_strength called right after spawning
	# still changes this breath.
	_start.call_deferred()


## How big the breath is: 1 for one drag, n for n drags drawn in one go.
## More, bigger, faster, longer-lasting puffs, breathed out over longer.
func set_strength(strength: float) -> void:
	var more := maxf(strength - 1.0, 0.0) * MORE_PER_STRENGTH
	amount = mini(int(amount * (1.0 + more)), MAX_AMOUNT)
	lifetime = minf(lifetime * (1.0 + 0.25 * more), MAX_LIFETIME)
	explosiveness = maxf(explosiveness - 0.08 * more, 0.1)
	initial_velocity_min *= 1.0 + 0.2 * more
	initial_velocity_max *= 1.0 + 0.25 * more
	scale_amount_min *= 1.0 + 0.25 * more
	scale_amount_max *= 1.0 + 0.3 * more
	spread = minf(spread * (1.0 + 0.15 * more), 45.0)


func _start() -> void:
	breath_time = lifetime * (1.0 - explosiveness)
	_place()
	emitting = true
	finished.connect(queue_free)


func _process(delta: float) -> void:
	_elapsed += delta
	if _elapsed <= breath_time + 0.1:
		_place()


func _place() -> void:
	if is_instance_valid(follow) and follow.is_inside_tree():
		global_transform = follow.global_transform
