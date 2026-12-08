#!/usr/bin/env bash
# Builds the dedicated server: a headless Linux ARM64 release binary (the
# Oracle Cloud VPS is aarch64), game data embedded.
#
#   tools/export_server.sh
#
# Output: build/server/olddays-server.arm64
# Needs the Godot 4.7.2 export templates (linux_release.arm64).
# Set GODOT to use another Godot binary.
set -eu

GODOT="${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}"
cd "$(dirname "$0")/.."
OUT=build/server/olddays-server.arm64

rm -rf build/server
mkdir -p build/server
echo "Exporting the dedicated server (Linux ARM64)..."
"$GODOT" --headless --path . --export-release "Linux Server ARM64" "$OUT" >build/server/export.log 2>&1 || true
if [ ! -e "$OUT" ] || grep -q "ERROR" build/server/export.log; then
	echo "Export failed; see build/server/export.log"
	exit 1
fi
# A wrong template would still "export"; check what came out.
if ! file "$OUT" | grep -q "ARM aarch64"; then
	echo "Not an ARM64 Linux binary: $(file "$OUT")"
	exit 1
fi
echo "  $OUT ($(du -h "$OUT" | cut -f1), $(file -b "$OUT" | cut -d, -f1-2))"
