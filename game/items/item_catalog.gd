class_name ItemCatalog
extends Resource
## Every item in the game, by id. The network and dropped items refer to items
## by id; this turns an id back into its definition. Adding an item means
## adding its definition to res://game/items/item_catalog.tres.

const PATH := "res://game/items/item_catalog.tres"

@export var items: Array[ItemDefinition] = []

static var _by_id: Dictionary[StringName, ItemDefinition] = {}


## The definition with [param id], or null if there is none.
static func find(id: StringName) -> ItemDefinition:
	if _by_id.is_empty():
		for item in (load(PATH) as ItemCatalog).items:
			_by_id[item.id] = item
	return _by_id.get(id)


## The holdable item on number key [param slot], or null.
static func in_slot(slot: int) -> ItemDefinition:
	find(&"")  # make sure the catalog is loaded
	for item in _by_id.values():
		if item.slot == slot:
			return item
	return null
