class_name LinuxAdapter
extends InstallAdapter
## Linux: the package is TheOldDays.x86_64 (with the game data embedded) plus
## the voice library and any other loose files, at the top level of the zip.
## Unpacked with ZIPReader like the Windows package (InstallAdapter
## ._extract_flat), so this adapter runs (and is tested) on every platform.
##
## ZIPReader keeps no permissions, so the executable gets its execute bits
## after extraction (owner rwx, group and others r-x). The .so files need none:
## the dynamic loader maps them without the execute bit.

## "\x7FELF", the first four bytes of every ELF file.
const ELF_MAGIC: PackedByteArray = [0x7F, 0x45, 0x4C, 0x46]
const ELF_CLASS_64 := 2
const ELF_DATA_LITTLE_ENDIAN := 1
const ELF_MACHINE_X86_64 := 0x3E
const EXECUTE_BITS := 0x49
const EXECUTABLE_MODE := 0b111_101_101  # rwxr-xr-x (GDScript has no octal literals)


func extract(zip_path: String, dest_dir: String) -> String:
	var error := _extract_flat(zip_path, dest_dir)
	if not error.is_empty():
		return error
	# A package without the executable extracts fine; validate() refuses it.
	var executable := executable_path(dest_dir)
	if FileAccess.file_exists(executable) \
			and FileAccess.set_unix_permissions(executable, EXECUTABLE_MODE) != OK:
		return "cannot make %s executable" % LauncherConfig.LINUX_EXE_NAME
	return ""


func validate(version_dir: String, _version: String) -> String:
	# Like Windows: the executable carries no version the launcher could read
	# without running it; the directory name is the record, and the package
	# was hash-checked.
	var path := executable_path(version_dir)
	if not FileAccess.file_exists(path):
		return "%s is missing" % LauncherConfig.LINUX_EXE_NAME
	var error := check_elf(path)
	if not error.is_empty():
		return error
	if FileAccess.get_unix_permissions(path) & EXECUTE_BITS == 0:
		return "%s has no execute permission" % LauncherConfig.LINUX_EXE_NAME
	return ""


func executable_path(version_dir: String) -> String:
	return version_dir.path_join(LauncherConfig.LINUX_EXE_NAME)


## "" if [param path] is a 64-bit little-endian x86_64 ELF file, else what it
## is instead.
static func check_elf(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return "the executable cannot be read"
	var header := file.get_buffer(20)
	if header.size() < 20 or header.slice(0, 4) != ELF_MAGIC:
		return "the executable is not an ELF binary"
	if header[4] != ELF_CLASS_64 or header[5] != ELF_DATA_LITTLE_ENDIAN:
		return "the executable is not a 64-bit little-endian ELF binary"
	var machine := header.decode_u16(18)
	if machine != ELF_MACHINE_X86_64:
		return "the executable is built for another CPU (ELF machine 0x%X), not x86_64" % machine
	return ""
