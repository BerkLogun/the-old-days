class_name PlayerAnimator
extends Node3D
## Procedural animation of the third-person body (VisualRoot): poses the bones
## of the character model (a Blender rig with the humanoid bone names, see
## docs/ASSET_PIPELINE.md). No animation clips; everything follows movement.
##
## Movement state is a small state machine (IDLE / WALK / RUN / AIR) chosen
## from speed and whether the player is on the ground, so it works the same
## for the local player and for remote players (whose speed comes from their
## interpolated motion). Legs swing with knees bending on the forward swing,
## the body dips as the legs spread (feet stay on the ground), hips and
## shoulders counter-turn, the body leans into a run. Arm poses for
## holding and using items are a separate upper-body layer
## ([method set_upper_body]) that blends over the arm swing: each pose is a
## target point for the hand, reached with a two-bone solve (shoulder + elbow).
##
## Bone rotations are worked out in this node's space ("body space": x right,
## y up, -z forward) as turns of a limb that hangs straight down, then turned
## into each bone's own pose, so the rig's rest pose doesn't matter.

signal state_changed(new_state: State)

enum State { IDLE, WALK, RUN, AIR }
## Upper-body layer: FREE lets the arms swing with the legs.
enum UpperBody { FREE, HOLD, TO_MOUTH, LIGHTING }

## Where the right hand goes per pose, in body space (the left hand mirrors X).
## The right hand holds the item; the left hand brings the lighter up.
const RIGHT_HAND_TARGETS := {
	UpperBody.HOLD: Vector3(0.21, 1.02, -0.3),
	UpperBody.TO_MOUTH: Vector3(0.035, 1.505, -0.165),
	UpperBody.LIGHTING: Vector3(0.035, 1.505, -0.165),
}
## Default left hand target while lighting (body space); the item presenter
## moves it under the cigarette tip with [method set_lighting_hand].
const LEFT_HAND_LIGHTING := Vector3(0.0, 1.45, -0.3)
## Which way the elbows point while posed (right arm; left mirrors X).
const ELBOW_POLE := Vector3(0.7, -1.0, 0.25)
## Free arms hang this far out from the body (radians).
const ARM_HANG_OUT := 0.1
const SIDES: Array[String] = ["R", "L"]

## Horizontal speed (m/s) above which the player counts as walking / running.
@export var walk_threshold := 0.4
@export var run_threshold := 4.8
## Stride cycles per metre travelled.
@export var stride_per_meter := 0.55
@export var walk_swing_degrees := 28.0
@export var run_swing_degrees := 40.0
## Knee bend on the forward swing, relative to the leg swing. Running bends
## more, and earlier (as the foot leaves the ground behind).
@export var knee_bend := 1.3
@export var run_knee_bend := 2.0
@export var run_knee_lead := 0.7
## Forward lean of the upper body when running.
@export var run_lean_degrees := 8.0
## How quickly limbs blend towards their target pose (per second).
@export var blend_speed := 12.0
## Upper-body sway at dizziness 1 (set_sway), sideways and forward/back, in
## degrees at the chest; dizzier sways further and faster.
@export var sway_roll_degrees := 10.0
@export var sway_pitch_degrees := 5.0
## Dizzy: free arms go out for balance (degrees per level, at most
## balance_max_degrees), and the head lolls (degrees at level 1).
@export var balance_degrees := 25.0
@export var balance_max_degrees := 70.0
@export var head_loll_degrees := 14.0

var state := State.IDLE
var upper_body := UpperBody.FREE
## Head pitch being shown (radians, up positive), see [method set_look_pitch].
var look_pitch := 0.0

## Markers on the model that follow the bones: items are held at the hands,
## brought to the mouth.
var right_hand: Node3D
var left_hand: Node3D
var mouth: Node3D
## Shoulder to elbow, and elbow to the hand marker (straight arm), from the rig.
var upper_arm_length := 0.0
var forearm_length := 0.0
## Hip joint to ankle, from the rig.
var _leg_length := 0.0

var _skeleton: Skeleton3D
var _attachments: Array[BoneAttachment3D] = []
var _bones := {}  ## bone name -> index
var _to_skeleton := Quaternion.IDENTITY  ## body space -> skeleton space
var _shoulders := {}  ## "R"/"L" -> shoulder position, body space
var _hanging := {}  ## bone index -> its rest rotation turned to point straight down (body space)
var _rest_body := {}  ## bone index -> rest rotation (body space)
var _posed := {}  ## bone index -> rotation set this update (skeleton space)

var _left_lighting_target := LEFT_HAND_LIGHTING
var _arms := {}  ## "R"/"L" -> [upper arm turn, elbow turn], blended
var _legs := {}  ## "R"/"L" -> [thigh turn, knee bend], blended
var _lean := 0.0
var _phase := 0.0
var _swing := 0.0
## 0..1, see set_sway; eased towards _sway_target.
var _sway := 0.0
var _sway_target := 0.0
var _sway_time := randf() * 100.0


func _ready() -> void:
	_skeleton = find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
	for i in _skeleton.get_bone_count():
		_bones[_skeleton.get_bone_name(i)] = i
	for node in _skeleton.find_children("*", "BoneAttachment3D", true, false):
		_attachments.append(node as BoneAttachment3D)
	right_hand = _skeleton.find_child("HandR", true, false) as Node3D
	left_hand = _skeleton.find_child("HandL", true, false) as Node3D
	mouth = _skeleton.find_child("Mouth", true, false) as Node3D
	var to_body := _skeleton_to_body()
	_to_skeleton = Quaternion(to_body.basis.orthonormalized()).inverse()
	for bone_name: String in _bones:
		var i: int = _bones[bone_name]
		var rest := _skeleton.get_bone_global_rest(i)
		var rest_body := _to_skeleton.inverse() * Quaternion(rest.basis.orthonormalized())
		_rest_body[i] = rest_body
		var along := (rest_body * Vector3.UP).normalized()  # bones run along their +Y
		_hanging[i] = Quaternion(along, Vector3.DOWN) * rest_body
	for side in SIDES:
		var shoulder := to_body * _skeleton.get_bone_global_rest(_bone("upperarm", side)).origin
		var elbow := to_body * _skeleton.get_bone_global_rest(_bone("forearm", side)).origin
		var hand_marker := right_hand if side == "R" else left_hand
		var hand := to_body * (_skeleton.get_bone_global_rest(_bone("hand", side)) * hand_marker.position)
		_shoulders[side] = shoulder
		upper_arm_length = shoulder.distance_to(elbow)
		forearm_length = elbow.distance_to(hand)
		_arms[side] = _free_arm(side, 0.0)
		_leg_length = (to_body * _skeleton.get_bone_global_rest(_bone("thigh", side)).origin).distance_to(
				to_body * _skeleton.get_bone_global_rest(_bone("foot", side)).origin)
		_legs[side] = [Quaternion.IDENTITY, 0.0]
	_apply_pose(0.0)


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
	_lean = lerpf(_lean, deg_to_rad(run_lean_degrees) if state == State.RUN else 0.0, blend * 0.5)
	if state == State.WALK or state == State.RUN:
		_phase = fmod(_phase + horizontal_speed * stride_per_meter * TAU * delta, TAU)

	# Legs: [thigh turn, knee bend] each; knees bend while the leg swings forward.
	var leg := sin(_phase) * _swing
	var running := clampf((_swing - deg_to_rad(walk_swing_degrees)) / deg_to_rad(run_swing_degrees - walk_swing_degrees), 0.0, 1.0)
	var forward_swing := cos(_phase - run_knee_lead * running) * _swing * lerpf(knee_bend, run_knee_bend, running)
	var legs := {
		"L": [Quaternion(Vector3.RIGHT, leg), 0.05 + maxf(forward_swing, 0.0)],
		"R": [Quaternion(Vector3.RIGHT, -leg), 0.05 + maxf(-forward_swing, 0.0)],
	}
	var arm := sin(_phase) * _swing * 0.8
	var arms := {"L": _free_arm("L", -arm), "R": _free_arm("R", arm)}
	if _sway > 0.3:
		# Arms out for balance, waving a little out of step.
		var out := minf(deg_to_rad(balance_degrees) * (_sway - 0.3), deg_to_rad(balance_max_degrees))
		for side in SIDES:
			var side_sign := 1.0 if side == "R" else -1.0
			var wave := 0.25 * sin(_sway_time * (2.3 if side == "R" else 1.9))
			arms[side] = [Quaternion(Vector3.BACK, side_sign * out * (1.0 + wave)) * (arms[side][0] as Quaternion), arms[side][1]]
	if state == State.AIR:
		# Jump pose: one knee up, the other leg trailing, arms out to the side.
		legs = {"L": [Quaternion(Vector3.RIGHT, deg_to_rad(30.0)), deg_to_rad(55.0)],
			"R": [Quaternion(Vector3.RIGHT, deg_to_rad(-10.0)), deg_to_rad(30.0)]}
		arms = {"L": [Quaternion(Vector3.BACK, deg_to_rad(-20.0)), _bend(0.3)],
			"R": [Quaternion(Vector3.BACK, deg_to_rad(20.0)), _bend(0.3)]}
	# Upper-body layer overrides the arm swing.
	if upper_body != UpperBody.FREE:
		arms["R"] = _solve_arm(_shoulders["R"], RIGHT_HAND_TARGETS[upper_body], ELBOW_POLE)
	if upper_body == UpperBody.LIGHTING:
		arms["L"] = _solve_arm(_shoulders["L"], _left_lighting_target, _mirror(ELBOW_POLE))
	var arm_blend := clampf(blend_speed * 0.6 * delta, 0.0, 1.0)
	for side in SIDES:
		_arms[side] = [(_arms[side][0] as Quaternion).slerp(arms[side][0], arm_blend),
			(_arms[side][1] as Quaternion).slerp(arms[side][1], arm_blend)]
		var leg_blend := blend if state == State.AIR else 1.0
		_legs[side] = [(_legs[side][0] as Quaternion).slerp(legs[side][0], leg_blend),
			lerpf(_legs[side][1], legs[side][1], leg_blend)]
	_sway = lerpf(_sway, _sway_target, clampf(delta, 0.0, 1.0))
	_sway_time += delta * (1.0 + 0.25 * maxf(_sway - 1.0, 0.0))
	# The body dips as the legs spread, so the planted foot stays on the ground.
	position.y = -_leg_length * (1.0 - cos(leg)) if state != State.AIR else 0.0
	_apply_pose(leg)


## How dizzy the player is (Intoxication: 0 still, 1 a lot, more is absurd):
## the upper body sways from the hips, feet planted. Shown from the next
## update. Held below the point where the body would fold in half.
func set_sway(amount: float) -> void:
	_sway_target = clampf(amount, 0.0, 6.0)


## Sets the upper-body pose (holding / using an item); FREE to let arms swing.
func set_upper_body(pose: UpperBody) -> void:
	upper_body = pose


## Where the left hand goes while lighting, in this node's space.
func set_lighting_hand(point: Vector3) -> void:
	_left_lighting_target = point


## Tilts the head to show where the player is looking (radians, up positive);
## shown from the next update.
func set_look_pitch(pitch: float) -> void:
	look_pitch = clampf(pitch, -1.0, 1.0)


## Direction a bone runs in (towards its child), in body space, as posed now.
func get_bone_direction(bone_name: String) -> Vector3:
	var pose := _skeleton.get_bone_global_pose(_bones[bone_name])
	return (_to_skeleton.inverse() * Quaternion(pose.basis.orthonormalized()) * Vector3.UP).normalized()


## A bone's position in body space, as posed now.
func get_bone_position(bone_name: String) -> Vector3:
	return _skeleton_to_body() * _skeleton.get_bone_global_pose(_bones[bone_name]).origin


## Shoulder and elbow turns (of an arm hanging straight down) that put the
## hand at [param target] (body space), with the elbow bending towards
## [param pole]. Returns [upper arm turn, elbow turn relative to it].
func _solve_arm(shoulder: Vector3, target: Vector3, pole: Vector3) -> Array:
	var to_target := target - shoulder
	var reach := clampf(to_target.length(), 0.05, upper_arm_length + forearm_length - 0.001)
	var direction := to_target.normalized()
	# Law of cosines: angle between the shoulder->hand line and the upper arm.
	var cos_angle := (upper_arm_length * upper_arm_length + reach * reach - forearm_length * forearm_length) \
			/ (2.0 * upper_arm_length * reach)
	var angle := acos(clampf(cos_angle, -1.0, 1.0))
	var bend_dir := (pole - direction * pole.dot(direction)).normalized()
	var upper_dir := direction * cos(angle) + bend_dir * sin(angle)
	var elbow_position := upper_dir * upper_arm_length
	var fore_dir := (direction * reach - elbow_position).normalized()
	var upper := Quaternion(Vector3.DOWN, upper_dir)
	return [upper, upper.inverse() * Quaternion(Vector3.DOWN, fore_dir)]


## A loosely hanging arm swung forward by [param swing] radians.
func _free_arm(side: String, swing: float) -> Array:
	var out := ARM_HANG_OUT if side == "R" else -ARM_HANG_OUT
	return [Quaternion(Vector3.RIGHT, swing) * Quaternion(Vector3.BACK, out), _bend(0.15 + maxf(swing, 0.0))]


## Writes every bone's pose, parents first. [param leg] is the current leg swing.
func _apply_pose(leg: float) -> void:
	_posed.clear()
	var up := Vector3.UP
	# Dizzy sway (body-space turns, so each bone's is the total up to it):
	# growing up the back, the head half straightening itself.
	var sway := Quaternion.IDENTITY
	if _sway > 0.001:
		var wave := Player.sway_at(_sway_time)
		sway = Quaternion(Vector3.FORWARD, wave.x * deg_to_rad(sway_roll_degrees) * _sway) \
				* Quaternion(Vector3.RIGHT, wave.y * deg_to_rad(sway_pitch_degrees) * _sway)
	_turn("hips", Quaternion.IDENTITY.slerp(sway, 0.3) * Quaternion(up, -leg * 0.15))
	_turn("spine", Quaternion.IDENTITY.slerp(sway, 0.65) * Quaternion(Vector3.RIGHT, -_lean * 0.5))
	_turn("chest", sway * Quaternion(Vector3.RIGHT, -_lean) * Quaternion(up, leg * 0.25))
	_turn("neck", Quaternion.IDENTITY.slerp(sway, 0.8) * Quaternion(Vector3.RIGHT, look_pitch * 0.3 - _lean * 0.5))
	var loll := Quaternion.IDENTITY
	if _sway > 0.001:
		var wave := Player.sway_at(_sway_time * 1.3 + 7.0)
		var amount := deg_to_rad(head_loll_degrees) * minf(_sway, 4.0)
		# Rolling side to side and drooping forward.
		loll = Quaternion(Vector3.FORWARD, wave.z * amount) * Quaternion(Vector3.RIGHT, -absf(wave.y) * amount * 0.7)
	_turn("head", loll * Quaternion.IDENTITY.slerp(sway, 0.5) * Quaternion(Vector3.RIGHT, look_pitch * 0.7))
	for side in SIDES:
		var upper: Quaternion = _arms[side][0]
		_hang("upperarm." + side, upper)
		_hang("forearm." + side, upper * (_arms[side][1] as Quaternion))
		_follow("hand." + side)
		var thigh: Quaternion = _legs[side][0]
		_hang("thigh." + side, thigh)
		_hang("shin." + side, thigh * Quaternion(Vector3.RIGHT, -float(_legs[side][1])))
		_turn("foot." + side, Quaternion.IDENTITY)  # stays level with the ground
	for attachment in _attachments:
		attachment.on_skeleton_update()


## Bone rotated by [param turn] (body space) from its rest rotation.
func _turn(bone_name: String, turn: Quaternion) -> void:
	var i: int = _bones[bone_name]
	_set_global(i, turn * (_rest_body[i] as Quaternion))


## Limb bone pointing where [param turn] takes a straight-down limb.
func _hang(bone_name: String, turn: Quaternion) -> void:
	var i: int = _bones[bone_name]
	_set_global(i, turn * (_hanging[i] as Quaternion))


## Bone kept at its rest rotation relative to its parent.
func _follow(bone_name: String) -> void:
	var i: int = _bones[bone_name]
	var local := _skeleton.get_bone_rest(i).basis.get_rotation_quaternion()
	_skeleton.set_bone_pose_rotation(i, local)
	_posed[i] = _parent_rotation(i) * local


func _set_global(i: int, body_rotation: Quaternion) -> void:
	var global := _to_skeleton * body_rotation
	_skeleton.set_bone_pose_rotation(i, _parent_rotation(i).inverse() * global)
	_posed[i] = global


func _parent_rotation(i: int) -> Quaternion:
	var parent := _skeleton.get_bone_parent(i)
	if parent < 0:
		return Quaternion.IDENTITY
	if _posed.has(parent):
		return _posed[parent]
	return _skeleton.get_bone_global_pose(parent).basis.get_rotation_quaternion()


func _bone(bone_name: String, side: String) -> int:
	return _bones["%s.%s" % [bone_name, side]]


func _skeleton_to_body() -> Transform3D:
	var t := Transform3D.IDENTITY
	var node: Node = _skeleton
	while node != self:
		t = (node as Node3D).transform * t
		node = node.get_parent()
	return t


static func _bend(angle: float) -> Quaternion:
	return Quaternion(Vector3.RIGHT, angle)


static func _mirror(v: Vector3) -> Vector3:
	return Vector3(-v.x, v.y, v.z)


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
