class_name HeldItemPresenter
extends Node3D
## A player's hands: shows the items they carry and plays item animations.
## Generic: everything item-specific is in the item's ItemModel.
##
## Driven entirely by ItemHolder: [signal ItemHolder.state_changed] says what
## should be visible (works for players who joined late), and
## [signal ItemHolder.event_played] starts one-shot animations: the holder's
## own events (equip, put away, drop) are simple gestures here; the item's
## events (light, sip) are played by its model (ItemModel.play).
##
## Subclasses decide how hands and arms move: FirstPersonItems (your own
## view) and ThirdPersonItems (everyone else's).

var items: ItemHolder
## While an item plays an event (ItemModel.play): true if it follows on the
## same event that was still playing (another sip with the can still at the
## lips), so the model need not raise the hand again.
var continuing := false

var _models: Dictionary[StringName, ItemModel] = {}
var _sequence: Tween
## The model playing the current event, and a tool it brought into the other
## hand (the lighter), with the markers that should meet while it's in use.
var _event_model: ItemModel
var _event := &""
var _tool: ItemModel
var _tool_marker := &""
var _target_marker := &""


## Connects to [param holder] and shows what it carries.
func setup(holder: ItemHolder) -> void:
	items = holder
	items.state_changed.connect(_refresh)
	items.event_played.connect(_on_event)
	_refresh()


## The model for [param item_id], created (hidden) on first use.
func get_model(item_id: StringName) -> ItemModel:
	if not _models.has(item_id):
		var model := ItemCatalog.find(item_id).create_model()
		model.visible = false
		_attach_model(model)
		_models[item_id] = model
	return _models[item_id]


# --- For item models (ItemModel.play) -----------------------------------------

## Moves the hands: [param right] is &"away", &"hold" or &"mouth";
## [param left] is &"away", &"assist" (helping the right hand) or &"tool"
## (the tool from show_tool, brought to the held item).
func pose(right: StringName, left := &"away") -> void:
	_set_pose(right, left)


## Calls [param callable] [param seconds] after the current event started.
func at(seconds: float, callable: Callable) -> void:
	_sequence.tween_callback(callable).set_delay(seconds)


## Shows [param tool] in the other hand for the rest of the event; while the
## left hand poses as &"tool", its [param tool_marker] is brought to the held
## item's [param target_marker].
func show_tool(tool: ItemModel, tool_marker: StringName, target_marker: StringName) -> void:
	_tool = tool
	_tool_marker = tool_marker
	_target_marker = target_marker
	tool.visible = true


## Adds [param scene] to the world at the mouth (e.g. breathed-out smoke) and
## returns it (null if there is no world). A node with a [code]follow[/code]
## property is given the mouth, to keep following it.
func spawn_at_mouth(scene: PackedScene) -> Node3D:
	var world := get_tree().get_first_node_in_group(World.GROUP) as Node3D
	if world == null:
		return null
	var node := scene.instantiate() as Node3D
	if "follow" in node:
		node.set(&"follow", _mouth())
	world.add_child(node)
	node.global_transform = _mouth().global_transform
	return node


# --- Subclass hooks -----------------------------------------------------------

## Parent a new model to the right hand (or the left, see ItemModel.in_left_hand).
func _attach_model(_model: ItemModel) -> void:
	pass


## Move the hands (see [method pose]).
func _set_pose(_right: StringName, _left: StringName) -> void:
	pass


## Where breathed-out smoke comes from (faces the way it is blown).
func _mouth() -> Node3D:
	return self


# --- Shared logic -------------------------------------------------------------

## The model in the hand: the one playing an event, else the equipped one.
func _held_model() -> ItemModel:
	if _event_model != null and _is_sequence_running():
		return _event_model
	var equipped := items.get_equipped_id()
	return get_model(equipped) if not equipped.is_empty() else null


func _refresh() -> void:
	if items == null:
		return
	var equipped := items.get_equipped_id()
	for item_id in items.get_item_ids():
		get_model(item_id)
	for item_id in _models:
		var model := _models[item_id]
		model.visible = item_id == equipped or model == _tool
		if items.has_item(item_id):
			model.show_state(items.state_of(item_id))
	if not _is_sequence_running():
		_set_pose(&"away" if equipped.is_empty() else &"hold", &"away")


func _on_event(item_id: StringName, event: StringName) -> void:
	if event == ItemDefinition.REFILL:
		return # Nothing to animate: state_changed already shows the fresh item.
	continuing = _is_sequence_running() and _event_model == get_model(item_id) and _event == event
	_end_event()
	var item := ItemCatalog.find(item_id)
	_event_model = get_model(item_id)
	_event = event
	_sequence = create_tween().set_parallel()
	match event:
		ItemDefinition.EQUIP:
			_set_pose(&"hold", &"away")
		ItemDefinition.PUT_AWAY, ItemDefinition.DROP:
			_set_pose(&"away", &"away")
		_:
			_event_model.play(event, self)
	at(item.duration_of(event), _finish)


func _finish() -> void:
	_end_event()
	_refresh()


## Stops the current event, if any, and clears what it showed.
func _end_event() -> void:
	if _sequence != null:
		_sequence.kill()
		_sequence = null
	if _event_model != null:
		_event_model.end_event()
		_event_model = null
	_event = &""
	if _tool != null:
		_tool.end_event()
		_tool.visible = false
		_tool = null


func _is_sequence_running() -> bool:
	return _sequence != null and _sequence.is_running()
