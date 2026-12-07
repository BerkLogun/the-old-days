class_name DroppedItem
extends Node3D
## Something a player dropped: it falls from their hand and stays on the
## ground for everyone, including players who join later. Created only by
## DroppedItemSpawner (on the host, replicated to everyone).
##
## Keeps the item's id and state, so it can be picked up again later; how it
## looks on the ground is up to the item's model (ItemModel.show_dropped).

const FALL_TIME := 0.35

var item_id := &""
## The item's state when it was dropped. Read only.
var item_state := {}

var _model: ItemModel
## Offset from where it lands to where it was dropped; zero = no fall.
var _fall := Vector3.ZERO


## Call before adding to the tree. [param from]: where it left the hand;
## [param to]: where it lands; [param animate]: false shows it already lying
## there (for players who join later).
func setup(item: ItemDefinition, state: Dictionary, from: Vector3, to: Vector3, yaw: float,
		animate: bool) -> void:
	item_id = item.id
	item_state = state
	position = to
	rotation.y = yaw
	scale = Vector3.ONE * item.world_scale
	if animate:
		_fall = Basis(Vector3.UP, -yaw) * (from - to) / item.world_scale
	_model = item.create_model()
	add_child(_model)


func get_definition() -> ItemDefinition:
	return ItemCatalog.find(item_id)


## True if this machine saw it fall (it was dropped while we were here).
func fell() -> bool:
	return _fall != Vector3.ZERO


func _ready() -> void:
	_model.transform = _model.show_dropped(item_state)
	if _fall != Vector3.ZERO:
		var landed := _model.position
		_model.position += _fall
		create_tween().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN) \
				.tween_property(_model, "position", landed, FALL_TIME)
