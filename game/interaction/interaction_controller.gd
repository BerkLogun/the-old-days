class_name InteractionController
extends Node
## Local player only: turns item actions from PlayerInput into item requests
## for the host, and says which item keys do what right now (the HUD shows
## it). Refused actions are reported immediately, without waiting for the
## host (the host checks again anyway).
##
## Number keys are item slots: input action item_slot_N takes out (or puts
## away) the item whose definition has slot N.
##
## Holding the use key keeps using until the key is let go or the item can't
## be used any more (the can is empty): a sip or a drag is followed on while
## the hand is still at the mouth (ItemDefinition.continue_after), anything
## else (opening, lighting) once it has played out. Only the first press
## reports a refusal.

## The key hints changed (see [method hint_text]).
signal hint_changed(hint: String)
## An action can't be done right now; [param reason] says why ("No lighter.").
signal refused(reason: String)
## Something worth a short message happened to our items ("Got a fresh beer.").
signal notified(text: String)

## After a use has played out, wait this much longer before asking again
## (the host may have accepted it a moment before we heard of it).
const REPEAT_MARGIN := 0.1
## Asking to follow on a sip or a drag: this much after the moment the host
## allows it (we heard of the event after the host started it, so the host
## is further on than we are).
const FOLLOW_ON_MARGIN := 0.05
## While held but nothing is playing (the hands were busy taking it out, or
## the host didn't answer), ask again this often.
const RETRY_INTERVAL := 0.4

var _items: ItemHolder
var _use_held := false
## Seconds until the next use is asked for while the use key is held.
var _repeat_in := 0.0


## Called by the local Player. Remote players free this node instead.
func setup(items: ItemHolder, input: PlayerInput) -> void:
	_items = items
	_items.state_changed.connect(_on_items_changed)
	_items.event_played.connect(_on_item_event)
	input.action_pressed.connect(_on_action_pressed)
	input.action_released.connect(_on_action_released)


## Holds (or lets go of) the use key, as the player's input does: while
## held, uses are repeated. For tests and for anything that takes over input.
func set_use_held(held: bool) -> void:
	_use_held = held
	if held:
		# Pressed again while a sip still plays: carry on once it's done.
		_repeat_in = maxf(_repeat_in, RETRY_INTERVAL)


func is_use_held() -> bool:
	return _use_held


func _process(delta: float) -> void:
	_repeat_in = maxf(_repeat_in - delta, 0.0)
	if not _use_held or _items == null or _repeat_in > 0.0:
		return
	_repeat_in = RETRY_INTERVAL
	if _items.check(ItemHolder.Action.USE).is_empty():
		_items.request(ItemHolder.Action.USE)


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
			set_use_held(true)
			perform(ItemHolder.Action.USE)
		&"drop_item":
			perform(ItemHolder.Action.DROP)
		_:
			var slot := PlayerInput.slot_of(action)
			var item := _item_in_slot(slot) if slot > 0 else null
			if item != null:
				perform(ItemHolder.Action.EQUIP, item.id)


func _on_action_released(action: StringName) -> void:
	if action == &"use_item":
		set_use_held(false)


func _on_item_event(item_id: StringName, event: StringName) -> void:
	if event == ItemDefinition.REFILL:
		notified.emit("Got a fresh %s." % ItemCatalog.find(item_id).display_name.to_lower())
	elif not event in [ItemDefinition.EQUIP, ItemDefinition.PUT_AWAY, ItemDefinition.DROP]:
		# A use (a sip, a drag, lighting up): the next one while still at the
		# mouth if it can follow on, else once it has played out.
		var item := ItemCatalog.find(item_id)
		var after := item.continue_after(event)
		_repeat_in = after + FOLLOW_ON_MARGIN if after >= 0.0 else item.duration_of(event) + REPEAT_MARGIN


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
