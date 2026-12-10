class_name UpdateManifest
extends RefCounted
## One verified release manifest, reduced to what this launcher needs: the
## release itself and the package for its own platform.
##
## The only way to get one is [method load_verified], which follows the order
## in docs/UPDATE_SYSTEM.md: the signature over the raw bytes is checked before
## a single byte is parsed, so the JSON parser and everything after it only
## ever see text the release key signed. The checks after that are not about
## trust in the signer; they keep a mistake in the release tooling, or a
## manifest replayed from another channel or platform, from reaching the
## installer.

const SCHEMA_VERSION := 1
## First line of the text a package signature covers.
const PACKAGE_SIGNATURE_HEADER := "olddays-package-v1"
## Longest package file name accepted (it becomes a file in downloads/).
const MAX_FILE_NAME_LENGTH := 128
## JSON numbers are doubles; integers above this are no longer exact.
const MAX_EXACT_INTEGER := 9007199254740992.0

var version: String
var release_date: String
var release_notes: String
var mandatory: bool
var min_launcher_version: String
var min_game_version: String
var network_protocol_version: int
## Where to get a newer launcher; "" if the manifest has none or it is not a
## plain https:// address (it is handed to the system browser).
var launcher_url: String
## Absolute: a relative url in the manifest is resolved against the manifest's
## own directory.
var package_url: String
## Last path segment of the url; safe as a local file name.
var package_file: String
var package_size: int
var package_sha256: String


## Verifies and reads a manifest. Returns {"manifest": UpdateManifest or null,
## "error": String (for the player, "" if ok), "code": String}. Codes: "" ok,
## "bad_signature", "bad_format", "wrong_game", "wrong_channel",
## "unsupported_schema", "no_platform_package", "bad_package_signature",
## "package_too_large".
##
## [param platform_key] is the launcher's own ("macos-arm64"); [param
## manifest_url] is where the bytes came from (for a cached copy: where they
## would come from). [param allow_http] lets debug builds use a local test
## server; release builds accept https:// only.
static func load_verified(bytes: PackedByteArray, signature: PackedByteArray, public_key_pem: String,
		platform_key: String, manifest_url: String, allow_http: bool) -> Dictionary:
	if bytes.is_empty() or bytes.size() > LauncherConfig.MAX_MANIFEST_BYTES:
		return _fail("bad_format", "The update service sent something that is not an update list.")
	var key := load_public_key(public_key_pem)
	if key == null or not verify_signature(bytes, signature, key):
		return _fail("bad_signature", "The update service could not be verified.")

	var json := JSON.new()
	if json.parse(bytes.get_string_from_utf8()) != OK or typeof(json.data) != TYPE_DICTIONARY:
		return _fail("bad_format", "The update list is damaged.")
	var data: Dictionary = json.data
	if _to_count(data.get("schema_version")) != SCHEMA_VERSION:
		return _fail("unsupported_schema", "This launcher is too old for this update service.")
	if not _is_text(data.get("game_id")) or data["game_id"] != LauncherConfig.GAME_ID:
		return _fail("wrong_game", "The update list is for a different game.")
	if not _is_text(data.get("channel")) or data["channel"] != LauncherConfig.CHANNEL:
		return _fail("wrong_channel", "The update list is for a different release channel.")

	var manifest := UpdateManifest.new()
	if not manifest._read_release(data):
		return _fail("bad_format", "The update list is damaged.")

	var packages: Variant = data.get("packages")
	if typeof(packages) != TYPE_DICTIONARY:
		return _fail("bad_format", "The update list is damaged.")
	var entry: Variant = packages.get(platform_key) if not platform_key.is_empty() else null
	if entry == null:
		return _fail("no_platform_package", "There is no build of the game for this computer.")
	if typeof(entry) != TYPE_DICTIONARY:
		return _fail("bad_format", "The update list is damaged.")
	# "macos-arm64" -> "macos", "arm64". The entry names both again so that
	# one platform's signed entry cannot be offered under another's key.
	var platform := platform_key.get_slice("-", 0)
	var arch := platform_key.trim_prefix(platform + "-")
	if not _is_text(entry.get("platform")) or not _is_text(entry.get("arch")) \
			or entry["platform"] != platform or entry["arch"] != arch:
		return _fail("bad_format", "The update list names the wrong platform for this computer.")

	var size := _to_count(entry.get("size"))
	if not _is_text(entry.get("url")) or size <= 0 or not _is_sha256(entry.get("sha256")) \
			or not _is_text(entry.get("signature")):
		return _fail("bad_format", "The update list is damaged.")
	var url: String = entry["url"]
	manifest.package_url = resolve_package_url(url, manifest_url, allow_http)
	manifest.package_file = manifest.package_url.get_file()
	if manifest.package_url.is_empty() or not is_safe_file_name(manifest.package_file):
		return _fail("bad_format", "The update list points to a download this launcher will not use.")
	manifest.package_size = size
	manifest.package_sha256 = entry["sha256"]

	var canonical := package_canonical_text(LauncherConfig.GAME_ID, LauncherConfig.CHANNEL, platform, arch,
			manifest.version, url, size, manifest.package_sha256)
	var package_signature := _base64_to_bytes(entry["signature"])
	if not verify_signature(canonical.to_utf8_buffer(), package_signature, key):
		return _fail("bad_package_signature", "The game download could not be verified.")
	if size > LauncherConfig.MAX_PACKAGE_BYTES:
		return _fail("package_too_large", "The game download is larger than this launcher accepts.")
	return {"manifest": manifest, "error": "", "code": ""}


## The text a package signature covers (docs/UPDATE_SYSTEM.md, "Signing").
## [param url] is the string exactly as written in the manifest, not the
## resolved address. Every line ends with a newline, the last one too.
static func package_canonical_text(game_id: String, channel: String, platform: String, arch: String,
		version: String, url: String, size: int, sha256: String) -> String:
	return "\n".join(PackedStringArray([PACKAGE_SIGNATURE_HEADER, game_id, channel, platform, arch,
			version, url, str(size), sha256])) + "\n"


## The key for [method verify_signature], or null if the PEM text is not a
## public key.
static func load_public_key(public_key_pem: String) -> CryptoKey:
	var key := CryptoKey.new()
	if public_key_pem.strip_edges().is_empty() or key.load_from_string(public_key_pem.strip_edges() + "\n", true) != OK:
		return null
	return key


## True when [param signature] is the release key's RSA PKCS#1 v1.5 SHA-256
## signature of [param data] (what `openssl dgst -sha256 -sign` writes).
static func verify_signature(data: PackedByteArray, signature: PackedByteArray, key: CryptoKey) -> bool:
	if key == null or signature.is_empty():
		return false
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(data)
	return Crypto.new().verify(HashingContext.HASH_SHA256, hashing.finish(), signature, key)


## The absolute address of a package, or "" if the manifest's url is not one
## this launcher will download from. A relative url is resolved against the
## manifest's directory; an absolute one must be https:// (http:// too when
## [param allow_http]). Deliberately narrow: no query, no "..", no "//host",
## no other scheme, and only letters, digits, ".", "_" and "-" in the path, so
## there is one way to read the address and its last segment is a plain file
## name.
static func resolve_package_url(url: String, manifest_url: String, allow_http: bool) -> String:
	var absolute := url
	if not url.contains("://"):
		if url.begins_with("/") or not _is_safe_path(url):
			return ""
		# The manifest's own path is ours (config), so it is not held to the
		# package path rules; a query string on it is not part of its directory.
		var base := manifest_url.get_slice("?", 0).get_slice("#", 0)
		absolute = base.substr(0, base.rfind("/") + 1) + url
	var scheme := "https://" if absolute.begins_with("https://") else "http://"
	if not absolute.begins_with(scheme) or (scheme == "http://" and not allow_http):
		return ""
	var rest := absolute.trim_prefix(scheme)
	var slash := rest.find("/")
	if slash <= 0:
		return ""
	if not _is_safe_authority(rest.substr(0, slash)):
		return ""
	if url.contains("://") and not _is_safe_path(rest.substr(slash + 1)):
		return ""
	return absolute


## True for a name that can be created inside downloads/ as it is: one path
## segment of letters, digits, ".", "_" and "-", not hidden, no trailing dot
## (Windows drops it), not absurdly long.
static func is_safe_file_name(file_name: String) -> bool:
	if file_name.is_empty() or file_name.length() > MAX_FILE_NAME_LENGTH:
		return false
	if file_name.begins_with(".") or file_name.ends_with("."):
		return false
	return _is_safe_path(file_name) and not file_name.contains("/")


## Fills in the release fields; false if one is missing or has the wrong type.
func _read_release(data: Dictionary) -> bool:
	for field: String in ["version", "min_launcher_version", "min_game_version"]:
		if not _is_text(data.get(field)) or not Semver.is_valid(data[field]):
			return false
	if not _is_text(data.get("release_date")) or not _is_text(data.get("release_notes")):
		return false
	if typeof(data.get("mandatory")) != TYPE_BOOL:
		return false
	var protocol := _to_count(data.get("network_protocol_version"))
	if protocol < 0 or protocol > 0x7fffffff:
		return false
	version = data["version"]
	min_launcher_version = data["min_launcher_version"]
	min_game_version = data["min_game_version"]
	release_date = data["release_date"]
	release_notes = data["release_notes"]
	mandatory = data["mandatory"]
	network_protocol_version = protocol
	# Optional, and only a link for the player: a bad one is dropped, it does
	# not make the release unusable.
	var link: Variant = data.get("launcher_url")
	if _is_text(link) and link.begins_with("https://") and link.length() > 8 and _is_printable_ascii(link):
		launcher_url = link
	return true


static func _fail(code: String, message: String) -> Dictionary:
	return {"manifest": null, "error": message, "code": code}


static func _is_text(value: Variant) -> bool:
	return typeof(value) == TYPE_STRING


## The value as a whole number, or -1 if it is not a non-negative integer.
## Godot reads every JSON number as a float, so 2 GiB arrives as 2147483648.0:
## exact, like every integer up to 2^53. Fractions, negatives, strings,
## booleans and anything past that range are refused rather than rounded.
static func _to_count(value: Variant) -> int:
	if typeof(value) == TYPE_INT:
		return value if value >= 0 else -1
	if typeof(value) != TYPE_FLOAT:
		return -1
	var number: float = value
	if is_nan(number) or number < 0.0 or number > MAX_EXACT_INTEGER or number != floorf(number):
		return -1
	return int(number)


static func _is_sha256(value: Variant) -> bool:
	if not _is_text(value) or value.length() != 64:
		return false
	for i in 64:
		var code: int = value.unicode_at(i)
		if not ((code >= 0x30 and code <= 0x39) or (code >= 0x61 and code <= 0x66)):
			return false
	return true


## Standard base64 only; anything else decodes to nothing (and Marshalls is
## not asked, because it logs an engine error for bad input).
static func _base64_to_bytes(text: String) -> PackedByteArray:
	if text.is_empty() or text.length() % 4 != 0 or text.length() > 4096:
		return PackedByteArray()
	for i in text.length():
		var code := text.unicode_at(i)
		var is_alnum := (code >= 0x30 and code <= 0x39) or (code >= 0x41 and code <= 0x5a) or (code >= 0x61 and code <= 0x7a)
		if not is_alnum and code != 0x2b and code != 0x2f and not (code == 0x3d and i >= text.length() - 2):
			return PackedByteArray()
	return Marshalls.base64_to_raw(text)


## One or more "/"-separated segments of letters, digits, ".", "_", "-";
## no empty segment and none that is "." or "..".
static func _is_safe_path(path: String) -> bool:
	if path.is_empty():
		return false
	for segment in path.split("/"):
		if segment.is_empty() or segment == "." or segment == "..":
			return false
		for i in segment.length():
			var code := segment.unicode_at(i)
			var is_alnum := (code >= 0x30 and code <= 0x39) or (code >= 0x41 and code <= 0x5a) or (code >= 0x61 and code <= 0x7a)
			if not is_alnum and code != 0x2e and code != 0x5f and code != 0x2d:
				return false
	return true


## host or host:port, nothing else (no user@, no brackets, no spaces).
static func _is_safe_authority(authority: String) -> bool:
	var host := authority.get_slice(":", 0)
	if authority.count(":") > 1 or (authority.contains(":") and not authority.get_slice(":", 1).is_valid_int()):
		return false
	return not host.contains("_") and _is_safe_path(host) and host != "." and not host.begins_with("-")


static func _is_printable_ascii(text: String) -> bool:
	for i in text.length():
		var code := text.unicode_at(i)
		if code <= 0x20 or code >= 0x7f or code == 0x22 or code == 0x27 or code == 0x5c or code == 0x60:
			return false
	return true
