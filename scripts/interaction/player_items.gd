class_name PlayerItems
extends Node
## What one player carries and is doing with it: a cigarette, a lighter and a
## beer can. Smoking and drinking are each player's own business; nothing
## here is shared between players.
##
## Host-authoritative. This node's multiplayer authority is the host (peer 1),
## not the player who owns it:
##   1. The owning player asks for an action with [method request].
##   2. The host checks it came from the owner and is allowed right now
##      ([method check]), then changes the state below and broadcasts what
##      happened as a one-shot [enum Event] ([signal event_played]) for animations.
##   3. The state variables replicate from the host to everyone through the
##      ItemsSync synchronizer, only when they change, and are included when a
##      player first appears, so people who join later see the current state.
## Presentation (first-person, third-person) only listens to the signals.

## Emitted on every machine when the host accepts an action. Drives one-shot
## animations; the resulting state arrives separately via [signal state_changed].
signal event_played(event: Event)
## Emitted on every machine when any replicated state variable changes.
signal state_changed

enum Item { NONE, CIGARETTE, BEER }
## What a player can ask for.
enum Action { TOGGLE_CIGARETTE, TOGGLE_BEER, USE, DROP }
## What actually happened, for animation.
enum Event { EQUIP, PUT_AWAY, LIGHT, DRAG, OPEN, SIP, DROP }

## How long each one-shot action takes (seconds). The host refuses new
## actions until the current one has finished.
const LIGHT_TIME := 1.8
const DRAG_TIME := 2.6
## When, during a drag, the smoke is breathed out.
const EXHALE_AT := 1.7
const OPEN_TIME := 0.9
const SIP_TIME := 2.2
const EQUIP_TIME := 0.3
const DROP_TIME := 0.3
## A cigarette lasts this many drags; a can this many sips.
const DRAGS_PER_CIGARETTE := 10
const SIPS_PER_BEER := 6

# Replicated from the host (see ItemsSync in player.tscn). Change only on the host.
var equipped := Item.NONE:
	set(value):
		equipped = value
		state_changed.emit()
var has_cigarette := true:
	set(value):
		has_cigarette = value
		state_changed.emit()
var has_lighter := true:
	set(value):
		has_lighter = value
		state_changed.emit()
var has_beer := true:
	set(value):
		has_beer = value
		state_changed.emit()
var cigarette_lit := false:
	set(value):
		cigarette_lit = value
		state_changed.emit()
var drags_left := DRAGS_PER_CIGARETTE:
	set(value):
		drags_left = value
		state_changed.emit()
var beer_open := false:
	set(value):
		beer_open = value
		state_changed.emit()
var sips_left := SIPS_PER_BEER:
	set(value):
		sips_left = value
		state_changed.emit()

## Host only: when the current action finishes.
var _busy_until_ms := 0


## The player this belongs to.
func get_player() -> Player:
	return get_parent() as Player


## Peer id of the player who may control these items.
func get_owner_peer() -> int:
	return get_parent().get_multiplayer_authority()


## Asks the host to perform [param action]. Safe to call on any machine; only
## the owner's requests are accepted.
func request(action: Action) -> void:
	if multiplayer.is_server():
		_handle_request(multiplayer.get_unique_id(), action)
	else:
		_request.rpc_id(1, action)


## Returns "" if [param action] is allowed in the current state, otherwise a
## short reason for the player. Used by the host to validate and by the local
## player to show hints without a round trip.
func check(action: Action) -> String:
	match action:
		Action.TOGGLE_CIGARETTE:
			if equipped == Item.CIGARETTE:
				return "Finish it or flick it away first." if cigarette_lit else ""
			if not has_cigarette:
				return "No cigarettes left."
			return _check_can_switch()
		Action.TOGGLE_BEER:
			if equipped == Item.BEER:
				return ""
			if not has_beer:
				return "No beer left."
			return _check_can_switch()
		Action.USE:
			match equipped:
				Item.CIGARETTE:
					if not cigarette_lit and not has_lighter:
						return "No lighter."
					if cigarette_lit and drags_left <= 0:
						return "It's finished."
					return ""
				Item.BEER:
					if beer_open and sips_left <= 0:
						return "It's empty."
					return ""
			return "Nothing in your hand."
		Action.DROP:
			return "" if equipped != Item.NONE else "Nothing in your hand."
	return "Unknown action."


## What USE will do right now, as a short verb for hints ("" if nothing).
func use_verb() -> String:
	match equipped:
		Item.CIGARETTE:
			return "Smoke" if cigarette_lit else "Light it"
		Item.BEER:
			return "Drink" if beer_open else "Open"
	return ""


func _check_can_switch() -> String:
	if equipped == Item.CIGARETTE and cigarette_lit:
		return "Finish your cigarette or flick it away first."
	return ""


# --- Host side ----------------------------------------------------------------

@rpc("any_peer", "call_remote", "reliable")
func _request(action: int) -> void:
	if multiplayer.is_server():
		_handle_request(multiplayer.get_remote_sender_id(), action)


func _handle_request(sender: int, action: int) -> void:
	if sender != get_owner_peer():
		push_warning("[Items] peer %d tried to control player %d's items; ignored." % [sender, get_owner_peer()])
		return
	if action < 0 or action >= Action.size():
		return
	if Time.get_ticks_msec() < _busy_until_ms:
		return
	if not check(action).is_empty():
		return
	var event := _apply(action as Action)
	_busy_until_ms = Time.get_ticks_msec() + int(duration_of(event) * 1000.0)
	_play.rpc(event)


## How long an event's animation takes (seconds).
static func duration_of(event: Event) -> float:
	match event:
		Event.LIGHT:
			return LIGHT_TIME
		Event.DRAG:
			return DRAG_TIME
		Event.OPEN:
			return OPEN_TIME
		Event.SIP:
			return SIP_TIME
		Event.DROP:
			return DROP_TIME
	return EQUIP_TIME


## Changes the state for an accepted action and returns what happened.
func _apply(action: Action) -> Event:
	match action:
		Action.TOGGLE_CIGARETTE:
			var equip := equipped != Item.CIGARETTE
			equipped = Item.CIGARETTE if equip else Item.NONE
			return Event.EQUIP if equip else Event.PUT_AWAY
		Action.TOGGLE_BEER:
			var equip := equipped != Item.BEER
			equipped = Item.BEER if equip else Item.NONE
			return Event.EQUIP if equip else Event.PUT_AWAY
		Action.USE:
			if equipped == Item.CIGARETTE:
				if not cigarette_lit:
					cigarette_lit = true
					return Event.LIGHT
				drags_left -= 1
				return Event.DRAG
			if not beer_open:
				beer_open = true
				return Event.OPEN
			sips_left -= 1
			return Event.SIP
	_drop_equipped()
	return Event.DROP


func _drop_equipped() -> void:
	var world := get_tree().get_first_node_in_group(World.GROUP) as World
	var player := get_player()
	if world != null and player != null:
		var kind := DroppedItem.Kind.CIGARETTE
		if equipped == Item.CIGARETTE:
			kind = DroppedItem.Kind.BUTT if cigarette_lit else DroppedItem.Kind.CIGARETTE
		elif beer_open:
			kind = DroppedItem.Kind.EMPTY_CAN if sips_left <= 0 else DroppedItem.Kind.OPEN_CAN
		else:
			kind = DroppedItem.Kind.CLOSED_CAN
		world.drop_item(kind, player.get_hand_position(), player.rotation.y)
	if equipped == Item.CIGARETTE:
		has_cigarette = false
		cigarette_lit = false
	else:
		has_beer = false
		beer_open = false
	equipped = Item.NONE


# --- Everyone -----------------------------------------------------------------

@rpc("authority", "call_local", "reliable")
func _play(event: int) -> void:
	event_played.emit(event as Event)
