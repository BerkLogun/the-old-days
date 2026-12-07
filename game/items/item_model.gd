class_name ItemModel
extends Node3D
## Base for an item's visible model (the root of ItemDefinition.model_scene).
## Used in the hand (first and third person) and lying on the ground. Visual
## only: whoever owns the item decides its state; the model just shows it.
##
## Everything about how this item looks and moves lives in its model script,
## so the presenters (FirstPersonItems, ThirdPersonItems) stay generic:
##   - show_state / show_dropped: state -> looks
##   - play: the one-shot animation for one of its events, using the hands
##   - fp_*: how it sits in your own first-person hand
##   - tp_place: how it is held by other players' bodies
##   - markers: Marker3D children (e.g. "Tip") give measured points on the
##     model, so nothing copies the model's dimensions into code. Authored
##     (Blender) models provide them as empties with the same names.

## Set by ItemDefinition.create_model before the model enters the tree.
var definition: ItemDefinition


## Shows [param state] (the item's state Dictionary, see its definition).
func show_state(_state: Dictionary) -> void:
	pass


## Called instead of show_state when the item lies on the ground. Returns
## how the model rests relative to the point where it landed.
func show_dropped(state: Dictionary) -> Transform3D:
	show_state(state)
	return Transform3D.IDENTITY


## Plays the one-shot [param event] (one of the item's own, e.g. &"light") in
## [param hands]. Schedule steps with hands.at(); the hands finish the event
## after definition.duration_of(event) and then call end_event.
func play(_event: StringName, _hands: HeldItemPresenter) -> void:
	pass


## The event this model was playing has ended or was cut short: drop any
## temporary look (a flame, a "not lit yet") so show_state applies again.
func end_event() -> void:
	pass


## Position of marker [param marker_name] in this model's own space (unscaled).
func marker(marker_name: StringName) -> Vector3:
	var node := find_child(marker_name) as Node3D
	if node == null:
		push_error("%s has no marker \"%s\"." % [name, marker_name])
		return Vector3.ZERO
	return (global_transform.affine_inverse() * node.global_transform).origin


# --- First person (camera space: x right, y up, -z forward) --------------------

## True if it is held in the left hand (a tool, like the lighter).
func in_left_hand() -> bool:
	return false


## Where the model sits in the hand, in hand space.
func fp_in_hand() -> Transform3D:
	return Transform3D.IDENTITY


## Where the right hand goes for [param pose]: &"hold" (in front, lowered)
## or &"mouth" (being used at the mouth).
func fp_hand_pose(pose: StringName) -> Transform3D:
	if pose == &"mouth":
		return hand_pose(Vector3(0.03, -0.1, -0.11), Vector3(6.0, 10.0, 0.0))
	return hand_pose(Vector3(0.16, -0.155, -0.28), Vector3(8.0, 10.0, -10.0))


## Where the left hand goes to help with this item (e.g. opening it).
func fp_assist_pose() -> Transform3D:
	return hand_pose(Vector3(0.06, -0.16, -0.3), Vector3(0.0, 0.0, 20.0))


## A hand transform from a position and rotation in degrees.
static func hand_pose(at: Vector3, degrees: Vector3) -> Transform3D:
	var radians := Vector3(deg_to_rad(degrees.x), deg_to_rad(degrees.y), deg_to_rad(degrees.z))
	return Transform3D(Basis.from_euler(radians), at)


# --- Third person ------------------------------------------------------------

## Places the model for this frame while another player holds it.
## [param at_mouth]: 0 = hand lowered .. 1 = hand at the mouth.
func tp_place(hands: ThirdPersonItems, _at_mouth: float) -> void:
	var hand := hands.left_hand if in_left_hand() else hands.right_hand
	place(hands.body_basis(), hand.global_position)


## Sets the global transform from [param basis] and [param origin], at the
## item's world scale.
func place(basis: Basis, origin: Vector3) -> void:
	global_transform = Transform3D(basis.scaled(Vector3.ONE * definition.world_scale), origin)
