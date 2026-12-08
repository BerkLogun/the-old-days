class_name FirstPersonItems
extends HeldItemPresenter
## Your own hands and items, drawn in front of the camera (child of Camera3D).
## Hands move between poses with short tweens; positions are in camera space
## (x right, y up, -z forward). Below the bottom of the screen = put away.
## Where each item sits and how it is held comes from its ItemModel.

const POSE_TIME := 0.25
## Raising something to the mouth takes a little longer.
const RAISE_TIME := 0.4

const RIGHT_AWAY := Transform3D(Basis.IDENTITY, Vector3(0.2, -0.45, -0.3))
const LEFT_AWAY := Transform3D(Basis.IDENTITY, Vector3(-0.2, -0.45, -0.3))

var _hand_tween: Tween

@onready var _right_hand: Node3D = $RightHand
@onready var _left_hand: Node3D = $LeftHand
@onready var _mouth_marker: Node3D = $Mouth


func _ready() -> void:
	_right_hand.transform = RIGHT_AWAY
	_left_hand.transform = LEFT_AWAY


func _attach_model(model: ItemModel) -> void:
	var hand := _left_hand if model.in_left_hand() else _right_hand
	hand.get_node("Item").add_child(model)
	model.transform = model.fp_in_hand()


func _set_pose(right: StringName, left: StringName) -> void:
	var held := _held_model()
	var right_pose := RIGHT_AWAY
	if right != &"away" and held != null:
		right_pose = held.fp_hand_pose(right)
	var left_pose := LEFT_AWAY
	match left:
		&"assist":
			if held != null:
				left_pose = held.fp_assist_pose()
		&"tool":
			if held != null and _tool != null:
				left_pose = _tool_pose(held, right_pose)
	_move_hands(right_pose, left_pose, RAISE_TIME if right == &"mouth" else POSE_TIME)


## Left hand placed so the tool's marker meets the held item's marker, with
## the right hand at [param right_pose].
func _tool_pose(held: ItemModel, right_pose: Transform3D) -> Transform3D:
	var target := right_pose * (held.fp_in_hand() * held.marker(_target_marker))
	var tool_point := _tool.fp_in_hand() * _tool.marker(_tool_marker)
	return Transform3D(Basis.IDENTITY, target - tool_point)


func _mouth() -> Node3D:
	return _mouth_marker


func _move_hands(right: Transform3D, left: Transform3D, seconds: float) -> void:
	if _hand_tween != null:
		_hand_tween.kill()
	_hand_tween = create_tween().set_parallel().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_hand_tween.tween_property(_right_hand, "transform", right, seconds)
	_hand_tween.tween_property(_left_hand, "transform", left, seconds)
