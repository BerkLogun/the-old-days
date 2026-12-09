class_name VoiceClient
extends Node
## STUB with the contract of docs/VOICE.md ("VoiceClient"); the voice chat
## work replaces the bodies. Client-only: microphone, encoding, playback,
## per-player mute and volume. Created by Main as a child of the World on
## clients and the listen host, never on a dedicated server.

## Enabled / mode / transmitting / mic muted / availability changed.
signal state_changed
signal speaking_changed(peer_id: int, speaking: bool)


func setup(_service: VoiceService) -> void:
	pass


## Codec and microphone usable.
func is_available() -> bool:
	return false


## "" when available; otherwise text for the player.
func get_unavailable_reason() -> String:
	return "Voice chat is not built yet."


func is_transmitting() -> bool:
	return false


func is_mic_muted() -> bool:
	return false


## Local microphone mute (not saved).
func set_mic_muted(_muted: bool) -> void:
	pass


## 0..1 linear peak of the latest microphone chunk after gain.
func get_input_level() -> float:
	return 0.0


## 0..1 linear level the open-mic gate opens at.
func get_activation_level() -> float:
	return 0.0


## Keeps the microphone open for the settings meter without sending.
func set_monitoring(_enabled: bool) -> void:
	pass


func is_peer_speaking(_peer_id: int) -> bool:
	return false


func is_peer_muted(_peer_id: int) -> bool:
	return false


## Local only; never sent anywhere.
func set_peer_muted(_peer_id: int, _muted: bool) -> void:
	pass


## 0..2 linear, default 1.
func get_peer_volume(_peer_id: int) -> float:
	return 1.0


func set_peer_volume(_peer_id: int, _volume: float) -> void:
	pass
