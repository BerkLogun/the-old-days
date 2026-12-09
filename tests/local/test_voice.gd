extends LocalTest
## Voice chat networking: the packet format (VoicePacket), the server's
## routing (VoiceService) on a dedicated server and a listen host, and the
## dedicated server's voice-range option. Real ENet connections between
## processes are in tests/run_voice_test.sh; the client side (microphone,
## codec, playback) in test_voice_client.gd.
##
## Other players are faked on the host: a roster entry plus a Player node
## under World/Players, placed where a test needs them. They have no
## connection, which is also how the server sees a player who is leaving.

## Ports 7841-7849 belong to the voice tests (others run at the same time).
const DEDICATED_PORT := 7841
const LISTEN_PORT := 7842
const WORLD_SCENE := "res://game/world/world.tscn"

## Counts every error logged while it is added (engine and script errors;
## not warnings, which some checks provoke on purpose).
class ErrorCounter extends Logger:
	var count := 0

	func _log_error(_function: String, _file: String, _line: int, _code: String, _rationale: String,
			_editor_notify: bool, error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type != ERROR_TYPE_WARNING:
			count += 1

## voice_received on the service under test: [speaker_id, packet] each.
var _heard: Array = []
var _config_changes := 0


func module_name() -> String:
	return "voice"


func run() -> void:
	_test_header()
	_test_validation()
	_test_listener_format()
	_test_sequence_delta()
	_test_reach()
	_test_server_option()
	await _test_offline_distance()
	await _test_dedicated()
	await _test_listen_host()


# --- VoicePacket ----------------------------------------------------------------

func _test_header() -> void:
	print("Voice packet header")
	var header := VoicePacket.make_header(0x1234)
	check(header.size() == VoicePacket.HEADER_BYTES, "a header is %d bytes" % VoicePacket.HEADER_BYTES)
	check(header[0] >> 4 == VoicePacket.VERSION and header[0] & 0x0F == 0, "high nibble version, no flags")
	check(header[1] == 0x34 and header[2] == 0x12, "sequence little-endian after the header byte")
	check(VoicePacket.sequence(header) == 0x1234, "sequence() reads it back")
	var end := VoicePacket.make_header(7, VoicePacket.FLAG_END)
	check(VoicePacket.is_end(end) and VoicePacket.flags(end) == VoicePacket.FLAG_END, "FLAG_END set and read")
	check(not VoicePacket.is_end(header), "no END flag unless asked")
	check(VoicePacket.flags(VoicePacket.make_header(1, 0x31)) == 0x01, "flags are cut to the low nibble")
	check(VoicePacket.sequence(VoicePacket.make_header(65535)) == 65535, "65535 fits")
	check(VoicePacket.sequence(VoicePacket.make_header(65536)) == 0, "65536 wraps to 0")
	check(VoicePacket.sequence(VoicePacket.make_header(65536 * 3 + 5)) == 5, "any count wraps")
	check(VoicePacket.sequence(VoicePacket.make_header(-1)) == 65535, "-1 wraps to 65535 (posmod)")
	check(VoicePacket.opus_offset() == 3 and VoicePacket.opus_offset(4) == 7, "Opus data starts after the header")
	check(not VoicePacket.has_audio(end) and VoicePacket.has_audio(_packet(1, 40)), "has_audio")


func _test_validation() -> void:
	print("Voice packet validation (what the server refuses)")
	check(VoicePacket.is_valid_client_packet(_packet(1, 40)), "header + 40 bytes of Opus: valid")
	check(VoicePacket.is_valid_client_packet(_packet(1, 1)), "one byte of Opus: valid")
	check(VoicePacket.is_valid_client_packet(VoicePacket.make_header(5, VoicePacket.FLAG_END)),
			"an END packet without audio: valid")
	check(VoicePacket.is_valid_client_packet(_packet(5, 30, VoicePacket.FLAG_END)), "an END packet with audio: valid")
	check(VoicePacket.is_valid_client_packet(_packet(1, VoiceConfig.MAX_PACKET_BYTES - VoicePacket.HEADER_BYTES)),
			"exactly MAX_PACKET_BYTES: valid")
	var invalid := {
		"empty": PackedByteArray(),
		"1 byte": PackedByteArray([0x10]),
		"2 bytes": PackedByteArray([0x10, 0x00]),
		"header only, not END": VoicePacket.make_header(1),
		"MAX_PACKET_BYTES + 1": _packet(1, VoiceConfig.MAX_PACKET_BYTES - VoicePacket.HEADER_BYTES + 1),
		"64 KB": _packet(1, 65536),
		"version 0": _with_header(_packet(1, 40), 0x00),
		"version 2": _with_header(_packet(1, 40), 0x20),
		"version 15": _with_header(_packet(1, 40), 0xF1),
		"unknown flag 2": _with_header(_packet(1, 40), 0x12),
		"unknown flag 4": _with_header(_packet(1, 40), 0x14),
		"unknown flag 8 with END": _with_header(_packet(1, 40), 0x19),
		"all flags": _with_header(_packet(1, 40), 0x1F),
	}
	for case: String in invalid:
		check(not VoicePacket.is_valid_client_packet(invalid[case]), "refused: %s" % case)
	check(not VoicePacket.is_valid_client_packet(_packet(1, 40), -1), "a negative offset is refused")
	check(not VoicePacket.is_valid_client_packet(_packet(1, 40), 100), "an offset past the end is refused")


func _test_listener_format() -> void:
	print("Server-to-listener packets")
	var client := _packet(300, 45, VoicePacket.FLAG_END)
	var wrapped := VoicePacket.wrap_for_listener(123456, client)
	check(wrapped.size() == client.size() + VoicePacket.SPEAKER_BYTES, "4 bytes longer than the client packet")
	check(wrapped.decode_u32(0) == 123456, "starts with the speaker id")
	check(wrapped.slice(VoicePacket.SPEAKER_BYTES) == client, "then the client packet unchanged")
	var at := VoicePacket.SPEAKER_BYTES
	check(VoicePacket.sequence(wrapped, at) == 300 and VoicePacket.is_end(wrapped, at)
			and VoicePacket.has_audio(wrapped, at), "the readers work at SPEAKER_BYTES")
	var largest := VoicePacket.wrap_for_listener(2147483647, client)
	check(largest.decode_u32(0) == 2147483647, "the largest peer id fits")
	check(VoicePacket.is_valid_listener_packet(wrapped), "a wrapped valid packet is a valid listener packet")
	check(VoicePacket.is_valid_listener_packet(VoicePacket.wrap_for_listener(5, _packet(1, VoiceConfig.MAX_PACKET_BYTES - 3))),
			"a wrapped MAX_PACKET_BYTES packet is valid")
	check(not VoicePacket.is_valid_listener_packet(client), "a bare client packet is not a listener packet")
	check(not VoicePacket.is_valid_listener_packet(PackedByteArray([1, 0, 0, 0])), "a speaker id alone is not")
	check(not VoicePacket.is_valid_listener_packet(VoicePacket.wrap_for_listener(5, VoicePacket.make_header(1))),
			"a wrapped header-only non-END packet is not")
	check(not VoicePacket.is_valid_listener_packet(VoicePacket.wrap_for_listener(5, _with_header(_packet(1, 9), 0x21))),
			"a wrapped other version is not")
	check(not VoicePacket.is_valid_listener_packet(VoicePacket.wrap_for_listener(5, _packet(1, VoiceConfig.MAX_PACKET_BYTES))),
			"a wrapped oversized packet is not")


func _test_sequence_delta() -> void:
	print("Sequence arithmetic")
	var cases := [[0, 1, 1], [1, 0, -1], [100, 100, 0], [65535, 0, 1], [0, 65535, -1], [65530, 5, 11],
			[5, 65530, -11], [0, 32767, 32767], [0, 32768, -32768], [40000, 7000, 32536]]
	for c: Array in cases:
		check(VoicePacket.sequence_delta(c[0], c[1]) == c[2], "sequence_delta(%d, %d) == %d" % c)


func _test_reach() -> void:
	print("Hearing reach (distance + ROUTE_MARGIN)")
	var reach := VoiceConfig.MAX_DISTANCE + VoiceConfig.ROUTE_MARGIN
	var o := Vector3(3.0, 0.5, -7.0)
	check(VoiceService.is_within_reach(o, o, VoiceConfig.MAX_DISTANCE), "same spot")
	check(VoiceService.is_within_reach(o + Vector3(reach, 0, 0), o, VoiceConfig.MAX_DISTANCE),
			"exactly hearing distance + margin: in")
	check(not VoiceService.is_within_reach(o + Vector3(reach + 0.01, 0, 0), o, VoiceConfig.MAX_DISTANCE),
			"1 cm further: out")
	check(VoiceService.is_within_reach(o + Vector3(0, 0, -reach + 0.01), o, VoiceConfig.MAX_DISTANCE),
			"any direction (z)")
	check(not VoiceService.is_within_reach(o + Vector3(0, reach + 0.5, 0), o, VoiceConfig.MAX_DISTANCE),
			"height counts (3D distance)")
	var diagonal := Vector3(1, 0, 1).normalized() * (reach - 0.01)
	check(VoiceService.is_within_reach(o + diagonal, o, VoiceConfig.MAX_DISTANCE), "diagonal inside")
	check(VoiceService.is_within_reach(o + Vector3(50, 0, 0), o, 48.0) and
			not VoiceService.is_within_reach(o + Vector3(50.1, 0, 0), o, 48.0), "follows the max distance given")


func _test_server_option() -> void:
	print("Dedicated server --voice-range")
	var defaults := DedicatedServer.config_from({}, {})
	check(is_equal_approx(defaults["voice-range"], VoiceConfig.MAX_DISTANCE), "default: VoiceConfig.MAX_DISTANCE")
	check(is_equal_approx(DedicatedServer.config_from({"voice-range": "35.5"}, {})["voice-range"], 35.5),
			"--voice-range=35.5")
	check(is_equal_approx(DedicatedServer.config_from({}, {"OLDDAYS_VOICE_RANGE": "12"})["voice-range"], 12.0),
			"OLDDAYS_VOICE_RANGE=12")
	check(is_equal_approx(DedicatedServer.config_from({"voice-range": "40"}, {"OLDDAYS_VOICE_RANGE": "12"})["voice-range"],
			40.0), "the command line wins over the environment")
	check(is_equal_approx(DedicatedServer.config_from({"voice-range": str(VoiceConfig.MIN_HEARING_DISTANCE)}, {})["voice-range"],
			VoiceConfig.MIN_HEARING_DISTANCE), "the smallest allowed value is accepted")
	for bad: String in ["abc", "", "2.9", "100.5", "-20", "inf", "nan"]:
		check(DedicatedServer.config_from({"voice-range": bad}, {}).has("error"), "rejected: voice-range=\"%s\"" % bad)


func _test_offline_distance() -> void:
	print("Hearing distance (no session)")
	var voice := VoiceService.new()
	add_child(voice)
	_watch(voice)
	check(is_equal_approx(voice.get_max_distance(), VoiceConfig.MAX_DISTANCE)
			and is_equal_approx(voice.get_min_distance(), VoiceConfig.MIN_DISTANCE), "starts at VoiceConfig's defaults")
	_set_and_check_distances(voice)
	voice.send_voice(_packet(1, 40))
	check(voice.packets_sent == 0, "send_voice outside a session does nothing")
	voice.set_receiving(false)
	check(not voice.is_receiving(), "set_receiving(false) is remembered for the next session")
	voice.set_receiving(true)
	_unwatch(voice)
	voice.queue_free()
	await get_tree().process_frame


func _set_and_check_distances(voice: VoiceService) -> void:
	_config_changes = 0
	voice.set_hearing_distance(50.0)
	check(is_equal_approx(voice.get_max_distance(), 50.0) and _config_changes == 1, "50 m set, config_changed emitted")
	check(is_equal_approx(voice.get_min_distance(), VoiceConfig.MIN_DISTANCE), "full volume range stays the default")
	voice.set_hearing_distance(1.0)
	check(is_equal_approx(voice.get_max_distance(), VoiceConfig.MIN_HEARING_DISTANCE), "1 m clamps up to the minimum")
	check(voice.get_min_distance() <= voice.get_max_distance() * 0.5, "full volume range shrinks with it")
	voice.set_hearing_distance(1000.0)
	check(is_equal_approx(voice.get_max_distance(), VoiceConfig.MAX_HEARING_DISTANCE), "1000 m clamps down to the maximum")
	var before := _config_changes
	voice.set_hearing_distance(NAN)
	voice.set_hearing_distance(INF)
	check(is_equal_approx(voice.get_max_distance(), VoiceConfig.MAX_HEARING_DISTANCE) and _config_changes == before,
			"NaN and infinity are ignored")
	voice.set_hearing_distance(VoiceConfig.MAX_DISTANCE)
	check(is_equal_approx(voice.get_max_distance(), VoiceConfig.MAX_DISTANCE), "back to the default")
	# A client applies what the server sends, within the same limits.
	voice._set_config(1.0, 30.0)
	check(is_equal_approx(voice.get_max_distance(), 30.0) and is_equal_approx(voice.get_min_distance(), 1.0),
			"_set_config from the server is applied")
	voice._set_config(500.0, 0.5)
	check(is_equal_approx(voice.get_max_distance(), VoiceConfig.MIN_HEARING_DISTANCE)
			and voice.get_min_distance() <= voice.get_max_distance(), "_set_config clamps nonsense")
	voice._set_config(NAN, NAN)
	check(is_finite(voice.get_max_distance()) and is_finite(voice.get_min_distance()), "_set_config ignores NaN")
	voice._set_config(VoiceConfig.MIN_DISTANCE, VoiceConfig.MAX_DISTANCE)


# --- Dedicated server ------------------------------------------------------------

func _test_dedicated() -> void:
	print("Voice routing on a dedicated server")
	check(Network.host_dedicated(DEDICATED_PORT, 8) == OK and Network.is_dedicated_server(),
			"dedicated server hosting on port %d" % DEDICATED_PORT)
	var world := (load(WORLD_SCENE) as PackedScene).instantiate() as World
	add_child(world)
	# Movement snapshots go to every roster entry, and fake players have no
	# connection: movement is not under test here.
	world.get_movement().set_physics_process(false)
	await get_tree().process_frame
	var voice := world.get_voice()
	check(voice != null and voice.name == "Voice" and voice.get_parent() == world, "World/Voice exists")
	if voice == null:
		world.queue_free()
		await _leave()
		return
	check(voice.get_child_count() == 0 and voice.find_children("*", "AudioStreamPlayer3D", true, false).is_empty(),
			"no audio nodes: the server only routes")
	var errors := ErrorCounter.new()
	OS.add_logger(errors)
	_watch(voice)
	_set_and_check_distances(voice)

	var at := Vector3(0.0, 1.0, 0.0)
	_add_fake(world, 2001, "Ann", at)
	_add_fake(world, 2002, "Ben", at + Vector3(5, 0, 0))
	_add_fake(world, 2003, "Cid", at + Vector3(100, 0, 0))
	await get_tree().process_frame
	_place(world, {2001: at, 2002: at + Vector3(5, 0, 0), 2003: at + Vector3(100, 0, 0)})
	var speaker := voice._player(2001)
	check(speaker != null, "a fake player stands in World/Players")
	check(voice._listeners_of(speaker, 2001).is_empty(),
			"nobody is a listener without a connection (Ben is in range, but not connected)")
	_heard.clear()
	voice._accept_voice(2001, _packet(1, 40))
	var stats := voice.get_stats()
	check(stats.received == 1 and stats.refused == 0 and stats.forwarded == 0 and (stats.forwarded_to as Dictionary).is_empty(),
			"a valid packet is accepted, forwarded to no unconnected peer")
	check(_heard.is_empty() and voice.packets_delivered == 0, "the dedicated server never hears voice itself")

	voice._accept_voice(1, _packet(1, 40))
	check(voice.refused_sender == 1, "the server's own id is not a speaker")
	voice._accept_voice(424242, _packet(1, 40))
	check(voice.refused_sender == 2, "an unknown peer is refused")
	Network._roster[2004] = "NoBody"
	voice._accept_voice(2004, _packet(1, 40))
	check(voice.refused_sender == 3, "a roster entry without a player node is refused")
	Network._roster.erase(2004)
	_add_fake(world, 2005, "Gone", at)
	Network._roster.erase(2005)
	voice._accept_voice(2005, _packet(1, 40))
	check(voice.refused_sender == 4, "a player node whose roster entry is gone (leaving) is refused")
	_remove_fake(world, 2005)

	var before := voice.refused_invalid
	for bad: PackedByteArray in [PackedByteArray(), VoicePacket.make_header(2), _with_header(_packet(1, 9), 0x21),
			_with_header(_packet(1, 9), 0x13), _packet(1, VoiceConfig.MAX_PACKET_BYTES)]:
		voice._accept_voice(2002, bad)
	check(voice.refused_invalid == before + 5, "malformed packets are refused and counted (5)")
	check(voice.packets_refused == voice.refused_rate + voice.refused_sender + voice.refused_invalid,
			"refused = rate + sender + invalid")

	voice._set_listener(2002, false)
	check(not voice.is_listener_receiving(2002), "a player can turn voice off on the server")
	voice._set_listener(2002, false)
	check(not voice.is_listener_receiving(2002), "turning it off twice changes nothing")
	voice._set_listener(777777, false)
	check(voice.is_listener_receiving(777777), "an unknown peer can't be listed")
	voice._forwarded_to[2002] = 3
	voice._on_player_left(2002)
	check(voice.is_listener_receiving(2002) and not voice.get_stats().forwarded_to.has(2002),
			"leaving forgets a player's voice state")

	OS.remove_logger(errors)
	check(errors.count == 0, "no errors logged (%d)" % errors.count)
	_unwatch(voice)
	for id in [2001, 2002, 2003]:
		_remove_fake(world, id)
	world.queue_free()
	await get_tree().process_frame
	await _leave()
	check(not Network.is_in_session(), "dedicated server stopped")


# --- Listen host -----------------------------------------------------------------

func _test_listen_host() -> void:
	print("Voice routing on a listen host (the host is a normal listener)")
	check(Network.host(LISTEN_PORT, "Host") == OK, "hosting on port %d" % LISTEN_PORT)
	var world := (load(WORLD_SCENE) as PackedScene).instantiate() as World
	add_child(world)
	# Movement snapshots go to every roster entry, and fake players have no
	# connection: movement is not under test here.
	world.get_movement().set_physics_process(false)
	await get_tree().process_frame
	var voice := world.get_voice()
	var host_player := voice._player(1) if voice != null else null
	check(host_player != null, "the host's own player exists")
	if host_player == null:
		world.queue_free()
		await _leave()
		return
	var errors := ErrorCounter.new()
	OS.add_logger(errors)
	_watch(voice)
	var origin := Vector3(2.0, 1.0, 3.0)
	var reach := VoiceConfig.MAX_DISTANCE + VoiceConfig.ROUTE_MARGIN
	# One fake speaker per group of checks, so the rate limit of one doesn't
	# touch the others.
	var ids := [3001, 3002, 3003, 3004, 3005, 3006]
	for id: int in ids:
		_add_fake(world, id, "P%d" % id, origin)
	await get_tree().process_frame

	# Distance, at the boundary.
	var distances := [[3001, 5.0, true], [3001, reach - 0.01, true], [3001, reach, true],
			[3001, reach + 0.01, false], [3001, 60.0, false]]
	for d: Array in distances:
		_heard.clear()
		_place(world, {1: origin, d[0]: origin + Vector3(0, 0, d[1])})
		var packet := _packet(7, 40)
		voice._accept_voice(d[0], packet)
		var expected := VoicePacket.wrap_for_listener(d[0], packet)
		if d[2]:
			check(_heard.size() == 1 and _heard[0][0] == d[0] and _heard[0][1] == expected,
					"speaker %.2f m away: the host hears it (voice_received, speaker id + packet)" % d[1])
		else:
			check(_heard.is_empty(), "speaker %.2f m away: the host hears nothing" % d[1])
	check(voice.packets_forwarded == 0, "the host's own voice is never sent over the network")

	# The server's hearing distance decides.
	voice.set_hearing_distance(40.0)
	_heard.clear()
	_place(world, {1: origin, 3002: origin + Vector3(41.5, 0, 0)})
	voice._accept_voice(3002, _packet(1, 40))
	check(_heard.size() == 1, "after set_hearing_distance(40): 41.5 m away is heard")
	_heard.clear()
	_place(world, {1: origin, 3002: origin + Vector3(42.5, 0, 0)})
	voice._accept_voice(3002, _packet(2, 40))
	check(_heard.is_empty(), "and 42.5 m away is not")
	voice.set_hearing_distance(VoiceConfig.MAX_DISTANCE)

	# Voice off.
	_place(world, {1: origin, 3003: origin + Vector3(1, 0, 0)})
	voice.set_receiving(false)
	check(not voice.is_listener_receiving(1), "set_receiving(false) on the host: the server stops routing to it")
	_heard.clear()
	voice._accept_voice(3003, _packet(1, 40))
	check(_heard.is_empty(), "voice off: nothing heard")
	voice._deliver_locally(VoicePacket.wrap_for_listener(3003, _packet(2, 40)))
	check(_heard.is_empty(), "voice off: nothing delivered even if a packet arrives")
	voice.set_receiving(true)
	check(voice.is_listener_receiving(1), "set_receiving(true): routed again")
	voice._accept_voice(3003, _packet(3, 40))
	check(_heard.size() == 1, "voice on: heard again")

	# Self.
	_heard.clear()
	var received_before := voice.packets_received
	_place(world, {1: origin, 3004: origin + Vector3(1, 0, 0)})
	voice.send_voice(_packet(1, 40))
	check(voice.packets_sent == 1 and voice.packets_received == received_before + 1,
			"the host's send_voice goes straight into its own routing")
	check(_heard.is_empty(), "the host never hears itself")
	check(voice.packets_forwarded == 0, "and a player in range without a connection gets nothing")
	voice._deliver_locally(VoicePacket.wrap_for_listener(1, _packet(2, 40)))
	check(_heard.is_empty(), "a packet carrying our own id as the speaker is dropped")

	# Malformed and unknown.
	_heard.clear()
	var refused_before := voice.packets_refused
	voice._accept_voice(3004, VoicePacket.make_header(9))
	voice._accept_voice(3004, _with_header(_packet(1, 30), 0x00))
	voice._accept_voice(3004, _packet(1, VoiceConfig.MAX_PACKET_BYTES))
	voice._accept_voice(999999, _packet(1, 30))
	check(_heard.is_empty() and voice.packets_refused == refused_before + 4, "malformed and unknown: refused (4)")
	for bad: PackedByteArray in [PackedByteArray(), PackedByteArray([1, 0, 0, 0, 0x10]), _packet(1, 40),
			VoicePacket.wrap_for_listener(3004, _packet(1, VoiceConfig.MAX_PACKET_BYTES))]:
		voice._deliver_locally(bad)
	check(_heard.is_empty(), "a listener drops malformed server packets too")

	# Rate limit (one speaker, as fast as possible).
	_heard.clear()
	_place(world, {1: origin, 3005: origin + Vector3(1, 0, 0)})
	var rate_before := voice.refused_rate
	var started := Time.get_ticks_msec()
	for i in 100:
		voice._accept_voice(3005, _packet(i, 40))
	var elapsed := Time.get_ticks_msec() - started
	var allowed := ceili(VoiceConfig.RATE_BURST + elapsed / 1000.0 * VoiceConfig.RATE_PER_SECOND) + 1
	check(_heard.size() >= int(VoiceConfig.RATE_BURST) and _heard.size() <= allowed,
			"a flood: the burst gets through (%d heard, at most %d allowed)" % [_heard.size(), allowed])
	check(voice.refused_rate - rate_before == 100 - _heard.size(), "the rest is refused for the rate (%d)"
			% (voice.refused_rate - rate_before))
	_heard.clear()
	_place(world, {1: origin, 3006: origin + Vector3(1, 0, 0)})
	voice._accept_voice(3006, _packet(1, 40))
	check(_heard.size() == 1, "another speaker is not affected by that limit")
	await seconds(0.2)
	_heard.clear()
	_place(world, {1: origin, 3005: origin + Vector3(1, 0, 0)})
	voice._accept_voice(3005, _packet(200, 40))
	check(_heard.size() == 1, "the flooder's tokens refill with time")
	check(voice.packets_refused == voice.refused_rate + voice.refused_sender + voice.refused_invalid,
			"refused = rate + sender + invalid")

	OS.remove_logger(errors)
	check(errors.count == 0, "no errors logged (%d)" % errors.count)
	_unwatch(voice)
	for id: int in ids:
		_remove_fake(world, id)
	world.queue_free()
	await get_tree().process_frame
	await _leave()
	check(not Network.is_in_session(), "session ended")


# --- Helpers --------------------------------------------------------------------

## A client packet: header + [param opus_bytes] bytes standing in for Opus.
func _packet(sequence: int, opus_bytes: int, flags := 0) -> PackedByteArray:
	var bytes := VoicePacket.make_header(sequence, flags)
	var opus := PackedByteArray()
	opus.resize(opus_bytes)
	opus.fill(0x5A)
	bytes.append_array(opus)
	return bytes


func _with_header(packet: PackedByteArray, header: int) -> PackedByteArray:
	var copy := packet.duplicate()
	copy[0] = header
	return copy


## A player the host knows about but who has no connection.
func _add_fake(world: World, peer_id: int, player_name: String, position: Vector3) -> void:
	Network._roster[peer_id] = player_name
	var player := (load(PLAYER_SCENE) as PackedScene).instantiate() as Player
	player.name = str(peer_id)
	player.player_name = player_name
	player.set_owner_peer(peer_id)
	player.position = position
	world.get_node("Players").add_child(player)


func _remove_fake(world: World, peer_id: int) -> void:
	Network._roster.erase(peer_id)
	var player := world.get_node_or_null("Players/%d" % peer_id)
	if player != null:
		player.queue_free()


## Puts players exactly where a check needs them, just before it runs (no
## physics step in between, so nothing moves them).
func _place(world: World, positions: Dictionary) -> void:
	for peer_id: int in positions:
		(world.get_node("Players/%d" % peer_id) as Player).global_position = positions[peer_id]


func _watch(voice: VoiceService) -> void:
	voice.voice_received.connect(_on_voice_received)
	voice.config_changed.connect(_on_config_changed)


func _unwatch(voice: VoiceService) -> void:
	voice.voice_received.disconnect(_on_voice_received)
	voice.config_changed.disconnect(_on_config_changed)


func _on_voice_received(speaker_id: int, packet: PackedByteArray) -> void:
	_heard.append([speaker_id, packet])


func _on_config_changed() -> void:
	_config_changes += 1


## Leaves and waits until the port is free again.
func _leave() -> void:
	Network.leave()
	if Network.is_closing():
		await Network.transport_closed
