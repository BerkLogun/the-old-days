extends Node
## Test harness for tests/run_social_test.sh (not part of the game).
## Runs the real game (Main, with its usual --host/--join flags) and:
##   --probe-players=N      starts the script once N players are in the world
##   --probe-smoke          smokes a cigarette, drinks and drops a beer, picks it up again
##   --probe-drink          opens a beer and takes one sip, keeps holding it
##   --probe-smoke-loop     lights a cigarette and keeps taking drags every 3 s
##   --probe-wander         walks in a big circle the whole time
##   --probe-spoof=NAME     tries to use and drop NAME's items (must be refused)
##   --probe-look=YAW,PITCH turns to look that way (radians) when it starts
##   --probe-walk=SECONDS   walks straight ahead for SECONDS when it starts, then stops
##   --probe-persist        after the walk: drops its cigarette, opens a beer and
##                          takes a sip, keeps holding it (tests/run_persistence_test.sh)
##   --probe-refill         drinks and smokes some (REFILL_SCRIPT), then at
##                          REFILL_AT asks the host to put it at the shop
##                          (Buildings/Bakkal) and gets a fresh beer and cigarette
##   --probe-refill-watch=NAME  logs NAME's items turning fresh again, and its
##                          own items at that moment ("[Social refill-watch]")
##   --probe-report=SECONDS prints what this machine saw, SECONDS after start
## Every probe logs each item event it sees ("[Social event]"), what it saw
## other players' items look like ("[Social seen]"), and in the report every
## player's item state, where each player stands and looks, and the dropped
## items ("[Social state]", "[Social pose]", "[Social drop]").
## The host (listen or dedicated) puts whoever asks at the shop (a server-side
## teleport: movement stays server-authoritative, the client is corrected).

const MAIN_SCENE := "res://game/core/main.tscn"
const PICK_UP := "PICK_UP"

## Steps are [seconds after start, action, item id (for EQUIP)]; the action
## PICK_UP picks the item with that id up off the ground.
const SMOKE_SCRIPT := [
	[1.0, ItemHolder.Action.EQUIP, &"cigarette"],
	[2.0, ItemHolder.Action.USE],  # light
	[4.5, ItemHolder.Action.USE],  # drag
	[7.5, ItemHolder.Action.USE],  # drag
	[10.5, ItemHolder.Action.DROP],  # flick the butt
	[11.5, ItemHolder.Action.EQUIP, &"beer"],
	[12.5, ItemHolder.Action.USE],  # open
	[14.0, ItemHolder.Action.USE],  # sip
	[16.5, ItemHolder.Action.DROP],
	[18.0, PICK_UP, &"beer"],
]
const SMOKE_LOOP_SCRIPT := [
	[1.0, ItemHolder.Action.EQUIP, &"cigarette"],
	[2.0, ItemHolder.Action.USE],  # light
	[5.0, ItemHolder.Action.USE], [8.0, ItemHolder.Action.USE], [11.0, ItemHolder.Action.USE],
	[14.0, ItemHolder.Action.USE], [17.0, ItemHolder.Action.USE], [20.0, ItemHolder.Action.USE],
	[23.0, ItemHolder.Action.USE], [26.0, ItemHolder.Action.USE], [29.0, ItemHolder.Action.USE],
]
## Turn rate while wandering (rad/s): a circle of about 6 m radius at walking speed.
const WANDER_TURN := 0.6
const PERSIST_SCRIPT := [
	[3.0, ItemHolder.Action.EQUIP, &"cigarette"],
	[4.0, ItemHolder.Action.DROP],
	[5.0, ItemHolder.Action.EQUIP, &"beer"],
	[6.0, ItemHolder.Action.USE],  # open
	[7.5, ItemHolder.Action.USE],  # sip
]
const DRINK_SCRIPT := [
	[1.0, ItemHolder.Action.EQUIP, &"beer"],
	[2.0, ItemHolder.Action.USE],  # open
	[3.5, ItemHolder.Action.USE],  # sip
]
## Some of the beer (left in the pockets) and some of the cigarette (still lit,
## in the hand), to be refilled at the shop.
const REFILL_SCRIPT := [
	[1.0, ItemHolder.Action.EQUIP, &"beer"],
	[2.0, ItemHolder.Action.USE],  # open
	[3.5, ItemHolder.Action.USE],  # sip
	[6.0, ItemHolder.Action.EQUIP, &"cigarette"],
	[7.0, ItemHolder.Action.USE],  # light
	[9.5, ItemHolder.Action.USE],  # drag
]
## When the refiller goes to the shop: after the other scripts are done
## (SMOKE_SCRIPT ends at 18 s), so the watcher's own items have settled.
const REFILL_AT := 20.0
const SHOP := "Buildings/Bakkal"
## Where the host puts the refiller: this far in front of the products (metres).
const SHOP_STAND_OFF := 0.9
const REFILLED := [&"beer", &"cigarette"]

var _main: Main
var _options := {}
var _started := false
var _watched := {}  # Player -> true
var _seen := {}  # player id -> {flag: true}
var _moved := {}  # player id -> [last position, metres seen moving]
var _start_ms := 0
var _shopping := false  # the refiller stopped wandering to go to the shop
var _refill_events := 0  # REFILL events seen, for anyone
var _own_refills := {}  # item id -> REFILL events for our own player
var _watch_used := {}  # refill watch: item id -> true once the refiller used it
var _watch_fresh := {}  # refill watch: item id -> true once seen fresh again


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		var parts := arg.trim_prefix("--").split("=", true, 1)
		_options[parts[0]] = parts[1] if parts.size() > 1 else ""
	_main = (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	# At /root/Main, like in the real game: RPCs and synchronizers address
	# nodes by path, so a probe must match an exported build (the dedicated
	# server) too. (The root is busy adding this probe: add it next frame.)
	get_tree().root.add_child.call_deferred(_main)
	if _options.has("probe-report"):
		get_tree().create_timer(float(_options["probe-report"])).timeout.connect(_report)


func _process(delta: float) -> void:
	if not _main.is_inside_tree():
		return
	var world := _main.get_world()
	if world == null or Network.state == NetworkSession.State.CONNECTING:
		return
	var players := world.get_node("Players")
	for player in players.get_children():
		if player is Player and not _watched.has(player):
			_watch(player)
		if player is Player and not player.is_local():
			_look_at(player)
	# Our own player can be replicated after the others; wait for it too.
	if not _started and players.get_child_count() >= int(_options.get("probe-players", "1")) \
			and players.has_node(str(multiplayer.get_unique_id())):
		_started = true
		_start_ms = Time.get_ticks_msec()
		_run_script()
	if _started and _options.has("probe-walk"):
		var walking := Time.get_ticks_msec() - _start_ms < float(_options["probe-walk"]) * 1000.0
		if walking:
			Input.action_press("move_forward")
		elif Input.is_action_pressed("move_forward"):
			Input.action_release("move_forward")
	if _started and _options.has("probe-wander") and not _shopping:
		var me := players.get_node_or_null(str(multiplayer.get_unique_id())) as Player
		if me != null:
			Input.action_press("move_forward")
			var look := me.get_look()
			me.set_look(look.x + WANDER_TURN * delta, look.y)


func _watch(player: Player) -> void:
	_watched[player] = true
	var id := int(String(player.name))
	player.get_items().event_played.connect(func(item_id: StringName, event: StringName) -> void:
		if event == ItemDefinition.REFILL:
			_refill_events += 1
			if id == multiplayer.get_unique_id():
				_own_refills[item_id] = int(_own_refills.get(item_id, 0)) + 1
		print("[Social event] player=%d event=%s" % [id, String(event).to_upper()]))


## What another player's items look like on this screen right now.
func _look_at(player: Player) -> void:
	var id := int(String(player.name))
	var seen: Dictionary = _seen.get_or_add(id, {})
	var moved: Array = _moved.get_or_add(id, [player.global_position, 0.0])
	var step: float = (player.global_position - moved[0]).length()
	if step < 1.0:  # bigger steps are the snap to the first position received, not walking
		moved[1] += step
	moved[0] = player.global_position
	var presenter := player.get_node_or_null("ThirdPersonItems") as ThirdPersonItems
	if presenter == null:
		return
	var animator := player.get_node("VisualRoot") as PlayerAnimator
	for model in animator.right_hand.get_children() + animator.left_hand.get_children():
		if not (model as Node3D).visible:
			continue
		if model is CigaretteModel:
			_mark(seen, id, "cigarette")
			if (model.get_node("Body/Ember") as Node3D).visible:
				_mark(seen, id, "lit_cigarette")
		elif model is BeerCanModel:
			_mark(seen, id, "can")
			if (model.get_node("Opening") as Node3D).visible:
				_mark(seen, id, "open_can")
		elif model is LighterModel and (model.get_node("Flame") as Node3D).visible:
			_mark(seen, id, "lighter_flame")
	if animator.upper_body == PlayerAnimator.UpperBody.TO_MOUTH:
		_mark(seen, id, "hand_to_mouth")
	if animator.upper_body == PlayerAnimator.UpperBody.LIGHTING:
		_mark(seen, id, "lighting_pose")
	var mouth := animator.mouth
	for node in _main.get_world().get_children():
		if node is ExhaleSmoke and (node as Node3D).global_position.distance_to(mouth.global_position) < 0.5:
			_mark(seen, id, "exhale")


func _mark(seen: Dictionary, id: int, flag: String) -> void:
	if not seen.has(flag):
		seen[flag] = true
		print("[Social seen] player=%d %s" % [id, flag])


func _run_script() -> void:
	print("[Social] started as %d" % multiplayer.get_unique_id())
	if _options.has("probe-look"):
		var angles := (_options["probe-look"] as String).split(",")
		_local_player().set_look(float(angles[0]), float(angles[1]))
	if _options.has("probe-persist"):
		_play(PERSIST_SCRIPT)
	if _options.has("probe-smoke"):
		_play(SMOKE_SCRIPT)
	if _options.has("probe-drink"):
		_play(DRINK_SCRIPT)
	if _options.has("probe-smoke-loop"):
		_play(SMOKE_LOOP_SCRIPT)
	if _options.has("probe-refill"):
		_play(REFILL_SCRIPT)
		_refill()
	if _options.has("probe-refill-watch"):
		_watch_refills(_options["probe-refill-watch"])
	if _options.has("probe-spoof"):
		await get_tree().create_timer(5.0).timeout
		var victim := _player_named(_options["probe-spoof"])
		if victim != null:
			print("[Social] spoofing player %s" % victim.name)
			# Bypass request() and send the raw RPC, like a modified client would.
			victim.get_items()._request.rpc_id(1, ItemHolder.Action.USE, &"")
			victim.get_items()._request.rpc_id(1, ItemHolder.Action.DROP, &"")


func _play(steps: Array) -> void:
	var items := _local_player().get_items()
	var elapsed := 0.0
	for step in steps:
		await get_tree().create_timer(step[0] - elapsed).timeout
		elapsed = step[0]
		if not is_instance_valid(items):
			return  # the session ended (server closed, connection lost)
		var item_id: StringName = step[2] if step.size() > 2 else &""
		if step[1] is String and step[1] == PICK_UP:
			_pick_up(item_id)
			continue
		print("[Social] request %s %s" % [ItemHolder.Action.keys()[step[1]], item_id])
		items.request(step[1], item_id)


## Picks up the nearest dropped [param item_id] through the interaction service.
func _pick_up(item_id: StringName) -> void:
	var world := _main.get_world()
	var me := _local_player()
	var nearest: DroppedItem
	for drop in world.get_node("DroppedItems").get_children():
		var item := drop as DroppedItem
		if item.item_id == item_id and (nearest == null or item.position.distance_to(me.position)
				< nearest.position.distance_to(me.position)):
			nearest = item
	if nearest == null:
		print("[Social] pick up %s: none on the ground" % item_id)
		return
	var reason := world.get_interactions().request(me, nearest.get_node("Interactable") as Interactable)
	print("[Social] pick up %s: %s" % [item_id, reason if not reason.is_empty() else "asked"])


## The refiller: at REFILL_AT stops wandering, asks the host to be put at the
## shop, waits until both products are within reach on its own screen, then
## asks for a fresh beer and a fresh cigarette through the interaction service
## (one at a time, each once the previous one has arrived).
func _refill() -> void:
	await get_tree().create_timer(REFILL_AT).timeout
	var me := _local_player()
	if me == null:
		return
	_shopping = true
	Input.action_release("move_forward")
	var items := me.get_items()
	print("[Social] refill: going to the shop with beer%s cigarette%s" % [_describe(items.state_of(&"beer")),
			_describe(items.state_of(&"cigarette"))])
	await get_tree().create_timer(0.5).timeout  # stand still first
	_go_to_shop.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER)
	var interactions := _main.get_world().get_interactions()
	var reach := InteractionService.REACH + InteractionService.TARGET_SIZE
	for item_id: StringName in REFILLED:
		var interactable := _refill_point(item_id).get_node("Interactable") as Interactable
		var in_reach := func() -> bool:
			return is_instance_valid(me) and interactions.check(me, interactable, reach).is_empty()
		if not await _wait_for(in_reach, 5.0):
			print("[Social] refill %s: %s" % [item_id, interactions.check(me, interactable, reach)
					if is_instance_valid(me) else "left the game"])
			return
		var reason := interactions.request(me, interactable)
		print("[Social] refill %s: %s" % [item_id, reason if not reason.is_empty() else "asked"])
		var initial := ItemCatalog.find(item_id).initial_state()
		await _wait_for(func() -> bool:
			return not is_instance_valid(me) or (items.state_of(item_id) == initial
					and _own_refills.has(item_id)), 5.0)
		if not is_instance_valid(me):
			return
		var state := items.state_of(item_id)
		var amount := "%d sips" % state.get("sips_left", -1) if item_id == &"beer" \
				else "%d drags" % state.get("drags_left", -1)
		print("[Social] refill %s: %s %s, own REFILL events: %d" % [item_id, amount, _describe(state),
				_own_refills.get(item_id, 0)])
		await get_tree().create_timer(0.5).timeout  # a short pause between the two, like a player


## Host: puts the player who asked in front of the shop's products, facing
## them (a teleport by the server, which owns movement; the client takes the
## corrected position from its next snapshot). Positions are read from the
## world, so moving the stand doesn't break this.
@rpc("any_peer", "call_remote", "reliable")
func _go_to_shop() -> void:
	if not multiplayer.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	var player := _main.get_world().get_node_or_null("Players/%d" % sender) as Player
	if player == null:
		return
	var shop := _main.get_world().get_node(SHOP) as Node3D
	var middle := Vector3.ZERO
	for item_id: StringName in REFILLED:
		middle += _refill_point(item_id).global_position / REFILLED.size()
	var front := shop.global_basis.z
	front.y = 0.0
	front = front.normalized()
	var at := middle + front * SHOP_STAND_OFF
	at.y = shop.global_position.y + 0.05
	player.teleport(Transform3D(Basis.looking_at(-front), at))
	print("[Social] took player %d to the shop at %.2f,%.2f,%.2f" % [sender, at.x, at.y, at.z])


## The shop's product that refills [param item_id].
func _refill_point(item_id: StringName) -> RefillPoint:
	for node in _main.get_world().get_node(SHOP).find_children("*", "", true, false):
		if node is RefillPoint and (node as RefillPoint).item.id == item_id:
			return node
	return null


## Logs [param refiller_name]'s beer and cigarette turning fresh again after
## being used, with this machine's own items at that moment.
func _watch_refills(refiller_name: String) -> void:
	var refiller := _player_named(refiller_name)
	if refiller == null:
		print("[Social refill-watch] no player named %s" % refiller_name)
		return
	var items := refiller.get_items()
	items.state_changed.connect(func() -> void:
		for item_id: StringName in REFILLED:
			var state := items.state_of(item_id)
			if state != ItemCatalog.find(item_id).initial_state():
				_watch_used[item_id] = true
			elif _watch_used.has(item_id) and not _watch_fresh.has(item_id):
				_watch_fresh[item_id] = true
				print("[Social refill-watch] %s's %s is fresh: %s; own items: %s" % [refiller_name, item_id,
						_describe(state), _items_text(_local_player())]))


## Waits until [param condition] is true (checked every frame), at most
## [param timeout] seconds. Returns whether it became true.
func _wait_for(condition: Callable, timeout: float) -> bool:
	var until := Time.get_ticks_msec() + int(timeout * 1000.0)
	while not condition.call():
		if Time.get_ticks_msec() > until:
			return false
		await get_tree().process_frame
	return true


func _local_player() -> Player:
	return _main.get_world().get_node("Players/%d" % multiplayer.get_unique_id()) as Player


func _player_named(player_name: String) -> Player:
	for player in _main.get_world().get_node("Players").get_children():
		if (player as Player).player_name == player_name:
			return player
	return null


func _report() -> void:
	var world := _main.get_world()
	if world == null:
		print("[Social report] no world")
		return
	print("[Social self] id=%d" % multiplayer.get_unique_id())
	for player in world.get_node("Players").get_children():
		print("[Social state] player=%s name=%s %s" % [player.name, (player as Player).player_name,
				_items_text(player)])
		var at := (player as Player).global_position
		var look := (player as Player).get_look()
		print("[Social pose] player=%s name=%s at=%.2f,%.2f,%.2f yaw=%.3f pitch=%.3f" % [player.name,
				(player as Player).player_name, at.x, at.y, at.z, look.x, look.y])
	if _options.has("probe-refill-watch"):
		print("[Social refill-watch] own items now: %s" % _items_text(_local_player()))
		print("[Social refill-watch] REFILL events seen: %d" % _refill_events)
	for id in _moved:
		print("[Social moved] player=%d metres=%.1f" % [id, _moved[id][1]])
	if Network.is_host():
		var host := (multiplayer.multiplayer_peer as ENetMultiplayerPeer).host
		var seconds := Time.get_ticks_msec() / 1000.0  # the host peer exists from startup
		print("[Social net] seconds=%.1f sent_bytes_per_sec=%d received_bytes_per_sec=%d" % [seconds,
				host.pop_statistic(ENetConnection.HOST_TOTAL_SENT_DATA) / seconds,
				host.pop_statistic(ENetConnection.HOST_TOTAL_RECEIVED_DATA) / seconds])
	for drop in world.get_node("DroppedItems").get_children():
		var item := drop as DroppedItem
		# "fell": this machine played the falling animation (it saw the drop happen).
		print("[Social drop] %s kind=%s at=%.2f,%.2f,%.2f fell=%s" % [item.name, _drop_kind(item),
				item.position.x, item.position.y, item.position.z, item.fell()])


## "equipped=ID carried=ID(state) ID(state)..." for [param player]'s items.
func _items_text(player: Player) -> String:
	var items := player.get_items()
	var carried := PackedStringArray()
	for item_id in items.get_item_ids():
		carried.append(String(item_id) + _describe(items.state_of(item_id)))
	var equipped := items.get_equipped_id()
	return "equipped=%s carried=%s" % [equipped if equipped != &"" else &"none", " ".join(carried)]


## "(key=value,...)" with sorted keys, or "" for an item without state.
func _describe(state: Dictionary) -> String:
	if state.is_empty():
		return ""
	var keys := state.keys()
	keys.sort()
	var parts := PackedStringArray()
	for key in keys:
		parts.append("%s=%s" % [key, state[key]])
	return "(%s)" % ",".join(parts)


## What a dropped item looks like, named the way the test script expects.
func _drop_kind(item: DroppedItem) -> String:
	var state := item.item_state
	match item.item_id:
		&"cigarette":
			return "BUTT" if state.get("lit", false) else "CIGARETTE"
		&"beer":
			if not state.get("open", false):
				return "CLOSED_CAN"
			return "OPEN_CAN" if state.get("sips_left", 0) > 0 else "EMPTY_CAN"
	return String(item.item_id).to_upper()
