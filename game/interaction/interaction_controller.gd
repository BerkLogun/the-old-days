class_name InteractionController
extends Node
## Local player only: turns key presses into item requests for the host and
## keeps the HUD's key hints up to date. Refused actions show the reason
## immediately, without waiting for the host (the host checks again anyway).
##
## Number keys are item slots: input action item_slot_N takes out (or puts
## away) the item whose definition has slot N.

const MAX_SLOTS := 9

var _items: ItemHolder
var _hud: Hud
var _was_captured := false


## Called by the local Player. Remote players free this node instead.
func setup(items: ItemHolder) -> void:
	_items = items
	_hud = get_tree().get_first_node_in_group(Hud.GROUP) as Hud
	_items.state_changed.connect(_update_hud)
	if _hud != null:
		_hud.visible = true
	_update_hud()


func _exit_tree() -> void:
	if is_instance_valid(_hud):
		_hud.visible = false


func _process(_delta: float) -> void:
	var captured := Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	if captured != _was_captured:
		_was_captured = captured
		_update_hud()


func _unhandled_input(event: InputEvent) -> void:
	# The first click only captures the mouse (handled by the Player).
	if _items == null or Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		return
	if event.is_action_pressed("use_item"):
		perform(ItemHolder.Action.USE)
	elif event.is_action_pressed("drop_item"):
		perform(ItemHolder.Action.DROP)
	else:
		var slot := _slot_pressed(event)
		if slot == 0:
			return
		var item := _item_in_slot(slot)
		if item == null:
			return
		perform(ItemHolder.Action.EQUIP, item.id)
	get_viewport().set_input_as_handled()


## Asks for [param action] ([param item_id] for EQUIP), or shows why it can't be done.
func perform(action: ItemHolder.Action, item_id := &"") -> void:
	var reason := _items.check(action, item_id)
	if not reason.is_empty():
		if _hud != null:
			_hud.flash(reason)
		return
	_items.request(action, item_id)


static func _slot_pressed(event: InputEvent) -> int:
	for slot in range(1, MAX_SLOTS + 1):
		var action := "item_slot_%d" % slot
		if InputMap.has_action(action) and event.is_action_pressed(action):
			return slot
	return 0


## The item for [param slot]: one we carry, else any known item (so the
## player is told "No beer left." instead of nothing happening).
func _item_in_slot(slot: int) -> ItemDefinition:
	for item_id in _items.get_item_ids():
		var item := ItemCatalog.find(item_id)
		if item.slot == slot:
			return item
	return ItemCatalog.in_slot(slot)


func _update_hud() -> void:
	if _hud == null:
		return
	var captured := Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	_hud.set_crosshair_visible(captured)
	_hud.set_hint(hint_text() if captured else "Click to look around")


## The key hints for the current state.
func hint_text() -> String:
	var parts: Array[String] = []
	var held := _items.get_equipped()
	if held != null:
		if _items.check(ItemHolder.Action.USE).is_empty():
			parts.append("[LMB] " + _items.use_verb())
		parts.append("[G] " + held.drop_verb(_items.get_equipped_state()))
		if _items.check(ItemHolder.Action.EQUIP, held.id).is_empty():
			parts.append("[%d] Put away" % held.slot)
	var others: Array[ItemDefinition] = []
	for item_id in _items.get_item_ids():
		var item := ItemCatalog.find(item_id)
		if item != held and item.is_holdable() and _items.check(ItemHolder.Action.EQUIP, item_id).is_empty():
			others.append(item)
	others.sort_custom(func(a: ItemDefinition, b: ItemDefinition) -> bool: return a.slot < b.slot)
	for item in others:
		parts.append("[%d] %s" % [item.slot, item.display_name])
	return "    ".join(parts)
