class_name ThirdPersonItems
extends HeldItemPresenter
## Another player's items, held in the body's hands while the animator's
## upper-body layer poses the arms. Each frame every visible model places
## itself relative to the body (ItemModel.tp_place), so items read right
## whatever the arm bones' twist. While a tool is in use (lighting), the left
## hand is steered so the tool's marker meets the held item's marker.

## Hand-to-mouth distance below which the item is fully "at the mouth"; it
## blends over the next [constant MOUTH_BLEND] metres.
const AT_MOUTH := 0.12
const MOUTH_BLEND := 0.15
## The tool's origin sits this far above the hand's centre.
const TOOL_ABOVE_HAND := 0.02

@export var animator: PlayerAnimator

## The body's hand and lip markers (from the character model, via the animator).
var right_hand: Node3D:
	get:
		return animator.right_hand
var left_hand: Node3D:
	get:
		return animator.left_hand
var mouth: Node3D:
	get:
		return animator.mouth


## The body's orientation (no scale), for placing items.
func body_basis() -> Basis:
	return animator.global_basis.orthonormalized()


func _attach_model(model: ItemModel) -> void:
	(left_hand if model.in_left_hand() else right_hand).add_child(model)


func _set_pose(right: StringName, left: StringName) -> void:
	var pose := PlayerAnimator.UpperBody.FREE
	match right:
		&"hold":
			pose = PlayerAnimator.UpperBody.HOLD
		&"mouth":
			pose = PlayerAnimator.UpperBody.TO_MOUTH
	if left == &"tool":
		pose = PlayerAnimator.UpperBody.LIGHTING
	elif left == &"assist" and pose == PlayerAnimator.UpperBody.FREE:
		pose = PlayerAnimator.UpperBody.HOLD
	animator.set_upper_body(pose)


func _mouth() -> Node3D:
	return mouth


func _process(_delta: float) -> void:
	if items == null:
		return
	var at_mouth := clampf(1.0 - (right_hand.global_position.distance_to(mouth.global_position) - AT_MOUTH)
			/ MOUTH_BLEND, 0.0, 1.0)
	var held := _held_model()
	for item_id in _models:
		var model := _models[item_id]
		if model.visible and model != _tool:
			model.tp_place(self, at_mouth)
	if _tool == null or held == null:
		return
	_tool.tp_place(self, at_mouth)
	# Steer the left hand so the tool's marker ends up on the held item's.
	var up := body_basis().y
	var target := held.global_transform * held.marker(_target_marker)
	var tool_offset := _tool.global_transform.basis * _tool.marker(_tool_marker)
	var tool_origin := target - tool_offset
	animator.set_lighting_hand(animator.to_local(tool_origin - up * TOOL_ABOVE_HAND))
	_tool.global_position = left_hand.global_position + up * TOOL_ABOVE_HAND
