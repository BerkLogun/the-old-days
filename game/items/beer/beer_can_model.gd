class_name BeerCanModel
extends ItemModel
## Beer can (model: assets/models/props/Prop_BeerCan_01.glb, from Blender),
## standing upright on its base at the origin.
## Markers: "Grip" (where a hand holds it), "Top" (the lid, put to the lips).
##
## Plays opening (the other hand flips the tab) and sips (tipped to the mouth).

## Lowered after the next sip could follow on (BeerDefinition
## sip_continue_at), so a held sip keeps the can at the lips.
const SIP_LOWER_AT := 1.7

## First person: in the right hand, turned so the label faces you.
const FP_IN_HAND := Vector3(-0.03, -0.05, -0.012)
const FP_YAW_DEGREES := -18.0
## First person, drinking: the lid at the mouth, the bottom tipped up and away.
const FP_TOP_AT_MOUTH := Vector3(0.01, -0.095, -0.085)
const FP_DRINKING_AXIS := Vector3(0.0, -0.5, 0.87)

## True while the opening animation runs: the tab moves on its own timing.
var _opening := false

@onready var _tab: Node3D = $Tab
@onready var _opening_mesh: Node3D = $Opening


func _ready() -> void:
	set_open(false)


func show_state(state: Dictionary) -> void:
	if not _opening:
		set_open(state.get("open", false))


## Lying on the ground: empties get tossed and end up on their side.
func show_dropped(state: Dictionary) -> Transform3D:
	show_state(state)
	if state.get("open", false) and state.get("sips_left", 1) <= 0:
		return Transform3D(Basis(Vector3.FORWARD, PI / 2.0), Vector3(0.06, 0.033, 0.0))
	return Transform3D.IDENTITY


func play(event: StringName, hands: HeldItemPresenter) -> void:
	match event:
		BeerDefinition.OPEN:
			hands.pose(&"hold", &"assist")
			_opening = true
			set_open(false)
			set_open(true, true)
		BeerDefinition.SIP:
			hands.pose(&"mouth")
			hands.at(SIP_LOWER_AT, hands.pose.bind(&"hold"))


func end_event() -> void:
	_opening = false


## Shows the can opened (tab up, hole in the lid). [param animate] flips the tab.
func set_open(open: bool, animate := false) -> void:
	_opening_mesh.visible = open
	var target := deg_to_rad(-70.0) if open else 0.0
	if animate:
		create_tween().tween_property(_tab, "rotation:x", target, 0.15).set_delay(0.35)
	else:
		_tab.rotation.x = target


func fp_in_hand() -> Transform3D:
	return Transform3D(Basis(Vector3.UP, deg_to_rad(FP_YAW_DEGREES)), FP_IN_HAND)


func fp_hand_pose(pose: StringName) -> Transform3D:
	if pose == &"mouth":
		var axis := FP_DRINKING_AXIS.normalized()
		var tilt := Basis(Quaternion(Vector3.UP, axis))
		return Transform3D(tilt, FP_TOP_AT_MOUTH - tilt * (fp_in_hand() * marker(&"Top")))
	return hand_pose(Vector3(0.15, -0.16, -0.3), Vector3(0.0, -10.0, 0.0))


## Upright in the hand; tipped with its top to the mouth when drinking.
func tp_place(hands: ThirdPersonItems, at_mouth: float) -> void:
	var body := hands.body_basis()
	var hand := hands.right_hand.global_position
	var lips := hands.mouth.global_position
	var axis := body.y.slerp((lips - hand).normalized(), at_mouth)
	var can_basis := Basis(Quaternion(body.y, axis)) * body
	place(can_basis, hand - can_basis * marker(&"Grip") * definition.world_scale)
