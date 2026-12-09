# Proximity voice chat

Players talk through their microphones; nearby players hear them from where
they stand, quieter with distance, silent beyond the hearing distance. The
player chooses how the microphone works (push-to-talk or open mic), the world
decides who can hear them, the server decides who receives the voice, and
each client decides how it is played (volume, per-player mute).

Status: being built on branch `feature/voice-chat` (version 0.5.0). This file
is the design and the contract between the parts; the final report lives at
the end once measured.

## Audit summary (what existed)

| Area | Found | Used for voice |
|---|---|---|
| Networking | ENet via Godot's high-level multiplayer, host-authoritative, `server_relay` off; channel 0 reliable RPCs, `CHANNEL_MOVEMENT := 1` (unreliable ordered), `CHANNEL_VOICE := 2` reserved; throttle off per peer | voice rides the same ENet connection on channel 2, unreliable |
| Identity | `Network` roster `peer_id -> name`; players are `World/Players/<peer_id>`; sender ids always from `multiplayer.get_remote_sender_id()` | server stamps the speaker id |
| Positions | server: the simulated `Player.global_position`; clients draw remote players through `PlayerSync`; listen host draws them via top-level `VisualRoot` | server routes by simulated positions; sound hangs under `VisualRoot` so it follows the drawn body everywhere |
| Services | nodes at fixed paths in `world.tscn` (`World/Chat`, `World/MovementReplicator`), no new autoloads | `World/Voice` (`VoiceService`) |
| Dedicated server | `Network.is_dedicated_server()`; players stripped of presentation; Main creates no UI; Dummy audio driver | server only routes, never touches audio |
| Settings | `Settings` autoload, `user://settings.cfg`, setters clamp + emit `changed`, saved when the pause menu closes | `[voice]` section |
| UI | Esc `PauseMenu` (sensitivity, volume), HUD labels, ChatBox | Voice page in the pause menu, HUD mic state |
| Audio | bus layout already has a `Voice` bus; no other sounds; the current camera is the listener (`GameViewport.audio_listener_enable_3d = true`) | voices on the `Voice` bus, `AudioStreamPlayer3D` |
| Input | InputMap actions; `PlayerInput.enabled` is false while chat or the pause menu is open | `push_to_talk` action, polled only while player input is enabled |
| Tests | `tests/test_local.gd` modules, multi-process `tests/run_*_test.sh`; baseline `tests/run_all.sh`: ALL PASS | new modules + `tests/run_voice_test.sh` |

Godot 4.7.2 has no Opus classes (checked with `ClassDB`), but it has direct
microphone access (`AudioServer.set_input_device_active / get_input_frames`).

## Decisions

- **Codec: Opus via the TwoVoIP GDExtension v7.0.2** (MIT; bundles libopus,
  SpeexDSP, WebRTC audio processing). Vendored in `addons/twovoip/` with only
  the macOS (universal) and Windows x86_64 libraries. Mono, 48 kHz, 20 ms
  frames, 16 kbps VOIP, complexity 5, in-band FEC tuned for 10 % loss.
  Measured headless on the dev Mac: encoding 20 ms takes ~0.23 ms, decoding
  ~0.02 ms; packets ~40–60 bytes.
- **Transport: the existing ENet connection**, RPCs on `Network.CHANNEL_VOICE`
  (2), transfer mode `unreliable` (unsequenced: never retransmitted, never
  blocks movement or reliable traffic; the receiver reorders by sequence
  number). A second socket/technology would add NAT, firewall (the VPS opens
  only UDP 7777) and deployment work for no gain: ENet already gives
  per-channel isolation, and voice is small.
- **Server-routed proximity.** Clients send to the server only; the server
  stamps the speaker from the connection, checks the packet, and forwards it
  only to players within hearing distance + `ROUTE_MARGIN` (squared
  distances; plain loop, no spatial partitioning for a handful of players).
- **Dedicated server excludes the codec.** The Linux ARM64 export filters out
  `addons/twovoip/*`; the server treats voice as opaque bytes. No code that
  runs on the server names a TwoVoIP class; client code reaches them through
  `ClassDB` so a missing extension means "voice unavailable", never a crash.
- **All tunables in `game/voice/voice_config.gd`** (`VoiceConfig`). Hearing
  distances can be changed per server (`--voice-range`), which tells clients.

## Wire format (`game/voice/voice_packet.gd`)

```
client -> server   u8 header (VERSION<<4 | flags), u16 seq, opus...
server -> client   u32 speaker peer id, then the client packet unchanged
flags: FLAG_END = last packet of a talk spurt (may carry no opus)
```

## Components and contracts

All files in `game/voice/` unless noted. "Client" below means any machine
that plays (clients and the listen host); the dedicated server only has
`VoiceService`.

### VoiceService (`voice_service.gd`, node `World/Voice`) — network only, no audio

```gdscript
class_name VoiceService extends Node
signal voice_received(speaker_id: int, packet: PackedByteArray)  # packet = server->client format (offset VoicePacket.SPEAKER_BYTES)
signal config_changed                                            # hearing distances changed
func send_voice(packet: PackedByteArray) -> void   # this machine's client packet -> server (listen host: handled locally)
func set_receiving(enabled: bool) -> void          # tell the server whether to forward voice to us (voice off = false)
func get_min_distance() -> float
func get_max_distance() -> float
# server side
func set_hearing_distance(max_distance: float) -> void   # clamped; broadcast to clients
func get_stats() -> Dictionary   # packets/bytes in/out, refused counts (for metrics and tests)
```
RPCs: `_submit_voice(packet)` any_peer unreliable ch 2; `_deliver_voice(packet)`
authority unreliable ch 2; `_set_receiving(enabled)` any_peer reliable ch 0;
`_set_config(min_distance, max_distance)` authority reliable ch 0 (sent to each
joining player and on change). Server checks: sender in roster with a spawned
player, `VoicePacket.is_valid_client_packet`, per-peer `RateLimiter`
(`RATE_PER_SECOND`/`RATE_BURST`). The listen host is a recipient like anyone
else (delivered by emitting `voice_received` locally); a speaker never
receives their own voice.

### VoiceClient (`voice_client.gd`) — client-only, created by Main as a child of World (never on a dedicated server)

```gdscript
class_name VoiceClient extends Node
signal state_changed                               # enabled/mode/transmitting/mic muted/availability changed
signal speaking_changed(peer_id: int, speaking: bool)
func setup(service: VoiceService) -> void
func is_available() -> bool                        # codec + microphone usable
func get_unavailable_reason() -> String            # "" when available; player-facing text otherwise
func is_transmitting() -> bool
func is_mic_muted() -> bool
func set_mic_muted(muted: bool) -> void            # local mic mute (not saved)
func get_input_level() -> float                    # 0..1 linear peak of the latest mic chunk after gain (meter)
func get_activation_level() -> float               # 0..1 linear level the open-mic gate opens at (meter mark)
func set_monitoring(enabled: bool) -> void         # keep the mic open for the settings meter without sending
func is_peer_speaking(peer_id: int) -> bool
func is_peer_muted(peer_id: int) -> bool
func set_peer_muted(peer_id: int, muted: bool) -> void   # local only; never sent anywhere
func get_peer_volume(peer_id: int) -> float              # 0..2 linear, default 1
func set_peer_volume(peer_id: int, volume: float) -> void
```
Reads `Settings` (`voice_enabled`, `voice_mode`, `push_to_talk_keycode` via the
`push_to_talk` action, `voice_input_device`, `mic_gain`,
`voice_activation_sensitivity`) and reacts to `Settings.changed` at once (no
restart, no reconnect). Owns one `VoiceCapture` and one `VoiceSpeaker` per
remote player. Registers LOCAL chat commands `/mute <name>`, `/unmute <name>`,
`/voice` (status). Push-to-talk is polled only while the local player's
`PlayerInput.enabled` (so never while typing in chat or in the menu).

### VoiceCapture (`voice_capture.gd`) — microphone -> Opus packets

`AudioServer.set_input_device_active(true)` only while voice is enabled and
(in a session or monitoring); `get_input_frames` -> `TwoVoipConditioner`
(resample to 48 kHz mono, gain, peak/RMS) -> gate (PTT held, or open-mic
level above threshold with `VAD_HANG_MS` hang and `VAD_PREROLL_FRAMES`
pre-roll) -> `TwoVoipOpusEncoder.encode_chunk(frame, VoicePacket.make_header(seq))`
-> `VoiceService.send_voice`. A spurt ends with a `FLAG_END` packet. Stale
microphone input is discarded, never sent late. A test source can replace the
microphone (headless tests have no device).

### VoiceSpeaker (`voice_speaker.gd`) — one remote player's voice

`AudioStreamPlayer3D` on the `Voice` bus under the remote player's voice
anchor (`Player.get_voice_anchor()`, follows the drawn body on clients and
the listen host), `AudioStreamOpus` stream, attenuation from `VoiceConfig` +
the service's distances. Small reorder/jitter buffer keyed by sequence
(start after `JITTER_TARGET_FRAMES`, cap `JITTER_MAX_FRAMES`, late packets
dropped, gaps filled with FEC from the next packet or PLC), ends a spurt on
`FLAG_END` or `TALK_END_TIMEOUT_MS`. Per-player mute and volume.

### Player hooks (`game/player/player.gd`)

`get_voice_anchor() -> Node3D` (mouth socket / `VisualRoot`; null on a
dedicated server and for the local player) and `set_voice_indicator(on: bool)`
(a small microphone icon beside the existing name plate; the plate itself is
unchanged).

### Settings and UI

`Settings` `[voice]` section (done): `voice_enabled`, `voice_mode`
(`Settings.VoiceMode`), `push_to_talk_keycode`, `voice_input_device`,
`voice_volume` (Voice bus), `mic_gain`, `voice_activation_sensitivity`;
validated on load, missing device falls back to the default without losing
the choice. The pause menu gets a Voice page: enable, mode, push-to-talk key
binding, input device, mic level + live meter with the open-mic threshold
mark, mic mute, voice volume, and the players in the session with mute and
volume. The HUD shows the local mic state (off / unavailable / push-to-talk
key / open mic / transmitting / muted).
