class_name FileHash
## SHA-256 of a file, read in chunks so a large package never sits in memory.


## Lowercase hex digest, or "" if the file cannot be read.
static func sha256(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	while file.get_position() < file.get_length():
		context.update(file.get_buffer(1 << 20))
	return context.finish().hex_encode()
