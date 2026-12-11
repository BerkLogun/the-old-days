class_name PlayerInput
extends Node
## Local player only: the one place gameplay reads the keyboard and mouse.
## Turns them into intent (move, sprint, jump, look, and one-off actions such
## as use or interact) that the Player and its controllers act on. A seat or a
## vehicle can later take over by disabling this node and feeding its own
## intent; tests can do the same without faking key presses.
##
## Also owns the mouse while playing: the first click captures it (and does
## nothing else), and disabling the input (pause menu) releases it.
## Discrete actions and looking need the captured mouse; walking works
## whenever the input is enabled.
##
## All keys come from the InputMap (project settings), so they can be rebound
## later; [method key_label] names the current key for hints.

## A one-off action was pressed: one of [constant ACTIONS] or item_slot_N.
signal action_pressed(action: StringName)
## A key from [constant ACTIONS] that was pressed while looking was let go
## (also sent for each such key still down when looking stops), for actions
## that keep going while held (holding use keeps drinking).
signal action_released(action: StringName)
## Looking around started or stopped (mouse captured or released, input
## enabled or disabled).
signal looking_changed(looking: bool)

## Look speed at sensitivity 1 (Settings.mouse_sensitivity multiplies it).
const LOOK_RADIANS_PER_PIXEL := 0.0025
## One-off actions forwarded through [signal action_pressed].
const ACTIONS: Array[StringName] = [&"use_item", &"drop_item", &"interact"]
const SLOT_ACTION_PREFIX := "item_slot_"
const MAX_SLOTS := 9

## Off while a menu is open: no movement, no actions, mouse released.
var enabled := true:
	set(value):
		if value == enabled:
			return
		enabled = value
		_look = Vector2.ZERO
		if is_inside_tree():
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if enabled else Input.MOUSE_MODE_VISIBLE
		_update_looking()

var _look := Vector2.ZERO
var _was_looking := false
## Actions from ACTIONS pressed while looking and not yet released.
var _held: Dictionary[StringName, bool] = {}


func _ready() -> void:
	_was_looking = is_looking()


## True while mouse movement turns the view and actions are accepted.
func is_looking() -> bool:
	return enabled and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED


## Walking direction: x = right, y = back (as Input.get_vector).
func get_move() -> Vector2:
	if not enabled:
		return Vector2.ZERO
	return Input.get_vector(&"move_left", &"move_right", &"move_forward", &"move_back")


func is_sprinting() -> bool:
	return enabled and Input.is_action_pressed(&"sprint")


## True on the physics frame the jump key went down.
func is_jump_pressed() -> bool:
	return enabled and Input.is_action_just_pressed(&"jump")


## Look change since the last call, in radians (x = yaw, y = pitch; both
## positive when turning left / looking up).
func take_look() -> Vector2:
	var look := _look
	_look = Vector2.ZERO
	return look


## Short name of the first key or button bound to [param action] ("E", "LMB").
static func key_label(action: StringName) -> String:
	if not InputMap.has_action(action):
		return "?"
	for event in InputMap.action_get_events(action):
		if event is InputEventKey:
			var key := event as InputEventKey
			var code := key.keycode
			if key.physical_keycode != KEY_NONE:
				code = key.physical_keycode
				# The key at that position on this keyboard layout (Z on AZERTY
				# for W); the headless display server (tests) has no layout.
				if DisplayServer.get_name() != "headless":
					code = DisplayServer.keyboard_get_keycode_from_physical(key.physical_keycode)
			return OS.get_keycode_string(code)
		if event is InputEventMouseButton:
			match (event as InputEventMouseButton).button_index:
				MOUSE_BUTTON_LEFT:
					return "LMB"
				MOUSE_BUTTON_RIGHT:
					return "RMB"
				MOUSE_BUTTON_MIDDLE:
					return "MMB"
	return "?"


## The item slot an action selects (item_slot_3 -> 3), 0 for other actions.
static func slot_of(action: StringName) -> int:
	var name := String(action)
	return name.trim_prefix(SLOT_ACTION_PREFIX).to_int() if name.begins_with(SLOT_ACTION_PREFIX) else 0


func _process(_delta: float) -> void:
	# The mouse can also be released from outside (the window losing focus).
	_update_looking()


func _unhandled_input(event: InputEvent) -> void:
	if not enabled:
		return
	if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		if event is InputEventMouseButton and event.pressed:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			_update_looking()
			get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseMotion:
		# screen_relative is in real screen pixels; relative is scaled down by the
		# low-res game viewport, which would make sensitivity depend on window size.
		var motion := (event as InputEventMouseMotion).screen_relative
		_look -= motion * LOOK_RADIANS_PER_PIXEL * Settings.mouse_sensitivity
		return
	var action := _action_of(event)
	if action != &"":
		get_viewport().set_input_as_handled()
		if action in ACTIONS:
			_held[action] = true
		action_pressed.emit(action)
		return
	for held: StringName in _held.keys():
		if event.is_action_released(held):
			get_viewport().set_input_as_handled()
			_release(held)


func _action_of(event: InputEvent) -> StringName:
	for action in ACTIONS:
		if event.is_action_pressed(action):
			return action
	for slot in range(1, MAX_SLOTS + 1):
		var action := StringName(SLOT_ACTION_PREFIX + str(slot))
		if InputMap.has_action(action) and event.is_action_pressed(action):
			return action
	return &""


## True while [param action] (one of [constant ACTIONS]) is held down.
func is_held(action: StringName) -> bool:
	return _held.has(action)


func _release(action: StringName) -> void:
	if _held.erase(action):
		action_released.emit(action)


func _update_looking() -> void:
	var looking := is_looking()
	if looking != _was_looking:
		_was_looking = looking
		if not looking:
			for held: StringName in _held.keys():
				_release(held)
		looking_changed.emit(looking)
