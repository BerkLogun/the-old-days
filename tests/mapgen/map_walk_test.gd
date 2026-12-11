## Walks the local player over a generated map with the real movement code
## (hosts a game through an embedded Main, like tests/street_shots.gd, with
## Main.world_scene = tests/mapgen/mapgen_world.tscn; an embedded Main saves
## nothing). Headless:
##   godot --headless --path . res://tests/mapgen/map_walk_test.tscn -- --map=<id>
## Options: --map=<id> (default buca_prototype), --walk-m=<metres along the road,
## default 30>, --spawn=<n> (1-based; default: try the spawn points in order until
## one passes).
##
## From a spawn point (they face along a road) the player turns to the
## nearest heading (within 40 degrees, or back the other way) that is clear of
## buildings for --walk-m metres, holds W as a player would, then looks sideways
## for the nearest sidewalk (a SidewalkCollision body within 15 m; stepping off
## first if the walk ended on one) and walks onto it across the curb. Every
## physics tick it records whether the player is on the floor and casts a ray
## down to the ground under it: the player must never be below the ground and,
## when on the floor, stand on it (within MAX_GROUND_GAP). A curb counts as
## crossed when the ground under the player turns from Terrain* to Sidewalk*
## (curb_step = the largest such ground step).
##
## Output: "[MapWalk] key=value" lines per attempt (spawn=<n> ...), then
##   [MapWalk] walked_m=<road metres> curb_crossed=true|false curb_ups=<n> curb_step=<m> floor_ratio=<0..1>
##             min_y=<m> max_y=<m> max_ground_gap=<m> below_ground_ticks=<n> no_ground_ticks=<n>
##   [MapWalk] result=pass|fail
## Exit 0 on pass, 1 on fail.
extends Node

const MAIN_SCENE := "res://game/core/main.tscn"
const WORLD_SCENE := "res://tests/mapgen/mapgen_world.tscn"
const Loader := preload("res://tests/mapgen/generated_map_loader.gd")
const PORT := 7801
const TIMEOUT_SEC := 300.0
const MIN_ROAD_M := 20.0
const MIN_FLOOR_RATIO := 0.9
## Largest allowed height between the player's feet and the ground below while on the floor.
const MAX_GROUND_GAP := 0.25
const SIDEWALK_SEARCH_M := 15.0
const TEST_SETTINGS := "user://mapgen_test_settings.cfg"
const TEST_SERVERS_CACHE := "user://mapgen_test_servers_cache.json"

var _player: Player
var _space: PhysicsDirectSpaceState3D
var _stats := {}


func _ready() -> void:
	Settings.path = TEST_SETTINGS  # never the player's own settings
	# Nor the menu's server list cache: fetch no list at all (like tests/test_local.gd).
	MainMenu.list_url = ""
	MainMenu.cache_path = TEST_SERVERS_CACHE
	get_tree().create_timer(TIMEOUT_SEC).timeout.connect(func() -> void:
		print("[MapWalk] result=fail (timed out)")
		get_tree().quit(1))
	var options := Main.parse_options(OS.get_cmdline_user_args())
	Loader.map_override = String(options.get("map", Loader.DEFAULT_MAP))
	var walk_m := float(options.get("walk-m", "30"))
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	main.world_scene = load(WORLD_SCENE) as PackedScene
	add_child(main)
	await get_tree().process_frame
	main._host("Walker", PORT)
	await get_tree().process_frame
	var world := main.get_world()
	_player = world.get_local_player()
	if _player == null:
		print("[MapWalk] problem: no local player")
		print("[MapWalk] result=fail")
		await _quit(main, false)
		return
	_space = _player.get_world_3d().direct_space_state
	var spawns := world.get_node("SpawnPoints").get_children()
	print("[MapWalk] map=%s spawn_points=%d" % [Loader.map_override, spawns.size()])
	var order: Array[int] = []
	if options.has("spawn"):
		order.append(clampi(int(options["spawn"]) - 1, 0, spawns.size() - 1))
	else:
		for k in spawns.size():
			order.append(k)
	var passed := false
	for k in order:
		var result := await _attempt(spawns[k] as Node3D, walk_m)
		print("[MapWalk] spawn=%d %s" % [k + 1, _format(result)])
		if result.ok:
			print("[MapWalk] %s" % _format(result))
			passed = true
			break
	print("[MapWalk] result=%s" % ("pass" if passed else "fail"))
	await _quit(main, passed)


func _quit(main: Main, ok: bool) -> void:
	Network.leave()
	if Network.is_closing():
		await Network.transport_closed
	main.queue_free()
	await get_tree().process_frame
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SETTINGS))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SERVERS_CACHE))
	get_tree().quit(0 if ok else 1)


## Walks from [param spawn]: along the road, then onto the nearest sidewalk.
func _attempt(spawn: Node3D, walk_m: float) -> Dictionary:
	var yaw := _clear_heading(spawn.global_position, spawn.global_rotation.y, walk_m)
	_player.teleport(Transform3D(Basis(Vector3.UP, yaw), spawn.global_position))
	_player.set_look(yaw, 0.0)
	await _steps(45, &"")  # settle on the ground (not measured)
	_reset_stats()
	var start := _player.global_position
	var max_ticks := int(walk_m / _player.walk_speed * Engine.physics_ticks_per_second * 1.5)
	var blocked_by := ""
	var last_check := start
	Input.action_press(&"move_forward")
	for t in max_ticks:
		await get_tree().physics_frame
		_measure()
		if _flat_distance(start, _player.global_position) >= walk_m:
			break
		if t % 30 == 29:
			if _flat_distance(last_check, _player.global_position) < 0.3:
				var hit := _player.get_last_slide_collision()
				blocked_by = String((hit.get_collider() as Node).name) if hit != null else "?"
				break
			last_check = _player.global_position
	Input.action_release(&"move_forward")
	var walked := _flat_distance(start, _player.global_position)
	if not blocked_by.is_empty():
		print("[MapWalk] stopped after %.1f m: blocked by %s at %s" % [walked, blocked_by, _player.global_position])
	await _steps(20, &"")

	# Across the curb: off the sidewalk first if the walk ended on one, then
	# onto the nearest sidewalk beside the road.
	var side_yaw := _player.global_rotation.y
	if _floor_name().begins_with("Sidewalk"):
		await _walk_onto("Terrain", side_yaw)
	var onto := await _walk_onto("Sidewalk", side_yaw)
	var ratio := float(_stats.floor_ticks) / maxi(1, _stats.ticks)
	var result := {"walked_m": walked, "curb_crossed": onto and _stats.curb_ups > 0, "curb_ups": _stats.curb_ups,
			"curb_step": _stats.curb_step, "floor_ratio": ratio,
			"min_y": _stats.min_y, "max_y": _stats.max_y, "max_ground_gap": _stats.max_gap,
			"below_ground_ticks": _stats.below, "no_ground_ticks": _stats.no_ground}
	result.ok = walked >= MIN_ROAD_M and result.curb_crossed and ratio >= MIN_FLOOR_RATIO \
			and _stats.below == 0 and _stats.no_ground == 0 and _stats.max_gap <= MAX_GROUND_GAP
	return result


func _reset_stats() -> void:
	_stats = {"ticks": 0, "floor_ticks": 0, "min_y": INF, "max_y": -INF, "max_gap": 0.0,
			"below": 0, "no_ground": 0, "curb_ups": 0, "curb_step": 0.0, "last_floor": "", "last_ground_y": 0.0}


## The heading closest to [param yaw] (within +-40 degrees, or the reverse
## direction) along which nothing but ground lies for [param length] metres:
## roads bend, and walking into a wall tests nothing.
func _clear_heading(at: Vector3, yaw: float, length: float) -> float:
	var best_yaw := yaw
	var best_run := -1.0
	for base: float in [0.0, PI]:
		for k: int in [0, 1, -1, 2, -2, 3, -3, 4, -4]:
			var candidate := yaw + base + deg_to_rad(10.0 * k)
			var run := _clear_run(at, candidate, length)
			if run > best_run + 0.5:
				best_run = run
				best_yaw = candidate
			if best_run >= length:
				return best_yaw
	return best_yaw


func _clear_run(at: Vector3, yaw: float, length: float) -> float:
	var forward := Basis(Vector3.UP, yaw) * Vector3.FORWARD
	var last_y := at.y
	var s := 1.0
	while s <= length + 1.0:
		var hit := _ground(at + forward * s + Vector3.UP * 40.0, 80.0)
		if hit.is_empty() or String((hit.collider as Node).name).begins_with("Building") \
				or absf((hit.position as Vector3).y - last_y) > 0.4:
			return s - 1.0
		last_y = (hit.position as Vector3).y
		s += 1.0
	return length + 1.0


## Looks sideways (both sides of [param yaw]) for the nearest ground whose
## body name starts with [param prefix] and walks onto it.
func _walk_onto(prefix: String, yaw: float) -> bool:
	var at := _player.global_position
	var right := Basis(Vector3.UP, yaw) * Vector3.RIGHT
	var best := INF
	var best_dir := Vector3.ZERO
	var d := 0.8
	while d <= SIDEWALK_SEARCH_M and best == INF:
		for side: float in [1.0, -1.0]:
			var hit := _ground(at + right * side * d + Vector3.UP * 3.0, 8.0)
			if best == INF and not hit.is_empty() and String((hit.collider as Node).name).begins_with(prefix):
				best = d
				best_dir = right * side
		d += 0.5
	if best == INF:
		print("[MapWalk] problem: no %s ground within %.0f m of %s" % [prefix, SIDEWALK_SEARCH_M, at])
		return false
	_player.set_look(atan2(-best_dir.x, -best_dir.z), 0.0)  # yaw 0 faces -Z
	await get_tree().physics_frame
	var start := _player.global_position
	Input.action_press(&"move_forward")
	var arrived := false
	for t in int(Engine.physics_ticks_per_second * (best + 3.0) / _player.walk_speed):
		await get_tree().physics_frame
		_measure()
		if _floor_name().begins_with(prefix) and _player.is_on_floor() \
				and _flat_distance(start, _player.global_position) >= best + 0.4:
			arrived = true
			break
	Input.action_release(&"move_forward")
	await _steps(10, &"")
	print("[MapWalk] onto %s: %.1f m to the side, arrived: %s, height change %.2f m" % [
			prefix, best, arrived, _player.global_position.y - start.y])
	return arrived


## Name of the body straight under the player's feet ("" if none).
func _floor_name() -> String:
	var under := _ground(_player.global_position + Vector3.UP * 0.3, 1.0)
	return "" if under.is_empty() else String((under.collider as Node).name)


func _steps(count: int, action: StringName) -> void:
	if action != &"":
		Input.action_press(action)
	for k in count:
		await get_tree().physics_frame
	if action != &"":
		Input.action_release(action)


## One tick of bookkeeping: floor, height, ground below.
func _measure() -> void:
	var p := _player.global_position
	_stats.ticks += 1
	if _player.is_on_floor():
		_stats.floor_ticks += 1
	_stats.min_y = minf(_stats.min_y, p.y)
	_stats.max_y = maxf(_stats.max_y, p.y)
	var hit := _ground(p + Vector3.UP * 1.0, 60.0)
	if hit.is_empty():
		_stats.no_ground += 1
		return
	var ground_y: float = (hit.position as Vector3).y
	if p.y < ground_y - 0.05:
		_stats.below += 1
	# A curb climbed: the ground under the player turns from road/terrain to sidewalk.
	var floor_name := String((hit.collider as Node).name)
	if floor_name.begins_with("Sidewalk") and String(_stats.last_floor).begins_with("Terrain"):
		_stats.curb_ups += 1
		_stats.curb_step = maxf(_stats.curb_step, ground_y - float(_stats.last_ground_y))
	_stats.last_floor = floor_name
	_stats.last_ground_y = ground_y
	if _player.is_on_floor():
		_stats.max_gap = maxf(_stats.max_gap, absf(p.y - ground_y))


## The first collision straight below [param from] (not the player), within [param depth].
func _ground(from: Vector3, depth: float) -> Dictionary:
	var query := PhysicsRayQueryParameters3D.create(from, from + Vector3.DOWN * depth)
	query.exclude = [_player.get_rid()]
	return _space.intersect_ray(query)


func _flat_distance(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


func _format(r: Dictionary) -> String:
	return "walked_m=%.2f curb_crossed=%s curb_ups=%d curb_step=%.3f floor_ratio=%.3f min_y=%.3f max_y=%.3f max_ground_gap=%.3f below_ground_ticks=%d no_ground_ticks=%d" % [
			r.walked_m, r.curb_crossed, r.curb_ups, r.curb_step, r.floor_ratio, r.min_y, r.max_y, r.max_ground_gap,
			r.below_ground_ticks, r.no_ground_ticks]
