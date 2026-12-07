class_name PlayerAnimator
extends Node3D
## Procedural animation for the placeholder third-person body (VisualRoot).
##
## Movement state is a small state machine (IDLE / WALK / RUN / AIR) chosen
## from speed and whether the player is on the ground, so it works the same
## for the local player and for remote players (whose speed comes from their
## interpolated motion). Arm poses for holding and using items are a separate
## upper-body layer ([method set_upper_body]) that blends over the arm swing:
## each pose is a target point for the hand, reached with a two-bone solve
## (shoulder + elbow).

signal state_changed(new_state: State)

enum State { IDLE, WALK, RUN, AIR }
## Upper-body layer: FREE lets the arms swing with the legs.
enum UpperBody { FREE, HOLD, TO_MOUTH, LIGHTING }

## Upper arm and forearm (to the middle of the hand) lengths, metres.
const UPPER_ARM := 0.3
const FOREARM := 0.33

## Hand targets per pose, relative to the RIGHT shoulder (the left arm mirrors
## X). The right hand holds the item; the left hand brings the lighter up.
const RIGHT_HAND_TARGETS := {
	UpperBody.HOLD: Vector3(-0.06, -0.33, -0.3),
	UpperBody.TO_MOUTH: Vector3(-0.27, 0.07, -0.22),
	UpperBody.LIGHTING: Vector3(-0.27, 0.07, -0.22),
}
## Default left hand target while lighting (relative to the LEFT shoulder);
## the item presenter moves it under the cigarette tip with [method set_lighting_hand].
const LEFT_HAND_LIGHTING := Vector3(0.31, 0.03, -0.32)
## Which way the elbows point while posed (right arm; left mirrors X).
const ELBOW_POLE := Vector3(0.7, -1.0, 0.25)

## Horizontal speed (m/s) above which the player counts as walking / running.
@export var walk_threshold := 0.4
@export var run_threshold := 4.8
## Stride cycles per metre travelled.
@export var stride_per_meter := 0.55
@export var walk_swing_degrees := 28.0
@export var run_swing_degrees := 48.0
## How quickly limbs blend towards their target pose (per second).
@export var blend_speed := 12.0

var state := State.IDLE
var upper_body := UpperBody.FREE

var _left_lighting_target := LEFT_HAND_LIGHTING

var _phase := 0.0
var _swing := 0.0

@onready var _left_arm: Node3D = $LeftArm
@onready var _right_arm: Node3D = $RightArm
@onready var _left_elbow: Node3D = $LeftArm/Elbow
@onready var _right_elbow: Node3D = $RightArm/Elbow
@onready var _left_leg: Node3D = $LeftLeg
@onready var _right_leg: Node3D = $RightLeg
@onready var _head: Node3D = $Head


## Advances the animation. [param horizontal_speed] in m/s.
func update_locomotion(horizontal_speed: float, on_floor: bool, delta: float) -> void:
	_set_state(_state_for(horizontal_speed, on_floor))

	var target_swing := 0.0
	match state:
		State.WALK:
			target_swing = deg_to_rad(walk_swing_degrees)
		State.RUN:
			target_swing = deg_to_rad(run_swing_degrees)
	var blend := clampf(blend_speed * delta, 0.0, 1.0)
	_swing = lerpf(_swing, target_swing, blend)
	if state == State.WALK or state == State.RUN:
		_phase = fmod(_phase + horizontal_speed * stride_per_meter * TAU * delta, TAU)

	var leg := sin(_phase) * _swing
	var arm := sin(_phase) * _swing * 0.8
	# [shoulder, elbow] rotations for each arm.
	var left := [Quaternion.from_euler(Vector3(-arm, 0.0, 0.0)), _bend(0.15 + maxf(-arm, 0.0))]
	var right := [Quaternion.from_euler(Vector3(arm, 0.0, 0.0)), _bend(0.15 + maxf(arm, 0.0))]
	if state == State.AIR:
		# Simple jump pose: one knee forward, arms slightly out to the side.
		_left_leg.rotation.x = lerpf(_left_leg.rotation.x, deg_to_rad(25.0), blend)
		_right_leg.rotation.x = lerpf(_right_leg.rotation.x, deg_to_rad(-10.0), blend)
		left = [Quaternion.from_euler(Vector3(0.0, 0.0, deg_to_rad(-20.0))), _bend(0.3)]
		right = [Quaternion.from_euler(Vector3(0.0, 0.0, deg_to_rad(20.0))), _bend(0.3)]
	else:
		_left_leg.rotation.x = leg
		_right_leg.rotation.x = -leg
	# Upper-body layer overrides the arm swing.
	if upper_body != UpperBody.FREE:
		right = _solve_arm(RIGHT_HAND_TARGETS[upper_body], ELBOW_POLE)
	if upper_body == UpperBody.LIGHTING:
		left = _solve_arm(_left_lighting_target, _mirror(ELBOW_POLE))
	var arm_blend := clampf(blend_speed * 0.6 * delta, 0.0, 1.0)
	_blend_arm(_left_arm, _left_elbow, left, arm_blend)
	_blend_arm(_right_arm, _right_elbow, right, arm_blend)
	# Small body bob on each step.
	position.y = absf(sin(_phase)) * 0.05 * (_swing / deg_to_rad(run_swing_degrees))


## Sets the upper-body pose (holding / using an item); FREE to let arms swing.
func set_upper_body(pose: UpperBody) -> void:
	upper_body = pose


## Where the left hand goes while lighting, in this node's space.
func set_lighting_hand(point: Vector3) -> void:
	_left_lighting_target = point - _left_arm.position


## Tilts the head to show where the player is looking (radians, up positive).
func set_look_pitch(pitch: float) -> void:
	_head.rotation.x = clampf(pitch, -1.0, 1.0) * 0.7


## Shoulder and elbow rotations that put the hand at [param target] (relative
## to the shoulder), with the elbow bending towards [param pole].
static func _solve_arm(target: Vector3, pole: Vector3) -> Array:
	var reach := clampf(target.length(), 0.05, UPPER_ARM + FOREARM - 0.001)
	var direction := target.normalized()
	# Law of cosines: angle between the shoulder->hand line and the upper arm.
	var cos_angle := (UPPER_ARM * UPPER_ARM + reach * reach - FOREARM * FOREARM) / (2.0 * UPPER_ARM * reach)
	var angle := acos(clampf(cos_angle, -1.0, 1.0))
	var bend_dir := (pole - direction * pole.dot(direction)).normalized()
	var upper_dir := direction * cos(angle) + bend_dir * sin(angle)
	var elbow_position := upper_dir * UPPER_ARM
	var fore_dir := (direction * reach - elbow_position).normalized()
	var shoulder := Quaternion(Vector3.DOWN, upper_dir)
	var hand := Quaternion(Vector3.DOWN, fore_dir)
	return [shoulder, shoulder.inverse() * hand]


static func _bend(angle: float) -> Quaternion:
	return Quaternion(Vector3.RIGHT, angle)


static func _mirror(v: Vector3) -> Vector3:
	return Vector3(-v.x, v.y, v.z)


static func _blend_arm(shoulder: Node3D, elbow: Node3D, target: Array, weight: float) -> void:
	shoulder.quaternion = shoulder.quaternion.slerp(target[0], weight)
	elbow.quaternion = elbow.quaternion.slerp(target[1], weight)


func _state_for(horizontal_speed: float, on_floor: bool) -> State:
	if not on_floor:
		return State.AIR
	if horizontal_speed > run_threshold:
		return State.RUN
	if horizontal_speed > walk_threshold:
		return State.WALK
	return State.IDLE


func _set_state(new_state: State) -> void:
	if new_state != state:
		state = new_state
		state_changed.emit(state)
