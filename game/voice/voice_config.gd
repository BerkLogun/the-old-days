class_name VoiceConfig
## Every tunable number of proximity voice chat, in one place (see
## docs/VOICE.md). Nothing else in the game hardcodes a voice distance, codec
## parameter or buffer size: change it here.
##
## The hearing distances below are defaults. The server's own values (a
## dedicated server can set them with --voice-range) are what count: the
## server routes by them and sends them to every client, which attenuates by
## them (VoiceService.get_min_distance / get_max_distance).

# --- Codec (Opus through the TwoVoIP GDExtension, addons/twovoip) ------------

## Opus runs at 48 kHz internally; encoding at its native rate means the
## conditioner resamples the microphone once and playback resamples once.
const SAMPLE_RATE := 48000
## Voice is mono: one mouth, and 3D panning happens on the receiving side.
const CHANNELS := 1
## One Opus packet per this many milliseconds (Opus allows 10, 20, 40, 60).
## 20 ms is the usual voice trade-off between latency and per-packet overhead.
const FRAME_MS := 20
## Samples per channel in one frame.
const FRAME_SIZE := SAMPLE_RATE * FRAME_MS / 1000
## Opus target bitrate in bits per second (VOIP mode). 20 kbps, not less:
## measured with TwoVoIP 7.0.2, at 16 kbps the encoder never adds the
## in-band FEC data (LBRR) even when told to expect loss, so a lost packet
## could only be concealed; from 20 kbps it is there and a lost packet is
## rebuilt from the next one. Packets are ~50 bytes.
const BITRATE := 20000
## Opus encoder complexity 0..10 (CPU against quality).
const COMPLEXITY := 5
## Expected packet loss for Opus in-band forward error correction: each
## packet carries a low-bitrate copy of the previous one, which the receiver
## uses when one goes missing.
const EXPECTED_LOSS_PERCENT := 10

## Denoise strength of the WebRTC conditioner (TwoVoipWebRTCConditioner's
## DENOISING_* constant): moderate takes out fans and hiss without making
## speech sound underwater. (Echo cancelling and automatic gain stay off:
## players set their own input level.)
const DENOISING_LEVEL := &"DENOISING_MODERATE"

# --- Microphone ------------------------------------------------------------------

## Most unread microphone sound kept: anything older is stale (the game
## stalled) and is thrown away, never sent late.
const MAX_BACKLOG_MS := 200
## The microphone counts as giving nothing after this long without a frame
## (no device, permission denied, unplugged).
const NO_INPUT_TIMEOUT_MS := 3000
## While it gives nothing, it is reopened after this long, then twice as
## long after each failed try, up to REOPEN_MAX_MS.
const REOPEN_EVERY_MS := 5000
const REOPEN_MAX_MS := 60000
## Exact-zero frames for this long mean an input with no sound at all
## (macOS: opened before the microphone was allowed): it is reopened, on
## the same backoff as above.
const SILENCE_REOPEN_MS := 2000

# --- Distance ------------------------------------------------------------------

## Full volume within this many metres (AudioStreamPlayer3D.unit_size).
const MIN_DISTANCE := 2.0
## Inaudible beyond this many metres; the server forwards nothing past it.
const MAX_DISTANCE := 20.0
## Hearing distances the server accepts (--voice-range).
const MIN_HEARING_DISTANCE := 3.0
const MAX_HEARING_DISTANCE := 100.0
## The server forwards a little past the hearing distance: clients draw
## others slightly behind the server's positions, and the last metres are
## nearly silent anyway, so nobody is cut off mid-word right at the edge.
const ROUTE_MARGIN := 2.0
## How loudness falls with distance (AudioStreamPlayer3D.attenuation_model).
## Inverse distance sounds natural for voice; on top of it the engine fades
## linearly to silence at max_distance, so the edge has no audible step.
const ATTENUATION_MODEL := AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
## Loudest a voice may get (AudioStreamPlayer3D.max_db), close up.
const MAX_DB := 3.0
## How strongly a voice is panned left/right by direction (0..1).
const PANNING_STRENGTH := 1.0
## Height of the voice above a player's feet when no mouth socket is found.
const MOUTH_HEIGHT := 1.6

# --- Receiving -------------------------------------------------------------------

## Frames buffered before a talk spurt starts playing (absorbs jitter).
const JITTER_TARGET_FRAMES := 3
## Most frames waiting per speaker; older ones are dropped beyond it.
const JITTER_MAX_FRAMES := 12
## Length of each speaker's playback buffer, in seconds.
const PLAYBACK_BUFFER_SEC := 0.5
## A speaker counts as silent this long after their last packet (also ends a
## talk spurt whose final packet was lost).
const TALK_END_TIMEOUT_MS := 300

# --- Open mic (voice activity) -----------------------------------------------------

## The open-mic sensitivity setting (0..1) maps to a threshold between these
## levels of the conditioned microphone signal.
const VAD_MIN_DB := -60.0
const VAD_MAX_DB := -20.0
## Keep sending this long after the voice drops below the threshold, so the
## ends of words aren't cut.
const VAD_HANG_MS := 400
## Frames kept from just before the voice crossed the threshold and sent with
## it, so the beginnings of words aren't cut.
const VAD_PREROLL_FRAMES := 3

# --- Server -----------------------------------------------------------------------

## Largest voice packet the server accepts (header + Opus). 20 ms at 16 kbps
## is about 40-60 bytes; Opus never exceeds 1275 per frame, but nothing this
## game sends comes near this.
const MAX_PACKET_BYTES := 400
## Voice packets per second one player may send (50 is real time at 20 ms),
## and the burst allowed after a hitch.
const RATE_PER_SECOND := 60.0
const RATE_BURST := 30.0
