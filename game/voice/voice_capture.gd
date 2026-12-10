class_name VoiceCapture
extends RefCounted
## This machine's microphone -> Opus packets (see docs/VOICE.md). Owned and
## driven by VoiceClient, which decides when the microphone is open
## ([method set_active]) and whether sending is allowed (the fields below);
## this class does the audio and the gate.
##
##   source (microphone)  get_frames, at most a few chunks per frame, stale
##                        backlog thrown away
##   conditioner          resample to 48 kHz mono, gain, light denoise; its
##                        peak is the level (meter, open-mic gate)
##   gate                 push-to-talk held, or open mic: level above the
##                        threshold, plus hang and pre-roll
##   encoder              Opus, header (VoicePacket) as prefix -> packet_ready
##
## TwoVoIP classes are reached only through ClassDB and untyped variables:
## the dedicated server export leaves the extension out, and this script must
## still parse there (it is never run there).

## A packet to send (VoicePacket client format), in sending order.
signal packet_ready(packet: PackedByteArray)

## How the gate opens (Settings.VoiceMode).
var mode := Settings.VoiceMode.PUSH_TO_TALK
## Push-to-talk: the key is held (and the player's input is enabled).
var push_to_talk_held := false
## Sending allowed at all: voice on, in a session, microphone not muted.
## Off: the level is still measured (settings meter), nothing is sent.
var may_send := false

## Whether the microphone is open.
var active := false
## The microphone could not be opened, or delivers nothing.
var open_failed := false
var no_input := false
## No audio device on this machine at all (see
## VoiceInputSource.has_audio_device): nothing is opened or retried.
var no_device := false
## How long to wait before the next reopen of a silent microphone (grows).
var _reopen_delay_ms := VoiceConfig.REOPEN_EVERY_MS
## Linear peak (0..1) of the latest conditioned chunk; 0 while closed.
var level := 0.0
## Linear peak the open-mic gate opens at.
var threshold := db_to_linear(VoiceConfig.VAD_MIN_DB)

## Counters for diagnostics and tests.
var packets_sent := 0
var bytes_sent := 0
var end_packets_sent := 0
var preroll_frames_sent := 0
var stale_frames_dropped := 0
var encode_failures := 0
var frames_conditioned := 0
var frames_encoded := 0
var condition_usec := 0
var encode_usec := 0
## Times a digitally silent microphone was reopened (see _check_silence).
var silence_reopens := 0

var _source: VoiceInputSource
var _conditioner: Variant = null
var _encoder: Variant = null
var _conditioner_rate := 0
var _input_chunk := 0
var _device := VoiceInputSource.DEFAULT_DEVICE
var _gain := 1.0
var _transmitting := false
var _sequence := 0
## Open mic: chunks still sent after the level dropped below the threshold.
var _hang_left := 0
## Open mic: the latest conditioned chunks while closed (oldest first).
var _preroll: Array[PackedVector2Array] = []
var _last_input_ms := 0
var _last_open_ms := 0
## Last time a frame held anything but exact zeros (see _check_silence).
var _last_sound_ms := 0
## How long to wait before the next reopen of a digitally silent microphone.
var _silence_reopen_delay_ms := VoiceConfig.REOPEN_EVERY_MS
var _empty := PackedVector2Array()


## Creates the conditioner and encoder for [param source]. Returns "" or why
## voice can't work (shown to the player).
func setup(source: VoiceInputSource) -> String:
	_source = source
	for class_name_needed: StringName in [&"TwoVoipConditioner", &"TwoVoipOpusEncoder"]:
		if not ClassDB.class_exists(class_name_needed):
			return "Voice chat is not included in this build."
	_encoder = ClassDB.instantiate(&"TwoVoipOpusEncoder")
	if _encoder.initialize(VoiceConfig.SAMPLE_RATE, VoiceConfig.CHANNELS, VoiceConfig.FRAME_SIZE) != OK:
		_encoder = null
		return "The voice encoder could not be started."
	_encoder.set_bitrate(VoiceConfig.BITRATE)
	_encoder.set_complexity(VoiceConfig.COMPLEXITY)
	_encoder.set_inband_perc(VoiceConfig.EXPECTED_LOSS_PERCENT)
	if not _make_conditioner():
		return "The microphone processing could not be started."
	return ""


## Swaps the sound source (tests). Closes the old one first.
func set_source(source: VoiceInputSource) -> void:
	var was_active := active
	set_active(false)
	_source = source
	set_active(was_active)


## Opens or closes the microphone. Closing ends a talk spurt first.
func set_active(on: bool) -> void:
	if _source == null or _encoder == null or on == active:
		return
	if not on:
		end_spurt()
		_source.set_active(false)
		active = false
		level = 0.0
		open_failed = false
		no_input = false
		no_device = false
		_preroll.clear()
		return
	active = true
	_open()


## The microphone to use (an AudioServer device name; unknown = default).
## Takes effect at once if it is open.
func set_device(device: String) -> void:
	if device == _device:
		return
	_device = device
	if active:
		_source.set_device(_device)


func set_gain(gain: float) -> void:
	_gain = gain
	if _conditioner != null:
		_conditioner.set_gain(gain)


## Open-mic sensitivity 0..1 (Settings.voice_activation_sensitivity): higher
## opens at quieter sound.
func set_sensitivity(sensitivity: float) -> void:
	threshold = db_to_linear(lerpf(VoiceConfig.VAD_MAX_DB, VoiceConfig.VAD_MIN_DB, clampf(sensitivity, 0.0, 1.0)))


func is_transmitting() -> bool:
	return _transmitting


## Ends the current talk spurt now (sends the END packet) and forgets the
## open-mic state, e.g. when the mode changes.
func end_spurt() -> void:
	_hang_left = 0
	_preroll.clear()
	if not _transmitting:
		return
	_transmitting = false
	var packet := VoicePacket.make_header(_sequence, VoicePacket.FLAG_END)
	_sequence = (_sequence + 1) % VoicePacket.SEQUENCE_MODULO
	end_packets_sent += 1
	_send(packet)


## Reads what the microphone recorded since last time and sends what the
## gate lets through. Call once per frame.
func process() -> void:
	if not active:
		return
	if _transmitting and not _gate_may_stay_open():
		end_spurt()
	var available := _source.get_frames_available()
	_check_input(available)
	if available <= 0:
		return
	if available > _max_backlog_frames():
		_drop_stale(available)
	# Bounded: at most the backlog limit per frame, so a slow frame never
	# turns into a long one.
	var chunks := ceili(float(_max_backlog_frames()) / _input_chunk)
	while chunks > 0 and _source.get_frames_available() >= _input_chunk:
		chunks -= 1
		var frames := _source.take_frames(_input_chunk)
		_note_sound(frames)
		_process_chunk(frames)
	_check_silence()


## Encode/decode cost and sizes so far (tests, diagnostics).
func get_stats() -> Dictionary:
	return {"packets": packets_sent, "bytes": bytes_sent, "end_packets": end_packets_sent,
			"preroll_frames": preroll_frames_sent, "stale_frames": stale_frames_dropped,
			"encode_failures": encode_failures, "frames_conditioned": frames_conditioned,
			"frames_encoded": frames_encoded, "condition_usec": condition_usec,
			"encode_usec": encode_usec}


# --- Microphone ---------------------------------------------------------------

func _open() -> void:
	var now := Time.get_ticks_msec()
	_last_open_ms = now
	_last_input_ms = now
	_last_sound_ms = now
	no_device = not _source.has_audio_device()
	if no_device:
		open_failed = true
		VoiceLog.note("no_device", "no audio device (driver %s): the microphone stays off" % AudioServer.get_driver_name())
		return
	_source.set_device(_device)
	var error := _source.set_active(true)
	open_failed = error != OK
	if open_failed:
		VoiceLog.note("open", "could not open the microphone \"%s\" (%s)" % [_device, error_string(error)])
	no_input = false
	if int(_source.get_mix_rate()) != _conditioner_rate:
		_make_conditioner()
	elif _conditioner != null:
		_conditioner.reset()


## Notices a microphone that delivers nothing (missing, unplugged, or no
## permission) and keeps trying it again, cheaply: after REOPEN_EVERY_MS,
## then twice as long after each failed try, up to REOPEN_MAX_MS (opening a
## device can take a moment on some systems, so a missing one must not cost
## a hitch every few seconds). Without any audio device it never retries.
func _check_input(available: int) -> void:
	if no_device:
		return
	var now := Time.get_ticks_msec()
	if available > 0:
		_last_input_ms = now
		no_input = false
		_reopen_delay_ms = VoiceConfig.REOPEN_EVERY_MS
		return
	if now - _last_input_ms < VoiceConfig.NO_INPUT_TIMEOUT_MS:
		return
	if not no_input:
		no_input = true
		VoiceLog.note("no_input", "no input from the microphone \"%s\" for %d ms" % [_device, VoiceConfig.NO_INPUT_TIMEOUT_MS])
	if now - _last_open_ms >= _reopen_delay_ms:
		_reopen_delay_ms = mini(_reopen_delay_ms * 2, VoiceConfig.REOPEN_MAX_MS)
		_source.set_active(false)
		_open()
		no_input = true  # until a frame actually arrives


## Remembers when the microphone last gave real sound. A real microphone's
## noise floor is never exactly zero; only a stream that carries no sound at
## all is.
func _note_sound(frames: PackedVector2Array) -> void:
	for frame in frames:
		if frame.x != 0.0 or frame.y != 0.0:
			_last_sound_ms = Time.get_ticks_msec()
			_silence_reopen_delay_ms = VoiceConfig.REOPEN_EVERY_MS
			return


## Reopens a microphone that delivers frames of exact zeros. That is what
## macOS gives an input opened before the player answered the microphone
## prompt: once they allow it, the open input stays silent until it is
## opened again (found in 0.6.0; a game restart fixed it). Reopening is
## cheap, backs off like _check_input, and does not mark the microphone as
## unavailable: a muted interface may deliver true silence too.
func _check_silence() -> void:
	if no_device or open_failed or no_input:
		return
	var now := Time.get_ticks_msec()
	if now - _last_sound_ms < VoiceConfig.SILENCE_REOPEN_MS:
		return
	if now - _last_open_ms < _silence_reopen_delay_ms:
		return
	VoiceLog.note("silence", "only digital silence from the microphone \"%s\" for %d ms: opening it again"
			% [_device, now - _last_sound_ms])
	_silence_reopen_delay_ms = mini(_silence_reopen_delay_ms * 2, VoiceConfig.REOPEN_MAX_MS)
	var last_sound := _last_sound_ms
	_source.set_active(false)
	_open()
	_last_sound_ms = last_sound  # still silent until a real frame arrives
	silence_reopens += 1


func _max_backlog_frames() -> int:
	return maxi(_input_chunk, int(_conditioner_rate * VoiceConfig.MAX_BACKLOG_MS / 1000.0))


## Throws away all but the newest chunk: sound this old would arrive late.
func _drop_stale(available: int) -> void:
	var stale := available - _input_chunk
	_source.take_frames(stale)
	stale_frames_dropped += stale
	if _transmitting:
		_encoder.reset()
	VoiceLog.note("stale", "dropped %d ms of stale microphone input" % int(stale * 1000.0 / _conditioner_rate))


# --- Gate and encoding ----------------------------------------------------------

func _process_chunk(frames: PackedVector2Array) -> void:
	var start := Time.get_ticks_usec()
	var conditioned: PackedVector2Array = _conditioner.condition(frames, _empty)
	condition_usec += Time.get_ticks_usec() - start
	if conditioned.size() != VoiceConfig.FRAME_SIZE:
		return
	frames_conditioned += 1
	level = _conditioner.get_peak()
	var open := _gate_wants_open()
	if open and not _transmitting:
		_start_spurt()
	elif not open and _transmitting:
		end_spurt()
	if _transmitting:
		_encode(conditioned)
	elif mode == Settings.VoiceMode.OPEN_MIC and may_send:
		_preroll.append(conditioned)
		if _preroll.size() > VoiceConfig.VAD_PREROLL_FRAMES:
			_preroll.pop_front()
	else:
		_preroll.clear()  # never send sound from while sending wasn't allowed


## Whether this chunk should be sent (updates the open-mic hang).
func _gate_wants_open() -> bool:
	if not may_send:
		return false
	if mode == Settings.VoiceMode.PUSH_TO_TALK:
		return push_to_talk_held
	if level >= threshold:
		_hang_left = VoiceConfig.VAD_HANG_MS / VoiceConfig.FRAME_MS
		return true
	if _transmitting and _hang_left > 0:
		_hang_left -= 1
		return true
	return false


## Checked every frame, so letting go of the key stops at once, even before
## the next chunk is recorded.
func _gate_may_stay_open() -> bool:
	if not may_send:
		return false
	return mode != Settings.VoiceMode.PUSH_TO_TALK or push_to_talk_held


func _start_spurt() -> void:
	_transmitting = true
	# A fresh encoder per spurt: listeners decode each spurt from scratch.
	_encoder.reset()
	for frame in _preroll:
		_encode(frame)
		preroll_frames_sent += 1
	_preroll.clear()


func _encode(frame: PackedVector2Array) -> void:
	var start := Time.get_ticks_usec()
	var packet: PackedByteArray = _encoder.encode_chunk(frame, VoicePacket.make_header(_sequence))
	encode_usec += Time.get_ticks_usec() - start
	frames_encoded += 1
	if packet.size() <= VoicePacket.HEADER_BYTES or packet.size() > VoiceConfig.MAX_PACKET_BYTES:
		encode_failures += 1
		VoiceLog.note("encode", "Opus encoding failed (%d bytes)" % packet.size())
		return
	_sequence = (_sequence + 1) % VoicePacket.SEQUENCE_MODULO
	_send(packet)


func _send(packet: PackedByteArray) -> void:
	packets_sent += 1
	bytes_sent += packet.size()
	packet_ready.emit(packet)


## The WebRTC conditioner (resampling, gain, denoise) if the extension has
## it, otherwise the plain one (resampling and gain).
func _make_conditioner() -> bool:
	var rate := int(_source.get_mix_rate()) if _source != null else 0
	if rate <= 0:
		rate = int(AudioServer.get_mix_rate())
	_conditioner = null
	for kind: StringName in [&"TwoVoipWebRTCConditioner", &"TwoVoipConditioner"]:
		if not ClassDB.class_exists(kind):
			continue
		var conditioner: Variant = ClassDB.instantiate(kind)
		if conditioner.initialize(VoiceConfig.FRAME_MS, rate, VoiceConfig.SAMPLE_RATE, VoiceConfig.CHANNELS) != OK:
			continue
		if kind == &"TwoVoipWebRTCConditioner":
			# Our own gain and gate; echo cancelling needs the speaker signal.
			conditioner.set_agc_enabled(false)
			conditioner.set_echo_cancel_enabled(false)
			conditioner.set_denoising_level(ClassDB.class_get_integer_constant(kind, VoiceConfig.DENOISING_LEVEL))
		conditioner.set_gain(_gain)
		_conditioner = conditioner
		_conditioner_rate = rate
		_input_chunk = conditioner.get_input_chunk_size()
		return _input_chunk > 0
	return false
