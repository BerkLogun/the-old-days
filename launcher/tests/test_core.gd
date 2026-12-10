## Tests for the launcher's core: Semver, UpdateManifest, UpdatePolicy and
## Downloader (against real tests/range_server.py processes on 127.0.0.1).
## Run headless from the repository root (or use tests/run_core_test.sh):
##   godot --headless --path launcher res://tests/test_core.tscn
##   godot --headless --path launcher res://tests/test_core.tscn -- --only=manifest
## Sections: semver, manifest, policy, downloader.
## Exits with code 0 when every check passes, 1 otherwise.
##
## Everything is signed with a key made for this run. The real release key's
## private half is never touched; its public half is only checked to load.
extends Node

## A script error inside an awaited section stops it without returning, which
## would hang a headless run; give up after this long.
const TIMEOUT_SEC := 120.0
const MAC := "macos-arm64"
const WINDOWS := "windows-x86_64"
const MANIFEST_URL := "https://updates.example/stable/manifest.json"
const SHA_A := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
## Size of the served test package: several read chunks, small enough to be quick.
const PACKAGE_BYTES := 300_000
## Where the fault-injecting servers cut a reply.
const CUT_BYTES := 200_000

var failures := 0
var checks := 0
var _crypto := Crypto.new()
var _key: CryptoKey
var _other_key: CryptoKey
var _public_pem: String
var _work_dir: String
var _server_pids: Array[int] = []
var _downloader: Downloader


## Counts script errors (a failed call stops a section part-way without
## failing a check). Engine errors are not counted: bad input provokes some.
class ScriptErrorCounter extends Logger:
	var count := 0

	func _log_error(_function: String, _file: String, _line: int, _code: String, _rationale: String,
			_editor_notify: bool, error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == ERROR_TYPE_SCRIPT:
			count += 1


func _ready() -> void:
	var errors := ScriptErrorCounter.new()
	OS.add_logger(errors)
	get_tree().create_timer(TIMEOUT_SEC).timeout.connect(func() -> void:
		print("\nFAIL (timed out after %d s: a section stopped, probably a script error)" % TIMEOUT_SEC)
		_clean_up()
		get_tree().quit(1))
	var only := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--only="):
			only = arg.trim_prefix("--only=")

	_work_dir = OS.get_temp_dir().path_join("olddays_core_test_%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(_work_dir)
	_key = _crypto.generate_rsa(2048)
	_other_key = _crypto.generate_rsa(2048)
	_public_pem = _key.save_to_string(true)

	var sections := {"semver": _test_semver, "manifest": _test_manifest, "policy": _test_policy,
			"downloader": _test_downloader}
	var ran := 0
	for section: String in sections:
		if not only.is_empty() and section != only:
			continue
		print("\n== %s ==" % section)
		await (sections[section] as Callable).call()
		ran += 1
	if ran == 0:
		print("No section named \"%s\"." % only)
		failures += 1
	if errors.count > 0:
		print("  [FAIL] %d script error(s)" % errors.count)
		failures += errors.count
	_clean_up()
	print("\n%s (%d check(s), %d failure(s))" % ["PASS" if failures == 0 else "FAIL", checks, failures])
	get_tree().quit(0 if failures == 0 else 1)


func check(label: String, passed: bool, detail: Variant = "") -> void:
	checks += 1
	if not passed:
		failures += 1
	var suffix := "" if passed or str(detail).is_empty() else "  <- %s" % str(detail)
	print("  [%s] %s%s" % ["ok" if passed else "FAIL", label, suffix])


## Stops the servers and removes the temp directory. Safe to call twice.
func _clean_up() -> void:
	for pid in _server_pids:
		OS.kill(pid)
	_server_pids.clear()
	_remove_tree(_work_dir)


func _remove_tree(path: String) -> void:
	for dir in DirAccess.get_directories_at(path):
		_remove_tree(path.path_join(dir))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)


# ------------------------------------------------------------------ semver

func _test_semver() -> void:
	check("parses 0.6.0", Semver.parse("0.6.0") == PackedInt32Array([0, 6, 0]))
	check("parses 12.345.6789", Semver.parse("12.345.6789") == PackedInt32Array([12, 345, 6789]))
	check("parses nine digits", Semver.parse("999999999.0.1") == PackedInt32Array([999999999, 0, 1]))
	for bad: String in ["", "1", "1.2", "1.2.3.4", "1.2.", ".1.2", "1..2", "1.2.x", "v1.2.3", "1.2.3-beta",
			"1.2.3+proto.2", "+1.2.3", "-1.2.3", "1.-2.3", "1.+2.3", " 1.2.3", "1.2.3 ", "1.2.3\n", "1. 2.3",
			"1,2,3", "01.2.3", "1.02.3", "1.2.00", "1.2.3e2", "0x1.2.3", "1234567890.0.0",
			"99999999999999999999.1.1", "١.٢.٣"]:
		check("rejects %s" % var_to_str(bad), Semver.parse(bad).is_empty() and not Semver.is_valid(bad))
	check("is_valid 1.0.0", Semver.is_valid("1.0.0"))
	check("0.6.0 == 0.6.0", Semver.compare("0.6.0", "0.6.0") == 0)
	check("0.5.9 < 0.6.0", Semver.compare("0.5.9", "0.6.0") == -1)
	check("0.10.0 > 0.9.0 (numbers, not text)", Semver.compare("0.10.0", "0.9.0") == 1)
	check("1.0.0 > 0.99.99", Semver.compare("1.0.0", "0.99.99") == 1)
	check("0.6.1 > 0.6.0", Semver.compare("0.6.1", "0.6.0") == 1)
	check("2.0.0 < 10.0.0", Semver.compare("2.0.0", "10.0.0") == -1)
	check("invalid sorts below valid", Semver.compare("junk", "0.0.0") == -1 and Semver.compare("0.0.0", "") == 1)
	check("invalid equals invalid", Semver.compare("junk", "") == 0)


# ---------------------------------------------------------------- manifest

func _sign(data: PackedByteArray, key: CryptoKey = _key) -> PackedByteArray:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(data)
	return _crypto.sign(HashingContext.HASH_SHA256, hashing.finish(), key)


## A package entry, signed the way the release tooling signs it.
func _entry(platform_key: String, version: String, url: String, size: Variant, sha256: String,
		key: CryptoKey = _key) -> Dictionary:
	var platform := platform_key.get_slice("-", 0)
	var arch := platform_key.get_slice("-", 1)
	var canonical := UpdateManifest.package_canonical_text("the-old-days", "stable", platform, arch,
			version, url, int(size), sha256)
	return {"platform": platform, "arch": arch, "url": url, "size": size, "sha256": sha256,
			"signature": Marshalls.raw_to_base64(_sign(canonical.to_utf8_buffer(), key))}


## The contract's example manifest, both platforms, properly signed entries.
func _manifest(version := "0.6.0") -> Dictionary:
	return {
		"schema_version": 1,
		"game_id": "the-old-days",
		"channel": "stable",
		"version": version,
		"release_date": "2026-12-10T00:00:00Z",
		"release_notes": "Plain text shown in the launcher.",
		"mandatory": false,
		"min_launcher_version": "1.0.0",
		"min_game_version": "0.5.0",
		"network_protocol_version": 2,
		"launcher_url": "https://example.invalid/launcher",
		"packages": {
			WINDOWS: _entry(WINDOWS, version, "packages/TheOldDays-%s-windows-x86_64.zip" % version, 123456789, SHA_A),
			MAC: _entry(MAC, version, "packages/TheOldDays-%s-macos-arm64.zip" % version, 123456789, SHA_A),
		},
	}


## Signs the manifest as a whole and loads it as the given platform would.
func _load(manifest: Variant, platform_key := MAC, manifest_url := MANIFEST_URL, allow_http := false) -> Dictionary:
	var bytes := JSON.stringify(manifest).to_utf8_buffer()
	return UpdateManifest.load_verified(bytes, _sign(bytes), _public_pem, platform_key, manifest_url, allow_http)


## A manifest whose macOS entry has the given url (entry correctly signed, so
## only the url rules can refuse it).
func _load_with_url(url: String, manifest_url := MANIFEST_URL, allow_http := false) -> Dictionary:
	var manifest := _manifest()
	manifest["packages"][MAC] = _entry(MAC, "0.6.0", url, 1000, SHA_A)
	return _load(manifest, MAC, manifest_url, allow_http)


func _check_code(label: String, result: Dictionary, code: String) -> void:
	var consistent: bool = (result["manifest"] == null) == (code != "") and (result["error"] == "") == (code == "")
	check("%s -> %s" % [label, code if code != "" else "ok"], result["code"] == code and consistent,
			"got \"%s\" (%s)" % [result["code"], result["error"]])


func _test_manifest() -> void:
	check("canonical text is the contract's nine lines", UpdateManifest.package_canonical_text(
			"the-old-days", "stable", "macos", "arm64", "0.6.0", "packages/a.zip", 2147483648, SHA_A)
			== "olddays-package-v1\nthe-old-days\nstable\nmacos\narm64\n0.6.0\npackages/a.zip\n2147483648\n%s\n" % SHA_A)
	check("the real release key (release_key.gd) loads as a public key",
			UpdateManifest.load_public_key(preload("res://core/release_key.gd").PEM) != null)

	var good := _manifest()
	var bytes := JSON.stringify(good).to_utf8_buffer()
	var signature := _sign(bytes)
	var result := UpdateManifest.load_verified(bytes, signature, _public_pem, MAC, MANIFEST_URL, false)
	_check_code("valid manifest (macOS)", result, "")
	var manifest: UpdateManifest = result["manifest"]
	if manifest != null:
		check("release fields", manifest.version == "0.6.0" and manifest.release_date == "2026-12-10T00:00:00Z"
				and manifest.release_notes == "Plain text shown in the launcher." and manifest.mandatory == false
				and manifest.min_launcher_version == "1.0.0" and manifest.min_game_version == "0.5.0"
				and manifest.network_protocol_version == 2 and manifest.launcher_url == "https://example.invalid/launcher")
		check("package url resolved against the manifest's directory",
				manifest.package_url == "https://updates.example/stable/packages/TheOldDays-0.6.0-macos-arm64.zip",
				manifest.package_url)
		check("package file, size, sha256", manifest.package_file == "TheOldDays-0.6.0-macos-arm64.zip"
				and manifest.package_size == 123456789 and manifest.package_sha256 == SHA_A)
	result = _load(good, WINDOWS)
	_check_code("valid manifest (Windows)", result, "")
	check("Windows gets the Windows package", result["manifest"] != null
			and result["manifest"].package_file == "TheOldDays-0.6.0-windows-x86_64.zip")

	# Step 1: the signature over the raw bytes.
	var tampered := bytes.duplicate()
	tampered[tampered.size() / 2] ^= 0x01
	_check_code("one manifest byte changed", UpdateManifest.load_verified(tampered, signature, _public_pem, MAC, MANIFEST_URL, false), "bad_signature")
	var extended := bytes.duplicate()
	extended.append(0x20)
	_check_code("a space appended to the manifest", UpdateManifest.load_verified(extended, signature, _public_pem, MAC, MANIFEST_URL, false), "bad_signature")
	var bad_signature := signature.duplicate()
	bad_signature[10] ^= 0x80
	_check_code("one signature byte changed", UpdateManifest.load_verified(bytes, bad_signature, _public_pem, MAC, MANIFEST_URL, false), "bad_signature")
	_check_code("signed by another key", UpdateManifest.load_verified(bytes, _sign(bytes, _other_key), _public_pem, MAC, MANIFEST_URL, false), "bad_signature")
	_check_code("empty signature", UpdateManifest.load_verified(bytes, PackedByteArray(), _public_pem, MAC, MANIFEST_URL, false), "bad_signature")
	_check_code("short signature", UpdateManifest.load_verified(bytes, signature.slice(0, 64), _public_pem, MAC, MANIFEST_URL, false), "bad_signature")
	_check_code("no public key", UpdateManifest.load_verified(bytes, signature, "", MAC, MANIFEST_URL, false), "bad_signature")
	_check_code("public key that is not a key", UpdateManifest.load_verified(bytes, signature, "-----BEGIN PUBLIC KEY-----\nAAAA\n-----END PUBLIC KEY-----\n", MAC, MANIFEST_URL, false), "bad_signature")
	_check_code("our signature against the real release key", UpdateManifest.load_verified(bytes, signature, preload("res://core/release_key.gd").PEM, MAC, MANIFEST_URL, false), "bad_signature")
	var unsigned_junk := "not json".to_utf8_buffer()
	_check_code("junk with a junk signature", UpdateManifest.load_verified(unsigned_junk, unsigned_junk, _public_pem, MAC, MANIFEST_URL, false), "bad_signature")

	# Step 2: correctly signed, but not something to act on.
	var junk := "not json at all {".to_utf8_buffer()
	_check_code("signed text that is not JSON", UpdateManifest.load_verified(junk, _sign(junk), _public_pem, MAC, MANIFEST_URL, false), "bad_format")
	_check_code("signed JSON array", _load([1, 2, 3]), "bad_format")
	_check_code("empty manifest", UpdateManifest.load_verified(PackedByteArray(), signature, _public_pem, MAC, MANIFEST_URL, false), "bad_format")
	var huge := good.duplicate(true)
	huge["release_notes"] = "x".repeat(LauncherConfig.MAX_MANIFEST_BYTES)
	_check_code("signed manifest over 1 MiB", _load(huge), "bad_format")

	var changed := good.duplicate(true)
	changed["game_id"] = "another-game"
	_check_code("wrong game id", _load(changed), "wrong_game")
	changed = good.duplicate(true)
	changed.erase("game_id")
	_check_code("no game id", _load(changed), "wrong_game")
	changed = good.duplicate(true)
	changed["channel"] = "beta"
	_check_code("wrong channel", _load(changed), "wrong_channel")
	for schema: Variant in [2, 0, 1.5, "1", null]:
		changed = good.duplicate(true)
		changed["schema_version"] = schema
		_check_code("schema_version %s" % var_to_str(schema), _load(changed), "unsupported_schema")
	changed = good.duplicate(true)
	changed["an_unknown_field"] = {"future": true}
	changed["packages"][MAC]["also_unknown"] = 1
	_check_code("unknown fields are ignored", _load(changed), "")

	for case: Array in [["version", "0.6"], ["version", 0.6], ["version", "0.6.0-beta"], ["min_launcher_version", "x"],
			["min_launcher_version", null], ["min_game_version", "1.0"], ["min_game_version", 1],
			["mandatory", "false"], ["mandatory", 0], ["release_notes", 5], ["release_date", null],
			["network_protocol_version", "2"], ["network_protocol_version", 2.5], ["network_protocol_version", -1],
			["packages", "none"], ["packages", [good["packages"][MAC]]]]:
		changed = good.duplicate(true)
		changed[case[0]] = case[1]
		_check_code("%s = %s" % [case[0], var_to_str(case[1])], _load(changed), "bad_format")
	for field: String in ["version", "release_date", "release_notes", "mandatory", "min_launcher_version",
			"min_game_version", "network_protocol_version", "packages"]:
		changed = good.duplicate(true)
		changed.erase(field)
		_check_code("no %s" % field, _load(changed), "bad_format")

	changed = good.duplicate(true)
	changed.erase("launcher_url")
	result = _load(changed)
	check("launcher_url absent -> \"\"", result["manifest"] != null and result["manifest"].launcher_url == "")
	for link: Variant in ["http://example.invalid/launcher", "file:///Applications/Calculator.app", "https://", 7,
			"https://example.invalid/a b", "javascript:alert(1)"]:
		changed = good.duplicate(true)
		changed["launcher_url"] = link
		result = _load(changed)
		check("launcher_url %s -> \"\"" % var_to_str(link), result["manifest"] != null and result["manifest"].launcher_url == "")

	# The platform's package.
	changed = good.duplicate(true)
	changed["packages"].erase(MAC)
	_check_code("Windows-only manifest, read on macOS", _load(changed), "no_platform_package")
	_check_code("Windows-only manifest, read on Windows", _load(changed, WINDOWS), "")
	_check_code("unsupported platform (empty key)", _load(good, ""), "no_platform_package")
	_check_code("unknown platform key", _load(good, "linux-x86_64"), "no_platform_package")
	changed = good.duplicate(true)
	changed["packages"][MAC] = "packages/TheOldDays-0.6.0-macos-arm64.zip"
	_check_code("package entry is not an object", _load(changed), "bad_format")
	changed = good.duplicate(true)
	changed["packages"][MAC] = good["packages"][WINDOWS].duplicate()
	_check_code("Windows entry copied under the macOS key", _load(changed), "bad_format")
	changed["packages"][MAC]["platform"] = "macos"
	changed["packages"][MAC]["arch"] = "arm64"
	_check_code("... with platform and arch edited to match", _load(changed), "bad_package_signature")
	changed = good.duplicate(true)
	changed["packages"][MAC]["arch"] = "x86_64"
	_check_code("entry arch differs from the launcher's", _load(changed), "bad_format")
	changed = good.duplicate(true)
	changed["packages"][MAC].erase("platform")
	_check_code("entry without platform", _load(changed), "bad_format")

	# Step 3: the package entry's own signature.
	changed = good.duplicate(true)
	changed["packages"][MAC] = _entry(MAC, "0.6.0", "packages/TheOldDays-0.6.0-macos-arm64.zip", 123456789, SHA_A, _other_key)
	_check_code("package signed by another key", _load(changed), "bad_package_signature")
	changed = good.duplicate(true)
	changed["packages"][MAC]["size"] = 123456790
	_check_code("package size changed after signing", _load(changed), "bad_package_signature")
	changed = good.duplicate(true)
	changed["packages"][MAC]["sha256"] = SHA_A.reverse()
	_check_code("package sha256 changed after signing", _load(changed), "bad_package_signature")
	changed = good.duplicate(true)
	changed["packages"][MAC]["url"] = "packages/TheOldDays-0.5.0-macos-arm64.zip"
	_check_code("package url changed after signing", _load(changed), "bad_package_signature")
	changed = _manifest("0.6.0")
	changed["packages"][MAC] = _manifest("0.5.0")["packages"][MAC]
	_check_code("an older release's entry in a newer manifest", _load(changed), "bad_package_signature")
	for bad_text: String in ["", "AAAA", "not base64!!", "QUJD\n", "A".repeat(8192)]:
		changed = good.duplicate(true)
		changed["packages"][MAC]["signature"] = bad_text
		_check_code("package signature %s" % var_to_str(bad_text.left(16)), _load(changed), "bad_package_signature")
	changed = good.duplicate(true)
	changed["packages"][MAC]["signature"] = 12345
	_check_code("package signature is a number", _load(changed), "bad_format")

	# Sizes. Godot reads JSON numbers as floats; 2 GiB must come through exact.
	changed = good.duplicate(true)
	changed["packages"][MAC] = _entry(MAC, "0.6.0", "packages/a.zip", LauncherConfig.MAX_PACKAGE_BYTES, SHA_A)
	result = _load(changed)
	_check_code("package of exactly 2 GiB", result, "")
	check("2 GiB size is exact", result["manifest"] != null and result["manifest"].package_size == 2147483648)
	changed["packages"][MAC] = _entry(MAC, "0.6.0", "packages/a.zip", LauncherConfig.MAX_PACKAGE_BYTES + 1, SHA_A)
	_check_code("package of 2 GiB + 1 byte", _load(changed), "package_too_large")
	changed["packages"][MAC] = _entry(MAC, "0.6.0", "packages/a.zip", 1 << 40, SHA_A)
	_check_code("package of 1 TiB", _load(changed), "package_too_large")
	for size: Variant in [0, -5, 1000.5, "1000", null, true, 1e300, [1000]]:
		changed = good.duplicate(true)
		changed["packages"][MAC]["size"] = size
		_check_code("package size %s" % var_to_str(size), _load(changed), "bad_format")
	for sha: Variant in [SHA_A.to_upper(), SHA_A.left(63), SHA_A + "0", SHA_A.left(63) + "g", "", 5, null]:
		changed = good.duplicate(true)
		changed["packages"][MAC]["sha256"] = sha
		_check_code("package sha256 %s" % var_to_str(sha).left(20), _load(changed), "bad_format")

	# Addresses. Every entry below is correctly signed for its url.
	result = _load_with_url("https://cdn.example/files/TheOldDays-0.6.0-macos-arm64.zip")
	_check_code("absolute https url", result, "")
	check("absolute url kept, file name is its last segment", result["manifest"] != null
			and result["manifest"].package_url == "https://cdn.example/files/TheOldDays-0.6.0-macos-arm64.zip"
			and result["manifest"].package_file == "TheOldDays-0.6.0-macos-arm64.zip")
	_check_code("absolute http url, release build", _load_with_url("http://cdn.example/files/a.zip"), "bad_format")
	_check_code("absolute http url, allow_http", _load_with_url("http://127.0.0.1:8123/files/a.zip", MANIFEST_URL, true), "")
	_check_code("relative url, http manifest, release build", _load_with_url("packages/a.zip", "http://127.0.0.1:8123/stable/manifest.json"), "bad_format")
	result = _load_with_url("packages/a.zip", "http://127.0.0.1:8123/stable/manifest.json?nocache=1", true)
	check("relative url, http manifest, allow_http", result["manifest"] != null
			and result["manifest"].package_url == "http://127.0.0.1:8123/stable/packages/a.zip", result["error"])
	for url: Variant in ["file:///etc/passwd", "//evil.example/a.zip", "/packages/a.zip", "ftp://cdn.example/a.zip",
			"HTTPS://cdn.example/a.zip", "../a.zip", "packages/../../a.zip", "packages/./a.zip", "packages//a.zip",
			"..", "packages/..", "packages/", "", "packages\\a.zip", "..\\a.zip", "C:\\a.zip", "C:/a.zip",
			"packages/a b.zip", "packages/a.zip?x=1", "packages/a.zip#frag", "packages/%2e%2e/a.zip",
			"packages/.hidden", "packages/a.zip.", "packages/" + "a".repeat(200) + ".zip", "packages/a\n.zip",
			"https://user@cdn.example/a.zip", "https://cdn.example", "https:///a.zip", "https://cdn.example/../a.zip",
			"https://cdn.example/a/../../b.zip", "https://cdn.example/a.zip?x=1", "https://cdn.example:port/a.zip",
			"https://cdn.example\\@evil.example/a.zip", 42, null]:
		if typeof(url) == TYPE_STRING:
			_check_code("package url %s" % var_to_str(url).left(40), _load_with_url(url), "bad_format")
		else:
			changed = good.duplicate(true)
			changed["packages"][MAC]["url"] = url
			_check_code("package url %s" % var_to_str(url), _load(changed), "bad_format")
	for file_name: String in ["a.zip", "TheOldDays-0.6.0-macos-arm64.zip", "A_b-1.2.zip"]:
		check("file name %s is safe" % file_name, UpdateManifest.is_safe_file_name(file_name))
	for file_name: String in ["", ".", "..", "../a.zip", "a/b.zip", "a\\b.zip", ".a.zip", "a.zip.", "a b.zip", "a:b.zip", "é.zip"]:
		check("file name %s is not safe" % var_to_str(file_name), not UpdateManifest.is_safe_file_name(file_name))

	_test_openssl_interop()


## The release tooling signs with `openssl dgst -sha256 -sign`; prove that the
## launcher accepts exactly that, for the manifest and for a package entry.
func _test_openssl_interop() -> void:
	var out: Array = []
	if OS.execute("openssl", ["version"], out, true) != 0:
		print("  [SKIP] openssl interop: openssl is not installed")
		return
	var dir := _work_dir.path_join("openssl")
	DirAccess.make_dir_recursive_absolute(dir)
	var key_path := dir.path_join("throwaway_key.pem")
	var pub_path := dir.path_join("throwaway_pub.pem")
	# 3072 bits, like the real key (tools/release/keygen.sh).
	var made := OS.execute("openssl", ["genrsa", "-out", key_path, "3072"], out, true) == 0 \
			and OS.execute("openssl", ["rsa", "-in", key_path, "-pubout", "-out", pub_path], out, true) == 0
	check("openssl makes a throwaway key", made, out)
	if not made:
		return
	var canonical := UpdateManifest.package_canonical_text("the-old-days", "stable", "macos", "arm64", "0.6.0",
			"packages/TheOldDays-0.6.0-macos-arm64.zip", 123456789, SHA_A)
	var canonical_path := dir.path_join("package.txt")
	FileAccess.open(canonical_path, FileAccess.WRITE).store_string(canonical)
	var signed_ok := OS.execute("openssl", ["dgst", "-sha256", "-sign", key_path, "-out", canonical_path + ".sig", canonical_path], out, true) == 0
	var manifest := _manifest()
	manifest["packages"].erase(WINDOWS)
	manifest["packages"][MAC]["signature"] = Marshalls.raw_to_base64(FileAccess.get_file_as_bytes(canonical_path + ".sig"))
	var manifest_path := dir.path_join("manifest.json")
	var bytes := JSON.stringify(manifest, "  ").to_utf8_buffer()
	FileAccess.open(manifest_path, FileAccess.WRITE).store_buffer(bytes)
	signed_ok = signed_ok and OS.execute("openssl", ["dgst", "-sha256", "-sign", key_path, "-out", manifest_path + ".sig", manifest_path], out, true) == 0
	check("openssl signs the manifest and the package text", signed_ok, out)
	var public_pem := FileAccess.get_file_as_string(pub_path)
	var signature := FileAccess.get_file_as_bytes(manifest_path + ".sig")
	check("openssl signature is 384 raw bytes (RSA-3072)", signature.size() == 384, signature.size())
	_check_code("openssl-signed manifest and package", UpdateManifest.load_verified(bytes, signature, public_pem, MAC, MANIFEST_URL, false), "")
	_check_code("openssl-signed manifest against another key", UpdateManifest.load_verified(bytes, signature, _public_pem, MAC, MANIFEST_URL, false), "bad_signature")
	bytes[bytes.size() - 2] ^= 0x01
	_check_code("openssl-signed manifest, one byte changed", UpdateManifest.load_verified(bytes, signature, public_pem, MAC, MANIFEST_URL, false), "bad_signature")


# ------------------------------------------------------------------ policy

## A manifest object for policy tests (decide never looks at the package).
func _release(version: String, mandatory := false, min_game := "0.0.0", min_launcher := "1.0.0") -> UpdateManifest:
	var manifest := UpdateManifest.new()
	manifest.version = version
	manifest.mandatory = mandatory
	manifest.min_game_version = min_game
	manifest.min_launcher_version = min_launcher
	return manifest


func _check_policy(label: String, decision: Dictionary, status: UpdatePolicy.Status, can_play: bool, can_update: bool) -> void:
	var passed: bool = decision["status"] == status and decision["can_play"] == can_play \
			and decision["can_update"] == can_update and not (decision["message"] as String).is_empty()
	check("%s -> %s, play %s, update %s" % [label, UpdatePolicy.Status.find_key(status), can_play, can_update],
			passed, decision)


func _test_policy() -> void:
	const S := UpdatePolicy.Status
	# nothing installed -> install required
	_check_policy("nothing installed", UpdatePolicy.decide("", "1.0.0", _release("0.6.0")), S.NOT_INSTALLED, false, true)
	_check_policy("corrupt installed version counts as none", UpdatePolicy.decide("garbage", "1.0.0", _release("0.6.0")), S.NOT_INSTALLED, false, true)
	# installed == manifest version
	_check_policy("installed is the latest", UpdatePolicy.decide("0.6.0", "1.0.0", _release("0.6.0")), S.UP_TO_DATE, true, false)
	_check_policy("installed is the latest, mandatory release", UpdatePolicy.decide("0.6.0", "1.0.0", _release("0.6.0", true, "0.6.0")), S.UP_TO_DATE, true, false)
	# installed < manifest version
	_check_policy("older, optional update", UpdatePolicy.decide("0.5.0", "1.0.0", _release("0.6.0", false, "0.5.0")), S.UPDATE_AVAILABLE, true, true)
	_check_policy("older, mandatory", UpdatePolicy.decide("0.5.0", "1.0.0", _release("0.6.0", true, "0.5.0")), S.UPDATE_REQUIRED, false, true)
	_check_policy("older, below min_game_version", UpdatePolicy.decide("0.5.0", "1.0.0", _release("0.7.0", false, "0.6.0")), S.UPDATE_REQUIRED, false, true)
	_check_policy("older, exactly min_game_version", UpdatePolicy.decide("0.6.0", "1.0.0", _release("0.7.0", false, "0.6.0")), S.UPDATE_AVAILABLE, true, true)
	_check_policy("older by a two-digit minor (0.9.0 vs 0.10.0)", UpdatePolicy.decide("0.9.0", "1.0.0", _release("0.10.0")), S.UPDATE_AVAILABLE, true, true)
	# installed > manifest version: never downgrade
	_check_policy("newer than the manifest", UpdatePolicy.decide("0.7.0", "1.0.0", _release("0.6.0")), S.AHEAD, true, false)
	_check_policy("newer than a mandatory (replayed) manifest", UpdatePolicy.decide("0.7.0", "1.0.0", _release("0.6.0", true, "0.6.0")), S.AHEAD, true, false)
	# launcher version < min_launcher_version
	_check_policy("launcher outdated, nothing installed", UpdatePolicy.decide("", "1.0.0", _release("0.6.0", false, "0.0.0", "1.1.0")), S.LAUNCHER_OUTDATED, false, false)
	_check_policy("launcher outdated, optional update", UpdatePolicy.decide("0.5.0", "1.0.0", _release("0.6.0", false, "0.5.0", "1.1.0")), S.LAUNCHER_OUTDATED, true, false)
	_check_policy("launcher outdated, mandatory update", UpdatePolicy.decide("0.5.0", "1.0.0", _release("0.6.0", true, "0.5.0", "1.1.0")), S.LAUNCHER_OUTDATED, false, false)
	_check_policy("launcher outdated, below min_game_version", UpdatePolicy.decide("0.5.0", "1.0.0", _release("0.7.0", false, "0.6.0", "1.1.0")), S.LAUNCHER_OUTDATED, false, false)
	_check_policy("launcher outdated, installed is the latest", UpdatePolicy.decide("0.6.0", "1.0.0", _release("0.6.0", true, "0.6.0", "1.1.0")), S.LAUNCHER_OUTDATED, true, false)
	_check_policy("launcher outdated, installed is newer", UpdatePolicy.decide("0.7.0", "1.0.0", _release("0.6.0", true, "0.6.0", "2.0.0")), S.LAUNCHER_OUTDATED, true, false)
	_check_policy("launcher exactly min_launcher_version", UpdatePolicy.decide("0.5.0", "1.1.0", _release("0.6.0", false, "0.5.0", "1.1.0")), S.UPDATE_AVAILABLE, true, true)
	_check_policy("launcher newer than min_launcher_version", UpdatePolicy.decide("0.5.0", "1.10.0", _release("0.6.0", false, "0.5.0", "1.9.0")), S.UPDATE_AVAILABLE, true, true)
	# fetch failed, no cache (a cached manifest is just a manifest: rows above)
	_check_policy("no manifest, something installed", UpdatePolicy.decide("0.5.0", "1.0.0", null), S.UP_TO_DATE, true, false)
	_check_policy("no manifest, nothing installed", UpdatePolicy.decide("", "1.0.0", null), S.NOT_INSTALLED, false, false)
	_check_policy("no manifest, corrupt installed version", UpdatePolicy.decide("0.5", "1.0.0", null), S.NOT_INSTALLED, false, false)
	check("messages name the versions", "0.6.0" in UpdatePolicy.decide("0.5.0", "1.0.0", _release("0.6.0"))["message"]
			and "0.5.0" in UpdatePolicy.decide("0.5.0", "1.0.0", _release("0.6.0"))["message"])


# -------------------------------------------------------------- downloader

## Starts range_server.py on a free port with the given flags; returns
## {"url": "http://127.0.0.1:<port>", "log": <path of its request log>}, or
## empty if it did not come up.
func _start_server(label: String, flags: PackedStringArray, scheme := "http") -> Dictionary:
	var log_path := _work_dir.path_join("server_%s.log" % label)
	var arguments := PackedStringArray([ProjectSettings.globalize_path("res://tests/range_server.py"),
			"--dir", _work_dir.path_join("www"), "--port", "0", "--log", log_path])
	arguments.append_array(flags)
	var pid := OS.create_process("python3", arguments)
	if pid <= 0:
		return {}
	_server_pids.append(pid)
	for attempt in 100:
		await get_tree().create_timer(0.05).timeout
		var ready := FileAccess.get_file_as_string(log_path) if FileAccess.file_exists(log_path) else ""
		if ready.begins_with("READY ") and ready.contains("\n"):
			return {"url": "%s://127.0.0.1:%s" % [scheme, ready.get_slice("\n", 0).get_slice(" ", 2)], "log": log_path}
	return {}


## The request lines a server has logged so far (without its READY line).
func _requests(server: Dictionary) -> PackedStringArray:
	var lines := FileAccess.get_file_as_string(server["log"]).strip_edges().split("\n")
	lines.remove_at(0)
	return lines


func _write(path: String, data: PackedByteArray) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(data)
	file.close()


func _size_of(path: String) -> int:
	return FileAccess.get_file_as_bytes(path).size() if FileAccess.file_exists(path) else -1


func _sha256_of(data: PackedByteArray) -> String:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(data)
	return hashing.finish().hex_encode()


func _check_result(label: String, result: Dictionary, code: String) -> void:
	check("%s -> %s" % [label, code if code != "" else "ok"],
			result["code"] == code and (result["error"] == "") == (code == ""),
			"got \"%s\" (%s)" % [result["code"], result["error"]])


func _test_downloader() -> void:
	var www := _work_dir.path_join("www")
	var downloads := _work_dir.path_join("downloads")
	var package := _crypto.generate_random_bytes(PACKAGE_BYTES)
	var package_sha := _sha256_of(package)
	_write(www.path_join("stable/packages/game.zip"), package)
	_write(www.path_join("stable/manifest.json"), "{\"hello\": \"manifest\"}".to_utf8_buffer())
	_write(www.path_join("short.zip"), package.slice(0, 50_000))

	var plain := await _start_server("plain", [])
	var cutting := await _start_server("cutting", ["--truncate-after", str(CUT_BYTES)])
	var no_range := await _start_server("no_range", ["--no-range"])
	var flaky := await _start_server("flaky", ["--fail-first", "1"])
	var no_length := await _start_server("no_length", ["--no-length"])
	var stalling := await _start_server("stalling", ["--stall-after", "1000"])
	var up := not (plain.is_empty() or cutting.is_empty() or no_range.is_empty() or flaky.is_empty()
			or no_length.is_empty() or stalling.is_empty())
	check("range_server.py instances are listening (python3)", up)
	if not up:
		return
	var package_path := "/stable/packages/game.zip"

	_downloader = Downloader.new()
	add_child(_downloader)
	var seen: Array[Vector2i] = []
	_downloader.progress.connect(func(received: int, total: int) -> void: seen.append(Vector2i(received, total)))

	# fetch
	var result: Dictionary = await _downloader.fetch(plain["url"] + "/stable/manifest.json", 1 << 20)
	_check_result("fetch a small file", result, "")
	check("fetched body is the file", result["body"].get_string_from_utf8() == "{\"hello\": \"manifest\"}")
	result = await _downloader.fetch(plain["url"] + "/stable/manifest.json", 21)
	_check_result("fetch a body of exactly max_bytes", result, "")
	result = await _downloader.fetch(plain["url"] + "/stable/manifest.json", 20)
	_check_result("fetch a body one byte over max_bytes", result, "too_large")
	check("nothing is returned from a refused body", result["body"].is_empty())
	result = await _downloader.fetch(plain["url"] + package_path, 1000)
	_check_result("fetch over max_bytes (declared length)", result, "too_large")
	result = await _downloader.fetch(no_length["url"] + package_path, 100_000)
	_check_result("fetch over max_bytes (no Content-Length: counted while reading)", result, "too_large")
	check("nothing is returned from an oversize stream", result["body"].is_empty())
	result = await _downloader.fetch(no_length["url"] + "/stable/manifest.json", 1 << 20)
	_check_result("fetch without Content-Length", result, "")
	check("... body is the file", result["body"].get_string_from_utf8() == "{\"hello\": \"manifest\"}")
	_check_result("fetch a missing file", await _downloader.fetch(plain["url"] + "/stable/nope.json", 1 << 20), "http_404")
	_check_result("fetch a redirect (not followed)", await _downloader.fetch(plain["url"] + "/redirect/stable/manifest.json", 1 << 20), "http_302")
	_check_result("fetch, server answers 503", await _downloader.fetch(flaky["url"] + "/stable/manifest.json", 1 << 20), "http_503")
	_check_result("fetch again, server recovered", await _downloader.fetch(flaky["url"] + "/stable/manifest.json", 1 << 20), "")
	_check_result("fetch, body cut short by the server", await _downloader.fetch(cutting["url"] + package_path, 1 << 20), "network")
	_check_result("fetch, nothing listening (connection refused)", await _downloader.fetch("http://127.0.0.1:1/manifest.json", 1 << 20), "network")
	_check_result("fetch, not an http(s) address", await _downloader.fetch("file:///etc/hosts", 1 << 20), "network")
	check("no progress signal from fetch", seen.is_empty())

	# full download
	var dest := downloads.path_join("full/game.zip")
	result = await _downloader.download(plain["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	_check_result("download", result, "")
	check("file has the final name, .part is gone", FileAccess.get_file_as_bytes(dest) == package and not FileAccess.file_exists(dest + ".part"))
	var ordered := not seen.is_empty() and seen[0] == Vector2i(0, PACKAGE_BYTES) and seen[-1] == Vector2i(PACKAGE_BYTES, PACKAGE_BYTES)
	for i in range(1, seen.size()):
		ordered = ordered and seen[i].x >= seen[i - 1].x and seen[i].y == PACKAGE_BYTES
	check("progress goes from 0 to the size in real byte counts (%d signals)" % seen.size(), ordered, seen)
	var before := _requests(plain).size()
	result = await _downloader.download(plain["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	_check_result("download again when the file is already there", result, "")
	check("... without asking the server", _requests(plain).size() == before)

	# errors that leave nothing behind
	dest = downloads.path_join("missing/game.zip")
	_check_result("download a missing file", await _downloader.download(plain["url"] + "/stable/packages/nope.zip", dest, PACKAGE_BYTES, package_sha), "http_404")
	check("no file, no .part", not FileAccess.file_exists(dest) and not FileAccess.file_exists(dest + ".part"))
	_check_result("download a redirect (not followed)", await _downloader.download(plain["url"] + "/redirect" + package_path, dest, PACKAGE_BYTES, package_sha), "http_302")
	_check_result("download, nothing listening", await _downloader.download("http://127.0.0.1:1/game.zip", dest, PACKAGE_BYTES, package_sha), "network")
	dest = downloads.path_join("corrupt/game.zip")
	_check_result("download a file that is not the signed one (same size)", await _downloader.download(plain["url"] + package_path, dest, PACKAGE_BYTES, SHA_A), "hash_mismatch")
	check("no file, .part removed", not FileAccess.file_exists(dest) and not FileAccess.file_exists(dest + ".part"))
	dest = downloads.path_join("oversize/game.zip")
	_check_result("download a file bigger than the signed size", await _downloader.download(plain["url"] + package_path, dest, PACKAGE_BYTES - 1, package_sha), "too_large")
	check("no file, no .part", not FileAccess.file_exists(dest) and not FileAccess.file_exists(dest + ".part"))
	seen.clear()
	_check_result("... when the server declares no length (counted while writing)", await _downloader.download(no_length["url"] + package_path, dest, 100_000, package_sha), "too_large")
	check("no file, .part removed", not FileAccess.file_exists(dest) and not FileAccess.file_exists(dest + ".part"))
	check("never reported more than the signed size", not seen.is_empty() and seen.all(func(step: Vector2i) -> bool: return step.x <= 100_000 and step.y == 100_000), seen)
	dest = downloads.path_join("undersize/game.zip")
	_check_result("download a file smaller than the signed size", await _downloader.download(plain["url"] + package_path, dest, PACKAGE_BYTES + 1, package_sha), "size_mismatch")
	check("no file, no .part", not FileAccess.file_exists(dest) and not FileAccess.file_exists(dest + ".part"))
	_check_result("download with a signed size of 0", await _downloader.download(plain["url"] + package_path, dest, 0, package_sha), "size_mismatch")

	# interrupted, then resumed
	dest = downloads.path_join("resume/game.zip")
	result = await _downloader.download(cutting["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	_check_result("download, connection dropped after %d bytes" % CUT_BYTES, result, "network")
	var kept := _size_of(dest + ".part")
	check(".part kept with what arrived (%d bytes), no final file" % kept, kept > 0 and kept <= CUT_BYTES and not FileAccess.file_exists(dest))
	check(".part is the start of the package", FileAccess.get_file_as_bytes(dest + ".part") == package.slice(0, kept))
	seen.clear()
	result = await _downloader.download(cutting["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	_check_result("second call completes the download", result, "")
	var lines := _requests(cutting)
	check("second request was a Range request from the .part's size, answered 206",
			lines.size() >= 2 and lines[-1] == "GET %s range=bytes=%d- status=206" % [package_path, kept], lines)
	check("resumed file is the package, .part is gone", FileAccess.get_file_as_bytes(dest) == package and not FileAccess.file_exists(dest + ".part"))
	check("resumed progress starts at the .part's size", not seen.is_empty() and seen[0] == Vector2i(kept, PACKAGE_BYTES) and seen[-1].x == PACKAGE_BYTES, seen)

	# what a .part can be
	dest = downloads.path_join("no_range/game.zip")
	_write(dest + ".part", package.slice(0, 100_000))
	result = await _downloader.download(no_range["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	_check_result("resume against a server without Range support (answers 200)", result, "")
	lines = _requests(no_range)
	check("... asked for a range, got the whole file, restarted from zero", lines.size() == 1 and lines[0].ends_with("range=bytes=100000- status=200")
			and FileAccess.get_file_as_bytes(dest) == package, lines)

	dest = downloads.path_join("complete_part/game.zip")
	_write(dest + ".part", package)
	before = _requests(plain).size()
	result = await _downloader.download(plain["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	_check_result(".part already complete", result, "")
	check("... verified and renamed without asking the server", _requests(plain).size() == before and FileAccess.get_file_as_bytes(dest) == package)

	dest = downloads.path_join("big_part/game.zip")
	_write(dest + ".part", _crypto.generate_random_bytes(PACKAGE_BYTES + 5000))
	result = await _downloader.download(plain["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	_check_result(".part larger than the signed size", result, "")
	check("... deleted, downloaded from zero (no Range)", _requests(plain)[-1].ends_with("range=- status=200") and FileAccess.get_file_as_bytes(dest) == package)

	dest = downloads.path_join("stale_part/game.zip")
	_write(dest + ".part", _crypto.generate_random_bytes(100_000))
	result = await _downloader.download(plain["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	_check_result(".part with stale content (resumes, fails the hash)", result, "")
	lines = _requests(plain)
	check("... then downloaded once from zero", lines[-2].ends_with("range=bytes=100000- status=206") and lines[-1].ends_with("range=- status=200")
			and FileAccess.get_file_as_bytes(dest) == package, lines.slice(-2))

	dest = downloads.path_join("stale_full_part/game.zip")
	_write(dest + ".part", _crypto.generate_random_bytes(PACKAGE_BYTES))
	result = await _downloader.download(plain["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	_check_result(".part of the right size with the wrong content", result, "")
	check("... deleted, downloaded from zero", _requests(plain)[-1].ends_with("range=- status=200") and FileAccess.get_file_as_bytes(dest) == package)

	dest = downloads.path_join("part_past_end/short.zip")
	_write(dest + ".part", package.slice(0, 100_000))
	result = await _downloader.download(plain["url"] + "/short.zip", dest, PACKAGE_BYTES, package_sha)
	_check_result(".part longer than the server's file (416, then a file of the wrong size)", result, "size_mismatch")
	lines = _requests(plain)
	check("... 416, restart from zero, nothing left behind", lines[-2].ends_with("range=bytes=100000- status=416") and lines[-1].ends_with("range=- status=200")
			and not FileAccess.file_exists(dest) and not FileAccess.file_exists(dest + ".part"), lines.slice(-2))

	dest = downloads.path_join("no_length/game.zip")
	result = await _downloader.download(no_length["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	_check_result("download without Content-Length", result, "")
	check("... file is the package", FileAccess.get_file_as_bytes(dest) == package)

	dest = downloads.path_join("flaky/game.zip")
	_check_result("download, server answers 503", await _downloader.download(flaky["url"] + package_path, dest, PACKAGE_BYTES, package_sha), "http_503")
	_check_result("download again, server recovered", await _downloader.download(flaky["url"] + package_path, dest, PACKAGE_BYTES, package_sha), "")

	# stall and cancel
	dest = downloads.path_join("stall/game.zip")
	_downloader.stall_timeout_sec = 1.0
	var started := Time.get_ticks_msec()
	result = await _downloader.download(stalling["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	var waited := (Time.get_ticks_msec() - started) / 1000.0
	_check_result("download, server goes silent after 1000 bytes (stall timeout 1 s, took %.1f s)" % waited, result, "network")
	check(".part kept with the 1000 bytes", _size_of(dest + ".part") == 1000 and waited < 5.0, _size_of(dest + ".part"))
	_downloader.stall_timeout_sec = 20.0

	dest = downloads.path_join("cancel/game.zip")
	_write(dest + ".part", package.slice(0, 1234))
	var cancel_once := func(_received: int, _total: int) -> void: _downloader.cancel()
	_downloader.progress.connect(cancel_once)
	result = await _downloader.download(plain["url"] + package_path, dest, PACKAGE_BYTES, package_sha)
	_downloader.progress.disconnect(cancel_once)
	_check_result("download cancelled when it starts", result, "cancelled")
	check(".part kept for the next resume", _size_of(dest + ".part") == 1234 and not FileAccess.file_exists(dest))
	_check_result("the next download is not affected by the old cancel", await _downloader.download(plain["url"] + package_path, dest, PACKAGE_BYTES, package_sha), "")

	var running: Array[Dictionary] = []
	var first := func() -> void: running.append(await _downloader.fetch(stalling["url"] + package_path, 1 << 20))
	first.call()
	_check_result("a second request while one is running is refused", await _downloader.download(plain["url"] + package_path, downloads.path_join("busy/game.zip"), PACKAGE_BYTES, package_sha), "io")
	_downloader.cancel()
	for frame in 10:
		await get_tree().process_frame
	check("cancel ends a running fetch", running.size() == 1 and running[0]["code"] == "cancelled", running)

	await _test_tls(package_path)
	_downloader.queue_free()


## The same server over TLS with a self-signed certificate: the downloader
## speaks https, and refuses a certificate the system does not trust.
func _test_tls(package_path: String) -> void:
	var cert_path := _work_dir.path_join("tls_cert.pem")
	var key_path := _work_dir.path_join("tls_key.pem")
	var tls_key := _crypto.generate_rsa(2048)
	_crypto.generate_self_signed_certificate(tls_key, "CN=127.0.0.1,O=The Old Days Test,C=US").save(cert_path)
	tls_key.save(key_path)
	var server := await _start_server("tls", ["--tls-cert", cert_path, "--tls-key", key_path], "https")
	check("https test server is listening", not server.is_empty())
	if server.is_empty():
		return
	_check_result("https with an untrusted (self-signed) certificate", await _downloader.fetch(server["url"] + "/stable/manifest.json", 1 << 20), "network")
	check("... and the request never reached the server", _requests(server).is_empty(), _requests(server))
	_check_result("https download with an untrusted certificate", await _downloader.download(server["url"] + package_path, _work_dir.path_join("downloads/tls/game.zip"), PACKAGE_BYTES, SHA_A), "network")
