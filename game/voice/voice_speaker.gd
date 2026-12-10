class_name VoiceSpeaker
extends AudioStreamPlayer3D
## One remote player's voice, played from where their body is drawn: this
## node hangs under Player.get_voice_anchor() (the mouth), so it follows the
## drawn body on clients and on the listen host alike. Created and fed by
## VoiceClient.
##
## Packets arrive unordered, late, twice or not at all (unreliable ENet
## channel). A small jitter buffer keyed by sequence number puts them back in
## order:
##   - a talk spurt starts playing once JITTER_TARGET_FRAMES are buffered
##     (or its END arrived, or it waited long enough);
##   - packets are decoded into the playback just ahead of time, keeping about
##     JITTER_TARGET_FRAMES of sound queued, so a packet that is a little late
##     still finds its place. Each time the playback runs dry mid-spurt (late
##     packets, or an audio driver that takes sound in bigger blocks), one
##     more frame is kept queued, up to JITTER_MAX_FRAMES; each new spurt
##     gives one back, so the delay follows the conditions;
##   - a missing packet is given up on only when the playback is about to run
##     dry: the frame just before the next packet is rebuilt from that
##     packet's forward error correction data (FEC), earlier ones by Opus
##     packet loss concealment (PLC); a packet arriving after that is late and
##     dropped;
##   - never more than JITTER_MAX_FRAMES wait (oldest dropped), and a backlog
##     after a hitch is cut back so the delay doesn't stay;
##   - the spurt ends at its END packet, or TALK_END_TIMEOUT_MS after the last
##     packet if the END was lost.
## Each spurt is its own Opus playback (an "episode" in TwoVoIP terms): a
## fresh decoder, and the previous spurt's tail may still drain meanwhile
## (max_polyphony 2).
##
## TwoVoIP classes only through ClassDB and untyped variables (see
## VoiceCapture).

## A talk spurt started (first packet) or ended.
signal speaking_changed(speaking: bool)

## Opus decode modes of AudioStreamPlaybackOpus.push_opus_packet.
const DECODE_NORMAL := 0
const DECODE_FEC := 1
const DECODE_PLC := 2
## Sequence jump (in packets) beyond which a packet starts a new spurt
## instead of waiting for the ones in between.
const RESTART_DISTANCE := VoiceConfig.JITTER_MAX_FRAMES * 2
## A spurt that hasn't gathered JITTER_TARGET_FRAMES after this long starts
## playing anyway (a very short one, or heavy loss).
const START_WAIT_MS := VoiceConfig.JITTER_TARGET_FRAMES * VoiceConfig.FRAME_MS * 2
## Sound kept queued in the playback at first; more waits in the jitter
## buffer. Grows (see [member _queue_ahead]) up to the most.
const QUEUE_AHEAD_FRAMES := VoiceConfig.JITTER_TARGET_FRAMES * VoiceConfig.FRAME_SIZE
const MAX_QUEUE_AHEAD_FRAMES := VoiceConfig.JITTER_MAX_FRAMES * VoiceConfig.FRAME_SIZE
## A playback that got no sound for this long stops by itself (backstop; a
## spurt normally ends before).
const STALE_TIMEOUT_SEC := VoiceConfig.PLAYBACK_BUFFER_SEC + VoiceConfig.TALK_END_TIMEOUT_MS / 1000.0

## Peer id of the player whose voice this is.
var peer_id := 0
## Local mute: packets are dropped unplayed (and nothing shows as speaking).
var muted := false:
	set(value):
		if value != muted:
			muted = value
			if muted:
				stop_voice()
## 0..2 linear, on top of distance attenuation.
var volume := 1.0:
	set(value):
		volume = clampf(value, 0.0, 2.0)
		volume_db = linear_to_db(volume) if volume > 0.0 else -80.0

## Counters for diagnostics and tests.
var packets_received := 0
var packets_played := 0
var packets_late := 0
var packets_duplicate := 0
var packets_dropped := 0
var packets_malformed := 0
var packets_muted := 0
var frames_fec := 0
var frames_plc := 0
var decode_errors := 0
var spurts := 0
var decode_usec := 0

## Client packets (VoicePacket format) waiting, by sequence number.
var _pending: Dictionary[int, PackedByteArray] = {}
var _speaking := false
var _started := false
var _next_seq := 0
var _spurt_start_ms := 0
var _last_packet_ms := 0
## This spurt's AudioStreamPlaybackOpus (null between spurts).
var _playback: Variant = null
## Sound kept queued (samples): enough for this machine's audio driver.
var _queue_ahead := QUEUE_AHEAD_FRAMES
## The playback's underflow count when last looked at.
var _underflow_seen := 0
var _codec_ok := ClassDB.class_exists(&"AudioStreamOpus")


func _ready() -> void:
	bus = AudioBuses.VOICE
	attenuation_model = VoiceConfig.ATTENUATION_MODEL
	max_db = VoiceConfig.MAX_DB
	panning_strength = VoiceConfig.PANNING_STRENGTH
	max_polyphony = 2
	if _codec_ok:
		stream = ClassDB.instantiate(&"AudioStreamOpus")
	set_process(false)


## Hearing distances (the server's, VoiceService): full volume within
## [param min_distance], silent at [param max_distance]. Between them the
## inverse-distance falloff is multiplied by Godot's linear fade
## (1 - distance / max_distance), so the edge has no audible step.
func configure(min_distance: float, max_distance: float) -> void:
	unit_size = min_distance
	self.max_distance = max_distance


func is_speaking() -> bool:
	return _speaking


## Takes a packet in the server's format (speaker id, then the client
## packet). Anything malformed is counted and dropped.
func receive(packet: PackedByteArray) -> void:
	packets_received += 1
	var client := packet.slice(VoicePacket.SPEAKER_BYTES) if packet.size() > VoicePacket.SPEAKER_BYTES \
			else PackedByteArray()
	if not VoicePacket.is_valid_client_packet(client):
		packets_malformed += 1
		VoiceLog.note("malformed_%d" % peer_id, "dropped a malformed voice packet from peer %d" % peer_id)
		return
	if muted or not _codec_ok or not is_inside_tree():
		packets_muted += 1
		return
	var sequence := VoicePacket.sequence(client)
	_last_packet_ms = Time.get_ticks_msec()
	if not _speaking:
		_begin_spurt(sequence)
	var delta := VoicePacket.sequence_delta(_next_seq, sequence)
	if delta < 0 and not _started and -delta < VoiceConfig.JITTER_MAX_FRAMES:
		_next_seq = sequence  # the spurt's start arrived out of order
	elif delta < 0:
		packets_late += 1
		return
	elif delta > RESTART_DISTANCE:
		if _started:
			_feed(true)  # what is here still plays
		_finish_spurt()
		_begin_spurt(sequence)
	if _pending.has(sequence):
		packets_duplicate += 1
		return
	_pending[sequence] = client
	_trim()


## Stops at once: nothing more is played of the current spurt.
func stop_voice() -> void:
	stop()
	_playback = null
	_pending.clear()
	_started = false
	_set_speaking(false)


func _process(_delta: float) -> void:
	if not _speaking:
		set_process(false)
		return
	if not _started:
		if _pending.size() < VoiceConfig.JITTER_TARGET_FRAMES and not _end_pending() \
				and Time.get_ticks_msec() - _spurt_start_ms < START_WAIT_MS:
			return
		if not _start_playback():
			stop_voice()
			return
	_feed(false)
	if _speaking and Time.get_ticks_msec() - _last_packet_ms > VoiceConfig.TALK_END_TIMEOUT_MS:
		_feed(true)  # the END was lost: play what is left, then end
		_finish_spurt()


func _begin_spurt(sequence: int) -> void:
	_next_seq = sequence
	_queue_ahead = maxi(QUEUE_AHEAD_FRAMES, _queue_ahead - VoiceConfig.FRAME_SIZE)
	_spurt_start_ms = Time.get_ticks_msec()
	_started = false
	spurts += 1
	_set_speaking(true)
	set_process(true)


## Starts this spurt's own playback (the previous one may still drain).
func _start_playback() -> bool:
	play()
	_playback = get_stream_playback()
	if _playback == null:
		return false
	var error: Error = _playback.initialize(VoiceConfig.SAMPLE_RATE, VoiceConfig.CHANNELS,
			VoiceConfig.FRAME_SIZE, VoiceConfig.PLAYBACK_BUFFER_SEC, STALE_TIMEOUT_SEC)
	if error != OK:
		VoiceLog.note("playback", "could not start voice playback (%s)" % error_string(error))
		_playback = null
		return false
	_started = true
	_underflow_seen = 0
	return true


## Decodes waiting packets in order while the playback needs sound.
## [param drain]: play everything left (the spurt is ending), concealing gaps.
func _feed(drain: bool) -> void:
	if not _started:
		return
	_adapt_queue()
	while _started and not _pending.is_empty():
		var queued: int = _playback.queue_length_frames()
		if not drain and queued >= _queue_ahead:
			break
		if _playback.available_space_frames() < VoiceConfig.FRAME_SIZE:
			break
		if _pending.has(_next_seq):
			var packet: PackedByteArray = _pending[_next_seq]
			_pending.erase(_next_seq)
			_next_seq = (_next_seq + 1) % VoicePacket.SEQUENCE_MODULO
			_play(packet)
		elif drain or queued <= VoiceConfig.FRAME_SIZE:
			_conceal_gap()  # about to run dry: the missing packet is lost
		else:
			break  # still time for the missing packet to arrive
	_catch_up()


func _play(packet: PackedByteArray) -> void:
	if VoicePacket.has_audio(packet):
		_decode(packet, DECODE_NORMAL)
		packets_played += 1
	if VoicePacket.is_end(packet):
		_finish_spurt(true)


## Fills the frames missing before the next packet that did arrive: the one
## right before it from its FEC data, older ones by PLC.
func _conceal_gap() -> void:
	var next := _oldest_pending()
	var missing := VoicePacket.sequence_delta(_next_seq, next)
	var packet: PackedByteArray = _pending[next]
	for i in missing:
		if _playback.available_space_frames() < VoiceConfig.FRAME_SIZE:
			break
		if not VoicePacket.has_audio(packet):
			_playback.push_silence(VoiceConfig.FRAME_SIZE)
		elif i == missing - 1:
			_decode(packet, DECODE_FEC)
			frames_fec += 1
		else:
			_decode(packet, DECODE_PLC)
			frames_plc += 1
	_next_seq = next


func _decode(packet: PackedByteArray, mode: int) -> void:
	var start := Time.get_ticks_usec()
	var decoded: int = _playback.push_opus_packet(packet, VoicePacket.opus_offset(), mode)
	decode_usec += Time.get_ticks_usec() - start
	if decoded < 0:
		decode_errors += 1
		VoiceLog.note("decode_%d" % peer_id, "could not decode voice from peer %d (Opus error %d)" % [peer_id, decoded])


## The playback ran out of sound mid-spurt: keep one frame more queued
## from now on.
func _adapt_queue() -> void:
	var underflow: int = _playback.get_underflow_frames()
	if underflow > _underflow_seen:
		_queue_ahead = mini(_queue_ahead + VoiceConfig.FRAME_SIZE, MAX_QUEUE_AHEAD_FRAMES)
	_underflow_seen = underflow


## Bounds the jitter buffer: beyond JITTER_MAX_FRAMES the oldest go.
func _trim() -> void:
	while _pending.size() > VoiceConfig.JITTER_MAX_FRAMES:
		_drop_oldest()


## After a hitch (a burst of packets at once), sound would play late for the
## rest of the spurt; skip back to the target instead (one short skip).
func _catch_up() -> void:
	if not _started or _pending.size() <= VoiceConfig.JITTER_TARGET_FRAMES * 2:
		return
	while _pending.size() > VoiceConfig.JITTER_TARGET_FRAMES:
		_drop_oldest()


func _drop_oldest() -> void:
	var oldest := _oldest_pending()
	_pending.erase(oldest)
	packets_dropped += 1
	_next_seq = (oldest + 1) % VoicePacket.SEQUENCE_MODULO


func _oldest_pending() -> int:
	var oldest := -1
	var oldest_delta := VoicePacket.SEQUENCE_MODULO
	for sequence: int in _pending:
		var delta := VoicePacket.sequence_delta(_next_seq, sequence)
		if delta < oldest_delta:
			oldest_delta = delta
			oldest = sequence
	return oldest


func _end_pending() -> bool:
	for packet: PackedByteArray in _pending.values():
		if VoicePacket.is_end(packet):
			return true
	return false


## Lets the playback drain what it has and stop; the next packet starts a
## new spurt. [param keep_next]: packets already here after the END belong
## to the speaker's next spurt (they started again at once); it begins now.
func _finish_spurt(keep_next := false) -> void:
	if _playback != null:
		_playback.finish_episode()
	_playback = null
	_started = false
	if keep_next and not _pending.is_empty():
		_begin_spurt(_oldest_pending())
		return
	_pending.clear()
	_set_speaking(false)


func _set_speaking(speaking: bool) -> void:
	if speaking != _speaking:
		_speaking = speaking
		speaking_changed.emit(speaking)
