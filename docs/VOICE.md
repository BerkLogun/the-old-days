# Proximity voice chat

Players talk through their microphones; nearby players hear them from where
they stand, quieter with distance, silent beyond the hearing distance. The
player chooses how the microphone works (push-to-talk or open mic), the world
decides who can hear them, the server decides who receives the voice, and
each client decides how it is played (volume, per-player mute).

Status: shipped in 0.5.0 (PR #8); live on the VPS since 2026-12-10. On macOS
the microphone needed two fixes after release: launcher 1.0.1 and game 0.6.1
(docs/KNOWN_ISSUES.md, "Fixed").
This file is the design, the contract between the parts, and (at the end)
the report with what was measured and what is still unverified.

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
  frames, 20 kbps VOIP, complexity 5, in-band FEC tuned for 10 % loss
  (at 16 kbps libopus never adds the FEC data, so 20 kbps is the floor).
  WebRTC conditioner: moderate denoise, no AGC, no echo cancelling.
  Measured on the dev Mac: under 1 % of one core per talker for
  conditioning + encoding; packets average ~44 bytes.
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

Details as built: playback starts once `JITTER_TARGET_FRAMES` arrived (or the
END, or 120 ms passed); the target queue grows by a frame each time playback
runs dry mid-spurt (up to 12) and gives one back per spurt; a missing packet
is given up only when the queue is nearly empty (the frame right before the
next packet comes back from its FEC data, older ones by PLC); more than 6
queued skips back to 3 (this also drops voice held up by a network stall);
a sequence jump over 24 starts a new spurt. Each spurt is its own
`AudioStreamPlaybackOpus` (`max_polyphony` 2 so the last one can finish).
Godot's 3D attenuation (checked in the engine source): inverse distance
from `unit_size`, plus `volume_db`, capped at `max_db`, then multiplied by
`1 - distance / max_distance`, so voices fade smoothly to silence at the
hearing distance.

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

Server hardening found in testing: `_submit_voice` / `_set_receiving` take
untyped arguments (Godot sends a lone `PackedByteArray` argument raw, so an
empty one arrives as *no* argument and a typed parameter made the engine log
an error per packet); refusals are counted by reason (`refused_rate`,
`refused_sender`, `refused_invalid` in `get_stats()`) and summed up in the log
at most every 5 s; NaN or infinite distances are ignored.

Failure handling: no TwoVoIP classes, or a codec that won't initialize →
"voice unavailable" with the reason in the Voice page and HUD, text chat and
play unaffected. A microphone that can't be opened or delivers nothing (no
device, permission denied, unplugged) is reported and retried after 5 s,
doubling up to 60 s; a machine with no audio device at all (Godot's Dummy
driver) never tries. A saved device that is missing falls back to the
default without forgetting the choice. Unread input older than 200 ms is
dropped, never sent late. Malformed packets are dropped and counted on both
sides, rate-limited logs prefixed `[Voice]`.

## Tests

| Test | What | Result (2026-12-09) |
|---|---|---|
| `tests/local/test_voice.gd` | wire format, every malformed case, sequence wrap, routing in-process (distance boundary ± margin, voice off, self, unknown/unconnected senders, rate limit), `--voice-range` parsing | 144 checks pass |
| `tests/local/test_voice_client.gd` | push-to-talk gate (incl. disabled while typing/menu), open-mic gate with hang and pre-roll, silence not sent, mic mute, live mode/enable switches, stale input, decode with reordering, duplicates, late, loss (FEC + PLC), malformed and oversized packets, per-player mute/volume, anchor and indicator, `/mute` `/unmute` `/voice`, mic failures incl. no audio device | 119+ checks pass |
| `tests/local/test_voice_ui.gd` | Voice page controls ↔ Settings, key capture (free key / refused W / Esc cancels), missing device display, monitoring on open/close, null and unavailable voice, player rows, HUD texts, saving | 100 checks pass |
| `tests/run_voice_test.sh` | real ENet, listen + dedicated: in-range delivery, out-of-range none, never yourself, voice off, forged RPCs refused, malformed refused, flood cut, impersonation impossible, `--voice-range`, mid-talk leave, late join, stop mid-talk, chat and movement unaffected; `IMPAIR=`/`PAUSE=`/`SERVER_BINARY=` modes | 219 checks pass; in range 1100/1100, 2117/2117, 450/450 |
| `tests/run_voice_e2e_test.sh` | the real VoiceClient pipeline across processes with a synthetic microphone: PTT, open mic, mode switch, mic mute, local per-player mute, voice off/on without reconnecting, indicator timing, voice follows the drawn body, 3 talkers at once, dedicated `--voice-range=25`, leaver, late joiner, stop file; `SOAK=180` memory soak | listen 85/85, dedicated 95/95, soak 39/39 |
| `tests/run_all.sh` | everything above plus every older network test | see the report below |

## Report (2026-12-09)

### Measured

All on the M-series dev Mac; the server figures are the **Linux ARM64
release export in Docker** (no TwoVoIP in it), 4 players standing within
range, continuous talking, three 10 s samples per phase. (Taken with the
first 16 kbps setting; the end-to-end runs at the final 20 kbps averaged
43.9 B per packet against 43.5 B, so the figures hold.)

| Server | Idle, nobody | 4 players silent | 2 talkers | 4 talkers |
|---|---|---|---|---|
| CPU (% of one core) | 0.6 % | 12.1-15.5 % | 14.5-14.7 % | 15.9-16.0 % |
| RSS | 64.0 MB | 60.1-61.0 MB | 61.0 MB | 61.0 MB |
| ENet sent | 0 | 4.0-4.1 KB/s, 92-95 pps | 22.3 KB/s, 395 pps | 40.4 KB/s, 694 pps |
| ENet received | 0 | 3.7 KB/s, 134 pps | 9.4 KB/s, 234 pps | 15.0 KB/s, 334 pps |

The silent column matches the earlier baseline (docs/DEDICATED_SERVER.md:
standing 4.4 / 3.8 KB/s). Voice adds about 1.5 CPU points per two talkers on
the Mac container and no memory. Rule of thumb: each talker costs the server
~2.8 KB/s in and ~3 KB/s out per listener in range (packets ~44 B + ~13 B
ENet/RPC overhead + 28 B UDP/IP not counted by ENet).

| Client (headless, same Mac) | Result |
|---|---|
| CPU, in session idle / talking / talking + hearing 2 | 17.2 % / 19.5-19.8 % / 19.2 % of one core (the game itself is most of it) |
| Opus encode / decode | ~4.6 ms / 1.2-2.5 ms per second of audio |
| Upload while talking (all traffic) | 3.8-4.0 KB/s (idle ~0.9 KB/s) |
| Download with 1 / 3 talkers in range | 4.1-4.3 / 10.2 KB/s (idle ~1.0 KB/s) |
| Memory over a 180 s talk soak | 94.6 → 97.9 MB, slope ≤ 0; nodes, objects, speakers, buffers flat |
| Mic sample → packet sent | median 4 ms, p95 8 ms |
| Packet hop | listen host 2-6 ms; via a dedicated server 12-13 ms median (it runs at 60 fps), p95 23 ms |
| First sample of a spurt → first decoded frame | 68-78 ms |
| Sample → played (Dummy driver, see limitations) | median 100-137 ms, p95 140-210 ms |

Network impairment (dedicated, clients through `tests/udp_impair.py`, each
direction): 50 ms / 15 ms jitter / 2 % loss → 95.3 % of packets arrive
(expected ≈ (1 − loss)²); 100 / 30 / 5 % → 90.4 %; Wi-Fi-like 200 ms
bursts → 100 %; a 3 s outage → sessions continue, the held voice arrives
late and is skipped down by the jitter buffer; 10 s → the server drops the
players cleanly after its 8 s timeout. Chat and movement kept working in
every profile. Proximity: the engine gain on a listener was 0.566 at 3 m,
0.033 at 15 m, 0 at 43 m (20 m range); the measured Voice bus peaks were
24.2 dB apart for the 3 m and 15 m speakers against 24.6 dB predicted.

### Compatibility and deployment

- **Windows x86_64 client**: `libtwovoip.windows.template_{debug,release}.x86_64.dll`
  ship inside the export automatically (Godot copies GDExtension libraries
  next to the .exe). Not run here (no Windows/Wine on the dev Mac); Windows
  may ask for microphone permission under Settings → Privacy → Microphone.
- **macOS client**: universal framework (ad-hoc signed; the export re-signs
  it). The macOS preset now requests the microphone entitlement and has a
  usage description; macOS asks the player once.
- **Linux x86_64 client**: `libtwovoip.linux.template_{debug,release}.x86_64.so`
  from the same TwoVoIP v7.0.2 release (its Windows DLLs are byte-identical
  to the vendored ones), copied next to `TheOldDays.x86_64` by the export.
  Loads in an x86_64 Ubuntu 24.04 container (`tests/run_linux_test.sh`); a
  real microphone and speakers were not tried.
- **Linux ARM64 dedicated server**: unchanged dependencies; the export
  excludes `addons/twovoip/*` (checked: no addon files or `extension_list.cfg`
  in the PCK) and runs in Docker with no GDExtension messages. Only the new
  `--voice-range` / `OLDDAYS_VOICE_RANGE` option.
- **Protocol**: version 0.5.0. 0.4.0 clients are refused by a 0.5.0 server
  with the usual version message (new RPCs), so server and clients update
  together.
- **Licences**: TwoVoIP is MIT (`addons/twovoip/LICENSE.txt`); it bundles
  libopus, SpeexDSP and WebRTC audio processing (BSD-3-Clause) and Abseil
  (Apache-2.0). Their notices belong in the game's credits / third-party
  notices with a release.

### Known limitations

- **Not verified with real hardware**: a real microphone, real speakers or
  headphones (3D direction by ear), the macOS permission prompt, unplugging a
  device mid-game, real playout latency (headless tests use Godot's Dummy
  driver, which plays in coarse blocks a little slower than real time, so
  speakers there skip 2-4 % of frames), Windows, and two computers over the
  internet. These need a playtest (checklist below).
- FEC and concealment are tested by feeding lost packets to a speaker, not
  through a lossy link end to end (the impairment runs measure arrival, not
  decoding).
- After a network stall the server forwards held voice late; the client's
  queue skips it down to ~60 ms rather than playing it all.
- The dedicated server forwards voice once per frame (60 fps), adding ~8 ms
  on average compared with the listen host.
- Players turning voice off also stop receiving (by design); a player with
  voice on but no microphone still hears others.
- Per-player mute and volume last for the session (peer ids change between
  sessions).

### Playtest checklist (needs people and microphones)

1. Two machines (ideally one Windows), join the server; Esc → Voice chat...:
   the meter moves when you speak; pick the right input device.
2. Push-to-talk (V): the HUD shows TALKING only while held; the other player
   hears you, from your direction, quieter as you walk apart, gone past 20 m.
3. Switch to Open mic without leaving: speech is sent, room noise is not
   (adjust Open-mic sensitivity), first and last syllables are not cut.
4. Mute my microphone; mute the other player in the list / `/mute name`;
   per-player volume; Voice volume.
5. Type in chat while holding V: nothing is sent while the chat is open.
6. Restart the game: mode, key, device, levels are remembered.
