class_name InstallAdapter
extends RefCounted
## What differs between platforms when a game package is installed: how the
## zip is unpacked, what a usable install looks like, and which file starts
## the game. Installer does everything else and is the same everywhere.
##
## The checks shared by both adapters live here: every entry's path is
## checked before a single byte is extracted (docs/UPDATE_SYSTEM.md,
## "Extraction and validation").
##
## Nothing here touches nodes or the scene tree: Installer.install runs on a
## worker thread.

## Abort when a package would unpack to more than this. A field, not the
## constant, so tests can use small numbers.
var max_extracted_bytes: int = LauncherConfig.MAX_EXTRACTED_BYTES
## A game build has a few hundred files (the Windows build: a handful). More
## than this is not a game package, and each entry costs a file on disk.
var max_entries := 20000


## Unpacks [param zip_path] into [param dest_dir] (created; must be empty or
## missing). Returns "" or why not. On an error the caller deletes dest_dir.
func extract(_zip_path: String, _dest_dir: String) -> String:
	return "no installer for this platform"


## "" when [param version_dir] holds a complete game of [param version] that
## can be started, else why it is not usable.
func validate(_version_dir: String, _version: String) -> String:
	return "no installer for this platform"


## The file to start, or "" if the install is too broken to tell.
func executable_path(_version_dir: String) -> String:
	return ""


## Why an archive entry called [param entry_name] must not be extracted, or ""
## if the name is harmless. Stricter than the contract's list on purpose:
## anything a game build never contains and some file system treats specially
## (a colon is a drive letter or an alternate data stream on Windows, which
## also strips trailing dots and spaces, so "evil.exe." would land as
## "evil.exe") is refused on both platforms.
static func check_entry_path(entry_name: String) -> String:
	if entry_name.is_empty():
		return "empty name"
	if entry_name.begins_with("/"):
		return "absolute path"
	if entry_name.contains("\\"):
		return "backslash"
	if entry_name.contains(":"):
		return "drive letter or colon"
	for i in entry_name.length():
		var code := entry_name.unicode_at(i)
		if code < 32 or code == 127:
			return "control character"
	for part in entry_name.trim_suffix("/").split("/"):
		if part == "..":
			return "'..' component"
		if part.is_empty() or part == ".":
			return "empty or '.' component"
		if part.ends_with(" ") or part.ends_with("."):
			return "component ends with a space or a dot"
	return ""


## True if [param path] is strictly inside [param dir]. Purely lexical: both
## are simplified first, nothing is looked up on disk.
static func is_inside(path: String, dir: String) -> bool:
	var parent := dir.simplify_path().trim_suffix("/")
	var child := path.simplify_path()
	return not parent.is_empty() and child != parent and child.begins_with(parent + "/") \
			and not ("/" + child + "/").contains("/../")


## Lists [param zip_path] and applies every check that needs no extraction:
## entry count, each path (as the central directory has it, as the local
## headers have it, and as ZIPReader reports it), where each would land
## relative to [param dest_dir], and the declared total size. The result's
## [member ZipIndex.error] is "" when extraction may start.
func inspect(zip_path: String, dest_dir: String) -> ZipIndex:
	var index := ZipIndex.read(zip_path, max_entries)
	if not index.error.is_empty():
		return index
	if index.entries.is_empty():
		index.error = "the package is empty"
		return index
	for entry in index.entries:
		index.error = _path_error(entry.name, dest_dir)
		if not index.error.is_empty():
			return index
	if index.total_size > max_extracted_bytes:
		index.error = "the package unpacks to %d bytes, over the limit of %d" % [
				index.total_size, max_extracted_bytes]
		return index
	# The contract names ZIPReader as the lister; it is also what extracts on
	# Windows, so what it sees must pass the same checks.
	var reader := ZIPReader.new()
	if reader.open(zip_path) != OK:
		index.error = "cannot open the package as a zip archive"
		return index
	var names := reader.get_files()
	reader.close()
	if names.size() != index.entries.size():
		index.error = "the zip directory is inconsistent"
		return index
	for entry_name in names:
		index.error = _path_error(entry_name, dest_dir)
		if not index.error.is_empty():
			return index
	return index


func _path_error(entry_name: String, dest_dir: String) -> String:
	var reason := check_entry_path(entry_name)
	if reason.is_empty() and not is_inside(dest_dir.path_join(entry_name), dest_dir):
		reason = "resolves outside the install folder"
	if reason.is_empty():
		return ""
	return "unsafe path in the package: \"%s\" (%s)" % [entry_name.c_escape(), reason]


## Unpacks a package of plain files with Godot's own ZIPReader: what the
## Windows and Linux adapters use. Symlink entries are refused (neither build
## has any). ZIPReader keeps no permissions: every file lands without an
## execute bit.
##
## Memory ceiling: ZIPReader.read_file returns a whole entry at once, so the
## largest file in the package (the executable with its embedded pck) is held
## in memory while it is written. One entry at a time, never two. A package
## is capped at 2 GiB (LauncherConfig.MAX_PACKAGE_BYTES), and a
## PackedByteArray cannot exceed 2 GiB either, so an executable near that
## size would need a streaming unzip; at today's size (well under 200 MB)
## this is fine.
func _extract_flat(zip_path: String, dest_dir: String) -> String:
	var index := inspect(zip_path, dest_dir)
	if not index.error.is_empty():
		return index.error
	for entry in index.entries:
		if entry.is_symlink:
			return "the package contains a symbolic link: \"%s\"" % entry.name.c_escape()
	var error := _prepare_destination(dest_dir)
	if not error.is_empty():
		return error
	var reader := ZIPReader.new()
	if reader.open(zip_path) != OK:
		return "cannot open the package as a zip archive"
	var written := 0
	for entry_name in reader.get_files():
		var target := dest_dir.path_join(entry_name)
		if entry_name.ends_with("/"):
			if DirAccess.make_dir_recursive_absolute(target) != OK:
				return "cannot create %s" % target
			continue
		if DirAccess.make_dir_recursive_absolute(target.get_base_dir()) != OK:
			return "cannot create %s" % target.get_base_dir()
		# read_file returns at most the size the zip directory declares, and
		# inspect() has already capped the declared total, so a lying archive
		# cannot inflate past the limit in memory. The real bytes are counted
		# all the same.
		var data := reader.read_file(entry_name)
		written += data.size()
		if written > max_extracted_bytes:
			return "the package unpacks to more than the limit of %d bytes" % max_extracted_bytes
		var file := FileAccess.open(target, FileAccess.WRITE)
		if file == null:
			return "cannot write %s" % target
		if not data.is_empty() and not file.store_buffer(data):
			return "cannot write %s (disk full?)" % target
		file.close()
	reader.close()
	return ""


## "" if [param dest_dir] can be extracted into (missing, or an empty
## directory; it is created), else the error.
func _prepare_destination(dest_dir: String) -> String:
	if DirAccess.dir_exists_absolute(dest_dir):
		var dir := DirAccess.open(dest_dir)
		if dir == null:
			return "cannot open %s" % dest_dir
		dir.include_hidden = true
		if not dir.get_files().is_empty() or not dir.get_directories().is_empty():
			return "%s is not empty" % dest_dir
	elif DirAccess.make_dir_recursive_absolute(dest_dir) != OK:
		return "cannot create %s" % dest_dir
	return ""
