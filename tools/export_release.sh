#!/usr/bin/env bash
# Builds zips of the game to hand to friends directly, without the launcher.
# Releases for the launcher / update server are made by tools/release/
# (docs/UPDATE_SERVER.md); those packages have no "How to play.txt".
#
#   tools/export_release.sh            Windows (x86_64)
#   tools/export_release.sh --macos    Windows and macOS (Apple Silicon only)
#   tools/export_release.sh --linux    Windows and Linux (x86_64); combine with --macos
#
# Output in build/:
#   TheOldDays-<version>-windows-x86_64.zip   TheOldDays.exe (+ dll) + "How to play.txt"
#   TheOldDays-<version>-macos.zip            TheOldDays.app (arm64) + "How to play.txt"
#   TheOldDays-<version>-linux-x86_64.tar.gz  TheOldDays.x86_64 (+ voice .so) + "How to play.txt"
# Needs the Godot 4.7.2 export templates (Editor > Manage Export Templates).
# Set GODOT to use another Godot binary.
set -eu

GODOT="${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}"
cd "$(dirname "$0")/.."
VERSION=$(sed -n 's/^config\/version="\(.*\)"$/\1/p' project.godot)
[ -n "$VERSION" ] || { echo "No config/version in project.godot"; exit 1; }

export_preset() { # preset, output path
	rm -rf "$(dirname "$2")"
	mkdir -p "$(dirname "$2")"
	"$GODOT" --headless --path . --export-release "$1" "$2" >build/export.log 2>&1 || true
	if [ ! -e "$2" ] || grep -q "ERROR" build/export.log; then
		echo "Export \"$1\" failed; see build/export.log"
		exit 1
	fi
}

mkdir -p build
echo "Exporting Windows ($VERSION)..."
export_preset "Windows" build/windows/TheOldDays.exe
cp docs/PLAYING.md "build/windows/How to play.txt"
rm -f "build/TheOldDays-$VERSION-windows-x86_64.zip"
(cd build/windows && zip -q -r "../TheOldDays-$VERSION-windows-x86_64.zip" .)
echo "  build/TheOldDays-$VERSION-windows-x86_64.zip"

MACOS=false LINUX=false
for arg in "$@"; do
	case "$arg" in
	--macos) MACOS=true ;;
	--linux) LINUX=true ;;
	*) echo "Unknown argument: $arg"; exit 1 ;;
	esac
done

if $MACOS; then
	echo "Exporting macOS ($VERSION)..."
	tools/release/make_macos_template.sh   # the preset's arm64-only template
	export_preset "macOS" build/macos/TheOldDays.app
	cp docs/PLAYING.md "build/macos/How to play.txt"
	rm -f "build/TheOldDays-$VERSION-macos.zip"
	# ditto keeps the app's signature and permissions intact.
	(cd build/macos && ditto -c -k --sequesterRsrc . "../TheOldDays-$VERSION-macos.zip")
	echo "  build/TheOldDays-$VERSION-macos.zip"
fi

if $LINUX; then
	echo "Exporting Linux ($VERSION)..."
	export_preset "Linux" build/linux/TheOldDays.x86_64
	cp docs/PLAYING.md "build/linux/How to play.txt"
	rm -f "build/TheOldDays-$VERSION-linux-x86_64.tar.gz"
	# tar keeps the execute bit, which most zip tools on Linux drop.
	chmod 755 build/linux/TheOldDays.x86_64
	COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata -czf "build/TheOldDays-$VERSION-linux-x86_64.tar.gz" -C build/linux .
	echo "  build/TheOldDays-$VERSION-linux-x86_64.tar.gz"
fi
