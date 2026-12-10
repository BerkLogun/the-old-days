extends Node
## Test harness for tests/run_voice_e2e_test.sh (not part of the game).
## Runs the real game (Main at /root/Main, with its usual --host / --join /
## --server / --name / --port flags) and drives its REAL voice pipeline:
## Main's VoiceClient (VoiceCapture -> Opus -> VoiceService -> server ->
## VoiceService -> VoiceSpeaker -> AudioStreamPlayer3D) with a
## VoiceTestSource in place of the microphone (headless runs have none).
## Nothing here sends or receives voice itself; it only presses the
## push-to-talk action, changes Settings, and watches.
##
## Times are seconds after --e2e-t0 (a Unix time shared by every process of
## a run; all processes run on one machine, so their clocks agree):
##   --e2e-t0=UNIX            the shared start (required)
##   --e2e-level=X            the test microphone's loudness at start (0..1)
##   --e2e-mode=ptt|open      voice mode at start (default ptt)
##   --e2e-steps=T:action[:arg...]|...   at T seconds:
##        ptt:1|0             presses / releases the push_to_talk action
##                            (with the local PlayerInput enabled)
##        level:X             test microphone loudness
##        mode:ptt|open       Settings.voice_mode
##        micmute:1|0         VoiceClient.set_mic_muted
##        peermute:NAME:1|0   VoiceClient.set_peer_muted(NAME's peer id)
##        voice:1|0           Settings.voice_enabled
##        move:NAME:X:Z       (server) teleports NAME's player to (X, 0.1, Z)
##        chat                a chat message
##        mem:LABEL           object / memory counters
##        report              final counters
##        quit                quits like closing the window (Main.quit)
##   --e2e-place=NAME:X:Z|... (server) teleports each named player once it
##                            is there (late joiners too)
##   --e2e-churn=S:E:ON:OFF:PHASE:LEVEL   open mic spurts: LEVEL for ON s,
##                            then 0 for OFF s, from S to E (soak)
##   --e2e-tick=S             seconds between status lines (default 0.5)
##   --e2e-quiet              no line per packet (soak)
##
## Log lines (t = seconds after t0; s = speaker peer id; q = sequence):
##   [E2E self] id= name= dedicated= t=
##   [E2E config] min= max= t=                  the server's distances
##   [E2E step] t= action=                       each step as it runs
##   [E2E tx] q= e= b= tm= t=                    a packet our capture sent;
##                                               tm = when its newest sample
##                                               was "spoken" (test source)
##   [E2E rx] s= q= e= t=                        a packet that arrived here
##   [E2E dec] s= q= ql= t=                      a frame in which s's
##                                               speaker decoded packets: q
##                                               the newest, ql the samples
##                                               queued after it
##   [E2E speaking] s= on= t= / [E2E ind] s= on= t=   speaking_changed and
##                                               the name-plate icon
##   [E2E tick] {json}                           every --e2e-tick seconds
##   [E2E spk] {json}                            per speaker, every tick
##   [E2E mem] {json}                            mem steps
##   [E2E chat-sent] t= text / [E2E chat-got] name: text
##   [E2E stats] {json} / [E2E end] t= reason=

const MAIN_SCENE := "res://game/core/main.tscn"
const GROUND_Y := 0.1
## Godot's CMP_EPSILON (AudioStreamPlayer3D's attenuation formula).
const CMP_EPSILON := 0.00001


## The VoiceTestSource, plus when the newest sample it handed out was
## "spoken" (for the mouth-to-ear estimate).
class TimedSource extends VoiceTestSource:
	var last_sample_unix := 0.0

	func take_frames(count: int) -> PackedVector2Array:
		var available := get_frames_available()
		var frames := super.take_frames(count)
		last_sample_unix = Time.get_unix_time_from_system() - float(available - frames.size()) / mix_rate
		return frames


var _main: Main
var _options := {}
var _name := ""
var _t0 := 0.0
var _quiet := false
var _tick := 0.5
var _next_tick := 0.0
var _steps: Array = []
var _place := {}
var _placed := {}
var _churn: Array = []
var _level := 0.0
var _world: World
var _voice: VoiceService
var _client: VoiceClient
var _chat: ChatService
var _source := TimedSource.new()
var _started := false
var _ended := false
var _quitting := false
var _chat_count := 0
## Per speaker peer id: packets_played seen last frame.
var _played_seen := {}
## Per remote peer id: indicator shown last frame.
var _indicator_seen := {}
var _bus_peak_db := -200.0
var _net_last_ms := 0
var _rx_bytes := 0
var _rx_packets := 0
var _own_speaker_seen := false


func _ready() -> void:
	# After everything else each frame: what the game did this frame is seen
	# this frame (decode times, indicator changes).
	process_priority = 1000
	for arg in OS.get_cmdline_user_args():
		var parts := arg.trim_prefix("--").split("=", true, 1)
		_options[parts[0]] = parts[1] if parts.size() > 1 else ""
	_name = NetworkSession.sanitize_player_name(_options.get("name", "Player"))
	_t0 = float(_options.get("e2e-t0", "0"))
	if _t0 <= 0.0:
		_t0 = Time.get_unix_time_from_system()
	_quiet = _options.has("e2e-quiet")
	_tick = float(_options.get("e2e-tick", "0.5"))
	_level = float(_options.get("e2e-level", "0"))
	_source.level = _level
	# The settings file on this machine is the player's: start from defaults.
	Settings.reset()
	Settings.voice_mode = Settings.VoiceMode.OPEN_MIC if _options.get("e2e-mode", "ptt") == "open" \
			else Settings.VoiceMode.PUSH_TO_TALK
	for item in _list("e2e-steps"):
		var p := item.split(":")
		_steps.append([float(p[0]), p.slice(1)])
	_steps.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	for item in _list("e2e-place"):
		var p := item.split(":")
		_place[p[0]] = Vector3(float(p[1]), GROUND_Y, float(p[2]))
	if _options.has("e2e-churn"):
		for v in (_options["e2e-churn"] as String).split(":"):
			_churn.append(float(v))
	_main = (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	# At /root/Main, like in the real game: RPCs address nodes by path.
	get_tree().root.add_child.call_deferred(_main)
	Network.session_ended.connect(func(reason: String) -> void: _end("session ended: %s" % reason))


func _now() -> float:
	return Time.get_unix_time_from_system() - _t0


func _list(option: String) -> PackedStringArray:
	return (_options.get(option, "") as String).split("|", false)


func _process(_delta: float) -> void:
	if not _main.is_inside_tree() or _quitting:
		return
	var now := _now()
	while not _steps.is_empty() and now >= _steps[0][0]:
		var step: Array = _steps.pop_front()
		_run_step(step[1])
		if _quitting:
			return
	var world := _main.get_world()
	if world == null or _ended:
		return
	if world != _world:
		_attach(world)
	if _main.get_voice_client() != _client:
		_attach_client(_main.get_voice_client())
	if not _started:
		_try_start()
		return
	_churn_level(now)
	if Network.is_host():
		_place_players()
	_watch_speakers(now)
	_bus_peak_db = maxf(_bus_peak_db, AudioServer.get_bus_peak_volume_left_db(
			AudioServer.get_bus_index(AudioBuses.VOICE), 0))
	if now >= _next_tick:
		_next_tick = now + _tick
		_log_tick(now)


func _attach(world: World) -> void:
	_world = world
	_voice = world.get_voice()
	_chat = world.get_chat()
	_voice.config_changed.connect(func() -> void:
		print("[E2E config] min=%.2f max=%.2f t=%.3f" % [_voice.get_min_distance(), _voice.get_max_distance(), _now()]))
	_voice.voice_received.connect(_on_voice_received)
	_chat.message_added.connect(func(message: ChatMessage) -> void:
		if message.kind == ChatMessage.Kind.PLAYER:
			print("[E2E chat-got] %s: %s" % [message.sender_name, message.text]))


## Main's VoiceClient (clients and the listen host): the test microphone
## goes in through the client's own hook, and we listen to what it sends.
func _attach_client(client: VoiceClient) -> void:
	_client = client
	if client == null:
		return
	client.set_input_source(_source)
	client.get_capture().packet_ready.connect(_on_packet_sent)
	client.speaking_changed.connect(func(peer_id: int, speaking: bool) -> void:
		print("[E2E speaking] s=%d on=%d t=%.3f" % [peer_id, 1 if speaking else 0, _now()]))


func _try_start() -> void:
	if not Network.is_in_session() or _voice == null:
		return
	var dedicated := Network.is_dedicated_server()
	if not dedicated and (_own_player() == null or _client == null):
		return
	_started = true
	print("[E2E self] id=%d name=%s dedicated=%d available=%d t=%.3f" % [multiplayer.get_unique_id(), _name,
			1 if dedicated else 0, 1 if _client != null and _client.is_available() else 0, _now()])
	print("[E2E config] min=%.2f max=%.2f t=%.3f" % [_voice.get_min_distance(), _voice.get_max_distance(), _now()])
	_net_last_ms = Time.get_ticks_msec()
	var host := _enet_host()
	if host != null:
		for stat in [ENetConnection.HOST_TOTAL_SENT_DATA, ENetConnection.HOST_TOTAL_RECEIVED_DATA]:
			host.pop_statistic(stat)


func _own_player() -> Player:
	if _world == null:
		return null
	return _world.get_node_or_null("Players/%d" % multiplayer.get_unique_id()) as Player


func _players() -> Array[Player]:
	var list: Array[Player] = []
	if _world == null:
		return list
	for node in _world.get_node("Players").get_children():
		if node is Player and not node.is_queued_for_deletion():
			list.append(node)
	return list


func _peer_of(player_name: String) -> int:
	for peer_id in Network.get_player_ids():
		if Network.get_player_name(peer_id) == player_name:
			return peer_id
	return 0


# --- Steps ---------------------------------------------------------------------------

func _run_step(step: PackedStringArray) -> void:
	var action := step[0]
	print("[E2E step] t=%.3f action=%s" % [_now(), ":".join(step)])
	match action:
		"ptt":
			var player := _own_player()
			if player != null and player.get_input() != null:
				player.get_input().enabled = true
			if step[1] == "1":
				Input.action_press(Settings.PUSH_TO_TALK_ACTION)
			else:
				Input.action_release(Settings.PUSH_TO_TALK_ACTION)
		"level":
			_level = float(step[1])
			_source.level = _level
		"mode":
			Settings.voice_mode = Settings.VoiceMode.OPEN_MIC if step[1] == "open" else Settings.VoiceMode.PUSH_TO_TALK
		"micmute":
			if _client != null:
				_client.set_mic_muted(step[1] == "1")
		"peermute":
			var peer_id := _peer_of(step[1])
			if _client != null and peer_id != 0:
				_client.set_peer_muted(peer_id, step[2] == "1")
		"voice":
			Settings.voice_enabled = step[1] == "1"
		"move":
			_teleport(step[1], Vector3(float(step[2]), GROUND_Y, float(step[3])))
		"chat":
			_chat_count += 1
			var text := "%s says %d" % [_name, _chat_count]
			if _in_session() and _chat.submit(text):
				print("[E2E chat-sent] t=%.3f %s" % [_now(), text])
		"mem":
			_log_mem(step[1] if step.size() > 1 else "")
		"report":
			_report()
		"quit":
			_report()
			if _client != null and _client.is_transmitting():
				print("[E2E cut] mid-talk t=%.3f" % _now())
			_end("quit")
			_quitting = true
			Input.action_release(Settings.PUSH_TO_TALK_ACTION)
			_main.quit()


## Server: places the named players (once each) as soon as they are there.
func _place_players() -> void:
	for player_name: String in _place:
		if _placed.has(player_name):
			continue
		var peer_id := _peer_of(player_name)
		var player := _world.get_node_or_null("Players/%d" % peer_id) as Player if peer_id != 0 else null
		if player == null or not player.is_node_ready():
			continue
		_placed[player_name] = true
		_teleport(player_name, _place[player_name])


func _teleport(player_name: String, at: Vector3) -> void:
	var peer_id := _peer_of(player_name)
	var player := _world.get_node_or_null("Players/%d" % peer_id) as Player if peer_id != 0 else null
	if player == null:
		print("[E2E place] %s not found t=%.3f" % [player_name, _now()])
		return
	player.teleport(Transform3D(Basis(), at))
	print("[E2E place] %s id=%d x=%.2f z=%.2f t=%.3f" % [player_name, peer_id, at.x, at.z, _now()])


func _churn_level(now: float) -> void:
	if _churn.size() < 6 or now < _churn[0]:
		return
	var level := 0.0
	if now < _churn[1]:
		var period: float = _churn[2] + _churn[3]
		var phase := fmod(now - _churn[0] + _churn[4], period)
		level = _churn[5] if phase < _churn[2] else 0.0
	_source.level = level


# --- Watching ----------------------------------------------------------------------

func _on_packet_sent(packet: PackedByteArray) -> void:
	if _quiet:
		return
	print("[E2E tx] q=%d e=%d b=%d tm=%.4f t=%.4f" % [VoicePacket.sequence(packet), 1 if VoicePacket.is_end(packet) else 0,
			packet.size(), _source.last_sample_unix - _t0, _now()])


func _on_voice_received(speaker_id: int, packet: PackedByteArray) -> void:
	_rx_packets += 1
	_rx_bytes += packet.size()
	if _quiet:
		return
	var at := VoicePacket.SPEAKER_BYTES
	print("[E2E rx] s=%d q=%d e=%d t=%.4f" % [speaker_id, VoicePacket.sequence(packet, at),
			1 if VoicePacket.is_end(packet, at) else 0, _now()])


## Every frame: decode progress of each speaker, the name-plate icons.
func _watch_speakers(now: float) -> void:
	if _client == null:
		return
	var own_id := multiplayer.get_unique_id()
	if _client.get_speaker(own_id) != null:
		_own_speaker_seen = true
	for player in _players():
		var peer_id := player.get_multiplayer_authority()
		if peer_id == own_id:
			continue
		var shown := player.is_voice_indicator_shown()
		if shown != _indicator_seen.get(peer_id, false):
			_indicator_seen[peer_id] = shown
			print("[E2E ind] s=%d on=%d t=%.4f" % [peer_id, 1 if shown else 0, now])
		var speaker := _client.get_speaker(peer_id)
		if speaker == null:
			continue
		var played: int = speaker.packets_played
		if played != _played_seen.get(peer_id, 0):
			_played_seen[peer_id] = played
			if not _quiet and speaker._started and speaker._playback != null:
				print("[E2E dec] s=%d q=%d ql=%d t=%.4f" % [peer_id, (speaker._next_seq - 1 + VoicePacket.SEQUENCE_MODULO)
						% VoicePacket.SEQUENCE_MODULO, speaker._playback.queue_length_frames(), now])


## What AudioStreamPlayer3D applies for a listener [param distance] metres
## away (Godot 4's _get_attenuation_db and the max_distance fade in
## _update_panning), as a linear gain; 0 beyond max_distance.
static func effective_gain(speaker: AudioStreamPlayer3D, distance: float) -> float:
	if speaker.max_distance > 0.0 and distance > speaker.max_distance:
		return 0.0
	var ratio := distance / speaker.unit_size
	var db := 0.0
	match speaker.attenuation_model:
		AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE:
			db = linear_to_db(1.0 / (ratio + CMP_EPSILON))
		AudioStreamPlayer3D.ATTENUATION_INVERSE_SQUARE_DISTANCE:
			db = linear_to_db(1.0 / (ratio * ratio + CMP_EPSILON))
		AudioStreamPlayer3D.ATTENUATION_LOGARITHMIC:
			db = -20.0 * log(ratio + CMP_EPSILON)
	db = minf(db + speaker.volume_db, speaker.max_db)
	var gain := db_to_linear(db)
	if speaker.max_distance > 0.0:
		gain *= maxf(0.0, 1.0 - distance / speaker.max_distance)
	return gain


func _listener_position() -> Vector3:
	var camera := _world.get_viewport().get_camera_3d() if _world != null else null
	return camera.global_position if camera != null else Vector3.ZERO


func _log_tick(now: float) -> void:
	var tick := {"t": snappedf(now, 0.001), "players": Network.get_player_ids().size()}
	var me := _own_player()
	if me != null:
		var p := me.global_position
		tick["pos"] = [snappedf(p.x, 0.01), snappedf(p.y, 0.01), snappedf(p.z, 0.01)]
	if Network.is_host():
		var positions := {}
		for player in _players():
			var p := player.global_position
			positions[str(player.get_multiplayer_authority())] = [snappedf(p.x, 0.01), snappedf(p.z, 0.01)]
		tick["server_pos"] = positions
	tick["snaps"] = _world.get_movement().snapshots_received
	var seconds := maxf((Time.get_ticks_msec() - _net_last_ms) / 1000.0, 0.001)
	_net_last_ms = Time.get_ticks_msec()
	var host := _enet_host()
	if host != null:
		tick["up_Bps"] = int(host.pop_statistic(ENetConnection.HOST_TOTAL_SENT_DATA) / seconds)
		tick["down_Bps"] = int(host.pop_statistic(ENetConnection.HOST_TOTAL_RECEIVED_DATA) / seconds)
	tick["voice_rx_Bps"] = int(_rx_bytes / seconds)
	tick["voice_rx_pps"] = snappedf(_rx_packets / seconds, 0.1)
	_rx_bytes = 0
	_rx_packets = 0
	var stats := _voice.get_stats()
	var forwarded := {}
	for peer_id: int in stats.forwarded_to:
		forwarded[str(peer_id)] = stats.forwarded_to[peer_id]
	tick["svc"] = {"received": stats.received, "forwarded": stats.forwarded, "forwarded_to": forwarded,
			"sent": stats.sent, "bytes_sent": stats.bytes_sent, "arrived": stats.arrived,
			"delivered": stats.delivered, "refused": stats.refused, "receiving": _voice.is_receiving()}
	if _client != null:
		var capture := _client.get_capture()
		tick["cap"] = {"packets": capture.packets_sent, "bytes": capture.bytes_sent, "end": capture.end_packets_sent,
				"tx": capture.is_transmitting(), "active": capture.active, "level": snappedf(capture.level, 0.001),
				"stale": capture.stale_frames_dropped, "enc_fail": capture.encode_failures,
				"encode_usec": capture.encode_usec, "condition_usec": capture.condition_usec,
				"frames_encoded": capture.frames_encoded}
		tick["client"] = {"available": _client.is_available(), "reason": _client.get_unavailable_reason(),
				"mic_muted": _client.is_mic_muted(), "mode": Settings.voice_mode, "enabled": Settings.voice_enabled,
				"own_speaker": _own_speaker_seen, "refused": _client.packets_refused}
		tick["bus_peak_db"] = snappedf(_bus_peak_db, 0.01)
		_bus_peak_db = -200.0
		_log_speakers(now)
	tick["perf"] = _perf()
	print("[E2E tick] %s" % JSON.stringify(tick))


func _log_speakers(now: float) -> void:
	var listener := _listener_position()
	for player in _players():
		var peer_id := player.get_multiplayer_authority()
		if peer_id == multiplayer.get_unique_id():
			continue
		var speaker := _client.get_speaker(peer_id)
		var line := {"t": snappedf(now, 0.001), "s": peer_id, "name": player.player_name, "exists": speaker != null}
		if speaker != null:
			var distance := listener.distance_to(speaker.global_position)
			var visual := player.get_visual_position()
			var offset := speaker.global_position - visual
			var underflow := -1
			var queued := -1
			if speaker._playback != null:
				underflow = speaker._playback.get_underflow_frames()
				queued = speaker._playback.queue_length_frames()
			line.merge({"received": speaker.packets_received, "played": speaker.packets_played,
					"dropped": speaker.packets_dropped, "late": speaker.packets_late, "dup": speaker.packets_duplicate,
					"muted_pk": speaker.packets_muted, "malformed": speaker.packets_malformed,
					"fec": speaker.frames_fec, "plc": speaker.frames_plc, "dec_err": speaker.decode_errors,
					"spurts": speaker.spurts, "speaking": speaker.is_speaking(), "muted": speaker.muted,
					"playing": speaker.playing, "underflow": underflow, "queued": queued,
					"queue_ahead": speaker._queue_ahead, "decode_usec": speaker.decode_usec,
					"dist": snappedf(distance, 0.01), "gain": effective_gain(speaker, distance),
					"unit": speaker.unit_size, "maxd": speaker.max_distance, "model": speaker.attenuation_model,
					"max_db": speaker.max_db, "vol_db": speaker.volume_db, "bus": String(speaker.bus),
					"off_h": snappedf(Vector2(offset.x, offset.z).length(), 0.001), "off_y": snappedf(offset.y, 0.001),
					"vis": [snappedf(visual.x, 0.01), snappedf(visual.z, 0.01)],
					"spk_pos": [snappedf(speaker.global_position.x, 0.01), snappedf(speaker.global_position.z, 0.01)],
					"under_player": player.is_ancestor_of(speaker),
					"indicator": player.is_voice_indicator_shown()})
		print("[E2E spk] %s" % JSON.stringify(line))


func _perf() -> Dictionary:
	return {"objects": int(Performance.get_monitor(Performance.OBJECT_COUNT)),
			"nodes": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
			"resources": int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)),
			"orphans": int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)),
			"static_mem": int(Performance.get_monitor(Performance.MEMORY_STATIC)),
			"fps": Engine.get_frames_per_second()}


func _log_mem(label: String) -> void:
	var mem := _perf()
	mem["label"] = label
	mem["t"] = snappedf(_now(), 0.001)
	if _client != null:
		var speakers := 0
		var playing := 0
		var spurts := 0
		var pending := 0
		for player in _players():
			var speaker := _client.get_speaker(player.get_multiplayer_authority())
			if speaker != null:
				speakers += 1
				spurts += speaker.spurts
				pending += speaker._pending.size()
				if speaker.playing:
					playing += 1
		mem.merge({"speakers": speakers, "playing": playing, "spurts": spurts, "pending": pending,
				"voice_nodes": _count_voice_nodes()})
	print("[E2E mem] %s" % JSON.stringify(mem))


## VoiceSpeaker nodes anywhere in the world (a leak would pile them up).
func _count_voice_nodes() -> int:
	return _world.find_children("*", "VoiceSpeaker", true, false).size() if _world != null else 0


func _enet_host() -> ENetConnection:
	var peer := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	return peer.host if peer != null else null


func _report() -> void:
	if not is_instance_valid(_voice):
		return
	var stats := _voice.get_stats()
	var forwarded := {}
	for peer_id: int in stats.forwarded_to:
		forwarded[str(peer_id)] = stats.forwarded_to[peer_id]
	stats.forwarded_to = forwarded
	if _client != null:
		stats["capture"] = _client.get_capture().get_stats()
	var names := {}
	for peer_id in Network.get_player_ids():
		names[str(peer_id)] = Network.get_player_name(peer_id)
	stats["names"] = names
	stats["t"] = snappedf(_now(), 0.001)
	print("[E2E stats] %s" % JSON.stringify(stats))


func _in_session() -> bool:
	return Network.is_in_session() and not _ended and is_instance_valid(_voice) and is_instance_valid(_chat)


func _end(reason: String) -> void:
	if _ended:
		return
	if reason != "quit":
		_report()
		if _client != null and _client.is_transmitting():
			print("[E2E cut] mid-talk t=%.3f" % _now())
	_ended = true
	print("[E2E end] t=%.3f reason=%s" % [_now(), reason])
