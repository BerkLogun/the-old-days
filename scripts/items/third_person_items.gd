class_name ThirdPersonItems
extends HeldItemPresenter
## Another player's items, held in the body's hands while the animator's
## upper-body layer poses the arms. Each frame the items are aimed relative to
## the body, so they read right whatever the arm bones' twist: the cigarette
## points forward and down, and as the hand reaches the mouth its filter
## slides to the lips; the can stays upright until it tips towards the mouth;
## the lighter stays upright and, while lighting, the left hand is steered so
## the flame sits under the cigarette tip.
## Items are drawn a little larger than life so they read at low resolution.

const ITEM_SCALE := 1.4
## Lengths of the (unscaled) models, metres.
const CIGARETTE_LENGTH := 0.086
const CAN_HEIGHT := 0.121
## Height of the lighter's flame above the lighter's base.
const FLAME_HEIGHT := 0.075
## Hand-to-mouth distance below which the item is fully "at the mouth"; it
## blends over the next [constant MOUTH_BLEND] metres.
const AT_MOUTH := 0.12
const MOUTH_BLEND := 0.15

@export var animator: PlayerAnimator
@export var right_hand: Node3D
@export var left_hand: Node3D
@export var mouth: Node3D


func _attach_models(cig: Node3D, beer: Node3D, light: Node3D) -> void:
	right_hand.add_child(cig)
	right_hand.add_child(beer)
	left_hand.add_child(light)


func _pose_rest(holding: bool) -> void:
	animator.set_upper_body(PlayerAnimator.UpperBody.HOLD if holding else PlayerAnimator.UpperBody.FREE)


func _pose_to_mouth(_item: PlayerItems.Item) -> void:
	animator.set_upper_body(PlayerAnimator.UpperBody.TO_MOUTH)


func _pose_lighting() -> void:
	animator.set_upper_body(PlayerAnimator.UpperBody.LIGHTING)


func _pose_gesture(event: PlayerItems.Event) -> void:
	var holding := event != PlayerItems.Event.PUT_AWAY and event != PlayerItems.Event.DROP
	_pose_rest(holding)


func _mouth() -> Node3D:
	return mouth


func _process(_delta: float) -> void:
	if items == null:
		return
	var body := animator.global_basis.orthonormalized()
	var forward := -body.z
	var up := body.y
	var right := body.x
	var hand := right_hand.global_position
	var lips := mouth.global_position
	var at_mouth := clampf(1.0 - (hand.distance_to(lips) - AT_MOUTH) / MOUTH_BLEND, 0.0, 1.0)

	if _cigarette.visible:
		var held_dir := (forward + right * 0.35 - up * 0.6).normalized()
		var smoking_dir := (forward + right * 0.45 - up * 0.3).normalized()
		var tip_dir := held_dir.slerp(smoking_dir, at_mouth)
		var filter := hand.lerp(lips + forward * 0.01, at_mouth)
		_place(_cigarette, Basis.looking_at(tip_dir, up), filter)
		if _lighter.visible:
			# Flame under the tip; the left hand holds the lighter's body.
			var tip := filter + tip_dir * CIGARETTE_LENGTH * ITEM_SCALE
			var lighter_base := tip - up * FLAME_HEIGHT * ITEM_SCALE
			animator.set_lighting_hand(animator.to_local(lighter_base + up * 0.02))
			_place(_lighter, body, left_hand.global_position + up * 0.02)

	if _can.visible:
		# Upright in the hand; tipped with its top to the mouth when drinking.
		var axis := up.slerp((lips - hand).normalized(), at_mouth)
		var can_basis := Basis(Quaternion(up, axis)) * body
		_place(_can, can_basis, hand - axis * CAN_HEIGHT * 0.5 * ITEM_SCALE)


func _place(model: Node3D, basis: Basis, origin: Vector3) -> void:
	model.global_transform = Transform3D(basis.scaled(Vector3.ONE * ITEM_SCALE), origin)
