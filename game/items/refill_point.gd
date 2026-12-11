class_name RefillPoint
extends Node3D
## A product on display at the shop: look at it and press E to get a fresh
## one of [member item] (the player's own goes back to how they started with
## it, see ItemHolder.check_refill). Not a shop: nothing is paid, nothing runs
## out, and only the player who asked gets anything.
##
## Placed in the World scene, so its Interactable has the same path on every
## machine; the host does the refill (InteractionService validates who asked
## and the distance first, then [method interact] is called on the host).

## What this shows and refills.
@export var item: ItemDefinition
## Size of the box the interaction ray has to hit, around this node's origin.
@export var area_size := Vector3(0.3, 0.3, 0.3)

var _model: ItemModel


func _ready() -> void:
	if item == null:
		push_error("%s has no item." % name)
		return
	_model = item.create_model()
	_model.scale = Vector3.ONE * item.world_scale
	add_child(_model)
	_model.show_state(item.initial_state())
	var area := Interactable.new()
	area.name = "Interactable"
	var shape := CollisionShape3D.new()
	shape.shape = BoxShape3D.new()
	(shape.shape as BoxShape3D).size = area_size
	shape.position.y = area_size.y * 0.5
	area.add_child(shape)
	add_child(area)


func interaction_prompt(_player: Player) -> String:
	return "Get a fresh %s" % item.display_name.to_lower()


func interaction_check(player: Player) -> String:
	return player.get_items().check_refill(item.id)


## Host only (InteractionService has checked who asked and the distance).
func interact(player: Player) -> void:
	player.get_items().refill(item.id)
