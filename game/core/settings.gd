extends Node
## Player preferences that outlive a session (autoload "Settings", the second
## and last autoload next to Network). Anyone may read them; the pause menu
## changes them. Saved to [constant PATH] when the menu closes, not on every
## change, so dragging a slider doesn't write the file sixty times a second.
##
## Holds preferences only, never game state (that belongs to the session and,
## later, to persistence).

signal changed

const PATH := "user://settings.cfg"
const MIN_MOUSE_SENSITIVITY := 0.2
const MAX_MOUSE_SENSITIVITY := 3.0

## Multiplies the base look speed (PlayerInput.LOOK_RADIANS_PER_PIXEL). 1 = default.
var mouse_sensitivity := 1.0:
	set(value):
		value = clampf(value, MIN_MOUSE_SENSITIVITY, MAX_MOUSE_SENSITIVITY)
		if not is_equal_approx(value, mouse_sensitivity):
			mouse_sensitivity = value
			changed.emit()

## Overall volume, 0..1 (linear), applied to the Master bus.
var master_volume := 1.0:
	set(value):
		value = clampf(value, 0.0, 1.0)
		if not is_equal_approx(value, master_volume):
			master_volume = value
			_apply_volume()
			changed.emit()

## Where load()/save() read and write. Tests point this somewhere else so they
## never touch the player's own file.
var path := PATH


func _ready() -> void:
	load_from_disk()


## Reads [member path]; missing file or keys keep their defaults.
func load_from_disk() -> void:
	var file := ConfigFile.new()
	if file.load(path) == OK:
		mouse_sensitivity = file.get_value("input", "mouse_sensitivity", 1.0)
		master_volume = file.get_value("audio", "master_volume", 1.0)
	_apply_volume()


func save() -> Error:
	var file := ConfigFile.new()
	file.set_value("input", "mouse_sensitivity", mouse_sensitivity)
	file.set_value("audio", "master_volume", master_volume)
	var error := file.save(path)
	if error != OK:
		push_warning("Could not save settings to %s (%s)." % [path, error_string(error)])
	return error


## Back to defaults (does not save).
func reset() -> void:
	mouse_sensitivity = 1.0
	master_volume = 1.0


func _apply_volume() -> void:
	var bus := AudioServer.get_bus_index(AudioBuses.MASTER)
	AudioServer.set_bus_volume_db(bus, linear_to_db(master_volume))
	AudioServer.set_bus_mute(bus, master_volume <= 0.0)
