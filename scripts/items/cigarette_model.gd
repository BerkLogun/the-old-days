class_name CigaretteModel
extends Node3D
## Low-poly cigarette. Points along -Z (filter at the origin, tip forward).
## Visual only: whoever owns it decides when it is lit and how much is left.

## Paper length of a fresh cigarette (metres).
const PAPER_LENGTH := 0.062

var _lit := false
var _glow := 0.0

@onready var _paper: Node3D = $Body/Paper
@onready var _ember: MeshInstance3D = $Body/Ember
@onready var _tip_smoke: CPUParticles3D = $Body/Ember/TipSmoke
@onready var _ember_material: StandardMaterial3D = _ember.get_surface_override_material(0)


func _ready() -> void:
	set_lit(false)


func set_lit(lit: bool) -> void:
	_lit = lit
	_ember.visible = lit
	_tip_smoke.emitting = lit
	if not lit:
		_glow = 0.0


## How much is left, 0..1. The paper burns down from the tip.
func set_remaining(fraction: float) -> void:
	var f := clampf(fraction, 0.05, 1.0)
	_paper.scale.y = f
	_paper.position.y = 0.022 + PAPER_LENGTH * f * 0.5
	_ember.position.y = 0.022 + PAPER_LENGTH * f + 0.002


## Makes the ember glow brighter for a moment (someone is taking a drag).
func flare(seconds: float) -> void:
	_glow = seconds


## Stops new smoke (e.g. a dropped butt going out) but lets old smoke fade.
func stop_smoke() -> void:
	_tip_smoke.emitting = false


func _process(delta: float) -> void:
	if not _lit:
		return
	_glow = maxf(_glow - delta, 0.0)
	var flicker := 0.85 + 0.15 * sin(Time.get_ticks_msec() * 0.013)
	_ember_material.emission_energy_multiplier = (1.0 + (3.0 if _glow > 0.0 else 0.0)) * flicker
