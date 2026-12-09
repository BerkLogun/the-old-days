class_name VoiceTestSource
extends VoiceInputSource
## A stand-in microphone for tests (headless runs have none): records in real
## time like a device does, a voice-like sound (a gliding pitch with
## harmonics and a syllable rhythm) at [member level], or silence at 0.
## Never used by the game itself.

## How much unread sound a device keeps; older frames are lost, as with a
## real input buffer.
const MAX_BUFFER_SEC := 2.0
## Length of the precomputed sound, looped.
const TABLE_SEC := 1.0

## Loudness of the "voice", 0..1 linear peak (0 = silence).
var level := 0.0
## False: the device opens but never delivers a frame (a missing microphone
## or a denied permission looks like this).
var delivers := true
## True: opening the device fails.
var fails_to_open := false
## Whether the device is open, and the last device asked for.
var active := false
var device := DEFAULT_DEVICE
var mix_rate := 44100.0

## Times the device was asked to open (tests check retries).
var open_count := 0
## False: behaves like a machine without any audio device.
var has_device := true

var _start_usec := 0
var _taken := 0
var _extra := 0
var _table := PackedFloat32Array()
var _position := 0


func _init(p_mix_rate := 44100.0) -> void:
	mix_rate = p_mix_rate
	_table.resize(int(mix_rate * TABLE_SEC))
	for i in _table.size():
		var t := i / mix_rate
		var pitch := 140.0 + 40.0 * sin(TAU * 0.7 * t)
		var syllables := 0.55 + 0.45 * sin(TAU * 4.0 * t)
		var sample := 0.0
		for harmonic in range(1, 7):
			sample += sin(TAU * pitch * harmonic * t) / harmonic
		_table[i] = sample * syllables / 2.0


func set_active(p_active: bool) -> Error:
	if p_active:
		open_count += 1
	if p_active and fails_to_open:
		return ERR_CANT_OPEN
	if p_active and not active:
		_start_usec = Time.get_ticks_usec()
		_taken = 0
		_extra = 0
	active = p_active
	return OK


func set_device(p_device: String) -> void:
	device = p_device


func get_mix_rate() -> float:
	return mix_rate


func get_frames_available() -> int:
	if not active or not delivers:
		return 0
	var recorded := int((Time.get_ticks_usec() - _start_usec) * mix_rate / 1000000.0) + _extra
	var limit := int(mix_rate * MAX_BUFFER_SEC)
	if recorded - _taken > limit:
		_taken = recorded - limit
	return recorded - _taken


func take_frames(count: int) -> PackedVector2Array:
	var frames := PackedVector2Array()
	frames.resize(mini(count, get_frames_available()))
	for i in frames.size():
		var sample := _table[_position] * level
		frames[i] = Vector2(sample, sample)
		_position = (_position + 1) % _table.size()
	_taken += frames.size()
	return frames


## Pretends the game stalled for [param seconds]: that much sound piles up
## unread at once.
func add_backlog(seconds: float) -> void:
	_extra += int(seconds * mix_rate)


func has_audio_device() -> bool:
	return has_device
