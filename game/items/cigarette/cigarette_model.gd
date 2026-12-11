class_name CigaretteModel
extends ItemModel
## Cigarette (model: assets/models/props/Prop_Cigarette_01.glb, from Blender).
## Points along -Z (filter at the origin, tip forward); Body's local +Y runs
## along it. Markers: "Tip" (the burning end; follows the ember as it burns down).
##
## Plays lighting (the lighter comes up to the tip, the ember catches) and
## drags (hand to mouth, ember glows, smoke breathed out).

const EXHALE_SCENE: PackedScene = preload("res://game/items/cigarette/exhale_smoke.tscn")

## Ember brightness between drags (and how much it flickers); 1 while drawn on.
const EMBER_IDLE := 0.72
const EMBER_IDLE_FLICKER := 0.1
## A dropped, lit cigarette keeps smouldering this long (seconds).
const SMOULDER_TIME := 8.0

# Moments within the animations (seconds from the start of the event).
const LIGHTER_ON_AT := 0.45
const CATCHES_AT := 1.15
const LIGHTER_OFF_AT := 1.45
const DRAG_GLOW_AT := 0.5
const DRAG_GLOW_TIME := 0.8
## Lowered after the next drag could follow on (CigaretteDefinition
## drag_continue_at), so a held drag keeps the cigarette at the lips.
const DRAG_LOWER_AT := 1.6
const EXHALE_AT := 1.95

## First person: in the right hand, angled a little inwards.
const FP_IN_HAND := Vector3(-0.034, 0.012, -0.03)
const FP_YAW_DEGREES := 12.0

var _lit := false
## Drags drawn in one go (held: each follows on the last); the breath out
## after them is that much bigger.
var _drags_in_a_row := 0
var _glow := 0.0
## While lighting: not shown lit until the flame reaches it, even if the
## host's "lit" state arrives earlier.
var _waiting_for_flame := false

@onready var _paper: Node3D = $Body/Paper
@onready var _ember: MeshInstance3D = $Body/Ember
@onready var _tip_smoke: CPUParticles3D = $Body/Ember/TipSmoke
## Where the paper starts and how long it is unburnt, measured from the model.
@onready var _paper_base: float = _paper.position.y
@onready var _paper_length: float = (_paper as MeshInstance3D).get_aabb().end.y
## Each cigarette glows on its own, so it gets its own copy of the material.
@onready var _ember_material: StandardMaterial3D = _ember.get_active_material(0).duplicate()


func _ready() -> void:
	_ember.set_surface_override_material(0, _ember_material)
	set_lit(false)


func show_state(state: Dictionary) -> void:
	set_lit(state.get("lit", false) and not _waiting_for_flame)
	set_remaining((definition as CigaretteDefinition).remaining(state))


## Lying on the ground; a lit one smoulders for a while, then goes out.
func show_dropped(state: Dictionary) -> Transform3D:
	show_state(state)
	if _lit:
		get_tree().create_timer(SMOULDER_TIME).timeout.connect(set_lit.bind(false))
	# On its side: lift it by its radius.
	return Transform3D(Basis.IDENTITY, Vector3(0.0, 0.005, 0.03))


func play(event: StringName, hands: HeldItemPresenter) -> void:
	match event:
		CigaretteDefinition.LIGHT:
			var lighter := hands.get_model((definition as CigaretteDefinition).lighter_id) as LighterModel
			_waiting_for_flame = true
			set_lit(false)
			hands.show_tool(lighter, &"FlameTip", &"Tip")
			hands.pose(&"mouth", &"tool")
			hands.at(LIGHTER_ON_AT, lighter.set_flame.bind(true))
			hands.at(CATCHES_AT, _catch)
			hands.at(LIGHTER_OFF_AT, lighter.set_flame.bind(false))
		CigaretteDefinition.DRAG:
			hands.pose(&"mouth")
			_drags_in_a_row = _drags_in_a_row + 1 if hands.continuing else 1
			# Drawing on it still: the ember keeps glowing.
			hands.at(0.0 if hands.continuing else DRAG_GLOW_AT, flare.bind(DRAG_GLOW_TIME))
			hands.at(DRAG_LOWER_AT, hands.pose.bind(&"hold"))
			hands.at(EXHALE_AT, _exhale.bind(hands))


## Breathes out what was drawn in: the more drags in a row, the more smoke.
func _exhale(hands: HeldItemPresenter) -> void:
	var smoke := hands.spawn_at_mouth(EXHALE_SCENE) as ExhaleSmoke
	if smoke != null:
		smoke.set_strength(_drags_in_a_row)
	_drags_in_a_row = 0


## How many drags the next breath out holds (for tests).
func drags_in_a_row() -> int:
	return _drags_in_a_row


func end_event() -> void:
	if _waiting_for_flame:
		_waiting_for_flame = false
		set_lit(true)


func _catch() -> void:
	_waiting_for_flame = false
	set_lit(true)
	flare(0.6)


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
	_ember.position.y = _paper_base + _paper_length * f


## Makes the ember glow brighter for a moment (someone is taking a drag).
func flare(seconds: float) -> void:
	_glow = seconds


## Stops new smoke (e.g. a dropped butt going out) but lets old smoke fade.
func stop_smoke() -> void:
	_tip_smoke.emitting = false


func fp_in_hand() -> Transform3D:
	return Transform3D(Basis(Vector3.UP, deg_to_rad(FP_YAW_DEGREES)), FP_IN_HAND)


## Held between the fingers, pointing forward and down; at the mouth the
## filter slides to the lips.
func tp_place(hands: ThirdPersonItems, at_mouth: float) -> void:
	var body := hands.body_basis()
	var forward := -body.z
	var hand := hands.right_hand.global_position
	var lips := hands.mouth.global_position
	var held_dir := (forward + body.x * 0.35 - body.y * 0.6).normalized()
	var smoking_dir := (forward + body.x * 0.45 - body.y * 0.3).normalized()
	var tip_dir := held_dir.slerp(smoking_dir, at_mouth)
	place(Basis.looking_at(tip_dir, body.y), hand.lerp(lips + forward * 0.01, at_mouth))


func _process(delta: float) -> void:
	if not _lit:
		return
	_glow = maxf(_glow - delta, 0.0)
	var flicker := 0.5 + 0.5 * sin(Time.get_ticks_msec() * 0.013)
	var brightness := 1.0 if _glow > 0.0 else EMBER_IDLE + (EMBER_IDLE_FLICKER * flicker)
	_ember_material.albedo_color = Color(brightness, brightness, brightness)
