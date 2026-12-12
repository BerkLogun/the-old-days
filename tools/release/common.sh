# Shared by the release scripts (sourced, not run). The contract is
# docs/UPDATE_SYSTEM.md. Leaves the shell in the repository root.

GODOT="${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}"
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
ROOT="$PWD"

die() { echo "ERROR: $*" >&2; exit 1; }

is_semver() { [[ "$1" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; }

# config/version of a Godot project directory; must be N.N.N.
project_version() {
	local v
	v=$(sed -n 's/^config\/version="\(.*\)"$/\1/p' "$1/project.godot")
	is_semver "$v" || die "config/version in $1/project.godot is \"$v\", not N.N.N"
	echo "$v"
}

sha256_of() { shasum -a 256 "$1" | cut -d' ' -f1; }
size_of() { wc -c <"$1" | tr -d ' '; }

# The private signing key: OLDDAYS_SIGNING_KEY (a file), or signing_key.pem
# in OLDDAYS_KEY_DIR (default ~/.olddays-release, where keygen.sh puts it).
signing_key() {
	local key="${OLDDAYS_SIGNING_KEY:-${OLDDAYS_KEY_DIR:-$HOME/.olddays-release}/signing_key.pem}"
	[ -r "$key" ] || die "no signing key at $key (tools/release/keygen.sh)"
	echo "$key"
}

# Makes the macOS preset's two version fields equal to the project's version,
# in place; Godot writes them into the bundle's Info.plist.
sync_macos_preset_version() { # project dir, version
	local cfg="$1/export_presets.cfg"
	if [ "$(grep -c -E "^application/(short_version|version)=\"$2\"$" "$cfg")" != 2 ]; then
		sed -i '' -E "s|^(application/(short_version\|version))=.*|\1=\"$2\"|" "$cfg"
		echo "NOTE: set the macOS preset's version to $2 in $cfg (commit it)"
	fi
}

# Exports one preset; fails on a missing output or any ERROR in Godot's log.
# A project that was never opened here (no .godot/) is imported first.
godot_export() { # project dir, preset, absolute output path
	local log
	log="$(dirname "$3")/export.log"
	rm -rf "$(dirname "$3")"
	mkdir -p "$(dirname "$3")"
	[ -d "$1/.godot" ] || "$GODOT" --headless --path "$1" --import >/dev/null 2>&1 || true
	"$GODOT" --headless --path "$1" --export-release "$2" "$3" >"$log" 2>&1 || true
	if [ ! -e "$3" ] || grep -q "ERROR" "$log"; then
		die "export \"$2\" of $1 failed; see $log"
	fi
}

# What the launcher checks after extracting, plus lipo.
validate_macos_app() { # .app path, bundle id, version
	local plist="$1/Contents/Info.plist" id ver exe archs
	[ -f "$plist" ] || die "$1: no Contents/Info.plist"
	id=$(plutil -extract CFBundleIdentifier raw "$plist")
	ver=$(plutil -extract CFBundleShortVersionString raw "$plist")
	exe="$1/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$plist")"
	[ "$id" = "$2" ] || die "$1: CFBundleIdentifier is $id, expected $2"
	[ "$ver" = "$3" ] || die "$1: CFBundleShortVersionString is $ver, expected $3"
	[ -f "$exe" ] && [ -x "$exe" ] || die "$1: $exe is missing or not executable"
	archs=$(lipo -archs "$exe")
	[ "$archs" = "arm64" ] || die "$1: executable is \"$archs\", expected exactly arm64"
	codesign --verify --deep --strict "$1" || die "$1: codesign verification failed"
}

validate_windows_exe() { # .exe path
	[ -s "$1" ] || die "$1 is missing or empty"
	[ "$(head -c 2 "$1")" = "MZ" ] || die "$1 does not start with MZ"
}

# What the launcher's LinuxAdapter checks: a 64-bit little-endian x86_64 ELF
# executable (header bytes 0-5 and the e_machine field at 18).
validate_linux_exe() { # executable path
	[ -s "$1" ] || die "$1 is missing or empty"
	[ "$(head -c 6 "$1" | od -An -tx1 | tr -d ' \n')" = "7f454c460201" ] ||
		die "$1 is not a 64-bit little-endian ELF file"
	[ "$(dd if="$1" bs=1 skip=18 count=2 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "3e00" ] ||
		die "$1 is not built for x86_64"
}

# Zips a .app so the zip root is the bundle, keeping permissions and
# symlinks but without ._ AppleDouble entries (extended attributes), then
# extracts it the way the launcher does and validates the copy.
zip_macos_app() { # .app path, zip path, bundle id, version
	local tmp
	rm -f "$2"
	ditto -c -k --keepParent --norsrc --noextattr "$1" "$2"
	tmp="$(mktemp -d)"
	ditto -x -k "$2" "$tmp"
	[ "$(ls -A "$tmp")" = "$(basename "$1")" ] || die "$2: zip root is not just $(basename "$1")"
	validate_macos_app "$tmp/$(basename "$1")" "$3" "$4"
	rm -rf "$tmp"
}

# Zips a directory's contents (no parent folder) and checks the zip.
zip_dir_contents() { # dir, zip path
	rm -f "$2"
	(cd "$1" && zip -q -r -X "$2" . -x export.log)
	unzip -tq "$2" >/dev/null || die "$2 does not pass unzip -t"
}
