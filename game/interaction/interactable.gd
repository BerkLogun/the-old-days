class_name Interactable
extends Area3D
## Something in the world a player can use by looking at it and pressing the
## interact key (E). Add it (with a CollisionShape3D) under the object it
## belongs to; that object, the [member target], decides what happens:
##
##   interaction_prompt(player: Player) -> String   what E does, e.g. "Pick up the beer"
##   interaction_check(player: Player) -> String    "" if allowed now, else why not
##   interact(player: Player) -> void               host only, after the checks
##
## The local player's Interactor finds it with a ray and asks the host through
## the World's InteractionService, which checks range and interaction_check
## again before calling interact(). Keep the target's state host-owned and
## replicated (a spawner, or a synchronizer); interact() only changes it.

## Physics layer 4 ("interactables" in the project settings). Only the
## interaction ray looks at it; nothing collides with it.
const LAYER := 1 << 3

## The object this belongs to; defaults to the parent.
@export var target: Node
## False hides it from the interaction ray (e.g. a door that is locked for good).
@export var enabled := true


func _init() -> void:
	collision_layer = LAYER
	collision_mask = 0
	monitoring = false


func _ready() -> void:
	if target == null:
		target = get_parent()
	for method in ["interaction_prompt", "interaction_check", "interact"]:
		if not target.has_method(method):
			push_error("%s: target %s has no %s()." % [get_path(), target.name, method])


func get_prompt(player: Player) -> String:
	return target.interaction_prompt(player)


## "" if [param player] may interact now, otherwise a short reason.
func check(player: Player) -> String:
	if not enabled or is_queued_for_deletion():
		return "Nothing there."
	return target.interaction_check(player)


## Host only: performs the interaction (call after [method check]).
func interact(player: Player) -> void:
	target.interact(player)
