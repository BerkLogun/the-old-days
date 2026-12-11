extends LocalTest
## PlayerIdentity and SaveStore: pure unit tests, no scene and no network.

const DIR := "user://test_persistence_store"
const NOW := 1000000


func module_name() -> String:
	return "persistence_store"


func run() -> void:
	_clean()
	_test_validators()
	_test_identity()
	_test_claims()
	_test_round_trip()
	_test_backup_and_clean_save()
	_test_corrupt_file()
	_test_newer_version()
	_test_eviction()
	_clean()


func _id(n: int) -> String:
	return "%032x" % n


func _secret(n: int) -> String:
	return "%064x" % n


func _test_validators() -> void:
	print("Identity validators")
	check(PlayerIdentity.is_valid_id("0123456789abcdef0123456789abcdef"), "a 32-char lowercase hex id is valid")
	check(PlayerIdentity.is_valid_secret(_secret(255)), "a 64-char lowercase hex secret is valid")
	check(not PlayerIdentity.is_valid_id(_id(1).substr(1)) and not PlayerIdentity.is_valid_id(_id(1) + "0"),
			"an id of the wrong length is rejected")
	check(not PlayerIdentity.is_valid_secret(_secret(1).substr(1)) and not PlayerIdentity.is_valid_secret(_id(1)),
			"a secret of the wrong length is rejected")
	check(not PlayerIdentity.is_valid_id("0123456789ABCDEF0123456789abcdef"), "uppercase hex is rejected")
	check(not PlayerIdentity.is_valid_id("0123456789abcdef0123456789abcdeg"), "non-hex characters are rejected")
	check(not PlayerIdentity.is_valid_id("-123456789abcdef0123456789abcdef")
			and not PlayerIdentity.is_valid_id("0x23456789abcdef0123456789abcdef"), "signs and prefixes are rejected")
	check(not PlayerIdentity.is_valid_id(_id(1).substr(1) + "\n") and not PlayerIdentity.is_valid_id(""),
			"a newline in place of a character, and the empty string, are rejected")
	check(PlayerIdentity.hash_secret("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
			"hash_secret is the SHA-256 hex of the text")


func _test_identity() -> void:
	print("Identity file")
	DirAccess.make_dir_recursive_absolute(DIR)
	var path := DIR + "/identity.cfg"
	var first := PlayerIdentity.load_or_create(path)
	check(PlayerIdentity.is_valid_id(first.id) and PlayerIdentity.is_valid_secret(first.secret),
			"a missing file gives a fresh, valid identity")
	check(FileAccess.file_exists(path), "and it is saved")
	var again := PlayerIdentity.load_or_create(path)
	check(again.id == first.id and again.secret == first.secret, "reloading gives the same pair")
	var other := PlayerIdentity.load_or_create(DIR + "/identity_other.cfg")
	check(other.id != first.id and other.secret != first.secret, "another file gets another identity")

	var bad := ConfigFile.new()
	bad.set_value("identity", "id", "short")
	bad.set_value("identity", "secret", first.secret)
	bad.save(path)
	var bad_text := FileAccess.get_file_as_string(path)
	var regenerated := PlayerIdentity.load_or_create(path)
	check(PlayerIdentity.is_valid_id(regenerated.id) and regenerated.id != first.id,
			"an invalid id is regenerated")
	var aside := Array(DirAccess.get_files_at(DIR)).filter(func(f: String) -> bool: return f.begins_with("identity.corrupt-"))
	check(aside.size() == 1 and FileAccess.get_file_as_string(DIR + "/" + aside[0]) == bad_text,
			"the invalid file is kept as identity.corrupt-<time>.cfg, not overwritten")
	check(not FileAccess.file_exists(path + ".tmp"), "the new file went through a temp file, none left behind")
	var kept := PlayerIdentity.load_or_create(path)
	check(kept.id == regenerated.id and kept.secret == regenerated.secret, "and the new pair is what was saved")

	var garbage := FileAccess.open(path, FileAccess.WRITE)
	garbage.store_string("this is [not a config")
	garbage.close()
	check(PlayerIdentity.is_valid_id(PlayerIdentity.load_or_create(path).id), "an unparsable file is regenerated")

	var unwritable := PlayerIdentity.load_or_create(DIR + "/missing_dir/identity.cfg")
	check(PlayerIdentity.is_valid_id(unwritable.id), "if saving fails the identity still works for this run")


func _fresh_store(name: String) -> SaveStore:
	var store := SaveStore.new(DIR + "/" + name)
	store.load_from_disk()
	return store


func _test_claims() -> void:
	print("Claims")
	var store := _fresh_store("claims")
	check(not store.dirty and store.player_count() == 0, "a new store is empty and clean")
	check(store.claim(_id(1), _secret(1), "Ann", NOW) == SaveStore.Claim.NEW, "an unknown id is NEW")
	check(not store.has_player(_id(1)) and store.player_count() == 0 and not store.dirty and store.is_pending(_id(1)),
			"a NEW claim makes no record and doesn't dirty the store (it is only pending)")
	check(store.claim(_id(1), _secret(2), "Thief", NOW + 1) == SaveStore.Claim.WRONG_SECRET,
			"a pending id with another secret is WRONG_SECRET")
	check(store.set_player_state(_id(1), {"x": 1}, NOW + 2) == OK and store.has_player(_id(1))
			and not store.is_pending(_id(1)) and store.dirty, "its first save creates the record")
	check(store.save() == OK and not store.dirty, "(saved)")
	check(store.claim(_id(1), _secret(1), "Ann", NOW + 5) == SaveStore.Claim.RETURNING and not store.dirty,
			"the same id and secret is RETURNING; same name, last_seen just written: nothing to write")
	check(store.get_last_seen(_id(1)) == NOW + 5, "last_seen is refreshed in memory")
	check(store.claim(_id(1), _secret(1), "Annie", NOW + 6) == SaveStore.Claim.RETURNING and store.dirty
			and store.get_player_name(_id(1)) == "Annie", "a new name is written")
	check(store.claim(_id(1), _secret(2), "Thief", NOW + 9) == SaveStore.Claim.WRONG_SECRET,
			"a different secret is WRONG_SECRET")
	check(store.get_player_name(_id(1)) == "Annie" and store.get_last_seen(_id(1)) == NOW + 6,
			"and changes nothing")
	check(store.get_player_state(_id(99)).is_empty(), "the state of an unknown id is {}")
	check(store.set_player_state(_id(99), {"x": 1}, NOW) == ERR_DOES_NOT_EXIST
			and not store.has_player(_id(99)) and store.player_count() == 1, "state for an unclaimed id is refused")
	store.claim(_id(2), _secret(2), "Bob", NOW)
	store.forget_pending(_id(2))
	check(store.set_player_state(_id(2), {}, NOW) == ERR_DOES_NOT_EXIST, "a forgotten pending claim makes no record")
	var state := {"pos": [1.0, 2.0], "items": ["a"]}
	store.set_player_state(_id(1), state, NOW + 7)
	state["items"].append("b")
	var got := store.get_player_state(_id(1))
	check(got["items"] == ["a"], "stored state is a copy of what was passed in")
	got["items"].append("c")
	check(store.get_player_state(_id(1))["items"] == ["a"], "and what is read back is a copy too")
	check(store.get_last_seen(_id(1)) == NOW + 7, "set_player_state updates last_seen")
	var world := {"n": 3}
	store.set_world_state(world)
	world["n"] = 4
	check(store.get_world_state() == {"n": 3}, "world state is copied in")
	check(_fresh_store("claims_empty").get_world_state().is_empty(), "world state is {} when none")

	print("last_seen of players who change nothing")
	store.save()
	store.touch(_id(1), NOW + 60)
	check(not store.dirty and store.get_last_seen(_id(1)) == NOW + 60,
			"seen a minute later: kept in memory, no write for that alone")
	store.touch(_id(1), NOW + 7 + SaveStore.LAST_SEEN_WRITE_SECONDS)
	check(store.dirty, "an hour after what is on disk: written")


## A record for player [param n], as the service makes one: claim, then a save.
func _add(store: SaveStore, n: int, now: int) -> Error:
	store.claim(_id(n), _secret(n), "P%d" % n, now)
	return store.set_player_state(_id(n), {"n": n}, now)


func _test_round_trip() -> void:
	print("Round trip")
	var store := _fresh_store("round")
	store.claim(_id(1), _secret(1), "Ann", NOW)
	store.set_player_state(_id(1), {"hp": 7, "inv": ["bottle", null], "pos": {"x": 1.5}}, NOW + 3)
	store.set_world_state({"time": 12.5})
	check(store.save() == OK and not store.dirty, "saves and becomes clean")
	var text := FileAccess.get_file_as_string(store.path)
	check(not text.contains(_secret(1)), "the secret itself is not in the file")
	check(text.contains(PlayerIdentity.hash_secret(_secret(1))), "its hash is")
	check(text.contains("\n\t"), "the file is indented for humans")

	var loaded := SaveStore.new(DIR + "/round")
	check(loaded.load_from_disk() == OK and loaded.player_count() == 1, "a fresh instance loads it")
	check(not loaded.dirty and not loaded.loaded_from_backup, "loading leaves the store clean")
	check(loaded.get_player_state(_id(1)).get("inv") == ["bottle", null]
			and loaded.get_player_state(_id(1)).get("pos") == {"x": 1.5}, "state survives")
	check(int(loaded.get_player_state(_id(1))["hp"]) == 7, "numbers in state come back (as floats; callers cast)")
	check(loaded.get_world_state() == {"time": 12.5}, "world state survives")
	check(typeof(loaded.get_last_seen(_id(1))) == TYPE_INT and loaded.get_last_seen(_id(1)) == NOW + 3,
			"last_seen comes back as an int")
	check(loaded.claim(_id(1), _secret(1), "Ann", NOW + 9) == SaveStore.Claim.RETURNING,
			"the owner is recognised after a reload")
	check(loaded.claim(_id(1), _secret(2), "Eve", NOW + 9) == SaveStore.Claim.WRONG_SECRET,
			"and a wrong secret still fails")


func _test_backup_and_clean_save() -> void:
	print("Save files")
	var store := _fresh_store("backup")
	var backup := store.get_backup_path()
	check(store.save() == OK and not FileAccess.file_exists(store.path), "a clean store writes nothing")
	_add(store, 1, NOW)
	store.save()
	check(FileAccess.file_exists(store.path) and not FileAccess.file_exists(backup),
			"the first save has no backup yet")
	var first_text := FileAccess.get_file_as_string(store.path)
	var before := FileAccess.get_modified_time(store.path)
	check(store.save() == OK and FileAccess.get_modified_time(store.path) == before, "saving again while clean is a no-op")
	_add(store, 2, NOW + 1)
	store.save()
	check(FileAccess.file_exists(backup) and FileAccess.get_file_as_string(backup) == first_text,
			"the second save keeps the previous file as .bak")
	check(not FileAccess.file_exists(store.path + ".tmp"), "no temp file is left behind")
	_add(store, 3, NOW + 2)
	check(store.save() == OK and FileAccess.get_file_as_string(backup).contains(_id(2)),
			"a third save replaces the older .bak")

	print("The backup is used, and never replaced by a file this run didn't trust")
	var good_backup := FileAccess.get_file_as_string(backup)
	DirAccess.remove_absolute(store.path)  # a kill between the two renames of a save
	var after_kill := SaveStore.new(DIR + "/backup")
	check(after_kill.load_from_disk() == OK and after_kill.loaded_from_backup and after_kill.has_player(_id(2))
			and after_kill.player_count() == 2, "save.json missing: the .bak is loaded")
	_add(after_kill, 4, NOW + 3)
	check(after_kill.save() == OK and FileAccess.get_file_as_string(backup) == good_backup
			and FileAccess.get_file_as_string(after_kill.path).contains(_id(4)),
			"the first save after that writes save.json and leaves the .bak alone")
	var written := FileAccess.get_file_as_string(after_kill.path)
	_add(after_kill, 5, NOW + 4)
	check(after_kill.save() == OK and FileAccess.get_file_as_string(backup) == written,
			"the next one makes the .bak the file it wrote itself")

	var stranger := SaveStore.new(DIR + "/backup_stranger")
	_add(stranger, 1, NOW)
	stranger.save()
	_add(stranger, 2, NOW + 1)
	stranger.save()
	var stranger_bak := FileAccess.get_file_as_string(stranger.get_backup_path())
	DirAccess.remove_absolute(stranger.path)
	stranger = SaveStore.new(DIR + "/backup_stranger")
	stranger.load_from_disk()
	_write(stranger.path, '{"version": 1, "players": {}, "world": {"other": "host"}}')  # e.g. a second host
	_add(stranger, 3, NOW + 2)
	check(stranger.save() == OK and FileAccess.get_file_as_string(stranger.get_backup_path()) == stranger_bak
			and Array(DirAccess.get_files_at(DIR + "/backup_stranger")).any(
			func(f: String) -> bool: return f.begins_with("save.unknown-")),
			"a save.json this run never read doesn't become the .bak; it is kept aside")

	_write(after_kill.path, "{ half a file")
	var torn := SaveStore.new(DIR + "/backup")
	check(torn.load_from_disk() == OK and torn.loaded_from_backup and torn.has_player(_id(4))
			and not torn.has_player(_id(5)), "save.json unreadable: set aside, the .bak is loaded")
	check(_corrupt_files(DIR + "/backup").size() == 1, "(the unreadable file is kept)")

	print("A failed write keeps the old file")
	var dir := DIR + "/write_fails"
	var failing := _fresh_store("write_fails")
	_add(failing, 1, NOW)
	failing.save()
	var kept := FileAccess.get_file_as_string(failing.path)
	DirAccess.make_dir_recursive_absolute(dir + "/save.json.tmp")  # the temp file can't be opened
	_add(failing, 2, NOW + 1)
	check(failing.save() != OK and failing.dirty, "save reports the error and stays dirty")
	check(FileAccess.get_file_as_string(failing.path) == kept and not FileAccess.file_exists(failing.get_backup_path()),
			"save.json and the backup are as they were")


func _corrupt_files(dir: String) -> Array[String]:
	var found: Array[String] = []
	for file in DirAccess.get_files_at(dir):
		if file.begins_with("save.corrupt-"):
			found.append(file)
	return found


func _write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _test_corrupt_file() -> void:
	print("Corrupt save")
	for case: Array in [["garbage", "{not json"], ["wrong_shape", "[1, 2]"],
			["players_not_a_dict", '{"version": 1, "players": [5]}'], ["empty", ""]]:
		var dir: String = DIR + "/corrupt_" + case[0]
		DirAccess.make_dir_recursive_absolute(dir)
		_write(dir + "/save.json", case[1])
		var store := SaveStore.new(dir)
		check(store.load_from_disk() == ERR_PARSE_ERROR, "%s: reported as ERR_PARSE_ERROR" % case[0])
		var moved := _corrupt_files(dir)
		check(moved.size() == 1 and not FileAccess.file_exists(dir + "/save.json")
				and FileAccess.get_file_as_string(dir + "/" + moved[0]) == case[1],
				"%s: moved aside intact" % case[0])
		check(store.player_count() == 0 and not store.read_only, "%s: the store starts empty and writable" % case[0])
		_add(store, 1, NOW)
		check(store.save() == OK and FileAccess.file_exists(dir + "/save.json"), "%s: and can save a new file" % case[0])

	print("One bad player record")
	var dir := DIR + "/bad_record"
	DirAccess.make_dir_recursive_absolute(dir)
	var good := {"secret_hash": "h", "name": "Ann", "created": NOW, "last_seen": NOW, "state": {"n": 1}}
	var text := JSON.stringify({"version": 1, "players": {_id(1): good, "x": 5,
			_id(2): {"name": "no hash"}, _id(3): good.merged({"state": [1]}, true)}, "world": {"w": "x"}})
	_write(dir + "/save.json", text)
	var store := SaveStore.new(dir)
	check(store.load_from_disk() == OK and store.player_count() == 1 and store.has_player(_id(1))
			and store.skipped_records == 3 and store.get_world_state() == {"w": "x"},
			"the readable records and the world load; the 3 bad ones are skipped")
	var copies := Array(DirAccess.get_files_at(dir)).filter(func(f: String) -> bool: return f.begins_with("save.skipped-"))
	check(copies.size() == 1 and FileAccess.get_file_as_string(dir + "/" + copies[0]) == text
			and _corrupt_files(dir).is_empty(), "a copy of the file as it was is kept; nothing set aside")
	_add(store, 4, NOW)
	store.save()
	check(FileAccess.get_file_as_string(dir + "/" + copies[0]) == text, "and survives the next save")


func _test_newer_version() -> void:
	print("Newer save")
	var dir := DIR + "/newer"
	DirAccess.make_dir_recursive_absolute(dir)
	var text := '{"version": 99, "players": {}, "future": [1, 2, 3]}'
	_write(dir + "/save.json", text)
	var before := FileAccess.get_file_as_bytes(dir + "/save.json")
	var store := SaveStore.new(dir)
	check(store.load_from_disk() == ERR_UNAVAILABLE and store.read_only, "reported as ERR_UNAVAILABLE and read-only")
	check(store.player_count() == 0, "the store is empty")
	_add(store, 1, NOW)
	check(store.save() == ERR_UNAVAILABLE, "save refuses")
	check(FileAccess.get_file_as_bytes(dir + "/save.json") == before, "the file is byte-for-byte untouched")
	check(not FileAccess.file_exists(dir + "/save.json.bak") and not FileAccess.file_exists(dir + "/save.json.tmp")
			and _corrupt_files(dir).is_empty(), "and nothing else was written")


func _test_eviction() -> void:
	print("Player limit")
	check(SaveStore.new(DIR + "/limit_default").max_players == SaveStore.MAX_PLAYERS, "the limit defaults to MAX_PLAYERS")
	var store := _fresh_store("limit")
	store.max_players = 3
	_add(store, 1, NOW + 10)
	_add(store, 2, NOW + 5)
	_add(store, 3, NOW + 20)
	_add(store, 4, NOW + 30)
	check(store.player_count() == 3 and not store.has_player(_id(2)), "a new player at the limit drops the oldest last_seen")
	check(store.has_player(_id(1)) and store.has_player(_id(3)) and store.has_player(_id(4)), "the others stay")
	store.claim(_id(1), _secret(1), "P1", NOW + 40)
	_add(store, 5, NOW + 50)
	check(not store.has_player(_id(3)) and store.has_player(_id(1)), "a returning player counts as recent")
	store.claim(_id(5), _secret(5), "P5", NOW + 60)
	check(store.player_count() == 3, "returning players never evict anyone")

	print("Players in the game are never evicted")
	store.protect(_id(4))  # the oldest now, but playing
	check(_add(store, 6, NOW + 70) == OK and store.has_player(_id(4)) and not store.has_player(_id(1)),
			"the oldest player not in the game goes instead")
	store.protect(_id(5))
	store.protect(_id(6))
	check(_add(store, 7, NOW + 80) == ERR_OUT_OF_MEMORY and not store.has_player(_id(7)) and store.player_count() == 3,
			"everyone in the game: the new record is refused, nobody evicted")
	check(store.is_pending(_id(7)), "(it stays pending, for a later try)")
	store.release(_id(5))
	check(store.set_player_state(_id(7), {}, NOW + 90) == OK and not store.has_player(_id(5)),
			"once someone leaves, it can be saved")

	print("New records are a budget")
	var budget := _fresh_store("budget")
	var made := 0
	for n in 20:
		if _add(budget, 100 + n, NOW) == OK:
			made += 1
	check(made == int(SaveStore.NEW_RECORDS_BURST) and budget.player_count() == made,
			"20 new identities at once: only the burst (%d) get records" % made)
	check(_add(budget, 200, NOW + 60) == ERR_BUSY, "a minute later still none (%s per hour)" % SaveStore.NEW_RECORDS_PER_HOUR)
	check(budget.set_player_state(_id(200), {}, NOW + 3600 / int(SaveStore.NEW_RECORDS_PER_HOUR) + 1) == OK,
			"after the refill time one more (the refused one, still pending)")
	_add(budget, 100, NOW + 10)
	check(budget.has_player(_id(100)), "known players are never limited")


## Removes the scratch directory and everything in it.
func _clean() -> void:
	_remove_tree(ProjectSettings.globalize_path(DIR))


func _remove_tree(dir: String) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for sub in DirAccess.get_directories_at(dir):
		_remove_tree(dir.path_join(sub))
	for file in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(file))
	DirAccess.remove_absolute(dir)
