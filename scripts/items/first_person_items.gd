class_name FirstPersonItems
extends HeldItemPresenter
## Your own hands and items, drawn in front of the camera (child of Camera3D).
## Hands move between poses with short tweens; positions are in camera space
## (x right, y up, -z forward). Below the bottom of the screen = put away.

const POSE_TIME := 0.25
const RAISE_TIME := 0.4

const RIGHT_AWAY := Transform3D(Basis.IDENTITY, Vector3(0.2, -0.45, -0.3))
const LEFT_AWAY := Transform3D(Basis.IDENTITY, Vector3(-0.2, -0.45, -0.3))

## Where the items sit in the right hand / the lighter in the left hand.
const CIGARETTE_IN_HAND := Vector3(-0.034, 0.012, -0.03)
const CIGARETTE_YAW := 12.0
const CAN_IN_HAND := Vector3(-0.03, -0.05, -0.012)
const LIGHTER_IN_HAND := Vector3(0.02, 0.0, -0.01)
## Model sizes (see the item scenes).
const CIGARETTE_LENGTH := 0.086
const CAN_HEIGHT := 0.121
const FLAME_HEIGHT := 0.088

## Cigarette at the lips: the hand is just below the screen, so only the
## cigarette shows, rising from the bottom of the view.
const RIGHT_SMOKING_AT := Vector3(0.03, -0.1, -0.11)
const RIGHT_SMOKING_DEGREES := Vector3(6.0, 10.0, 0.0)
## Drinking: the can's top at the mouth, its bottom tipped up and away.
const CAN_TOP_AT_MOUTH := Vector3(0.01, -0.095, -0.085)
const CAN_DRINKING_AXIS := Vector3(0.0, -0.5, 0.87)

var _hand_tween: Tween

@onready var _right_hand: Node3D = $RightHand
@onready var _left_hand: Node3D = $LeftHand
@onready var _mouth_marker: Node3D = $Mouth


func _ready() -> void:
	_right_hand.transform = RIGHT_AWAY
	_left_hand.transform = LEFT_AWAY


func _attach_models(cig: Node3D, beer: Node3D, light: Node3D) -> void:
	$RightHand/Item.add_child(cig)
	cig.position = CIGARETTE_IN_HAND
	cig.rotation = Vector3(0.0, deg_to_rad(CIGARETTE_YAW), 0.0)
	$RightHand/Item.add_child(beer)
	beer.position = CAN_IN_HAND
	$LeftHand/Item.add_child(light)
	light.position = LIGHTER_IN_HAND


func _pose_rest(holding: bool) -> void:
	var right := RIGHT_AWAY
	if holding:
		right = _right_hold()
	_move_hands(right, LEFT_AWAY, POSE_TIME)


func _pose_to_mouth(item: PlayerItems.Item) -> void:
	if item == PlayerItems.Item.BEER:
		_move_hands(_right_drinking(), LEFT_AWAY, RAISE_TIME)
	else:
		_move_hands(_right_smoking(), LEFT_AWAY, RAISE_TIME)


func _pose_lighting() -> void:
	_move_hands(_right_smoking(), _left_lighting(), RAISE_TIME)


func _pose_gesture(event: PlayerItems.Event) -> void:
	match event:
		PlayerItems.Event.PUT_AWAY, PlayerItems.Event.DROP:
			_move_hands(RIGHT_AWAY, LEFT_AWAY, POSE_TIME)
		PlayerItems.Event.OPEN:
			# Left hand comes over to flick the tab.
			_move_hands(_right_hold(), _pose(Vector3(0.06, -0.16, -0.3), Vector3(0.0, 0.0, 20.0)), POSE_TIME)
		_:
			_move_hands(_right_hold(), LEFT_AWAY, POSE_TIME)


func _mouth() -> Node3D:
	return _mouth_marker


func _right_hold() -> Transform3D:
	if items.equipped == PlayerItems.Item.BEER:
		return _pose(Vector3(0.15, -0.16, -0.3), Vector3(0.0, -10.0, 0.0))
	return _pose(Vector3(0.16, -0.155, -0.28), Vector3(8.0, 10.0, -10.0))


static func _right_smoking() -> Transform3D:
	return _pose(RIGHT_SMOKING_AT, RIGHT_SMOKING_DEGREES)


## Left hand placed so the lighter's flame is right under the cigarette tip.
static func _left_lighting() -> Transform3D:
	var hand := _right_smoking()
	var along := Basis(Vector3.UP, deg_to_rad(CIGARETTE_YAW)) * Vector3(0.0, 0.0, -CIGARETTE_LENGTH)
	var tip := hand * (CIGARETTE_IN_HAND + along)
	var lighter_base := tip - Vector3(0.0, FLAME_HEIGHT, 0.0)
	return Transform3D(Basis.IDENTITY, lighter_base - LIGHTER_IN_HAND)


## Right hand placed so the can's top is at the mouth.
static func _right_drinking() -> Transform3D:
	var axis := CAN_DRINKING_AXIS.normalized()
	var tilt := Basis(Quaternion(Vector3.UP, axis))
	var can_base := CAN_TOP_AT_MOUTH - axis * CAN_HEIGHT
	return Transform3D(tilt, can_base - tilt * CAN_IN_HAND)


static func _pose(at: Vector3, degrees: Vector3) -> Transform3D:
	var radians := Vector3(deg_to_rad(degrees.x), deg_to_rad(degrees.y), deg_to_rad(degrees.z))
	return Transform3D(Basis.from_euler(radians), at)


func _move_hands(right: Transform3D, left: Transform3D, seconds: float) -> void:
	if _hand_tween != null:
		_hand_tween.kill()
	_hand_tween = create_tween().set_parallel().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_hand_tween.tween_property(_right_hand, "transform", right, seconds)
	_hand_tween.tween_property(_left_hand, "transform", left, seconds)
