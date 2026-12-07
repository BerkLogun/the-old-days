class_name ItemHolder
extends Node
## What one player carries and has in their hand. Smoking and drinking are each
## player's own business; nothing here is shared between players.
##
## Generic: knows nothing about particular items. Item rules come from each
## item's ItemDefinition; what they look like is up to the presenters, which
## only listen to the signals below.
##
## Host-authoritative. This node's multiplayer authority is the host (peer 1),
## not the player who owns it:
##   1. The owning player asks for an action with [method request].
##   2. The host checks it came from the owner and is allowed right now
##      ([method check]), changes the state and broadcasts what happened as a
##      one-shot event ([signal event_played]) for animations.
##   3. The state replicates from the host to everyone through the ItemsSync
##      synchronizer when it changes, and is included when a player first
##      appears, so people who join later see the current state.

## Emitted on every machine when the host accepts an action. Drives one-shot
## animations; the resulting state arrives separately via [signal state_changed].
signal event_played(item_id: StringName, event: StringName)
## Emitted on every machine when the replicated state changes.
signal state_changed

## What a player can ask for. EQUIP toggles: takes the item out, or puts it away.
enum Action { EQUIP, USE, DROP }

## Items a new player carries.
@export var starting_items: Array[ItemDefinition] = []

## Replicated from the host (ItemsSync in player.tscn). One property, so a
## change always arrives whole:
##   carried:  Array of { "item": StringName id, "state": Dictionary }
##   equipped: index into carried, -1 for an empty hand
## Change it only on the host, and only by assigning a new Dictionary
## (see _commit): the synchronizer does not notice changes made in place.
var net_state := {"carried": [], "equipped": -1}:
	set(value):
		net_state = value
		state_changed.emit()

## Host only: when the current action finishes.
var _busy_until_ms := 0


func _ready() -> void:
	if multiplayer.is_server() and net_state.carried.is_empty():
		var carried := []
		for item in starting_items:
			carried.append({"item": item.id, "state": item.initial_state()})
		net_state = {"carried": carried, "equipped": -1}


## The player this belongs to.
func get_player() -> Player:
	return get_parent() as Player


## Peer id of the player who may control these items.
func get_owner_peer() -> int:
	return get_parent().get_multiplayer_authority()


# --- Reading the state (every machine) -----------------------------------------

## Ids of everything carried, in order.
func get_item_ids() -> Array[StringName]:
	var ids: Array[StringName] = []
	for entry: Dictionary in net_state.carried:
		ids.append(entry.item)
	return ids


func has_item(item_id: StringName) -> bool:
	return _index_of(item_id) >= 0


## State of the carried [param item_id] ({} if not carried). Read only.
func state_of(item_id: StringName) -> Dictionary:
	var index := _index_of(item_id)
	return net_state.carried[index].state if index >= 0 else {}


## The item in the hand, or null.
func get_equipped() -> ItemDefinition:
	var index: int = net_state.equipped
	return ItemCatalog.find(net_state.carried[index].item) if index >= 0 else null


## Id of the item in the hand, or &"".
func get_equipped_id() -> StringName:
	var item := get_equipped()
	return item.id if item != null else &""


## State of the item in the hand ({} if empty). Read only.
func get_equipped_state() -> Dictionary:
	var index: int = net_state.equipped
	return net_state.carried[index].state if index >= 0 else {}


# --- Asking (any machine) ------------------------------------------------------

## Asks the host to perform [param action] ([param item_id] for EQUIP). Safe to
## call on any machine; only the owner's requests are accepted.
func request(action: Action, item_id := &"") -> void:
	if multiplayer.is_server():
		_handle_request(multiplayer.get_unique_id(), action, item_id)
	else:
		_request.rpc_id(1, action, item_id)


## Returns "" if [param action] is allowed in the current state, otherwise a
## short reason for the player. Used by the host to validate and by the local
## player to show hints without a round trip.
func check(action: Action, item_id := &"") -> String:
	var held := get_equipped()
	match action:
		Action.EQUIP:
			var item := ItemCatalog.find(item_id)
			if item == null or not item.is_holdable():
				return "You can't hold that."
			if held == item:
				return item.check_put_away(get_equipped_state(), false)
			if not has_item(item_id):
				return item.none_left_text
			if held != null:
				return held.check_put_away(get_equipped_state(), true)
			return ""
		Action.USE:
			if held == null:
				return "Nothing in your hand."
			return held.check_use(self, get_equipped_state())
		Action.DROP:
			return "" if held != null else "Nothing in your hand."
	return "Unknown action."


## "" if [param item_id] in [param state] (e.g. lying on the ground) can be
## taken into the pockets right now, otherwise why not.
func check_receive(item_id: StringName, state: Dictionary) -> String:
	var item := ItemCatalog.find(item_id)
	if item == null:
		return "You can't take that."
	if has_item(item_id):
		return "You already have one."
	if is_busy():
		return "Your hands are busy."
	return item.check_pick_up(state)


## True while an action (lighting, a sip...) is still playing out. Only the
## host knows; elsewhere it is always false (the host checks anyway).
func is_busy() -> bool:
	return Time.get_ticks_msec() < _busy_until_ms


## Host only, after [method check_receive]: puts [param item_id] in
## [param state] in the pockets (not in the hand).
func receive(item_id: StringName, state: Dictionary) -> void:
	assert(multiplayer.is_server(), "Only the host changes items.")
	var next := net_state.duplicate(true)
	next.carried.append({"item": item_id, "state": state.duplicate(true)})
	net_state = next


## What USE will do right now, as a short verb for hints ("" if nothing).
func use_verb() -> String:
	var held := get_equipped()
	return held.use_verb(get_equipped_state()) if held != null else ""


# --- Host side ----------------------------------------------------------------

@rpc("any_peer", "call_remote", "reliable")
func _request(action: int, item_id: StringName) -> void:
	if multiplayer.is_server():
		_handle_request(multiplayer.get_remote_sender_id(), action, item_id)


func _handle_request(sender: int, action: int, item_id: StringName) -> void:
	if sender != get_owner_peer():
		push_warning("[Items] peer %d tried to control player %d's items; ignored." % [sender, get_owner_peer()])
		return
	if action < 0 or action >= Action.size():
		return
	if is_busy():
		return
	if not check(action, item_id).is_empty():
		return
	var item := ItemCatalog.find(item_id) if action == Action.EQUIP else get_equipped()
	var event := _apply(action as Action, item)
	_busy_until_ms = Time.get_ticks_msec() + int(item.duration_of(event) * 1000.0)
	_play.rpc(item.id, event)


## Changes the state for an accepted action and returns what happened.
func _apply(action: Action, item: ItemDefinition) -> StringName:
	var next := net_state.duplicate(true)
	var event := &""
	match action:
		Action.EQUIP:
			var index := _index_of(item.id)
			if next.equipped == index:
				next.equipped = -1
				event = ItemDefinition.PUT_AWAY
			else:
				next.equipped = index
				event = ItemDefinition.EQUIP
		Action.USE:
			event = item.use(self, next.carried[next.equipped].state)
		Action.DROP:
			var entry: Dictionary = next.carried[next.equipped]
			_drop(item, entry.state)
			next.carried.remove_at(next.equipped)
			next.equipped = -1
			event = ItemDefinition.DROP
	net_state = next
	return event


func _drop(item: ItemDefinition, state: Dictionary) -> void:
	var world := get_tree().get_first_node_in_group(World.GROUP) as World
	var player := get_player()
	if world != null and player != null:
		world.drop_item(item.id, state, player.get_hand_position(), player.rotation.y)


func _index_of(item_id: StringName) -> int:
	var carried: Array = net_state.carried
	for i in carried.size():
		if carried[i].item == item_id:
			return i
	return -1


# --- Everyone -----------------------------------------------------------------

@rpc("authority", "call_local", "reliable")
func _play(item_id: StringName, event: StringName) -> void:
	event_played.emit(item_id, event)
