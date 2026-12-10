class_name Semver
## Game and launcher versions: exactly MAJOR.MINOR.PATCH, compared as three
## integers (docs/UPDATE_SYSTEM.md). Version strings come from a downloaded
## manifest and from files on disk and end up in directory names, so parsing
## is strict: one spelling per version, nothing else accepted.

## Longest accepted run of digits: keeps every part inside a 32-bit integer.
const MAX_DIGITS := 9


## [major, minor, patch], or empty when the text is not exactly N.N.N: ASCII
## digits only, no sign, no whitespace, no pre-release tag, no leading zeros
## ("0.05.0" and "0.5.0" would otherwise be one version with two directories).
static func parse(text: String) -> PackedInt32Array:
	var parts := text.split(".")
	if parts.size() != 3:
		return PackedInt32Array()
	var numbers := PackedInt32Array()
	for part in parts:
		if part.is_empty() or part.length() > MAX_DIGITS:
			return PackedInt32Array()
		if part.length() > 1 and part[0] == "0":
			return PackedInt32Array()
		for i in part.length():
			var code := part.unicode_at(i)
			if code < 0x30 or code > 0x39:
				return PackedInt32Array()
		numbers.append(part.to_int())
	return numbers


static func is_valid(text: String) -> bool:
	return not parse(text).is_empty()


## -1 when a is older than b, 0 when equal, 1 when newer. An invalid version
## sorts below every valid one (and equal to another invalid one), so a
## corrupt "installed" version reads as older than anything on offer.
static func compare(a: String, b: String) -> int:
	var left := parse(a)
	var right := parse(b)
	if left.is_empty() or right.is_empty():
		return int(not left.is_empty()) - int(not right.is_empty())
	for i in 3:
		if left[i] != right[i]:
			return -1 if left[i] < right[i] else 1
	return 0
