class_name MacosAdapter
extends InstallAdapter
## macOS: the package is one bundle, TheOldDays.app, at the top level of the
## zip (made with `ditto -c -k --keepParent TheOldDays.app`). Anything else at
## the top level, a `__MACOSX` folder included, is refused.
##
## Unpacked with /usr/bin/ditto, which keeps permissions, symlinks and
## extended attributes; ZIPReader would lose all three and break the code
## signature. ditto ships with macOS; so do plutil and codesign, used to
## validate. `lipo` and `file` do not (Xcode command line tools), so the
## Mach-O header is read here.
##
## The bundle is never modified after extraction: no chmod, no xattr, no
## re-signing. A Developer ID signature and a stapled notarization ticket
## survive the install untouched.
##
## Measured on macOS 26 with Godot 4.7.2: ditto itself neutralises `../` and
## absolute entry names (they land inside the destination), but it creates
## symlink entries exactly as archived, absolute targets included. Hence the
## checks before (names, link targets) and after (the tree on disk).
##
## Known ceiling: if the launcher is killed while ditto runs, ditto keeps
## running for the second or so it needs and may still be writing into
## staging/ when a relaunched launcher wipes it. The next install wipes
## staging again before extracting and codesign checks the finished tree, so
## the worst case is one failed attempt.
##
## Quarantine: ditto copies a zip's `com.apple.quarantine` attribute onto
## every file it extracts (and onto the destination folder). A zip written by
## this process has none unless the launcher's Info.plist sets
## LSFileQuarantineEnabled, which it must not.

const DITTO := "/usr/bin/ditto"
const PLUTIL := "/usr/bin/plutil"
const CODESIGN := "/usr/bin/codesign"
## The first four bytes of the executable, read as a little-endian integer.
## A thin 64-bit little-endian Mach-O file starts CF FA ED FE.
const MACHO_64 := 0xFEEDFACF
## Universal ("fat") files start CA FE BA BE (or ...BF with 64-bit offsets);
## the byte-swapped forms are listed too.
const FAT_MAGICS: Array[int] = [0xBEBAFECA, 0xCAFEBABE, 0xBFBAFECA, 0xCAFEBABF]
const CPU_ARM64 := 0x0100000C
const CPU_X86_64 := 0x01000007
const EXECUTE_BITS := 0x49


func extract(zip_path: String, dest_dir: String) -> String:
	var index := inspect(zip_path, dest_dir)
	if not index.error.is_empty():
		return index.error
	var bundle_prefix := LauncherConfig.MACOS_APP_NAME + "/"
	var links: PackedStringArray = []
	for entry in index.entries:
		if not entry.name.begins_with(bundle_prefix):
			return "the package has \"%s\" outside %s" % [
					entry.name.c_escape(), LauncherConfig.MACOS_APP_NAME]
		if entry.is_symlink:
			links.append(entry.name)
	if not links.is_empty():
		# A symlink entry's content is its target.
		var reader := ZIPReader.new()
		if reader.open(zip_path) != OK:
			return "cannot open the package as a zip archive"
		for link in links:
			var target := reader.read_file(link).get_string_from_utf8()
			if link_escapes(link, target):
				return "the package has a symbolic link that leaves the bundle: \"%s\" -> \"%s\"" % [
						link.c_escape(), target.c_escape()]
		reader.close()
	var error := _prepare_destination(dest_dir)
	if not error.is_empty():
		return error
	var output: Array = []
	var code := OS.execute(DITTO, ["-x", "-k", zip_path, dest_dir], output, true)
	if code != 0:
		return "ditto could not unpack the package (exit %d): %s" % [code, _first_line(output)]
	return _check_extracted(dest_dir)


func validate(version_dir: String, version: String) -> String:
	var app := version_dir.path_join(LauncherConfig.MACOS_APP_NAME)
	var parent := DirAccess.open(version_dir)
	if parent == null or not parent.dir_exists(LauncherConfig.MACOS_APP_NAME) \
			or parent.is_link(LauncherConfig.MACOS_APP_NAME):
		return "%s is missing" % LauncherConfig.MACOS_APP_NAME
	var plist := app.path_join("Contents/Info.plist")
	if not FileAccess.file_exists(plist):
		return "Info.plist is missing"
	var bundle_id := _plist_value(plist, "CFBundleIdentifier")
	if bundle_id != LauncherConfig.MACOS_BUNDLE_ID:
		return "wrong bundle identifier \"%s\" (expected %s)" % [bundle_id, LauncherConfig.MACOS_BUNDLE_ID]
	var bundle_version := _plist_value(plist, "CFBundleShortVersionString")
	if bundle_version != version:
		return "the bundle says version \"%s\", expected %s" % [bundle_version, version]
	var executable := executable_path(version_dir)
	if executable.is_empty():
		return "Info.plist names no usable executable"
	if not FileAccess.file_exists(executable):
		return "the executable \"%s\" is missing" % executable.get_file()
	if FileAccess.get_unix_permissions(executable) & EXECUTE_BITS == 0:
		return "the executable \"%s\" has no execute permission" % executable.get_file()
	var error := check_macho(executable)
	if not error.is_empty():
		return error
	var output: Array = []
	var code := OS.execute(CODESIGN, ["--verify", "--deep", "--strict", app], output, true)
	if code != 0:
		return "the code signature is not valid: %s" % _first_line(output)
	return ""


## Contents/MacOS/<CFBundleExecutable>, read from Info.plist rather than
## hardcoded (the contract).
func executable_path(version_dir: String) -> String:
	var app := version_dir.path_join(LauncherConfig.MACOS_APP_NAME)
	var executable := _plist_value(app.path_join("Contents/Info.plist"), "CFBundleExecutable")
	if executable.is_empty() or executable.contains("/") or executable == ".." or executable == ".":
		return ""
	return app.path_join("Contents/MacOS").path_join(executable)


## "" if [param path] is a thin arm64 Mach-O file, else what it is instead.
static func check_macho(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return "the executable cannot be read"
	var header := file.get_buffer(8)
	if header.size() < 8:
		return "the executable is not a Mach-O binary"
	var magic := header.decode_u32(0)
	if magic in FAT_MAGICS:
		return "the executable is a universal (fat) binary; only thin arm64 builds are installed"
	if magic != MACHO_64:
		return "the executable is not a 64-bit Mach-O binary"
	match header.decode_u32(4):
		CPU_ARM64:
			return ""
		CPU_X86_64:
			return "the executable is built for x86_64 (Intel), not arm64"
	return "the executable is built for an unknown CPU type (0x%08X), not arm64" % header.decode_u32(4)


## True if a symlink at [param link_path] (relative to the extraction
## folder, so it starts with the bundle's name) pointing at [param target]
## would lead out of the bundle.
static func link_escapes(link_path: String, target: String) -> bool:
	if target.is_empty() or target.begins_with("/"):
		return true
	var stack := link_path.get_base_dir().split("/", false)
	var descended := false
	for part in target.split("/", false):
		if part == ".":
			continue
		if part == "..":
			# "a/b/.." is only "a" when b is a real directory. If b is itself
			# a link the result is somewhere else, so going up after going
			# down is refused outright (framework links never need it).
			if descended or stack.size() <= 1:
				return true
			stack.remove_at(stack.size() - 1)
		else:
			descended = true
			stack.append(part)
	return false


## What ditto actually wrote: only the bundle at the top, no symlink leaving
## it, and no more bytes than the limit (the sizes in a zip are only claims).
func _check_extracted(dest_dir: String) -> String:
	var top := DirAccess.open(dest_dir)
	if top == null:
		return "cannot open %s" % dest_dir
	top.include_hidden = true
	var names := top.get_directories()
	names.append_array(top.get_files())
	if names.size() != 1 or names[0] != LauncherConfig.MACOS_APP_NAME \
			or top.is_link(LauncherConfig.MACOS_APP_NAME):
		return "the package did not unpack to exactly %s" % LauncherConfig.MACOS_APP_NAME
	var totals := {"bytes": 0, "entries": 0}
	return _check_tree(dest_dir, LauncherConfig.MACOS_APP_NAME, totals)


func _check_tree(dest_dir: String, relative: String, totals: Dictionary) -> String:
	var dir := DirAccess.open(dest_dir.path_join(relative))
	if dir == null:
		return "cannot open %s" % relative
	dir.include_hidden = true
	var files := dir.get_files()
	for entry_name in dir.get_directories() + files:
		var child := relative.path_join(entry_name)
		totals["entries"] += 1
		if totals["entries"] > max_entries:
			return "the package unpacked to too many files"
		if dir.is_link(entry_name):
			# Never followed: a link to a directory is not walked into.
			var target := dir.read_link(entry_name)
			if link_escapes(child, target):
				return "a symbolic link leaves the bundle: \"%s\" -> \"%s\"" % [
						child.c_escape(), target.c_escape()]
		elif entry_name in files:
			totals["bytes"] += FileAccess.get_size(dest_dir.path_join(child))
			if totals["bytes"] > max_extracted_bytes:
				return "the package unpacks to more than the limit of %d bytes" % max_extracted_bytes
		else:
			var error := _check_tree(dest_dir, child, totals)
			if not error.is_empty():
				return error
	return ""


## One value from a property list, "" if absent. plutil reads XML and binary
## plists alike.
func _plist_value(plist: String, key: String) -> String:
	var output: Array = []
	if OS.execute(PLUTIL, ["-extract", key, "raw", "-o", "-", plist], output) != 0 or output.is_empty():
		return ""
	return str(output[0]).strip_edges()


func _first_line(output: Array) -> String:
	if output.is_empty():
		return ""
	return str(output[0]).strip_edges().get_slice("\n", 0)
