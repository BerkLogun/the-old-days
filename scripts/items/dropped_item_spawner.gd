class_name DroppedItemSpawner
extends MultiplayerSpawner
## Creates dropped items on the host and replicates them to every player,
## including players who join later. Keeps at most [constant MAX_ITEMS] on
## the ground; the oldest disappears first.

const MAX_ITEMS := 48

var _next_id := 0


func _ready() -> void:
	spawn_function = _create_item


## Host only. Drops [param kind] from [param from] onto the ground below it.
func drop(kind: DroppedItem.Kind, from: Vector3, to: Vector3, yaw: float) -> void:
	var container := get_node(spawn_path)
	var existing := container.get_children().filter(func(n: Node) -> bool: return not n.is_queued_for_deletion())
	if existing.size() >= MAX_ITEMS:
		existing[0].queue_free()
	spawn({"id": _next_id, "kind": kind, "from": from, "to": to, "yaw": yaw})
	_next_id += 1


# Runs on every machine with the host's data.
func _create_item(data: Variant) -> Node:
	var info := data as Dictionary
	var item := DroppedItem.new()
	item.name = "Drop%d" % int(info.get("id", 0))
	# Spawns that arrive while still joining are items that were already lying
	# there: show them landed, don't replay the fall.
	var animate := Network.state != NetworkSession.State.CONNECTING
	item.setup(int(info.get("kind", 0)) as DroppedItem.Kind, info.get("from", Vector3.ZERO),
			info.get("to", Vector3.ZERO), float(info.get("yaw", 0.0)), animate)
	return item
