extends LocalTest
## PlayerSync snapshot interpolation fed with hand-made snapshots; MoveInput
## encoding; ServerInputQueue ordering, duplicates and speed limit.


func module_name() -> String:
	return "sync"


func _feed(sync: PlayerSync, sent: float, arrived: float, position: Vector3, yaw := 0.0) -> void:
	sync.add_snapshot(sent, arrived, position, yaw, 0.0, true)


func run() -> void:
	print("Remote interpolation (PlayerSync)")
	var sync := PlayerSync.new()
	add_child(sync)
	check(not sync.has_state(), "no state before the first update")
	# Sender clock starts at 100 s; local clock at 500 s; 30 ms delivery.
	# Updates every 50 ms, moving 1 m each.
	for i in 6:
		_feed(sync, 100.0 + i * 0.05, 500.03 + i * 0.05, Vector3(i, 0, 0))
	# At local 500.28 the newest update (sent 100.25) just arrived; we draw
	# 100 ms behind it: sender time 100.15 -> x = 3.
	var x: float = sync.sample(500.28).position.x
	check(is_equal_approx(x, 3.0), "draws the player 100 ms in the past (x=%.2f, expected 3)" % x)
	x = sync.sample(500.305).position.x
	check(is_equal_approx(x, 3.5), "blends between updates (x=%.2f, expected 3.5)" % x)

	_feed(sync, 100.1, 500.31, Vector3(-50, 0, 0))
	x = sync.sample(500.31).position.x
	check(x > 3.0, "late, out-of-order update is ignored (x=%.2f)" % x)

	x = sync.sample(501.0).position.x
	check(is_equal_approx(x, 5.0), "holds the last position when updates stop (x=%.2f)" % x)

	# A faster packet lowers the delay estimate by 20 ms: playback catches up
	# gradually (at most 10%% faster) instead of jumping 20 ms ahead.
	_feed(sync, 101.0, 501.01, Vector3(5, 0, 0))
	_feed(sync, 101.05, 501.06, Vector3(6, 0, 0))
	var before: float = sync.sample(501.14).position.x
	var after: float = sync.sample(501.15).position.x
	check(after - before < 0.25, "a better delay estimate doesn't cause a jump (%.2f m in 10 ms)" % (after - before))

	_feed(sync, 101.1, 501.11, Vector3(6, 0, 0), PI - 0.1)
	_feed(sync, 101.15, 501.16, Vector3(6, 0, 0), -PI + 0.1)
	var yaw: float = sync.sample(501.235).yaw
	check(absf(yaw) > PI - 0.15, "yaw turns the short way across +-180 deg (yaw=%.2f)" % yaw)

	_feed(sync, 101.2, 501.21, Vector3(40, 0, 0))
	x = sync.sample(501.3).position.x
	check(is_equal_approx(x, 6.0) or is_equal_approx(x, 40.0), "big jumps snap instead of sliding (x=%.1f)" % x)
	sync.queue_free()
	_test_bursty_delivery()
	_test_rate_limiter()
	var hz := MovementReplicator.snapshot_hz
	var ticks := Engine.physics_ticks_per_second
	Engine.physics_ticks_per_second = 60
	MovementReplicator.snapshot_hz = 20.0
	var at_20 := MovementReplicator.ticks_per_snapshot()
	MovementReplicator.snapshot_hz = 10.0
	var at_10 := MovementReplicator.ticks_per_snapshot()
	Engine.physics_ticks_per_second = 30
	MovementReplicator.snapshot_hz = 20.0
	var slow := MovementReplicator.ticks_per_snapshot()
	MovementReplicator.snapshot_hz = hz
	Engine.physics_ticks_per_second = ticks
	check(at_20 == 3 and at_10 == 6 and slow == 2,
			"snapshots go out every whole number of ticks (60 Hz: 20/s every %d, 10/s every %d; 30 Hz: every %d)" % [at_20, at_10, slow])
	_test_move_input()
	_test_input_queue()


## Snapshots sent every 50 ms of a player walking at 5 m/s, drawn every
## 1/120 s. [param burst]: deliver them in clumps every that many seconds (as
## Wi-Fi does) instead of as sent. Returns frames that froze or jumped in the
## last 4 of 10 seconds, and the delay used at the end.
func _play(burst: float, lose_every := 0) -> Dictionary:
	var sync := PlayerSync.new()
	add_child(sync)
	var next := 0
	var last_x := 0.0
	var bad := 0
	for frame in 1200:
		var now := frame / 120.0
		while next * 0.05 <= now and (burst <= 0.0 or ceilf(next * 0.05 / burst) * burst <= now):
			# lose_every: two in a row lost every that many snapshots.
			if lose_every <= 0 or next % lose_every > 1:
				_feed(sync, next * 0.05, maxf(now, next * 0.05) + 0.03, Vector3(next * 0.25, 0, 0))
			next += 1
		if not sync.has_state():
			continue
		var x: float = sync.sample(now).position.x
		var speed := (x - last_x) * 120.0
		if frame > 720 and (speed < 0.5 or speed > 8.0):
			bad += 1
		last_x = x
	var delay := sync.get_delay()
	sync.queue_free()
	return {"bad": bad, "delay": delay}


func _test_bursty_delivery() -> void:
	var steady := _play(0.0)
	check(steady.bad == 0 and is_equal_approx(steady.delay, PlayerSync.interpolation_delay),
			"steady delivery: smooth at the base delay (%d bad frames, %.0f ms)" % [steady.bad, steady.delay * 1000.0])
	var bursty := _play(0.25)
	check(bursty.bad == 0, "updates in 250 ms bursts: still smooth (%d frozen or jumping frames)" % bursty.bad)
	var lossy := _play(0.0, 40)
	check(lossy.bad == 0, "two snapshots in a row lost every 2 s: still smooth (%d frozen or jumping frames, %.0f ms)"
			% [lossy.bad, lossy.delay * 1000.0])
	check(bursty.delay >= 0.2 and bursty.delay <= PlayerSync.interpolation_delay + PlayerSync.MAX_EXTRA_DELAY,
			"by drawing further behind (%.0f ms)" % (bursty.delay * 1000.0))


func _test_move_input() -> void:
	print("Movement inputs (MoveInput)")
	var a := MoveInput.create(41, Vector2(0.3, -1.0), true, false, 2.9, -0.4)
	var b := MoveInput.create(42, Vector2(2.0, 0.0), false, true, -3.1, 1.6)
	check(b.move.length() <= 1.0 and b.pitch <= MoveInput.MAX_PITCH, "values are clamped")
	var bytes := MoveInput.encode_batch([a, b])
	check(bytes.size() == MoveInput.HEADER_BYTES + 2 * MoveInput.BYTES_PER_INPUT, "%d bytes for two inputs" % bytes.size())
	var back := MoveInput.decode_batch(bytes)
	var same := back.size() == 2
	for i in back.size():
		var want: MoveInput = [a, b][i]
		same = same and back[i].seq == want.seq and back[i].move == want.move and back[i].jump == want.jump \
				and back[i].sprint == want.sprint and back[i].yaw == want.yaw and back[i].pitch == want.pitch
	check(same, "decodes to exactly the (already rounded) values the client simulated with")
	check(absf(a.yaw - 2.9) < 0.0002 and absf(a.pitch + 0.4) < 0.0002, "rounding loses less than 0.0002 rad")
	check(MoveInput.decode_batch(bytes.slice(0, bytes.size() - 1)).is_empty(), "truncated batch refused")
	var big: Array[MoveInput] = []
	for i in MoveInput.MAX_BATCH + 1:
		big.append(MoveInput.create(i, Vector2.ZERO, false, false, 0.0, 0.0))
	check(MoveInput.decode_batch(MoveInput.encode_batch(big)).is_empty(), "oversized batch refused")
	# Six inputs walking straight, then turning: unchanged values are left out.
	var straight: Array[MoveInput] = []
	var turning: Array[MoveInput] = []
	for i in 6:
		straight.append(MoveInput.create(100 + i, Vector2(0, -1), false, true, 1.0, 0.2))
		turning.append(MoveInput.create(100 + i, Vector2(0, -1), i == 3, true, 1.0 + i * 0.01, 0.2))
	var straight_bytes := MoveInput.encode_batch(straight)
	var turning_bytes := MoveInput.encode_batch(turning)
	check(straight_bytes.size() == MoveInput.HEADER_BYTES + 7 + 5 and turning_bytes.size() == MoveInput.HEADER_BYTES + 7 + 5 * 3,
			"repeated values are left out (%d bytes straight, %d turning; were %d)"
			% [straight_bytes.size(), turning_bytes.size(), MoveInput.HEADER_BYTES + 6 * 7])
	var round_trip := true
	for pair in [[straight, straight_bytes], [turning, turning_bytes]]:
		var decoded := MoveInput.decode_batch(pair[1])
		round_trip = round_trip and decoded.size() == 6
		for i in decoded.size():
			var want: MoveInput = pair[0][i]
			round_trip = round_trip and decoded[i].seq == want.seq and decoded[i].move == want.move \
					and decoded[i].jump == want.jump and decoded[i].sprint == want.sprint \
					and decoded[i].yaw == want.yaw and decoded[i].pitch == want.pitch
	check(round_trip, "and filled in again exactly on the server")
	var no_base := straight_bytes.duplicate()
	no_base.encode_u8(MoveInput.HEADER_BYTES, MoveInput.SPRINT)  # first input claims "same as before"
	check(MoveInput.decode_batch(no_base).is_empty(), "a first input without all values is refused")
	var garbage_ok := true
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for trial in 300:
		var junk := PackedByteArray()
		junk.resize(rng.randi_range(0, 70))
		for i in junk.size():
			junk[i] = rng.randi_range(0, 255)
		var decoded := MoveInput.decode_batch(junk)
		garbage_ok = garbage_ok and decoded.size() <= MoveInput.MAX_BATCH
	check(garbage_ok, "random bytes never decode to more than a batch (no crash)")


func _inputs(first: int, count: int) -> Array[MoveInput]:
	var batch: Array[MoveInput] = []
	for i in count:
		batch.append(MoveInput.create(first + i, Vector2(0, -1), false, false, 0.0, 0.0))
	return batch


func _test_input_queue() -> void:
	print("Server input queue (ServerInputQueue)")
	var queue := ServerInputQueue.new()
	check(queue.receive(_inputs(0, 2)) == 2, "first batch queued")
	check(queue.take_for_tick().is_empty(), "waits until a few inputs are in hand")
	check(queue.receive(_inputs(0, 6)) == 4, "inputs sent again are queued once (4 new of 6)")
	var taken := queue.take_for_tick()
	check(taken.size() == 1 and taken[0].seq == 0, "then simulates one per tick")
	while queue.size() > 0:
		queue.take_for_tick()
	check(queue.take_for_tick().is_empty() and queue.buffering and queue.starved_ticks == 1,
			"ran dry: counts it and waits for a few inputs again")
	queue.take_for_tick()
	check(queue.target == ServerInputQueue.JITTER_BUFFER + 2, "the buffer grows by the ticks spent waiting (%d)" % queue.target)
	check(queue.receive(_inputs(3, 1)) == 0, "already-simulated input ignored")
	check(queue.receive(_inputs(5000, 1)) == 0 and queue.refused == 1, "input far ahead refused")
	_test_queue_timing()
	# A cheating client sends 10 s of inputs within 1 s: it only gets real time.
	var cheat := ServerInputQueue.new()
	var simulated := 0
	var next := 0
	for tick in 60:
		for burst in 10:
			cheat.receive(_inputs(next, 1))
			next += 1
		simulated += cheat.take_for_tick().size()
	check(simulated <= 60, "flooding inputs moves no faster than real time (%d ticks simulated in 60)" % simulated)
	check(cheat.size() <= ServerInputQueue.MAX_QUEUE and cheat.overflowed > 0, "the queue stays bounded (%d waiting)" % cheat.size())


## Simulates a client sending 2 inputs every 2 ticks for 20 s; [param burst]:
## its packets arrive in clumps every that many ticks instead. [param hitch]:
## nothing arrives for that many ticks at 10 s. Returns the server's ticks
## that simulated nothing or two inputs in the last 5 s, and the delay
## (inputs in hand) at the end.
func _run_queue(burst: int, hitch: int) -> Dictionary:
	var queue := ServerInputQueue.new()
	var pending: Array[MoveInput] = []
	var next := 0
	var uneven := 0
	for tick in 1200:
		if tick % 2 == 0:
			pending.append_array(_inputs(next, 2))
			next += 2
		var held := hitch > 0 and tick >= 600 and tick < 600 + hitch
		if not held and (burst <= 1 or tick % burst == 0):
			queue.receive(pending)
			pending.clear()
		var count := queue.take_for_tick().size()
		if tick >= 900 and count != 1:
			uneven += 1
	return {"uneven": uneven, "delay": queue.size(), "target": queue.target}


func _test_queue_timing() -> void:
	var steady := _run_queue(1, 0)
	check(steady.uneven == 0 and steady.delay <= ServerInputQueue.JITTER_BUFFER,
			"steady arrival: one input per tick, %d in hand" % steady.delay)
	var bursty := _run_queue(12, 0)
	check(bursty.uneven == 0, "inputs in 200 ms bursts: settles to one per tick (%d uneven ticks in the last 5 s, %d in hand)"
			% [bursty.uneven, bursty.delay])
	var hitch := _run_queue(1, 30)
	check(hitch.uneven <= 3 and hitch.delay <= ServerInputQueue.JITTER_BUFFER + 8,
			"after a 0.5 s hitch the backlog is worked off within 10 s (%d in hand, %d uneven ticks)" % [hitch.delay, hitch.uneven])


func _test_rate_limiter() -> void:
	print("Rate limits (RateLimiter)")
	var limiter := RateLimiter.new("test", 10.0, 5.0)
	var allowed := 0
	for i in 20:
		if limiter.allow(7, 1000):
			allowed += 1
	check(allowed == 5 and limiter.refused == 15, "a burst is cut off after %d requests (%d refused)" % [allowed, limiter.refused])
	check(limiter.allow(8, 1000), "other peers are not affected")
	check(not limiter.allow(7, 1050) and limiter.allow(7, 1100), "then one more every 1/rate seconds")
	var steady := 0
	for i in 100:
		if limiter.allow(9, 2000 + i * 100):
			steady += 1
	check(steady == 100, "a sender within the rate is never refused (%d of 100 at 10/s)" % steady)
