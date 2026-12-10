class_name ZipIndex
extends RefCounted
## The table of contents of a zip, read straight from its central directory.
##
## ZIPReader lists names only. Before anything is extracted the launcher also
## needs each entry's uncompressed size (to refuse a zip bomb without
## inflating it), its Unix mode (to find symlink entries) and proof that the
## name in the central directory is the name in the entry's local header:
## tools that stream a zip (ditto) believe the local header, tools that seek
## (ZIPReader) believe the central directory, and a hostile archive can make
## them disagree.
##
## The sizes are what the archive declares. Extraction still counts the real
## bytes; this is the cheap first gate.

class Entry:
	var name := ""
	## Declared uncompressed size in bytes.
	var size := 0
	## Unix mode bits (file type + permissions), 0 if the zip was not made on Unix.
	var mode := 0
	var is_dir := false
	var is_symlink := false

const EOCD_SIGNATURE := 0x06054b50
const CENTRAL_SIGNATURE := 0x02014b50
const LOCAL_SIGNATURE := 0x04034b50
const EOCD_SIZE := 22
const CENTRAL_HEADER_SIZE := 46
const LOCAL_HEADER_SIZE := 30
## A central directory larger than this is not a game package.
const MAX_DIRECTORY_BYTES := 16 << 20
const HOST_UNIX := 3
const MODE_TYPE_MASK := 0xF000
const MODE_SYMLINK := 0xA000

## Why the archive cannot be used, or "" when [member entries] is valid.
var error := ""
var entries: Array[Entry] = []
## Sum of the declared uncompressed sizes.
var total_size := 0


## Reads the central directory of [param path]. Check [member error].
static func read(path: String, max_entries: int) -> ZipIndex:
	var index := ZipIndex.new()
	index.error = index._read(path, max_entries)
	if not index.error.is_empty():
		index.entries.clear()
	return index


func _read(path: String, max_entries: int) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return "cannot open the package"
	var length := file.get_length()
	if length < EOCD_SIZE:
		return "not a zip archive"
	# The end record is the last thing in the file, followed only by its own
	# comment (at most 65535 bytes).
	var tail_size := mini(length, EOCD_SIZE + 0xFFFF)
	file.seek(length - tail_size)
	var tail := file.get_buffer(tail_size)
	var end := -1
	for position in range(tail.size() - EOCD_SIZE, -1, -1):
		if tail.decode_u32(position) == EOCD_SIGNATURE \
				and position + EOCD_SIZE + tail.decode_u16(position + 20) == tail.size():
			end = position
			break
	if end < 0:
		return "not a zip archive (no end record)"
	if tail.decode_u16(end + 4) != 0 or tail.decode_u16(end + 6) != 0:
		return "multi-part zip archives are not supported"
	var count := tail.decode_u16(end + 10)
	var directory_size := tail.decode_u32(end + 12)
	var directory_offset := tail.decode_u32(end + 16)
	if count == 0xFFFF or directory_size == 0xFFFFFFFF or directory_offset == 0xFFFFFFFF:
		# A package is at most 2 GiB with a few thousand files; it never needs
		# the zip64 end record.
		return "zip64 archives are not supported"
	if count != tail.decode_u16(end + 8):
		return "multi-part zip archives are not supported"
	if count > max_entries:
		return "too many entries in the package (%d, limit %d)" % [count, max_entries]
	var end_offset := length - tail_size + end
	if directory_size > MAX_DIRECTORY_BYTES or directory_offset + directory_size > end_offset:
		return "corrupt zip directory"
	file.seek(directory_offset)
	var directory := file.get_buffer(directory_size)
	if directory.size() != directory_size:
		return "corrupt zip directory"

	var position := 0
	for i in count:
		if position + CENTRAL_HEADER_SIZE > directory.size() \
				or directory.decode_u32(position) != CENTRAL_SIGNATURE:
			return "corrupt zip directory"
		var host := directory.decode_u16(position + 4) >> 8
		var flags := directory.decode_u16(position + 8)
		var size := directory.decode_u32(position + 24)
		var name_length := directory.decode_u16(position + 28)
		var extra_length := directory.decode_u16(position + 30)
		var comment_length := directory.decode_u16(position + 32)
		var attributes := directory.decode_u32(position + 38)
		var local_offset := directory.decode_u32(position + 42)
		var name_start := position + CENTRAL_HEADER_SIZE
		var next := name_start + name_length + extra_length + comment_length
		if next > directory.size():
			return "corrupt zip directory"
		var raw_name := directory.slice(name_start, name_start + name_length)
		if raw_name.has(0):
			return "an entry name contains a NUL byte"
		if flags & 1:
			return "encrypted zip entries are not supported"
		if size == 0xFFFFFFFF or local_offset == 0xFFFFFFFF:
			var wide := _zip64_fields(directory.slice(name_start + name_length,
					name_start + name_length + extra_length),
					size == 0xFFFFFFFF, directory.decode_u32(position + 20) == 0xFFFFFFFF,
					local_offset == 0xFFFFFFFF)
			if wide.is_empty():
				return "corrupt zip64 entry"
			if size == 0xFFFFFFFF:
				size = wide[0]
			if local_offset == 0xFFFFFFFF:
				local_offset = wide[1]
		if size < 0 or local_offset < 0 or local_offset + LOCAL_HEADER_SIZE > directory_offset:
			return "corrupt zip directory"
		file.seek(local_offset)
		var local := file.get_buffer(LOCAL_HEADER_SIZE)
		if local.size() != LOCAL_HEADER_SIZE or local.decode_u32(0) != LOCAL_SIGNATURE:
			return "corrupt zip entry header"
		if file.get_buffer(local.decode_u16(26)) != raw_name:
			return "an entry is named differently in its header and in the zip directory"

		var entry := Entry.new()
		entry.name = raw_name.get_string_from_utf8()
		if entry.name.to_utf8_buffer() != raw_name:
			return "an entry name is not valid UTF-8"
		entry.size = size
		entry.mode = (attributes >> 16) if host == HOST_UNIX else 0
		entry.is_dir = entry.name.ends_with("/")
		entry.is_symlink = (entry.mode & MODE_TYPE_MASK) == MODE_SYMLINK
		entries.append(entry)
		total_size += size
		position = next
	return ""


## The 64-bit [uncompressed size, local header offset] from a zip64 extra
## field (id 1), which holds only the values that are saturated in the fixed
## header, in a fixed order (the caller says which). A value that was not
## asked for is -1. Returns [] if the field is missing or too short.
func _zip64_fields(extra: PackedByteArray, need_size: bool, need_compressed: bool,
		need_offset: bool) -> Array[int]:
	var position := 0
	while position + 4 <= extra.size():
		var id := extra.decode_u16(position)
		var field_size := extra.decode_u16(position + 2)
		var data := position + 4
		if data + field_size > extra.size():
			return []
		if id == 1:
			var needed := (8 if need_size else 0) + (8 if need_compressed else 0) \
					+ (8 if need_offset else 0)
			if field_size < needed:
				return []
			var size := -1
			var offset := -1
			if need_size:
				size = extra.decode_s64(data)
				data += 8
			if need_compressed:
				data += 8
			if need_offset:
				offset = extra.decode_s64(data)
			return [size, offset]
		position = data + field_size
	return []
