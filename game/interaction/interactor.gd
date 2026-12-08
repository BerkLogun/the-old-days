class_name Interactor
extends Node
## Local player only: finds the Interactable under the crosshair, says what
## the interact key would do (the HUD shows it), and asks the World's
## InteractionService when it is pressed.

## The line for what the crosshair is on changed ("" for nothing).
signal prompt_changed(prompt: String)
## The interaction was refused; [param reason] says why.
signal refused(reason: String)

## Physics layers that block the view: the world (layer 1) and other players.
const BLOCKING_LAYERS := 1

var _player: Player
var _camera: Camera3D
var _service: InteractionService
var _input: PlayerInput
var _focus: Interactable
var _prompt := ""


## Called by the local Player. Remote players free this node instead.
func setup(player: Player, camera: Camera3D, input: PlayerInput) -> void:
	_player = player
	_camera = camera
	_input = input
	_input.action_pressed.connect(_on_action_pressed)
	var world := get_tree().get_first_node_in_group(World.GROUP) as World
	if world != null:
		_service = world.get_interactions()


## What the crosshair is on (null if nothing within reach).
func get_focus() -> Interactable:
	return _focus


## Uses what the crosshair is on, or shows why that can't be done.
func interact() -> void:
	if _focus == null or _service == null:
		return
	var reason := _service.request(_player, _focus)
	if not reason.is_empty():
		refused.emit(reason)


## The prompt for what the crosshair is on ("" if nothing).
func prompt_text() -> String:
	if _focus == null:
		return ""
	var reason := _focus.check(_player)
	return reason if not reason.is_empty() \
			else "[%s] %s" % [PlayerInput.key_label(&"interact"), _focus.get_prompt(_player)]


func _physics_process(_delta: float) -> void:
	if _player != null:
		refresh(_input.is_looking())


## Finds what the crosshair is on (nothing unless [param looking]: the mouse
## is free while in menus) and updates the prompt.
func refresh(looking := true) -> void:
	_focus = _find_focus() if looking else null
	var prompt := prompt_text()
	if prompt != _prompt:
		_prompt = prompt
		prompt_changed.emit(prompt)


## The current prompt (what [signal prompt_changed] last said).
func get_prompt() -> String:
	return _prompt


func _on_action_pressed(action: StringName) -> void:
	if action == &"interact":
		interact()


func _find_focus() -> Interactable:
	var from := _camera.global_position
	var to := from - _camera.global_basis.z * InteractionService.REACH
	var query := PhysicsRayQueryParameters3D.create(from, to, BLOCKING_LAYERS | Interactable.LAYER,
			[_player.get_rid()])
	query.collide_with_areas = true
	var hit := _player.get_world_3d().direct_space_state.intersect_ray(query)
	var found := hit.get("collider") as Interactable
	return found if found != null and found.enabled else null
