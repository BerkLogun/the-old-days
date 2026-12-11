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

## The most things carried (the wire format counts them in a byte).
const MAX_CARRIED := 255

## Items a new player carries.
@export var starting_items: Array[ItemDefinition] = []

## What the player carries, kept in step on every machine. One value, so a
## change always arrives whole:
##   carried:  Array of { "item": StringName id, "state": Dictionary }
##   equipped: index into carried, -1 for an empty hand
## Change it only on the host, and only by assigning a new Dictionary: the
## change is noticed by assignment, not by edits made in place.
var net_state := {"carried": [], "equipped": -1}:
	set(value):
		net_state = value
		_encoding = true
		net_bytes = encode_state(value)
		_encoding = false
		state_changed.emit()

## net_state as it travels (ItemsSync in player.tscn replicates this, not the
## Dictionary): see encode_state. Set by the synchronizer on other machines.
var net_bytes := PackedByteArray():
	set(value):
		if value == net_bytes:
			return
		net_bytes = value
		if not _encoding:
			net_state = decode_state(value)

var _encoding := false

## Set by apply_state: the pockets were restored from a save, so _ready must
## not refill them with starting items (an empty list is a real saved state).
var _restored := false

## Host only: when the current action finishes.
var _busy_until_ms := 0
## Host only: the current (or last) action's event and item, and when it
## started, so a use may follow straight on (ItemDefinition.continue_after).
var _current_event := &""
var _current_item := &""
var _event_started_ms := 0


func _ready() -> void:
	if multiplayer.is_server() and not _restored and net_state.carried.is_empty():
		var carried := []
		for item in starting_items:
			carried.append({"item": item.id, "state": item.initial_state()})
		net_state = {"carried": carried, "equipped": -1}


## [param state] (a net_state) as bytes: u8 equipped + 1, u8 item count, and
## per item: u8 catalog index, u8 value count, then the state's values as s16
## in the order of the definition's initial_state(). A cigarette, lighter and
## beer: 16 bytes (Godot's own encoding of the Dictionary: 332). A state
## that doesn't fit (a value that isn't a small int or bool, an unknown item
## or key) falls back to Godot's encoding after a 0xFF byte.
static func encode_state(state: Dictionary) -> PackedByteArray:
	var bytes := PackedByteArray()
	var carried: Array = state.get("carried", [])
	bytes.append(int(state.get("equipped", -1)) + 1)
	bytes.append(carried.size())
	for entry: Dictionary in carried:
		var index := ItemCatalog.index_of(entry.item)
		var item := ItemCatalog.at(index)
		var values: Dictionary = entry.state
		var keys: Array = item.initial_state().keys() if item != null else []
		if index < 0 or index > 254 or keys.size() != values.size() or carried.size() > 255:
			return _fallback(state)
		bytes.append(index)
		bytes.append(keys.size())
		for key: Variant in keys:
			if not values.has(key):
				return _fallback(state)
			var value: Variant = values[key]
			if typeof(value) == TYPE_BOOL:
				value = int(value)
			if typeof(value) != TYPE_INT or value < -32768 or value > 32767:
				return _fallback(state)
			bytes.resize(bytes.size() + 2)
			bytes.encode_s16(bytes.size() - 2, value)
	return bytes


## The net_state in [param bytes] (see encode_state); empty pockets if they
## don't make sense.
static func decode_state(bytes: PackedByteArray) -> Dictionary:
	var empty := {"carried": [], "equipped": -1}
	if bytes.size() >= 1 and bytes[0] == 0xFF:
		var decoded: Variant = bytes_to_var(bytes.slice(1))
		return decoded if decoded is Dictionary else empty
	if bytes.size() < 2:
		return empty
	var carried := []
	var at := 2
	for i in bytes[1]:
		if at + 2 > bytes.size():
			return empty
		var item := ItemCatalog.at(bytes[at])
		var count := bytes[at + 1]
		at += 2
		if item == null or at + count * 2 > bytes.size():
			return empty
		var initial := item.initial_state()
		if initial.size() != count:
			return empty
		var values := {}
		for key: Variant in initial.keys():
			var value := bytes.decode_s16(at)
			values[key] = bool(value) if typeof(initial[key]) == TYPE_BOOL else value
			at += 2
		carried.append({"item": item.id, "state": values})
	var equipped := bytes[0] - 1
	if at != bytes.size() or equipped >= carried.size():
		return empty
	return {"carried": carried, "equipped": equipped}


static func _fallback(state: Dictionary) -> PackedByteArray:
	var bytes := PackedByteArray([0xFF])
	bytes.append_array(var_to_bytes(state))
	return bytes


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


## The pockets as plain data for a save: only strings, numbers, bools, arrays
## and dictionaries, copied so later changes don't reach it. The busy timer is
## not part of it (a half-played action just keeps its current state).
func get_state() -> Dictionary:
	var carried := []
	for entry: Dictionary in net_state.carried:
		carried.append({"id": String(entry.item), "state": entry.state.duplicate(true)})
	return {"equipped": int(net_state.equipped), "carried": carried}


## Host only: replaces the pockets (starting items included) with a saved
## [method get_state]. The data may be hand-edited, stale or have been through
## JSON (every number a float), so each piece is checked: unknown or repeated
## ids are dropped, each state is rebuilt from the definition's initial state
## (see [method state_from]), and [code]equipped[/code] must name an item that
## can be held, else the hand is empty. An empty list stays empty.
func apply_state(data: Dictionary) -> void:
	assert(multiplayer.is_server(), "Only the host changes items.")
	var carried := []
	var seen := {}
	# Saved index -> index after unknown items were dropped.
	var new_index := {}
	var raw: Variant = data.get("carried")
	if raw is Array:
		for i in (raw as Array).size():
			var entry: Variant = raw[i]
			if not entry is Dictionary or carried.size() >= MAX_CARRIED:
				continue
			var id: Variant = entry.get("id")
			if not id is String and not id is StringName:
				continue
			var item := ItemCatalog.find(StringName(id))
			if item == null or seen.has(item.id):
				continue
			seen[item.id] = true
			new_index[i] = carried.size()
			carried.append({"item": item.id, "state": state_from(item, entry.get("state"))})
	var equipped := -1
	var saved_equipped: Variant = _whole_number(data.get("equipped"))
	if new_index.has(saved_equipped) and ItemCatalog.find(carried[new_index[saved_equipped]].item).is_holdable():
		equipped = new_index[saved_equipped]
	_restored = true
	net_state = {"carried": carried, "equipped": equipped}


## A state for [param item] built from [param saved] (anything, e.g. read from
## a file): starts from the definition's initial_state(), so the keys, their
## order and their types are exactly what the encoder expects, then takes each
## saved value that has the right kind. Whole floats (JSON) become ints; an int
## is kept within 0 and its initial value when that is positive (drags left,
## sips left) and within what the wire holds otherwise. Unknown keys are
## ignored, missing or unusable ones keep the initial value.
static func state_from(item: ItemDefinition, saved: Variant) -> Dictionary:
	var state := item.initial_state()
	if not saved is Dictionary:
		return state
	for key: Variant in state.keys():
		if not (saved as Dictionary).has(key):
			continue
		var value: Variant = saved[key]
		var initial: Variant = state[key]
		match typeof(initial):
			TYPE_BOOL:
				if value is bool:
					state[key] = value
				elif value is int or value is float:
					state[key] = value != 0
			TYPE_INT:
				var number: Variant = _whole_number(value, true)
				if number != null:
					var low := 0 if initial > 0 else -32768
					var high: int = initial if initial > 0 else 32767
					state[key] = clampi(number, low, high)
			TYPE_FLOAT:
				if (value is int or value is float) and is_finite(value):
					state[key] = float(value)
			_:
				if typeof(value) == typeof(initial):
					state[key] = value.duplicate(true) if value is Array or value is Dictionary else value
	return state


## [param value] as an int if it is an int or a float that is a whole number
## (what JSON makes of an int), otherwise -1 (or null when [param or_null]).
static func _whole_number(value: Variant, or_null := false) -> Variant:
	if value is int:
		return value
	if value is float and is_finite(value) and absf(value) < 1.0e9 and value == roundf(value):
		return roundi(value)
	return null if or_null else -1


## "" if [param item_id] can be refilled at the shop right now, otherwise why
## not. Only items the player starts with (starting_items) and can hold, and
## only when the one they carry isn't as fresh as it started, or is gone
## (dropped).
func check_refill(item_id: StringName) -> String:
	var item := _starting_item(item_id)
	if item == null:
		return "You can't take that."
	if has_item(item_id) and state_of(item_id) == item.initial_state():
		return "You already have a fresh %s." % item.display_name.to_lower()
	if is_busy():
		return "Your hands are busy."
	return ""


## Host only, after [method check_refill]: puts [param item_id] back the way
## the player started with it (initial_state): the carried one is replaced in
## place (and stays in the hand if it was there), a missing one is put in the
## pockets. Never more than the one the player started with: a second request
## finds it fresh and is refused. Replacing a missing one is limited
## ([member _restocks]), so drop-and-refill can't fill the street with cans.
## No busy lock (nothing to animate). Tells only the owner (event REFILL), for
## the HUD.
func refill(item_id: StringName) -> void:
	assert(multiplayer.is_server(), "Only the host changes items.")
	var item := _starting_item(item_id)
	var next := net_state.duplicate(true)
	var index := _index_of(item_id)
	if index >= 0:
		next.carried[index].state = item.initial_state()
	elif _restocks.allow(get_owner_peer()):
		next.carried.append({"item": item.id, "state": item.initial_state()})
	else:
		return
	net_state = next
	var owner_peer := get_owner_peer()
	if owner_peer == multiplayer.get_unique_id() or owner_peer in multiplayer.get_peers():
		_play.rpc_id(owner_peer, item.id, ItemDefinition.REFILL)


## What USE will do right now, as a short verb for hints ("" if nothing).
func use_verb() -> String:
	var held := get_equipped()
	return held.use_verb(get_equipped_state()) if held != null else ""


# --- Host side ----------------------------------------------------------------

## Item requests per player: the game sends at most a few a second (actions
## take seconds); shared by all holders, keyed by the sender.
static var _limiter := RateLimiter.new("item requests", 8.0, 8.0)
## Shop refills of an item the player no longer has (dropped, a flicked butt),
## per player: one of each at once, then one per 30 s. Far more than smoking
## and drinking use up; it only stops drop-and-refill loops.
static var _restocks := RateLimiter.new("shop restocks", 1.0 / 30.0, 2.0)


@rpc("any_peer", "call_remote", "reliable")
func _request(action: int, item_id: StringName) -> void:
	if multiplayer.is_server() and _limiter.allow(multiplayer.get_remote_sender_id()):
		_handle_request(multiplayer.get_remote_sender_id(), action, item_id)


func _handle_request(sender: int, action: int, item_id: StringName) -> void:
	if sender != get_owner_peer():
		push_warning("[Items] peer %d tried to control player %d's items; ignored." % [sender, get_owner_peer()])
		return
	if action < 0 or action >= Action.size():
		return
	if is_busy() and not _follows_on(action):
		return
	if not check(action, item_id).is_empty():
		return
	var item := ItemCatalog.find(item_id) if action == Action.EQUIP else get_equipped()
	var event := _apply(action as Action, item)
	var now := Time.get_ticks_msec()
	_busy_until_ms = now + int(item.duration_of(event) * 1000.0)
	_current_event = event
	_current_item = item.id
	_event_started_ms = now
	_play.rpc(item.id, event)


## True if [param action] may start while the current action still plays:
## another use of the item in the hand, far enough into a sip or a drag
## (ItemDefinition.continue_after) that the hand is still at the mouth.
func _follows_on(action: int) -> bool:
	if action != Action.USE or get_equipped_id() != _current_item:
		return false
	var after := get_equipped().continue_after(_current_event)
	return after >= 0.0 and Time.get_ticks_msec() >= _event_started_ms + int(after * 1000.0)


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


## The starting item with [param item_id] that the shop has, or null: only
## items you hold and use up (not the lighter).
func _starting_item(item_id: StringName) -> ItemDefinition:
	for item in starting_items:
		if item != null and item.id == item_id and item.is_holdable():
			return item
	return null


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
