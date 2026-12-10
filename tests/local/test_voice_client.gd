extends LocalTest
## Voice chat, client side (docs/VOICE.md): VoiceClient, VoiceCapture and
## VoiceSpeaker on a listen host. Headless runs have no microphone, so a
## VoiceTestSource stands in for it; there is no second machine, so another
## player's voice is played by feeding packets (encoded here, in the
## server's format) to the VoiceClient for a stand-in remote Player.

## Not TEST_PORT: other test runs may use that one at the same time.
const VOICE_PORT := 7851
const PUPPET_ID := 4242
const LOUD := 0.3

var _main: Main
var _world: World
var _voice: VoiceClient
var _source: VoiceTestSource
var _player: Player
## Everything the capture sent, in order.
var _sent: Array[PackedByteArray] = []
var _state_changes := 0
## [peer_id, speaking] per speaking_changed.
var _speaking_events: Array = []


func module_name() -> String:
	return "voice_client"


func run() -> void:
	_test_icon()
	await _start()
	if _voice == null:
		return
	await _test_basics()
	await _test_push_to_talk()
	await _test_mic_mute()
	await _test_open_mic()
	await _test_mode_switch()
	await _test_disabled()
	await _test_stale_input()
	await _test_failures()
	await _test_digital_silence()
	var recorded := await _record_speech(1.0)
	await _test_speaker_setup()
	await _test_playback(recorded)
	await _test_reorder_loss(recorded)
	await _test_bad_packets(recorded)
	await _test_peer_mute_volume(recorded)
	await _test_commands()
	_report_numbers(recorded)
	await _test_player_leaves(recorded)
	Input.action_release(Settings.PUSH_TO_TALK_ACTION)
	Settings.reset()
	await end_session(_main)


# --- Setup ----------------------------------------------------------------------

func _test_icon() -> void:
	print("Voice icon")
	var image := VoiceMicIcon.make_image()
	check(image.get_width() == VoiceMicIcon.MASK[0].length() + 2 and image.get_height() == VoiceMicIcon.MASK.size() + 2,
			"the icon is the mask plus a one-pixel outline")
	var counts := {"fill": 0, "outline": 0, "clear": 0, "other": 0}
	for y in image.get_height():
		for x in image.get_width():
			var pixel := image.get_pixel(x, y)
			if pixel.a == 0.0:
				counts.clear += 1
			elif _near(pixel, VoiceMicIcon.FILL):
				counts.fill += 1
			elif _near(pixel, VoiceMicIcon.OUTLINE):
				counts.outline += 1
			else:
				counts.other += 1
	check(counts.fill > 0 and counts.outline > 0 and counts.clear > 0 and counts.other == 0,
			"only the plate's cream, its dark outline and transparency: %s" % counts)
	check(image.get_pixel(0, 0).a == 0.0 and _near(image.get_pixel(5, 0), VoiceMicIcon.OUTLINE)
			and _near(image.get_pixel(5, 1), VoiceMicIcon.FILL), "outlined like the plate's text")


func _start() -> void:
	print("Voice client on a listen host")
	_main = (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(_main)
	await get_tree().process_frame
	_main._host("Tester", VOICE_PORT)
	await physics_steps(5)
	_world = _main.get_world()
	_voice = _main.get_voice_client()
	check(_voice != null and _voice.get_parent() == _world, "Main made a VoiceClient, a child of the World")
	if _voice == null:
		return
	_player = _world.get_local_player()
	_source = VoiceTestSource.new()
	_voice.set_input_source(_source)
	_voice.get_capture().packet_ready.connect(func(packet: PackedByteArray) -> void: _sent.append(packet))
	_voice.state_changed.connect(func() -> void: _state_changes += 1)
	_voice.speaking_changed.connect(func(peer_id: int, speaking: bool) -> void:
		_speaking_events.append([peer_id, speaking]))
	await seconds(0.1)


func _test_basics() -> void:
	check(_voice.is_available() and _voice.get_unavailable_reason() == "", "codec and (test) microphone available")
	check(_voice.is_mic_active() and _source.active, "the microphone is open in a session with voice on")
	check(not _voice.is_transmitting() and _sent.is_empty(), "nothing is sent by itself (push-to-talk, key up)")
	check(_player.get_voice_anchor() == null and _voice.get_speaker(_player.get_multiplayer_authority()) == null,
			"no voice anchor or speaker for the local player: you never hear yourself")
	var expected := db_to_linear(lerpf(VoiceConfig.VAD_MAX_DB, VoiceConfig.VAD_MIN_DB, Settings.voice_activation_sensitivity))
	check(is_equal_approx(_voice.get_activation_level(), expected), "activation level from the sensitivity")
	Settings.voice_activation_sensitivity = 1.0
	check(is_equal_approx(_voice.get_activation_level(), db_to_linear(VoiceConfig.VAD_MIN_DB)),
			"sensitivity 1 opens at VAD_MIN_DB, at once")
	Settings.voice_activation_sensitivity = 0.0
	check(is_equal_approx(_voice.get_activation_level(), db_to_linear(VoiceConfig.VAD_MAX_DB)),
			"sensitivity 0 opens at VAD_MAX_DB")
	Settings.voice_activation_sensitivity = 0.6
	Settings.mic_gain = 0.0
	_source.level = LOUD
	await seconds(0.15)
	check(_voice.get_input_level() < 0.001, "mic gain 0 silences the level (gain applied live)")
	Settings.mic_gain = 1.0
	await seconds(0.15)
	check(_voice.get_input_level() > 0.02, "loud input shows on the meter: %.3f" % _voice.get_input_level())
	_source.level = 0.0
	await seconds(0.1)


# --- Push-to-talk -------------------------------------------------------------------

func _test_push_to_talk() -> void:
	print("Push-to-talk")
	var input := _player.get_input()
	_source.level = LOUD
	await seconds(0.2)
	check(_sent.is_empty(), "loud input sends nothing while the key is up")

	input.enabled = false
	Input.action_press(Settings.PUSH_TO_TALK_ACTION)
	await seconds(0.2)
	check(not _voice.is_transmitting() and _sent.is_empty(), "key held with player input off (menu, chat): nothing sent")
	input.enabled = true
	await seconds(0.3)
	check(_voice.is_transmitting(), "key held with player input on: transmitting")
	check(_sent.size() >= 8, "packets sent while held: %d" % _sent.size())
	check(_all_valid(_sent), "every packet is a valid client packet")
	check(_consecutive(_sent), "sequence numbers count up by one")
	check(not VoicePacket.is_end(_sent[0]) and VoicePacket.has_audio(_sent[0]), "the packets carry Opus data")

	var before := _sent.size()
	Input.action_release(Settings.PUSH_TO_TALK_ACTION)
	await _client_frame()
	check(not _voice.is_transmitting(), "releasing the key stops at once")
	check(_sent.size() == before + 1 and VoicePacket.is_end(_sent.back()), "and sends one END packet")
	check(_consecutive(_sent), "the END has the next sequence number")
	await seconds(0.2)
	check(_sent.size() == before + 1, "nothing after the END")

	# The chat takes the keyboard: the player's input goes off, and so does
	# the transmission.
	Input.action_press(Settings.PUSH_TO_TALK_ACTION)
	await seconds(0.15)
	check(_voice.is_transmitting(), "held again: transmitting")
	_main.get_chat_box().open()
	await _client_frame()
	check(not input.enabled and not _voice.is_transmitting() and VoicePacket.is_end(_sent.back()),
			"opening the chat stops it (END sent)")
	_main.get_chat_box().close()
	await seconds(0.15)
	check(_voice.is_transmitting(), "closing the chat with the key still held resumes it")
	_main.open_pause_menu()
	await _client_frame()
	check(not _voice.is_transmitting(), "the pause menu stops it too")
	_main.close_pause_menu()
	Input.action_release(Settings.PUSH_TO_TALK_ACTION)
	await _client_frame()
	_source.level = 0.0
	_sent.clear()


func _test_mic_mute() -> void:
	print("Microphone mute")
	_source.level = LOUD
	Input.action_press(Settings.PUSH_TO_TALK_ACTION)
	await seconds(0.15)
	var changes := _state_changes
	_voice.set_mic_muted(true)
	check(_voice.is_mic_muted() and not _voice.is_transmitting(), "muting stops sending at once")
	check(not _sent.is_empty() and VoicePacket.is_end(_sent.back()), "with an END packet")
	check(_state_changes > changes, "state_changed told the UI")
	check(not _voice.is_mic_active() and not _source.active, "a muted microphone is closed")
	var count := _sent.size()
	await seconds(0.2)
	check(_sent.size() == count, "nothing is sent while muted, key held or not")
	_voice.set_monitoring(true)
	await seconds(0.15)
	check(_voice.is_mic_active(), "monitoring opens it for the meter")
	check(_voice.get_input_level() > 0.02, "the meter shows the level: %.3f" % _voice.get_input_level())
	check(_sent.size() == count and not _voice.is_transmitting(), "still sending nothing")
	_voice.set_monitoring(false)
	_voice.set_mic_muted(false)
	await seconds(0.15)
	check(_voice.is_transmitting() and _sent.size() > count, "unmuted with the key held: sending again")
	Input.action_release(Settings.PUSH_TO_TALK_ACTION)
	_source.level = 0.0
	await _client_frame()
	_sent.clear()


# --- Open mic ---------------------------------------------------------------------

func _test_open_mic() -> void:
	print("Open mic")
	Settings.voice_mode = Settings.VoiceMode.OPEN_MIC
	_source.level = 0.0
	# The denoiser's memory of the loud test before is still in the pipeline.
	await seconds(VoiceConfig.VAD_HANG_MS / 1000.0 + 0.3)
	_sent.clear()
	await seconds(0.3)
	check(_sent.is_empty() and not _voice.is_transmitting(), "silence is not sent")
	_source.level = 0.0005
	await seconds(0.2)
	check(_sent.is_empty(), "input below the threshold is not sent (level %.4f, threshold %.4f)"
			% [_voice.get_input_level(), _voice.get_activation_level()])
	var preroll_before: int = _voice.get_capture().preroll_frames_sent
	_source.level = LOUD
	await seconds(0.25)
	check(_voice.is_transmitting(), "loud input opens the gate")
	check(_voice.get_capture().preroll_frames_sent - preroll_before == VoiceConfig.VAD_PREROLL_FRAMES,
			"the %d frames before it went with it (pre-roll)" % VoiceConfig.VAD_PREROLL_FRAMES)
	check(_all_valid(_sent) and _consecutive(_sent), "valid packets, consecutive sequence numbers")
	_source.level = 0.0
	await seconds(VoiceConfig.VAD_HANG_MS / 2000.0)
	check(_voice.is_transmitting(), "still sending shortly after the voice stops (hang)")
	await seconds(VoiceConfig.VAD_HANG_MS / 1000.0 + 0.2)
	check(not _voice.is_transmitting() and VoicePacket.is_end(_sent.back()), "then the gate closes with an END")
	var count := _sent.size()
	await seconds(0.3)
	check(_sent.size() == count, "and the silence after it is not sent")
	_sent.clear()


func _test_mode_switch() -> void:
	print("Mode switch")
	_source.level = LOUD
	await seconds(0.15)
	check(_voice.is_transmitting(), "open mic sends the loud input")
	Settings.voice_mode = Settings.VoiceMode.PUSH_TO_TALK
	check(not _voice.is_transmitting() and VoicePacket.is_end(_sent.back()), "switching to push-to-talk ends it at once")
	var count := _sent.size()
	await seconds(0.2)
	check(_sent.size() == count, "and push-to-talk sends nothing until the key is held")
	Input.action_press(Settings.PUSH_TO_TALK_ACTION)
	await seconds(0.1)
	check(_voice.is_transmitting(), "holding the key works in the new mode right away")
	Input.action_release(Settings.PUSH_TO_TALK_ACTION)
	await _client_frame()
	_source.level = 0.0
	_sent.clear()


func _test_disabled() -> void:
	print("Voice off")
	var service := _world.get_voice()
	_source.level = LOUD
	Input.action_press(Settings.PUSH_TO_TALK_ACTION)
	await seconds(0.1)
	Settings.voice_enabled = false
	check(not _voice.is_transmitting() and VoicePacket.is_end(_sent.back()), "turning voice off ends the spurt")
	check(not _voice.is_mic_active() and not _source.active, "and closes the microphone")
	check(not service.is_receiving(), "and asks the server for no voice (set_receiving(false))")
	var count := _sent.size()
	await seconds(0.2)
	check(_sent.size() == count, "nothing is sent while off, key held")
	_voice.set_monitoring(true)
	await _client_frame()
	check(not _source.active, "the settings meter doesn't open the microphone while voice is off")
	_voice.set_monitoring(false)
	Settings.voice_enabled = true
	await seconds(0.15)
	check(_source.active and service.is_receiving() and _voice.is_transmitting(), "turning it on resumes everything")
	Input.action_release(Settings.PUSH_TO_TALK_ACTION)
	await _client_frame()
	_source.level = 0.0
	_sent.clear()


func _test_stale_input() -> void:
	print("Stale microphone input")
	var capture := _voice.get_capture()
	var dropped := capture.stale_frames_dropped
	Input.action_press(Settings.PUSH_TO_TALK_ACTION)
	_source.level = LOUD
	await seconds(0.1)
	var count := _sent.size()
	_source.add_backlog(1.5)
	await _client_frame()
	check(capture.stale_frames_dropped - dropped > int(_source.mix_rate), "a 1.5 s backlog is thrown away")
	check(_sent.size() - count <= 2, "and not sent late (%d packets that frame)" % (_sent.size() - count))
	Input.action_release(Settings.PUSH_TO_TALK_ACTION)
	_source.level = 0.0
	await _client_frame()
	_sent.clear()


func _test_failures() -> void:
	print("Microphone failures")
	var changes := _state_changes
	_source.delivers = false
	await seconds(VoiceConfig.NO_INPUT_TIMEOUT_MS / 1000.0 + 0.3)
	check(not _voice.is_available() and _voice.get_unavailable_reason() == VoiceClient.NO_INPUT_TEXT,
			"no frames for a while: \"%s\"" % _voice.get_unavailable_reason())
	check(_state_changes > changes, "state_changed told the UI")
	check(_world.get_chat().submit("/help") and _player.get_input().enabled, "chat and controls still work")
	_source.delivers = true
	await seconds(0.1)
	check(_voice.is_available(), "available again once frames arrive")

	_source.fails_to_open = true
	Settings.voice_enabled = false
	Settings.voice_enabled = true
	await _client_frame()
	check(_voice.get_unavailable_reason() == VoiceClient.OPEN_FAILED_TEXT, "a microphone that can't be opened is reported")
	_source.fails_to_open = false
	Settings.voice_enabled = false
	Settings.voice_enabled = true
	await seconds(0.1)
	check(_voice.is_available(), "and recovers when it opens again")

	_source.has_device = false
	var opens_before := _source.open_count
	Settings.voice_enabled = false
	Settings.voice_enabled = true
	await _client_frame()
	check(_voice.get_unavailable_reason() == VoiceClient.NO_DEVICE_TEXT and not _source.active,
			"no audio device at all (headless): reported, nothing opened")
	await seconds(VoiceConfig.NO_INPUT_TIMEOUT_MS / 1000.0 + 0.3)
	check(not _source.active and _source.open_count == opens_before,
			"and never retried")
	_source.has_device = true
	Settings.voice_enabled = false
	Settings.voice_enabled = true
	await seconds(0.1)
	check(_voice.is_available(), "a device again: available")

	Settings.voice_input_device = "Unplugged Microphone 3000"
	await _client_frame()
	check(_source.device == VoiceInputSource.DEFAULT_DEVICE and _voice.is_available(),
			"a device that isn't connected falls back to the default")
	Settings.voice_input_device = Settings.DEFAULT_INPUT_DEVICE


## Talks for [param duration] seconds with push-to-talk; returns the packets
## (the last one is the END).
func _record_speech(duration: float) -> Array[PackedByteArray]:
	_sent.clear()
	_source.level = LOUD
	Input.action_press(Settings.PUSH_TO_TALK_ACTION)
	await seconds(duration)
	Input.action_release(Settings.PUSH_TO_TALK_ACTION)
	await _client_frame()
	_source.level = 0.0
	var recorded: Array[PackedByteArray] = _sent.duplicate()
	check(VoicePacket.is_end(recorded.back()), "the recording ends with its END packet")
	_sent.clear()
	var stats := _world.get_voice().get_stats()
	check(stats.refused == 0 and stats.received > 0, "the VoiceService accepted every packet: %s" % stats)
	return recorded


# --- Another player's voice ---------------------------------------------------------

## Lets one frame pass in which the VoiceClient has run (a test resumed by
## process_frame runs before the nodes' _process of that frame).
func _client_frame() -> void:
	await get_tree().process_frame
	await get_tree().process_frame


func _puppet() -> Player:
	return _world.get_node_or_null("Players/%d" % PUPPET_ID) as Player


func _test_digital_silence() -> void:
	print("Microphone that delivers only exact zeros (macOS before the permission is allowed)")
	var capture := _voice.get_capture()
	Settings.voice_enabled = false
	Settings.voice_enabled = true
	_source.level = 0.0
	var reopens := capture.silence_reopens
	var opens := _source.open_count
	await seconds(VoiceConfig.SILENCE_REOPEN_MS / 1000.0 + VoiceConfig.REOPEN_EVERY_MS / 1000.0 + 0.5)
	check(capture.silence_reopens > reopens and _source.open_count > opens,
			"exact-zero input is reopened (%d reopen(s))" % (capture.silence_reopens - reopens))
	check(_voice.is_available(), "without marking the microphone unavailable")
	_source.level = LOUD
	await seconds(0.3)
	check(capture.level > 0.0, "sound after the reopen reaches the meter (level %.3f)" % capture.level)
	reopens = capture.silence_reopens
	await seconds(VoiceConfig.SILENCE_REOPEN_MS / 1000.0 + 0.5)
	check(capture.silence_reopens == reopens, "a microphone with real sound is left alone")
	_source.level = 0.0
	await _client_frame()


func _test_speaker_setup() -> void:
	print("Speakers")
	var puppet := (load(PLAYER_SCENE) as PackedScene).instantiate() as Player
	puppet.name = str(PUPPET_ID)
	puppet.player_name = "Bob"
	puppet.set_owner_peer(PUPPET_ID)
	_world.get_node("Players").add_child(puppet)
	puppet.teleport(Transform3D(Basis(), _player.global_position + Vector3(3, 0, 0)))
	await _client_frame()
	var speaker := _voice.get_speaker(PUPPET_ID)
	check(speaker != null, "a speaker appears with a remote player")
	if speaker == null:
		return
	var service := _world.get_voice()
	check(speaker.get_parent() == puppet.get_voice_anchor(), "under the player's voice anchor")
	check(speaker.bus == AudioBuses.VOICE, "on the Voice bus")
	check(speaker.attenuation_model == VoiceConfig.ATTENUATION_MODEL and is_equal_approx(speaker.max_db, VoiceConfig.MAX_DB)
			and is_equal_approx(speaker.panning_strength, VoiceConfig.PANNING_STRENGTH), "attenuation from VoiceConfig")
	check(is_equal_approx(speaker.unit_size, service.get_min_distance())
			and is_equal_approx(speaker.max_distance, service.get_max_distance()), "distances from the service")
	service.set_hearing_distance(30.0)
	check(is_equal_approx(speaker.max_distance, 30.0), "and follows the server's hearing distance")
	service.set_hearing_distance(VoiceConfig.MAX_DISTANCE)

	# On the listen host the body is drawn by the top-level VisualRoot, away
	# from the simulated body: the voice must come from what is seen.
	var visual := puppet.get_node("VisualRoot") as Node3D
	check(visual.top_level, "listen host: the remote body is drawn top-level")
	visual.global_position = puppet.global_position + Vector3(0, 0, 6)
	await _client_frame()
	var offset := speaker.global_position - visual.global_position
	check(Vector2(offset.x, offset.z).length() < 0.5 and offset.y > 1.0 and offset.y < 2.0,
			"the voice is at the drawn body's mouth (offset %s)" % offset)
	visual.global_position = puppet.global_position
	check(not puppet.is_voice_indicator_shown(), "no talking icon yet")


func _feed(packets: Array[PackedByteArray], gap := 0.02) -> void:
	for packet in packets:
		_voice._on_voice_received(PUPPET_ID, VoicePacket.wrap_for_listener(PUPPET_ID, packet))
		if gap > 0.0:
			await seconds(gap)


## Waits until the puppet's speaker has played its spurt to the end (at
## most a second; the check after it then fails).
func _until_quiet() -> void:
	var speaker := _voice.get_speaker(PUPPET_ID)
	var start := Time.get_ticks_msec()
	while speaker != null and speaker.is_speaking() and Time.get_ticks_msec() - start < 1000:
		await get_tree().process_frame


## Feeds [param packets] as the speaker takes them (it never holds more
## than two waiting): the order the speaker sees is exactly the given one,
## whatever the headless audio clock does (the Dummy driver drains in coarse
## blocks and runs slower than the wall clock).
func _feed_paced(packets: Array[PackedByteArray]) -> void:
	var speaker := _voice.get_speaker(PUPPET_ID)
	for packet in packets:
		_voice._on_voice_received(PUPPET_ID, VoicePacket.wrap_for_listener(PUPPET_ID, packet))
		var waited := 0
		while speaker._pending.size() > 2 and waited < 200:
			await get_tree().process_frame
			waited += 1


func _test_playback(recorded: Array[PackedByteArray]) -> void:
	print("Playback")
	var speaker := _voice.get_speaker(PUPPET_ID)
	if speaker == null:
		return
	var puppet := _puppet()
	_speaking_events.clear()
	var audio := recorded.size() - 1
	await _feed(recorded.slice(0, 2))
	check(speaker.is_speaking() and _voice.is_peer_speaking(PUPPET_ID), "speaking from the first packet")
	check(_speaking_events == [[PUPPET_ID, true]], "speaking_changed(peer, true)")
	check(puppet.is_voice_indicator_shown(), "the microphone icon shows beside the name plate")
	var icon := puppet.get_node("NamePlate/VoiceIcon") as Sprite3D
	check(icon != null and icon.offset.x > 0.0 and icon.billboard == BaseMaterial3D.BILLBOARD_ENABLED,
			"a billboard icon right of the name, child of the plate (follows it)")
	await _feed_paced(recorded.slice(2))
	await _until_quiet()
	check(not speaker.is_speaking() and not puppet.is_voice_indicator_shown(), "the END ends it; icon hidden")
	check(_speaking_events.back() == [PUPPET_ID, false], "speaking_changed(peer, false)")
	check(speaker.packets_played == audio and speaker.decode_errors == 0,
			"every packet decoded once: %d of %d" % [speaker.packets_played, audio])
	check(speaker.frames_fec + speaker.frames_plc == 0 and speaker.packets_late == 0 and speaker.packets_dropped == 0,
			"nothing concealed, late or dropped")

	# Real time: a packet every 20 ms. The headless audio clock is slower than
	# the wall clock, so the speaker may skip a little to keep the delay down.
	var played := speaker.packets_played
	var dropped := speaker.packets_dropped
	await _feed(recorded)
	await _until_quiet()
	var skipped := speaker.packets_dropped - dropped
	check(not speaker.is_speaking() and speaker.packets_played - played + skipped == audio and speaker.packets_late == 0,
			"in real time every packet plays or is skipped to catch up: %d played, %d skipped, queue %d ms"
			% [speaker.packets_played - played, skipped, speaker._queue_ahead * 1000 / VoiceConfig.SAMPLE_RATE])


func _test_reorder_loss(recorded: Array[PackedByteArray]) -> void:
	print("Reordering, loss, duplicates")
	var speaker := _voice.get_speaker(PUPPET_ID)
	if speaker == null:
		return
	var audio := recorded.slice(0, recorded.size() - 1)
	var end: PackedByteArray = recorded.back()

	var swapped: Array[PackedByteArray] = []
	for i in range(0, audio.size() - 1, 2):
		swapped.append(audio[i + 1])
		swapped.append(audio[i])
	var played := speaker.packets_played
	var late := speaker.packets_late
	await _feed_paced(_then(swapped, end))
	await _until_quiet()
	check(speaker.packets_played - played == swapped.size() and speaker.packets_late == late,
			"pairs swapped in transit are put back in order: %d played" % (speaker.packets_played - played))

	var lossy: Array[PackedByteArray] = []
	var lost := 0
	for i in audio.size():
		if i % 5 == 3 and i < audio.size() - 1:
			lost += 1
		else:
			lossy.append(audio[i])
	var concealed := speaker.frames_fec + speaker.frames_plc
	played = speaker.packets_played
	await _feed_paced(_then(lossy, end))
	await _until_quiet()
	check(speaker.frames_fec + speaker.frames_plc - concealed == lost,
			"each of the %d lost packets is concealed (FEC %d, PLC %d in all)" % [lost, speaker.frames_fec, speaker.frames_plc])
	check(speaker.packets_played - played == lossy.size(), "the others play")

	# Three in a row lost: the one before the next packet from its FEC data,
	# the two before that by PLC.
	var burst := audio.slice(0, 20)
	burst.append_array(audio.slice(23))
	var fec := speaker.frames_fec
	var plc := speaker.frames_plc
	await _feed_paced(_then(burst, end))
	await _until_quiet()
	check(speaker.frames_fec - fec == 1 and speaker.frames_plc - plc == 2,
			"a burst of 3 lost: 1 FEC + 2 PLC (got %d + %d)" % [speaker.frames_fec - fec, speaker.frames_plc - plc])

	var twice: Array[PackedByteArray] = []
	for packet in audio.slice(0, 10):
		twice.append(packet)
		twice.append(packet)
	var repeats := speaker.packets_duplicate + speaker.packets_late
	var spurts := speaker.spurts
	played = speaker.packets_played
	await _feed_paced(_then(twice, _end_after(audio[9])))
	await _until_quiet()
	check(speaker.packets_duplicate + speaker.packets_late - repeats == 10 and speaker.packets_played - played == 10
			and speaker.spurts - spurts == 1, "duplicates are dropped; each packet plays once (%d played)"
			% (speaker.packets_played - played))

	# The speaker's sequence jumps far ahead (many packets lost): what is
	# here still plays, then a new spurt starts from the new packet.
	spurts = speaker.spurts
	played = speaker.packets_played
	await _feed_paced(audio.slice(0, 5))
	await _feed_paced(_then([], end))
	await _until_quiet()
	check(speaker.spurts - spurts == 2 and speaker.packets_played - played == 5,
			"a far jump plays out the spurt and starts a new one")

	# Late: a packet from before what has been played.
	await _feed(audio.slice(10, 15))
	late = speaker.packets_late
	await seconds(0.1)
	await _feed(_then([], audio[10]))
	check(speaker.packets_late == late + 1, "a packet older than what already played is late and dropped")
	await seconds(VoiceConfig.TALK_END_TIMEOUT_MS / 1000.0 + 0.2)
	check(not speaker.is_speaking(), "a spurt whose END was lost ends after TALK_END_TIMEOUT_MS")

	# A burst (a network hitch): never more than JITTER_MAX_FRAMES waiting.
	var dropped := speaker.packets_dropped
	await _feed(audio.slice(0, 30), 0.0)
	check(speaker._pending.size() <= VoiceConfig.JITTER_MAX_FRAMES, "the jitter buffer stays bounded")
	check(speaker.packets_dropped - dropped >= 30 - VoiceConfig.JITTER_MAX_FRAMES, "the oldest are dropped")
	await seconds(VoiceConfig.TALK_END_TIMEOUT_MS / 1000.0 + 0.2)


func _test_bad_packets(recorded: Array[PackedByteArray]) -> void:
	print("Malformed packets")
	var speaker := _voice.get_speaker(PUPPET_ID)
	if speaker == null:
		return
	var malformed := speaker.packets_malformed
	var good := recorded[0]
	var bad: Array[PackedByteArray] = [
		PackedByteArray(),
		PackedByteArray([0x10]),
		PackedByteArray([0x10, 1, 0]),  # no Opus and not an END
		PackedByteArray([0x20, 1, 0, 1, 2, 3]),  # wrong version
		PackedByteArray([0x1E, 1, 0, 1, 2, 3]),  # unknown flags
	]
	var oversized := good.duplicate()
	oversized.resize(VoiceConfig.MAX_PACKET_BYTES + 1)
	bad.append(oversized)
	for packet in bad:
		_voice._on_voice_received(PUPPET_ID, VoicePacket.wrap_for_listener(PUPPET_ID, packet))
	check(speaker.packets_malformed - malformed == bad.size() and not speaker.is_speaking(),
			"%d malformed packets dropped and counted" % bad.size())
	var refused := _voice.packets_refused
	_voice._on_voice_received(PUPPET_ID, VoicePacket.wrap_for_listener(PUPPET_ID + 1, good))
	_voice._on_voice_received(PUPPET_ID, PackedByteArray([1, 2]))
	_voice._on_voice_received(9999, VoicePacket.wrap_for_listener(9999, good))
	check(_voice.packets_refused - refused == 3, "wrong speaker id, too short, unknown player: refused")
	var errors := speaker.decode_errors
	var garbage := VoicePacket.make_header(VoicePacket.sequence(good))
	garbage.append_array(PackedByteArray([0xFF, 0xFE, 0x12, 0x33, 0x99, 0x00, 0x7F]))
	await _feed(_then([], garbage))
	await seconds(VoiceConfig.TALK_END_TIMEOUT_MS / 1000.0 + 0.2)
	check(speaker.decode_errors == errors + 1 and not speaker.is_speaking(),
			"well-formed garbage is handled by the decoder without crashing (%d errors)" % (speaker.decode_errors - errors))


func _test_peer_mute_volume(recorded: Array[PackedByteArray]) -> void:
	print("Per-player mute and volume")
	var speaker := _voice.get_speaker(PUPPET_ID)
	if speaker == null:
		return
	check(_voice.get_peer_volume(PUPPET_ID) == 1.0 and not _voice.is_peer_muted(PUPPET_ID), "defaults: volume 1, not muted")
	_voice.set_peer_volume(PUPPET_ID, 2.0)
	check(is_equal_approx(speaker.volume_db, linear_to_db(2.0)), "volume 2 is +6 dB")
	_voice.set_peer_volume(PUPPET_ID, 5.0)
	check(_voice.get_peer_volume(PUPPET_ID) == 2.0, "volume is clamped to 2")
	_voice.set_peer_volume(PUPPET_ID, 0.5)
	check(is_equal_approx(speaker.volume_db, linear_to_db(0.5)), "volume 0.5 is -6 dB")
	_voice.set_peer_volume(PUPPET_ID, 1.0)

	await _feed(recorded.slice(0, 6))
	check(speaker.is_speaking(), "talking")
	_voice.set_peer_muted(PUPPET_ID, true)
	check(not speaker.is_speaking() and not _puppet().is_voice_indicator_shown(), "muting silences them at once")
	var muted := speaker.packets_muted
	var played := speaker.packets_played
	await _feed(recorded.slice(6, 12))
	check(speaker.packets_muted - muted == 6 and speaker.packets_played == played and not speaker.is_speaking(),
			"a muted player's packets are dropped, nothing shows")
	_voice.set_peer_muted(PUPPET_ID, false)
	await _feed(recorded.slice(12, 16))
	check(speaker.is_speaking(), "unmuted: heard again")
	await seconds(VoiceConfig.TALK_END_TIMEOUT_MS / 1000.0 + 0.2)

	Settings.voice_enabled = false
	var received := speaker.packets_received
	await _feed(recorded.slice(16, 20))
	check(speaker.packets_received == received and not speaker.is_speaking(), "voice off: nothing is played")
	Settings.voice_enabled = true


func _test_commands() -> void:
	print("Chat commands")
	var chat := _world.get_chat()
	var replies: Array[String] = []
	var collect := func(message: ChatMessage) -> void: replies.append(message.text)
	chat.message_added.connect(collect)
	chat.submit("/mute bob")
	check(_voice.is_peer_muted(PUPPET_ID) and replies.back().contains("Bob muted"), "/mute bob (any case): %s" % replies.back())
	chat.submit("/mute Bob")
	check(replies.back().contains("already"), "muting twice says so")
	chat.submit("/voice")
	var status: String = replies.back()
	check(status.contains("push-to-talk") and status.contains("Muted players: Bob"), "/voice shows mode and who's muted:\n%s" % status)
	chat.submit("/unmute BOB")
	check(not _voice.is_peer_muted(PUPPET_ID) and replies.back().contains("Bob unmuted"), "/unmute BOB")
	chat.submit("/mute nobody here")
	check(replies.back().contains("no player called"), "an unknown name: %s" % replies.back())
	chat.submit("/mute tester")
	check(replies.back().contains("you"), "muting yourself is refused")
	chat.submit("/mute")
	check(replies.back().begins_with("Usage: /mute"), "no name: usage")
	chat.submit("/voice")
	check(replies.back().contains("Muted players: none"), "nobody muted")
	chat.message_added.disconnect(collect)


func _test_player_leaves(recorded: Array[PackedByteArray]) -> void:
	print("A player leaves mid-sentence")
	var speaker := _voice.get_speaker(PUPPET_ID)
	if speaker == null:
		return
	_speaking_events.clear()
	await _feed(recorded.slice(0, 8))
	check(speaker.is_speaking(), "talking")
	Network.player_left.emit(PUPPET_ID)
	await get_tree().process_frame
	await get_tree().process_frame
	check(_puppet() == null and not is_instance_valid(speaker), "their player and speaker are gone")
	check(_voice.get_speaker(PUPPET_ID) == null and not _voice.is_peer_speaking(PUPPET_ID), "the client forgot them")
	check(_speaking_events.back() == [PUPPET_ID, false], "speaking_changed(peer, false) was sent")
	var refused := _voice.packets_refused
	await _feed(recorded.slice(8, 10), 0.0)
	check(_voice.packets_refused - refused == 2, "late packets for them are refused quietly")


func _report_numbers(recorded: Array[PackedByteArray]) -> void:
	var capture := _voice.get_capture().get_stats()
	var bytes := 0
	var largest := 0
	for packet in recorded:
		bytes += packet.size()
		largest = maxi(largest, packet.size())
	var seconds_encoded: float = capture.frames_encoded * VoiceConfig.FRAME_MS / 1000.0
	var seconds_conditioned: float = capture.frames_conditioned * VoiceConfig.FRAME_MS / 1000.0
	var speaker_decode_usec := 0
	var speaker_frames := 0
	var speaker := _voice.get_speaker(PUPPET_ID)
	if speaker != null:
		speaker_decode_usec = speaker.decode_usec
		speaker_frames = speaker.packets_played + speaker.frames_fec + speaker.frames_plc
	print("  [numbers] packets: %d, average %.1f bytes, largest %d (header %d)" % [recorded.size(),
			float(bytes) / recorded.size(), largest, VoicePacket.HEADER_BYTES])
	print("  [numbers] conditioning: %.2f ms per second of audio; encoding: %.2f ms per second" % [
			capture.condition_usec / 1000.0 / maxf(seconds_conditioned, 0.001),
			capture.encode_usec / 1000.0 / maxf(seconds_encoded, 0.001)])
	if speaker_frames > 0:
		print("  [numbers] decoding: %.2f ms per second of audio" % (speaker_decode_usec / 1000.0
				/ (speaker_frames * VoiceConfig.FRAME_MS / 1000.0)))


func _near(a: Color, b: Color) -> bool:
	return absf(a.r - b.r) < 0.01 and absf(a.g - b.g) < 0.01 and absf(a.b - b.b) < 0.01 and absf(a.a - b.a) < 0.01


## The END packet that would follow [param packet].
func _end_after(packet: PackedByteArray) -> PackedByteArray:
	return VoicePacket.make_header(VoicePacket.sequence(packet) + 1, VoicePacket.FLAG_END)


## [param packets] followed by [param last].
func _then(packets: Array[PackedByteArray], last: PackedByteArray) -> Array[PackedByteArray]:
	var all := packets.duplicate()
	all.append(last)
	return all


func _all_valid(packets: Array[PackedByteArray]) -> bool:
	for packet in packets:
		if not VoicePacket.is_valid_client_packet(packet):
			return false
	return true


func _consecutive(packets: Array[PackedByteArray]) -> bool:
	for i in range(1, packets.size()):
		if VoicePacket.sequence_delta(VoicePacket.sequence(packets[i - 1]), VoicePacket.sequence(packets[i])) != 1:
			return false
	return true
