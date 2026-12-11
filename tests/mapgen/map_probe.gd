## Headless check of a generated map (tools/mapgen export output):
##   godot --headless --path <project> res://tests/mapgen/map_probe.tscn -- --map=<id>
## Options (after "--"): --map=<id> (default buca_prototype), --grid=<metres>
## between downward rays (default 4), --min-hit-ratio=<0..1> (default 0.9).
##
## Loads res://generated_maps/<id>/map.tscn and checks:
## - every chunk (Chunks/*) has at least one StaticBody3D with a collision shape
##   (the "-colonly" objects import as trimesh bodies);
## - every drawn mesh surface uses a game material res://assets/materials/M_Map*.tres
##   (model_post_import.gd swapped it in) and that material is a retro ShaderMaterial
##   (shaders/retro_world or retro_model);
## - rays cast straight down on a grid over each chunk's bounds (metadata/bounds)
##   hit collision, and so does a ray below every spawn point (within SPAWN_RAY m).
##
## Output: one "[MapProbe] key=value" line per key, in this order:
##   map=<id>
##   chunks=<n>                      Chunks/* nodes
##   chunks_without_collision=<n>    fail if > 0
##   collision_bodies=<n>            StaticBody3D nodes with a shape
##   collision_shapes=<n>            CollisionShape3D nodes with a shape
##   trimesh_shapes=<n>              of which ConcavePolygonShape3D
##   mesh_instances=<n>
##   mesh_surfaces=<n>
##   triangles=<n>                   drawn triangles (all surfaces)
##   materials=<M_A,M_B,...>         distinct game materials in use
##   materials_unresolved=<n>        surfaces without an M_Map*.tres; fail if > 0
##   materials_non_retro=<n>         surfaces whose material is not a retro ShaderMaterial; fail if > 0
##   grid_rays=<n>
##   grid_hits=<n>
##   grid_hit_ratio=<0.000..1.000>   fail if < --min-hit-ratio
##   hit_bodies=<Name:n,...>         which bodies the grid rays hit
##   spawn_points=<n>                fail if 0
##   spawn_hits=<n>                  fail if != spawn_points
##   spawn_max_drop=<metres>         largest distance from a spawn marker down to the ground
##   render_script=<0|1>             map root runs game/world/generated_map.gd (old maps: 0)
##   lod_far_cells=<n>               BuildingsLod_* meshes (drawn lod_distance..draw_distance)
##   lod_near_cells=<n>              Buildings_* meshes
##   lod_near_orphans=<n>            Buildings_* cells that neither follow a far cell nor stop
##                                   at the draw distance; fail if > 0
##   shadow_casters_flat=<n>         Terrain/Roads/Sidewalks/Paths/Green meshes casting shadows; fail if > 0
##   errors=<n>                      problems loading (missing map, no Chunks); fail if > 0
##   result=pass|fail
## Problems are also printed as "[MapProbe] problem: <text>" lines (not key=value).
## Exit code 0 on pass, 1 on fail.
extends Node3D

const MATERIALS_DIR := "res://assets/materials/"
const MATERIAL_PREFIX := "M_Map"
const RETRO_SHADERS := ["res://shaders/retro_model.gdshader", "res://shaders/retro_world.gdshader"]
## A spawn marker must have ground within this distance below it.
const SPAWN_RAY := 3.0
const MAX_PROBLEMS_SHOWN := 20
const TIMEOUT_SEC := 600.0

var _problems: Array[String] = []
var _errors := 0


func _ready() -> void:
	get_tree().create_timer(TIMEOUT_SEC).timeout.connect(func() -> void:
		print("[MapProbe] problem: timed out after %d s" % TIMEOUT_SEC)
		print("[MapProbe] result=fail")
		get_tree().quit(1))
	var options := {"map": "buca_prototype", "grid": "4", "min-hit-ratio": "0.9"}
	for arg in OS.get_cmdline_user_args():
		var parts := arg.trim_prefix("--").split("=", true, 1)
		options[parts[0]] = parts[1] if parts.size() > 1 else ""
	var ok := await _probe(String(options["map"]), maxf(0.5, float(options["grid"])),
			float(options["min-hit-ratio"]))
	get_tree().quit(0 if ok else 1)


func _probe(map_id: String, grid: float, min_ratio: float) -> bool:
	_out("map", map_id)
	var path := "res://generated_maps/%s/map.tscn" % map_id
	if not ResourceLoader.exists(path):
		_problem("no %s" % path)
		_errors += 1
		return _finish(false)
	var map := (load(path) as PackedScene).instantiate() as Node3D
	add_child(map)
	var chunks := map.get_node_or_null("Chunks")
	if chunks == null:
		_problem("map.tscn has no Chunks node")
		_errors += 1
		return _finish(false)
	# Let the physics server take the bodies in.
	await get_tree().physics_frame
	await get_tree().physics_frame

	# Collision per chunk.
	var without := 0
	var bodies := 0
	var shapes := 0
	var trimesh := 0
	for chunk in chunks.get_children():
		var found := _collision_of(chunk)
		bodies += found.bodies
		shapes += found.shapes
		trimesh += found.trimesh
		if found.shapes == 0:
			without += 1
			_problem("%s has no collision" % chunk.name)
	_out("chunks", chunks.get_child_count())
	_out("chunks_without_collision", without)
	_out("collision_bodies", bodies)
	_out("collision_shapes", shapes)
	_out("trimesh_shapes", trimesh)

	# Materials.
	var stats := {"instances": 0, "surfaces": 0, "triangles": 0, "unresolved": 0, "non_retro": 0, "names": {}}
	_check_meshes(chunks, stats)
	_out("mesh_instances", stats.instances)
	_out("mesh_surfaces", stats.surfaces)
	_out("triangles", stats.triangles)
	var names: Array = (stats.names as Dictionary).keys()
	names.sort()
	_out("materials", ",".join(names))
	_out("materials_unresolved", stats.unresolved)
	_out("materials_non_retro", stats.non_retro)

	# Downward rays on a grid over every chunk.
	var space := get_world_3d().direct_space_state
	var rays := 0
	var hits := 0
	var hit_bodies := {}
	for chunk: Node in chunks.get_children():
		var bounds: AABB = chunk.get_meta(&"bounds", AABB())
		if bounds.size == Vector3.ZERO:
			_problem("%s has no metadata/bounds" % chunk.name)
			continue
		var top := bounds.end.y + 50.0
		var bottom := bounds.position.y - 50.0
		var x := bounds.position.x + grid * 0.5
		while x < bounds.end.x:
			var z := bounds.position.z + grid * 0.5
			while z < bounds.end.z:
				rays += 1
				var hit := _ray(space, Vector3(x, top, z), Vector3(x, bottom, z))
				if not hit.is_empty():
					hits += 1
					var body_name := String((hit.collider as Node).name)
					hit_bodies[body_name] = int(hit_bodies.get(body_name, 0)) + 1
				z += grid
			x += grid
	var ratio := float(hits) / rays if rays > 0 else 0.0
	_out("grid_rays", rays)
	_out("grid_hits", hits)
	_out("grid_hit_ratio", "%.3f" % ratio)
	var body_names: Array = hit_bodies.keys()
	body_names.sort()
	_out("hit_bodies", ",".join(body_names.map(func(n: String) -> String: return "%s:%d" % [n, hit_bodies[n]])))
	if ratio < min_ratio:
		_problem("only %.1f%% of the grid rays hit collision (need %.0f%%)" % [ratio * 100.0, min_ratio * 100.0])

	# Spawn points.
	var spawns := map.get_node_or_null("SpawnPoints")
	var spawn_count := spawns.get_child_count() if spawns != null else 0
	var spawn_hits := 0
	var max_drop := 0.0
	if spawns != null:
		for spawn: Node3D in spawns.get_children():
			var at := spawn.global_position
			var hit := _ray(space, at + Vector3.UP * 0.5, at + Vector3.DOWN * SPAWN_RAY)
			if hit.is_empty():
				_problem("%s at %s has no ground below" % [spawn.name, at])
			else:
				spawn_hits += 1
				max_drop = maxf(max_drop, at.y - (hit.position as Vector3).y)
	_out("spawn_points", spawn_count)
	_out("spawn_hits", spawn_hits)
	_out("spawn_max_drop", "%.3f" % max_drop)
	if spawn_count == 0:
		_problem("no spawn points")

	# Rendering set-up (game/world/generated_map.gd; DESIGN.md "Rendering").
	var scripted := map.has_method(&"configure")
	var far_cells := 0
	var near_cells := 0
	var orphans := 0
	var flat_casters := 0
	for mesh: MeshInstance3D in chunks.find_children("*", "MeshInstance3D", true, false):
		var kind := String(mesh.name).get_slice("_", 0)
		if kind == "BuildingsLod":
			far_cells += 1
		elif kind == "Buildings" and String(mesh.name).contains("_"):
			near_cells += 1
			var parent := mesh.get_node_or_null(mesh.visibility_parent) if not mesh.visibility_parent.is_empty() else null
			if not (parent is MeshInstance3D and String(parent.name).begins_with("BuildingsLod_")) \
					and mesh.visibility_range_end <= 0.0:
				orphans += 1
				_problem("%s/%s has no far LOD parent and no draw distance" % [mesh.get_parent().name, mesh.name])
		if scripted and kind in ["Terrain", "Roads", "Sidewalks", "Paths", "Green"] \
				and mesh.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			flat_casters += 1
	_out("render_script", 1 if scripted else 0)
	_out("lod_far_cells", far_cells)
	_out("lod_near_cells", near_cells)
	_out("lod_near_orphans", orphans)
	_out("shadow_casters_flat", flat_casters)

	var ok: bool = chunks.get_child_count() > 0 and without == 0 and stats.unresolved == 0 \
			and stats.non_retro == 0 and ratio >= min_ratio and spawn_count > 0 and spawn_hits == spawn_count \
			and orphans == 0 and flat_casters == 0
	return _finish(ok)


func _finish(ok: bool) -> bool:
	for k in mini(_problems.size(), MAX_PROBLEMS_SHOWN):
		print("[MapProbe] problem: ", _problems[k])
	if _problems.size() > MAX_PROBLEMS_SHOWN:
		print("[MapProbe] problem: ... and %d more" % (_problems.size() - MAX_PROBLEMS_SHOWN))
	_out("errors", _errors)
	ok = ok and _errors == 0
	_out("result", "pass" if ok else "fail")
	return ok


func _out(key: String, value: Variant) -> void:
	print("[MapProbe] %s=%s" % [key, value])


func _problem(text: String) -> void:
	_problems.append(text)


func _ray(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3) -> Dictionary:
	return space.intersect_ray(PhysicsRayQueryParameters3D.create(from, to))


func _collision_of(node: Node) -> Dictionary:
	var found := {"bodies": 0, "shapes": 0, "trimesh": 0}
	if node is StaticBody3D:
		var has_shape := false
		for child in node.get_children():
			if child is CollisionShape3D and (child as CollisionShape3D).shape != null:
				has_shape = true
				found.shapes += 1
				if (child as CollisionShape3D).shape is ConcavePolygonShape3D:
					found.trimesh += 1
		if has_shape:
			found.bodies += 1
	for child in node.get_children():
		var sub := _collision_of(child)
		for key: String in found:
			found[key] += sub[key]
	return found


func _check_meshes(node: Node, stats: Dictionary) -> void:
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		var mi := node as MeshInstance3D
		stats.instances += 1
		for s in mi.mesh.get_surface_count():
			stats.surfaces += 1
			var arrays := mi.mesh.surface_get_arrays(s)
			var indices: Variant = arrays[Mesh.ARRAY_INDEX]
			stats.triangles += (indices as PackedInt32Array).size() / 3 if indices != null \
					else (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
			var material := mi.get_active_material(s)
			var where := "%s/%s surface %d" % [mi.get_parent().name, mi.name, s]
			var path := material.resource_path if material != null else ""
			if material == null or not path.begins_with(MATERIALS_DIR + MATERIAL_PREFIX) \
					or not path.ends_with(".tres"):
				stats.unresolved += 1
				_problem("%s: material %s is not a %s%s*.tres" % [where,
						material.resource_name if material != null else "(none)", MATERIALS_DIR, MATERIAL_PREFIX])
			else:
				(stats.names as Dictionary)[path.get_file().get_basename()] = true
			if not _is_retro(material):
				stats.non_retro += 1
				_problem("%s: material is not a retro ShaderMaterial" % where)
	for child in node.get_children():
		_check_meshes(child, stats)


func _is_retro(material: Material) -> bool:
	if material is ShaderMaterial:
		var shader := (material as ShaderMaterial).shader
		return shader != null and shader.resource_path in RETRO_SHADERS
	return false
