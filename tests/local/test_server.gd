extends LocalTest
## Dedicated server: configuration and hosting without a player of its own.
## Joining, playing and stopping against a real server process is in
## tests/run_dedicated_test.sh.


func module_name() -> String:
	return "server"


func run() -> void:
	_test_config()
	await _test_hosting()


func _test_config() -> void:
	print("Server configuration")
	var defaults := DedicatedServer.config_from({}, {})
	check(defaults.port == 7777 and defaults["max-players"] == 4 and defaults.bind == "*"
			and defaults["idle-fps"] == 10 and defaults["stop-file"] == "",
			"defaults: port 7777, 4 players, all addresses, idle 10 fps, no stop file")
	check(defaults["data-dir"] == "user://" and is_equal_approx(defaults["autosave-interval"], 60.0),
			"defaults: save in user://, autosave every 60 s")
	var saving := DedicatedServer.config_from({}, {"OLDDAYS_DATA_DIR": "/data", "OLDDAYS_AUTOSAVE_INTERVAL": "15"})
	check(saving["data-dir"] == "/data" and is_equal_approx(saving["autosave-interval"], 15.0),
			"OLDDAYS_DATA_DIR and OLDDAYS_AUTOSAVE_INTERVAL are read")
	saving = DedicatedServer.config_from({"data-dir": "/tmp/x", "autosave-interval": "0"}, {"OLDDAYS_DATA_DIR": "/data"})
	check(saving["data-dir"] == "/tmp/x" and saving["autosave-interval"] == 0.0,
			"--data-dir wins over the environment; autosave 0 (off) is allowed")
	var from_env := DedicatedServer.config_from({}, {"OLDDAYS_PORT": "7900", "OLDDAYS_MAX_PLAYERS": "2",
			"OLDDAYS_BIND": "10.0.0.5", "OLDDAYS_METRICS_INTERVAL": "30"})
	check(from_env.port == 7900 and from_env["max-players"] == 2 and from_env.bind == "10.0.0.5"
			and is_equal_approx(from_env["metrics-interval"], 30.0), "environment variables are read")
	check(DedicatedServer.config_from({"max-players": "32"}, {})["max-players"] == 32, "up to 32 players allowed")
	var both := DedicatedServer.config_from({"port": "7901"}, {"OLDDAYS_PORT": "7900"})
	check(both.port == 7901, "the command line wins over the environment")
	for bad: Dictionary in [{"port": "abc"}, {"port": "0"}, {"port": "70000"}, {"max-players": "0"},
			{"max-players": "33"}, {"idle-fps": "0"}, {"metrics-interval": "-1"}, {"autosave-interval": "-5"},
			{"autosave-interval": "soon"}, {"data-dir": ""}, {"data-dir": "  "}, {"data-dir": "res://saves"}]:
		check(DedicatedServer.config_from(bad, {}).has("error"), "rejected: %s" % [bad])
	check(DedicatedServer.is_requested({"server": ""}), "--server asks for a dedicated server")
	check(not DedicatedServer.is_requested({"host": ""}) or OS.has_feature("dedicated_server"),
			"--host alone does not")


func _test_hosting() -> void:
	print("Dedicated hosting")
	check(Network.host_dedicated(TEST_PORT, 3) == OK, "hosts")
	check(Network.is_host() and Network.is_dedicated_server(), "is the host, and dedicated")
	check(Network.get_player_ids().is_empty(), "has no player of its own")
	check(Network.max_players == 3, "accepts the configured number of players")
	await _leave()
	check(Network.host_dedicated(TEST_PORT, 99) == OK and Network.max_players
			== NetworkSession.MAX_DEDICATED_PLAYERS, "player limit is capped")
	await _leave()
	check(not Network.is_dedicated_server(), "not dedicated after leaving")
	check(Network.host(TEST_PORT, "Host") == OK and Network.get_player_ids() == [1]
			and not Network.is_dedicated_server() and Network.max_players == NetworkSession.MAX_PLAYERS,
			"a listen server afterwards is a normal host again")
	await _leave()


## Leaves and waits until the port is free again.
func _leave() -> void:
	Network.leave()
	if Network.is_closing():
		await Network.transport_closed
