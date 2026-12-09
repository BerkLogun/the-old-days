extends Node
## Test harness for tests/run_sync_test.sh (not part of the game).
## Runs the real game (Main, with its usual --host/--join flags) and:
##   --probe-walk         walks, turns, looks up, sprints and jumps on a script
##   --probe-players=N    starts once N players are in the world
## Every probe watches the other players and prints a summary per player:
## how far they moved, the fastest single frame and how many frames were
## implausibly fast (spikes: visible jumps), how often they froze while moving
## (stall ratio; high = choppy), which animation states were shown,
## their yaw, head pitch and final position.

const MAIN_SCENE := "res://game/core/main.tscn"
## Players walk this way from their spawn points (towards the street, about
## 17 m). Keep that route clear of scenery: a player stuck on a wall reads
## as a choppy stall on the other screens.
const WALK_YAW := 1.0
const WALK_PITCH := 0.5
## A frame moving faster than this (m/s; sprint is 6) counts as a visible jump.
const SPIKE_SPEED := 8.0

var _main: Main
var _options := {}
var _started := false
var _stats := {}  # peer name -> Dictionary
## Clients: round-trip time to the server (ms, ENet's smoothed value) sampled
## every 0.5 s from the script's start, and the snapshot count at the start.
var _rtt_samples: Array[float] = []
var _snapshots_at_start := 0
var _started_ms := 0


func _ready() -> void:
	Engine.max_fps = 120
	for arg in OS.get_cmdline_user_args():
		var parts := arg.trim_prefix("--").split("=", true, 1)
		_options[parts[0]] = parts[1] if parts.size() > 1 else ""
	_main = (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	# At /root/Main, like in the real game: RPCs and synchronizers address
	# nodes by path, so a probe must match an exported build (the dedicated
	# server) too. (The root is busy adding this probe: add it next frame.)
	get_tree().root.add_child.call_deferred(_main)


func _process(delta: float) -> void:
	if not _main.is_inside_tree():
		return
	var players := _players()
	if players == null:
		return
	# Our own player can be replicated after the others; wait for it too.
	if not _started and players.get_child_count() >= int(_options.get("probe-players", "2")) \
			and _local_player() != null:
		_started = true
		_run_script()
	if _started:
		for player in players.get_children():
			if player is Player and not player.is_local():
				_observe(player, delta)


func _players() -> Node:
	var world := _main.get_world()
	return world.get_node("Players") if world != null else null


func _observe(player: Player, _delta: float) -> void:
	var s: Dictionary = _stats.get_or_add(String(player.name), {
		"last": player.get_visual_position(), "start": player.get_visual_position(),
		"moving_frames": 0, "stalled_frames": 0, "max_step": 0.0, "states": {},
		"last_move_time": 0.0, "first_move_time": -1.0, "pending_stalls": 0, "max_speed": 0.0, "last_time": 0.0, "spikes": 0,
		"last_render": 0.0,
	})
	var psync := player.get_node("PlayerSync") as PlayerSync
	# The moment the drawing shows (sender clock): how far it moved this frame
	# tells a clock jump from a jump in the data.
	var render: float = player.remote_sample_time - float(psync.get("_clock_offset")) - psync.get_delay()
	var render_step: float = render - s.last_render
	s.last_render = render
	var drawn := player.get_visual_position()
	var step := Vector2(drawn.x - s.last.x, drawn.z - s.last.z).length()
	var now := Time.get_ticks_usec() / 1_000_000.0
	# Time between the moments the player actually sampled its position.
	var real_delta: float = player.remote_sample_time - s.last_time
	s.last_time = player.remote_sample_time
	if step > 0.0005:
		if s.first_move_time < 0.0:
			s.first_move_time = now
		s.moving_frames += 1 + s.pending_stalls
		s.stalled_frames += s.pending_stalls  # a freeze in the middle of a movement
		s.pending_stalls = 0
		s.max_step = maxf(s.max_step, step)
		if real_delta > 0.004:
			s.max_speed = maxf(s.max_speed, step / real_delta)
			if step / real_delta > SPIKE_SPEED:
				s.spikes += 1
				var snaps: Array = psync.get("_snapshots")
				var around := ""
				for i in mini(3, snaps.size()):
					around += " %.3f@%s" % [snaps[i].time - render, _fmt(snaps[i].position)]
				print("[Probe spike] peer=%s t=%.3f step=%.3f dt=%.4f render_step=%.4f delay=%.3f offset-target=%.4f snaps=%d next:%s" % [
						player.name, now, step, real_delta, render_step, psync.get_delay(),
						float(psync.get("_clock_offset")) - float(psync.get("_target_clock_offset")), snaps.size(), around])
		s.last_move_time = now
	elif s.first_move_time >= 0.0:
		s.pending_stalls += 1  # only counted if the player moves again afterwards
	s.last = drawn
	s.states[PlayerAnimator.State.keys()[player.get_animation_state()]] = true


func _run_script() -> void:
	var started := Time.get_ticks_msec()
	_started_ms = started
	_snapshots_at_start = _main.get_world().get_movement().snapshots_received
	if not multiplayer.is_server():
		_sample_rtt()
	var me := _local_player()
	if _options.has("probe-walk"):
		await get_tree().create_timer(1.0).timeout
		me.set_look(WALK_YAW, WALK_PITCH)
		Input.action_press(&"move_forward")
		await get_tree().create_timer(1.5).timeout
		Input.action_press(&"sprint")
		await get_tree().create_timer(1.5).timeout
		Input.action_release(&"sprint")
		Input.action_press(&"jump")
		await get_tree().physics_frame
		await get_tree().physics_frame
		Input.action_release(&"jump")
		await get_tree().create_timer(0.8).timeout
		Input.action_release(&"move_forward")
	# Everyone reports at the same moment (and only then quits), so no probe
	# disappears while another is still watching it.
	var report_at_ms := started + 12000
	await get_tree().create_timer((report_at_ms - Time.get_ticks_msec()) / 1000.0).timeout
	me = _local_player()
	print("[Probe self] id=%s final=%s yaw=%.3f" % [me.name, _fmt(me.global_position), me.rotation.y])
	var stats := me.prediction_stats
	print("[Probe prediction] corrections=%d max_error=%.3f replayed=%d" % [stats.corrections,
			stats.max_error, stats.replayed])
	var movement := _main.get_world().get_movement()
	print("[Probe net] real_s=%.2f server_time=%.2f snapshots_sent=%d snapshots_received=%d physics_hz=%d" % [
			Time.get_ticks_msec() / 1000.0, movement.server_time, movement.snapshots_sent,
			movement.snapshots_received, Engine.physics_ticks_per_second])
	print("[Probe inputs] sent=%d received=%d refused=%d" % [movement.batches_sent, movement.batches_received,
			movement.batches_refused])
	if not multiplayer.is_server() and not _rtt_samples.is_empty():
		var sorted := _rtt_samples.duplicate()
		sorted.sort()
		var server := (multiplayer.multiplayer_peer as ENetMultiplayerPeer).get_peer(1)
		var seconds := (Time.get_ticks_msec() - _started_ms) / 1000.0
		var snapshots := movement.snapshots_received - _snapshots_at_start
		var expected := seconds * MovementReplicator.snapshot_hz
		print("[Probe link] rtt_ms=%.0f/%.0f/%.0f rtt_var_ms=%.0f enet_loss=%.3f snapshots=%d expected=%.0f snapshot_loss=%.3f" % [
				sorted[0], sorted[sorted.size() / 2], sorted[-1],
				server.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME_VARIANCE),
				server.get_statistic(ENetPacketPeer.PEER_PACKET_LOSS) / float(ENetPacketPeer.PACKET_LOSS_SCALE),
				snapshots, expected, maxf(0.0, 1.0 - snapshots / expected)])
	if multiplayer.is_server():
		for player in _players().get_children():
			var queue: ServerInputQueue = player.get("_inputs")
			if player is Player and not player.is_local():
				print("[Probe queue] peer=%s processed=%d received=%d starved_ticks=%d target=%d overflowed=%d refused=%d waiting=%d" % [
						player.name, queue.last_processed, queue.last_received, queue.starved_ticks, queue.target,
						queue.overflowed, queue.refused, queue.size()])
	for peer in _stats:
		var s: Dictionary = _stats[peer]
		var player := _players().get_node_or_null(peer) as Player
		if player == null:
			print("[Probe saw] peer=%s left before the report" % peer)
			continue
		var animator := player.get_node("VisualRoot") as PlayerAnimator
		var ratio := float(s.stalled_frames) / maxf(1.0, float(s.moving_frames))
		print("[Probe saw] peer=%s moved=%.2f max_step=%.3f max_speed=%.2f spikes=%d stall=%.3f states=%s yaw=%.3f head_pitch=%.3f delay=%.3f final=%s" % [
			peer, s.start.distance_to(player.global_position), s.max_step, s.max_speed, s.spikes, ratio,
			",".join(PackedStringArray(s.states.keys())), player.rotation.y, animator.look_pitch,
			(player.get_node("PlayerSync") as PlayerSync).get_delay(), _fmt(player.global_position)])
	await get_tree().create_timer(2.0).timeout
	_main.quit()


func _sample_rtt() -> void:
	while is_inside_tree() and multiplayer.multiplayer_peer is ENetMultiplayerPeer:
		var server := (multiplayer.multiplayer_peer as ENetMultiplayerPeer).get_peer(1)
		if server == null:
			return
		_rtt_samples.append(server.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME))
		await get_tree().create_timer(0.5).timeout


func _local_player() -> Player:
	for player in _players().get_children():
		if player is Player and player.is_local():
			return player
	return null


static func _fmt(v: Vector3) -> String:
	return "%.3f,%.3f,%.3f" % [v.x, v.y, v.z]
