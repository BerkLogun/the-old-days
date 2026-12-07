class_name InteractionController
extends Node
## Local player only: turns key presses into item requests for the host and
## keeps the HUD's key hints up to date. Refused actions show the reason
## immediately, without waiting for the host (the host checks again anyway).

var _items: PlayerItems
var _hud: Hud
var _was_captured := false


## Called by the local Player. Remote players free this node instead.
func setup(items: PlayerItems) -> void:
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
	var action := _action_for(event)
	if action < 0:
		return
	get_viewport().set_input_as_handled()
	perform(action as PlayerItems.Action)


## Asks for [param action], or shows why it can't be done.
func perform(action: PlayerItems.Action) -> void:
	var reason := _items.check(action)
	if not reason.is_empty():
		if _hud != null:
			_hud.flash(reason)
		return
	_items.request(action)


static func _action_for(event: InputEvent) -> int:
	if event.is_action_pressed("equip_cigarette"):
		return PlayerItems.Action.TOGGLE_CIGARETTE
	if event.is_action_pressed("equip_beer"):
		return PlayerItems.Action.TOGGLE_BEER
	if event.is_action_pressed("use_item"):
		return PlayerItems.Action.USE
	if event.is_action_pressed("drop_item"):
		return PlayerItems.Action.DROP
	return -1


func _update_hud() -> void:
	if _hud == null:
		return
	var captured := Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	_hud.set_crosshair_visible(captured)
	_hud.set_hint(hint_text() if captured else "Click to look around")


## The key hints for the current state.
func hint_text() -> String:
	var parts: Array[String] = []
	match _items.equipped:
		PlayerItems.Item.CIGARETTE:
			if _items.check(PlayerItems.Action.USE).is_empty():
				parts.append("[LMB] " + _items.use_verb())
			parts.append("[G] Flick it" if _items.cigarette_lit else "[G] Drop")
			if not _items.cigarette_lit:
				parts.append("[1] Put away")
		PlayerItems.Item.BEER:
			if _items.check(PlayerItems.Action.USE).is_empty():
				parts.append("[LMB] " + _items.use_verb())
			parts.append("[G] Drop")
			parts.append("[2] Put away")
	if _items.equipped != PlayerItems.Item.CIGARETTE and _items.has_cigarette \
			and _items.check(PlayerItems.Action.TOGGLE_CIGARETTE).is_empty():
		parts.append("[1] Cigarette")
	if _items.equipped != PlayerItems.Item.BEER and _items.has_beer \
			and _items.check(PlayerItems.Action.TOGGLE_BEER).is_empty():
		parts.append("[2] Beer")
	return "    ".join(parts)
