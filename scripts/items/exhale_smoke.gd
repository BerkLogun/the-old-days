class_name ExhaleSmoke
extends CPUParticles3D
## One breath of smoke. Emits once and frees itself when the smoke has faded.


func _ready() -> void:
	emitting = true
	finished.connect(queue_free)
