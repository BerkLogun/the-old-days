class_name WindowsAdapter
extends InstallAdapter
## Windows: the package is TheOldDays.exe (with the game data embedded) plus
## any loose files, at the top level of the zip. Unpacked with Godot's own
## ZIPReader, so this adapter runs (and is tested) on every platform.
##
## Memory ceiling: ZIPReader.read_file returns a whole entry at once, so the
## largest file in the package (the exe with its embedded pck) is held in
## memory while it is written. One entry at a time, never two. A package is
## capped at 2 GiB (LauncherConfig.MAX_PACKAGE_BYTES), and a PackedByteArray
## cannot exceed 2 GiB either, so an exe near that size would need a
## streaming unzip; at today's size (well under 200 MB) this is fine.
##
## Symlink entries are refused: a Windows build has none.

## "MZ", the first two bytes of every Windows executable.
const EXE_MAGIC: PackedByteArray = [0x4D, 0x5A]


func extract(zip_path: String, dest_dir: String) -> String:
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


func validate(version_dir: String, _version: String) -> String:
	# The exe carries no version the launcher could read without running it;
	# the directory name is the record, and the package was hash-checked.
	var path := executable_path(version_dir)
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return "%s is missing" % LauncherConfig.WINDOWS_EXE_NAME
	if file.get_length() == 0:
		return "%s is empty" % LauncherConfig.WINDOWS_EXE_NAME
	if file.get_buffer(2) != EXE_MAGIC:
		return "%s is not a Windows executable" % LauncherConfig.WINDOWS_EXE_NAME
	return ""


func executable_path(version_dir: String) -> String:
	return version_dir.path_join(LauncherConfig.WINDOWS_EXE_NAME)
