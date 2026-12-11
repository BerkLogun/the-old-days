class_name PersistenceService
extends Node
## Keeps players and the ground between sessions. Lives in the World as
## "Persistence", so its path is the same on every machine (RPCs address nodes
## by path), like World/Chat.
##
## Host (listen host or dedicated server): owns the [SaveStore], one JSON file
## in [member data_dir]. When a player says who they are ([method _identify]),
## the host checks the identity against the store and either gives them back
## what they carried, where they stood and which way they looked, or lets them
## keep their fresh spawn. Their state is written back when they leave, every
## [member autosave_interval] seconds and from [method save_all] (Main calls
## it before closing a hosted session). What lies on the ground is saved with
## them and put back once, when the host's World comes up.
##
## Client: sends its [PlayerIdentity] once, when its session starts, and
## applies the look direction the host sends back ([method _restore_pose]).
##
##   client  session_started -> _identify(id, secret)            ---> host
##   host    the sender is a player on the roster, its first identify,
##           both strings valid -> SaveStore.claim(...)
##           NEW: the player keeps the fresh spawn
##           RETURNING: Player.apply_state(saved);
##                      _restore_pose(position, yaw, pitch) to the owner <---
##           WRONG_SECRET, or the identity is already playing: anonymous
## The listen host's own player has no RPC: the host identifies it directly
## with this machine's identity file.
##
## A new identity gets a record in the save only when that player is first
## saved (and only as fast as the SaveStore's budget for new records allows),
## and players in the game are never evicted from a full save: making up
## identities costs a client nothing, so it must cost the server little.
##
## Anonymous players play normally and are never saved. Nothing here is fatal:
## a save file that can't be read or written is logged and the session goes on
## unsaved. Who the player is comes from the connection
## (get_remote_sender_id), never from an argument; the secret is never logged.

## Server: a player said who they are; [param result] is a [enum Result].
## For tests and diagnostics.
signal identified(peer_id: int, result: Result)

## What became of an identify.
## IGNORED: not counted (not a player, not the first try, or nothing is saved
## this session). ANONYMOUS: plays unsaved. NEW and RETURNING: bound to the
## identity, saved when they leave.
enum Result { IGNORED, ANONYMOUS, NEW, RETURNING }

const DEFAULT_AUTOSAVE_INTERVAL := 60.0
const LOG_PREFIX := "[Persistence]"
## Characters of an identity id shown in the log (enough to tell players apart).
const LOGGED_ID_LENGTH := 8
## _identify messages accepted per peer: a burst of 3, then one every 2 s. The
## game sends one per session; the rest only stop floods.
const IDENTIFY_RATE := 0.5
const IDENTIFY_BURST := 3.0
## Refused saves of new players are logged at most this often (with a count).
const REFUSAL_LOG_MS := 5000
## Peers whose repeated identifies were already logged, forgotten past this many.
const MAX_QUIET_PEERS := 256

## Where a host keeps its save and this machine its identity when the command
## line names no other place. The local tests point these at a scratch folder.
static var default_data_dir := "user://"
static var default_identity_path := PlayerIdentity.PATH

## Set by [method configure] before the World enters the tree. Off by default,
## so a World that tests or tools create on their own never touches a file.
var enabled := false
## Host: the folder of the save file (SaveStore.FILE_NAME).
var data_dir := ""
## Client and listen host: this machine's identity file.
var identity_path := ""
## Host: seconds between automatic saves; 0 = only when players leave and
## when the session closes.
var autosave_interval := DEFAULT_AUTOSAVE_INTERVAL

var _identify_limiter := RateLimiter.new("identify messages", IDENTIFY_RATE, IDENTIFY_BURST)
## Host: peers whose ignored identifies were logged once already.
var _quiet_peers: Dictionary[int, bool] = {}
var _refused_since_log := 0
var _last_refusal_log_ms := -REFUSAL_LOG_MS

## Lines this service has logged (tests check floods stay quiet).
var log_lines := 0

## Host: null when nothing is saved this session (off, or a file we must not
## write, see SaveStore.read_only).
var _store: SaveStore
## Host: peer id -> identity id of the players who are saved.
var _bound: Dictionary[int, String] = {}
## Host: peers that have used their one identify this session.
var _identified: Dictionary[int, bool] = {}
## This machine's identity (client and listen host), read once.
var _identity: PlayerIdentity
## Client: a restore that arrived before our own player did.
var _pending_pose := {}


## Applies Main's settings: {enabled, data_dir, identity_path,
## autosave_interval} (see Main.persistence_settings). Call before the World
## enters the tree; missing keys keep their value.
func configure(settings: Dictionary) -> void:
	enabled = bool(settings.get("enabled", enabled))
	data_dir = str(settings.get("data_dir", data_dir))
	identity_path = str(settings.get("identity_path", identity_path))
	autosave_interval = float(settings.get("autosave_interval", autosave_interval))


func _ready() -> void:
	Network.session_started.connect(_on_session_started)
	Network.player_left.connect(_on_player_left)
	# Clients load the World before they connect; the host's World comes up
	# while it is already hosting (and its own player already exists: this
	# node is after the PlayerSpawner in the World).
	if Network.is_host():
		_start_hosting()


## Host: true while players are being saved this session.
func is_saving() -> bool:
	return _store != null


## Host: the identity id [param peer_id] is saved under, "" if anonymous.
func get_bound_id(peer_id: int) -> String:
	return _bound.get(peer_id, "")


## Host: the store in use (null when nothing is saved). For tests.
func get_store() -> SaveStore:
	return _store


## Host: writes every saved player and what lies on the ground, if anything
## changed since the last save. Main calls this before it closes a hosted
## session: [code]Network.leave()[/code] tells nobody's [code]player_left[/code], so this is the
## last chance. Returns the store's error (OK when nothing needed writing).
func save_all() -> Error:
	if _store == null or not Network.is_host():
		return OK
	_update_everyone(_now())
	return _write("save")


# --- Host ---------------------------------------------------------------------

func _start_hosting() -> void:
	if not enabled:
		_log("off: nothing is saved this session")
		return
	if data_dir.is_empty():
		_log("no folder named for the save: nothing is saved this session")
		return
	DirAccess.make_dir_recursive_absolute(data_dir)
	if not DirAccess.dir_exists_absolute(data_dir):
		_log("can't create the folder %s: nothing is saved this session" % _shown(data_dir))
		return
	var store := SaveStore.new(data_dir)
	var error := store.load_from_disk()
	if store.read_only:
		_log("%s was written by a newer version of the game; it is left alone and nothing is saved this session"
				% _shown(store.path))
		return
	if store.loaded_from_backup:
		_log("%s was missing or unreadable: loaded the backup %s (see above)"
				% [_shown(store.path), _shown(store.get_backup_path())])
	elif error != OK:
		_log("%s could not be read (moved aside, see above); starting a new save" % _shown(store.path))
	if store.skipped_records > 0:
		_log("skipped %d unreadable player record(s); the original file was copied aside (see above)"
				% store.skipped_records)
	_store = store
	_apply_world_state()
	_log("saving to %s: %d player(s) known, %s" % [_shown(store.path), store.player_count(),
			"autosave every %s s" % autosave_interval if autosave_interval > 0.0 else "no autosave"])
	if autosave_interval > 0.0:
		var timer := Timer.new()
		timer.name = "Autosave"
		timer.wait_time = autosave_interval
		timer.autostart = true
		timer.timeout.connect(save_all)
		add_child(timer)
	if not Network.is_dedicated_server() and not identity_path.is_empty():
		# The listen host's own player: no RPC to itself.
		_handle_identify(multiplayer.get_unique_id(), _local_identity().id, _local_identity().secret)


## Once, as the World comes up: the items that lay on the ground.
func _apply_world_state() -> void:
	var records: Variant = _store.get_world_state().get("dropped_items", [])
	if records is Array and not (records as Array).is_empty():
		_spawner().apply_state(records)
		_log("put %d item(s) back on the ground" % _spawner().get_state().size())


## The server side of [method _identify], with the sender from the connection.
func _handle_identify(peer_id: int, id: String, secret: String) -> Result:
	if _store == null or not Network.is_host():
		return Result.IGNORED
	var player_name := Network.get_player_name(peer_id)
	if player_name.is_empty():
		_log_once(peer_id, "ignored an identity from peer %d: not a player (further ones not logged)" % peer_id)
		return Result.IGNORED
	if _identified.has(peer_id):
		_log_once(peer_id, "ignored a second identity from %s (further ones not logged)" % _who(peer_id))
		return Result.IGNORED
	_identified[peer_id] = true
	# Nothing reads either string before these checks (not even the log).
	if not PlayerIdentity.is_valid_id(id) or not PlayerIdentity.is_valid_secret(secret):
		return _anonymous(peer_id, "sent a malformed identity")
	var player := _player(peer_id)
	if player == null:
		return _anonymous(peer_id, "has no player")
	for other_id in _bound:
		if _bound[other_id] == id:
			# Two game windows on one PC share one identity file: the second
			# plays unsaved instead of fighting over the record.
			return _anonymous(peer_id, "uses identity %s, which %s is already playing as"
					% [_short(id), _who(other_id)])
	match _store.claim(id, secret, player_name, _now()):
		SaveStore.Claim.WRONG_SECRET:
			return _anonymous(peer_id, "gave the wrong secret for identity %s" % _short(id))
		SaveStore.Claim.NEW:
			_bind(peer_id, id)
			_log("%s is new (identity %s)" % [_who(peer_id), _short(id)])
			identified.emit(peer_id, Result.NEW)
			return Result.NEW
	_bind(peer_id, id)
	var saved := _store.get_player_state(id)
	if player.apply_state(saved):
		var pose := Player.pose_from_state(saved)
		# The owner's camera and inputs keep the look direction, so it is told
		# too (the listen host's own player is already done).
		if peer_id != multiplayer.get_unique_id() and peer_id in multiplayer.get_peers():
			_restore_pose.rpc_id(peer_id, pose.position, pose.yaw, pose.pitch)
		_log("%s is back (identity %s): at %s with %s" % [_who(peer_id), _short(id),
				_rounded(pose.position), _carried(player)])
	else:
		_log("%s is back (identity %s): no usable saved place, keeps the spawn, with %s"
				% [_who(peer_id), _short(id), _carried(player)])
	identified.emit(peer_id, Result.RETURNING)
	return Result.RETURNING


func _bind(peer_id: int, id: String) -> void:
	_bound[peer_id] = id
	_store.protect(id)


func _anonymous(peer_id: int, reason: String) -> Result:
	_log("%s %s; plays unsaved" % [_who(peer_id), reason])
	identified.emit(peer_id, Result.ANONYMOUS)
	return Result.ANONYMOUS


## The roster name is already gone here, but the player node is still there
## until the end of the frame (the PlayerSpawner only queued it for freeing).
## The write that saves the leaving player also brings the ground and everyone
## else up to date: a file with the new player record but the ground from the
## last autosave would, after a crash, duplicate what they picked up and lose
## what they dropped. Nothing is written if nothing changed.
func _on_player_left(peer_id: int) -> void:
	if not Network.is_host():
		return
	_identified.erase(peer_id)
	_quiet_peers.erase(peer_id)
	if not _bound.has(peer_id):
		return
	var id: String = _bound[peer_id]
	_bound.erase(peer_id)
	if _store == null:
		return
	var now := _now()
	var player := _player(peer_id)
	if player != null:
		_update_player(peer_id, id, player.get_state(), now)
	_store.release(id)
	_store.forget_pending(id)  # refused or never saved: plays unsaved
	_update_everyone(now)
	_write("player %d left" % peer_id)


## Every player still in the game, and the ground.
func _update_everyone(now: int) -> void:
	for peer_id in _bound:
		var player := _player(peer_id)
		if player != null:
			_update_player(peer_id, _bound[peer_id], player.get_state(), now)
	_update_world()


## Marks a player's state for saving only if it changed, so an autosave with
## nobody doing anything writes nothing; unchanged, they are only seen
## (SaveStore.touch). A new player's first save creates their record, which
## the store may refuse (see SaveStore.set_player_state).
func _update_player(peer_id: int, id: String, state: Dictionary, now: int) -> void:
	if not _store.is_pending(id) and _canonical(state) == _canonical(_store.get_player_state(id)):
		_store.touch(id, now)
		return
	var error := _store.set_player_state(id, state, now)
	if error != OK:
		_log_refusal(peer_id, id, error)


## Merges, so world keys this version doesn't know survive a save.
func _update_world() -> void:
	var world := _store.get_world_state()
	var items := _spawner().get_state()
	if _canonical(world.get("dropped_items")) != _canonical(items):
		world["dropped_items"] = items
		_store.set_world_state(world)


func _log_refusal(peer_id: int, id: String, error: Error) -> void:
	_refused_since_log += 1
	var now_ms := Time.get_ticks_msec()
	if now_ms - _last_refusal_log_ms < REFUSAL_LOG_MS:
		return
	var why := "the save is full of players who are in the game" if error == ERR_OUT_OF_MEMORY \
			else "too many new players lately (players still in the game are tried again at the next save)" if error == ERR_BUSY \
			else error_string(error)
	_log("could not save %d new player(s), latest %s (identity %s): %s"
			% [_refused_since_log, _who(peer_id), _short(id), why])
	_refused_since_log = 0
	_last_refusal_log_ms = now_ms


## Saves if the store has changes; logs a failure, never stops the game.
func _write(why: String) -> Error:
	var was_dirty := _store.dirty
	var error := _store.save()
	if error != OK:
		_log("could not write %s (%s): %s" % [_shown(_store.path), why, error_string(error)])
	elif was_dirty:
		_log("saved (%s): %d player(s) known" % [why, _store.player_count()])
	return error


## As the file will hold it: through JSON (every number a float) with sorted
## keys, so a state compares equal to what was read back from disk.
static func _canonical(value: Variant) -> String:
	return JSON.stringify(JSON.parse_string(JSON.stringify(value)), "", true)


# --- Client -------------------------------------------------------------------

func _on_session_started() -> void:
	if not enabled or Network.is_host() or identity_path.is_empty():
		return
	var identity := _local_identity()
	_identify.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, identity.id, identity.secret)


func _apply_pending_pose(player: Player) -> void:
	if player == null or _pending_pose.is_empty():
		return
	_world().local_player_changed.disconnect(_apply_pending_pose)
	player.restore_pose(_pending_pose.position, _pending_pose.yaw, _pending_pose.pitch)
	_pending_pose = {}


# --- RPCs ---------------------------------------------------------------------

## Client -> host, once per session: who this player is.
@rpc("any_peer", "call_remote", "reliable")
func _identify(id: String, secret: String) -> void:
	if not Network.is_host():
		return
	var peer_id := multiplayer.get_remote_sender_id()
	if _identify_limiter.allow(peer_id):
		_handle_identify(peer_id, id, secret)


## Host -> the owner of a restored player: where it stands and looks now.
@rpc("authority", "call_remote", "reliable")
func _restore_pose(position: Vector3, yaw: float, pitch: float) -> void:
	if Network.is_host() or not position.is_finite() or not is_finite(yaw) or not is_finite(pitch):
		return
	var player := _world().get_local_player()
	if player != null:
		player.restore_pose(position, yaw, pitch)
		return
	# Our own player is replicated before this message (same reliable
	# channel, sent first), but keep it for when it appears all the same.
	if _pending_pose.is_empty():
		_world().local_player_changed.connect(_apply_pending_pose)
	_pending_pose = {"position": position, "yaw": yaw, "pitch": pitch}


# --- Helpers ------------------------------------------------------------------

func _local_identity() -> PlayerIdentity:
	if _identity == null:
		DirAccess.make_dir_recursive_absolute(identity_path.get_base_dir())
		_identity = PlayerIdentity.load_or_create(identity_path)
	return _identity


func _world() -> World:
	return get_parent() as World


func _spawner() -> DroppedItemSpawner:
	return _world().get_node("DroppedItemSpawner") as DroppedItemSpawner


func _player(peer_id: int) -> Player:
	return _world().get_node_or_null("Players/%d" % peer_id) as Player


func _who(peer_id: int) -> String:
	var player_name := Network.get_player_name(peer_id)
	return "%s (%d)" % [player_name, peer_id] if not player_name.is_empty() else "peer %d" % peer_id


static func _short(id: String) -> String:
	return id.left(LOGGED_ID_LENGTH)


static func _shown(path: String) -> String:
	return ProjectSettings.globalize_path(path)


static func _rounded(at: Vector3) -> String:
	return "(%.2f, %.2f, %.2f)" % [at.x, at.y, at.z]


static func _carried(player: Player) -> String:
	var names := PackedStringArray()
	for id in player.get_items().get_item_ids():
		names.append(String(id))
	return "nothing" if names.is_empty() else ", ".join(names)


static func _now() -> int:
	return int(Time.get_unix_time_from_system())


## Logs [param message] only the first time for [param peer_id] (until it
## leaves), so repeated identifies can't flood the log.
func _log_once(peer_id: int, message: String) -> void:
	if _quiet_peers.has(peer_id):
		return
	if _quiet_peers.size() >= MAX_QUIET_PEERS:
		_quiet_peers.clear()
	_quiet_peers[peer_id] = true
	_log(message)


func _log(message: String) -> void:
	log_lines += 1
	print("%s %s" % [LOG_PREFIX, message])
