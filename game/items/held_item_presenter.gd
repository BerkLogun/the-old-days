class_name HeldItemPresenter
extends Node3D
## Shows a player's items and plays their smoking / drinking animations.
##
## Driven entirely by PlayerItems: [signal PlayerItems.state_changed] says
## what should be visible (works for players who joined late), and
## [signal PlayerItems.event_played] triggers one-shot animations. This class
## owns the timing of each animation (when the lighter flames, when the ember
## catches, when smoke is exhaled); subclasses decide how hands and arms move:
## FirstPersonItems (your own view) and ThirdPersonItems (everyone else's).

const CIGARETTE_SCENE: PackedScene = preload("res://game/items/cigarette/cigarette.tscn")
const BEER_CAN_SCENE: PackedScene = preload("res://game/items/beer/beer_can.tscn")
const LIGHTER_SCENE: PackedScene = preload("res://game/items/lighter/lighter.tscn")
const EXHALE_SCENE: PackedScene = preload("res://game/items/cigarette/exhale_smoke.tscn")

# Moments within the lighting / drag / sip animations (seconds from start).
const LIGHTER_ON_AT := 0.45
const CIGARETTE_CATCHES_AT := 1.15
const LIGHTER_OFF_AT := 1.45
const DRAG_GLOW_AT := 0.5
const DRAG_GLOW_TIME := 0.8
const DRAG_LOWER_AT := 1.35
const SIP_LOWER_AT := 1.7

var items: PlayerItems

var _cigarette: CigaretteModel
var _can: BeerCanModel
var _lighter: LighterModel
var _sequence: Tween
## True while the lighting animation runs: the cigarette only looks lit once
## the flame reaches it, even if the host's "lit" state arrived earlier.
var _lighting := false
## Same for the can's tab while the opening animation runs.
var _opening := false


## Connects to [param player_items] and builds the item models.
func setup(player_items: PlayerItems) -> void:
	items = player_items
	_cigarette = CIGARETTE_SCENE.instantiate() as CigaretteModel
	_can = BEER_CAN_SCENE.instantiate() as BeerCanModel
	_lighter = LIGHTER_SCENE.instantiate() as LighterModel
	_attach_models(_cigarette, _can, _lighter)
	_lighter.visible = false
	items.state_changed.connect(_refresh)
	items.event_played.connect(_on_event)
	_refresh()


# --- Subclass hooks -----------------------------------------------------------

## Parent the three models to the right hands.
func _attach_models(_cig: Node3D, _beer: Node3D, _light: Node3D) -> void:
	pass


## Resting pose: holding something, or nothing.
func _pose_rest(_holding: bool) -> void:
	pass


## Item raised to the mouth (drag or sip).
func _pose_to_mouth(_item: PlayerItems.Item) -> void:
	pass


## Cigarette at the mouth, lighter coming up to it.
func _pose_lighting() -> void:
	pass


## Short gesture for equip / put away / drop / open.
func _pose_gesture(_event: PlayerItems.Event) -> void:
	pass


## Where breathed-out smoke comes from (faces the way it is blown).
func _mouth() -> Node3D:
	return self


# --- Shared logic -------------------------------------------------------------

func _refresh() -> void:
	if items == null:
		return
	_cigarette.visible = items.equipped == PlayerItems.Item.CIGARETTE
	_can.visible = items.equipped == PlayerItems.Item.BEER
	_cigarette.set_lit(items.cigarette_lit and not _lighting)
	_cigarette.set_remaining(float(items.drags_left) / PlayerItems.DRAGS_PER_CIGARETTE)
	if not _opening:
		_can.set_open(items.beer_open)
	if not _is_sequence_running():
		_pose_rest(items.equipped != PlayerItems.Item.NONE)


func _on_event(event: PlayerItems.Event) -> void:
	if _sequence != null:
		_sequence.kill()
	_lighting = false
	_opening = false
	_lighter.visible = false
	_lighter.set_flame(false)
	_sequence = create_tween()
	match event:
		PlayerItems.Event.LIGHT:
			_lighting = true
			_cigarette.set_lit(false)
			_lighter.visible = true
			_pose_lighting()
			_sequence.tween_callback(_lighter.set_flame.bind(true)).set_delay(LIGHTER_ON_AT)
			_sequence.tween_callback(_cigarette_catches).set_delay(CIGARETTE_CATCHES_AT - LIGHTER_ON_AT)
			_sequence.tween_callback(_lighter.set_flame.bind(false)).set_delay(LIGHTER_OFF_AT - CIGARETTE_CATCHES_AT)
			_sequence.tween_callback(_finish).set_delay(PlayerItems.LIGHT_TIME - LIGHTER_OFF_AT)
		PlayerItems.Event.DRAG:
			_pose_to_mouth(PlayerItems.Item.CIGARETTE)
			_sequence.tween_callback(_cigarette.flare.bind(DRAG_GLOW_TIME)).set_delay(DRAG_GLOW_AT)
			_sequence.tween_callback(_pose_rest.bind(true)).set_delay(DRAG_LOWER_AT - DRAG_GLOW_AT)
			_sequence.tween_callback(_exhale).set_delay(PlayerItems.EXHALE_AT - DRAG_LOWER_AT)
			_sequence.tween_callback(_finish).set_delay(PlayerItems.DRAG_TIME - PlayerItems.EXHALE_AT)
		PlayerItems.Event.SIP:
			_pose_to_mouth(PlayerItems.Item.BEER)
			_sequence.tween_callback(_pose_rest.bind(true)).set_delay(SIP_LOWER_AT)
			_sequence.tween_callback(_finish).set_delay(PlayerItems.SIP_TIME - SIP_LOWER_AT)
		PlayerItems.Event.OPEN:
			_pose_gesture(event)
			_opening = true
			_can.set_open(false)
			_can.set_open(true, true)
			_sequence.tween_callback(_finish).set_delay(PlayerItems.OPEN_TIME)
		_:
			_pose_gesture(event)
			_sequence.tween_callback(_finish).set_delay(PlayerItems.duration_of(event))


func _cigarette_catches() -> void:
	_lighting = false
	_cigarette.set_lit(true)
	_cigarette.flare(0.6)


func _exhale() -> void:
	var world := get_tree().get_first_node_in_group(World.GROUP) as Node3D
	if world == null:
		return
	var smoke := EXHALE_SCENE.instantiate() as Node3D
	world.add_child(smoke)
	smoke.global_transform = _mouth().global_transform


func _finish() -> void:
	_lighting = false
	_opening = false
	_lighter.visible = false
	_sequence = null
	_refresh()


func _is_sequence_running() -> bool:
	return _sequence != null and _sequence.is_running()
