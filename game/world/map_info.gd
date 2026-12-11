class_name MapInfo
extends RefCounted
## The in-game map (M key, [MapView]) of a place: a north-up top-down image
## and the rectangle of the Godot world it covers.
##
## Generated real-world maps (tools/mapgen, docs/mapgen/DESIGN.md) ship one
## next to their map.tscn: minimap.png + minimap.json, written by
## tools/mapgen/mapgen/minimap.py. Image right = +x (east), image down = +z
## (south), so image up is north (-z); pixel (c, r) covers
## x in [x_min + c*m, x_min + (c+1)*m) and z in [z_min + r*m, z_min + (r+1)*m),
## m = metres_per_pixel.
##
## [method find_in] looks for a generated map's root (a node with
## metadata/map_id instanced from a map.tscn) in a World; World.get_map_info()
## uses it, so any generated map placed in a world gets its map, however it was
## put there. The playable street has none.

const JSON_NAME := "minimap.json"
## Where generated maps live (a root without a scene file is looked up here by its map_id).
const MAPS_DIR := "res://generated_maps/"
## How deep under the World a generated map root may be (World/Map/GeneratedMap).
const SEARCH_DEPTH := 3

var map_id := ""
var title := ""
var attribution := ""
var texture: Texture2D
var metres_per_pixel := 1.0
## Godot x/z covered by the image: position = (x_min, z_min), size in metres.
var world_rect := Rect2()


## Reads [param json_path] and the image it names (null, with an error, if
## either is missing or malformed).
static func load_json(json_path: String) -> MapInfo:
	if not FileAccess.file_exists(json_path):
		return null
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(json_path))
	if not data is Dictionary or not (data as Dictionary).has("world_rect"):
		push_error("MapInfo: %s is not a minimap.json" % json_path)
		return null
	var d := data as Dictionary
	var rect: Dictionary = d.world_rect
	var info := MapInfo.new()
	info.map_id = String(d.get("map_id", ""))
	info.title = String(d.get("title", ""))
	info.attribution = String(d.get("attribution", ""))
	info.metres_per_pixel = float(d.get("metres_per_pixel", 1.0))
	info.world_rect = Rect2(float(rect.x_min), float(rect.z_min),
			float(rect.x_max) - float(rect.x_min), float(rect.z_max) - float(rect.z_min))
	info.texture = _load_texture(json_path.get_base_dir().path_join(String(d.get("image", "minimap.png"))))
	if info.texture == null or info.metres_per_pixel <= 0.0:
		push_error("MapInfo: no usable image for %s" % json_path)
		return null
	return info


## The map of the generated map inside [param root] (see the header), or null.
static func find_in(root: Node) -> MapInfo:
	var level: Array[Node] = [root]
	for _depth in SEARCH_DEPTH:
		var next: Array[Node] = []
		for node in level:
			for child in node.get_children():
				if child.has_meta(&"map_id"):
					var dir := child.scene_file_path.get_base_dir()
					if dir.is_empty():
						dir = MAPS_DIR + String(child.get_meta(&"map_id"))
					var info := load_json(dir.path_join(JSON_NAME))
					if info != null:
						return info
				next.append(child)
		level = next
	return null


## Image pixel (fractional) of a Godot world position.
func world_to_pixel(position: Vector3) -> Vector2:
	return Vector2(position.x - world_rect.position.x, position.z - world_rect.position.y) / metres_per_pixel


## Godot world x/z (as Vector2(x, z)) of an image pixel position.
func pixel_to_world(pixel: Vector2) -> Vector2:
	return world_rect.position + pixel * metres_per_pixel


## The imported texture, or (map generated after the last import) the PNG
## read straight from disk. Generated maps are never part of an exported game.
static func _load_texture(path: String) -> Texture2D:
	if ResourceLoader.exists(path, "Texture2D"):
		return load(path) as Texture2D
	var image := Image.load_from_file(ProjectSettings.globalize_path(path))
	return ImageTexture.create_from_image(image) if image != null and not image.is_empty() else null
