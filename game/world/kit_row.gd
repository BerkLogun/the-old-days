@tool
class_name KitRow
extends KitAssembly
## A straight run of street kit pieces (road, sidewalk, garden wall) along this
## node's X axis, centred on it: [member count] pieces, [member spacing] apart,
## cycling through [member pieces] (e.g. road, road, road with a manhole).

@export var pieces: Array[PackedScene] = []:
	set(value):
		pieces = value
		queue_rebuild()

@export_range(1, 64) var count := 4:
	set(value):
		count = value
		queue_rebuild()

## Distance between piece origins, metres (the street kit's pieces are 4 m).
@export var spacing := 4.0:
	set(value):
		spacing = value
		queue_rebuild()


func _layout() -> Array:
	var parts: Array = []
	if pieces.is_empty():
		return parts
	var start := -spacing * (count - 1) * 0.5
	for i in count:
		parts.append([pieces[i % pieces.size()], Transform3D(Basis.IDENTITY, Vector3(start + i * spacing, 0.0, 0.0))])
	return parts
