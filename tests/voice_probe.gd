extends Node
## Test harness for tests/run_voice_test.sh (not part of the game).
## Runs the real game (Main at /root/Main, with its usual --host / --join /
## --server / --name / --port flags) and talks through World/Voice
## (VoiceService) the way VoiceClient does, without a microphone: speech is
## read from a WAV file (or made up) and Opus-encoded with TwoVoIP when the
## extension is there (random bytes of Opus size otherwise; a dedicated
## server never needs either).
##
## Times are seconds after --voice-t0 (a Unix time shared by every process
## of a run), so steps line up across processes:
##   --voice-t0=UNIX          the shared start (required)
##   --voice-players=N        waits for N players in the roster first
##   --voice-talk=S:D|...     talk spurts: from S for D seconds, a packet
##                            every 20 ms, the last one with FLAG_END
##   --voice-off              voice chat off (set_receiving(false)) before
##                            joining; also Settings.voice_enabled = false
##   --voice-hear=M           (listen host) hearing distance M metres
##   --voice-chat=T|...       a chat message at each T
##   --voice-forge=T          at T: authority-only voice RPCs to the server
##                            (must be refused by the engine), malformed
##                            packets (refused and counted), and a packet
##                            whose data starts with another player's id
##   --voice-flood=T          at T: 200 valid packets in one frame
##   --voice-report=T         prints the service's counters
##   --voice-quit=T           quits (like closing the window), even mid-talk
##   --voice-audio=FILE.wav   16-bit mono speech to encode (else a made-up
##                            voice)
##   --voice-quiet            no line per packet (for measurements)
##   --voice-still            doesn't turn (for measurements)
## Every probe turns on the spot all the time (movement traffic that changes
## nobody's distance) and logs what it sees of the others.
##
## Log lines (t = seconds after t0):
##   [Voice self] id= name= receiving= t=       when the script starts
##   [Voice config] min= max= t=                the server's distances
##   [Voice pos] t= x= y= z=                    own position, every second
##   [Voice sent] q= e= b= t=                   each packet sent
##   [Voice got] s= q= e= b= t=                 each packet received
##   [Voice move] t= snaps= yaws=id:yaw,...     every second
##   [Voice chat-sent] t= text / [Voice chat-got] name: text
##   [Voice stats] {json} / [Voice names] {json} / [Voice end] t= reason=

const MAIN_SCENE := "res://game/core/main.tscn"
## Packets of a flood, and of the forged packet with someone else's id,
## are numbered from here, apart from the spurts.
const FLOOD_SEQUENCE := 50000
const FORGED_SEQUENCE := 60000
const FLOOD_PACKETS := 200
const SPIN_RATE := 1.0
## Most frames caught up after a hitch; the rest is skipped, as the real
## capture drops stale microphone input.
const MAX_CATCH_UP := 5

var _main: Main
var _options := {}
var _name := ""
var _t0 := 0.0
var _voice: VoiceService
var _chat: ChatService
var _started := false
## The session is over for this probe (left, or the server closed).
var _ended := false
var _quitting := false
var _steps: Array = []
var _quiet := false
## Talk spurts [start, end] (seconds after t0), in order.
var _spurts: Array = []
var _talking := false
var _next_frame_at := 0.0
var _sequence := 0
var _audio := PackedFloat32Array()
var _audio_at := 0
var _encoder: Object
var _rng := RandomNumberGenerator.new()
var _chat_count := 0
var _next_tick := 1.0


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		var parts := arg.trim_prefix("--").split("=", true, 1)
		_options[parts[0]] = parts[1] if parts.size() > 1 else ""
	_name = NetworkSession.sanitize_player_name(_options.get("name", "Player"))
	_t0 = float(_options.get("voice-t0", "0"))
	if _t0 <= 0.0:
		_t0 = Time.get_unix_time_from_system()
	_quiet = _options.has("voice-quiet")
	_rng.seed = hash(_name)
	if _options.has("voice-off"):
		Settings.voice_enabled = false
	_main = (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	# At /root/Main, like in the real game: RPCs address nodes by path, so a
	# probe must match the server's tree (and the exported server's).
	get_tree().root.add_child.call_deferred(_main)
	Network.session_ended.connect(func(reason: String) -> void: _end("session ended: %s" % reason))
	for item in _list("voice-talk"):
		var p := item.split(":")
		_spurts.append([float(p[0]), float(p[0]) + float(p[1])])
	for item in _list("voice-chat"):
		_steps.append([float(item), "chat"])
	for option in ["voice-forge", "voice-flood", "voice-report", "voice-quit"]:
		if _options.has(option):
			_steps.append([float(_options[option]), option])
	_steps.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])


func _now() -> float:
	return Time.get_unix_time_from_system() - _t0


func _process(delta: float) -> void:
	if not _main.is_inside_tree() or _quitting:
		return
	var now := _now()
	# Steps run even after the session ended (the quit must still come).
	while not _steps.is_empty() and now >= _steps[0][0]:
		var step: Array = _steps.pop_front()
		_run_step(step[1])
		if _quitting:
			return
	var world := _main.get_world()
	if world == null or _ended:
		return
	if world.get_voice() != _voice:
		_attach(world)
	if not _started:
		_try_start(world)
		return
	_talk(now)
	var me := _own_player(world)
	if me != null and not _options.has("voice-still"):
		var look := me.get_look()
		me.set_look(look.x + SPIN_RATE * delta, look.y)
	if now >= _next_tick:
		_next_tick = floorf(now) + 1.0
		_log_tick(world, now)


func _attach(world: World) -> void:
	_voice = world.get_voice()
	_chat = world.get_chat()
	if _voice == null:
		return
	if _options.has("voice-off"):
		_voice.set_receiving(false)  # before the session: sent when it starts
	_voice.config_changed.connect(func() -> void:
		print("[Voice config] min=%.2f max=%.2f t=%.3f" % [_voice.get_min_distance(), _voice.get_max_distance(), _now()]))
	_voice.voice_received.connect(_on_voice_received)
	_chat.message_added.connect(func(message: ChatMessage) -> void:
		if message.kind == ChatMessage.Kind.PLAYER:
			print("[Voice chat-got] %s: %s" % [message.sender_name, message.text]))


func _try_start(world: World) -> void:
	if not Network.is_in_session() or _voice == null:
		return
	if Network.get_player_ids().size() < int(_options.get("voice-players", "0")):
		return
	if not Network.is_dedicated_server() and _own_player(world) == null:
		return
	_started = true
	if Network.is_host() and _options.has("voice-hear"):
		_voice.set_hearing_distance(float(_options["voice-hear"]))
	print("[Voice self] id=%d name=%s receiving=%d dedicated=%d t=%.3f" % [multiplayer.get_unique_id(), _name,
			1 if _voice.is_receiving() else 0, 1 if Network.is_dedicated_server() else 0, _now()])
	print("[Voice config] min=%.2f max=%.2f t=%.3f" % [_voice.get_min_distance(), _voice.get_max_distance(), _now()])
	if not Network.is_dedicated_server():
		_setup_audio()


func _own_player(world: World) -> Player:
	return world.get_node_or_null("Players/%d" % multiplayer.get_unique_id()) as Player


func _list(option: String) -> PackedStringArray:
	return (_options.get(option, "") as String).split("|", false)


# --- Talking ----------------------------------------------------------------------

func _setup_audio() -> void:
	var path: String = _options.get("voice-audio", "")
	if not path.is_empty():
		_audio = _read_wav(path)
	if _audio.is_empty():
		_audio = _made_up_voice(10.0)
	_audio_at = _rng.randi_range(0, _audio.size() - 1)
	if ClassDB.class_exists(&"TwoVoipOpusEncoder"):
		_encoder = ClassDB.instantiate(&"TwoVoipOpusEncoder")
		_encoder.call("initialize", VoiceConfig.SAMPLE_RATE, VoiceConfig.CHANNELS, VoiceConfig.FRAME_SIZE)
		_encoder.call("set_bitrate", VoiceConfig.BITRATE)
		_encoder.call("set_complexity", VoiceConfig.COMPLEXITY)
		_encoder.call("set_inband_perc", VoiceConfig.EXPECTED_LOSS_PERCENT)
	print("[Voice probe] audio %.1f s from %s, codec %s" % [_audio.size() / float(VoiceConfig.SAMPLE_RATE),
			path if not path.is_empty() else "made up", "Opus" if _encoder != null else "none (random bytes)"])


## Sends this spurt's packets that are due (real time, 20 ms apart).
func _talk(now: float) -> void:
	while not _spurts.is_empty() and now >= _spurts[0][1] and not _talking:
		_spurts.pop_front()  # missed entirely (joined late)
	if _spurts.is_empty():
		return
	var spurt: Array = _spurts[0]
	if not _talking:
		if now < spurt[0]:
			return
		_talking = true
		_next_frame_at = now
	var frame := VoiceConfig.FRAME_MS / 1000.0
	if now - _next_frame_at > MAX_CATCH_UP * frame:
		_next_frame_at = now - MAX_CATCH_UP * frame
	while _next_frame_at <= now:
		var last: bool = _next_frame_at + frame >= float(spurt[1])
		_send_frame(VoicePacket.FLAG_END if last else 0)
		_next_frame_at += frame
		if last:
			_talking = false
			_spurts.pop_front()
			return


func _send_frame(flags: int) -> void:
	var header := VoicePacket.make_header(_sequence, flags)
	var packet: PackedByteArray
	if _encoder != null:
		var frames := PackedVector2Array()
		frames.resize(VoiceConfig.FRAME_SIZE)
		for i in VoiceConfig.FRAME_SIZE:
			var v := _audio[_audio_at]
			frames[i] = Vector2(v, v)
			_audio_at = (_audio_at + 1) % _audio.size()
		packet = _encoder.call("encode_chunk", frames, header)
	else:
		packet = header
		for i in _rng.randi_range(38, 60):
			packet.append(_rng.randi() & 0xFF)
	_send(packet)


func _send(packet: PackedByteArray) -> void:
	if not _in_session():
		return
	_voice.send_voice(packet)
	if not _quiet:
		print("[Voice sent] q=%d e=%d b=%d t=%.3f" % [VoicePacket.sequence(packet),
				1 if VoicePacket.is_end(packet) else 0, packet.size(), _now()])
	_sequence = (_sequence + 1) % VoicePacket.SEQUENCE_MODULO
	if _sequence == FLOOD_SEQUENCE:
		_sequence = 0  # never reaches the test-only ranges


func _on_voice_received(speaker_id: int, packet: PackedByteArray) -> void:
	if _quiet:
		return
	var at := VoicePacket.SPEAKER_BYTES
	print("[Voice got] s=%d q=%d e=%d b=%d t=%.3f" % [speaker_id, VoicePacket.sequence(packet, at),
			1 if VoicePacket.is_end(packet, at) else 0, packet.size() - at, _now()])


## 16-bit PCM WAV (mono or the first channel) as floats.
func _read_wav(path: String) -> PackedFloat32Array:
	var samples := PackedFloat32Array()
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.size() < 12 or bytes.slice(0, 4).get_string_from_ascii() != "RIFF":
		print("[Voice probe] not a WAV file: %s" % path)
		return samples
	var at := 12
	var channels := 1
	while at + 8 <= bytes.size():
		var id := bytes.slice(at, at + 4).get_string_from_ascii()
		var size := bytes.decode_u32(at + 4)
		if id == "fmt ":
			channels = bytes.decode_u16(at + 10)
		elif id == "data":
			var count := mini(size, bytes.size() - at - 8) / (2 * channels)
			samples.resize(count)
			for i in count:
				samples[i] = bytes.decode_s16(at + 8 + i * 2 * channels) / 32768.0
			return samples
		at += 8 + size + (size & 1)
	return samples


## A voice-like signal: a gliding pitch with harmonics, syllables, breath.
func _made_up_voice(seconds_long: float) -> PackedFloat32Array:
	var samples := PackedFloat32Array()
	samples.resize(int(seconds_long * VoiceConfig.SAMPLE_RATE))
	var phase := 0.0
	for i in samples.size():
		var t := float(i) / VoiceConfig.SAMPLE_RATE
		var pitch := 140.0 + 30.0 * sin(t * 1.3) + 10.0 * sin(t * 7.0)
		phase += TAU * pitch / VoiceConfig.SAMPLE_RATE
		var syllable := maxf(0.0, sin(t * TAU * 3.5)) * (0.6 + 0.4 * sin(t * 0.7))
		var tone := sin(phase) + 0.5 * sin(2.0 * phase) + 0.3 * sin(3.0 * phase) + 0.15 * sin(5.0 * phase)
		samples[i] = 0.25 * syllable * tone + 0.01 * _rng.randf_range(-1.0, 1.0)
	return samples


# --- Steps -------------------------------------------------------------------------

func _run_step(step: String) -> void:
	match step:
		"chat":
			_chat_count += 1
			var text := "%s says %d" % [_name, _chat_count]
			if _in_session() and _chat.submit(text):
				print("[Voice chat-sent] t=%.3f %s" % [_now(), text])
		"voice-forge":
			_forge()
		"voice-flood":
			if not _in_session():
				return
			print("[Voice probe] flooding %d packets t=%.3f" % [FLOOD_PACKETS, _now()])
			var saved := _sequence
			_sequence = FLOOD_SEQUENCE
			for i in FLOOD_PACKETS:
				_send(_padded(VoicePacket.make_header(_sequence), 40))
			_sequence = saved
		"voice-report":
			_report()
		"voice-quit":
			_report()
			_end("quit")
			_quitting = true
			_main.quit()


## What a modified client could send.
func _forge() -> void:
	if not _in_session() or Network.is_host():
		return
	print("[Voice probe] forging t=%.3f" % _now())
	var server := MultiplayerPeer.TARGET_PEER_SERVER
	var other := 0
	for peer_id in Network.get_player_ids():
		if peer_id != multiplayer.get_unique_id() and peer_id != server:
			other = peer_id
	# Authority-only: the engine refuses them on the server ("not allowed").
	_voice._deliver_voice.rpc_id(server, VoicePacket.wrap_for_listener(other, _padded(VoicePacket.make_header(1), 40)))
	_voice._set_config.rpc_id(server, 0.1, 1000.0)
	# Malformed packets: the server refuses and counts each one, without an
	# engine error (8).
	var malformed: Array = [
		PackedByteArray(),  # empty (arrives as no argument at all)
		PackedByteArray([0x10, 0x01]),  # shorter than a header
		VoicePacket.make_header(7),  # no audio, not an END packet
		_padded(PackedByteArray([0x20, 0, 0]), 40),  # version 2
		_padded(PackedByteArray([0x12, 0, 0]), 40),  # unknown flag
		_padded(VoicePacket.make_header(8), VoiceConfig.MAX_PACKET_BYTES * 3),  # too big (below the MTU)
		"not bytes",  # wrong types
		12345,
	]
	for packet: Variant in malformed:
		_voice._submit_voice.rpc_id(server, packet)
	_voice._set_receiving.rpc_id(server, "yes")  # wrong type: ignored
	# Valid, with another player's id where a speaker id would be: it must
	# reach listeners as ours (the server stamps the real one).
	var fake := VoicePacket.wrap_for_listener(other, PackedByteArray())
	var packet := VoicePacket.make_header(FORGED_SEQUENCE)
	packet.append_array(fake)
	_send(_padded(packet, 40))
	print("[Voice forged] malformed=%d other=%d" % [malformed.size(), other])


func _padded(packet: PackedByteArray, opus_bytes: int) -> PackedByteArray:
	var bytes := packet.duplicate()
	for i in opus_bytes:
		bytes.append(_rng.randi() & 0xFF)
	return bytes


func _report() -> void:
	if not is_instance_valid(_voice):
		return
	var stats := _voice.get_stats()
	var forwarded := {}
	for peer_id: int in stats.forwarded_to:
		forwarded[str(peer_id)] = stats.forwarded_to[peer_id]
	stats.forwarded_to = forwarded
	print("[Voice stats] %s" % JSON.stringify(stats))
	var names := {}
	for peer_id in Network.get_player_ids():
		names[str(peer_id)] = Network.get_player_name(peer_id)
	print("[Voice names] %s" % JSON.stringify(names))


func _log_tick(world: World, now: float) -> void:
	var me := _own_player(world)
	if me != null:
		var p := me.global_position
		print("[Voice pos] t=%.3f x=%.3f y=%.3f z=%.3f" % [now, p.x, p.y, p.z])
	var yaws: Array[String] = []
	for player in world.get_node("Players").get_children():
		if player is Player and player != me and not player.is_queued_for_deletion():
			yaws.append("%s:%.3f" % [player.name, (player as Player).rotation.y])
	print("[Voice move] t=%.3f snaps=%d yaws=%s" % [now, world.get_movement().snapshots_received, ",".join(yaws)])


## In a session, with this session's World/Voice.
func _in_session() -> bool:
	return Network.is_in_session() and not _ended and is_instance_valid(_voice) and is_instance_valid(_chat)


func _end(reason: String) -> void:
	if _ended:
		return
	if reason != "quit":
		_report()  # the World is still there while session_ended is emitted
	_ended = true
	if _talking:
		print("[Voice probe] cut mid-spurt t=%.3f" % _now())
	print("[Voice end] t=%.3f reason=%s" % [_now(), reason])
