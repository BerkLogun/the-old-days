class_name ServerInputQueue
extends RefCounted
## Server side: one player's movement inputs waiting to be simulated.
##
## Clients send each input several times (in overlapping batches, so a lost
## packet costs nothing); the queue keeps every sequence number once, in
## order, and drops anything already received or absurdly far ahead.
##
## The server simulates one input per tick, so motion stays even when packets
## arrive in bunches. It keeps a few inputs in hand ([member target]) so a
## batch arriving a little late doesn't leave a tick with nothing to simulate
## (a visible stall, then a jump). When the queue does run dry anyway,
## [member target] grows by each tick spent waiting and simulation resumes
## once that many are in hand: a connection that delivers in bursts (Wi-Fi)
## gets a buffer as deep as its gaps. Inputs the
## last second never needed are spare (extra delay): they are worked off
## gently, one extra input every [constant CATCH_UP_EVERY] ticks (a little
## faster than normal, hardly visible), or two per tick after a long hitch.
## The buffer shrinks again after [constant CALM_TICKS] without running dry.
##
## A client can't move faster by sending more inputs: each simulated input
## costs one tick of "credit", earned one per server tick from the moment the
## player's queue was created. A player is never simulated further than real
## time; inputs beyond that wait, and past [constant MAX_QUEUE] are dropped.
## Credit banks up to [constant MAX_CREDIT] while nothing arrives, so after a
## hitch the missed ticks can be caught up (others see a freeze, then a
## brief hurry: the same as what a "lag switch" could do, no more).

## Inputs kept waiting at most (0.75 s at 60 Hz).
const MAX_QUEUE := 45
## Ticks of catch-up a player may bank: as many as can be waiting.
const MAX_CREDIT := float(MAX_QUEUE)
## Inputs held before simulating at first (3 ticks: 50 ms at 60 Hz). Adds that
## much delay to what others see of a player, not to the player's own movement.
const JITTER_BUFFER := 3
## The most the buffer grows to after running dry (300 ms at 60 Hz).
const MAX_JITTER_BUFFER := 18
## Ticks without running dry before the buffer shrinks by one (5 s at 60 Hz).
const CALM_TICKS := 300
## Spare inputs are counted over this many ticks (1 s at 60 Hz).
const SPARE_WINDOW := 60
## This many spare inputs (beyond one) are left alone: catching up costs a
## visible hurry, a few ticks of extra delay cost nothing anyone can see.
const SPARE_TOLERANCE := 2
## Spare inputs are simulated one extra per this many ticks (12% faster)...
const CATCH_UP_EVERY := 8
## ...or one extra every tick while more than this many are spare.
const FAST_CATCH_UP_ABOVE := 12
## A sequence number further ahead of the last one than this is refused.
const MAX_SEQ_JUMP := 600

var last_received := -1
## Sequence number of the last input simulated (-1 before the first).
var last_processed := -1
## Inputs refused as invalid (too far ahead), for diagnostics.
var refused := 0
## Inputs dropped because the queue was full (a client sending too fast).
var overflowed := 0

## Waiting until [member target] inputs are queued (at the start, and after
## the queue ran dry).
var buffering := true
## Ticks spent waiting because the queue had run dry (for diagnostics).
var starved_ticks := 0
## Inputs to have in hand before simulating (grows when the queue runs dry).
var target := JITTER_BUFFER

var _queue: Array[MoveInput] = []
var _credit := 0.0
## Spare inputs still to work off, and ticks since the last extra one.
var _spare := 0
var _since_extra := 0
## Smallest queue length during the current window, and the window's length.
var _window_min := MAX_QUEUE
var _window_ticks := 0
var _calm_ticks := 0
## Ran dry and hasn't resumed yet.
var _starving := false


## Adds a decoded batch; returns how many new inputs were queued.
func receive(inputs: Array[MoveInput]) -> int:
	var added := 0
	for input in inputs:
		if input.seq <= last_received:
			continue  # already have it (sent again for loss protection)
		if last_received >= 0 and input.seq - last_received > MAX_SEQ_JUMP:
			refused += 1
			continue
		if _queue.size() >= MAX_QUEUE:
			overflowed += 1
			continue
		_queue.append(input)
		last_received = input.seq
		added += 1
	return added


## Call once per server tick: the inputs to simulate now (0, 1 or 2).
func take_for_tick() -> Array[MoveInput]:
	_credit = minf(_credit + 1.0, MAX_CREDIT)
	var taken: Array[MoveInput] = []
	_calm_ticks += 1
	if _calm_ticks >= CALM_TICKS:
		target = maxi(target - 1, JITTER_BUFFER)
		_calm_ticks = 0
	if _queue.is_empty():
		if not buffering and last_processed >= 0:
			_starving = true
		if _starving:
			# Every tick spent waiting is a tick the buffer was too short.
			starved_ticks += 1
			target = mini(target + 1, MAX_JITTER_BUFFER)
			_calm_ticks = 0
		buffering = true
		return taken
	if buffering:
		if _queue.size() < target:
			return taken
		buffering = false
		_starving = false
		_spare = 0
		_reset_window()
	var allowed := 1
	_since_extra += 1
	if _spare > FAST_CATCH_UP_ABOVE or (_spare > 0 and _since_extra >= CATCH_UP_EVERY):
		allowed = 2
	while taken.size() < allowed and not _queue.is_empty() and _credit >= 1.0:
		var input: MoveInput = _queue.pop_front()
		_credit -= 1.0
		last_processed = input.seq
		taken.append(input)
	if taken.size() == 2:
		_spare -= 1
		_since_extra = 0
	# Inputs that stayed in the queue for a whole window were never needed to
	# bridge a gap: that many (less one, as a margin) are spare.
	_window_min = mini(_window_min, _queue.size())
	_window_ticks += 1
	if _window_ticks >= SPARE_WINDOW:
		_spare = maxi(_window_min - 1 - SPARE_TOLERANCE, 0)
		_reset_window()
	return taken


func _reset_window() -> void:
	_window_min = MAX_QUEUE
	_window_ticks = 0


func size() -> int:
	return _queue.size()
