#!/usr/bin/env bash
# Builds the arm64-only macOS export template the presets point at.
#
#   tools/release/make_macos_template.sh
#
# Godot's stock macos.zip only has universal (arm64 + x86_64) binaries, and
# the exporter does not thin them: with architecture "arm64" it wants
# godot_macos_{release,debug}.arm64 in the template. This cuts the arm64
# slices out of the stock template with lipo (Xcode command line tools).
# Output: build/templates/godot-<version>-macos-arm64.zip. Does nothing if it
# already exists.
set -eu

GODOT_VERSION="${GODOT_VERSION:-4.7.2}"
STOCK="$HOME/Library/Application Support/Godot/export_templates/$GODOT_VERSION.stable/macos.zip"
cd "$(dirname "$0")/../.."
OUT="$PWD/build/templates/godot-$GODOT_VERSION-macos-arm64.zip"

[ -e "$OUT" ] && exit 0
[ -e "$STOCK" ] || { echo "Missing $STOCK (Editor > Manage Export Templates)"; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
unzip -q "$STOCK" -d "$WORK"
BIN="$WORK/macos_template.app/Contents/MacOS"
for kind in release debug; do
	lipo "$BIN/godot_macos_$kind.universal" -thin arm64 -output "$BIN/godot_macos_$kind.arm64"
	rm "$BIN/godot_macos_$kind.universal"
done
mkdir -p "$(dirname "$OUT")"
(cd "$WORK" && zip -q -r -y "$OUT" macos_template.app)
echo "Wrote $OUT"
