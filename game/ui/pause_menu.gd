class_name PauseMenu
extends Control
## The in-game menu behind Esc: resume, mouse sensitivity, volume, voice
## chat, leave or quit. The game keeps running underneath (friends keep
## playing). Pure UI: it edits the Settings and emits requests; Main acts on
## them and switches the player's input off while the menu is open.
##
## Two pages in one panel: the main page and the Voice page
## ([VoiceSettings]), swapped in place so the main page stays small. Esc on
## the Voice page goes back to the main page; Esc on the main page reaches
## Main, which closes the menu.

signal resume_requested
signal leave_requested
signal quit_requested

@onready var _sensitivity: HSlider = %SensitivitySlider
@onready var _sensitivity_value: Label = %SensitivityValue
@onready var _volume: HSlider = %VolumeSlider
@onready var _volume_value: Label = %VolumeValue
@onready var _resume_button: Button = %ResumeButton
@onready var _leave_button: Button = %LeaveButton
@onready var _quit_button: Button = %QuitButton
@onready var _voice_button: Button = %VoiceButton
@onready var _main_page: Control = %Rows
@onready var _voice_page: VoiceSettings = %VoicePage


func _ready() -> void:
	_sensitivity.min_value = Settings.MIN_MOUSE_SENSITIVITY
	_sensitivity.max_value = Settings.MAX_MOUSE_SENSITIVITY
	_sensitivity.value = Settings.mouse_sensitivity
	_volume.value = Settings.master_volume
	_sensitivity.value_changed.connect(_on_sensitivity_changed)
	_volume.value_changed.connect(_on_volume_changed)
	_resume_button.pressed.connect(resume_requested.emit)
	_leave_button.pressed.connect(leave_requested.emit)
	_quit_button.pressed.connect(quit_requested.emit)
	_voice_button.pressed.connect(open_voice_page)
	_voice_page.back_requested.connect(show_main_page)
	_show_values()
	_resume_button.grab_focus()


func _exit_tree() -> void:
	# Saved once when the menu closes, not on every slider step.
	Settings.save()


## "Leave" for a guest, "Close session" for the host (it ends it for everyone).
func set_leave_text(text: String) -> void:
	%LeaveButton.text = text


## The session's voice chat for the Voice page (null when there is none:
## the page then says so and still edits the saved preferences).
func set_voice(voice: VoiceClient) -> void:
	%VoicePage.set_voice(voice)


## Swaps the main page for the Voice page.
func open_voice_page() -> void:
	_main_page.visible = false
	_voice_page.visible = true
	_voice_page.focus_first()


## Back from the Voice page to the main page.
func show_main_page() -> void:
	_voice_page.visible = false
	_main_page.visible = true
	_voice_button.grab_focus()


func is_voice_page_open() -> bool:
	return _voice_page.visible


func get_voice_page() -> VoiceSettings:
	return _voice_page


func _on_sensitivity_changed(value: float) -> void:
	Settings.mouse_sensitivity = value
	_show_values()


func _on_volume_changed(value: float) -> void:
	Settings.master_volume = value
	_show_values()


func _show_values() -> void:
	_sensitivity_value.text = "%.2fx" % Settings.mouse_sensitivity
	_volume_value.text = "%d%%" % roundi(Settings.master_volume * 100.0)
