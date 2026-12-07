class_name Interactor
extends Node
## Local player only: finds the Interactable under the crosshair, shows what
## the interact key (E) would do, and asks the World's InteractionService
## when it is pressed.

## Physics layers that block the view: the world (layer 1) and other players.
const BLOCKING_LAYERS := 1

var _player: Player
var _camera: Camera3D
var _service: InteractionService
var _hud: Hud
var _focus: Interactable


## Called by the local Player. Remote players free this node instead.
func setup(player: Player, camera: Camera3D) -> void:
	_player = player
	_camera = camera
	_hud = get_tree().get_first_node_in_group(Hud.GROUP) as Hud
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
	if not reason.is_empty() and _hud != null:
		_hud.flash(reason)


## The prompt for what the crosshair is on ("" if nothing).
func prompt_text() -> String:
	if _focus == null:
		return ""
	var reason := _focus.check(_player)
	return reason if not reason.is_empty() else "[E] " + _focus.get_prompt(_player)


func _physics_process(_delta: float) -> void:
	if _player != null:
		refresh(Input.mouse_mode == Input.MOUSE_MODE_CAPTURED)


## Finds what the crosshair is on (nothing unless [param looking]: the mouse
## is free while in menus) and updates the prompt.
func refresh(looking := true) -> void:
	_focus = _find_focus() if looking else null
	if _hud != null:
		_hud.set_prompt(prompt_text())


func _unhandled_input(event: InputEvent) -> void:
	if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED and event.is_action_pressed("interact"):
		interact()
		get_viewport().set_input_as_handled()


func _find_focus() -> Interactable:
	var from := _camera.global_position
	var to := from - _camera.global_basis.z * InteractionService.REACH
	var query := PhysicsRayQueryParameters3D.create(from, to, BLOCKING_LAYERS | Interactable.LAYER,
			[_player.get_rid()])
	query.collide_with_areas = true
	var hit := _player.get_world_3d().direct_space_state.intersect_ray(query)
	var found := hit.get("collider") as Interactable
	return found if found != null and found.enabled else null
