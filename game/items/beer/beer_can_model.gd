class_name BeerCanModel
extends Node3D
## Low-poly beer can, standing upright on its base at the origin.

@onready var _tab: Node3D = $Tab
@onready var _opening: Node3D = $Opening


func _ready() -> void:
	set_open(false)


## Shows the can opened (tab up, hole in the lid). [param animate] flips the tab.
func set_open(open: bool, animate := false) -> void:
	_opening.visible = open
	var target := deg_to_rad(-70.0) if open else 0.0
	if animate:
		create_tween().tween_property(_tab, "rotation:x", target, 0.15).set_delay(0.35)
	else:
		_tab.rotation.x = target
