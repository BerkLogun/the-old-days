class_name Installer
extends RefCounted
## The install side of the launcher: owns everything under the install root
## (docs/UPDATE_SYSTEM.md, "Install layout" and "Update transaction").
##
##   <root>/current.json   which version is the game ({"version", "previous"})
##   <root>/state.json     the update journal
##   <root>/run.json       the last game started from here ({"pid", "version"})
##   <root>/versions/<v>/  one directory per installed version, side by side
##   <root>/staging/<v>/   where a package is unpacked and validated
##   <root>/downloads/     package zips and .part files
##
## An update never writes into a version that might be running. It unpacks
## next to it, validates, moves the result into versions/ (one directory
## rename) and then switches current.json (one file rename). Whatever happens
## before that last rename, the old version is still the game.
##
## Threading: [method install] is meant to run on a worker thread. Nothing in
## this class touches nodes or the scene tree, and [signal phase_changed] is
## emitted on whichever thread made the change: connect it with
## CONNECT_DEFERRED from UI code. Do not call two mutating methods at once.
##
## How the JSON files survive a crash:
## - Each is written to <name>.tmp, closed, and renamed over the old file.
##   On macOS that rename is atomic. Godot's Windows rename deletes an
##   existing target first, so there the file can be missing for a moment
##   with a complete .tmp beside it.
## - Reading therefore accepts the .tmp when the file itself is missing or
##   unreadable, and [method recover] promotes it. A .tmp is only ever
##   complete or unparseable (a cut-off JSON object does not parse), and
##   recover() deletes any .tmp left next to a good file, so a stale one from
##   an older crash can never be picked up later.
## - current.json gone with no usable .tmp (deleted, disk damage): recover()
##   scans versions/ and adopts the highest version that validates, with the
##   next one as previous. Known ceiling: if the player had rolled back
##   before the pointer was lost, the scan picks the newer version again.
## - state.json unreadable: staging/ and downloads/ are wiped and the journal
##   restarts at idle. Nothing in versions/ that the pointer names is touched.
## - run.json unreadable: treated as "no game running". Because versions sit
##   side by side that is harmless: at worst a prune fails on Windows and is
##   retried on the next start.
##
## Every path this class deletes or writes is built from the root plus names
## it has validated (versions must be N.N.N, download names plain file
## names), and the delete helper refuses anything not strictly inside the
## root. User data (the game's user://) is outside the root and is never
## computed here.

## Emitted after the journal moved to [param phase] ("idle", "downloading",
## "verified", "staged", "installed", "switched"). May come from a worker thread.
signal phase_changed(phase: String)

enum Source {
	FILE,     ## read from the file itself
	TMP,      ## the file was missing or unreadable; its .tmp was complete
	MISSING,  ## neither exists
	CORRUPT,  ## the file exists and cannot be used, and there is no good .tmp
}

const CURRENT_FILE := "current.json"
const STATE_FILE := "state.json"
const RUN_FILE := "run.json"
const LOCK_FILE := "launcher.lock"
## Marks a folder as an install root this launcher created.
const MARKER_FILE := ".olddays-install"
const PHASE_IDLE := "idle"
const PHASE_DOWNLOADING := "downloading"
const PHASE_VERIFIED := "verified"
const PHASE_STAGED := "staged"
const PHASE_INSTALLED := "installed"
const PHASE_SWITCHED := "switched"
const PHASES: Array[String] = [PHASE_IDLE, PHASE_DOWNLOADING, PHASE_VERIFIED, PHASE_STAGED,
		PHASE_INSTALLED, PHASE_SWITCHED]
const SUBDIRS: Array[String] = ["versions", "staging", "downloads", "cache"]
## Free space needed before a download, as a multiple of the package size:
## the zip, the unpacked copy, and some slack (the contract's 2.5 x rule).
const FREE_SPACE_FACTOR := 2.5
const MOVE_ATTEMPTS := 5
const MOVE_RETRY_MSEC := 250
const GAME_RUNNING_ERROR := "The game is still running. Close the game first."
const INJECTED_FAILURE := "injected failure at %s"

## Test hook. After the journal entry for this phase is written, the running
## operation returns "injected failure at <phase>" and does nothing else: no
## cleanup, exactly as if the process had been killed at that point.
var fail_at := ""
## Test hook: when >= 0, [method check_disk_space] uses this as the free
## space in bytes instead of asking the file system.
var free_space_override := -1

var _root: String
var _adapter: InstallAdapter
var _sha256_pattern := RegEx.create_from_string("^[0-9a-f]{64}$")


## The adapter for the machine this runs on. Platforms with no builds get the
## Windows one (pure Godot code), but LauncherConfig.platform_key() is "" there
## and the launcher never gets as far as installing.
static func default_adapter() -> InstallAdapter:
	match OS.get_name():
		"macOS":
			return MacosAdapter.new()
		"Linux":
			return LinuxAdapter.new()
	return WindowsAdapter.new()


func _init(root: String, adapter: InstallAdapter) -> void:
	_root = root.replace("\\", "/").simplify_path().trim_suffix("/")
	_adapter = adapter


# --- Setup and queries --------------------------------------------------------

## Creates the root and its subdirectories. "" or an error for the player.
func prepare() -> String:
	var hint := "Set the OLDDAYS_INSTALL_ROOT environment variable to a folder you can write to."
	if not _root.is_absolute_path() or _root.get_base_dir() == _root:
		return "\"%s\" is not a usable install folder. %s" % [_root, hint]
	var failure := "Cannot create or write to the install folder \"%s\". %s" % [_root, hint]
	# The launcher empties and prunes folders under its root, so the root must
	# be its own: never adopt a folder that already holds something else (an
	# override pointing at a home folder would otherwise lose "Downloads").
	var marker := _root.path_join(MARKER_FILE)
	var existing := DirAccess.open(_root)
	if existing != null and not FileAccess.file_exists(marker):
		existing.include_hidden = true
		if not (existing.get_files() + existing.get_directories()).is_empty():
			return "The install folder \"%s\" already holds other files. Choose an empty or new folder for OLDDAYS_INSTALL_ROOT." % _root
	for subdir in SUBDIRS:
		if DirAccess.make_dir_recursive_absolute(_root.path_join(subdir)) != OK:
			return failure
	# make_dir succeeds on a directory that already exists but is read-only.
	var probe := _root.path_join("write_test.tmp")
	var file := FileAccess.open(probe, FileAccess.WRITE)
	if file == null or not file.store_string("ok"):
		return failure
	file.close()
	DirAccess.remove_absolute(probe)
	if not FileAccess.file_exists(marker):
		var mark := FileAccess.open(marker, FileAccess.WRITE)
		if mark == null:
			return failure
		mark.store_string("The Old Days launcher installs the game in this folder.\n")
		mark.close()
	return ""


## Claims the root for this launcher process. False if another launcher
## that is still running holds it: two at once would wipe each other's
## staging and append to the same download.
## ponytail: a pid file, not an OS lock (Godot has none). Two launchers
## started within the same few milliseconds can both get it, and a stale pid
## reused by another program reads as "already open" until that one exits.
func acquire_lock() -> bool:
	var path := _root.path_join(LOCK_FILE)
	var holder := FileAccess.get_file_as_string(path).strip_edges()
	if holder.is_valid_int() and int(holder) != OS.get_process_id() and _is_pid_alive(holder):
		return false
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(str(OS.get_process_id()))
		file.close()
	return true


func release_lock() -> void:
	var path := _root.path_join(LOCK_FILE)
	if FileAccess.get_file_as_string(path).strip_edges() == str(OS.get_process_id()):
		DirAccess.remove_absolute(path)


func _is_pid_alive(pid: String) -> bool:
	var output: Array = []
	if OS.get_name() == "Windows":
		return OS.execute("tasklist", ["/FI", "PID eq " + pid, "/NH", "/FO", "CSV"], output) == 0 \
				and not output.is_empty() and str(output[0]).contains("\"%s\"" % pid)
	if OS.get_name() == "Linux":
		# procps (ps) is missing from minimal installs; /proc never is.
		return DirAccess.dir_exists_absolute("/proc/" + pid)
	return OS.execute("/bin/ps", ["-p", pid], output) == 0


func root() -> String:
	return _root


## The version current.json points at, "" if nothing is installed.
func installed_version() -> String:
	return _load(CURRENT_FILE, _normal_pointer).data.get("version", "")


## The version kept for rollback, "" if none.
func previous_version() -> String:
	return _load(CURRENT_FILE, _normal_pointer).data.get("previous", "")


## The directory of an installed version (whether or not it exists), "" for
## a string that is not a version.
func version_dir(version: String) -> String:
	if not is_version(version):
		return ""
	return _root.path_join("versions").path_join(version)


## The journal as last written: "phase", and "target", "file", "sha256",
## "size" of the package it is about (empty/0 when idle with nothing kept).
func journal() -> Dictionary:
	var loaded := _load(STATE_FILE, _normal_journal)
	return loaded.data if not loaded.data.is_empty() else _journal_entry(PHASE_IDLE, {})


## <root>/downloads/<file_name>; "" if that is not a plain file name.
func download_path(file_name: String) -> String:
	if not is_file_name(file_name):
		push_error("Installer: \"%s\" is not a plain file name" % file_name.c_escape())
		return ""
	return _root.path_join("downloads").path_join(file_name)


## "" if a package of [param package_size] bytes may be downloaded and
## installed, else "not enough disk space ...".
func check_disk_space(package_size: int) -> String:
	var free := free_space_override
	if free < 0:
		# The root may not exist yet: ask its nearest existing ancestor.
		var path := _root
		while not DirAccess.dir_exists_absolute(path) and path.get_base_dir() != path:
			path = path.get_base_dir()
		var dir := DirAccess.open(path)
		if dir == null:
			return ""  # Cannot tell; the download or extraction will say.
		free = dir.get_space_left()
	var needed := ceili(package_size * FREE_SPACE_FACTOR)
	if free >= needed:
		return ""
	return "not enough disk space: %s free, %s needed in %s" % [
			String.humanize_size(free), String.humanize_size(needed), _root]


## True while the game last started by [method launch_game] (this run of the
## launcher or an earlier one) is alive.
##
## OS.is_process_running cannot answer this: in Godot 4.7.2 on macOS it only
## knows child processes of the current process (anything else logs an error
## and returns false), and on Windows only pids it created itself. So:
## - macOS: `/bin/ps -p <pid> -o comm=` prints the executable's path. Alive
##   and running a file under <root>/versions/ means it is the game.
## - Windows: `tasklist /FI "PID eq <pid>"` must list TheOldDays.exe.
## - Linux: alive and its argv[0] or /proc/<pid>/exe under <root>/versions/
##   (see linux_process_is_game).
## - elsewhere: `kill -0`.
## Ceiling: a pid reused by another copy of the game (Windows: any process
## called TheOldDays.exe; macOS and Linux: any binary under this root) reads
## as "still running" until that one exits. A root given by a different but
## equivalent path in a later launcher run reads as "not running" on macOS,
## which the side-by-side layout makes harmless.
func is_game_running() -> bool:
	var run := _load(RUN_FILE, _normal_run).data
	if run.is_empty():
		return false
	var pid := str(run["pid"])
	var output: Array = []
	match OS.get_name():
		"macOS":
			if OS.execute("/bin/ps", ["-p", pid, "-o", "comm="], output) != 0 or output.is_empty():
				return false
			return InstallAdapter.is_inside(str(output[0]).strip_edges(), _root.path_join("versions"))
		"Windows":
			if OS.execute("tasklist", ["/FI", "PID eq " + pid, "/NH", "/FO", "CSV"], output) != 0 \
					or output.is_empty():
				return false
			return tasklist_shows_game(str(output[0]), run["pid"])
		"Linux":
			return linux_process_is_game(pid, _root.path_join("versions"))
	return OS.execute("/bin/kill", ["-0", pid], output, true) == 0


## True if the Linux process [param pid] is alive and runs an executable under
## [param versions_dir]. Two witnesses, either is enough:
## - /proc/<pid>/cmdline: argv[0], the absolute path launch_game passed, as
##   given (unresolved, like the root). Under an x86_64 emulator (Rosetta in
##   Docker on a Mac, box64 or FEX on ARM Linux) this is the only one that
##   names the game.
## - /proc/<pid>/exe: the executable's resolved path, so the root is resolved
##   the same way; covers a root under a linked folder.
static func linux_process_is_game(pid: String, versions_dir: String) -> bool:
	var proc := DirAccess.open("/proc/" + pid)
	if proc == null:
		return false
	# /proc files report a length of 0: read up to a limit, not get_length().
	var cmdline := FileAccess.open("/proc/%s/cmdline" % pid, FileAccess.READ)
	if cmdline != null:
		var bytes := cmdline.get_buffer(4096)
		var end := bytes.find(0)  # NUL-separated arguments
		var argv0 := (bytes.slice(0, end) if end >= 0 else bytes).get_string_from_utf8()
		if InstallAdapter.is_inside(argv0, versions_dir):
			return true
	if proc.is_link("exe"):
		var resolved := DirAccess.open(versions_dir)
		var versions := resolved.get_current_dir() if resolved != null else versions_dir
		return InstallAdapter.is_inside(proc.read_link("exe"), versions)
	return false


## True if `tasklist /NH /FO CSV` output has a row for [param pid] whose
## image is the game's exe. A pid that is gone gives an "INFO: ..." line.
static func tasklist_shows_game(output: String, pid: int) -> bool:
	for line in output.split("\n"):
		var cells := line.strip_edges().split("\",\"")
		if cells.size() >= 2 and cells[1].strip_edges() == str(pid) \
				and cells[0].trim_prefix("\"").to_lower() == LauncherConfig.WINDOWS_EXE_NAME.to_lower():
			return true
	return false


static func is_version(text: String) -> bool:
	var parts := text.split(".")
	if parts.size() != 3:
		return false
	for part in parts:
		if part.is_empty() or part.length() > 9 or not part.is_valid_int() \
				or part.begins_with("-") or part.begins_with("+"):
			return false
	return true


## Negative, zero or positive as [param a] is older than, equal to or newer
## than [param b]. Both must be versions.
static func compare_versions(a: String, b: String) -> int:
	var left := a.split(".")
	var right := b.split(".")
	for i in 3:
		var difference := left[i].to_int() - right[i].to_int()
		if difference != 0:
			return difference
	return 0


## A name that is safe as one path component under downloads/.
static func is_file_name(text: String) -> bool:
	return text.length() <= 200 and not text.contains("/") \
			and InstallAdapter.check_entry_path(text).is_empty()


# --- Download bookkeeping -----------------------------------------------------

## Records that [param file_name] is about to be downloaded (journal ->
## downloading). Keeps <file_name> and <file_name>.part only if the journal
## already described the same file with the same sha256 (a resumable
## download, or a finished one that an interrupted install left behind);
## everything else in downloads/ is deleted.
func begin_download(target: String, file_name: String, sha256: String, size: int) -> void:
	if not is_version(target) or not is_file_name(file_name):
		push_error("Installer.begin_download: bad target \"%s\" or file name \"%s\"" % [
				target.c_escape(), file_name.c_escape()])
		return
	var package := {"target": target, "file": file_name, "sha256": sha256.to_lower(), "size": size}
	var before := journal()
	var keep: PackedStringArray = []
	if before["file"] == file_name and before["sha256"] == package["sha256"]:
		keep = [file_name, file_name + ".part"]
	_wipe_contents(_root.path_join("downloads"), keep)
	_write_journal(PHASE_DOWNLOADING, package)


# --- Install ------------------------------------------------------------------

## Installs the downloaded package [param zip_path] as [param version] and
## makes it current: verified -> staged -> installed -> switched -> idle.
## Returns "" or the error; after an error the old version is still current
## and untouched, staging is empty and the journal is idle.
func install(zip_path: String, version: String, sha256: String, size: int) -> String:
	if not is_version(version):
		return "\"%s\" is not a version" % version.c_escape()
	var package := {"target": version, "file": zip_path.get_file(), "sha256": sha256.to_lower(), "size": size}
	var in_downloads := InstallAdapter.is_inside(zip_path, _root.path_join("downloads"))
	if not is_file_name(package["file"]):
		return "\"%s\" is not a usable package file name" % zip_path.get_file().c_escape()
	if is_game_running():
		return _fail(GAME_RUNNING_ERROR, package)

	var pointer := _load(CURRENT_FILE, _normal_pointer).data
	if pointer.get("version", "") == version:
		if _adapter.validate(version_dir(version), version).is_empty():
			# Already installed: nothing to do but tidy up.
			_finish_switch()
			return ""
		# Current is damaged and this is its reinstall: drop the pointer to it
		# first (rolling back if possible), exactly as recover() would.
		_repair_pointer(PackedStringArray())
		pointer = _load(CURRENT_FILE, _normal_pointer).data

	# 1. The zip again, whatever the downloader said: it may have sat on disk
	# since an earlier run.
	var zip := FileAccess.open(zip_path, FileAccess.READ)
	if zip == null:
		return _fail("The package file is missing: %s" % zip_path, {})
	var length := zip.get_length()
	zip.close()
	var problem := ""
	if length != size:
		problem = "The package is %d bytes, expected %d." % [length, size]
	elif FileHash.sha256(zip_path) != package["sha256"]:
		problem = "The package's checksum does not match."
	if not problem.is_empty():
		if in_downloads:
			_delete_tree(zip_path)
		return _fail(problem + " It was not installed.", {})
	if not _write_journal(PHASE_VERIFIED, package):
		return _fail(_journal_error(), package)
	if fail_at == PHASE_VERIFIED:
		return INJECTED_FAILURE % fail_at

	# 2. Unpack and validate in staging.
	var staging := _root.path_join("staging")
	var staged := staging.path_join(version)
	if not _wipe_contents(staging):
		return _fail("Cannot clear %s." % staging, package)
	var error := _adapter.extract(zip_path, staged)
	if error.is_empty():
		error = _adapter.validate(staged, version)
		if not error.is_empty():
			error = "The package is not a usable game: " + error
	if not error.is_empty():
		return _fail(error, package)
	if not _write_journal(PHASE_STAGED, package):
		return _fail(_journal_error(), package)
	if fail_at == PHASE_STAGED:
		return INJECTED_FAILURE % fail_at

	# 3. Into versions/: one rename on one volume. A leftover directory of the
	# same version (an earlier attempt, or the previous version being
	# reinstalled) goes first; it is never the current one (handled above).
	var installed := version_dir(version)
	if pointer.get("previous", "") == version and _adapter.validate(installed, version).is_empty():
		# Going back to the rollback copy, and it is intact: use it as it is.
		# Deleting it first would leave no rollback if the move then failed.
		_delete_tree(staged)
	elif not _delete_tree(installed):
		return _fail("Cannot remove the old copy of version %s (is it in use?)." % version, package)
	elif not _move_directory(staged, installed):
		return _fail("Cannot move version %s into place." % version, package)
	if not _write_journal(PHASE_INSTALLED, package):
		_delete_tree(installed)
		return _fail(_journal_error(), package)
	if fail_at == PHASE_INSTALLED:
		return INJECTED_FAILURE % fail_at

	# 4. Switch. The game may have been started since the check at the top
	# (by another launcher window).
	if is_game_running():
		_delete_tree(installed)
		return _fail(GAME_RUNNING_ERROR, package)
	var previous: String = pointer.get("version", "")
	if not _write_json(CURRENT_FILE, {"version": version, "previous": previous}):
		if installed_version() != version:
			_delete_tree(installed)
			return _fail("Cannot write %s." % _root.path_join(CURRENT_FILE), package)
	# From here the new version is the game; a journal that cannot be written
	# changes nothing about that.
	_write_journal(PHASE_SWITCHED, package)
	if fail_at == PHASE_SWITCHED:
		return INJECTED_FAILURE % fail_at
	_finish_switch()
	return ""


## Points current at the previous version, which becomes the one to roll
## forward to. "" or why not.
func rollback() -> String:
	if is_game_running():
		return GAME_RUNNING_ERROR
	var pointer := _load(CURRENT_FILE, _normal_pointer).data
	var previous: String = pointer.get("previous", "")
	if previous.is_empty():
		return "There is no previous version to go back to."
	var error := _adapter.validate(version_dir(previous), previous)
	if not error.is_empty():
		return "The previous version %s is not usable: %s" % [previous, error]
	if not _write_json(CURRENT_FILE, {"version": previous, "previous": pointer["version"]}):
		return "Cannot write %s." % _root.path_join(CURRENT_FILE)
	return ""


## Validates the current version and starts it as its own process with
## [param arguments]. "" or the error. Refuses a second copy while the one
## in run.json is alive: run.json tracks one pid, and losing track of a
## running game would let an update prune under it.
##
## macOS starts the bundle's executable itself rather than `open`-ing the
## bundle, so the pid in run.json is the game's (with `open` it would be the
## pid of `open`, which exits at once). Windows and Linux start the
## executable, which loads the voice library lying next to it. The game
## inherits the launcher's working directory and environment
## (OS.create_process forks/CreateProcess with no directory change); a Godot
## game finds its data next to its own executable, so that does not matter.
## On macOS this makes the launcher the game's "responsible" process: the
## microphone prompt and permission are the launcher's, which is why the
## launcher's export preset carries the mic usage text and audio-input
## entitlement (without them voice chat silently records nothing).
func launch_game(arguments: PackedStringArray = []) -> String:
	var version := installed_version()
	if version.is_empty():
		return "The game is not installed."
	if is_game_running():
		return "The game is already running."
	var directory := version_dir(version)
	var error := _adapter.validate(directory, version)
	if not error.is_empty():
		return "The installed game (version %s) is damaged: %s" % [version, error]
	var executable := _adapter.executable_path(directory)
	var pid := OS.create_process(executable, arguments)
	if pid <= 0:
		return "Could not start %s." % executable
	if not _write_json(RUN_FILE, {"pid": pid, "version": version}):
		# The game runs; only the "is it running" check is blind until it exits.
		push_warning("Installer: could not write %s" % _root.path_join(RUN_FILE))
	return ""


# --- Recovery -----------------------------------------------------------------

## Brings the install root back to a consistent state after anything: a
## crash or kill at any point of an update, deleted or damaged files. Call it
## once at startup, before anything else reads the install. Returns notes for
## the player (empty when nothing had to be done). Running it again, or
## being killed inside it and running it again, ends in the same state.
##
## 1. current.json / state.json: promote a complete .tmp over a missing or
##    unreadable file (the Windows rename window).
## 2. The journal, by phase (the contract's table). `installed` whose target
##    is already current means the switch happened and only the journal
##    write was lost: handled as `switched`. A `downloading` journal stays as
##    it is (the .part is resumable); every other phase ends at idle, keeping
##    the package's name and hash while its zip is still in downloads/.
## 3. No pointer but versions on disk: adopt the highest one that validates.
## 4. Current fails validation: roll back to previous if that validates,
##    else drop the pointer (reinstall). Skipped while the game is running.
## 5. Prune versions that are neither current nor previous (not while the
##    game is running; a failure is retried next time).
func recover() -> PackedStringArray:
	var notes := PackedStringArray()
	if not DirAccess.dir_exists_absolute(_root):
		return notes

	var pointer := _load(CURRENT_FILE, _normal_pointer)
	if pointer.source == Source.TMP:
		_promote_tmp(CURRENT_FILE)
	var current: String = pointer.data.get("version", "")
	var previous: String = pointer.data.get("previous", "")

	var state := _load(STATE_FILE, _normal_journal)
	if state.source == Source.TMP:
		_promote_tmp(STATE_FILE)
	var entry := state.data
	var phase: String = entry.get("phase", "")
	var target: String = entry.get("target", "")
	var downloads := _root.path_join("downloads")
	# Staging is only ever a work area: whatever is in it is unfinished.
	_wipe_contents(_root.path_join("staging"))
	match phase:
		"":
			# No journal. Normal on a fresh root; otherwise nothing says what
			# the downloads are, so they go.
			_wipe_contents(downloads)
			if state.source == Source.CORRUPT:
				notes.append("The update journal was unreadable. Unfinished update files were removed.")
				_write_journal(PHASE_IDLE, {})
		PHASE_VERIFIED, PHASE_STAGED:
			if target != current and target != previous:
				_delete_tree(version_dir(target))
			notes.append("An interrupted update to version %s was cleaned up." % target)
			_write_journal(PHASE_IDLE, _kept_package(entry))
		PHASE_INSTALLED, PHASE_SWITCHED:
			if target == current:
				_wipe_contents(downloads)
				notes.append("The update to version %s was completed." % target)
				_write_journal(PHASE_IDLE, {})
			else:
				# installed: the pointer never switched. (switched with another
				# current only happens if current.json was replaced since.)
				_delete_tree(version_dir(target))
				notes.append("An interrupted update to version %s was cleaned up." % target)
				_write_journal(PHASE_IDLE, _kept_package(entry))

	if current.is_empty() and pointer.source != Source.FILE:
		_adopt_from_disk(pointer.source == Source.CORRUPT, notes)
	if not is_game_running():
		_repair_pointer(notes)
		_prune()
	for file_name: String in [CURRENT_FILE, STATE_FILE, RUN_FILE]:
		if FileAccess.file_exists(_root.path_join(file_name)):
			DirAccess.remove_absolute(_root.path_join(file_name + ".tmp"))
	return notes


## The pointer is gone: make the best valid version on disk current.
func _adopt_from_disk(was_corrupt: bool, notes: PackedStringArray) -> void:
	var valid: Array[String] = []
	for version in _versions_on_disk():
		if _adapter.validate(version_dir(version), version).is_empty():
			valid.append(version)
	valid.sort_custom(func(a: String, b: String) -> bool: return compare_versions(a, b) > 0)
	if valid.is_empty():
		if was_corrupt:
			DirAccess.remove_absolute(_root.path_join(CURRENT_FILE))
			notes.append("The install record was unreadable and no usable game was found. The game must be reinstalled.")
		return
	if _write_json(CURRENT_FILE, {"version": valid[0], "previous": valid[1] if valid.size() > 1 else ""}):
		notes.append("The install record was missing or unreadable. Version %s was found on disk and is used." % valid[0])


## If the current version does not validate: roll back to previous when that
## does (the broken one is then no longer referenced, and gets pruned), else
## remove the pointer so the launcher reinstalls.
func _repair_pointer(notes: PackedStringArray) -> void:
	var pointer := _load(CURRENT_FILE, _normal_pointer).data
	if pointer.is_empty():
		return
	var current: String = pointer["version"]
	var problem := _adapter.validate(version_dir(current), current)
	if problem.is_empty():
		return
	var previous: String = pointer["previous"]
	if not previous.is_empty() and _adapter.validate(version_dir(previous), previous).is_empty():
		if _write_json(CURRENT_FILE, {"version": previous, "previous": ""}):
			notes.append("Version %s is damaged (%s). Rolled back to version %s." % [current, problem, previous])
		return
	DirAccess.remove_absolute(_root.path_join(CURRENT_FILE))
	DirAccess.remove_absolute(_root.path_join(CURRENT_FILE + ".tmp"))
	notes.append("The installed game (version %s) is damaged (%s). It must be reinstalled." % [current, problem])


## After the pointer switched: the zip is no longer needed, old versions go.
func _finish_switch() -> void:
	_wipe_contents(_root.path_join("staging"))
	_wipe_contents(_root.path_join("downloads"))
	if not is_game_running():
		_prune()
	_write_journal(PHASE_IDLE, {})


## Deletes every version that is neither current nor previous. Callers check
## that no game is running. A directory that cannot be deleted (a locked
## file on Windows) stays for the next start.
func _prune() -> void:
	var pointer := _load(CURRENT_FILE, _normal_pointer)
	if pointer.source == Source.CORRUPT:
		return  # Nothing says what is in use; recover() sorts that out first.
	var keep: PackedStringArray = [pointer.data.get("version", ""), pointer.data.get("previous", "")]
	for version in _versions_on_disk():
		if not version in keep:
			_delete_tree(version_dir(version))


func _versions_on_disk() -> PackedStringArray:
	var found := PackedStringArray()
	var dir := DirAccess.open(_root.path_join("versions"))
	if dir != null:
		for entry in dir.get_directories():
			if is_version(entry) and not dir.is_link(entry):
				found.append(entry)
	return found


## Renames a directory within the root (one volume, so one atomic step).
## Retried for a second: on Windows a virus scanner that is still reading
## the files just extracted makes the first attempts fail.
func _move_directory(from: String, to: String) -> bool:
	for attempt in MOVE_ATTEMPTS:
		if DirAccess.rename_absolute(from, to) == OK:
			return true
		OS.delay_msec(MOVE_RETRY_MSEC)
	return false


## Ends a failed install: staging emptied, journal idle. [param package]
## (the journal's package fields) is remembered if its zip is still in
## downloads/, so a retry can reuse it.
func _fail(message: String, package: Dictionary) -> String:
	_wipe_contents(_root.path_join("staging"))
	_write_journal(PHASE_IDLE, _kept_package(package))
	return message


## [param package] if its zip or .part is still in downloads/, else {}.
func _kept_package(package: Dictionary) -> Dictionary:
	var file_name: String = package.get("file", "")
	if not is_file_name(file_name):
		return {}
	var path := _root.path_join("downloads").path_join(file_name)
	if FileAccess.file_exists(path) or FileAccess.file_exists(path + ".part"):
		return package
	return {}


func _journal_error() -> String:
	return "Cannot write %s." % _root.path_join(STATE_FILE)


# --- State files --------------------------------------------------------------

class Loaded:
	var source := Source.MISSING
	## The normalised content; empty unless source is FILE or TMP.
	var data := {}


func _journal_entry(phase: String, package: Dictionary) -> Dictionary:
	return {
		"phase": phase,
		"target": package.get("target", ""),
		"file": package.get("file", ""),
		"sha256": package.get("sha256", ""),
		"size": package.get("size", 0),
	}


func _write_journal(phase: String, package: Dictionary) -> bool:
	if not _write_json(STATE_FILE, _journal_entry(phase, package)):
		return false
	phase_changed.emit(phase)
	return true


## Writes <root>/<file_name> via <file_name>.tmp and a rename. There is no
## fsync in Godot's FileAccess: close() hands the data to the OS, which is
## enough against a killed process, not against a power cut (after which the
## file may be empty: unreadable, and handled as such).
func _write_json(file_name: String, data: Dictionary) -> bool:
	var path := _root.path_join(file_name)
	var tmp := path + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		return false
	var stored := file.store_string(JSON.stringify(data))
	file.close()
	if not stored:
		DirAccess.remove_absolute(tmp)
		return false
	if DirAccess.rename_absolute(tmp, path) == OK:
		return true
	# A rename that will not replace an existing file (Windows, depending on
	# the Godot version): remove the old one, then rename. If the process dies
	# between the two, the complete .tmp is what readers and recover() use.
	DirAccess.remove_absolute(path)
	return DirAccess.rename_absolute(tmp, path) == OK


func _promote_tmp(file_name: String) -> void:
	var path := _root.path_join(file_name)
	if DirAccess.rename_absolute(path + ".tmp", path) != OK:
		DirAccess.remove_absolute(path)
		DirAccess.rename_absolute(path + ".tmp", path)


## Reads a state file, falling back to its .tmp. [param normalise] turns the
## parsed JSON into a clean Dictionary, or {} if it is not usable.
func _load(file_name: String, normalise: Callable) -> Loaded:
	var loaded := Loaded.new()
	var path := _root.path_join(file_name)
	var exists := FileAccess.file_exists(path)
	if exists:
		loaded.data = normalise.call(_parse(path))
		if not loaded.data.is_empty():
			loaded.source = Source.FILE
			return loaded
	if FileAccess.file_exists(path + ".tmp"):
		loaded.data = normalise.call(_parse(path + ".tmp"))
		if not loaded.data.is_empty():
			loaded.source = Source.TMP
			return loaded
	loaded.source = Source.CORRUPT if exists else Source.MISSING
	return loaded


func _parse(path: String) -> Variant:
	var json := JSON.new()  # JSON.parse_string logs an error on bad input.
	if json.parse(FileAccess.get_file_as_string(path)) != OK:
		return null
	return json.data


## current.json. The version strings become directory names, so anything
## that is not N.N.N makes the whole file unusable (version) or is dropped
## (previous).
func _normal_pointer(parsed: Variant) -> Dictionary:
	if not parsed is Dictionary or not parsed.get("version") is String or not is_version(parsed["version"]):
		return {}
	var previous: Variant = parsed.get("previous")
	if not previous is String or not is_version(previous) or previous == parsed["version"]:
		previous = ""
	return {"version": parsed["version"], "previous": previous}


func _normal_journal(parsed: Variant) -> Dictionary:
	if not parsed is Dictionary or not parsed.get("phase") is String or not parsed["phase"] in PHASES:
		return {}
	var package := {}
	var target: Variant = parsed.get("target")
	var file_name: Variant = parsed.get("file")
	var sha256: Variant = parsed.get("sha256")
	var size: Variant = parsed.get("size")
	if target is String and is_version(target) and file_name is String and is_file_name(file_name):
		package = {
			"target": target,
			"file": file_name,
			"sha256": sha256 if sha256 is String and _sha256_pattern.search(sha256) != null else "",
			"size": int(size) if (size is float or size is int) and size >= 0 else 0,
		}
	elif parsed["phase"] != PHASE_IDLE:
		return {}  # An update in progress with no usable target: unreadable.
	return _journal_entry(parsed["phase"], package)


func _normal_run(parsed: Variant) -> Dictionary:
	if not parsed is Dictionary:
		return {}
	var pid: Variant = parsed.get("pid")
	if not (pid is float or pid is int) or pid < 1 or pid != floorf(pid) or pid > 0x7FFFFFFF:
		return {}
	var version: Variant = parsed.get("version")
	return {"pid": int(pid), "version": version if version is String else ""}


# --- Deleting -----------------------------------------------------------------

## Deletes [param path] and everything in it. Refuses anything that is not
## strictly inside the install root. Symlinks are removed, never followed:
## a link to a directory elsewhere loses the link, not the directory.
## True if nothing is left (also when there was nothing).
func _delete_tree(path: String) -> bool:
	if not InstallAdapter.is_inside(path, _root):
		push_error("Installer: refusing to delete \"%s\": not inside the install folder %s" % [path, _root])
		return false
	return _delete_entry(path.simplify_path())


func _delete_entry(path: String) -> bool:
	var parent := DirAccess.open(path.get_base_dir())
	if parent == null:
		return true
	var entry := path.get_file()
	if parent.is_link(entry) or parent.file_exists(entry):
		return parent.remove(entry) == OK
	if not parent.dir_exists(entry):
		return true
	var dir := DirAccess.open(path)
	if dir == null:
		return false
	dir.include_hidden = true
	var emptied := true
	for child in dir.get_directories() + dir.get_files():
		emptied = _delete_entry(path.path_join(child)) and emptied
	return emptied and parent.remove(entry) == OK


## Deletes everything in [param dir] (which must be inside the root and
## stays) except the entries named in [param keep]. True if all went.
func _wipe_contents(dir_path: String, keep: PackedStringArray = []) -> bool:
	if not InstallAdapter.is_inside(dir_path, _root):
		push_error("Installer: refusing to empty \"%s\": not inside the install folder %s" % [dir_path, _root])
		return false
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return not DirAccess.dir_exists_absolute(dir_path)
	dir.include_hidden = true
	var emptied := true
	for entry in dir.get_directories() + dir.get_files():
		if not entry in keep:
			emptied = _delete_tree(dir_path.path_join(entry)) and emptied
	return emptied
