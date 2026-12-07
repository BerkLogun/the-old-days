class_name MainMenu
extends Control
## Host / Join menu. Pure UI: validates input and emits requests.
## It knows nothing about networking; whoever owns the menu acts on the signals.

signal host_requested(player_name: String, port: int)
signal join_requested(player_name: String, address: String, port: int)
signal quit_requested

const DEFAULT_ADDRESS := "127.0.0.1"
const DEFAULT_PORT := 7777
const MIN_PORT := 1024
const MAX_PORT := 65535
const MAX_NAME_LENGTH := NetworkSession.MAX_NAME_LENGTH

@onready var _name_edit: LineEdit = %NameEdit
@onready var _address_edit: LineEdit = %AddressEdit
@onready var _port_edit: LineEdit = %PortEdit
@onready var _host_button: Button = %HostButton
@onready var _join_button: Button = %JoinButton
@onready var _quit_button: Button = %QuitButton
@onready var _status_label: Label = %StatusLabel


func _ready() -> void:
	_name_edit.max_length = MAX_NAME_LENGTH
	if _address_edit.text.is_empty():
		_address_edit.text = DEFAULT_ADDRESS
	if _port_edit.text.is_empty():
		_port_edit.text = str(DEFAULT_PORT)
	_host_button.pressed.connect(_on_host_pressed)
	_join_button.pressed.connect(_on_join_pressed)
	_quit_button.pressed.connect(quit_requested.emit)
	_name_edit.grab_focus()


## Shows an informational or error message under the buttons.
func show_message(message: String, is_error := false) -> void:
	_status_label.text = message
	_status_label.modulate = Color("ff8a7a") if is_error else Color("e8dcc0")


## Disables the buttons while a connection attempt is running.
func set_busy(busy: bool) -> void:
	_host_button.disabled = busy
	_join_button.disabled = busy


## Returns the port number, or -1 if [param text] is not a valid port.
static func parse_port(text: String) -> int:
	var trimmed := text.strip_edges()
	if not trimmed.is_valid_int():
		return -1
	var port := trimmed.to_int()
	return port if port >= MIN_PORT and port <= MAX_PORT else -1


## Returns a cleaned player name, or "" if [param text] is not usable.
static func sanitize_player_name(text: String) -> String:
	return NetworkSession.sanitize_player_name(text)


## Returns true if [param text] looks like a usable IP address or host name.
static func is_valid_address(text: String) -> bool:
	var trimmed := text.strip_edges()
	return not trimmed.is_empty() and not trimmed.contains(" ")


func _on_host_pressed() -> void:
	var player_name := _read_player_name()
	var port := _read_port()
	if player_name.is_empty() or port < 0:
		return
	show_message("Starting host on port %d..." % port)
	host_requested.emit(player_name, port)


func _on_join_pressed() -> void:
	var player_name := _read_player_name()
	var port := _read_port()
	if player_name.is_empty() or port < 0:
		return
	var address := _address_edit.text.strip_edges()
	if not is_valid_address(address):
		show_message("Enter the host's IP address.", true)
		return
	show_message("Connecting to %s:%d..." % [address, port])
	join_requested.emit(player_name, address, port)


func _read_player_name() -> String:
	var player_name := sanitize_player_name(_name_edit.text)
	if player_name.is_empty():
		show_message("Enter a name first.", true)
	return player_name


func _read_port() -> int:
	var port := parse_port(_port_edit.text)
	if port < 0:
		show_message("Port must be a number between %d and %d." % [MIN_PORT, MAX_PORT], true)
	return port
