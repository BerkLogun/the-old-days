extends LocalTest
## The server list (game/network/server_list.gd): parsing and checking the
## file the update server hands out, its cache, and the menu fields Settings
## remembers between launches.

const CACHE := "user://test_servers_cache.json"


func module_name() -> String:
	return "server_list"


func run() -> void:
	_test_parse()
	_test_cache()
	_test_remembered_fields()
	await _test_menu()
	await _test_fetch_failure()


static func _entry(server_name: String, address: String, port: int) -> Dictionary:
	return {"name": server_name, "address": address, "port": port}


func _test_parse() -> void:
	print("Server list parsing")
	var built_in := ServerList.built_in()
	check(built_in == [_entry("The Old Days", "92.5.57.199", 7777)], "built-in list is the official server")

	var good := JSON.stringify({"version": 1, "servers": [
		{"name": "The Old Days", "address": "92.5.57.199", "port": 7777},
		{"name": "  Mahalle  ", "address": "play.example.net", "port": 7800}]})
	check(ServerList.parse(good) == [_entry("The Old Days", "92.5.57.199", 7777),
			_entry("Mahalle", "play.example.net", 7800)], "a valid file parses, names trimmed")
	# JSON numbers come back as floats.
	check(ServerList.parse('{"version":1,"servers":[{"name":"A","address":"1.2.3.4","port":7777.0}]}')
			== [_entry("A", "1.2.3.4", 7777)], "a whole-number float port is accepted")

	for bad in ["", "not json", "<html>404</html>", "[]", '{"version":2,"servers":[]}',
			'{"servers":[{"name":"A","address":"1.2.3.4","port":7777}]}', '{"version":1,"servers":{}}',
			'{"version":1}']:
		check(ServerList.parse(bad).is_empty(), "unusable file gives no list: %s" % bad.left(40))

	var mixed := JSON.stringify({"version": 1, "servers": [
		{"name": "low port", "address": "1.2.3.4", "port": 80},
		{"name": "spaces", "address": "1.2.3 .4", "port": 7777},
		{"name": "text port", "address": "1.2.3.4", "port": "7777"},
		{"name": "half port", "address": "1.2.3.4", "port": 7777.5},
		{"name": "no address", "port": 7777},
		{"name": 5, "address": "5.5.5.5", "port": 7777},
		"not an object",
		{"name": "", "address": "9.9.9.9", "port": 7777}]})
	check(ServerList.parse(mixed) == [_entry("5.5.5.5", "5.5.5.5", 7777), _entry("9.9.9.9", "9.9.9.9", 7777)],
			"bad entries are skipped; a missing name becomes the address")

	var many: Array = []
	for i in 30:
		many.append({"name": "S%d" % i, "address": "10.0.0.%d" % i, "port": 7777})
	var capped := ServerList.parse(JSON.stringify({"version": 1, "servers": many}))
	check(capped.size() == ServerList.MAX_SERVERS and capped[0]["name"] == "S0", "at most %d servers are kept" % ServerList.MAX_SERVERS)
	var long_name := ServerList.parse(JSON.stringify({"version": 1, "servers": [
		{"name": "x".repeat(100), "address": "1.2.3.4", "port": 7777}]}))
	check(long_name.size() == 1 and (long_name[0]["name"] as String).length() == ServerList.MAX_NAME_LENGTH,
			"long names are cut")


func _test_cache() -> void:
	print("Server list cache")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(CACHE))
	check(ServerList.load_cache(CACHE).is_empty(), "no cache file gives no list")
	var servers: Array[Dictionary] = [_entry("A", "1.2.3.4", 7777), _entry("B", "b.example.net", 7800)]
	check(ServerList.save_cache(CACHE, servers) == OK, "cache is written")
	check(ServerList.load_cache(CACHE) == servers, "cache reads back the same list")
	var file := FileAccess.open(CACHE, FileAccess.WRITE)
	file.store_string("garbage")
	file.close()
	check(ServerList.load_cache(CACHE).is_empty(), "a broken cache gives no list")
	check(ServerList.load_cache("").is_empty(), "no cache path gives no list")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(CACHE))


func _test_remembered_fields() -> void:
	print("Remembered menu fields")
	Settings.reset()
	check(Settings.last_player_name == "" and Settings.last_address == "" and Settings.last_port == 7777,
			"defaults: no name, no address, port 7777")
	Settings.last_player_name = "Berk"
	Settings.last_address = "play.example.net"
	Settings.last_port = 7800
	check(Settings.save() == OK, "settings saved")
	Settings.reset()
	Settings.load_from_disk()
	check(Settings.last_player_name == "Berk" and Settings.last_address == "play.example.net"
			and Settings.last_port == 7800, "name, address and port come back after a restart")

	var file := ConfigFile.new()
	file.load(Settings.path)
	file.set_value("menu", "player_name", "   " + "y".repeat(40))
	file.set_value("menu", "address", "has space")
	file.set_value("menu", "port", "7777")
	file.save(Settings.path)
	Settings.reset()
	Settings.load_from_disk()
	check(Settings.last_player_name == "y".repeat(NetworkSession.MAX_NAME_LENGTH), "a saved name is cleaned and capped")
	check(Settings.last_address == "" and Settings.last_port == 7777, "a bad saved address or port is ignored")
	file.set_value("menu", "port", 99999)
	file.set_value("menu", "player_name", 12)
	file.save(Settings.path)
	Settings.reset()
	Settings.load_from_disk()
	check(Settings.last_port == 7777 and Settings.last_player_name == "", "out-of-range port and non-text name are ignored")
	Settings.reset()
	Settings.save()


func _menu() -> MainMenu:
	var menu := (load("res://game/ui/main_menu.tscn") as PackedScene).instantiate() as MainMenu
	add_child(menu)
	return menu


func _rows(menu: MainMenu) -> Array[Node]:
	return menu.get_node("%ServerRows").get_children()


func _row_button(row: Node) -> Button:
	return row.get_child(row.get_child_count() - 1) as Button


func _test_menu() -> void:
	print("Server list in the main menu")
	Settings.reset()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(MainMenu.cache_path))
	var menu := _menu()
	await get_tree().process_frame
	var rows := _rows(menu)
	check(rows.size() == 1 and (rows[0].get_child(0) as Label).text == "The Old Days",
			"with no cache the official server is listed")
	check((menu.get_node("%AddressEdit") as LineEdit).text == MainMenu.DEFAULT_ADDRESS
			and (menu.get_node("%PortEdit") as LineEdit).text == "7777", "manual fields have their defaults")

	var joins: Array = []
	menu.join_requested.connect(func(player_name: String, address: String, port: int) -> void:
		joins.append([player_name, address, port]))
	(menu.get_node("%NameEdit") as LineEdit).text = ""
	_row_button(rows[0]).emit_signal("pressed")
	check(joins.is_empty() and (menu.get_node("%StatusLabel") as Label).text == "Enter a name first.",
			"a server's Join without a name asks for one")

	(menu.get_node("%NameEdit") as LineEdit).text = " Berk "
	_row_button(rows[0]).emit_signal("pressed")
	check(joins == [["Berk", "92.5.57.199", 7777]], "a server's Join joins it")
	check(Settings.last_player_name == "Berk", "the name is remembered")

	menu.set_busy(true)
	check(_row_button(rows[0]).disabled, "server buttons are disabled while connecting")
	menu.set_busy(false)

	# The update server's answer replaces the list and is cached.
	var body := JSON.stringify({"version": 1, "servers": [
		{"name": "One", "address": "1.1.1.1", "port": 7777},
		{"name": "Two", "address": "two.example.net", "port": 7800}]}).to_utf8_buffer()
	menu._on_servers_fetched(HTTPRequest.RESULT_SUCCESS, 200, body)
	await get_tree().process_frame
	rows = _rows(menu)
	check(rows.size() == 2 and (rows[1].get_child(0) as Label).text == "Two", "a fetched list is shown")
	check(ServerList.load_cache(MainMenu.cache_path).size() == 2, "a fetched list is cached")
	for bad: Array in [[HTTPRequest.RESULT_SUCCESS, 404, body], [HTTPRequest.RESULT_CANT_CONNECT, 0, PackedByteArray()],
			[HTTPRequest.RESULT_SUCCESS, 200, "<html>oops</html>".to_utf8_buffer()]]:
		menu._on_servers_fetched(bad[0], bad[1], bad[2])
	await get_tree().process_frame
	check(_rows(menu).size() == 2, "an error page or no answer keeps the list shown")
	_row_button(_rows(menu)[1]).emit_signal("pressed")
	check(joins.back() == ["Berk", "two.example.net", 7800], "a fetched server's Join uses its port")

	# Manual join is remembered; a new menu (next launch) starts from the cache
	# and the remembered fields.
	(menu.get_node("%AddressEdit") as LineEdit).text = "192.168.1.20"
	(menu.get_node("%PortEdit") as LineEdit).text = "7801"
	menu.get_node("%JoinButton").emit_signal("pressed")
	menu.queue_free()
	Settings.reset()
	Settings.load_from_disk()
	var again := _menu()
	await get_tree().process_frame
	check((again.get_node("%NameEdit") as LineEdit).text == "Berk"
			and (again.get_node("%AddressEdit") as LineEdit).text == "192.168.1.20"
			and (again.get_node("%PortEdit") as LineEdit).text == "7801", "name, address and port are filled in again")
	check(_rows(again).size() == 2, "the cached list is shown before any fetch")
	again.queue_free()
	await get_tree().process_frame
	DirAccess.remove_absolute(ProjectSettings.globalize_path(MainMenu.cache_path))
	Settings.reset()
	Settings.save()


## A real request to a port nobody listens on: the built-in list stays and
## nothing errors; then a menu freed while its request is out.
func _test_fetch_failure() -> void:
	print("Server list fetch failure")
	MainMenu.list_url = "http://127.0.0.1:9/servers.json"
	var menu := _menu()
	var deadline := Time.get_ticks_msec() + 8000
	while menu.find_children("*", "HTTPRequest", false, false).size() > 0 and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	check(menu.find_children("*", "HTTPRequest", false, false).is_empty(), "the failed request finishes")
	check(_rows(menu).size() == 1 and (_rows(menu)[0].get_child(0) as Label).text == "The Old Days",
			"an unreachable update server leaves the official server listed")
	menu.queue_free()
	var early := _menu()
	early.queue_free()
	await get_tree().process_frame
	await get_tree().process_frame
	check(true, "a menu closed while its request is out is freed without errors")
	MainMenu.list_url = ""
