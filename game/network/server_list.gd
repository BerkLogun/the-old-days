class_name ServerList
extends RefCounted
## The servers the main menu offers. The list is a small JSON file on the
## update server, so a new address or a new server needs no game release:
##
##   {"version": 1, "servers": [{"name": "The Old Days", "address": "92.5.57.199", "port": 7777}]}
##
## It is not signed: a forged list can only point players at another game
## server. Every entry is checked, and a bad one is skipped rather than
## spoiling the rest. The game also carries [method built_in], so the menu has
## something to show on the first launch or with the update server down, and
## keeps the last good list in a cache file. See docs/UPDATE_SERVER.md.

const URL := "https://olddays-updates.berkod.dev/servers.json"
const FORMAT_VERSION := 1
const MAX_SERVERS := 20
const MAX_NAME_LENGTH := 32
const MIN_PORT := 1024
const MAX_PORT := 65535


## The official server, compiled in.
static func built_in() -> Array[Dictionary]:
	return [{"name": "The Old Days", "address": "92.5.57.199", "port": 7777}]


## The servers in [param text] (a servers.json), each
## {name: String, address: String, port: int}; empty if the file is unusable.
static func parse(text: String) -> Array[Dictionary]:
	var servers: Array[Dictionary] = []
	# JSON.parse rather than parse_string: an error page or a broken cache is
	# expected now and then and should not print an engine error.
	var json := JSON.new()
	if json.parse(text) != OK:
		return servers
	var data: Variant = json.data
	if not data is Dictionary:
		return servers
	var version: Variant = data.get("version")
	if not (version is float or version is int) or int(version) != FORMAT_VERSION:
		return servers
	var entries: Variant = data.get("servers")
	if not entries is Array:
		return servers
	for entry: Variant in entries:
		var server := _check_entry(entry)
		if not server.is_empty():
			servers.append(server)
			if servers.size() == MAX_SERVERS:
				break
	return servers


## The list saved by [method save_cache], or empty.
static func load_cache(path: String) -> Array[Dictionary]:
	if path.is_empty() or not FileAccess.file_exists(path):
		var none: Array[Dictionary] = []
		return none
	return parse(FileAccess.get_file_as_string(path))


static func save_cache(path: String, servers: Array[Dictionary]) -> Error:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify({"version": FORMAT_VERSION, "servers": servers}))
	file.close()
	return OK


## {name, address, port} if [param entry] is a usable server, else {}.
static func _check_entry(entry: Variant) -> Dictionary:
	if not entry is Dictionary:
		return {}
	var address: Variant = entry.get("address")
	var port: Variant = entry.get("port")
	if not address is String:
		return {}
	address = (address as String).strip_edges()
	if (address as String).is_empty() or (address as String).contains(" "):
		return {}
	# JSON has one number type: Godot reads 7777 as 7777.0.
	if not (port is float or port is int) or float(port) != floorf(float(port)):
		return {}
	if int(port) < MIN_PORT or int(port) > MAX_PORT:
		return {}
	var server_name: Variant = entry.get("name")
	var clean := ""
	if server_name is String:
		clean = ChatService.clean_text(server_name).left(MAX_NAME_LENGTH).strip_edges()
	if clean.is_empty():
		clean = address
	return {"name": clean, "address": address, "port": int(port)}
