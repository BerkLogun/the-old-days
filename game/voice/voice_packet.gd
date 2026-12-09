class_name VoicePacket
## Wire format of voice packets (see docs/VOICE.md). Pure functions; no
## state, no audio.
##
## Client -> server (VoiceService._submit_voice), little-endian:
##   u8   header: high nibble VERSION, low nibble flags (FLAG_END)
##   u16  sequence number (wraps at 65536), one per packet a client sends
##   ...  one Opus packet of VoiceConfig.FRAME_SIZE samples; may be empty
##        only in an END packet
## Server -> client (VoiceService._deliver_voice):
##   u32  speaker's peer id, set by the server from the connection
##   ...  the client's packet above, unchanged
## The client never names itself or its listeners: the server stamps the
## speaker and picks who receives it.

## Bumped when the format changes; other versions are refused.
const VERSION := 1
## Last packet of a talk spurt (push-to-talk released, open mic went quiet).
const FLAG_END := 1
const KNOWN_FLAGS := FLAG_END
## Bytes before the Opus data in a client packet.
const HEADER_BYTES := 3
## Bytes the server puts in front of a client packet.
const SPEAKER_BYTES := 4
const SEQUENCE_MODULO := 65536


## The 3 header bytes of a client packet (TwoVoipOpusEncoder.encode_chunk
## takes them as its prefix, so no extra copy is made).
static func make_header(sequence: int, flags := 0) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(HEADER_BYTES)
	bytes[0] = (VERSION << 4) | (flags & 0x0F)
	# posmod, not %: GDScript's % keeps the sign, and a negative number
	# would not wrap into 0..65535.
	bytes.encode_u16(1, posmod(sequence, SEQUENCE_MODULO))
	return bytes


## True if [param packet] holds a well-formed client packet from
## [param offset] on (0 for a client packet, SPEAKER_BYTES for one from the
## server): right version, no unknown flags, Opus data present (except in an
## END packet), and the client packet not larger than
## VoiceConfig.MAX_PACKET_BYTES.
static func is_valid_client_packet(packet: PackedByteArray, offset := 0) -> bool:
	var size := packet.size() - offset
	if offset < 0 or size < HEADER_BYTES or size > VoiceConfig.MAX_PACKET_BYTES:
		return false
	var header := packet[offset]
	if header >> 4 != VERSION or (header & 0x0F) & ~KNOWN_FLAGS != 0:
		return false
	return size > HEADER_BYTES or (header & FLAG_END) != 0


## True if [param packet] is a well-formed server-to-listener packet: a
## speaker id, then a valid client packet. (The speaker id itself is the
## server's word; a listener can't check it.)
static func is_valid_listener_packet(packet: PackedByteArray) -> bool:
	return is_valid_client_packet(packet, SPEAKER_BYTES)


## The server's packet for listeners: [param speaker_id] then the client's
## packet.
static func wrap_for_listener(speaker_id: int, client_packet: PackedByteArray) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(SPEAKER_BYTES)
	bytes.encode_u32(0, speaker_id)
	bytes.append_array(client_packet)
	return bytes


## Readers. [param offset] is where the client packet starts: 0 for a client
## packet, SPEAKER_BYTES for one from the server.
static func flags(packet: PackedByteArray, offset := 0) -> int:
	return packet[offset] & 0x0F


static func is_end(packet: PackedByteArray, offset := 0) -> bool:
	return flags(packet, offset) & FLAG_END != 0


static func sequence(packet: PackedByteArray, offset := 0) -> int:
	return packet.decode_u16(offset + 1)


## Where the Opus data starts (TwoVoIP's push_opus_packet takes this offset,
## so the packet is never sliced).
static func opus_offset(offset := 0) -> int:
	return offset + HEADER_BYTES


static func has_audio(packet: PackedByteArray, offset := 0) -> bool:
	return packet.size() > offset + HEADER_BYTES


## Signed distance from sequence [param a] to [param b] in wrap-around
## arithmetic: positive if b is after a (within half the range).
static func sequence_delta(a: int, b: int) -> int:
	var delta := (b - a) % SEQUENCE_MODULO
	if delta < 0:
		delta += SEQUENCE_MODULO
	return delta - SEQUENCE_MODULO if delta >= SEQUENCE_MODULO / 2 else delta
