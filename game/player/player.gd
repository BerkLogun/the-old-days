class_name Player
extends CharacterBody3D
## A player: first-person control for the local one, smooth third-person
## presentation for everyone else's.
##
## Local (this machine is the node's multiplayer authority): reads input,
## moves with physics (walk, sprint, jump, gravity, collision), owns the
## camera, hides its own body, and hands its state to PlayerSync.
##
## Remote: no physics or input; every frame it takes the interpolated state
## from PlayerSync (position, yaw, head pitch, grounded) and animates the
## body from how fast it is actually moving.
##
## Local smoothness: physics runs at a fixed 60 Hz with physics interpolation
## enabled (project setting). The camera is top-level and positioned every
## rendered frame from the interpolated body position, while its rotation comes
## straight from the mouse, so looking around never waits for a physics tick.

@export_group("Movement")
@export var walk_speed := 3.5
@export var sprint_speed := 6.0
@export var jump_velocity := 4.6
@export var ground_acceleration := 14.0
@export var air_acceleration := 3.0

@export_group("Camera")
@export var mouse_sensitivity := 0.0025
@export var eye_height := 1.6
@export var max_pitch_degrees := 85.0
## Vertical camera bob while walking, in metres. 0 disables it.
@export var view_bob_amount := 0.03
## Camera bob cycles per metre walked (two steps per stride).
@export var view_bob_per_meter := 1.1

## The character model's T-shirt material, tinted per player.
const SHIRT_MATERIAL := "M_CharacterShirt"
## Shirt colours, picked per player so friends are easy to tell apart.
const SHIRT_COLORS: Array[Color] = [
	Color(0.3, 0.36, 0.5), Color(0.55, 0.22, 0.2), Color(0.28, 0.45, 0.28),
	Color(0.6, 0.48, 0.22), Color(0.42, 0.3, 0.5), Color(0.22, 0.45, 0.5),
]

## Display name, set by the spawner from the host's roster.
var player_name := ""

var _is_local := false
var _yaw := 0.0
var _pitch := 0.0
var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity")
var _bob_phase := 0.0
var _remote_speed := 0.0
var _last_remote_position := Vector3.ZERO
## Remote players: local time (seconds) their position was last updated for.
## Lets diagnostics measure motion against the moment it was actually sampled.
var remote_sample_time := 0.0

@onready var _visual_root: PlayerAnimator = $VisualRoot
@onready var _sync: PlayerSync = $PlayerSync
@onready var _camera_pivot: Node3D = $CameraPivot
@onready var _camera: Camera3D = $CameraPivot/Camera3D
@onready var _name_plate: Label3D = $NamePlate
@onready var _items: ItemHolder = $Items


func _ready() -> void:
	_yaw = rotation.y
	_camera_pivot.position.y = eye_height
	_name_plate.text = player_name
	_apply_shirt_color()
	# The spawner sets our start transform before we enter the tree; don't
	# interpolate from the origin to it.
	reset_physics_interpolation()
	# Decided once: when a session ends the peer id changes, and the authority
	# check would briefly give the wrong answer while the world is torn down.
	_is_local = is_multiplayer_authority()
	if _is_local:
		_camera.top_level = true
		_camera.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		_camera.make_current()
		# First person: don't render our own body from inside it.
		_visual_root.visible = false
		_name_plate.visible = false
		($CameraPivot/Camera3D/FirstPersonItems as FirstPersonItems).setup(_items)
		($InteractionController as InteractionController).setup(_items)
		($Interactor as Interactor).setup(self, _camera)
		$ThirdPersonItems.queue_free()
		_update_camera()
	else:
		($ThirdPersonItems as ThirdPersonItems).setup(_items)
		$InteractionController.queue_free()
		$Interactor.queue_free()
		_camera.queue_free()
		set_physics_process(false)
		set_process_unhandled_input(false)
		# Remote motion is interpolated by PlayerSync; don't interpolate it twice.
		physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		_last_remote_position = global_position


## Gives this player to [param peer_id]: that machine moves it. Its items
## stay under the host's authority (see ItemHolder). Call before adding to
## the tree.
func set_owner_peer(peer_id: int) -> void:
	set_multiplayer_authority(peer_id)
	$Items.set_multiplayer_authority(MultiplayerPeer.TARGET_PEER_SERVER)


## What this player carries.
func get_items() -> ItemHolder:
	return _items


## Where the eyes are, in world space (interactions are measured from here).
func get_eye_position() -> Vector3:
	return global_position + Vector3.UP * eye_height


## Roughly where the right hand is, in world space (items are dropped from here).
func get_hand_position() -> Vector3:
	return global_position + Basis(Vector3.UP, rotation.y) * Vector3(0.22, 1.1, -0.45)


## Current movement animation state (for tests and future gameplay).
func get_animation_state() -> PlayerAnimator.State:
	return _visual_root.state


## True if this machine controls this player.
func is_local() -> bool:
	return _is_local


## Moves the player instantly (spawning / respawning), without interpolating
## from the old position.
func teleport(target: Transform3D) -> void:
	global_position = target.origin
	_yaw = target.basis.get_euler().y
	rotation = Vector3(0.0, _yaw, 0.0)
	velocity = Vector3.ZERO
	reset_physics_interpolation()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	elif event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		# screen_relative is in real screen pixels; relative is scaled down by the
		# low-res game viewport, which would make sensitivity depend on window size.
		var motion := (event as InputEventMouseMotion).screen_relative
		_yaw = wrapf(_yaw - motion.x * mouse_sensitivity, -PI, PI)
		var max_pitch := deg_to_rad(max_pitch_degrees)
		_pitch = clampf(_pitch - motion.y * mouse_sensitivity, -max_pitch, max_pitch)


func _process(delta: float) -> void:
	if is_local():
		_update_camera()
	else:
		_update_remote(delta)


func _physics_process(delta: float) -> void:
	if not is_local():
		return
	rotation.y = _yaw
	_camera_pivot.rotation.x = _pitch

	if not is_on_floor():
		velocity.y -= _gravity * delta
	elif Input.is_action_just_pressed("jump"):
		velocity.y = jump_velocity

	var input := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	var direction := Basis(Vector3.UP, _yaw) * Vector3(input.x, 0.0, input.y)
	var speed := sprint_speed if Input.is_action_pressed("sprint") else walk_speed
	var acceleration := ground_acceleration if is_on_floor() else air_acceleration
	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	horizontal = horizontal.move_toward(direction * speed, acceleration * speed * delta)
	velocity.x = horizontal.x
	velocity.z = horizontal.z

	move_and_slide()
	_sync.capture(global_position, _yaw, _pitch, is_on_floor())

	if is_on_floor():
		var walked := Vector2(velocity.x, velocity.z).length() * delta
		_bob_phase = fmod(_bob_phase + walked * view_bob_per_meter * PI, TAU)


func _update_camera() -> void:
	var bob := absf(sin(_bob_phase)) * view_bob_amount
	var eye := get_global_transform_interpolated().origin + Vector3(0.0, eye_height + bob, 0.0)
	_camera.global_transform = Transform3D(Basis.from_euler(Vector3(_pitch, _yaw, 0.0)), eye)


func _update_remote(delta: float) -> void:
	var on_floor := true
	if _sync.has_state():
		remote_sample_time = PlayerSync._now()
		var state := _sync.sample(remote_sample_time)
		global_position = state.position
		rotation.y = state.yaw
		_visual_root.set_look_pitch(state.pitch)
		on_floor = state.on_floor
	if delta > 0.0:
		var moved := Vector2(global_position.x - _last_remote_position.x,
				global_position.z - _last_remote_position.z).length()
		# Smoothed, so frame-to-frame unevenness doesn't flicker the animation.
		_remote_speed = lerpf(_remote_speed, moved / delta, clampf(10.0 * delta, 0.0, 1.0))
	_last_remote_position = global_position
	_visual_root.update_locomotion(_remote_speed, on_floor, delta)


func _apply_shirt_color() -> void:
	var body := _visual_root.find_child("Body", true, false) as MeshInstance3D
	var color := SHIRT_COLORS[absi(hash(get_multiplayer_authority())) % SHIRT_COLORS.size()]
	for surface in body.mesh.get_surface_count():
		var material := body.mesh.surface_get_material(surface)
		if material.resource_path.get_file().get_basename() == SHIRT_MATERIAL:
			var shirt := material.duplicate() as ShaderMaterial
			shirt.set_shader_parameter(&"albedo_color", color)
			body.set_surface_override_material(surface, shirt)
