class_name Player
extends CharacterBody3D
## A player: first-person control for the local one, smooth third-person
## presentation for everyone else's.
##
## Movement is server-authoritative. Every physics tick the controlling
## machine turns its PlayerInput into a numbered MoveInput; [method _step]
## (walk, sprint, jump, gravity, collision) is the one movement rule, run:
## - on the server, for every player, from the inputs it received
##   (ServerInputQueue: in order, once each, never faster than real time);
## - on the owner's machine, at once, as a prediction, so moving never waits
##   for the network. The inputs go to the server (MovementReplicator); when
##   the server's state for an input differs from what was predicted, the
##   player is put where the server says and the inputs the server hasn't
##   applied yet are replayed ([method _reconcile]); the camera eases over the
##   difference.
## A listen-server host is the server for its own player: no prediction.
##
## Local (this machine is the node's multiplayer authority): owns the camera,
## hides its own body, and tells the World it is the local player, so the HUD
## can follow it.
##
## Remote on a client: no physics; every frame it takes the interpolated
## state from PlayerSync (fed by the server's snapshots) and animates the body
## from how fast it is actually moving. Remote on the server: simulated as
## above and drawn with physics interpolation (listen server).
##
## On a dedicated server every player is remote and nobody looks at them: the
## body, its animation, the name plate and held-item models are removed.
##
## Local smoothness: physics runs at a fixed rate (60 Hz) with physics
## interpolation enabled (project setting). The camera is top-level and
## positioned every rendered frame from the interpolated body position, while
## its rotation comes straight from the mouse, so looking around never waits
## for a physics tick.

@export_group("Movement")
@export var walk_speed := 3.5
@export var sprint_speed := 6.0
@export var jump_velocity := 4.6
@export var ground_acceleration := 14.0
@export var air_acceleration := 3.0

@export_group("Camera")
@export var eye_height := 1.6
@export var max_pitch_degrees := 85.0
## Vertical camera bob while walking, in metres. 0 disables it.
@export var view_bob_amount := 0.03
## Camera bob cycles per metre walked (two steps per stride).
@export var view_bob_per_meter := 1.1
## How far the view sways at dizziness 1 (Intoxication): roll, pitch and yaw
## in degrees, sideways in metres. It has no ceiling: twice as dizzy sways
## twice as far, and faster.
@export var sway_roll_degrees := 9.0
@export var sway_pitch_degrees := 3.5
@export var sway_yaw_degrees := 5.0
@export var sway_sideways := 0.12
## Past dizziness 1 the field of view breathes in and out this many degrees
## per extra level.
@export var sway_fov_degrees := 6.0

## The character model's T-shirt material, tinted per player.
const SHIRT_MATERIAL := "M_CharacterShirt"
## Shirt colours, picked per player so friends are easy to tell apart.
const SHIRT_COLORS: Array[Color] = [
	Color(0.3, 0.36, 0.5), Color(0.55, 0.22, 0.2), Color(0.28, 0.45, 0.28),
	Color(0.6, 0.48, 0.22), Color(0.42, 0.3, 0.5), Color(0.22, 0.45, 0.5),
]

## Size of one pixel of the voice icon (metres): about the height of the
## name plate's letters.
const VOICE_ICON_PIXEL_SIZE := 0.012
## Space between the name and the voice icon (metres).
const VOICE_ICON_GAP := 0.04

## Inputs a client sends per second (each batch repeats the last few inputs).
const INPUT_SEND_HZ := 30
## Each batch carries this many of the newest inputs: losing two batches in a
## row still loses no input at 60 Hz.
const INPUT_REDUNDANCY := 6
## Farthest from the origin (metres, on each axis) a restored position may be.
const MAX_RESTORE_DISTANCE := 320.0
## Predicted ticks kept for replay (2 s at 60 Hz); older ones are dropped.
const MAX_HISTORY := 120
## A prediction this close to the server's state counts as right.
const CORRECTION_TOLERANCE := 0.01
## The camera eases over a correction at this rate (per second)...
const CORRECTION_DECAY := 12.0
## ...unless it is bigger than this (metres): then it just jumps.
const MAX_SMOOTHED_CORRECTION := 2.0

## Display name, set by the spawner from the host's roster.
var player_name := ""
## Local player on a client: how its prediction has fared (for diagnostics).
var prediction_stats := {"corrections": 0, "max_error": 0.0, "replayed": 0}

var _is_local := false
## Local player only: the world it announced itself to.
var _world: World
var _yaw := 0.0
var _pitch := 0.0
var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity")
var _bob_phase := 0.0
## Local player: runs faster the dizzier they are (see _update_camera).
var _sway_clock := 0.0
var _base_fov := 75.0
## Local player: bends the walk while dizzy (null elsewhere).
var _drunk_walk: DrunkWalk
var _remote_speed := 0.0
var _last_remote_position := Vector3.ZERO
## Grounded after the last movement step. Part of the simulated state (unlike
## is_on_floor(), it can be restored when replaying from the server's state).
var _grounded := false
## Server: this player's inputs (remote players only).
var _inputs := ServerInputQueue.new()
## Client, local player: next input number, predicted ticks not yet confirmed
## (Dictionaries: input, position, velocity, grounded), ticks since last send.
var _next_seq := 0
var _history: Array[Dictionary] = []
var _ticks_since_send := 0
## Client, local player: the newest server state not yet compared with the
## prediction (Dictionary: ack, position, velocity, grounded; empty if none).
var _server_state := {}
## Client, local player: the last server state compared with the prediction.
## Snapshots repeat it while the server has no new input of ours to simulate
## (it is waiting for them); those need no second look.
var _confirmed := {}
## Client, local player: how far the camera is drawn from the body after a
## correction (eases to zero).
var _correction_offset := Vector3.ZERO
## Remote players: the microphone icon beside the name plate while they are
## heard talking (made on first use, see [method set_voice_indicator]).
var _voice_icon: Sprite3D
## Remote players: local time (seconds) their position was last updated for.
## Lets diagnostics measure motion against the moment it was actually sampled.
var remote_sample_time := 0.0

@onready var _visual_root: PlayerAnimator = $VisualRoot
@onready var _sync: PlayerSync = $PlayerSync
@onready var _camera_pivot: Node3D = $CameraPivot
@onready var _camera: Camera3D = $CameraPivot/Camera3D
@onready var _name_plate: Label3D = $NamePlate
@onready var _name_plate_offset: Vector3 = _name_plate.position
@onready var _items: ItemHolder = $Items
@onready var _intoxication: Intoxication = $Intoxication
@onready var _input: PlayerInput = $PlayerInput


func _ready() -> void:
	_yaw = rotation.y
	_camera_pivot.position.y = eye_height
	if Network.is_dedicated_server():
		_strip_presentation()
	else:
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
		_base_fov = _camera.fov
		_drunk_walk = DrunkWalk.new()
		_camera.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		_camera.make_current()
		# First person: don't render our own body from inside it.
		_visual_root.visible = false
		_name_plate.visible = false
		($CameraPivot/Camera3D/FirstPersonItems as FirstPersonItems).setup(_items)
		get_controls().setup(_items, _input)
		get_interactor().setup(self, _camera, _input)
		_intoxication.set_local(true)
		_intoxication.felt.connect(get_controls().notified.emit)
		$ThirdPersonItems.queue_free()
		_update_camera()
		_world = get_tree().get_first_node_in_group(World.GROUP) as World
		if _world != null:
			_world.set_local_player(self)
	else:
		if _visual_root != null:
			($ThirdPersonItems as ThirdPersonItems).setup(_items)
		$InteractionController.queue_free()
		$Interactor.queue_free()
		_input.queue_free()
		_input = null
		_camera.queue_free()
		if not multiplayer.is_server():
			# Moved by PlayerSync's interpolation; don't interpolate it twice.
			set_physics_process(false)
			physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		elif _visual_root != null:
			# Listen host: the body is simulated from the owner's inputs, which
			# arrive unevenly (a short freeze, then a quick catch-up). Draw it
			# like clients do instead: through PlayerSync, a moment behind.
			for node: Node3D in [_visual_root, _name_plate]:
				node.top_level = true
				node.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		_last_remote_position = global_position


func _exit_tree() -> void:
	if is_instance_valid(_world) and _world.get_local_player() == self:
		_world.set_local_player(null)
	if _is_local:
		_set_screen_effects(0.0, 0.0)


## Gives this player to [param peer_id]: that machine moves it. Its items
## stay under the host's authority (see ItemHolder). Call before adding to
## the tree.
func set_owner_peer(peer_id: int) -> void:
	set_multiplayer_authority(peer_id)
	$Items.set_multiplayer_authority(MultiplayerPeer.TARGET_PEER_SERVER)


## What this player carries.
func get_items() -> ItemHolder:
	return _items


## Local player only (null for remote players): where its intent comes from.
func get_input() -> PlayerInput:
	return _input


## Local player only: item keys and their hints.
func get_controls() -> InteractionController:
	return $InteractionController as InteractionController


## Local player only: what the crosshair is on and the interact key.
func get_interactor() -> Interactor:
	return $Interactor as Interactor


## Where the player looks: x = yaw, y = head pitch (radians, up is positive).
func get_look() -> Vector2:
	return Vector2(_yaw, _pitch)


## Turns the view to [param yaw] and [param pitch] (clamped like the mouse).
func set_look(yaw: float, pitch: float) -> void:
	_yaw = wrapf(yaw, -PI, PI)
	var max_pitch := deg_to_rad(max_pitch_degrees)
	_pitch = clampf(pitch, -max_pitch, max_pitch)


## Where the eyes are, in world space (interactions are measured from here).
func get_eye_position() -> Vector3:
	return global_position + Vector3.UP * eye_height


## Roughly where the right hand is, in world space (items are dropped from here).
func get_hand_position() -> Vector3:
	return global_position + Basis(Vector3.UP, rotation.y) * Vector3(0.22, 1.1, -0.45)


## Current movement animation state (for tests and future gameplay).
## Always IDLE on a dedicated server, which doesn't animate.
func get_animation_state() -> PlayerAnimator.State:
	return _visual_root.state if _visual_root != null else PlayerAnimator.State.IDLE


## How tipsy and light-headed this player is (null on a dedicated server).
func get_intoxication() -> Intoxication:
	return _intoxication


## True if this machine controls this player.
func is_local() -> bool:
	return _is_local


## Where this machine draws the player: for the local player the
## interpolated position between physics ticks; for someone else's, where
## PlayerSync placed it (on a listen host that is the drawn body, not the
## simulated one).
func get_visual_position() -> Vector3:
	if not _is_local and _visual_root != null and _visual_root.top_level:
		return _visual_root.global_position
	if is_physics_processing() and is_inside_tree():
		return get_global_transform_interpolated().origin
	return global_position


## Someone else's player: where their voice comes from. A VoiceSpeaker
## hangs here, so the sound follows the drawn body (on the listen host that
## is the top-level VisualRoot, not the simulated body). The mouth marker of
## the model, or a point at mouth height if the model has none. Null for the
## local player (nobody hears themselves) and on a dedicated server.
func get_voice_anchor() -> Node3D:
	if _is_local or _visual_root == null:
		return null
	if is_instance_valid(_visual_root.mouth):
		return _visual_root.mouth
	var anchor := _visual_root.get_node_or_null(^"VoiceAnchor") as Node3D
	if anchor == null:
		anchor = Marker3D.new()
		anchor.name = "VoiceAnchor"
		anchor.position = Vector3.UP * VoiceConfig.MOUTH_HEIGHT
		_visual_root.add_child(anchor)
	return anchor


## Someone else's player: shows or hides the small microphone beside the
## name plate (VoiceClient: while their voice is heard here). It is a child
## of the plate, so it follows it wherever the plate is drawn.
func set_voice_indicator(on: bool) -> void:
	if _is_local or _name_plate == null:
		return
	if on and _voice_icon == null:
		_voice_icon = _make_voice_icon()
	if _voice_icon != null:
		_voice_icon.visible = on


func is_voice_indicator_shown() -> bool:
	return _voice_icon != null and _voice_icon.visible


## Server: inputs that arrived for this player (from its owner only; the
## MovementReplicator checks the sender).
func receive_inputs(inputs: Array[MoveInput]) -> void:
	if multiplayer.is_server() and not _is_local:
		_inputs.receive(inputs)


## Server: number of the last input simulated for this player (-1: none yet).
func last_processed_input() -> int:
	return _inputs.last_processed


## Server: what a snapshot says about this player to its owner.
func get_owner_state() -> Dictionary:
	return {"ack": _inputs.last_processed, "position": global_position, "velocity": velocity,
			"grounded": _grounded}


## Client, local player: the server's state after input [code]ack[/code]
## (see get_owner_state). Compared with the prediction on the next tick.
func receive_server_state(state: Dictionary) -> void:
	if not _is_local or multiplayer.is_server():
		return
	if _server_state.is_empty() or state.ack >= _server_state.ack:
		_server_state = state


## Client, remote player: a snapshot from the server, taken at server time
## [param time].
func receive_snapshot(time: float, position: Vector3, yaw: float, pitch: float, on_floor: bool) -> void:
	if not _is_local and not multiplayer.is_server():
		_sync.add_snapshot(time, PlayerSync._now(), position, yaw, pitch, on_floor)


## Client, remote player: the server says nothing changed up to server time
## [param time] (the player wasn't listed in that snapshot).
func hold_snapshot(time: float) -> void:
	if not _is_local and not multiplayer.is_server():
		_sync.repeat_last(time, PlayerSync._now())


## Listen host, someone else's player: records the simulated state at server
## time [param time] (once per physics tick, by the MovementReplicator) for
## drawing it smoothly.
func record_simulated_state(time: float) -> void:
	_sync.add_snapshot(time, PlayerSync._now(), global_position, rotation.y, _pitch, _grounded)


## Moves the player instantly (spawning / respawning), without interpolating
## from the old position.
func teleport(target: Transform3D) -> void:
	global_position = target.origin
	_yaw = target.basis.get_euler().y
	rotation = Vector3(0.0, _yaw, 0.0)
	velocity = Vector3.ZERO
	_grounded = false
	_history.clear()
	_confirmed = {}
	_correction_offset = Vector3.ZERO
	reset_physics_interpolation()


## For a save: where the player stands and looks and what they carry, as plain
## data. Read on the server, which knows every player's true look direction.
func get_state() -> Dictionary:
	var at := global_position
	return {"position": [at.x, at.y, at.z], "yaw": _yaw, "pitch": _pitch, "items": _items.get_state()}


## Server: restores a saved [method get_state]. The items are applied whatever
## the pose looks like; the pose only if [method pose_from_state] accepts it
## (otherwise the player stays where they spawned). True if a pose was applied,
## so the caller knows to tell the owner (see [method restore_pose]).
func apply_state(data: Dictionary) -> bool:
	assert(multiplayer.is_server(), "Only the host restores players.")
	var saved_items: Variant = data.get("items")
	if saved_items is Dictionary:
		_items.apply_state(saved_items)
	var pose := pose_from_state(data)
	if pose.is_empty():
		return false
	restore_pose(pose.position, pose.yaw, pose.pitch)
	return true


## The pose in a saved player state ([method get_state]) as
## {position, yaw, pitch}, or {} if it is missing or unusable: the position
## must be three finite numbers within [constant MAX_RESTORE_DISTANCE] of the
## origin (the movement snapshots only reach about 327 m), the angles finite.
## The pitch is limited to what a movement input can carry; [method set_look]
## then applies this player's own limit.
static func pose_from_state(data: Dictionary) -> Dictionary:
	var raw: Variant = data.get("position")
	if not raw is Array or (raw as Array).size() != 3:
		return {}
	var parts: Array[float] = []
	for part: Variant in raw:
		if not _is_finite_number(part) or absf(part) > MAX_RESTORE_DISTANCE:
			return {}
		parts.append(float(part))
	var yaw: Variant = data.get("yaw")
	var pitch: Variant = data.get("pitch")
	if not _is_finite_number(yaw) or not _is_finite_number(pitch):
		return {}
	return {"position": Vector3(parts[0], parts[1], parts[2]), "yaw": wrapf(float(yaw), -PI, PI),
			"pitch": clampf(float(pitch), -MoveInput.MAX_PITCH, MoveInput.MAX_PITCH)}


static func _is_finite_number(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(value)


## Puts the player at [param position] looking along [param yaw] and
## [param pitch], for good: runs on the server and, through whatever tells the
## owner, on the owner's machine too (their own camera and inputs are what
## keep the look direction, so the server alone could not make it stick).
## Others see a jump, not a slide: a jump of more than PlayerSync.TELEPORT_DISTANCE
## between two snapshots is not interpolated.
func restore_pose(position: Vector3, yaw: float, pitch: float) -> void:
	teleport(Transform3D(Basis(Vector3.UP, yaw), position))
	set_look(yaw, pitch)
	_camera_pivot.rotation.x = _pitch
	if multiplayer.is_server() and not _is_local:
		# Inputs from before this are still waiting: simulated now, their old
		# yaw and pitch would overwrite the restored look. Drop them, but keep the
		# numbering so inputs still in flight are not accepted twice.
		var fresh := ServerInputQueue.new()
		fresh.last_received = _inputs.last_received
		fresh.last_processed = _inputs.last_processed
		_inputs = fresh
	else:
		# The owner (or the listen host): a server state from before is stale.
		_server_state = {}


func _process(delta: float) -> void:
	if is_local():
		var look := _input.take_look()
		if look != Vector2.ZERO:
			set_look(_yaw + look.x, _pitch + look.y)
		_correction_offset *= exp(-CORRECTION_DECAY * delta)
		_sway_clock += delta * (1.0 + 0.25 * maxf(_intoxication.dizziness() - 1.0, 0.0))
		_update_camera()
		_set_screen_effects(_intoxication.dizziness(), _intoxication.head_rush())
	else:
		_update_remote(delta)


func _physics_process(delta: float) -> void:
	if _is_local:
		if not _server_state.is_empty():
			_reconcile()
		var move := _input.get_move()
		if _drunk_walk != null and _intoxication != null:
			# Dizzy: the walk and the heading wander (see DrunkWalk).
			var steered := _drunk_walk.steer(move, _intoxication.dizziness(), delta)
			move = steered.move
			if steered.turn != 0.0:
				set_look(_yaw + steered.turn, _pitch)
		var input := MoveInput.create(_next_seq, move, _input.is_jump_pressed(),
				_input.is_sprinting(), _yaw, _pitch)
		_next_seq += 1
		_step(input)
		if not multiplayer.is_server():
			_remember(input)
			_send_inputs()
		if _grounded:
			var walked := Vector2(velocity.x, velocity.z).length() * delta
			_bob_phase = fmod(_bob_phase + walked * view_bob_per_meter * PI, TAU)
	else:
		# Server, someone else's player: simulate what they asked for.
		for input in _inputs.take_for_tick():
			_step(input)


## The movement rule: one physics tick of [param input]. Runs the same on the
## server (authoritative), on the owner's machine (prediction) and in replays.
func _step(input: MoveInput) -> void:
	var delta := 1.0 / Engine.physics_ticks_per_second
	rotation.y = input.yaw
	if not _is_local:
		_yaw = input.yaw
		_pitch = input.pitch
	_camera_pivot.rotation.x = input.pitch

	if not _grounded:
		velocity.y -= _gravity * delta
	elif input.jump:
		velocity.y = jump_velocity

	var direction := Basis(Vector3.UP, input.yaw) * Vector3(input.move.x, 0.0, input.move.y)
	var speed := sprint_speed if input.sprint else walk_speed
	var acceleration := ground_acceleration if _grounded else air_acceleration
	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	horizontal = horizontal.move_toward(direction * speed, acceleration * speed * delta)
	velocity.x = horizontal.x
	velocity.z = horizontal.z

	move_and_slide()
	_grounded = is_on_floor()


## Client, local player: keeps the predicted tick for replaying.
func _remember(input: MoveInput) -> void:
	_history.append({"input": input, "position": global_position, "velocity": velocity,
			"grounded": _grounded})
	if _history.size() > MAX_HISTORY:
		_history.pop_front()


## Client, local player: sends the newest inputs, INPUT_SEND_HZ times a second.
func _send_inputs() -> void:
	_ticks_since_send += 1
	if _ticks_since_send * INPUT_SEND_HZ < Engine.physics_ticks_per_second or _history.is_empty():
		return
	_ticks_since_send = 0
	var batch: Array[MoveInput] = []
	for i in range(maxi(0, _history.size() - INPUT_REDUNDANCY), _history.size()):
		batch.append(_history[i].input)
	var replicator := _world.get_movement() if is_instance_valid(_world) else null
	if replicator != null:
		replicator.send_inputs(MoveInput.encode_batch(batch))


## Client, local player: compares the server's state with what was predicted
## for the same input; if they differ, takes the server's state and replays
## the inputs the server hasn't applied yet.
func _reconcile() -> void:
	var state := _server_state
	_server_state = {}
	if not _confirmed.is_empty():
		if state.ack < _confirmed.ack:
			return  # older than what was already checked
		if state.ack == _confirmed.ack and _same_state(_confirmed, state):
			return  # the server simulated nothing new for us since
	# Forget what the server has confirmed.
	var predicted := {}
	while not _history.is_empty() and _history[0].input.seq <= state.ack:
		predicted = _history.pop_front()
	_confirmed = state
	if not predicted.is_empty() and predicted.input.seq == state.ack and _same_state(predicted, state):
		return
	var before := global_position
	global_position = state.position
	velocity = state.velocity
	_grounded = state.grounded
	for entry in _history:
		_step(entry.input)
		entry.position = global_position
		entry.velocity = velocity
		entry.grounded = _grounded
	var error := before.distance_to(global_position)
	prediction_stats.corrections += 1
	prediction_stats.replayed += _history.size()
	prediction_stats.max_error = maxf(prediction_stats.max_error, error)
	_correction_offset += before - global_position
	if _correction_offset.length() > MAX_SMOOTHED_CORRECTION:
		_correction_offset = Vector3.ZERO
		reset_physics_interpolation()


func _same_state(a: Dictionary, b: Dictionary) -> bool:
	return a.position.distance_to(b.position) <= CORRECTION_TOLERANCE \
			and a.velocity.distance_to(b.velocity) <= CORRECTION_TOLERANCE * 10.0 \
			and a.grounded == b.grounded


func _update_camera() -> void:
	var bob := absf(sin(_bob_phase)) * view_bob_amount
	var eye := get_global_transform_interpolated().origin + _correction_offset \
			+ Vector3(0.0, eye_height + bob, 0.0)
	# Dizzy: the view sways (only the view; where you walk and look is untouched).
	var sway := Vector4.ZERO
	var dizzy := _intoxication.dizziness() if _intoxication != null else 0.0
	var fov := _base_fov
	if dizzy > 0.0:
		sway = sway_at(_sway_clock) * dizzy
		eye += Basis(Vector3.UP, _yaw) * Vector3(sway.w * sway_sideways, 0.0, 0.0)
		fov += sin(_sway_clock * 0.9) * sway_fov_degrees * maxf(dizzy - 1.0, 0.0)
	_camera.fov = clampf(fov, 30.0, 140.0)
	_camera.global_transform = Transform3D(Basis.from_euler(Vector3(
			_pitch + sway.y * deg_to_rad(sway_pitch_degrees),
			_yaw + sway.z * deg_to_rad(sway_yaw_degrees),
			sway.x * deg_to_rad(sway_roll_degrees))), eye)


## The dizzy sway at [param time] seconds, each part -1..1: x roll, y pitch,
## z yaw, w sideways. Slow, uneven waves (sums of sines that don't repeat
## together), so it drifts rather than ticks.
static func sway_at(time: float) -> Vector4:
	return Vector4(
		0.7 * sin(time * 0.83) + 0.3 * sin(time * 2.17 + 1.0),
		0.6 * sin(time * 0.61 + 2.0) + 0.4 * sin(time * 1.73),
		0.7 * sin(time * 0.47 + 0.5) + 0.3 * sin(time * 1.31 + 3.0),
		0.8 * sin(time * 0.71 + 1.4) + 0.2 * sin(time * 1.9))


## The retro screen pass's dizzy wobble and head-rush darkening (global
## shader parameters, see shaders/retro_screen.gdshader).
static func _set_screen_effects(dizziness: float, head_rush: float) -> void:
	RenderingServer.global_shader_parameter_set(&"screen_dizziness", dizziness)
	RenderingServer.global_shader_parameter_set(&"screen_head_rush", head_rush)


func _update_remote(delta: float) -> void:
	if _visual_root == null or not _sync.has_state():
		return
	remote_sample_time = PlayerSync._now()
	var state := _sync.sample(remote_sample_time)
	var on_floor: bool = state.on_floor
	if _visual_root.top_level:
		# Listen host: move only what is seen; the body stays where it is simulated.
		_visual_root.global_transform = Transform3D(Basis(Vector3.UP, state.yaw), state.position)
		_name_plate.global_position = state.position + _name_plate_offset
		_visual_root.set_look_pitch(state.pitch)
	else:
		global_position = state.position
		rotation.y = state.yaw
		_pitch = state.pitch
		_visual_root.set_look_pitch(_pitch)
	var drawn := get_visual_position()
	if delta > 0.0:
		var moved := Vector2(drawn.x - _last_remote_position.x, drawn.z - _last_remote_position.z).length()
		# Smoothed, so frame-to-frame unevenness doesn't flicker the animation.
		_remote_speed = lerpf(_remote_speed, moved / delta, clampf(10.0 * delta, 0.0, 1.0))
	_last_remote_position = drawn
	_visual_root.set_sway(_intoxication.dizziness())
	_visual_root.update_locomotion(_remote_speed, on_floor, delta)


## Dedicated server: drops everything that only exists to be seen.
func _strip_presentation() -> void:
	for node: Node in [_visual_root, _name_plate, $ThirdPersonItems, _intoxication]:
		remove_child(node)
		node.free()
	_visual_root = null
	_name_plate = null
	_intoxication = null


## The microphone icon, billboarded like the plate and drawn just right of
## its text (Sprite3D.offset is in the billboard's plane, so "right" is
## right on screen from any side).
func _make_voice_icon() -> Sprite3D:
	var icon := Sprite3D.new()
	icon.name = "VoiceIcon"
	icon.texture = VoiceMicIcon.get_texture()
	icon.pixel_size = VOICE_ICON_PIXEL_SIZE
	icon.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	icon.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	icon.alpha_cut = SpriteBase3D.ALPHA_CUT_DISCARD
	icon.shaded = false
	var font := _name_plate.font if _name_plate.font != null else ThemeDB.fallback_font
	var text_width := font.get_string_size(_name_plate.text, HORIZONTAL_ALIGNMENT_LEFT, -1,
			_name_plate.font_size).x + _name_plate.outline_size
	var half_text := text_width * 0.5 * _name_plate.pixel_size
	icon.offset.x = (half_text + VOICE_ICON_GAP) / icon.pixel_size + icon.texture.get_width() * 0.5
	_name_plate.add_child(icon)
	return icon


func _apply_shirt_color() -> void:
	var body := _visual_root.find_child("Body", true, false) as MeshInstance3D
	var color := SHIRT_COLORS[absi(hash(get_multiplayer_authority())) % SHIRT_COLORS.size()]
	for surface in body.mesh.get_surface_count():
		var material := body.mesh.surface_get_material(surface)
		if material.resource_path.get_file().get_basename() == SHIRT_MATERIAL:
			var shirt := material.duplicate() as ShaderMaterial
			shirt.set_shader_parameter(&"albedo_color", color)
			body.set_surface_override_material(surface, shirt)
