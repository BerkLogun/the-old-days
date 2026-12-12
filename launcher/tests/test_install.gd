extends Node
## Tests for launcher/install: both adapters and the Installer's whole life
## cycle, against real files in a temporary directory.
##
##   launcher/tests/run_install_test.sh [path-to-godot]
##   godot --headless --path launcher res://tests/test_install.tscn
##
## Everything is built at test time, nothing binary is committed:
## - Windows packages: zips written here (a fake TheOldDays.exe starting with
##   "MZ"). The Windows adapter is pure Godot, so its extraction and
##   validation really run on this machine; starting the exe does not.
## - macOS packages: make_fixture_app.sh compiles a tiny arm64 program that
##   sleeps, wraps it in a signed TheOldDays.app and zips it with ditto, so
##   extraction, codesign validation, launching and "is the game running"
##   are tested for real. Without clang, or on another OS, those checks print
##   SKIP.
## - Hostile archives are written byte by byte (_raw_zip), so names that zip
##   tools refuse to produce can be tested.
##
## Every scenario gets its own install root with player data next to it
## (a fake user:// tree, and a directory whose name starts with the root's
## name); _finish_scenario checks that none of it changed.
## One line per check; exits 0 only if all pass.

## A script error stops _ready part-way and the process would idle forever.
const TIMEOUT_SEC := 600.0
const FIXTURE_SCRIPT := "res://tests/make_fixture_app.sh"
const CHILD_SCRIPT := "res://tests/install_child.gd"
const ALL_PHASES: Array[String] = ["downloading", "verified", "staged", "installed", "switched"]
## Files in the kill test's package: enough that extraction takes long
## enough to be caught in the middle.
const KILL_FILE_COUNT := 6000
const KILL_FILE_BYTES := 16384
## Unix modes for hand-made zip entries (GDScript has no octal literals):
## a symlink (0120755) and a regular file (0100644).
const SYMLINK_MODE := 0xA1ED
const FILE_MODE := 0x81A4


## One platform's way of making packages and breaking installs.
class Kit:
	var name := ""
	var make_adapter: Callable
	## func(version: String) -> String: path of a valid package zip.
	var zip_for: Callable
	## func(version_dir: String) -> void: damage an installed version.
	var corrupt: Callable
	## Can the installed game really be started on this machine?
	var launchable := false


class ScriptErrorCounter extends Logger:
	var count := 0

	func _log_error(_function: String, _file: String, _line: int, _code: String, _rationale: String,
			_editor_notify: bool, error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == ERROR_TYPE_SCRIPT:
			count += 1


var failures := 0
var checks := 0
var skips := 0
var _work := ""
var _scenario := 0
var _zips := {}
var _mac_ready := false
var _player_data := {}


func _ready() -> void:
	var errors := ScriptErrorCounter.new()
	OS.add_logger(errors)
	get_tree().create_timer(TIMEOUT_SEC).timeout.connect(func() -> void:
		print("\nFAIL (timed out after %d s: probably a script error)" % TIMEOUT_SEC)
		get_tree().quit(1))
	_work = OS.get_cache_dir().path_join("olddays_install_test_%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(_work.path_join("fixtures"))
	print("Work directory: %s" % _work)

	var windows := Kit.new()
	windows.name = "windows"
	windows.make_adapter = func() -> InstallAdapter: return WindowsAdapter.new()
	windows.zip_for = _windows_zip
	windows.corrupt = func(version_dir: String) -> void:
		_write(version_dir.path_join(LauncherConfig.WINDOWS_EXE_NAME), "not an exe".to_utf8_buffer())
	var linux := Kit.new()
	linux.name = "linux"
	linux.make_adapter = func() -> InstallAdapter: return LinuxAdapter.new()
	linux.zip_for = _linux_zip
	linux.corrupt = func(version_dir: String) -> void:
		_write(version_dir.path_join(LauncherConfig.LINUX_EXE_NAME), "MZ not an ELF".to_utf8_buffer())
	var macos := Kit.new()
	macos.name = "macos"
	macos.make_adapter = func() -> InstallAdapter: return MacosAdapter.new()
	macos.zip_for = func(version: String) -> String: return _mac_zip(version, "arm64", [])
	macos.corrupt = func(version_dir: String) -> void:
		# Changing a sealed resource invalidates the signature.
		_write(version_dir.path_join("TheOldDays.app/Contents/Resources/data.txt"), "tampered".to_utf8_buffer())
	macos.launchable = true
	_mac_ready = OS.get_name() == "macOS" and not _mac_zip("0.5.0", "arm64", []).is_empty()
	var kits: Array[Kit] = [windows, linux]
	if _mac_ready:
		kits.append(macos)

	var sections: Array[Callable] = [
		_test_helpers, _test_zip_checks, _test_windows_adapter, _test_linux_adapter, _test_macos_adapter,
		_test_prepare_and_disk_space, _test_state_files.bind(windows), _test_delete_safety,
	]
	for kit in kits:
		sections.append_array([_test_life_cycle.bind(kit), _test_bad_packages.bind(kit),
				_test_crash_recovery.bind(kit), _test_damaged_versions.bind(kit)])
	sections.append_array([_test_game_running.bind(macos), _test_kill_mid_extraction])
	if not _mac_ready:
		for title: String in ["life cycle", "bad packages", "crash recovery", "damaged versions"]:
			skip("macos %s: needs macOS with clang (Xcode command line tools)" % title)
	for part in sections:
		var before := errors.count
		part.call()
		if errors.count > before:
			print("  [FAIL] %d script error(s) in this section" % (errors.count - before))
			failures += errors.count - before
		await get_tree().process_frame

	OS.execute("/bin/chmod", ["-R", "u+w", _work])
	Installer.new(_work.get_base_dir(), WindowsAdapter.new())._delete_tree(_work)
	print("\n%s (%d check(s), %d failure(s), %d skipped)" % [
			"PASS" if failures == 0 else "FAIL", checks, failures, skips])
	get_tree().quit(0 if failures == 0 else 1)


func check(condition: bool, description: String, detail: String = "") -> void:
	checks += 1
	var suffix := "" if condition or detail.is_empty() else "  <- %s" % detail
	print("  [%s] %s%s" % ["ok" if condition else "FAIL", description, suffix])
	if not condition:
		failures += 1


func skip(description: String) -> void:
	skips += 1
	print("  [SKIP] %s" % description)


func section(title: String) -> void:
	print("\n%s" % title)


# --- Pure logic ---------------------------------------------------------------

func _test_helpers() -> void:
	section("Helpers")
	check(Installer.is_version("0.6.0") and Installer.is_version("12.0.345"), "N.N.N is a version")
	var bad := 0
	for text: String in ["", "1.2", "1.2.3.4", "1.2.x", "../..", "1.2.-3", "1..2", "v1.2.3", "1.2.3 ", "+1.2.3"]:
		if Installer.is_version(text):
			bad += 1
	check(bad == 0, "anything else is not a version (10 samples)")
	check(Installer.compare_versions("0.10.0", "0.9.9") > 0 and Installer.compare_versions("1.0.0", "1.0.0") == 0
			and Installer.compare_versions("0.5.9", "0.6.0") < 0, "versions compare as three integers")

	var safe := 0
	for entry: String in ["TheOldDays.exe", "data/nested/file.bin", "TheOldDays.app/Contents/MacOS/The Old Days", "dir/"]:
		if InstallAdapter.check_entry_path(entry).is_empty():
			safe += 1
	check(safe == 4, "ordinary entry paths are accepted")
	var unsafe := 0
	var hostile: Array[String] = ["../evil", "a/../../evil", "/abs/evil", "a\\evil", "..\\evil", "C:/evil",
			"C:evil", "a//evil", "./evil", "", "a/..", "evil.", "evil ", "a/evil\n", "a/b:stream"]
	for entry in hostile:
		if not InstallAdapter.check_entry_path(entry).is_empty():
			unsafe += 1
	check(unsafe == hostile.size(), "hostile entry paths are refused (%d samples)" % hostile.size(),
			"%d refused" % unsafe)
	check(InstallAdapter.is_inside("/a/b/c", "/a/b") and not InstallAdapter.is_inside("/a/b", "/a/b")
			and not InstallAdapter.is_inside("/a/bc", "/a/b") and not InstallAdapter.is_inside("/a/b/../c", "/a/b")
			and not InstallAdapter.is_inside("/x", ""), "is_inside: strictly inside, not a sibling with the same prefix")

	check(not MacosAdapter.link_escapes("TheOldDays.app/Contents/Frameworks/A/Current", "Versions/A")
			and not MacosAdapter.link_escapes("TheOldDays.app/Contents/Frameworks/A/Lib", "../B/Lib"),
			"symlinks that stay in the bundle are accepted")
	check(MacosAdapter.link_escapes("TheOldDays.app/l1", "A/B/C/D/l2/../../../..")
			and MacosAdapter.link_escapes("TheOldDays.app/A/B/link", "C/../../../.."),
			"a link target that goes up after going down is refused (it could pass through another link)")
	check(MacosAdapter.link_escapes("TheOldDays.app/link", "/etc/hosts")
			and MacosAdapter.link_escapes("TheOldDays.app/link", "../outside")
			and MacosAdapter.link_escapes("TheOldDays.app/a/link", "../../outside")
			and MacosAdapter.link_escapes("TheOldDays.app/a/link", "b/../../../outside")
			and MacosAdapter.link_escapes("TheOldDays.app/link", ""),
			"symlinks that leave the bundle are refused (absolute, .., empty)")

	var dir := _work.path_join("macho")
	DirAccess.make_dir_recursive_absolute(dir)
	_write(dir.path_join("arm64"), PackedByteArray([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01, 0, 0, 0, 0]))
	_write(dir.path_join("x86_64"), PackedByteArray([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01, 0, 0, 0, 0]))
	_write(dir.path_join("fat"), PackedByteArray([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 2, 0, 0, 0, 0]))
	_write(dir.path_join("script"), "#!/bin/sh\nexit 0\n".to_utf8_buffer())
	_write(dir.path_join("short"), PackedByteArray([0xCF, 0xFA]))
	check(MacosAdapter.check_macho(dir.path_join("arm64")).is_empty(), "Mach-O header: thin arm64 accepted")
	check(MacosAdapter.check_macho(dir.path_join("x86_64")).contains("x86_64"), "Mach-O header: x86_64 refused by name")
	check(MacosAdapter.check_macho(dir.path_join("fat")).contains("universal"), "Mach-O header: universal refused by name")
	check(MacosAdapter.check_macho(dir.path_join("script")).contains("not a 64-bit Mach-O")
			and not MacosAdapter.check_macho(dir.path_join("short")).is_empty()
			and not MacosAdapter.check_macho(dir.path_join("missing")).is_empty(),
			"Mach-O header: a script, a 2-byte file and a missing file are refused")

	var listed := "\"TheOldDays.exe\",\"4242\",\"Console\",\"1\",\"181,204 K\"\r\n"
	check(Installer.tasklist_shows_game(listed, 4242), "tasklist output: the game's row is recognised")
	check(not Installer.tasklist_shows_game(listed, 42)
			and not Installer.tasklist_shows_game("\"notepad.exe\",\"4242\",\"Console\",\"1\",\"9,000 K\"\r\n", 4242)
			and not Installer.tasklist_shows_game("INFO: No tasks are running which match the specified criteria.\r\n", 4242),
			"tasklist output: another pid, another program (reused pid) and \"no tasks\" are not the game")
	var expected_adapter: Script = {"macOS": MacosAdapter, "Linux": LinuxAdapter}.get(OS.get_name(), WindowsAdapter)
	check(Installer.default_adapter().get_script() == expected_adapter,
			"default_adapter() matches this OS (%s)" % OS.get_name())

	dir = _work.path_join("elf")
	DirAccess.make_dir_recursive_absolute(dir)
	var elf_header := func(elf_class: int, endian: int, machine: int) -> PackedByteArray:
		var bytes := PackedByteArray([0x7F, 0x45, 0x4C, 0x46, elf_class, endian])
		bytes.resize(20)
		bytes.encode_u16(18, machine)
		return bytes
	_write(dir.path_join("x86_64"), elf_header.call(2, 1, 0x3E))
	_write(dir.path_join("arm64"), elf_header.call(2, 1, 0xB7))
	_write(dir.path_join("32bit"), elf_header.call(1, 1, 0x03))
	_write(dir.path_join("short"), PackedByteArray([0x7F, 0x45, 0x4C, 0x46]))
	check(LinuxAdapter.check_elf(dir.path_join("x86_64")).is_empty(), "ELF header: 64-bit x86_64 accepted")
	check(LinuxAdapter.check_elf(dir.path_join("arm64")).contains("not x86_64"), "ELF header: arm64 refused by name")
	check(LinuxAdapter.check_elf(dir.path_join("32bit")).contains("64-bit")
			and not LinuxAdapter.check_elf(dir.path_join("short")).is_empty()
			and not LinuxAdapter.check_elf(_work.path_join("macho/script")).is_empty()
			and not LinuxAdapter.check_elf(dir.path_join("missing")).is_empty(),
			"ELF header: 32-bit, a 4-byte file, a script and a missing file are refused")


func _test_zip_checks() -> void:
	section("Archive checks before extraction (both adapters)")
	var dir := _work.path_join("zips")
	DirAccess.make_dir_recursive_absolute(dir)
	var ok_entry := {"name": "TheOldDays.app/ok.txt", "data": "ok".to_utf8_buffer()}
	var cases := {
		"a ../ entry": [{"name": "../evil_up.txt", "data": "evil".to_utf8_buffer()}],
		"a nested ../ entry": [{"name": "TheOldDays.app/a/../../../evil_nested.txt", "data": "evil".to_utf8_buffer()}],
		"an absolute path entry": [{"name": _work.path_join("evil_abs.txt"), "data": "evil".to_utf8_buffer()}],
		"a backslash entry": [{"name": "..\\evil_backslash.txt", "data": "evil".to_utf8_buffer()}],
		"a drive letter entry": [{"name": "C:/evil_drive.txt", "data": "evil".to_utf8_buffer()}],
		"a NUL in an entry name": [{"name": "TheOldDays.app/evil", "raw_name": "TheOldDays.app/evil\u0001.txt", "nul": true, "data": "evil".to_utf8_buffer()}],
		"a name that differs between local header and directory": [
			{"name": "TheOldDays.app/fine.txt", "local_name": "../../evil_local.txt", "data": "evil".to_utf8_buffer()}],
	}
	for adapter: InstallAdapter in [WindowsAdapter.new(), LinuxAdapter.new(), MacosAdapter.new()]:
		var label := "windows" if adapter is WindowsAdapter else "linux" if adapter is LinuxAdapter else "macos"
		if adapter is MacosAdapter and OS.get_name() != "macOS":
			skip("macos adapter archive checks: need macOS (ditto)")
			continue
		for title: String in cases:
			var zip := dir.path_join("%s_%d.zip" % [label, title.hash()])
			var entries: Array = [ok_entry]
			entries.append_array(cases[title])
			_raw_zip(zip, entries)
			var dest := dir.path_join("dest_%s_%d" % [label, title.hash()])
			var error := adapter.extract(zip, dest)
			check(not error.is_empty() and _tree(dest).is_empty(),
					"%s: %s is refused and nothing is written" % [label, title], error)
		adapter.max_extracted_bytes = 100
		var big := dir.path_join("%s_big.zip" % label)
		_raw_zip(big, [{"name": "TheOldDays.app/a.bin", "data": _filled(60)}, {"name": "TheOldDays.app/b.bin", "data": _filled(60)}])
		var big_error := adapter.extract(big, dir.path_join("dest_%s_big" % label))
		check(big_error.contains("limit") and _tree(dir.path_join("dest_%s_big" % label)).is_empty(),
				"%s: a package over the extracted-size limit is refused before extraction" % label, big_error)
		adapter.max_extracted_bytes = LauncherConfig.MAX_EXTRACTED_BYTES
		adapter.max_entries = 1
		var many_error := adapter.extract(big, dir.path_join("dest_%s_many" % label))
		check(many_error.contains("too many"), "%s: a package over the entry limit is refused" % label, many_error)
		adapter.max_entries = 20000
		var junk := dir.path_join("%s_junk.zip" % label)
		_write(junk, _filled(500))
		check(not adapter.extract(junk, dir.path_join("dest_%s_junk" % label)).is_empty(),
				"%s: a file that is not a zip is refused" % label)
	check(not _anything_named("evil"), "no hostile entry was written anywhere in the work directory")

	var link_zip := dir.path_join("link.zip")
	_raw_zip(link_zip, [ok_entry, {"name": "TheOldDays.app/link", "data": "ok.txt".to_utf8_buffer(), "mode": SYMLINK_MODE}])
	check(WindowsAdapter.new().extract(link_zip, dir.path_join("dest_link_windows")).contains("symbolic link"),
			"windows: any symlink entry is refused")
	check(LinuxAdapter.new().extract(link_zip, dir.path_join("dest_link_linux")).contains("symbolic link"),
			"linux: any symlink entry is refused")
	if OS.get_name() == "macOS":
		for target: String in ["/etc/hosts", "../../outside"]:
			var zip := dir.path_join("link_%d.zip" % target.hash())
			_raw_zip(zip, [ok_entry, {"name": "TheOldDays.app/link", "data": target.to_utf8_buffer(), "mode": SYMLINK_MODE}])
			var dest := dir.path_join("dest_link_%d" % target.hash())
			var error := MacosAdapter.new().extract(zip, dest)
			check(error.contains("symbolic link") and _tree(dest).is_empty(),
					"macos: a symlink entry pointing at %s is refused before extraction" % target, error)
		var inner := dir.path_join("dest_link_inner")
		var inner_error := MacosAdapter.new().extract(link_zip, inner)
		check(inner_error.is_empty() and DirAccess.open(inner.path_join("TheOldDays.app")).is_link("link"),
				"macos: a symlink that stays in the bundle is extracted as a symlink", inner_error)
		var stray := dir.path_join("stray.zip")
		_raw_zip(stray, [ok_entry, {"name": "README.txt", "data": "hi".to_utf8_buffer()}])
		check(MacosAdapter.new().extract(stray, dir.path_join("dest_stray")).contains("outside"),
				"macos: a top-level entry beside the bundle is refused")

		# The checks on what ditto wrote, against trees made by hand.
		var adapter := MacosAdapter.new()
		var tree := dir.path_join("written")
		DirAccess.make_dir_recursive_absolute(tree.path_join("TheOldDays.app/Contents"))
		_write(tree.path_join("TheOldDays.app/Contents/file.bin"), _filled(300))
		check(adapter._check_extracted(tree).is_empty(), "macos: a clean extracted tree passes the after-check")
		adapter.max_extracted_bytes = 200
		check(adapter._check_extracted(tree).contains("limit"), "macos: more bytes on disk than the limit fails the after-check")
		adapter.max_extracted_bytes = LauncherConfig.MAX_EXTRACTED_BYTES
		OS.execute("/bin/ln", ["-s", "/etc", tree.path_join("TheOldDays.app/Contents/etc")])
		check(adapter._check_extracted(tree).contains("symbolic link"), "macos: an absolute symlink on disk fails the after-check")
		DirAccess.remove_absolute(tree.path_join("TheOldDays.app/Contents/etc"))
		_write(tree.path_join("extra.txt"), _filled(3))
		check(adapter._check_extracted(tree).contains("exactly"), "macos: anything beside the bundle fails the after-check")
	else:
		skip("macos adapter symlink and after-extraction checks: need macOS")


func _test_windows_adapter() -> void:
	section("WindowsAdapter (extraction and validation run here; nothing was started)")
	var adapter := WindowsAdapter.new()
	var dest := _work.path_join("windows_adapter/0.6.0")
	var error := adapter.extract(_windows_zip("0.6.0"), dest)
	check(error.is_empty(), "a fabricated Windows package extracts", error)
	check(FileAccess.get_file_as_bytes(dest.path_join("TheOldDays.exe")).slice(0, 2) == "MZ".to_ascii_buffer()
			and FileAccess.get_file_as_string(dest.path_join("data/nested/deep/notes.txt")) == "notes for 0.6.0"
			and FileAccess.get_file_as_bytes(dest.path_join("data/pack.bin")).size() == 70000
			and DirAccess.dir_exists_absolute(dest.path_join("empty_dir")),
			"the exe, nested files, a 70 kB file and an empty directory are all there with their content")
	check(adapter.validate(dest, "0.6.0").is_empty(), "the extracted install validates")
	check(adapter.executable_path(dest) == dest.path_join("TheOldDays.exe"), "executable_path is <version dir>/TheOldDays.exe")
	check(not adapter.extract(_windows_zip("0.6.0"), dest).is_empty(), "extracting into a non-empty directory is refused")
	_write(dest.path_join("TheOldDays.exe"), "ELF not an exe".to_utf8_buffer())
	check(adapter.validate(dest, "0.6.0").contains("not a Windows executable"), "an exe that does not start with MZ is refused")
	_write(dest.path_join("TheOldDays.exe"), PackedByteArray())
	check(adapter.validate(dest, "0.6.0").contains("empty"), "an empty exe is refused")
	DirAccess.remove_absolute(dest.path_join("TheOldDays.exe"))
	check(adapter.validate(dest, "0.6.0").contains("missing"), "a missing exe is refused")
	var no_exe := _work.path_join("fixtures/no_exe.zip")
	_raw_zip(no_exe, [{"name": "sub/TheOldDays.exe", "data": "MZ..".to_utf8_buffer()}])
	var sub := _work.path_join("windows_adapter/sub")
	check(adapter.extract(no_exe, sub).is_empty() and adapter.validate(sub, "0.6.0").contains("missing"),
			"an exe that is not at the top of the package does not count")


func _test_linux_adapter() -> void:
	section("LinuxAdapter (extraction and validation run here; nothing was started)")
	var adapter := LinuxAdapter.new()
	var dest := _work.path_join("linux_adapter/0.6.0")
	var error := adapter.extract(_linux_zip("0.6.0"), dest)
	var exe := dest.path_join(LauncherConfig.LINUX_EXE_NAME)
	check(error.is_empty(), "a fabricated Linux package extracts", error)
	check(FileAccess.get_file_as_string(dest.path_join("libtwovoip.linux.template_release.x86_64.so")) == "voice library"
			and FileAccess.get_file_as_bytes(dest.path_join("data/pack.bin")).size() == 70000,
			"the executable's side files are there with their content")
	check(FileAccess.get_unix_permissions(exe) & 0b111_111_111 == 0b111_101_101,
			"the executable is made executable (ZIPReader drops permissions)", "mode %d" % FileAccess.get_unix_permissions(exe))
	check(adapter.validate(dest, "0.6.0").is_empty(), "the extracted install validates", adapter.validate(dest, "0.6.0"))
	check(adapter.executable_path(dest) == exe, "executable_path is <version dir>/TheOldDays.x86_64")
	check(not adapter.extract(_linux_zip("0.6.0"), dest).is_empty(), "extracting into a non-empty directory is refused")
	FileAccess.set_unix_permissions(exe, 0b110_100_100)
	check(adapter.validate(dest, "0.6.0").contains("execute permission"), "an executable without the execute bit is refused")
	FileAccess.set_unix_permissions(exe, 0b111_101_101)
	_write(exe, "MZ not an ELF".to_utf8_buffer())
	check(adapter.validate(dest, "0.6.0").contains("not an ELF"), "a file that is not ELF is refused")
	DirAccess.remove_absolute(exe)
	check(adapter.validate(dest, "0.6.0").contains("missing"), "a missing executable is refused")


func _test_macos_adapter() -> void:
	section("MacosAdapter (real signed arm64 bundle, ditto, plutil, codesign)")
	if not _mac_ready:
		skip("all MacosAdapter bundle checks: need macOS with clang (Xcode command line tools)")
		return
	var adapter := MacosAdapter.new()
	var base := _work.path_join("macos_adapter")
	var good := base.path_join("good")
	var error := adapter.extract(_mac_zip("0.5.0", "arm64", []), good)
	check(error.is_empty(), "the fixture package extracts with ditto", error)
	error = adapter.validate(good, "0.5.0")
	check(error.is_empty(), "the extracted bundle validates (bundle id, version, x bit, thin arm64, codesign)", error)
	var executable := adapter.executable_path(good)
	check(executable == good.path_join("TheOldDays.app/Contents/MacOS/The Old Days"),
			"executable_path comes from CFBundleExecutable", executable)
	check(FileAccess.get_unix_permissions(executable) & 0x49 != 0, "ditto kept the execute permission")
	check(adapter.validate(good, "0.6.0").contains("version"), "the wrong version is refused by name",
			adapter.validate(good, "0.6.0"))
	check(adapter.validate(base.path_join("nothing"), "0.5.0").contains("missing"), "a missing bundle is refused")

	var variants := [
		["x86_64 executable", "x86_64", [], "x86_64"],
		["universal executable", "universal", [], "universal"],
		["wrong bundle id", "arm64", ["FIXTURE_BUNDLE_ID=com.example.other"], "bundle identifier"],
		["executable without the x bit", "arm64", ["FIXTURE_NO_EXEC=1"], "execute permission"],
		["resource changed after signing", "arm64", ["FIXTURE_BREAK_SIGNATURE=1"], "code signature"],
	]
	for variant: Array in variants:
		var zip := _mac_zip("0.5.0", variant[1], variant[2])
		var dest := base.path_join(str(variant[0]).validate_filename().replace(" ", "_"))
		var extract_error := adapter.extract(zip, dest) if not zip.is_empty() else "fixture build failed"
		var verdict := adapter.validate(dest, "0.5.0") if extract_error.is_empty() else extract_error
		check(extract_error.is_empty() and verdict.contains(variant[3]),
				"%s: refused with a message naming it" % variant[0], verdict)
	var unsigned_zip := _mac_zip("0.5.0", "arm64", ["FIXTURE_UNSIGNED=1"])
	var unsigned_dir := base.path_join("unsigned")
	adapter.extract(unsigned_zip, unsigned_dir)
	var unsigned_verdict := adapter.validate(unsigned_dir, "0.5.0")
	check(unsigned_verdict.contains("code signature"), "a bundle with no bundle signature is refused", unsigned_verdict)
	DirAccess.remove_absolute(good.path_join("TheOldDays.app/Contents/Info.plist"))
	check(adapter.validate(good, "0.5.0").contains("Info.plist"), "a bundle without Info.plist is refused")


# --- Installer ----------------------------------------------------------------

func _test_prepare_and_disk_space() -> void:
	section("prepare() and disk space")
	var root := _new_root()
	var installer := Installer.new(root, WindowsAdapter.new())
	check(installer.recover().is_empty() and not DirAccess.dir_exists_absolute(root),
			"recover() on a root that does not exist does nothing and creates nothing")
	check(installer.prepare().is_empty(), "prepare() creates the root")
	check(_tree(root) == PackedStringArray([".olddays-install", "cache/", "downloads/", "staging/", "versions/"]),
			"the root has its marker, versions/, staging/, downloads/, cache/ and nothing else", str(_tree(root)))
	check(installer.prepare().is_empty(), "prepare() again is fine")
	# A folder that already holds someone's files is never adopted: recover()
	# would empty its "downloads" and prune its "versions".
	var foreign := _new_root()
	_write(foreign.path_join("Downloads/precious.txt"), "mine".to_utf8_buffer())
	_write(foreign.path_join("versions/MyStuff/file.txt"), "mine".to_utf8_buffer())
	var foreign_installer := Installer.new(foreign, WindowsAdapter.new())
	check(foreign_installer.prepare().contains("already holds other files"),
			"prepare() refuses a folder that already holds other files")
	check(FileAccess.file_exists(foreign.path_join("Downloads/precious.txt"))
			and FileAccess.file_exists(foreign.path_join("versions/MyStuff/file.txt"))
			and not DirAccess.dir_exists_absolute(foreign.path_join("staging")),
			"... and leaves it exactly as it was")
	check(installer.acquire_lock() and installer.acquire_lock(), "the launcher lock: taken, and taken again by the same process")
	_write(root.path_join("launcher.lock"), "1".to_utf8_buffer())
	check(not installer.acquire_lock(), "... refused while another live process (pid 1) holds it")
	_write(root.path_join("launcher.lock"), "2147483600".to_utf8_buffer())
	check(installer.acquire_lock(), "... taken over from a holder that no longer runs")
	installer.release_lock()
	check(not FileAccess.file_exists(root.path_join("launcher.lock")), "... and released")
	check(installer.installed_version() == "" and installer.previous_version() == "" and not installer.is_game_running()
			and installer.recover().is_empty(), "a fresh root: nothing installed, nothing running, nothing to recover")
	check(installer.launch_game() == "The game is not installed.", "launch_game() with nothing installed says so")
	check(installer.rollback().contains("no previous version"), "rollback() with nothing installed says so")

	check(installer.check_disk_space(1).is_empty(), "real free space is enough for a 1-byte package")
	installer.free_space_override = 1000
	check(installer.check_disk_space(400).is_empty(), "1000 bytes free is enough for a 400-byte package (2.5 x)")
	var short := installer.check_disk_space(401)
	check(short.begins_with("not enough disk space"), "1000 bytes free is not enough for 401 bytes", short)
	check(Installer.new(_work.path_join("not/yet/there"), WindowsAdapter.new()).check_disk_space(1).is_empty(),
			"the free-space check works before the root exists")

	check(installer.download_path("TheOldDays-0.6.0-windows-x86_64.zip") == root.path_join("downloads/TheOldDays-0.6.0-windows-x86_64.zip"),
			"download_path is <root>/downloads/<file>")
	print("  (the next four engine errors are expected: refused file names)")
	check(installer.download_path("../evil.zip") == "" and installer.download_path("a/b.zip") == ""
			and installer.download_path("") == "" and installer.download_path("..") == "",
			"download_path refuses anything that is not a plain file name")
	check(installer.version_dir("../../evil") == "" and installer.version_dir("0.6.0") == root.path_join("versions/0.6.0"),
			"version_dir refuses anything that is not a version")

	if OS.get_name() == "Windows":
		skip("unwritable root: chmod test needs a Unix file system")
	else:
		print("  (the next engine error is expected: a folder that cannot be created)")
		var locked := _work.path_join("locked")
		DirAccess.make_dir_recursive_absolute(locked)
		OS.execute("/bin/chmod", ["555", locked])
		var error := Installer.new(locked.path_join("TheOldDays"), WindowsAdapter.new()).prepare()
		check(error.contains("OLDDAYS_INSTALL_ROOT") and error.contains(locked), "a root that cannot be created: the error names the folder and OLDDAYS_INSTALL_ROOT", error)
		OS.execute("/bin/chmod", ["755", locked])
		var existing := locked.path_join("TheOldDays")
		Installer.new(existing, WindowsAdapter.new()).prepare()
		OS.execute("/bin/chmod", ["555", existing])
		error = Installer.new(existing, WindowsAdapter.new()).prepare()
		check(error.contains("OLDDAYS_INSTALL_ROOT"), "a root that exists but is read-only: same error", error)
		OS.execute("/bin/chmod", ["755", existing])
	check(Installer.new("", WindowsAdapter.new()).prepare().contains("OLDDAYS_INSTALL_ROOT")
			and Installer.new("/", WindowsAdapter.new()).prepare().contains("OLDDAYS_INSTALL_ROOT")
			and Installer.new("relative/dir", WindowsAdapter.new()).prepare().contains("OLDDAYS_INSTALL_ROOT"),
			"an empty, root (\"/\") or relative install folder is refused")
	_finish_scenario(root)


func _test_life_cycle(kit: Kit) -> void:
	section("Life cycle: install, update, prune, rollback (%s)" % kit.name)
	var root := _new_root()
	var installer := _installer(root, kit)
	var phases: Array[String] = []
	installer.phase_changed.connect(func(phase: String) -> void: phases.append(phase))
	var error := _install(installer, kit, "0.5.0")
	check(error.is_empty(), "fresh install of 0.5.0", error)
	check(", ".join(phases) == "downloading, verified, staged, installed, switched, idle",
			"the journal went downloading, verified, staged, installed, switched, idle", str(phases))
	check(installer.installed_version() == "0.5.0" and installer.previous_version() == "",
			"0.5.0 is current, there is no previous")
	check(_valid(installer, kit, "0.5.0"), "versions/0.5.0 validates")
	check(_clean(root) and installer.journal()["phase"] == "idle", "staging and downloads are empty, journal idle",
			str(_tree(root.path_join("staging")) + _tree(root.path_join("downloads"))))
	check(_json(root.path_join("current.json")) == {"version": "0.5.0", "previous": ""}
			and not FileAccess.file_exists(root.path_join("current.json.tmp")),
			"current.json is {version, previous} and no .tmp is left")
	check(Installer.new(root, kit.make_adapter.call()).installed_version() == "0.5.0",
			"a new Installer instance reads the same install")

	_write(root.path_join("versions/0.5.0/marker.txt"), "untouched".to_utf8_buffer())
	error = _install(installer, kit, "0.5.0")
	check(error.is_empty() and FileAccess.file_exists(root.path_join("versions/0.5.0/marker.txt"))
			and installer.installed_version() == "0.5.0" and installer.previous_version() == "" and _clean(root),
			"installing the current version again is a no-op (directory not rewritten, download tidied)", error)

	error = _install(installer, kit, "0.6.0")
	check(error.is_empty() and installer.installed_version() == "0.6.0" and installer.previous_version() == "0.5.0",
			"update to 0.6.0: it is current, 0.5.0 is previous", error)
	check(_valid(installer, kit, "0.6.0") and FileAccess.file_exists(root.path_join("versions/0.5.0/marker.txt")),
			"both versions are on disk and 0.5.0 was not touched")

	# An unreferenced leftover holding a symlink to the player's data: pruning
	# must remove the link, not what it points at.
	DirAccess.make_dir_recursive_absolute(root.path_join("versions/0.0.1"))
	if OS.get_name() != "Windows":
		OS.execute("/bin/ln", ["-s", root.get_base_dir().path_join("Godot"), root.path_join("versions/0.0.1/userdata")])
	error = _install(installer, kit, "0.7.0")
	check(error.is_empty() and installer.installed_version() == "0.7.0" and installer.previous_version() == "0.6.0",
			"second update, to 0.7.0: it is current, 0.6.0 is previous", error)
	check(_tree(root.path_join("versions"), 1) == PackedStringArray(["0.6.0/", "0.7.0/"]),
			"the oldest version (0.5.0) and a stray directory were pruned", str(_tree(root.path_join("versions"), 1)))

	check(installer.rollback().is_empty() and installer.installed_version() == "0.6.0" and installer.previous_version() == "0.7.0",
			"rollback(): 0.6.0 is current again, 0.7.0 is kept to roll forward")
	check(installer.recover().is_empty() and _tree(root.path_join("versions"), 1) == PackedStringArray(["0.6.0/", "0.7.0/"]),
			"recover() after a rollback changes nothing")
	check(installer.rollback().is_empty() and installer.installed_version() == "0.7.0" and installer.previous_version() == "0.6.0",
			"rollback() again goes forward to 0.7.0")
	installer.rollback()
	error = _install(installer, kit, "0.7.0")
	check(error.is_empty() and installer.installed_version() == "0.7.0" and installer.previous_version() == "0.6.0"
			and _valid(installer, kit, "0.7.0"),
			"after a rollback, updating to 0.7.0 again replaces the kept copy", error)
	kit.corrupt.call(root.path_join("versions/0.6.0"))
	check(installer.rollback().contains("not usable") and installer.installed_version() == "0.7.0",
			"rollback() to a damaged previous version is refused", installer.rollback())
	if kit.launchable:
		check(installer.launch_game(["1"]).is_empty(), "the installed game starts")
		_wait_until_stopped(installer)
	_finish_scenario(root)


func _test_bad_packages(kit: Kit) -> void:
	section("Bad packages through install() (%s)" % kit.name)
	var root := _new_root()
	var installer := _installer(root, kit)
	_install(installer, kit, "0.5.0")
	var before := _tree(root.path_join("versions"))

	var zip: String = kit.zip_for.call("0.6.0")
	var name := zip.get_file()
	var sha := FileHash.sha256(zip)
	var size := FileAccess.get_file_as_bytes(zip).size()
	installer.begin_download("0.6.0", name, sha, size)
	var flipped := FileAccess.get_file_as_bytes(zip)
	flipped[flipped.size() / 2] ^= 0xFF
	_write(installer.download_path(name), flipped)
	var error := installer.install(installer.download_path(name), "0.6.0", sha, size)
	check(error.contains("checksum"), "a package with one flipped byte is refused (checksum)", error)
	check(_clean(root) and installer.journal()["phase"] == "idle" and installer.installed_version() == "0.5.0"
			and _tree(root.path_join("versions")) == before,
			"nothing was extracted, the bad zip is gone, 0.5.0 is untouched and current")

	installer.begin_download("0.6.0", name, sha, size)
	_write(installer.download_path(name), FileAccess.get_file_as_bytes(zip).slice(0, size - 10))
	error = installer.install(installer.download_path(name), "0.6.0", sha, size)
	check(error.contains("bytes") and _clean(root), "a truncated package is refused (size) and deleted", error)
	error = installer.install(installer.download_path(name), "0.6.0", sha, size)
	check(error.contains("missing") and installer.journal()["phase"] == "idle", "a package file that is not there is refused", error)
	check(installer.install(zip, "../../evil", sha, size).contains("not a version"), "a target that is not a version is refused")

	# Correct hash, hostile content: the path checks are the last line.
	var hostile := _work.path_join("fixtures/hostile-%s.zip" % kit.name)
	_raw_zip(hostile, [{"name": "TheOldDays.exe", "data": "MZ fake".to_utf8_buffer()},
			{"name": "../../evil_install.txt", "data": "evil".to_utf8_buffer()}])
	error = _install_zip(installer, hostile, "0.6.0")
	check(error.contains("unsafe path") and installer.installed_version() == "0.5.0"
			and _tree(root.path_join("staging")).is_empty() and not _anything_named("evil"),
			"a correctly hashed package with a ../ entry is refused; staging is empty, nothing written outside", error)
	check(installer.journal()["phase"] == "idle" and installer.journal()["file"] == hostile.get_file(),
			"the journal is idle and still names the kept download")

	# Extracts fine but is not a game.
	var useless := _work.path_join("fixtures/useless-%s.zip" % kit.name)
	_raw_zip(useless, [{"name": "TheOldDays.app/readme.txt", "data": "hi".to_utf8_buffer()}] if kit.name == "macos"
			else [{"name": "readme.txt", "data": "hi".to_utf8_buffer()}])
	error = _install_zip(installer, useless, "0.6.0")
	check(error.contains("not a usable game") and installer.installed_version() == "0.5.0"
			and _tree(root.path_join("staging")).is_empty() and _tree(root.path_join("versions")) == before,
			"a package that unpacks but does not validate is refused and cleaned out of staging", error)

	var small: InstallAdapter = kit.make_adapter.call()
	small.max_extracted_bytes = 50
	var limited := Installer.new(root, small)
	error = _install(limited, kit, "0.6.0")
	check(error.contains("limit") and limited.installed_version() == "0.5.0" and _tree(root.path_join("staging")).is_empty(),
			"a package over the extraction limit is refused by install()", error)
	error = _install(installer, kit, "0.6.0")
	check(error.is_empty() and installer.installed_version() == "0.6.0" and _clean(root),
			"after all that, the real 0.6.0 package installs", error)
	_finish_scenario(root)


func _test_crash_recovery(kit: Kit) -> void:
	section("Crash at every journal phase, then recover() in a new Installer (%s)" % kit.name)
	for phase in ALL_PHASES:
		var root := _new_root()
		_install(_installer(root, kit), kit, "0.5.0")
		var crashing := _installer(root, kit)
		crashing.fail_at = phase
		var zip: String = kit.zip_for.call("0.6.0")
		var name := zip.get_file()
		var result := ""
		if phase == "downloading":
			crashing.begin_download("0.6.0", name, FileHash.sha256(zip), FileAccess.get_file_as_bytes(zip).size())
			_write(crashing.download_path(name) + ".part", FileAccess.get_file_as_bytes(zip).slice(0, 100))
			_write(root.path_join("downloads/other-file.zip.part"), _filled(10))
		else:
			result = _install(crashing, kit, "0.6.0")
		var evidence := false
		match phase:
			"downloading":
				evidence = FileAccess.file_exists(root.path_join("downloads").path_join(name + ".part"))
			"verified":
				evidence = FileAccess.file_exists(root.path_join("downloads").path_join(name)) \
						and _tree(root.path_join("staging")).is_empty()
			"staged":
				evidence = DirAccess.dir_exists_absolute(root.path_join("staging/0.6.0")) \
						and not DirAccess.dir_exists_absolute(root.path_join("versions/0.6.0"))
			"installed":
				evidence = DirAccess.dir_exists_absolute(root.path_join("versions/0.6.0")) \
						and _json(root.path_join("current.json"))["version"] == "0.5.0"
			"switched":
				evidence = _json(root.path_join("current.json"))["version"] == "0.6.0" \
						and FileAccess.file_exists(root.path_join("downloads").path_join(name))
		check((phase == "downloading" or result == "injected failure at " + phase)
				and _json(root.path_join("state.json"))["phase"] == phase and evidence,
				"%s: stopped dead there, the journal says \"%s\" and the half-done work is on disk" % [phase, phase], result)
		if phase == "verified":
			# What a kill in the middle of extraction leaves behind.
			_write(root.path_join("staging/0.6.0/half/extracted.bin"), _filled(100))

		var recovered := _installer(root, kit)
		var notes := recovered.recover()
		var expect_current := "0.6.0" if phase == "switched" else "0.5.0"
		check(recovered.installed_version() == expect_current and _valid(recovered, kit, expect_current),
				"%s: after recover() version %s is current and validates" % [phase, expect_current],
				recovered.installed_version())
		match phase:
			"downloading":
				check(notes.is_empty() and recovered.journal()["phase"] == "downloading"
						and _tree(root.path_join("downloads")) == _sorted(["other-file.zip.part", name + ".part"]),
						"downloading: the .part is kept for resuming, the journal stays", str(notes))
			"switched":
				check(notes.size() == 1 and recovered.previous_version() == "0.5.0" and _clean(root)
						and recovered.journal()["phase"] == "idle" and _valid(recovered, kit, "0.5.0"),
						"switched: cleanup finished (zip deleted, journal idle), 0.5.0 kept as previous", str(notes))
			_:
				check(notes.size() == 1 and _tree(root.path_join("staging")).is_empty()
						and not DirAccess.dir_exists_absolute(root.path_join("versions/0.6.0"))
						and recovered.journal()["phase"] == "idle" and recovered.previous_version() == "",
						"%s: staging is empty, there is no versions/0.6.0, journal idle, one note for the UI" % phase, str(notes))
				check(_tree(root.path_join("downloads")) == PackedStringArray([name]) and recovered.journal()["file"] == name,
						"%s: the verified zip is kept and the journal still names it" % phase)
		var snapshot := _snapshot(root)
		var again := _installer(root, kit).recover()
		check(again.is_empty() and _snapshot(root) == snapshot, "%s: recover() a second time reports nothing and changes nothing" % phase, str(again))
		if kit.launchable:
			var launch_error := recovered.launch_game(["30"])
			check(launch_error.is_empty() and recovered.is_game_running(), "%s: the current version starts" % phase, launch_error)
			_stop_game(recovered)
		if phase == "downloading":
			var resumed := _installer(root, kit)
			resumed.begin_download("0.6.0", name, FileHash.sha256(zip), FileAccess.get_file_as_bytes(zip).size())
			check(_tree(root.path_join("downloads")) == PackedStringArray([name + ".part"]),
					"downloading: begin_download for the same sha256 keeps its .part and deletes the other leftovers")
			resumed.begin_download("0.6.0", name, "0".repeat(64), 5)
			check(_tree(root.path_join("downloads")).is_empty(), "downloading: begin_download for another sha256 deletes the stale .part")
		var error := _install(_installer(root, kit), kit, "0.6.0")
		var finished := _installer(root, kit)
		check(error.is_empty() and finished.installed_version() == "0.6.0" and finished.previous_version() == "0.5.0" and _clean(root),
				"%s: the update then goes through" % phase, error)
		_finish_scenario(root)

	# The same, with nothing installed before.
	var fresh := _new_root()
	var first := _installer(fresh, kit)
	first.fail_at = "installed"
	_install(first, kit, "0.5.0")
	var after := _installer(fresh, kit)
	var fresh_notes := after.recover()
	check(after.installed_version() == "" and _tree(fresh.path_join("versions")).is_empty() and fresh_notes.size() == 1,
			"first install crashed at \"installed\": nothing is installed afterwards, versions/ is empty", str(fresh_notes))
	check(_install(after, kit, "0.5.0").is_empty() and after.installed_version() == "0.5.0", "and the first install then goes through")
	_finish_scenario(fresh)

	# Journal write lost after the pointer switched.
	var lost := _new_root()
	_install(_installer(lost, kit), kit, "0.5.0")
	var switching := _installer(lost, kit)
	switching.fail_at = "switched"
	_install(switching, kit, "0.6.0")
	var entry := _json(lost.path_join("state.json"))
	entry["phase"] = "installed"
	_write(lost.path_join("state.json"), JSON.stringify(entry).to_utf8_buffer())
	var relaunched := _installer(lost, kit)
	relaunched.recover()
	check(relaunched.installed_version() == "0.6.0" and _valid(relaunched, kit, "0.6.0") and relaunched.previous_version() == "0.5.0" and _clean(lost),
			"journal says \"installed\" but current.json already switched: the new version is kept, not deleted")
	_finish_scenario(lost)


func _test_damaged_versions(kit: Kit) -> void:
	section("Damaged installs: automatic rollback (%s)" % kit.name)
	var root := _new_root()
	var installer := _installer(root, kit)
	_install(installer, kit, "0.5.0")
	_install(installer, kit, "0.6.0")
	installer._delete_tree(root.path_join("versions/0.6.0"))
	var notes := _installer(root, kit).recover()
	check(installer.installed_version() == "0.5.0" and installer.previous_version() == "",
			"current version's directory deleted: recover() rolls back to 0.5.0")
	check(notes.size() == 1 and notes[0].contains("0.6.0") and notes[0].contains("Rolled back to version 0.5.0"),
			"and says so", str(notes))
	check(_installer(root, kit).recover().is_empty(), "recover() again reports nothing")

	_install(installer, kit, "0.6.0")
	kit.corrupt.call(root.path_join("versions/0.6.0"))
	notes = _installer(root, kit).recover()
	check(installer.installed_version() == "0.5.0" and notes.size() == 1 and notes[0].contains("Rolled back"),
			"current version corrupted in place: recover() rolls back to 0.5.0 and says so", str(notes))
	check(_tree(root.path_join("versions"), 1) == PackedStringArray(["0.5.0/"]), "the damaged version was pruned")
	if kit.launchable:
		check(installer.launch_game(["30"]).is_empty(), "the rolled-back version starts")
		_stop_game(installer)

	_install(installer, kit, "0.6.0")
	kit.corrupt.call(root.path_join("versions/0.6.0"))
	var launch_error := installer.launch_game()
	check(launch_error.contains("damaged") and not installer.is_game_running(), "launch_game() refuses a damaged current version", launch_error)
	var error := _install(installer, kit, "0.6.0")
	check(error.is_empty() and installer.installed_version() == "0.6.0" and installer.previous_version() == "0.5.0"
			and _valid(installer, kit, "0.6.0"),
			"installing the damaged current version again replaces it", error)

	kit.corrupt.call(root.path_join("versions/0.6.0"))
	kit.corrupt.call(root.path_join("versions/0.5.0"))
	notes = _installer(root, kit).recover()
	check(installer.installed_version() == "" and installer.previous_version() == "",
			"current and previous both damaged: nothing counts as installed")
	check(notes.size() == 1 and notes[0].contains("must be reinstalled"), "and recover() says a reinstall is needed", str(notes))
	check(_tree(root.path_join("versions")).is_empty(), "the damaged versions were removed")
	check(_installer(root, kit).recover().is_empty(), "recover() again reports nothing")
	error = _install(installer, kit, "0.6.0")
	check(error.is_empty() and installer.installed_version() == "0.6.0", "the reinstall goes through", error)
	_finish_scenario(root)


func _test_state_files(kit: Kit) -> void:
	section("Missing, half-written and corrupt state files (%s packages)" % kit.name)
	var root := _new_root()
	var installer := _installer(root, kit)
	_install(installer, kit, "0.5.0")
	_install(installer, kit, "0.6.0")
	var pointer := root.path_join("current.json")
	var good := FileAccess.get_file_as_bytes(pointer)

	# The Windows rename window: old file removed, new one still a .tmp.
	DirAccess.remove_absolute(pointer)
	_write(pointer + ".tmp", good)
	check(installer.installed_version() == "0.6.0", "current.json missing, complete .tmp beside it: the .tmp is read")
	check(_installer(root, kit).recover().is_empty() and FileAccess.get_file_as_bytes(pointer) == good
			and not FileAccess.file_exists(pointer + ".tmp"), "recover() promotes the .tmp to current.json")

	_write(pointer + ".tmp", JSON.stringify({"version": "9.9.9", "previous": ""}).to_utf8_buffer())
	check(installer.installed_version() == "0.6.0", "a stale .tmp beside a good current.json is ignored")
	_installer(root, kit).recover()
	check(not FileAccess.file_exists(pointer + ".tmp") and installer.installed_version() == "0.6.0", "and recover() deletes it")

	_write(pointer, "{\"version\": \"0.6".to_utf8_buffer())
	_write(pointer + ".tmp", "{\"version\": ".to_utf8_buffer())
	check(installer.installed_version() == "", "a cut-off current.json and a cut-off .tmp: read as nothing installed, no crash")
	var notes := _installer(root, kit).recover()
	check(installer.installed_version() == "0.6.0" and installer.previous_version() == "0.5.0" and notes.size() == 1,
			"recover() scans versions/: highest valid version current, next one previous, one note", str(notes))

	DirAccess.remove_absolute(pointer)
	notes = _installer(root, kit).recover()
	check(installer.installed_version() == "0.6.0" and installer.previous_version() == "0.5.0" and notes.size() == 1,
			"current.json deleted outright: same recovery from versions/", str(notes))
	check(_installer(root, kit).recover().is_empty(), "recover() again reports nothing")

	for content: String in ["", "[]", "null", "{\"version\": 6}", "{\"version\": \"../../../UserData\", \"previous\": \"..\"}",
			"{\"version\": \"0.6.0/../../..\"}"]:
		_write(pointer, content.to_utf8_buffer())
		var read := installer.installed_version()
		_installer(root, kit).recover()
		check(read == "" and installer.installed_version() == "0.6.0",
				"current.json = %s: unusable, recovered from versions/" % (content if not content.is_empty() else "(empty file)"))
	_write(pointer, "{\"version\": \"0.6.0\", \"previous\": \"../../Godot\"}".to_utf8_buffer())
	check(installer.installed_version() == "0.6.0" and installer.previous_version() == "" and installer.rollback().contains("no previous"),
			"a previous that is not a version is dropped, never used as a path")
	_write(pointer, good)

	# The journal.
	var state := root.path_join("state.json")
	_write(root.path_join("staging/junk/file.bin"), _filled(10))
	_write(root.path_join("downloads/junk.zip.part"), _filled(10))
	_write(state, "{\"phase\": \"stag".to_utf8_buffer())
	notes = _installer(root, kit).recover()
	check(notes.size() == 1 and _clean(root) and installer.journal()["phase"] == "idle" and installer.installed_version() == "0.6.0",
			"cut-off state.json: staging and downloads wiped, journal back to idle, install untouched, one note", str(notes))
	for content: String in ["{\"phase\": \"installed\", \"target\": \"../../Godot\", \"file\": \"x.zip\"}",
			"{\"phase\": \"installed\", \"target\": \"0.7.0\", \"file\": \"../../Godot/x.zip\"}",
			"{\"phase\": \"flying\"}", "{\"phase\": \"staged\"}", "42"]:
		_write(state, content.to_utf8_buffer())
		notes = _installer(root, kit).recover()
		check(notes.size() == 1 and installer.journal()["phase"] == "idle" and installer.installed_version() == "0.6.0",
				"state.json = %s: treated as unreadable" % content, str(notes))
	DirAccess.remove_absolute(state)
	check(_installer(root, kit).recover().is_empty() and installer.journal()["phase"] == "idle", "state.json missing: idle, nothing to report")
	_write(state, JSON.stringify({"phase": "switched", "target": "0.6.0", "file": "a.zip", "sha256": "", "size": 1}).to_utf8_buffer())
	DirAccess.rename_absolute(state, state + ".tmp")
	check(installer.journal()["phase"] == "switched", "state.json missing, complete .tmp beside it: the .tmp is read")
	_installer(root, kit).recover()
	check(installer.journal()["phase"] == "idle" and not FileAccess.file_exists(state + ".tmp"), "and recover() acts on it")

	for content: String in ["", "{", "{\"pid\": \"12\"}", "{\"pid\": -4}", "{\"pid\": 1.5}", "[1]"]:
		_write(root.path_join("run.json"), content.to_utf8_buffer())
		if installer.is_game_running():
			check(false, "run.json = %s reads as a running game" % content)
	check(true, "corrupt run.json (6 variants): no game counts as running, no crash")
	_write(root.path_join("run.json"), JSON.stringify({"pid": OS.get_process_id(), "version": "0.6.0"}).to_utf8_buffer())
	if OS.get_name() == "macOS":
		check(not installer.is_game_running(), "run.json naming a live pid that is not the game (this test): not running")
	else:
		skip("live pid that is not the game: the path check is macOS-only (tasklist on Windows is untested here)")
	_write(root.path_join("run.json"), JSON.stringify({"pid": 2147483600, "version": "0.6.0"}).to_utf8_buffer())
	check(not installer.is_game_running(), "run.json naming a pid that does not exist: not running")
	check(installer.installed_version() == "0.6.0" and _valid(installer, kit, "0.6.0") and _valid(installer, kit, "0.5.0"),
			"after all of it both versions are intact")
	_finish_scenario(root)


func _test_delete_safety() -> void:
	section("Deleting stays inside the root")
	var root := _new_root()
	var installer := Installer.new(root, WindowsAdapter.new())
	installer.prepare()
	var base := root.get_base_dir()
	print("  (the next engine errors are expected: refused deletions)")
	var refused := 0
	for path: String in [root, base, base.path_join("Godot"), root + "-other", root + "-other/keep.txt",
			root.path_join("versions/../../Godot"), root.path_join(".."), "/", "", "relative/path"]:
		if not installer._delete_tree(path):
			refused += 1
	check(refused == 10, "_delete_tree refuses the root itself, its parent, siblings, ../ paths, \"/\" and relative paths", "%d of 10" % refused)
	check(not installer._wipe_contents(root) and not installer._wipe_contents(base) and DirAccess.dir_exists_absolute(root.path_join("versions")),
			"_wipe_contents refuses the root itself and anything outside")
	if OS.get_name() == "Windows":
		skip("symlink handling: needs a Unix file system")
	else:
		var victim := root.path_join("versions/0.0.9")
		DirAccess.make_dir_recursive_absolute(victim.path_join("sub"))
		_write(victim.path_join("sub/.hidden"), _filled(4))
		OS.execute("/bin/ln", ["-s", base.path_join("Godot"), victim.path_join("link_to_dir")])
		OS.execute("/bin/ln", ["-s", base.path_join("Godot/app_userdata/The Old Days/settings.cfg"), victim.path_join("sub/link_to_file")])
		OS.execute("/bin/ln", ["-s", "nowhere", victim.path_join("broken_link")])
		check(installer._delete_tree(victim) and not DirAccess.dir_exists_absolute(victim),
				"a tree with hidden files and symlinks (to a directory, a file, nothing) is deleted completely")
		OS.execute("/bin/ln", ["-s", base.path_join("Godot"), root.path_join("staging/escape")])
		check(installer.recover().is_empty() and _tree(root.path_join("staging")).is_empty(),
				"a symlink in staging/ pointing at the player's data is removed by recover()")
	_finish_scenario(root)


func _test_game_running(kit: Kit) -> void:
	section("While the game is running (real process, macOS)")
	if not _mac_ready:
		skip("launch, is_game_running, refusals while running: need macOS with clang")
		return
	var root := _new_root()
	var installer := _installer(root, kit)
	_install(installer, kit, "0.5.0")
	_install(installer, kit, "0.6.0")
	check(not installer.is_game_running(), "nothing is running before the launch")
	var error := installer.launch_game(["120", "--extra-argument"])
	check(error.is_empty(), "launch_game() starts the current version", error)
	var run := _json(root.path_join("run.json"))
	var pid := int(run.get("pid", 0))
	check(pid > 0 and run.get("version") == "0.6.0", "run.json holds the pid and the version", str(run))
	var output: Array = []
	OS.execute("/bin/ps", ["-p", str(pid), "-o", "args="], output)
	var command := str(output[0]).strip_edges() if not output.is_empty() else ""
	check(command == root.path_join("versions/0.6.0/TheOldDays.app/Contents/MacOS/The Old Days") + " 120 --extra-argument",
			"that pid is the bundle's own executable from versions/0.6.0, with the arguments passed through", command)
	check(installer.is_game_running() and _installer(root, kit).is_game_running(),
			"is_game_running(): true, also from a new Installer (another launcher run)")
	check(installer.launch_game() == "The game is already running.", "a second launch is refused")

	error = _install(installer, kit, "0.7.0")
	check(error == Installer.GAME_RUNNING_ERROR and installer.installed_version() == "0.6.0"
			and not DirAccess.dir_exists_absolute(root.path_join("versions/0.7.0")) and _tree(root.path_join("staging")).is_empty(),
			"install() refuses with \"close the game first\"; nothing changed", error)
	check(installer.journal()["phase"] == "idle" and _tree(root.path_join("downloads")).size() == 1,
			"the journal is idle and the downloaded zip is kept for later")
	check(installer.rollback() == Installer.GAME_RUNNING_ERROR and installer.installed_version() == "0.6.0", "rollback() refuses too")
	DirAccess.make_dir_recursive_absolute(root.path_join("versions/0.1.0"))
	var notes := _installer(root, kit).recover()
	check(notes.is_empty() and DirAccess.dir_exists_absolute(root.path_join("versions/0.1.0")),
			"recover() while the game runs: pruning is skipped", str(notes))

	OS.kill(pid)
	check(_wait_until_stopped(installer), "after the game is killed is_game_running() turns false")
	_installer(root, kit).recover()
	check(not DirAccess.dir_exists_absolute(root.path_join("versions/0.1.0")), "the next recover() prunes the stray version")
	error = _install(installer, kit, "0.7.0")
	check(error.is_empty() and installer.installed_version() == "0.7.0" and installer.previous_version() == "0.6.0",
			"install() now goes through", error)
	check(installer.rollback().is_empty() and installer.installed_version() == "0.6.0", "and so does rollback()")

	# Reported, not judged: does anything this process downloads or unpacks
	# end up quarantined?
	var zip: String = kit.zip_for.call("0.7.0")
	installer.begin_download("0.7.0", zip.get_file(), FileHash.sha256(zip), 0)
	DirAccess.copy_absolute(zip, installer.download_path(zip.get_file()))
	var executable := root.path_join("versions/0.7.0/TheOldDays.app/Contents/MacOS/The Old Days")
	print("  [info] com.apple.quarantine on a zip written by this process: %s; on the executable ditto extracted from such a zip: %s" % [
			_quarantine(installer.download_path(zip.get_file())), _quarantine(executable)])
	var marked := _work.path_join("fixtures/quarantined.zip")
	DirAccess.copy_absolute(zip, marked)
	OS.execute("/usr/bin/xattr", ["-w", "com.apple.quarantine", "0081;00000000;Test;", marked])
	var marked_dest := _work.path_join("quarantined")
	var extract_error := MacosAdapter.new().extract(marked, marked_dest)
	var marked_executable := marked_dest.path_join("TheOldDays.app/Contents/MacOS/The Old Days")
	var marked_pid := OS.create_process(marked_executable, ["20"])
	OS.delay_msec(500)
	print("  [info] a zip that does carry com.apple.quarantine: extract -> \"%s\"; quarantine on the extracted executable: %s; validate -> \"%s\"; started directly it is %s after 0.5 s" % [
			extract_error, _quarantine(marked_executable), MacosAdapter.new().validate(marked_dest, "0.7.0"),
			"running" if _alive(marked_pid) else "NOT running"])
	OS.kill(marked_pid)
	_finish_scenario(root)


func _test_kill_mid_extraction() -> void:
	section("SIGKILL in the middle of an extraction (child Godot process, Windows adapter)")
	if OS.get_name() == "Windows":
		skip("kill test: uses ps and SIGKILL")
		return
	var kit := Kit.new()
	kit.name = "windows"
	kit.make_adapter = func() -> InstallAdapter: return WindowsAdapter.new()
	kit.zip_for = _windows_zip
	var root := _new_root()
	var installer := _installer(root, kit)
	_install(installer, kit, "0.5.0")
	var zip := _work.path_join("fixtures/TheOldDays-0.6.0-windows-x86_64-many.zip")
	var packer := ZIPPacker.new()
	packer.open(zip)
	packer.start_file("TheOldDays.exe")
	packer.write_file("MZ many".to_utf8_buffer())
	packer.close_file()
	var payload := _filled(KILL_FILE_BYTES)
	for i in KILL_FILE_COUNT:
		packer.start_file("files/f%05d.bin" % i)
		packer.write_file(payload)
		packer.close_file()
	packer.close()
	var sha := FileHash.sha256(zip)
	var size := FileAccess.get_file_as_bytes(zip).size()
	installer.begin_download("0.6.0", zip.get_file(), sha, size)
	var download := installer.download_path(zip.get_file())
	DirAccess.copy_absolute(zip, download)
	var pid := OS.create_process(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"),
			"--script", CHILD_SCRIPT, "--", root, download, "0.6.0", sha, str(size)])
	var staged := root.path_join("staging/0.6.0/files")
	var deadline := Time.get_ticks_msec() + 60000
	var seen := 0
	while Time.get_ticks_msec() < deadline:
		var dir := DirAccess.open(staged)
		seen = dir.get_files().size() if dir != null else 0
		if seen >= 200 or not _alive(pid):
			break
		OS.delay_msec(2)
	OS.kill(pid)
	while _alive(pid) and Time.get_ticks_msec() < deadline:
		OS.delay_msec(10)
	var left := _tree(staged).size()
	if left == 0 or left >= KILL_FILE_COUNT:
		skip("the child was not caught mid-extraction (%d of %d files written): covered by fail_at only" % [left, KILL_FILE_COUNT])
	else:
		check(true, "the child was killed with %d of %d files extracted" % [left, KILL_FILE_COUNT])
		check(_json(root.path_join("state.json"))["phase"] == "verified" and installer.installed_version() == "0.5.0",
				"the journal it left says \"verified\"; 0.5.0 is still current")
		var notes := _installer(root, kit).recover()
		check(notes.size() == 1 and _tree(root.path_join("staging")).is_empty() and installer.installed_version() == "0.5.0"
				and _valid(installer, kit, "0.5.0") and installer.journal()["phase"] == "idle",
				"recover(): staging emptied, 0.5.0 current and valid, journal idle", str(notes))
		check(_installer(root, kit).recover().is_empty(), "recover() again reports nothing")
		var error := installer.install(download, "0.6.0", sha, size)
		check(error.is_empty() and installer.installed_version() == "0.6.0" and installer.previous_version() == "0.5.0"
				and _tree(root.path_join("versions/0.6.0/files")).size() == KILL_FILE_COUNT,
				"the kept zip then installs completely (%d files)" % KILL_FILE_COUNT, error)
	_finish_scenario(root)


# --- Scenario helpers ---------------------------------------------------------

## A new install root (not created yet) with fake player data beside it.
func _new_root() -> String:
	_scenario += 1
	var base := _work.path_join("roots/%02d" % _scenario)
	var root := base.path_join("TheOldDays")
	_write(base.path_join("Godot/app_userdata/The Old Days/settings.cfg"), "[audio]\nvolume=0.5\n".to_utf8_buffer())
	_write(base.path_join("Godot/app_userdata/The Old Days/saves/slot1.sav"), _filled(2000))
	_write(base.path_join("Godot/app_userdata/The Old Days/.hidden"), _filled(5))
	# Same prefix as the root: catches a begins_with without the slash.
	_write(root + "-other/keep.txt", "keep".to_utf8_buffer())
	_write(base.path_join("versions/0.6.0/decoy.txt"), "decoy".to_utf8_buffer())
	_player_data[root] = _fingerprint(base, root)
	return root


## Checks that nothing beside the root changed, and that the root holds only
## what the contract lists.
func _finish_scenario(root: String) -> void:
	var base := root.get_base_dir()
	check(_fingerprint(base, root) == _player_data[root],
			"player data next to the root (%d files, a look-alike directory) is untouched" % _player_data[root].size())
	var allowed: Array[String] = [".olddays-install", "launcher.lock", "versions", "staging", "downloads", "cache",
			"current.json", "state.json", "run.json"]
	var stray := PackedStringArray()
	for entry in _tree(root, 1):
		if not entry.trim_suffix("/") in allowed:
			stray.append(entry)
	check(stray.is_empty() and _tree(base, 1) == PackedStringArray(["Godot/", "TheOldDays-other/", "TheOldDays/", "versions/"]),
			"the root holds only the contract's files and nothing new appeared beside it", str(stray) + str(_tree(base, 1)))


func _installer(root: String, kit: Kit) -> Installer:
	var installer := Installer.new(root, kit.make_adapter.call())
	installer.prepare()
	return installer


## What the downloader does, then install(): returns install()'s result.
func _install(installer: Installer, kit: Kit, version: String) -> String:
	return _install_zip(installer, kit.zip_for.call(version), version)


func _install_zip(installer: Installer, zip: String, version: String) -> String:
	var name := zip.get_file()
	var sha := FileHash.sha256(zip)
	var size := FileAccess.get_file_as_bytes(zip).size()
	installer.begin_download(version, name, sha, size)
	if installer.fail_at == "downloading":
		return "injected failure at downloading"
	var path := installer.download_path(name)
	DirAccess.copy_absolute(zip, path + ".part")
	DirAccess.rename_absolute(path + ".part", path)
	return installer.install(path, version, sha, size)


func _valid(installer: Installer, kit: Kit, version: String) -> bool:
	var adapter: InstallAdapter = kit.make_adapter.call()
	return adapter.validate(installer.version_dir(version), version).is_empty()


## staging/ and downloads/ are empty.
func _clean(root: String) -> bool:
	return _tree(root.path_join("staging")).is_empty() and _tree(root.path_join("downloads")).is_empty()


func _stop_game(installer: Installer) -> void:
	var run := _json(installer.root().path_join("run.json"))
	if run.has("pid"):
		OS.kill(int(run["pid"]))
	_wait_until_stopped(installer)


func _wait_until_stopped(installer: Installer) -> bool:
	var deadline := Time.get_ticks_msec() + 10000
	while installer.is_game_running() and Time.get_ticks_msec() < deadline:
		OS.delay_msec(50)
	return not installer.is_game_running()


func _alive(pid: int) -> bool:
	var output: Array = []
	if OS.execute("/bin/ps", ["-p", str(pid), "-o", "stat="], output) != 0 or output.is_empty():
		return false
	var state := str(output[0]).strip_edges()
	return not state.is_empty() and not state.begins_with("Z")


func _quarantine(path: String) -> String:
	var output: Array = []
	if OS.execute("/usr/bin/xattr", ["-p", "com.apple.quarantine", path], output) != 0:
		return "none"
	return "\"%s\"" % str(output[0]).strip_edges()


# --- Fixtures -----------------------------------------------------------------

## A Windows package as the release tooling would make it: the exe at the
## top, nested data, an empty directory.
## A Linux package: a 64-bit x86_64 ELF header (the rest is filler; nothing
## starts it), the voice library beside it, and nested data.
func _linux_zip(version: String) -> String:
	var path := _work.path_join("fixtures/TheOldDays-%s-linux-x86_64.zip" % version)
	if _zips.has(path):
		return path
	var exe := PackedByteArray([0x7F, 0x45, 0x4C, 0x46, 2, 1, 1])
	exe.resize(64)
	exe.encode_u16(18, 0x3E)
	exe.append_array(("fake executable for version %s" % version).to_utf8_buffer())
	var packer := ZIPPacker.new()
	packer.open(path)
	packer.start_file(LauncherConfig.LINUX_EXE_NAME)
	packer.write_file(exe)
	packer.close_file()
	packer.start_file("libtwovoip.linux.template_release.x86_64.so")
	packer.write_file("voice library".to_utf8_buffer())
	packer.close_file()
	packer.start_file("data/pack.bin")
	packer.write_file(_filled(70000))
	packer.close_file()
	packer.close()
	_zips[path] = true
	return path


func _windows_zip(version: String) -> String:
	var path := _work.path_join("fixtures/TheOldDays-%s-windows-x86_64.zip" % version)
	if _zips.has(path):
		return path
	var packer := ZIPPacker.new()
	packer.open(path)
	var files := {
		"TheOldDays.exe": "MZ fake executable for version %s" % version,
		"data/readme.txt": "The Old Days %s" % version,
		"data/nested/deep/notes.txt": "notes for %s" % version,
	}
	for entry: String in files:
		packer.start_file(entry)
		packer.write_file(str(files[entry]).to_utf8_buffer())
		packer.close_file()
	packer.start_file("data/pack.bin")
	packer.write_file(_filled(70000))
	packer.close_file()
	packer.start_file("empty_dir/")
	packer.close_file()
	packer.close()
	_zips[path] = true
	return path


## A macOS package from make_fixture_app.sh, "" if it cannot be built here.
func _mac_zip(version: String, arch: String, environment: Array) -> String:
	var key := "%s-%s-%s" % [version, arch, "-".join(environment)]
	if _zips.has(key):
		return _zips[key]
	var out := _work.path_join("fixtures/mac-%s" % key.validate_filename().replace("=", "_"))
	DirAccess.make_dir_recursive_absolute(out)
	var arguments: Array = environment.duplicate()
	arguments.append_array(["/bin/bash", ProjectSettings.globalize_path(FIXTURE_SCRIPT), out, version, arch])
	var output: Array = []
	var code := OS.execute("/usr/bin/env", arguments, output, true)
	var zip := out.path_join("TheOldDays-%s-macos-%s.zip" % [version, arch])
	if code != 0 or not FileAccess.file_exists(zip):
		print("  (fixture %s could not be built, exit %d: %s)" % [key, code, str(output).left(300)])
		zip = ""
	_zips[key] = zip
	return zip


## Writes a zip byte by byte (stored, no compression). Each entry:
## {"name", "data"} plus optionally "mode" (Unix mode, default a regular
## file), "local_name" (a different name in the local header) and "nul"
## (replace the 0x01 in "raw_name" by a NUL byte).
func _raw_zip(path: String, entries: Array) -> void:
	var body := StreamPeerBuffer.new()
	var directory := StreamPeerBuffer.new()
	for entry: Dictionary in entries:
		var name: PackedByteArray = str(entry.get("raw_name", entry["name"])).to_utf8_buffer()
		if entry.get("nul", false):
			name[name.find(1)] = 0
		var local_name: PackedByteArray = str(entry["local_name"]).to_utf8_buffer() if entry.has("local_name") else name
		var data: PackedByteArray = entry["data"]
		var crc := _crc32(data)
		var offset := body.get_position()
		body.put_u32(ZipIndex.LOCAL_SIGNATURE)
		for value: int in [20, 0, 0, 0, 0x21]:
			body.put_u16(value)
		for value: int in [crc, data.size(), data.size()]:
			body.put_u32(value)
		body.put_u16(local_name.size())
		body.put_u16(0)
		body.put_data(local_name)
		if not data.is_empty():
			body.put_data(data)
		directory.put_u32(ZipIndex.CENTRAL_SIGNATURE)
		for value: int in [(ZipIndex.HOST_UNIX << 8) | 20, 20, 0, 0, 0, 0x21]:
			directory.put_u16(value)
		for value: int in [crc, data.size(), data.size()]:
			directory.put_u32(value)
		for value: int in [name.size(), 0, 0, 0, 0]:
			directory.put_u16(value)
		directory.put_u32(int(entry.get("mode", FILE_MODE)) << 16)
		directory.put_u32(offset)
		directory.put_data(name)
	var directory_offset := body.get_position()
	body.put_data(directory.data_array)
	body.put_u32(ZipIndex.EOCD_SIGNATURE)
	for value: int in [0, 0, entries.size(), entries.size()]:
		body.put_u16(value)
	body.put_u32(directory.data_array.size())
	body.put_u32(directory_offset)
	body.put_u16(0)
	_write(path, body.data_array)


func _crc32(data: PackedByteArray) -> int:
	var crc := 0xFFFFFFFF
	for byte in data:
		crc ^= byte
		for i in 8:
			crc = (crc >> 1) ^ (0xEDB88320 if crc & 1 else 0)
	return crc ^ 0xFFFFFFFF


## Deterministic bytes that do not compress to nothing.
func _filled(size: int) -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(size)
	var value := 12345
	for i in size:
		value = (value * 1103515245 + 12345) & 0x7FFFFFFF
		data[i] = (value >> 16) & 0xFF
	return data


func _write(path: String, data: PackedByteArray) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		print("  [FAIL] test setup: cannot write %s" % path)
		failures += 1
		return
	if not data.is_empty():
		file.store_buffer(data)
	file.close()


func _json(path: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(path)) != OK or not json.data is Dictionary:
		return {}
	return json.data


## Sorted relative paths under [param dir] (directories end with "/"),
## hidden files included, symlinks listed but never followed. [param depth]
## limits how deep (0 = all).
func _tree(dir_path: String, depth: int = 0, prefix: String = "") -> PackedStringArray:
	var found := PackedStringArray()
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return found
	dir.include_hidden = true
	for entry in dir.get_files():
		found.append(prefix + entry)
	for entry in dir.get_directories():
		if dir.is_link(entry):
			found.append(prefix + entry)
			continue
		found.append(prefix + entry + "/")
		if depth != 1:
			found.append_array(_tree(dir_path.path_join(entry), maxi(depth - 1, 0), prefix + entry + "/"))
	found.sort()
	return found


## Everything under the root, and the two files that say what is installed.
func _snapshot(root: String) -> Array:
	return [_tree(root), FileAccess.get_file_as_string(root.path_join("current.json")),
			FileAccess.get_file_as_string(root.path_join("state.json"))]


## path -> sha256 of every file under [param base] that is not in [param root].
func _fingerprint(base: String, root: String) -> Dictionary:
	var prints := {}
	for entry in _tree(base):
		var path := base.path_join(entry)
		if entry.ends_with("/") or InstallAdapter.is_inside(path, root):
			continue
		prints[entry] = FileHash.sha256(path)
	return prints


func _sorted(names: Array) -> PackedStringArray:
	var sorted := PackedStringArray(names)
	sorted.sort()
	return sorted


func _anything_named(fragment: String) -> bool:
	for entry in _tree(_work):
		if entry.get_file().contains(fragment) and not entry.begins_with("fixtures/"):
			print("    found: %s" % entry)
			return true
	return false
