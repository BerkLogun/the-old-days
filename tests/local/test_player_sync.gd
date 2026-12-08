extends LocalTest
## PlayerSync snapshot interpolation, fed with hand-made updates.


func module_name() -> String:
	return "sync"


func _feed(sync: PlayerSync, sent: float, arrived: float, position: Vector3, yaw := 0.0) -> void:
	sync.net_time = sent
	sync.net_position = position
	sync.net_yaw = yaw
	sync.net_pitch = 0.0
	sync.net_on_floor = true
	sync.record_snapshot(arrived)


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
