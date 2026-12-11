class_name PlayerIdentity
extends RefCounted
## Who this client is across sessions: a public [member id] plus a private
## [member secret] that proves ownership of it. The server keys saved player
## state by id and stores only [method hash_secret] of the secret, so a leaked
## save file can't be used to impersonate anyone.
##
## Kept in its own file, not in user://settings.cfg, so resetting preferences
## never throws the identity away (and with it the player's saved state).

const PATH := "user://identity.cfg"
const SECTION := "identity"
const ID_BYTES := 16
const SECRET_BYTES := 32

## 32 lowercase hex characters. Public.
var id := ""
## 64 lowercase hex characters. Never shown, never logged, never sent in chat.
var secret := ""

static var _hex_pattern: RegEx


## Reads the identity at [param path]; makes and saves a new one when the file
## is missing or holds anything invalid. A valid file is never overwritten,
## and an invalid one is moved aside first (identity.corrupt-<unix>.cfg), so a
## hand-edit gone wrong can be repaired instead of losing the character. The
## new file is written to a temp file and renamed into place. If saving fails
## the new identity still works, for this run only.
static func load_or_create(path := PATH) -> PlayerIdentity:
	var identity := PlayerIdentity.new()
	if FileAccess.file_exists(path):
		var file := ConfigFile.new()
		if file.load(path) == OK:
			var stored_id := str(file.get_value(SECTION, "id", ""))
			var stored_secret := str(file.get_value(SECTION, "secret", ""))
			if is_valid_id(stored_id) and is_valid_secret(stored_secret):
				identity.id = stored_id
				identity.secret = stored_secret
				return identity
		var aside := _free_corrupt_name(path)
		var move_error := DirAccess.rename_absolute(path, aside)
		if move_error != OK:
			# Never overwrite what we could not keep: this run only.
			push_warning("The player identity %s is invalid and could not be moved aside (%s); a new one lasts for this run only."
					% [path, error_string(move_error)])
			return _generate(identity)
		push_warning("The player identity %s was invalid; kept as %s, a new one is made." % [path, aside])
	_generate(identity)
	var fresh := ConfigFile.new()
	fresh.set_value(SECTION, "id", identity.id)
	fresh.set_value(SECTION, "secret", identity.secret)
	var temp := path + ".tmp"
	var error := fresh.save(temp)
	if error == OK:
		error = DirAccess.rename_absolute(temp, path)
	if error != OK:
		DirAccess.remove_absolute(temp)
		push_warning("Could not save the player identity to %s (%s); it lasts for this run only."
				% [path, error_string(error)])
	return identity


## The server runs these on untrusted input: exact length, lowercase hex only.
static func is_valid_id(text: String) -> bool:
	return _is_lower_hex(text, ID_BYTES * 2)


static func is_valid_secret(text: String) -> bool:
	return _is_lower_hex(text, SECRET_BYTES * 2)


## What the server stores in place of the secret.
static func hash_secret(secret_text: String) -> String:
	return secret_text.sha256_text()


static func _generate(identity: PlayerIdentity) -> PlayerIdentity:
	var crypto := Crypto.new()
	identity.id = crypto.generate_random_bytes(ID_BYTES).hex_encode()
	identity.secret = crypto.generate_random_bytes(SECRET_BYTES).hex_encode()
	return identity


## identity.corrupt-<unix>.cfg beside [param path] (-2, -3, … if taken).
static func _free_corrupt_name(path: String) -> String:
	var stem := path.get_base_dir().path_join("%s.corrupt-%d" % [path.get_file().get_basename(),
			int(Time.get_unix_time_from_system())])
	var target := stem + ".cfg"
	var n := 1
	while FileAccess.file_exists(target):
		n += 1
		target = "%s-%d.cfg" % [stem, n]
	return target


static func _is_lower_hex(text: String, length: int) -> bool:
	# Length first (cheap). \z, not $: "$" would let a trailing newline through.
	if text.length() != length:
		return false
	if _hex_pattern == null:
		_hex_pattern = RegEx.create_from_string("\\A[0-9a-f]+\\z")
	return _hex_pattern.search(text) != null
