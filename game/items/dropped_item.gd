class_name DroppedItem
extends Node3D
## Something a player dropped: it falls from their hand and stays on the
## ground for everyone, including players who join later. Created only by
## DroppedItemSpawner (on the host, replicated to everyone).
##
## Keeps the item's id and state; how it looks on the ground is up to the
## item's model (ItemModel.show_dropped). Players pick it up by looking at it
## and pressing E (its Interactable); the host then hands it to them and
## removes it, which the spawner replicates.

const FALL_TIME := 0.35
## Size of the area the interaction ray has to hit, before the item's scale.
const PICK_RADIUS := 0.1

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
	var area := Interactable.new()
	area.name = "Interactable"
	var shape := CollisionShape3D.new()
	shape.shape = SphereShape3D.new()
	(shape.shape as SphereShape3D).radius = PICK_RADIUS
	shape.position.y = PICK_RADIUS * 0.5
	area.add_child(shape)
	add_child(area)


## For a save: what lies where, as plain data (global position, since the
## save outlives the node it hangs under).
func get_state() -> Dictionary:
	var at := global_position
	return {"id": String(item_id), "state": item_state.duplicate(true),
			"position": [at.x, at.y, at.z], "yaw": rotation.y}


func get_definition() -> ItemDefinition:
	return ItemCatalog.find(item_id)


## True if this machine saw it fall (it was dropped while we were here).
func fell() -> bool:
	return _fall != Vector3.ZERO


func interaction_prompt(_player: Player) -> String:
	return "Pick up the %s" % get_definition().display_name.to_lower()


func interaction_check(player: Player) -> String:
	return player.get_items().check_receive(item_id, item_state)


## Host only: into the player's pockets, off the ground for everyone.
func interact(player: Player) -> void:
	player.get_items().receive(item_id, item_state)
	queue_free()


func _ready() -> void:
	_model.transform = _model.show_dropped(item_state)
	if _fall != Vector3.ZERO:
		var landed := _model.position
		_model.position += _fall
		create_tween().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN) \
				.tween_property(_model, "position", landed, FALL_TIME)
