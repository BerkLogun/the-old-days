class_name InteractionController
extends Node
## Local player only: turns item actions from PlayerInput into item requests
## for the host, and says which item keys do what right now (the HUD shows
## it). Refused actions are reported immediately, without waiting for the
## host (the host checks again anyway).
##
## Number keys are item slots: input action item_slot_N takes out (or puts
## away) the item whose definition has slot N.

## The key hints changed (see [method hint_text]).
signal hint_changed(hint: String)
## An action can't be done right now; [param reason] says why ("No lighter.").
signal refused(reason: String)
## Something worth a short message happened to our items ("Got a fresh beer.").
signal notified(text: String)

var _items: ItemHolder


## Called by the local Player. Remote players free this node instead.
func setup(items: ItemHolder, input: PlayerInput) -> void:
	_items = items
	_items.state_changed.connect(_on_items_changed)
	_items.event_played.connect(_on_item_event)
	input.action_pressed.connect(_on_action_pressed)


## Asks for [param action] ([param item_id] for EQUIP), or reports why it can't be done.
func perform(action: ItemHolder.Action, item_id := &"") -> void:
	var reason := _items.check(action, item_id)
	if not reason.is_empty():
		refused.emit(reason)
		return
	_items.request(action, item_id)


## The item for [param slot]: one we carry, else any known item (so the
## player is told "No beer left." instead of nothing happening).
func _item_in_slot(slot: int) -> ItemDefinition:
	for item_id in _items.get_item_ids():
		var item := ItemCatalog.find(item_id)
		if item.slot == slot:
			return item
	return ItemCatalog.in_slot(slot)


func _on_action_pressed(action: StringName) -> void:
	match action:
		&"use_item":
			perform(ItemHolder.Action.USE)
		&"drop_item":
			perform(ItemHolder.Action.DROP)
		_:
			var slot := PlayerInput.slot_of(action)
			var item := _item_in_slot(slot) if slot > 0 else null
			if item != null:
				perform(ItemHolder.Action.EQUIP, item.id)


func _on_item_event(item_id: StringName, event: StringName) -> void:
	if event == ItemDefinition.REFILL:
		notified.emit("Got a fresh %s." % ItemCatalog.find(item_id).display_name.to_lower())


func _on_items_changed() -> void:
	hint_changed.emit(hint_text())


## The key hints for the current state.
func hint_text() -> String:
	var parts: Array[String] = []
	var held := _items.get_equipped()
	if held != null:
		if _items.check(ItemHolder.Action.USE).is_empty():
			parts.append("[%s] %s" % [PlayerInput.key_label(&"use_item"), _items.use_verb()])
		parts.append("[%s] %s" % [PlayerInput.key_label(&"drop_item"), held.drop_verb(_items.get_equipped_state())])
		if _items.check(ItemHolder.Action.EQUIP, held.id).is_empty():
			parts.append("[%s] Put away" % _slot_key(held.slot))
	var others: Array[ItemDefinition] = []
	for item_id in _items.get_item_ids():
		var item := ItemCatalog.find(item_id)
		if item != held and item.is_holdable() and _items.check(ItemHolder.Action.EQUIP, item_id).is_empty():
			others.append(item)
	others.sort_custom(func(a: ItemDefinition, b: ItemDefinition) -> bool: return a.slot < b.slot)
	for item in others:
		parts.append("[%s] %s" % [_slot_key(item.slot), item.display_name])
	return "    ".join(parts)


static func _slot_key(slot: int) -> String:
	return PlayerInput.key_label(StringName(PlayerInput.SLOT_ACTION_PREFIX + str(slot)))
