class_name DedicatedServer
extends Node
## Runs this game as a headless dedicated server: hosts a session without a
## player of its own and keeps the machine's work to what the players need.
##
## Started by Main when the command line has [code]--server[/code] or the build is
## a dedicated-server export (feature tag "dedicated_server"). Gameplay is the
## same code as on a listen server; this node only adds what a server running
## unattended for days needs:
##
## - Configuration from the command line or environment variables (the command
##   line wins), see [constant OPTIONS].
## - Frame pacing. Nothing is drawn, so frames exist only to run the network
##   and gameplay. With players: capped at the physics rate. Empty: frames and
##   physics drop to [code]idle-fps[/code], so an idle server costs next to nothing
##   but still answers new connections within a frame or two.
## - A one-line summary every [code]metrics-interval[/code] seconds (players, frame
##   time, memory, traffic, voice routing), instead of per-event or per-frame
##   logging.
## - Graceful stop. Godot can't catch SIGTERM, so a container entrypoint creates
##   [code]stop-file[/code] when asked to stop; the server checks for it once a second,
##   then emits [signal stop_requested] (Main closes the session, which tells
##   every player the server closed, and exits).

## Emitted when the server should shut down (stop file seen).
signal stop_requested(reason: String)

## Option name -> [environment variable, default]. Command line: --name=value.
const OPTIONS := {
	"port": ["OLDDAYS_PORT", 7777],
	"max-players": ["OLDDAYS_MAX_PLAYERS", 4],
	"bind": ["OLDDAYS_BIND", "*"],
	"metrics-interval": ["OLDDAYS_METRICS_INTERVAL", 60.0],
	"idle-fps": ["OLDDAYS_IDLE_FPS", 10],
	"stop-file": ["OLDDAYS_STOP_FILE", ""],
	# Voice chat hearing distance in metres (VoiceService.set_hearing_distance,
	# VoiceConfig.MIN/MAX_HEARING_DISTANCE): the server forwards voice only
	# this far (plus VoiceConfig.ROUTE_MARGIN); clients are told and fade by it.
	"voice-range": ["OLDDAYS_VOICE_RANGE", VoiceConfig.MAX_DISTANCE],
	# Where the save file lives (PersistenceService). In the container image:
	# /data, which must be a persistent volume or the save dies with the
	# container (docs/DEDICATED_SERVER.md).
	"data-dir": ["OLDDAYS_DATA_DIR", "user://"],
	# Seconds between automatic saves; 0 = only when players leave and when
	# the server stops.
	"autosave-interval": ["OLDDAYS_AUTOSAVE_INTERVAL", PersistenceService.DEFAULT_AUTOSAVE_INTERVAL],
}
const STOP_CHECK_SECONDS := 1.0

var config := {}

var _physics_rate := 60
var _metrics_started_ms := 0
## The slowest frame of each second (process + physics, ms) since the last
## metrics line: sum, worst, samples. Godot's TIME_PROCESS monitors are not the
## last frame's time: they hold the worst frame of the previous second and
## change once a second, so they are sampled once a second. Average load is
## the cpu figure.
var _worst_sum_ms := 0.0
var _worst_max_ms := 0.0
var _worst_samples := 0
## Process CPU time (seconds, from /proc) at the last metrics line; -1 where
## there is no /proc (macOS).
var _last_cpu_seconds := -1.0
## Movement counters at the last metrics line (they only grow).
var _last_movement := {"snapshot_bytes": 0, "input_bytes": 0, "snapshots": 0, "batches": 0}
## Voice counters (VoiceService.get_stats) at the last metrics line.
var _last_voice := {}


## True if this process should run as a dedicated server.
static func is_requested(options: Dictionary) -> bool:
	return options.has("server") or OS.has_feature("dedicated_server")


## The environment variables named in [constant OPTIONS] that are set.
static func read_environment() -> Dictionary:
	var found := {}
	for option: String in OPTIONS:
		var variable: String = OPTIONS[option][0]
		if OS.has_environment(variable):
			found[variable] = OS.get_environment(variable)
	return found


## Settings from [param options] (command line) over [param environment] over
## the defaults. On a bad value the result has an "error" entry instead.
static func config_from(options: Dictionary, environment: Dictionary) -> Dictionary:
	var result := {}
	for option: String in OPTIONS:
		var variable: String = OPTIONS[option][0]
		var default: Variant = OPTIONS[option][1]
		var text := ""
		if options.has(option):
			text = str(options[option])
		elif environment.has(variable):
			text = str(environment[variable])
		else:
			result[option] = default
			continue
		text = text.strip_edges()
		match typeof(default):
			TYPE_INT:
				if not text.is_valid_int():
					return {"error": "%s must be a whole number, got \"%s\"." % [option, text]}
				result[option] = text.to_int()
			TYPE_FLOAT:
				if not text.is_valid_float():
					return {"error": "%s must be a number, got \"%s\"." % [option, text]}
				result[option] = text.to_float()
			_:
				result[option] = text
	if result.port < 1 or result.port > 65535:
		return {"error": "port must be 1-65535, got %d." % result.port}
	if result["max-players"] < 1 or result["max-players"] > NetworkSession.MAX_DEDICATED_PLAYERS:
		return {"error": "max-players must be 1-%d, got %d."
				% [NetworkSession.MAX_DEDICATED_PLAYERS, result["max-players"]]}
	if result["idle-fps"] < 1:
		return {"error": "idle-fps must be at least 1."}
	if result["metrics-interval"] < 0.0:
		return {"error": "metrics-interval can't be negative."}
	if not is_finite(result["voice-range"]) or result["voice-range"] < VoiceConfig.MIN_HEARING_DISTANCE \
			or result["voice-range"] > VoiceConfig.MAX_HEARING_DISTANCE:
		return {"error": "voice-range must be %s-%s metres, got %s." % [VoiceConfig.MIN_HEARING_DISTANCE,
				VoiceConfig.MAX_HEARING_DISTANCE, result["voice-range"]]}
	if not is_finite(result["autosave-interval"]) or result["autosave-interval"] < 0.0:
		return {"error": "autosave-interval must be 0 (off) or more seconds, got %s." % result["autosave-interval"]}
	var data_dir := String(result["data-dir"])
	if data_dir.is_empty() or data_dir.begins_with("res://"):
		return {"error": "data-dir must be a writable folder, got \"%s\"." % data_dir}
	if String(result.bind).is_empty():
		result.bind = "*"
	return result


## Starts hosting with [param settings] (from [method config_from]).
func start(settings: Dictionary) -> Error:
	config = settings
	_physics_rate = Engine.physics_ticks_per_second
	var stop_file: String = config["stop-file"]
	if not stop_file.is_empty() and FileAccess.file_exists(stop_file):
		# Left over from before a restart (the container's /tmp survives one).
		DirAccess.remove_absolute(stop_file)
	var error := Network.host_dedicated(config.port, config["max-players"], config.bind)
	if error != OK:
		return error
	Network.player_joined.connect(_on_players_changed.unbind(2))
	Network.player_left.connect(_on_players_changed.unbind(1))
	_on_players_changed()
	# The World (and its Voice node) is loaded after this returns, and again
	# whenever Main reloads it: set the hearing distance as each one appears.
	get_tree().node_added.connect(_on_node_added)
	if not stop_file.is_empty():
		_add_timer(STOP_CHECK_SECONDS, _check_stop_file)
	if config["metrics-interval"] > 0.0:
		_add_timer(config["metrics-interval"], _print_metrics)
		_add_timer(1.0, _sample_worst_frame)
		_metrics_started_ms = Time.get_ticks_msec()
		_last_cpu_seconds = process_cpu_seconds()
	_log("started (pid %d): idle %d fps, active %d fps, metrics every %s s, stop file %s, voice range %s m" % [
			OS.get_process_id(), config["idle-fps"], _physics_rate, config["metrics-interval"],
			stop_file if not stop_file.is_empty() else "none", config["voice-range"]])
	return OK


func _on_node_added(node: Node) -> void:
	var voice := node as VoiceService
	if voice != null:
		voice.set_hearing_distance(config["voice-range"])
		_log("voice range %s m" % voice.get_max_distance())


func _sample_worst_frame() -> void:
	var worst := (Performance.get_monitor(Performance.TIME_PROCESS)
			+ Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)) * 1000.0
	_worst_sum_ms += worst
	_worst_max_ms = maxf(_worst_max_ms, worst)
	_worst_samples += 1


## True while no player is connected (the server is idling).
func is_idle() -> bool:
	return Network.get_player_ids().is_empty()


func _on_players_changed() -> void:
	var rate: int = config["idle-fps"] if is_idle() else _physics_rate
	if Engine.max_fps == rate:
		return
	# Physics runs at the frame rate's pace when idle too: with nobody there
	# nothing moves, and 60 physics steps a second would be wasted.
	Engine.physics_ticks_per_second = rate
	Engine.max_fps = rate
	_log("%s: %d fps" % ["idle" if is_idle() else "active", rate])


func _check_stop_file() -> void:
	var stop_file: String = config["stop-file"]
	if FileAccess.file_exists(stop_file):
		DirAccess.remove_absolute(stop_file)
		_log("stopping: stop file %s found" % stop_file)
		stop_requested.emit("stop file")


func _print_metrics() -> void:
	var seconds := maxf((Time.get_ticks_msec() - _metrics_started_ms) / 1000.0, 0.001)
	_metrics_started_ms = Time.get_ticks_msec()
	var cpu := process_cpu_seconds()
	var cpu_text := "n/a"
	if cpu >= 0.0 and _last_cpu_seconds >= 0.0:
		cpu_text = "%.1f" % ((cpu - _last_cpu_seconds) / seconds * 100.0)
	_last_cpu_seconds = cpu
	# worst_ms: the slowest frame of each second, averaged / the worst of all;
	# a frame at 60 fps has 16.7 ms. cpu: % of one core, all threads, the
	# average load. objects / orphans grow without bound if something leaks.
	var line := "players=%d fps=%d worst_ms=%.2f/%.2f cpu=%s rss_mb=%.1f nodes=%d objects=%d resources=%d orphans=%d" % [
		Network.get_player_ids().size(), Engine.get_frames_per_second(),
		_worst_sum_ms / maxi(_worst_samples, 1), _worst_max_ms, cpu_text, resident_memory_mb(),
		Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
		Performance.get_monitor(Performance.OBJECT_COUNT),
		Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT),
		Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)]
	_worst_sum_ms = 0.0
	_worst_max_ms = 0.0
	_worst_samples = 0
	var peer := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if peer != null and peer.host != null:
		var host := peer.host
		line += " up_Bps=%d down_Bps=%d up_pps=%.1f down_pps=%.1f" % [
			host.pop_statistic(ENetConnection.HOST_TOTAL_SENT_DATA) / seconds,
			host.pop_statistic(ENetConnection.HOST_TOTAL_RECEIVED_DATA) / seconds,
			host.pop_statistic(ENetConnection.HOST_TOTAL_SENT_PACKETS) / seconds,
			host.pop_statistic(ENetConnection.HOST_TOTAL_RECEIVED_PACKETS) / seconds]
	var movement := _movement()
	if movement != null:
		# Payload only: what the movement messages themselves weigh, to tell
		# them apart from headers and everything else in the totals above.
		line += " snapshot_payload_Bps=%d input_payload_Bps=%d snapshots_ps=%.1f batches_ps=%.1f" % [
			(movement.snapshot_bytes_sent - _last_movement.snapshot_bytes) / seconds,
			(movement.input_bytes_received - _last_movement.input_bytes) / seconds,
			(movement.snapshots_sent - _last_movement.snapshots) / seconds,
			(movement.batches_received - _last_movement.batches) / seconds]
		_last_movement = {"snapshot_bytes": movement.snapshot_bytes_sent,
				"input_bytes": movement.input_bytes_received, "snapshots": movement.snapshots_sent,
				"batches": movement.batches_received}
	var voice := _voice()
	if voice != null:
		# Voice payload in (from speakers) and out (to listeners), per second,
		# and the packets refused since the last line (rate, unknown sender,
		# malformed).
		var stats := voice.get_stats()
		var last := _last_voice
		if last.is_empty() or stats.received < last.received:  # first line, or a new World
			last = {"received": 0, "bytes_received": 0, "forwarded": 0, "bytes_forwarded": 0, "refused": 0}
		line += " voice_in_pps=%.1f voice_in_Bps=%d voice_out_pps=%.1f voice_out_Bps=%d voice_refused=%d" % [
			(stats.received - last.received) / seconds, (stats.bytes_received - last.bytes_received) / seconds,
			(stats.forwarded - last.forwarded) / seconds, (stats.bytes_forwarded - last.bytes_forwarded) / seconds,
			stats.refused - last.refused]
		_last_voice = stats
	_log(line)


func _movement() -> MovementReplicator:
	var world := get_tree().get_first_node_in_group(World.GROUP) as World
	return world.get_movement() if world != null else null


func _voice() -> VoiceService:
	var world := get_tree().get_first_node_in_group(World.GROUP) as World
	return world.get_voice() if world != null else null


## CPU time this process has used (user + system, all threads), in seconds,
## from Linux's /proc; -1 elsewhere.
static func process_cpu_seconds() -> float:
	var stat := FileAccess.open("/proc/self/stat", FileAccess.READ)
	if stat == null:
		return -1.0
	var text := stat.get_line()
	# Fields after the command name (which is in parentheses and may contain
	# spaces): state is field 3, utime 14, stime 15, in clock ticks (100/s).
	var fields := text.substr(text.rfind(")") + 2).split(" ")
	if fields.size() < 13:
		return -1.0
	return (fields[11].to_float() + fields[12].to_float()) / 100.0


## Memory the process really uses (resident set), in MiB. Read from Linux's
## /proc (release builds don't track Godot's own allocations); elsewhere the
## engine's figure, which debug builds have.
static func resident_memory_mb() -> float:
	var status := FileAccess.open("/proc/self/status", FileAccess.READ)
	if status != null:
		while not status.eof_reached():
			var line := status.get_line()
			if line.begins_with("VmRSS:"):
				return line.split(":")[1].strip_edges().to_int() / 1024.0  # "123456 kB"
	return Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0


func _add_timer(seconds: float, callback: Callable) -> Timer:
	var timer := Timer.new()
	timer.wait_time = seconds
	timer.autostart = true
	timer.timeout.connect(callback)
	add_child(timer)
	return timer


func _log(message: String) -> void:
	print("[Server] %s" % message)
