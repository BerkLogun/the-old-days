class_name LighterModel
extends Node3D
## Low-poly lighter with a flickering flame and a small warm light.

@onready var _flame: Node3D = $Flame
@onready var _light: OmniLight3D = $Flame/Light


func _ready() -> void:
	set_flame(false)


func set_flame(on: bool) -> void:
	_flame.visible = on
	set_process(on)


func _process(_delta: float) -> void:
	var t := Time.get_ticks_msec() * 0.02
	var flicker := 0.8 + 0.12 * sin(t) + 0.08 * sin(t * 2.7)
	_flame.scale = Vector3(1.0, flicker, 1.0)
	_light.light_energy = 0.5 * flicker
