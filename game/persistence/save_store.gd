class_name SaveStore
extends RefCounted
## Server side: the one JSON file that keeps per-player state and world state
## between runs. Players are keyed by [PlayerIdentity] id; only a hash of each
## secret is stored. States are opaque here (callers decide what is in them) but
## must be JSON-safe. Note JSON.parse returns every number as a float, so
## callers cast what they read back.
##
## Writing: the new text goes to save.json.tmp (written, flushed and checked
## for errors), then the current save.json becomes save.json.bak and the temp
## file becomes save.json. At every moment a good save.json or a good .bak is
## on disk, so a crash mid-save loses at most that one save, and
## [method load_from_disk] falls back to the .bak when save.json is missing or
## unreadable. The .bak is only ever replaced by a save.json that this run
## loaded or wrote itself. (Each rename is atomic on one file system; the pair
## is not, which is what the fallback is for. Nothing calls fsync: a power cut
## can still lose what the OS had not written out.)
##
## A file we can't read is moved aside, never overwritten; a player record we
## can't read is skipped and the file copied aside first. A file written by a
## newer version makes the store read-only so a downgraded server can't destroy
## it. All timestamps are passed in, so tests are deterministic.
##
## New players cost a record only when they are first saved
## ([method set_player_state]), not when they say who they are, and only as
## fast as [member new_records_per_hour] allows. At [member max_players] the
## record seen longest ago is dropped, never one in [method protect] (players
## in the game); if all are protected the new one is refused.

const FORMAT_VERSION := 1
const FILE_NAME := "save.json"
const MAX_PLAYERS := 2000
## last_seen changes alone are written at most this often per player (they
## ride along with any other save in between).
const LAST_SEEN_WRITE_SECONDS := 3600
## A client can make up identities for free: new records are a budget, not a
## right. Refused players stay pending and are tried again at the next save.
const NEW_RECORDS_PER_HOUR := 30.0
const NEW_RECORDS_BURST := 8.0

enum Claim { NEW, RETURNING, WRONG_SECRET }

## Directory joined with FILE_NAME.
var path := ""
## Changed since the last successful save.
var dirty := false
## The file on disk is from a newer version; nothing is written.
var read_only := false
## save.json was missing or unreadable and the .bak was loaded instead.
var loaded_from_backup := false
## Player records skipped as unreadable by the last load (a copy of the file
## was kept, see load_from_disk).
var skipped_records := 0
## Records kept before the one with the oldest last_seen is dropped. Instance
## variables so tests need not create thousands of records or wait an hour.
var max_players := MAX_PLAYERS
var new_records_per_hour := NEW_RECORDS_PER_HOUR
var new_records_burst := NEW_RECORDS_BURST

var _players := {}
var _world := {}
## id -> {secret_hash, name, created}: claimed NEW, no record until first saved.
var _pending := {}
## ids that must not be evicted (players in the game).
var _protected := {}
## id -> last_seen as last written to (or read from) disk.
var _seen_on_disk := {}
## save.json is a file this run loaded or wrote, so it may become the .bak.
var _main_trusted := false
var _new_tokens := -1.0
var _new_tokens_at := 0


func _init(directory: String) -> void:
	DirAccess.make_dir_recursive_absolute(directory)
	path = directory.path_join(FILE_NAME)


func get_backup_path() -> String:
	return path + ".bak"


## Loads save.json, or the .bak when save.json is missing or unreadable.
## Returns OK when either loaded (see [member loaded_from_backup]),
## ERR_UNAVAILABLE when read-only, ERR_PARSE_ERROR when nothing usable was
## found (unreadable files were moved aside; the store starts empty).
func load_from_disk() -> Error:
	_players = {}
	_world = {}
	_pending = {}
	_seen_on_disk = {}
	dirty = false
	read_only = false
	loaded_from_backup = false
	skipped_records = 0
	_main_trusted = false
	var result := OK
	if FileAccess.file_exists(path):
		result = _load_file(path)
		if result == OK:
			_main_trusted = true
			return OK
		if read_only:
			return ERR_UNAVAILABLE
	var backup := get_backup_path()
	if not FileAccess.file_exists(backup):
		return result
	printerr("Save %s is %s; loading the backup %s." % [path,
			"missing" if result == OK else "unreadable", backup])
	var backup_result := _load_file(backup)
	if backup_result == OK:
		loaded_from_backup = true
		return OK
	if read_only:
		return ERR_UNAVAILABLE
	return backup_result


## Writes the file if anything changed. Returns OK without touching the disk
## when clean, ERR_UNAVAILABLE when read-only. On any error the files on disk
## are as they were and the store stays dirty.
func save() -> Error:
	if read_only:
		return ERR_UNAVAILABLE
	if not dirty:
		return OK
	var text := JSON.stringify({"version": FORMAT_VERSION, "players": _players, "world": _world}, "\t")
	var temp := path + ".tmp"
	var write_error := _write_text(temp, text)
	if write_error != OK:
		DirAccess.remove_absolute(temp)
		return write_error
	var backup := get_backup_path()
	var moved_to_backup := false
	if FileAccess.file_exists(path):
		if _main_trusted:
			# save.json is good: it may replace the .bak.
			if FileAccess.file_exists(backup):
				var remove_error := DirAccess.remove_absolute(backup)
				if remove_error != OK:
					DirAccess.remove_absolute(temp)
					return remove_error
			var backup_error := DirAccess.rename_absolute(path, backup)
			if backup_error != OK:
				DirAccess.remove_absolute(temp)
				return backup_error
			moved_to_backup = true
		else:
			# A save.json we never read (it appeared after loading): keep it
			# aside, never let it become the backup or vanish.
			_move_aside(path, "unknown")
	var rename_error := DirAccess.rename_absolute(temp, path)
	if rename_error != OK:
		if moved_to_backup:
			DirAccess.rename_absolute(backup, path)  # put the old file back
		DirAccess.remove_absolute(temp)
		return rename_error
	_main_trusted = true
	dirty = false
	for id: String in _players:
		_seen_on_disk[id] = _players[id]["last_seen"]
	return OK


## Checks an identity. A known one is RETURNING (its name and last_seen are
## refreshed) or WRONG_SECRET (nothing changes). An unknown one is NEW and
## only remembered: no record exists until [method set_player_state] saves
## it. The caller has already run PlayerIdentity.is_valid_id /
## is_valid_secret on both.
func claim(id: String, secret: String, player_name: String, now_unix: int) -> Claim:
	assert(PlayerIdentity.is_valid_id(id) and PlayerIdentity.is_valid_secret(secret))
	var secret_hash := PlayerIdentity.hash_secret(secret)
	if _players.has(id):
		var record: Dictionary = _players[id]
		if record["secret_hash"] != secret_hash:
			return Claim.WRONG_SECRET
		if record["name"] != player_name:
			record["name"] = player_name
			dirty = true
		touch(id, now_unix)
		return Claim.RETURNING
	if _pending.has(id) and _pending[id]["secret_hash"] != secret_hash:
		return Claim.WRONG_SECRET
	_pending[id] = {"secret_hash": secret_hash, "name": player_name, "created": now_unix}
	return Claim.NEW


## A record exists for [param id] (pending NEW claims don't count).
func has_player(id: String) -> bool:
	return _players.has(id)


## Claimed NEW and not saved yet.
func is_pending(id: String) -> bool:
	return _pending.has(id)


## Drops a pending NEW claim that was never saved (the player left unsaved).
func forget_pending(id: String) -> void:
	_pending.erase(id)


## [param id] is in the game: never evicted while protected.
func protect(id: String) -> void:
	_protected[id] = true


func release(id: String) -> void:
	_protected.erase(id)


func player_count() -> int:
	return _players.size()


## A copy, so callers can't change the store by accident. {} if unknown.
func get_player_state(id: String) -> Dictionary:
	if not _players.has(id):
		return {}
	return (_players[id]["state"] as Dictionary).duplicate(true)


## Stores [param state] for [param id]; for a pending NEW claim this creates
## the record. Returns OK, ERR_DOES_NOT_EXIST (never claimed), ERR_BUSY (too
## many new records lately: try again later) or ERR_OUT_OF_MEMORY (full, and
## every record belongs to a player in the game).
func set_player_state(id: String, state: Dictionary, now_unix: int) -> Error:
	if not _players.has(id):
		if not _pending.has(id):
			return ERR_DOES_NOT_EXIST
		var error := _create(id, now_unix)
		if error != OK:
			return error
	var record: Dictionary = _players[id]
	record["state"] = state.duplicate(true)
	record["last_seen"] = now_unix
	dirty = true
	return OK


## The player was seen (still in the game, or leaving unchanged). Updates
## last_seen in memory; marks the store dirty only when what is on disk is
## over LAST_SEEN_WRITE_SECONDS old, so idle players don't cause a write
## every autosave.
func touch(id: String, now_unix: int) -> void:
	if not _players.has(id):
		return
	_players[id]["last_seen"] = now_unix
	if now_unix - int(_seen_on_disk.get(id, 0)) >= LAST_SEEN_WRITE_SECONDS:
		dirty = true


## Unix time the player was last claimed, seen or saved; 0 if unknown.
func get_last_seen(id: String) -> int:
	return _players[id]["last_seen"] if _players.has(id) else 0


## Name given at the last claim; "" if unknown.
func get_player_name(id: String) -> String:
	return _players[id]["name"] if _players.has(id) else ""


func get_world_state() -> Dictionary:
	return _world.duplicate(true)


func set_world_state(state: Dictionary) -> void:
	_world = state.duplicate(true)
	dirty = true


# --- Records ----------------------------------------------------------------------

func _create(id: String, now_unix: int) -> Error:
	var victim := ""
	if _players.size() >= max_players:
		victim = _oldest_unprotected_id()
		if victim.is_empty():
			return ERR_OUT_OF_MEMORY
	if not _take_new_token(now_unix):
		return ERR_BUSY
	if not victim.is_empty():
		_players.erase(victim)
		_seen_on_disk.erase(victim)
	var pending: Dictionary = _pending[id]
	_pending.erase(id)
	_players[id] = {
		"secret_hash": pending["secret_hash"],
		"name": pending["name"],
		"created": pending["created"],
		"last_seen": now_unix,
		"state": {},
	}
	return OK


## A token bucket in Unix seconds, shared by everyone.
func _take_new_token(now_unix: int) -> bool:
	if _new_tokens < 0.0:
		_new_tokens = new_records_burst
		_new_tokens_at = now_unix
	_new_tokens = minf(new_records_burst,
			_new_tokens + maxi(0, now_unix - _new_tokens_at) * new_records_per_hour / 3600.0)
	_new_tokens_at = now_unix
	if _new_tokens < 1.0:
		return false
	_new_tokens -= 1.0
	return true


func _oldest_unprotected_id() -> String:
	var oldest := ""
	var oldest_seen := 0
	for id: String in _players:
		if _protected.has(id):
			continue
		var seen: int = _players[id]["last_seen"]
		if oldest.is_empty() or seen < oldest_seen:
			oldest = id
			oldest_seen = seen
	return oldest


# --- Files ------------------------------------------------------------------------

## Reads [param file_path] into the store. A file that is not a save at all is
## moved aside (ERR_PARSE_ERROR); unreadable player records (or world) are
## skipped, after copying the file aside so nothing is lost by the next save.
func _load_file(file_path: String) -> Error:
	var text := FileAccess.get_file_as_string(file_path)
	var json := JSON.new()  # parse(), unlike parse_string(), doesn't print an engine error
	var parsed: Variant = json.data if json.parse(text) == OK else null
	if not parsed is Dictionary or not _is_number(parsed.get("version")):
		return _set_aside(file_path, "not a save file")
	var version := int(parsed["version"])
	if version > FORMAT_VERSION:
		read_only = true
		printerr("Save %s is version %d, newer than %d: read-only, left untouched." % [file_path, version, FORMAT_VERSION])
		return ERR_UNAVAILABLE
	if version < 1 or not parsed.get("players") is Dictionary:
		return _set_aside(file_path, "unexpected shape")
	var players: Dictionary = parsed["players"]
	var loaded := {}
	var skipped := 0
	for id: Variant in players:
		var record: Variant = players[id]
		if not id is String or not PlayerIdentity.is_valid_id(id) or not record is Dictionary \
				or not record.get("secret_hash") is String or not record.get("name") is String \
				or not _is_number(record.get("created")) or not _is_number(record.get("last_seen")) \
				or not record.get("state", {}) is Dictionary:
			skipped += 1
			continue
		loaded[id] = {
			"secret_hash": record["secret_hash"],
			"name": record["name"],
			"created": int(record["created"]),
			"last_seen": int(record["last_seen"]),
			"state": record.get("state", {}),
		}
	var world: Variant = parsed.get("world", {})
	var bad_world := not world is Dictionary
	if skipped > 0 or bad_world:
		var copy := _free_name("save.skipped-%d" % int(Time.get_unix_time_from_system()))
		var copy_error := DirAccess.copy_absolute(file_path, copy)
		printerr("Save %s: skipped %d unreadable player record(s)%s; the file as it was is kept as %s (%s)."
				% [file_path, skipped, " and the unreadable world state" if bad_world else "", copy,
				error_string(copy_error)])
		if copy_error != OK:
			# Without a copy the next save would drop them for good: keep the
			# file instead and start empty, as for an unreadable file.
			return _set_aside(file_path, "skipped records, and no copy could be made")
	_players = loaded
	_world = world if not bad_world else {}
	skipped_records = skipped
	for id: String in _players:
		_seen_on_disk[id] = _players[id]["last_seen"]
	return OK


## Writes, flushes and checks: a full disk or a failed write is an error, not
## a short file.
static func _write_text(file_path: String, text: String) -> Error:
	var file := FileAccess.open(file_path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	var stored := file.store_string(text)
	file.flush()
	var error := file.get_error()
	file.close()
	if not stored and error == OK:
		error = ERR_FILE_CANT_WRITE
	return error


## Moves the unreadable file next to itself, so a later save can't overwrite it.
func _set_aside(file_path: String, reason: String) -> Error:
	var target := _move_aside(file_path, "corrupt")
	printerr("Save %s unreadable (%s); moved to %s. Starting empty." % [file_path, reason, target])
	_players = {}
	_world = {}
	return ERR_PARSE_ERROR


## Renames [param file_path] to save.<kind>-<unix>.json (or .bak.<kind>-…
## for the backup) and returns the new path, or the error text.
func _move_aside(file_path: String, kind: String) -> String:
	var prefix := "save.bak." if file_path.ends_with(".bak") else "save."
	var target := _free_name("%s%s-%d" % [prefix, kind, int(Time.get_unix_time_from_system())])
	var error := DirAccess.rename_absolute(file_path, target)
	return target if error == OK else "nowhere (%s)" % error_string(error)


## [param stem].json in the save's folder, or stem-2.json, … if taken.
func _free_name(stem: String) -> String:
	var directory := path.get_base_dir()
	var target := directory.path_join(stem + ".json")
	var n := 1
	while FileAccess.file_exists(target):
		n += 1
		target = directory.path_join("%s-%d.json" % [stem, n])
	return target


static func _is_number(value: Variant) -> bool:
	return value is float or value is int
