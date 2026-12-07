class_name LighterModel
extends ItemModel
## Disposable lighter (model: assets/models/props/Prop_Lighter_01.glb, from
## Blender) with a flickering flame and a small warm light. Held in the left
## hand while lighting something; never in the hand on its own.
## Markers: "FlameTip" (the hot part of the flame, where things are lit).

## First person: in the left hand.
const FP_IN_HAND := Vector3(0.02, 0.0, -0.01)

@onready var _flame: Node3D = $Flame
@onready var _light: OmniLight3D = $Flame/Light


func _ready() -> void:
	set_flame(false)


func end_event() -> void:
	set_flame(false)


func set_flame(on: bool) -> void:
	_flame.visible = on
	set_process(on)


func in_left_hand() -> bool:
	return true


func fp_in_hand() -> Transform3D:
	return Transform3D(Basis.IDENTITY, FP_IN_HAND)


func _process(_delta: float) -> void:
	var t := Time.get_ticks_msec() * 0.02
	var flicker := 0.8 + 0.12 * sin(t) + 0.08 * sin(t * 2.7)
	_flame.scale = Vector3(1.0, flicker, 1.0)
	_light.light_energy = 0.5 * flicker
