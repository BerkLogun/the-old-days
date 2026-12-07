class_name PlayerSpawner
extends MultiplayerSpawner
## Creates and removes player nodes. Only the host decides who exists;
## MultiplayerSpawner replicates every spawn and despawn to the clients,
## including players that existed before a client joined.
##
## [member spawn_function] runs on every machine with the same data, so each
## player node gets the same name (the peer id), authority and start position
## everywhere. Clients must have the world loaded before they connect, so
## this spawner exists when the host's replication messages arrive.

const PLAYER_SCENE: PackedScene = preload("res://scenes/player/player.tscn")

@export var world: World

var _next_spawn_index := 0


func _ready() -> void:
	spawn_function = _create_player
	spawned.connect(_on_players_changed.unbind(1))
	despawned.connect(_on_players_changed.unbind(1))
	# Clients load the world before connecting, so "am I the host?" is asked
	# per event (Network.is_host), never cached here.
	Network.player_joined.connect(_on_player_joined)
	Network.player_left.connect(_on_player_left)
	if Network.is_host():
		for peer_id in Network.get_player_ids():
			_on_player_joined(peer_id, Network.get_player_name(peer_id))


func get_player(peer_id: int) -> Player:
	return get_node(spawn_path).get_node_or_null(str(peer_id)) as Player


func _on_player_joined(peer_id: int, player_name: String) -> void:
	if not Network.is_host():
		return
	if get_player(peer_id) != null:
		push_warning("Player %d already spawned; ignoring duplicate." % peer_id)
		return
	spawn({"id": peer_id, "name": player_name, "spawn_index": _next_spawn_index})
	_next_spawn_index += 1
	_on_players_changed()


# Freeing the node on the host makes the spawner despawn it on every client.
func _on_player_left(peer_id: int) -> void:
	if not Network.is_host():
		return
	var player := get_player(peer_id)
	if player != null:
		player.queue_free()
		_on_players_changed.call_deferred()


# Runs on every machine. Data comes from the host only (spawner authority).
func _create_player(data: Variant) -> Node:
	var info := data as Dictionary
	var peer_id: int = info.get("id", 0)
	var player := PLAYER_SCENE.instantiate() as Player
	player.name = str(peer_id)
	player.player_name = str(info.get("name", "Player"))
	player.set_owner_peer(peer_id)
	player.transform = world.get_spawn_transform(int(info.get("spawn_index", 0)))
	return player


func _on_players_changed() -> void:
	var names: Array[String] = []
	for child in get_node(spawn_path).get_children():
		if not child.is_queued_for_deletion():
			names.append(String(child.name))
	print("[Players %d] %d in world: %s" % [multiplayer.get_unique_id(), names.size(), ", ".join(names)])
