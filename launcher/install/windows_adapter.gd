class_name WindowsAdapter
extends InstallAdapter
## Windows: the package is TheOldDays.exe (with the game data embedded) plus
## any loose files, at the top level of the zip. Unpacked with Godot's own
## ZIPReader (InstallAdapter._extract_flat), so this adapter runs (and is
## tested) on every platform.

## "MZ", the first two bytes of every Windows executable.
const EXE_MAGIC: PackedByteArray = [0x4D, 0x5A]


func extract(zip_path: String, dest_dir: String) -> String:
	return _extract_flat(zip_path, dest_dir)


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
