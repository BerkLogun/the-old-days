class_name DroppedItemSpawner
extends MultiplayerSpawner
## Creates dropped items on the host and replicates them to every player,
## including players who join later. Keeps at most [constant MAX_ITEMS] on
## the ground; the oldest disappears first.

const MAX_ITEMS := 48
## Farthest from the origin (metres, on each axis) a restored item may lie.
const MAX_DISTANCE := 320.0

var _next_id := 0


func _ready() -> void:
	spawn_function = _create_item


## Host only. Drops [param item_id] (in [param state]) from [param from] onto
## [param to] on the ground.
func drop(item_id: StringName, state: Dictionary, from: Vector3, to: Vector3, yaw: float) -> void:
	var container := get_node(spawn_path)
	var existing := container.get_children().filter(func(n: Node) -> bool: return not n.is_queued_for_deletion())
	if existing.size() >= MAX_ITEMS:
		existing[0].queue_free()
	spawn({"id": _next_id, "item": item_id, "state": state, "from": from, "to": to, "yaw": yaw})
	_next_id += 1


## For a save: every item lying on the ground, oldest first (the order they
## were dropped in, which is the order of the nodes).
func get_state() -> Array:
	var records := []
	for item in _live_items():
		records.append(item.get_state())
	return records


## Host only: puts saved items on the ground, already landed. The records may
## be hand-edited or stale: those with an unknown id, or a position that is not
## three finite numbers within [constant MAX_DISTANCE] of the origin (the
## position encoding only reaches about 327 m), are skipped, and the state is
## rebuilt from the definition (see [method ItemHolder.state_from]). When there
## is no room for all of them the newest are kept.
func apply_state(records: Array) -> void:
	assert(multiplayer.is_server(), "Only the host changes the world.")
	var valid: Array[Dictionary] = []
	for record: Variant in records:
		if not record is Dictionary:
			continue
		var id: Variant = record.get("id")
		var at: Variant = _position_of(record.get("position"))
		if not (id is String or id is StringName) or at == null:
			continue
		var item := ItemCatalog.find(StringName(id))
		if item == null:
			continue
		var yaw: Variant = record.get("yaw")
		var turn := float(yaw) if (yaw is int or yaw is float) and is_finite(yaw) else 0.0
		valid.append({"item": item, "state": ItemHolder.state_from(item, record.get("state")),
				"at": at, "yaw": turn})
	var room := maxi(MAX_ITEMS - _live_items().size(), 0)
	for v in valid.slice(maxi(valid.size() - room, 0)):
		spawn({"id": _next_id, "item": v.item.id, "state": v.state, "from": v.at, "to": v.at, "yaw": v.yaw})
		_next_id += 1


## [param raw] as a Vector3 if it is three finite numbers in range, else null.
static func _position_of(raw: Variant) -> Variant:
	if not raw is Array or (raw as Array).size() != 3:
		return null
	var parts: Array[float] = []
	for part: Variant in raw:
		if not (part is int or part is float) or not is_finite(part) or absf(part) > MAX_DISTANCE:
			return null
		parts.append(float(part))
	return Vector3(parts[0], parts[1], parts[2])


func _live_items() -> Array[DroppedItem]:
	var items: Array[DroppedItem] = []
	for node in get_node(spawn_path).get_children():
		if node is DroppedItem and not node.is_queued_for_deletion():
			items.append(node)
	return items


# Runs on every machine with the host's data.
func _create_item(data: Variant) -> Node:
	var info := data as Dictionary
	var definition := ItemCatalog.find(info.get("item", &""))
	if definition == null:
		push_error("Dropped item with unknown id %s." % info.get("item"))
		return null
	var item := DroppedItem.new()
	item.name = "Drop%d" % int(info.get("id", 0))
	# Spawns that arrive while still joining are items that were already lying
	# there: show them landed, don't replay the fall.
	var animate := Network.state != NetworkSession.State.CONNECTING
	item.setup(definition, info.get("state", {}), info.get("from", Vector3.ZERO),
			info.get("to", Vector3.ZERO), float(info.get("yaw", 0.0)), animate)
	return item
