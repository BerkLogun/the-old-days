class_name DroppedItem
extends Node3D
## Something a player dropped: it falls from their hand and stays on the
## ground for everyone, including players who join later. Created only by
## DroppedItemSpawner (on the host, replicated to everyone); purely visual.

enum Kind { CIGARETTE, BUTT, CLOSED_CAN, OPEN_CAN, EMPTY_CAN }

const FALL_TIME := 0.35
## Drawn a little larger than life, like held items (ThirdPersonItems).
const ITEM_SCALE := 1.4
## A dropped butt keeps smouldering this long (seconds).
const SMOULDER_TIME := 8.0

const CIGARETTE_SCENE: PackedScene = preload("res://game/items/cigarette/cigarette.tscn")
const BEER_CAN_SCENE: PackedScene = preload("res://game/items/beer/beer_can.tscn")

var kind := Kind.CIGARETTE

var _model: Node3D
## Offset from where it lands to where it was dropped; zero = no fall.
var _fall := Vector3.ZERO


## Call before adding to the tree. [param from]: where it left the hand;
## [param to]: where it lands; [param animate]: false shows it already lying
## there (for players who join later).
func setup(item_kind: Kind, from: Vector3, to: Vector3, yaw: float, animate: bool) -> void:
	kind = item_kind
	position = to
	rotation.y = yaw
	scale = Vector3.ONE * ITEM_SCALE
	if animate:
		_fall = Basis(Vector3.UP, -yaw) * (from - to) / ITEM_SCALE
	_model = _create_model()
	add_child(_model)


func _ready() -> void:
	if _fall != Vector3.ZERO:
		var landed := _model.position
		_model.position += _fall
		create_tween().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN) \
				.tween_property(_model, "position", landed, FALL_TIME)


func _create_model() -> Node3D:
	match kind:
		Kind.CIGARETTE, Kind.BUTT:
			var cigarette := CIGARETTE_SCENE.instantiate() as CigaretteModel
			# Lying on the ground: lift it by its radius.
			cigarette.position = Vector3(0.0, 0.005, 0.03)
			if kind == Kind.BUTT:
				cigarette.ready.connect(_smoulder.bind(cigarette))
			return cigarette
	var can := BEER_CAN_SCENE.instantiate() as BeerCanModel
	can.ready.connect(can.set_open.bind(kind != Kind.CLOSED_CAN))
	if kind == Kind.EMPTY_CAN:
		# Empties get tossed and end up on their side.
		can.transform = Transform3D(Basis(Vector3.FORWARD, PI / 2.0), Vector3(0.06, 0.033, 0.0))
	return can


func _smoulder(cigarette: CigaretteModel) -> void:
	cigarette.set_remaining(0.15)
	cigarette.set_lit(true)
	get_tree().create_timer(SMOULDER_TIME).timeout.connect(_go_out.bind(cigarette))


func _go_out(cigarette: CigaretteModel) -> void:
	if is_instance_valid(cigarette):
		cigarette.set_lit(false)
