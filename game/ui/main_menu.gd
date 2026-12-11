class_name MainMenu
extends Control
## Host / Join menu. Pure UI: validates input and emits requests.
## It knows nothing about networking; whoever owns the menu acts on the signals.
##
## Shows a list of servers to join with one click (see ServerList): the cached
## one, or the built-in one, at once, then the update server's copy when it
## arrives. The name and the last address/port are kept in Settings.

signal host_requested(player_name: String, port: int)
signal join_requested(player_name: String, address: String, port: int)
signal quit_requested

const DEFAULT_ADDRESS := "127.0.0.1"
const DEFAULT_PORT := 7777
const MIN_PORT := 1024
const MAX_PORT := 65535
const MAX_NAME_LENGTH := NetworkSession.MAX_NAME_LENGTH
## Seconds to wait for the server list before keeping what is shown.
const LIST_TIMEOUT_SEC := 6.0

## Where the server list is fetched from; "" fetches nothing (tests).
static var list_url := ServerList.URL
## Where the last fetched list is kept; "" keeps none (tests).
static var cache_path := "user://servers_cache.json"

@onready var _name_edit: LineEdit = %NameEdit
@onready var _address_edit: LineEdit = %AddressEdit
@onready var _port_edit: LineEdit = %PortEdit
@onready var _host_button: Button = %HostButton
@onready var _join_button: Button = %JoinButton
@onready var _quit_button: Button = %QuitButton
@onready var _status_label: Label = %StatusLabel
@onready var _server_rows: VBoxContainer = %ServerRows

var _busy := false


func _ready() -> void:
	_name_edit.max_length = MAX_NAME_LENGTH
	_name_edit.text = Settings.last_player_name
	_address_edit.text = Settings.last_address
	if _address_edit.text.is_empty():
		_address_edit.text = DEFAULT_ADDRESS
	_port_edit.text = str(Settings.last_port)
	var cached := ServerList.load_cache(cache_path)
	show_servers(cached if not cached.is_empty() else ServerList.built_in())
	_fetch_servers()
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
	_busy = busy
	_host_button.disabled = busy
	_join_button.disabled = busy
	for button in _server_join_buttons():
		button.disabled = busy


## Replaces the server rows with [param servers] (as ServerList gives them).
func show_servers(servers: Array[Dictionary]) -> void:
	for row in _server_rows.get_children():
		_server_rows.remove_child(row)
		row.queue_free()
	for server in servers:
		_server_rows.add_child(_make_server_row(server))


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
	_remember(player_name, "", port)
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
	_remember(player_name, address, port)
	show_message("Connecting to %s:%d..." % [address, port])
	join_requested.emit(player_name, address, port)


func _on_server_join_pressed(server: Dictionary) -> void:
	var player_name := _read_player_name()
	if player_name.is_empty():
		return
	_remember(player_name, "", -1)
	show_message("Connecting to %s..." % server["name"])
	join_requested.emit(player_name, server["address"], server["port"])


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


## Keeps the name, and the address/port when given ("" / -1 leave them).
func _remember(player_name: String, address: String, port: int) -> void:
	Settings.last_player_name = player_name
	if not address.is_empty():
		Settings.last_address = address
	if port > 0:
		Settings.last_port = port
	Settings.save()


func _make_server_row(server: Dictionary) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	var label := Label.new()
	label.text = server["name"]
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.clip_text = true
	label.tooltip_text = "%s:%d" % [server["address"], server["port"]]
	row.add_child(label)
	var join := Button.new()
	join.text = "Join"
	join.custom_minimum_size = Vector2(100, 0)
	join.disabled = _busy
	join.pressed.connect(_on_server_join_pressed.bind(server))
	row.add_child(join)
	return row


func _server_join_buttons() -> Array[Button]:
	var buttons: Array[Button] = []
	for row in _server_rows.get_children():
		for child in row.get_children():
			if child is Button:
				buttons.append(child)
	return buttons


func _fetch_servers() -> void:
	if list_url.is_empty():
		return
	var request := HTTPRequest.new()
	request.timeout = LIST_TIMEOUT_SEC
	add_child(request)
	request.request_completed.connect(func(result: int, code: int, _headers: PackedStringArray,
			body: PackedByteArray) -> void:
		request.queue_free()
		_on_servers_fetched(result, code, body))
	if request.request(list_url) != OK:
		request.queue_free()


## The update server's answer. Anything but a usable list keeps what is shown.
func _on_servers_fetched(result: int, code: int, body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		return
	var servers := ServerList.parse(body.get_string_from_utf8())
	if servers.is_empty():
		return
	show_servers(servers)
	if not cache_path.is_empty():
		ServerList.save_cache(cache_path, servers)
