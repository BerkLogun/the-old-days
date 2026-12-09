class_name VoiceClient
extends Node
## This machine's side of proximity voice chat (docs/VOICE.md, "VoiceClient"):
## the microphone (VoiceCapture), one VoiceSpeaker per remote player,
## per-player mute and volume, and the /mute, /unmute and /voice commands.
## Created by Main as a child of the World on clients and the listen host,
## never on a dedicated server; it talks to the network only through the
## World's VoiceService.
##
## Follows Settings live (Settings.changed): voice on/off, mode, push-to-talk
## key, input device, mic gain, open-mic sensitivity. No restart, no
## reconnect. Voice off means: microphone closed, nothing sent, the server
## told to send us nothing (VoiceService.set_receiving), speakers silent.
##
## Push-to-talk counts only while the local player's PlayerInput is enabled,
## so typing in the chat or sitting in the pause menu never transmits.
## The local player never hears their own microphone: the server never sends
## a speaker their own voice, and nothing here plays it back.

## Enabled / mode / transmitting / mic muted / availability changed.
signal state_changed
## A remote player started or stopped being heard (only while their voice
## actually arrives and plays here).
signal speaking_changed(peer_id: int, speaking: bool)

const MAX_PEER_VOLUME := 2.0
const NO_INPUT_TEXT := "No microphone input. Check the input device and microphone permission."
const OPEN_FAILED_TEXT := "The microphone could not be opened."
const NO_DEVICE_TEXT := "No audio device: the microphone is off."

var _service: VoiceService
var _world: World
var _capture := VoiceCapture.new()
var _codec_error := "Voice chat is not set up."
var _speakers: Dictionary[int, VoiceSpeaker] = {}
## Local choices per remote player (kept while they are in the session).
var _muted_peers: Dictionary[int, bool] = {}
var _peer_volumes: Dictionary[int, float] = {}
var _mic_muted := false
var _monitoring := false
var _mode := Settings.voice_mode
## What state_changed last reported (see _state_key).
var _reported_state: Array = []
var _commands: Array[String] = []
## Packets from the network that could not be used (bad speaker id, no
## such player).
var packets_refused := 0


func _ready() -> void:
	set_process(false)  # until setup()


## Starts voice chat with the World's [param service]. Call once, after
## adding this node to the World.
func setup(service: VoiceService) -> void:
	if Network.is_dedicated_server():
		push_error("VoiceClient on a dedicated server; it plays and records nothing there.")
		set_process(false)
		return
	_service = service
	_world = service.get_parent() as World
	_codec_error = _capture.setup(VoiceInputSource.new())
	if _codec_error.is_empty() and not ClassDB.class_exists(&"AudioStreamOpus"):
		_codec_error = "Voice chat is not included in this build."
	if not _codec_error.is_empty():
		VoiceLog.note("codec", "voice chat unavailable: %s" % _codec_error)
	_capture.packet_ready.connect(_service.send_voice)
	_service.voice_received.connect(_on_voice_received)
	_service.config_changed.connect(_on_config_changed)
	Settings.changed.connect(_apply_settings)
	Network.player_left.connect(_on_player_left)
	var players := _world.get_node("Players")
	players.child_entered_tree.connect(_on_player_entered)
	for player in players.get_children():
		_on_player_entered(player)
	_register_commands()
	_apply_settings()


func _exit_tree() -> void:
	_capture.set_active(false)
	if _world != null and is_instance_valid(_world.get_chat()):
		for command_name in _commands:
			_world.get_chat().commands.unregister(command_name)
	_commands.clear()


## Codec and microphone usable.
func is_available() -> bool:
	return get_unavailable_reason().is_empty()


## "" when available; otherwise text for the player.
func get_unavailable_reason() -> String:
	if not _codec_error.is_empty():
		return _codec_error
	if _capture.no_device:
		return NO_DEVICE_TEXT
	if _capture.open_failed:
		return OPEN_FAILED_TEXT
	if _capture.no_input:
		return NO_INPUT_TEXT
	return ""


func is_transmitting() -> bool:
	return _capture.is_transmitting()


func is_mic_muted() -> bool:
	return _mic_muted


## Local microphone mute (not saved). Stops sending at once.
func set_mic_muted(muted: bool) -> void:
	if muted == _mic_muted:
		return
	_mic_muted = muted
	if muted:
		_capture.may_send = false
		_capture.end_spurt()
	_update_capture()
	_report_state()


## 0..1 linear peak of the latest microphone chunk after gain.
func get_input_level() -> float:
	return _capture.level if _capture.active else 0.0


## 0..1 linear level the open-mic gate opens at.
func get_activation_level() -> float:
	return _capture.threshold


## Keeps the microphone open for the settings meter without sending.
func set_monitoring(enabled: bool) -> void:
	if enabled != _monitoring:
		_monitoring = enabled
		_update_capture()
		_report_state()


func is_monitoring() -> bool:
	return _monitoring


## Whether the microphone is open right now.
func is_mic_active() -> bool:
	return _capture.active


func is_peer_speaking(peer_id: int) -> bool:
	var speaker := _speaker(peer_id)
	return speaker != null and speaker.is_speaking()


func is_peer_muted(peer_id: int) -> bool:
	return _muted_peers.has(peer_id)


## Local only; never sent anywhere. A muted player's voice is dropped here.
func set_peer_muted(peer_id: int, muted: bool) -> void:
	if muted:
		_muted_peers[peer_id] = true
	else:
		_muted_peers.erase(peer_id)
	var speaker := _speaker(peer_id)
	if speaker != null:
		speaker.muted = muted


## 0..2 linear, default 1.
func get_peer_volume(peer_id: int) -> float:
	return _peer_volumes.get(peer_id, 1.0)


func set_peer_volume(peer_id: int, volume: float) -> void:
	volume = clampf(volume, 0.0, MAX_PEER_VOLUME)
	if is_equal_approx(volume, 1.0):
		_peer_volumes.erase(peer_id)
	else:
		_peer_volumes[peer_id] = volume
	var speaker := _speaker(peer_id)
	if speaker != null:
		speaker.volume = volume


## The speaker playing [param peer_id]'s voice (null if none yet). For
## tests and diagnostics.
func get_speaker(peer_id: int) -> VoiceSpeaker:
	return _speaker(peer_id)


## The microphone side (stats, tests).
func get_capture() -> VoiceCapture:
	return _capture


## Replaces the microphone with [param source] (tests: headless runs have no
## microphone).
func set_input_source(source: VoiceInputSource) -> void:
	_capture.set_source(source)


func _process(_delta: float) -> void:
	_update_capture()
	_capture.process()
	_report_state()


# --- Microphone -----------------------------------------------------------------

## Opens the microphone only while it may be needed: voice on and (in a
## session, or the settings meter is showing it); never while muted unless
## the meter wants it. Says whether sending is allowed and whether the
## push-to-talk key counts.
func _update_capture() -> void:
	var usable := _codec_error.is_empty() and Settings.voice_enabled
	var in_session := Network.is_in_session()
	_capture.mode = Settings.voice_mode
	_capture.may_send = usable and in_session and not _mic_muted
	_capture.push_to_talk_held = _is_push_to_talk_held()
	_capture.set_active(usable and ((in_session and not _mic_muted) or _monitoring))


func _is_push_to_talk_held() -> bool:
	if Settings.voice_mode != Settings.VoiceMode.PUSH_TO_TALK \
			or not InputMap.has_action(Settings.PUSH_TO_TALK_ACTION) \
			or not Input.is_action_pressed(Settings.PUSH_TO_TALK_ACTION):
		return false
	var player := _world.get_local_player() if _world != null else null
	var input := player.get_input() if player != null else null
	return input != null and input.enabled


## Takes every voice setting at once (Settings.changed).
func _apply_settings() -> void:
	if Settings.voice_mode != _mode:
		_mode = Settings.voice_mode
		_capture.end_spurt()  # a spurt never carries over into the other mode
	_capture.set_device(Settings.get_available_input_device())
	_capture.set_gain(Settings.mic_gain)
	_capture.set_sensitivity(Settings.voice_activation_sensitivity)
	var enabled := Settings.voice_enabled and _codec_error.is_empty()
	_service.set_receiving(Settings.voice_enabled)
	if not enabled:
		for speaker in _speakers.values():
			speaker.stop_voice()
	_update_capture()
	set_process(enabled)
	_report_state()


## Emits state_changed when anything the HUD or the menu shows changed.
func _report_state() -> void:
	var state := [Settings.voice_enabled, Settings.voice_mode, Settings.push_to_talk_keycode,
			is_transmitting(), _mic_muted, _capture.active, get_unavailable_reason()]
	if state != _reported_state:
		_reported_state = state
		state_changed.emit()


# --- Speakers -------------------------------------------------------------------

func _on_voice_received(speaker_id: int, packet: PackedByteArray) -> void:
	if not Settings.voice_enabled or not _codec_error.is_empty():
		return
	if packet.size() < VoicePacket.SPEAKER_BYTES or packet.decode_u32(0) != speaker_id:
		packets_refused += 1
		VoiceLog.note("speaker_id", "dropped a voice packet with a wrong speaker id")
		return
	var speaker := _speaker(speaker_id)
	if speaker == null:
		speaker = _add_speaker(speaker_id)
	if speaker == null:
		packets_refused += 1
		VoiceLog.note("no_player", "dropped voice from peer %d: no such player here" % speaker_id)
		return
	speaker.receive(packet)


func _on_player_entered(node: Node) -> void:
	var player := node as Player
	if player != null and not player.is_multiplayer_authority():
		# After its _ready: the voice anchor is part of the drawn body.
		_add_speaker.call_deferred(player.get_multiplayer_authority())


## A VoiceSpeaker under [param peer_id]'s voice anchor, set up with the
## distances and this player's mute and volume. Null for the local player or
## one that isn't drawn here.
func _add_speaker(peer_id: int) -> VoiceSpeaker:
	var existing := _speaker(peer_id)
	if existing != null:
		return existing
	var player := _player(peer_id)
	if player == null or player.is_local() or not player.is_node_ready():
		return null
	var anchor := player.get_voice_anchor()
	if anchor == null:
		return null
	var speaker := VoiceSpeaker.new()
	speaker.name = "VoiceSpeaker"
	speaker.peer_id = peer_id
	anchor.add_child(speaker)
	speaker.configure(_service.get_min_distance(), _service.get_max_distance())
	speaker.muted = is_peer_muted(peer_id)
	speaker.volume = get_peer_volume(peer_id)
	speaker.speaking_changed.connect(_on_speaker_speaking.bind(peer_id))
	speaker.tree_exiting.connect(_on_speaker_removed.bind(peer_id, speaker))
	_speakers[peer_id] = speaker
	return speaker


func _speaker(peer_id: int) -> VoiceSpeaker:
	var speaker: VoiceSpeaker = _speakers.get(peer_id)
	if speaker != null and is_instance_valid(speaker) and not speaker.is_queued_for_deletion():
		return speaker
	return null


func _player(peer_id: int) -> Player:
	var player := _world.get_node_or_null("Players/%d" % peer_id) as Player
	return player if player != null and not player.is_queued_for_deletion() else null


func _on_speaker_speaking(speaking: bool, peer_id: int) -> void:
	var player := _player(peer_id)
	if player != null:
		player.set_voice_indicator(speaking)
	speaking_changed.emit(peer_id, speaking)


## The player's body went away (left, or despawned): forget its speaker.
func _on_speaker_removed(peer_id: int, speaker: VoiceSpeaker) -> void:
	if _speakers.get(peer_id) != speaker:
		return
	_speakers.erase(peer_id)
	if speaker.is_speaking():
		speaking_changed.emit(peer_id, false)


func _on_player_left(peer_id: int) -> void:
	var speaker := _speaker(peer_id)
	if speaker != null:
		speaker.stop_voice()
		speaker.queue_free()
	_muted_peers.erase(peer_id)
	_peer_volumes.erase(peer_id)


func _on_config_changed() -> void:
	for speaker in _speakers.values():
		if is_instance_valid(speaker):
			speaker.configure(_service.get_min_distance(), _service.get_max_distance())


# --- Chat commands --------------------------------------------------------------

func _register_commands() -> void:
	var chat := _world.get_chat()
	if chat == null:
		return
	for command: ChatCommand in [
			ChatCommand.new("mute", "Mutes a player's voice for you only.", _mute_command,
					"/mute <player>").takes_args(1, -1),
			ChatCommand.new("unmute", "Unmutes a player's voice.", _unmute_command,
					"/unmute <player>").takes_args(1, -1),
			ChatCommand.new("voice", "Shows your voice chat status.", _voice_command)]:
		if chat.commands.register(command):
			_commands.append(command.name)


func _mute_command(call: ChatCommand.Call) -> ChatCommand.Result:
	return _set_muted_by_name(call.raw_args, true)


func _unmute_command(call: ChatCommand.Call) -> ChatCommand.Result:
	return _set_muted_by_name(call.raw_args, false)


func _set_muted_by_name(wanted: String, muted: bool) -> ChatCommand.Result:
	var peer_id := _find_player(wanted)
	if peer_id == 0:
		return ChatCommand.error("There is no player called \"%s\"." % wanted)
	if peer_id == multiplayer.get_unique_id():
		return ChatCommand.error("That is you. Use the microphone mute instead.")
	var player_name := _name_of(peer_id)
	if muted == is_peer_muted(peer_id):
		return ChatCommand.ok("%s is already %s." % [player_name, "muted" if muted else "not muted"])
	set_peer_muted(peer_id, muted)
	return ChatCommand.ok("%s %s (only for you)." % [player_name, "muted" if muted else "unmuted"])


func _voice_command(_call: ChatCommand.Call) -> ChatCommand.Result:
	var lines := PackedStringArray()
	if not Settings.voice_enabled:
		lines.append("Voice chat: off.")
	elif Settings.voice_mode == Settings.VoiceMode.PUSH_TO_TALK:
		lines.append("Voice chat: on, push-to-talk (hold %s)." % PlayerInput.key_label(Settings.PUSH_TO_TALK_ACTION))
	else:
		lines.append("Voice chat: on, open mic.")
	lines.append("Microphone: %s" % _mic_state_text())
	var muted_names := PackedStringArray()
	for peer_id: int in _muted_peers:
		muted_names.append(_name_of(peer_id))
	lines.append("Muted players: %s." % (", ".join(muted_names) if not muted_names.is_empty() else "none"))
	return ChatCommand.ok("\n".join(lines))


func _mic_state_text() -> String:
	if not get_unavailable_reason().is_empty():
		return "unavailable. %s" % get_unavailable_reason()
	if _mic_muted:
		return "muted."
	if is_transmitting():
		return "sending."
	if _capture.active:
		return "on (%s)." % Settings.get_available_input_device()
	return "off."


## The peer id of the player called [param wanted] (ignoring case), 0 if
## nobody is: the roster first, then the players drawn here.
func _find_player(wanted: String) -> int:
	var key := wanted.strip_edges().to_lower()
	for peer_id in Network.get_player_ids():
		if Network.get_player_name(peer_id).to_lower() == key:
			return peer_id
	for node in _world.get_node("Players").get_children():
		var player := node as Player
		if player != null and player.player_name.to_lower() == key:
			return player.get_multiplayer_authority()
	return 0


func _name_of(peer_id: int) -> String:
	var roster_name := Network.get_player_name(peer_id)
	if not roster_name.is_empty():
		return roster_name
	var player := _player(peer_id)
	return player.player_name if player != null else "Player %d" % peer_id
