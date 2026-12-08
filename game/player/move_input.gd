class_name MoveInput
extends RefCounted
## One physics tick of a player's movement intent: what the server simulates
## and what the client predicts with. Numbered ([member seq]) so the server
## applies each one once, in order, and the client knows which ones the server
## has already applied when it corrects its prediction.
##
## Values are stored exactly as they travel (move as 1/127ths, yaw and pitch
## as 16-bit fractions of a turn): the client quantizes its own input before
## using it, so its prediction and the server's simulation start from
## identical numbers.
##
## Wire format of a batch ([method encode_batch]): u32 seq of the first input,
## u8 count, then consecutive inputs, oldest first, each:
##   u8 flags: JUMP, SPRINT, and which values follow (HAS_MOVE, HAS_YAW,
##      HAS_PITCH); a value that doesn't follow is the previous input's
##   s8 move x, s8 move y   if HAS_MOVE
##   u16 yaw                if HAS_YAW
##   s16 pitch              if HAS_PITCH
## The first input always carries all three, so every batch decodes on its
## own (batches overlap and any of them may be lost). Walking straight:
## 1 byte per input after the first; turning: 3.

## Most bytes one input can take (flags + move + yaw + pitch).
const BYTES_PER_INPUT := 7
const HEADER_BYTES := 5
## Most inputs a batch may carry (bounds a received packet's size).
const MAX_BATCH := 8
const JUMP := 1
const SPRINT := 2
const HAS_MOVE := 4
const HAS_YAW := 8
const HAS_PITCH := 16
const MAX_PITCH := PI / 2.0

var seq := 0
## x = right, y = back, each -1..1 (as Input.get_vector).
var move := Vector2.ZERO
var jump := false
var sprint := false
## Radians, -PI..PI.
var yaw := 0.0
## Radians, up positive, within +-MAX_PITCH.
var pitch := 0.0


## A new input with the values rounded to what the wire carries.
static func create(p_seq: int, p_move: Vector2, p_jump: bool, p_sprint: bool, p_yaw: float,
		p_pitch: float) -> MoveInput:
	var input := MoveInput.new()
	input.seq = p_seq
	input.move = quantize_move(p_move)
	input.jump = p_jump
	input.sprint = p_sprint
	input.yaw = _yaw_from_u16(_yaw_to_u16(p_yaw))
	input.pitch = _pitch_from_s16(_pitch_to_s16(p_pitch))
	return input


## Packs consecutive [param inputs] (oldest first) for sending.
static func encode_batch(inputs: Array[MoveInput]) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(HEADER_BYTES + inputs.size() * BYTES_PER_INPUT)
	bytes.encode_u32(0, inputs[0].seq if not inputs.is_empty() else 0)
	bytes.encode_u8(4, inputs.size())
	var at := HEADER_BYTES
	var previous: MoveInput = null
	for input in inputs:
		var flags := (JUMP if input.jump else 0) | (SPRINT if input.sprint else 0)
		if previous == null or input.move != previous.move:
			flags |= HAS_MOVE
		if previous == null or input.yaw != previous.yaw:
			flags |= HAS_YAW
		if previous == null or input.pitch != previous.pitch:
			flags |= HAS_PITCH
		bytes.encode_u8(at, flags)
		at += 1
		if flags & HAS_MOVE:
			bytes.encode_s8(at, int(roundf(input.move.x * 127.0)))
			bytes.encode_s8(at + 1, int(roundf(input.move.y * 127.0)))
			at += 2
		if flags & HAS_YAW:
			bytes.encode_u16(at, _yaw_to_u16(input.yaw))
			at += 2
		if flags & HAS_PITCH:
			bytes.encode_s16(at, _pitch_to_s16(input.pitch))
			at += 2
		previous = input
	bytes.resize(at)
	return bytes


## Unpacks a batch; returns [] if [param bytes] is malformed or too big.
static func decode_batch(bytes: PackedByteArray) -> Array[MoveInput]:
	var inputs: Array[MoveInput] = []
	if bytes.size() < HEADER_BYTES or bytes.size() > HEADER_BYTES + MAX_BATCH * BYTES_PER_INPUT:
		return inputs
	var first := bytes.decode_u32(0)
	var count := bytes.decode_u8(4)
	if count == 0 or count > MAX_BATCH:
		return inputs
	var at := HEADER_BYTES
	var previous: MoveInput = null
	for i in count:
		if at >= bytes.size():
			return [] as Array[MoveInput]
		var flags := bytes.decode_u8(at)
		at += 1
		var needed := (2 if flags & HAS_MOVE else 0) + (2 if flags & HAS_YAW else 0) \
				+ (2 if flags & HAS_PITCH else 0)
		if at + needed > bytes.size() or (previous == null and flags & (HAS_MOVE | HAS_YAW | HAS_PITCH) \
				!= (HAS_MOVE | HAS_YAW | HAS_PITCH)):
			return [] as Array[MoveInput]
		var input := MoveInput.new()
		input.seq = first + i
		input.jump = flags & JUMP != 0
		input.sprint = flags & SPRINT != 0
		if flags & HAS_MOVE:
			input.move = (Vector2(bytes.decode_s8(at), bytes.decode_s8(at + 1)) / 127.0).limit_length(1.0)
			at += 2
		else:
			input.move = previous.move
		if flags & HAS_YAW:
			input.yaw = _yaw_from_u16(bytes.decode_u16(at))
			at += 2
		else:
			input.yaw = previous.yaw
		if flags & HAS_PITCH:
			input.pitch = _pitch_from_s16(bytes.decode_s16(at))
			at += 2
		else:
			input.pitch = previous.pitch
		inputs.append(input)
		previous = input
	if at != bytes.size():
		return [] as Array[MoveInput]
	return inputs


## [param move] rounded to 1/127ths, no longer than 1 after rounding (so the
## server's length check leaves it exactly as the client used it).
static func quantize_move(move: Vector2) -> Vector2:
	move = move.limit_length(1.0)
	var rounded := Vector2(roundf(move.x * 127.0), roundf(move.y * 127.0)) / 127.0
	while rounded.length() > 1.0:
		move *= 0.995
		rounded = Vector2(roundf(move.x * 127.0), roundf(move.y * 127.0)) / 127.0
	return rounded


static func _yaw_to_u16(value: float) -> int:
	return int(roundf(wrapf(value, -PI, PI) / TAU * 65536.0)) & 0xFFFF


static func _yaw_from_u16(value: int) -> float:
	return wrapf(value / 65536.0 * TAU, -PI, PI)


static func _pitch_to_s16(value: float) -> int:
	return int(roundf(clampf(value, -MAX_PITCH, MAX_PITCH) / MAX_PITCH * 32767.0))


static func _pitch_from_s16(value: int) -> float:
	return clampf(value / 32767.0 * MAX_PITCH, -MAX_PITCH, MAX_PITCH)
