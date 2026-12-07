class_name World
extends Node3D
## The playable level. Provides spawn locations, a place for dropped items and
## the InteractionService; knows nothing about networking itself (players and
## dropped items are created by the PlayerSpawner and DroppedItemSpawner
## child nodes).

## The loaded world is in this group, so gameplay code can find it.
const GROUP := "world"
## How far below the hand to look for the ground when dropping something.
const DROP_RAY_LENGTH := 4.0

# Collected on first use: child nodes such as the PlayerSpawner run their
# _ready (and may spawn players) before this node's _ready.
var _spawn_points: Array[Node3D] = []

@onready var _dropped_item_spawner: DroppedItemSpawner = $DroppedItemSpawner


func _enter_tree() -> void:
	add_to_group(GROUP)


## Spawn transform for the [param index]-th player; wraps around if there are
## more players than spawn points.
func get_spawn_transform(index: int) -> Transform3D:
	if _spawn_points.is_empty():
		_spawn_points = _collect_spawn_points()
	if _spawn_points.is_empty():
		push_error("World has no spawn points; spawning at the origin.")
		return Transform3D.IDENTITY
	return _spawn_points[index % _spawn_points.size()].global_transform


## Where players ask to use things in the world (see Interactable).
func get_interactions() -> InteractionService:
	# Not an @onready var: players are spawned before this node's _ready.
	return $InteractionService as InteractionService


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
