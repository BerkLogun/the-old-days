extends Node
## Test harness for tests/run_social_test.sh (not part of the game).
## Runs the real game (Main, with its usual --host/--join flags) and:
##   --probe-players=N      starts the script once N players are in the world
##   --probe-smoke          smokes a cigarette, then drinks and drops a beer
##   --probe-drink          opens a beer and takes one sip, keeps holding it
##   --probe-smoke-loop     lights a cigarette and keeps taking drags every 3 s
##   --probe-wander         walks in a big circle the whole time
##   --probe-spoof=NAME     tries to use and drop NAME's items (must be refused)
##   --probe-report=SECONDS prints what this machine saw, SECONDS after start
## Every probe logs each item event it sees ("[Social event]"), what it saw
## other players' items look like ("[Social seen]"), and in the report every
## player's item state and the dropped items ("[Social state]", "[Social drop]").

const MAIN_SCENE := "res://scenes/main/main.tscn"

const SMOKE_SCRIPT := [
	[1.0, PlayerItems.Action.TOGGLE_CIGARETTE],
	[2.0, PlayerItems.Action.USE],  # light
	[4.5, PlayerItems.Action.USE],  # drag
	[7.5, PlayerItems.Action.USE],  # drag
	[10.5, PlayerItems.Action.DROP],  # flick the butt
	[11.5, PlayerItems.Action.TOGGLE_BEER],
	[12.5, PlayerItems.Action.USE],  # open
	[14.0, PlayerItems.Action.USE],  # sip
	[16.5, PlayerItems.Action.DROP],
]
const SMOKE_LOOP_SCRIPT := [
	[1.0, PlayerItems.Action.TOGGLE_CIGARETTE],
	[2.0, PlayerItems.Action.USE],  # light
	[5.0, PlayerItems.Action.USE], [8.0, PlayerItems.Action.USE], [11.0, PlayerItems.Action.USE],
	[14.0, PlayerItems.Action.USE], [17.0, PlayerItems.Action.USE], [20.0, PlayerItems.Action.USE],
	[23.0, PlayerItems.Action.USE], [26.0, PlayerItems.Action.USE], [29.0, PlayerItems.Action.USE],
]
## Turn rate while wandering (rad/s): a circle of about 6 m radius at walking speed.
const WANDER_TURN := 0.6
const DRINK_SCRIPT := [
	[1.0, PlayerItems.Action.TOGGLE_BEER],
	[2.0, PlayerItems.Action.USE],  # open
	[3.5, PlayerItems.Action.USE],  # sip
]

var _main: Main
var _options := {}
var _started := false
var _watched := {}  # Player -> true
var _seen := {}  # player id -> {flag: true}
var _moved := {}  # player id -> [last position, metres seen moving]
var _start_ms := 0


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		var parts := arg.trim_prefix("--").split("=", true, 1)
		_options[parts[0]] = parts[1] if parts.size() > 1 else ""
	_main = (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(_main)
	if _options.has("probe-report"):
		get_tree().create_timer(float(_options["probe-report"])).timeout.connect(_report)


func _process(delta: float) -> void:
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
	if _started and _options.has("probe-wander"):
		var me := players.get_node_or_null(str(multiplayer.get_unique_id())) as Player
		if me != null:
			Input.action_press("move_forward")
			me.set("_yaw", wrapf(float(me.get("_yaw")) + WANDER_TURN * delta, -PI, PI))


func _watch(player: Player) -> void:
	_watched[player] = true
	var id := int(String(player.name))
	player.get_items().event_played.connect(func(event: PlayerItems.Event) -> void:
		print("[Social event] player=%d event=%s" % [id, PlayerItems.Event.keys()[event]]))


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
	var right_hand := player.get_node("VisualRoot/RightArm/Elbow/Hand")
	var left_hand := player.get_node("VisualRoot/LeftArm/Elbow/Hand")
	for model in right_hand.get_children() + left_hand.get_children():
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
	var animator := player.get_node("VisualRoot") as PlayerAnimator
	if animator.upper_body == PlayerAnimator.UpperBody.TO_MOUTH:
		_mark(seen, id, "hand_to_mouth")
	if animator.upper_body == PlayerAnimator.UpperBody.LIGHTING:
		_mark(seen, id, "lighting_pose")
	var mouth := player.get_node("VisualRoot/Head/Mouth") as Node3D
	for node in _main.get_world().get_children():
		if node is ExhaleSmoke and (node as Node3D).global_position.distance_to(mouth.global_position) < 0.5:
			_mark(seen, id, "exhale")


func _mark(seen: Dictionary, id: int, flag: String) -> void:
	if not seen.has(flag):
		seen[flag] = true
		print("[Social seen] player=%d %s" % [id, flag])


func _run_script() -> void:
	print("[Social] started as %d" % multiplayer.get_unique_id())
	if _options.has("probe-smoke"):
		_play(SMOKE_SCRIPT)
	if _options.has("probe-drink"):
		_play(DRINK_SCRIPT)
	if _options.has("probe-smoke-loop"):
		_play(SMOKE_LOOP_SCRIPT)
	if _options.has("probe-spoof"):
		await get_tree().create_timer(5.0).timeout
		var victim := _player_named(_options["probe-spoof"])
		if victim != null:
			print("[Social] spoofing player %s" % victim.name)
			# Bypass request() and send the raw RPC, like a modified client would.
			victim.get_items()._request.rpc_id(1, PlayerItems.Action.USE)
			victim.get_items()._request.rpc_id(1, PlayerItems.Action.DROP)


func _play(steps: Array) -> void:
	var items := _local_player().get_items()
	var elapsed := 0.0
	for step in steps:
		await get_tree().create_timer(step[0] - elapsed).timeout
		elapsed = step[0]
		print("[Social] request %s" % PlayerItems.Action.keys()[step[1]])
		items.request(step[1])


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
		var items := (player as Player).get_items()
		print("[Social state] player=%s name=%s equipped=%s cigarette=%s lighter=%s beer=%s lit=%s drags=%d open=%s sips=%d" % [
			player.name, (player as Player).player_name, PlayerItems.Item.keys()[items.equipped],
			items.has_cigarette, items.has_lighter, items.has_beer, items.cigarette_lit,
			items.drags_left, items.beer_open, items.sips_left])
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
		print("[Social drop] %s kind=%s at=%.2f,%.2f,%.2f fell=%s" % [item.name, DroppedItem.Kind.keys()[item.kind],
				item.position.x, item.position.y, item.position.z, item._fall != Vector3.ZERO])
