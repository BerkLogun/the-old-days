class_name VoiceInputSource
extends RefCounted
## Where VoiceCapture gets its sound: the system microphone, through
## AudioServer (project setting audio/driver/enable_input). Tests swap in a
## VoiceTestSource, because a headless run (Dummy audio driver) has no
## microphone at all.
##
## Frames are stereo PackedVector2Array at [method get_mix_rate], as
## AudioServer delivers them; VoiceCapture's conditioner resamples them to
## mono 48 kHz.

## AudioServer's name for "whatever the system uses".
const DEFAULT_DEVICE := "Default"


## False when the game runs without an audio device at all (Godot's Dummy
## driver: headless runs, or no sound card): there is no microphone to open,
## now or later.
func has_audio_device() -> bool:
	return AudioServer.get_driver_name() != "Dummy"


## Opens ([param active] true) or closes the device. Returns an error if it
## could not be opened.
func set_active(active: bool) -> Error:
	return AudioServer.set_input_device_active(active)


## Points the source at the microphone called [param device] (an
## AudioServer device name); an unknown one means the default device.
func set_device(device: String) -> void:
	if not device in AudioServer.get_input_device_list():
		device = DEFAULT_DEVICE
	if AudioServer.input_device != device:
		AudioServer.input_device = device


## Samples per second of the frames this source delivers.
func get_mix_rate() -> float:
	return AudioServer.get_input_mix_rate()


## Frames recorded and not taken yet.
func get_frames_available() -> int:
	return AudioServer.get_input_frames_available()


## Takes the [param count] oldest recorded frames (fewer, or none, if there
## aren't that many).
func take_frames(count: int) -> PackedVector2Array:
	return AudioServer.get_input_frames(count)
