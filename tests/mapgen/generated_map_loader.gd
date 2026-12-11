extends Node3D
## Test world only (tests/mapgen/mapgen_world.tscn): puts a generated map
## (res://generated_maps/<map_id>/map.tscn, written by tools/mapgen) into the
## World and hands its spawn points to the World before any player spawns.
##
## Map id: [member map_override] if set (tests), else "--map=<id>" on the
## command line (after "--"), else DEFAULT_MAP.
##
## Ordering: this node is a child of the World placed before PlayerSpawner.
## Children are readied in order, so this _ready runs before
## PlayerSpawner._ready spawns the host's player, and World collects its spawn
## points lazily on that first spawn: the map's markers are already in
## World/SpawnPoints by then.
##
## The playable level's camera far plane (120 m, game/player/player.tscn) is
## made for the small street; generated maps are bigger, so the local
## player's camera gets the map's own far plane (game/world/generated_map.gd
## camera_far, matched to its draw distance and the fog of
## afternoon_environment.tres), or CAMERA_FAR. The playable resources are not touched.

const MAPS_DIR := "res://generated_maps/"
const DEFAULT_MAP := "buca_prototype"
const CAMERA_FAR := 300.0
## Runtime set-up of generated maps (map.tscn roots written before it existed get it here).
const GENERATED_MAP_SCRIPT := preload("res://game/world/generated_map.gd")

## Set by a test before the world loads ("" = command line / default).
static var map_override := ""

var map_id := ""
## The instanced map.tscn (null if it could not be loaded).
var map_root: Node3D


## The map id this run asks for (see the header).
static func requested_map_id() -> String:
	if not map_override.is_empty():
		return map_override
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--map="):
			return arg.trim_prefix("--map=")
	return DEFAULT_MAP


static func map_scene_path(id: String) -> String:
	return MAPS_DIR + id + "/map.tscn"


func _ready() -> void:
	map_id = requested_map_id()
	var path := map_scene_path(map_id)
	if not ResourceLoader.exists(path):
		push_error("Generated map %s not found (run tools/mapgen/map_generator.py export)." % path)
		return
	map_root = (load(path) as PackedScene).instantiate() as Node3D
	if map_root.get_script() == null:
		map_root.set_script(GENERATED_MAP_SCRIPT)
	add_child(map_root)
	var world := get_parent() as World
	var spawn_points := world.get_node("SpawnPoints")
	var markers := map_root.get_node_or_null("SpawnPoints")
	if markers != null:
		for marker: Node in markers.get_children():
			var at := (marker as Node3D).global_transform
			markers.remove_child(marker)
			spawn_points.add_child(marker)
			(marker as Node3D).global_transform = at
	print("[MapWorld] map %s: %d chunks, %d spawn points" % [map_id,
			map_root.get_node("Chunks").get_child_count(), spawn_points.get_child_count()])
	world.local_player_changed.connect(_on_local_player_changed)


func _on_local_player_changed(player: Player) -> void:
	if player != null:
		var far: Variant = map_root.get(&"camera_far") if map_root != null else null
		(player.get_node("CameraPivot/Camera3D") as Camera3D).far = CAMERA_FAR if far == null else float(far)
