@tool
class_name ApartmentBlock
extends KitAssembly
## An apartment building put together from the facade kit
## (assets/source/blender/environment/facade_kit.py): a ground floor, upper
## storeys, corner columns and a roof parapet, all 3 m bays and 3 m storeys.
##
## Each face is a string with one letter per bay, left to right as seen from
## outside. Upper storeys: W window, B balcony, T stairwell window, h small
## (bathroom) window, P plain wall. Ground floor: S open shop (grocer), s closed
## shop (tailor), e closed shop (estate agent), E entrance, W window with a
## grille, P plain wall (h also gives a plain wall). Windows and balconies pick
## one of their variants per bay and storey, from [member variation].
##
## The origin is the middle of the front face at ground-floor level; the front
## faces +Z and the building goes back along -Z. Put it on the sidewalk (its
## ground floor reaches 0.3 m below the origin, so lower ground beside it shows
## no gap).

const BAY := 3.0
const STOREY := 3.0
const WALL := 0.25
const MODULES := "res://assets/models/environment/Env_Facade_%s.glb"
const PLASTER := "M_Plaster"
const UPPER := {
	"W": ["Window_01", "Window_02", "Window_03"],
	"B": ["Balcony_01", "Balcony_02"],
	"T": ["Stair_01"],
	"h": ["SmallWindow_01"],
	"P": ["Wall_01"],
}
const GROUND := {
	"W": ["GroundWindow_01"],
	"E": ["Entrance_01"],
	"S": ["Shop_01"],
	"s": ["Shop_02"],
	"e": ["Shop_03"],
	"h": ["GroundWall_01"],
	"P": ["GroundWall_01"],
}

## Bays of the front's ground floor.
@export var front_ground := "SEW":
	set(value):
		front_ground = value
		queue_rebuild()

## Bays of the front's upper storeys (same length as [member front_ground]).
@export var front_upper := "WTB":
	set(value):
		front_upper = value
		queue_rebuild()

## Bays of each side, front to back (both sides; the ground floor maps W to a
## window with a grille and anything else to plain wall).
@export var sides := "hW":
	set(value):
		sides = value
		queue_rebuild()

## Bays of the back, left to right seen from behind; empty: all windows.
@export var back := "":
	set(value):
		back = value
		queue_rebuild()

## Storeys above the ground floor.
@export_range(0, 12) var upper_storeys := 3:
	set(value):
		upper_storeys = value
		queue_rebuild()

## The colour the plaster is painted.
@export var plaster_color := Color(0.94, 0.88, 0.76):
	set(value):
		plaster_color = value
		queue_rebuild()

## Changes which window and balcony variants are picked.
@export var variation := 0:
	set(value):
		variation = value
		queue_rebuild()

var _scenes := {}


func _layout() -> Array:
	var parts: Array = []
	var width := front_ground.length() * BAY
	var depth := sides.length() * BAY
	var back_bays := back if back.length() == front_ground.length() else "W".repeat(front_ground.length())
	var w := width * 0.5
	var back_z := -(depth + 2.0 * WALL)
	# The four faces: bays, where the first bay's middle is, the way along the face,
	# and the face's rotation (its outside direction).
	var faces := [
		[front_ground, front_upper, Vector3(-w + BAY * 0.5, 0.0, 0.0), Vector3.RIGHT, 0.0],
		[_ground_of(sides), sides, Vector3(w + WALL, 0.0, -WALL - BAY * 0.5), Vector3.FORWARD, PI * 0.5],
		[_ground_of(back_bays), back_bays, Vector3(w - BAY * 0.5, 0.0, back_z), Vector3.LEFT, PI],
		[_ground_of(sides), sides, Vector3(-w - WALL, 0.0, -WALL - BAY * 0.5), Vector3.FORWARD, -PI * 0.5],
	]
	# Corner columns: front left, front right, back right, back left.
	var corners := [
		[Vector3(-w - WALL, 0.0, 0.0), 0.0],
		[Vector3(w + WALL, 0.0, 0.0), PI * 0.5],
		[Vector3(w + WALL, 0.0, back_z), PI],
		[Vector3(-w - WALL, 0.0, back_z), -PI * 0.5],
	]
	for storey in upper_storeys + 2:  # the ground floor, the upper storeys, the parapet
		var y := storey * STOREY
		for f in faces.size():
			var face: Array = faces[f]
			var bays: String = face[0] if storey == 0 else face[1]
			for i in bays.length():
				var module := "Parapet_01" if storey == upper_storeys + 1 else _pick(bays[i], storey, f, i)
				var origin: Vector3 = face[2] + face[3] * (BAY * i) + Vector3(0.0, y, 0.0)
				parts.append([_scene(module), Transform3D(Basis(Vector3.UP, face[4]), origin)])
		for corner: Array in corners:
			var module := "Corner_02" if storey == 0 else ("ParapetCorner_01" if storey == upper_storeys + 1 else "Corner_01")
			parts.append([_scene(module), Transform3D(Basis(Vector3.UP, corner[1]), corner[0] + Vector3(0.0, y, 0.0))])
	return parts


func _material_for(material: Material) -> Material:
	if material is ShaderMaterial and material.resource_path.get_file().get_basename() == PLASTER:
		var painted := material.duplicate() as ShaderMaterial
		painted.set_shader_parameter(&"albedo_color", plaster_color)
		return painted
	return material


## The ground-floor letters for a side or back: windows keep a window, the rest is wall.
func _ground_of(bays: String) -> String:
	var result := ""
	for letter in bays:
		result += "W" if letter == "W" else "P"
	return result


func _pick(letter: String, storey: int, face: int, bay: int) -> String:
	var table: Dictionary = GROUND if storey == 0 else UPPER
	var choices: Array = table.get(letter, table["P"])
	var index := hash([variation, storey, face, bay]) % choices.size()
	return choices[index]


func _scene(module: String) -> PackedScene:
	if not _scenes.has(module):
		_scenes[module] = load(MODULES % module)
	return _scenes[module]
