class_name ItemDefinition
extends Resource
## What an item is and the rules for using it. One .tres per item, in the
## item's folder; item-specific rules live in a subclass (CigaretteDefinition).
##
## Definitions are shared and stateless: everything that changes (lit, sips
## left) is in a per-item state Dictionary owned by the ItemHolder that
## carries it. Rules run on the host; the local player also calls the check_*
## methods to explain a refusal without waiting for the host.
##
## Everything generic (carrying, equipping, putting away, dropping, the busy
## lock, host validation, replication) is in ItemHolder; a new item only
## needs a definition, a model scene and an entry in the ItemCatalog.

## Events every item has (see ItemHolder). Items add their own (&"light").
const EQUIP := &"equip"
const PUT_AWAY := &"put_away"
const DROP := &"drop"
## A fresh one from the shop (RefillPoint). Sent to the owner only, for the
## HUD message; the new state arrives as usual and the hands don't animate.
const REFILL := &"refill"

## Stable identifier, sent over the network and (later) saved.
@export var id := &""
@export var display_name := ""
## Number key that takes it out / puts it away (input action item_slot_N);
## 0 = can't be held in the hand (e.g. the lighter, used by other items).
@export_range(0, 9) var slot := 0
## How it looks: a scene whose root is an ItemModel.
@export var model_scene: PackedScene
## Shown when asking for it with none left.
@export var none_left_text := ""
@export var equip_time := 0.3
@export var drop_time := 0.3
## Third-person and dropped items are drawn this much larger than life so
## they read at the game's low resolution (not in your own first-person view).
@export var world_scale := 1.4


## State of a fresh item.
func initial_state() -> Dictionary:
	return {}


func is_holdable() -> bool:
	return slot > 0


## "" if USE is allowed, otherwise a short reason for the player.
func check_use(_holder: ItemHolder, _state: Dictionary) -> String:
	return ""


## Applies USE to [param state] (modified in place) and returns the event
## that happened, for animations. Only called after check_use passed.
func use(_holder: ItemHolder, _state: Dictionary) -> StringName:
	return &""


## "" if it may leave the hand (put away, or swapped for another item),
## otherwise why not. [param swapping]: another item was asked for.
func check_put_away(_state: Dictionary, _swapping: bool) -> String:
	return ""


## "" if it can be picked up off the ground in [param state], otherwise why not.
func check_pick_up(_state: Dictionary) -> String:
	return ""


## What USE does right now, as a short verb for the key hints.
func use_verb(_state: Dictionary) -> String:
	return ""


## What dropping it is called right now, for the key hints.
func drop_verb(_state: Dictionary) -> String:
	return "Drop"


## What [param event] puts into the player who did it, for Intoxication:
## amounts by kind ({ "alcohol": 1.0 } for a sip of beer). Most events: none.
func intake(_event: StringName) -> Dictionary:
	return {}


## Seconds into [param event] after which the same use may follow straight
## on (while the hands are still at the mouth: holding the use key keeps a
## sip or a drag going instead of lowering and raising the hand); -1 if the
## next action must wait until the event is over (duration_of). The host
## accepts such a use while still busy; a follow-on of an event can follow
## on again.
func continue_after(_event: StringName) -> float:
	return -1.0


## How long [param event] takes; the holder accepts nothing else meanwhile.
func duration_of(event: StringName) -> float:
	match event:
		DROP:
			return drop_time
	return equip_time


## A new model of this item. Call its show_state (or show_dropped) once it is
## in the tree.
func create_model() -> ItemModel:
	var model := model_scene.instantiate() as ItemModel
	model.definition = self
	return model
