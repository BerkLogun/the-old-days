## Repeatable rendering benchmark of a generated map (or of the playable street)
## through the game's own retro view (embedded Main, hosts a local game, saves
## nothing). Needs a window (not --headless); keep it on top and uncovered,
## macOS stops drawing covered windows:
##   godot --always-on-top --path . res://tests/mapgen/map_bench.tscn -- --map=<id> --out=<file.json>
##   godot --always-on-top --path . res://tests/mapgen/map_bench.tscn -- --street --out=<file.json>
## Options (after "--"):
##   --map=<id>          generated map (default buca_prototype)
##   --street            the playable street (game/world/world.tscn) instead, for reference
##   --out=<file.json>   results (default user://map_bench/<id>.json)
##   --spawns=<n>        eye-level spawn points used (default 8), 4 headings each
##   --views=<file.json> these eye-level views instead of the spawn points (the
##                       map_shots.gd format: [{"name", "x", "y", "heading", "pitch"}, ...],
##                       local metres east/north, heading in degrees ccw from east)
##   --frames=<n>        frames measured per view (default 120, after WARMUP_FRAMES)
##   --shots=<folder>    also save a screenshot per view (PNG, retro view)
##   Experiments (runtime only, nothing is saved):
##   --shadows=off       Sun without shadows
##   --occlusion=on|off  GameViewport.use_occlusion_culling
##   --far=<m>           camera far plane (default: what the world sets)
##   --lod-bias=<x>      scales every GeometryInstance3D visibility range (1 = as built)
##   --render=<k>:<v>,.. game/world/generated_map.gd overrides, e.g.
##                       shadows_all:true,lod:false,draw_distance_m:300,lod_distance_m:90
##                       (separate with ";" when a value holds commas: no_shadow:["Terrain","Roads"];lod:false)
##   --occluders=collision  OccluderInstance3D per chunk built from the BuildingCollision
##                       shapes (experiment; use with --occlusion=on)
##
## VSync is turned off and the frame rate uncapped while it runs, so frame
## times are the real cost. Per view it records the averages over the frames of:
##   frame_ms         wall time between frames (Time.get_ticks_usec in _process)
##   cpu_ms, gpu_ms   RenderingServer.viewport_get_measured_render_time_cpu/gpu of
##                    the GameViewport (+ frame setup time, the culling, in setup_ms)
##   draw_calls, objects, primitives   viewport_get_render_info, VISIBLE pass
##   shadow_draw_calls, shadow_objects, shadow_primitives   same, SHADOW pass
## and once: video/texture/buffer memory (Performance monitors, MiB).
## Prints "[MapBench] <view>: ..." per view and "[MapBench] avg: ..." at the end.
extends Node

const MAIN_SCENE := "res://game/core/main.tscn"
const WORLD_SCENE := "res://tests/mapgen/mapgen_world.tscn"
const Loader := preload("res://tests/mapgen/generated_map_loader.gd")
const GeneratedMap := preload("res://game/world/generated_map.gd")
const PORT := 7803
const TEST_SETTINGS := "user://mapgen_bench_settings.cfg"
const TEST_SERVERS_CACHE := "user://mapgen_bench_servers_cache.json"
const WARMUP_FRAMES := 30
const PITCH := 0.04
## Street reference views: tests/street_shots.gd's places (eye position, yaw, pitch).
const STREET_VIEWS := [
	["street", Vector3(-27.0, 0.02, 1.5), -PI * 0.5, 0.06],
	["shops", Vector3(-21.0, 0.11, 4.6), 0.0, 0.2],
	["bakkal", Vector3(-26.5, 0.11, -5.1), 0.0, -0.6],
	["entrance", Vector3(-6.2, 0.11, -3.6), 0.25, 0.12],
	["kiosk", Vector3(14.0, 0.0, 5.5), -2.1, 0.0],
	["park", Vector3(-14.0, 0.0, 22.0), -0.8, 0.08],
	["platform", Vector3(-22.0, 2.0, 20.0), 0.3, 0.12],
]
const KEYS := ["frame_ms", "cpu_ms", "gpu_ms", "setup_ms", "draw_calls", "objects", "primitives",
		"shadow_draw_calls", "shadow_objects", "shadow_primitives"]

var _frame_times: Array[float] = []
var _last_usec := 0
var _sampling := false


func _ready() -> void:
	Settings.path = TEST_SETTINGS  # never the player's own settings
	MainMenu.list_url = ""
	MainMenu.cache_path = TEST_SERVERS_CACHE
	var options := Main.parse_options(OS.get_cmdline_user_args())
	var street := options.has("street")
	var map_id := "street" if street else String(options.get("map", Loader.DEFAULT_MAP))
	if not street:
		Loader.map_override = map_id
	var experiments := {}
	if options.has("render"):
		var over := {}
		var spec := String(options["render"])
		for item in spec.split(";" if spec.contains(";") else ",", false):
			var kv := item.split(":", true, 1)
			over[kv[0]] = str_to_var(kv[1]) if kv.size() > 1 else true
		GeneratedMap.overrides = over
		experiments["render"] = over
	var out := String(options.get("out", "user://map_bench/%s.json" % map_id))
	DirAccess.make_dir_recursive_absolute(out.get_base_dir())
	var shots := String(options.get("shots", ""))
	if not shots.is_empty():
		DirAccess.make_dir_recursive_absolute(shots)
	var frames := int(options.get("frames", "120"))
	var max_spawns := int(options.get("spawns", "8"))

	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	OS.low_processor_usage_mode = false

	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	if not street:
		main.world_scene = load(WORLD_SCENE) as PackedScene
	add_child(main)
	await get_tree().process_frame
	main._host("Berk", PORT)
	await get_tree().process_frame
	var world := main.get_world()
	var player := world.get_local_player()
	var hud := get_tree().get_first_node_in_group(Hud.GROUP) as CanvasItem
	if hud != null:
		hud.hide()
	var viewport := world.get_viewport()
	var vp := viewport.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)

	if options.get("shadows", "on") == "off":
		var sun := world.get_node_or_null("Sun") as DirectionalLight3D
		if sun != null:
			sun.shadow_enabled = false
		experiments["shadows"] = "off"
	if options.has("occlusion"):
		viewport.use_occlusion_culling = options["occlusion"] == "on"
		experiments["occlusion"] = options["occlusion"]
	if options.has("lod-bias"):
		var bias := float(options["lod-bias"])
		for node in world.find_children("*", "GeometryInstance3D", true, false):
			var gi := node as GeometryInstance3D
			if gi.visibility_range_end > 0.0:
				gi.visibility_range_end *= bias
			gi.visibility_range_begin *= bias
		experiments["lod_bias"] = bias
	if options.get("occluders", "") == "collision":
		experiments["occluders"] = "collision (%d triangles)" % _occluders_from_collision(world)
	var camera := player.get_node("CameraPivot/Camera3D") as Camera3D
	# Let the map settle (imports, shaders) before measuring.
	await get_tree().create_timer(1.5).timeout
	if options.has("far"):
		camera.far = float(options["far"])
		experiments["far"] = camera.far

	var views := []  # [name, position, yaw, pitch]
	if street:
		views = STREET_VIEWS
	else:
		var spawns := world.get_node("SpawnPoints").get_children()
		if options.has("views"):
			spawns = []
			var space := world.get_world_3d().direct_space_state
			for v: Dictionary in JSON.parse_string(FileAccess.get_file_as_string(String(options["views"]))):
				var x := float(v.get("x", 0.0))
				var z := -float(v.get("y", 0.0))
				var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(x, 500, z), Vector3(x, -500, z)))
				var ground := float(hit.position.y) if not hit.is_empty() else 0.0
				views.append([String(v.get("name", "view")), Vector3(x, ground + 0.05, z),
						deg_to_rad(float(v.get("heading", 0.0))) - PI * 0.5, float(v.get("pitch", PITCH))])
		for k in mini(spawns.size(), max_spawns):
			var spawn := spawns[k] as Node3D
			for q in 4:
				views.append(["spawn_%d_%d" % [k + 1, q * 90], spawn.global_position,
						spawn.global_rotation.y + q * PI * 0.5, PITCH])

	var results := []
	for view: Array in views:
		player.teleport(Transform3D(Basis(Vector3.UP, view[2]), view[1]))
		player.set_look(view[2], view[3])
		var r := await _measure(vp, frames)
		r["view"] = view[0]
		r["position"] = [view[1].x, view[1].y, view[1].z]
		results.append(r)
		print("[MapBench] %s: %s" % [view[0], _line(r)])
		if not shots.is_empty():
			await RenderingServer.frame_post_draw
			get_viewport().get_texture().get_image().save_png(shots.path_join(String(view[0]) + ".png"))

	var avg := {}
	for key: String in KEYS:
		var total := 0.0
		for r: Dictionary in results:
			total += float(r[key])
		avg[key] = total / maxf(1.0, results.size())
	var worst := 0.0
	for r: Dictionary in results:
		worst = maxf(worst, float(r["frame_ms"]))
	avg["frame_ms_worst_view"] = worst
	var mib := 1.0 / (1024.0 * 1024.0)
	var memory := {
		"video_mib": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) * mib,
		"texture_mib": Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) * mib,
		"buffer_mib": Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED) * mib,
		"static_mib": Performance.get_monitor(Performance.MEMORY_STATIC) * mib,
		"nodes": Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
	}
	print("[MapBench] avg: %s, worst view %.2f ms" % [_line(avg), worst])
	print("[MapBench] memory: video %.1f MiB (textures %.1f, buffers %.1f), static %.1f MiB, %d nodes" % [
			memory.video_mib, memory.texture_mib, memory.buffer_mib, memory.static_mib, memory.nodes])
	var doc := {"map": map_id, "frames": frames, "experiments": experiments, "views": results,
			"average": avg, "memory": memory, "camera_far": camera.far,
			"adapter": RenderingServer.get_video_adapter_name(),
			"window": [get_viewport().get_visible_rect().size.x, get_viewport().get_visible_rect().size.y],
			"game_viewport": [viewport.size.x, viewport.size.y] if viewport is SubViewport else []}
	var f := FileAccess.open(out, FileAccess.WRITE)
	f.store_string(JSON.stringify(doc, "\t"))
	f.close()
	print("[MapBench] saved ", ProjectSettings.globalize_path(out))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SETTINGS))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SERVERS_CACHE))
	main.quit()


## One OccluderInstance3D per chunk from its BuildingCollision trimesh (the plain
## building prisms). Returns the occluder triangle count.
func _occluders_from_collision(world: Node) -> int:
	var tris := 0
	for body in world.find_children("BuildingCollision*", "StaticBody3D", true, false):
		for shape_node in body.find_children("*", "CollisionShape3D", true, false):
			var shape := (shape_node as CollisionShape3D).shape as ConcavePolygonShape3D
			if shape == null:
				continue
			var faces := shape.get_faces()
			var indices := PackedInt32Array()
			indices.resize(faces.size())
			for k in faces.size():
				indices[k] = k
			var occ := ArrayOccluder3D.new()
			occ.set_arrays(faces, indices)
			var inst := OccluderInstance3D.new()
			inst.occluder = occ
			(shape_node as Node3D).add_child(inst)
			tris += faces.size() / 3
	return tris


func _process(_delta: float) -> void:
	var now := Time.get_ticks_usec()
	if _sampling and _last_usec > 0:
		_frame_times.append((now - _last_usec) / 1000.0)
	_last_usec = now


func _measure(vp: RID, frames: int) -> Dictionary:
	for k in WARMUP_FRAMES:
		await get_tree().process_frame
	var sums := {}
	for key: String in KEYS:
		sums[key] = 0.0
	_frame_times.clear()
	_sampling = true
	for k in frames:
		await RenderingServer.frame_post_draw
		sums.cpu_ms += RenderingServer.viewport_get_measured_render_time_cpu(vp)
		sums.gpu_ms += RenderingServer.viewport_get_measured_render_time_gpu(vp)
		sums.setup_ms += RenderingServer.get_frame_setup_time_cpu()
		for pass_type: int in [RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE,
				RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW]:
			var prefix := "" if pass_type == RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE else "shadow_"
			sums[prefix + "draw_calls"] += RenderingServer.viewport_get_render_info(vp, pass_type,
					RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME)
			sums[prefix + "objects"] += RenderingServer.viewport_get_render_info(vp, pass_type,
					RenderingServer.VIEWPORT_RENDER_INFO_OBJECTS_IN_FRAME)
			sums[prefix + "primitives"] += RenderingServer.viewport_get_render_info(vp, pass_type,
					RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME)
	_sampling = false
	var r := {}
	for key: String in KEYS:
		r[key] = float(sums[key]) / frames
	var ft := 0.0
	for t in _frame_times:
		ft += t
	r["frame_ms"] = ft / maxf(1.0, _frame_times.size())
	return r


func _line(r: Dictionary) -> String:
	return "%.0f draw calls (+%.0f shadow), %.0f objects (+%.0f), %.0fk primitives (+%.0fk), frame %.2f ms, cpu %.2f ms, gpu %.2f ms, setup %.2f ms" % [
			r.draw_calls, r.shadow_draw_calls, r.objects, r.shadow_objects, r.primitives / 1000.0,
			r.shadow_primitives / 1000.0, r.frame_ms, r.cpu_ms, r.gpu_ms, r.setup_ms]
