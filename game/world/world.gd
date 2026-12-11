class_name World
extends Node3D
## The playable level. Provides spawn locations, a place for dropped items and
## the InteractionService; knows nothing about networking itself (players and
## dropped items are created by the PlayerSpawner and DroppedItemSpawner
## child nodes). The services are children too (Chat, Voice, Persistence);
## Persistence is the last child, so the host's own player and the spawners
## are ready when it starts.

## This machine's own player appeared (or left: null). The HUD follows it.
signal local_player_changed(player: Player)

## The loaded world is in this group, so gameplay code can find it.
const GROUP := "world"
## How far below the hand to look for the ground when dropping something.
const DROP_RAY_LENGTH := 4.0

# Collected on first use: child nodes such as the PlayerSpawner run their
# _ready (and may spawn players) before this node's _ready.
var _spawn_points: Array[Node3D] = []
var _local_player: Player
# The in-game map, looked up on first use (see get_map_info).
var _map_info: MapInfo
var _map_info_checked := false

@onready var _dropped_item_spawner: DroppedItemSpawner = $DroppedItemSpawner


func _enter_tree() -> void:
	add_to_group(GROUP)


## Spawn transform for the [param index]-th player. With more players than
## spawn points, each further round is shifted a little so nobody starts
## inside someone else.
func get_spawn_transform(index: int) -> Transform3D:
	if _spawn_points.is_empty():
		_spawn_points = _collect_spawn_points()
	if _spawn_points.is_empty():
		push_error("World has no spawn points; spawning at the origin.")
		return Transform3D.IDENTITY
	var spawn := _spawn_points[index % _spawn_points.size()].global_transform
	var round_index := floori(float(index) / _spawn_points.size())
	return spawn.translated(Vector3(1.5 * (round_index % 2), 0.0, 1.2 * floorf(round_index / 2.0)))


## This machine's own player (null before it is spawned).
func get_local_player() -> Player:
	return _local_player


## Called by the local Player when it enters (and with null when it leaves).
func set_local_player(player: Player) -> void:
	if player != _local_player:
		_local_player = player
		local_player_changed.emit(player)


## Where players ask to use things in the world (see Interactable).
func get_interactions() -> InteractionService:
	# Not an @onready var: players are spawned before this node's _ready.
	return $InteractionService as InteractionService


## Player movement over the network (inputs up, snapshots down).
func get_movement() -> MovementReplicator:
	return $MovementReplicator as MovementReplicator


## Text chat and slash commands (see ChatService).
func get_chat() -> ChatService:
	# Not an @onready var: players are spawned before this node's _ready.
	return $Chat as ChatService


## Proximity voice chat routing (see VoiceService).
func get_voice() -> VoiceService:
	# Not an @onready var: players are spawned before this node's _ready.
	return $Voice as VoiceService


## Saved players and dropped items between sessions (see PersistenceService).
func get_persistence() -> PersistenceService:
	# Not an @onready var: players are spawned before this node's _ready.
	return $Persistence as PersistenceService


## The in-game map of this place (M key): the minimap of a generated map
## (tools/mapgen) in this world, or null when there is none (the street).
## Looked up once, on first use (the map is in place by then).
func get_map_info() -> MapInfo:
	if not _map_info_checked:
		_map_info_checked = true
		_map_info = MapInfo.find_in(self)
	return _map_info


## Host only. Drops [param item_id] (in [param state]) from [param hand_position];
## it lands on whatever is below (ignoring players) and is shown to everyone.
func drop_item(item_id: StringName, state: Dictionary, hand_position: Vector3, yaw: float) -> void:
	var query := PhysicsRayQueryParameters3D.create(hand_position, hand_position + Vector3.DOWN * DROP_RAY_LENGTH)
	var exclude: Array[RID] = []
	for player in $Players.get_children():
		if player is CollisionObject3D:
			exclude.append((player as CollisionObject3D).get_rid())
	query.exclude = exclude
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	var ground: Vector3 = hit.position if not hit.is_empty() else Vector3(hand_position.x, 0.0, hand_position.z)
	_dropped_item_spawner.drop(item_id, state, hand_position, ground, yaw)


func _collect_spawn_points() -> Array[Node3D]:
	var points: Array[Node3D] = []
	for child in $SpawnPoints.get_children():
		if child is Node3D:
			points.append(child)
	return points
