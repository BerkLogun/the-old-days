#!/usr/bin/env bash
# Builds a tiny but real stand-in for the macOS game bundle: a signed
# TheOldDays.app whose executable only sleeps, and the package zip the
# launcher would download. Used by launcher/tests/test_install.gd; reusable
# for any test that needs something installable and launchable.
#
#   launcher/tests/make_fixture_app.sh <out_dir> <version> [arch]
#
#   arch: arm64 (default) | x86_64 | universal
#
# Writes <out_dir>/TheOldDays.app and
# <out_dir>/TheOldDays-<version>-macos-<arch>.zip, and prints the zip's path.
# The executable ("The Old Days", like the real one) sleeps for the number
# of seconds given as its first argument (default 30), so tests have a real
# process to find and kill.
#
# Variants for negative tests, by environment variable:
#   FIXTURE_BUNDLE_ID=<id>        CFBundleIdentifier (default game.theolddays.client)
#   FIXTURE_NO_EXEC=1             the executable has no execute permission
#   FIXTURE_BREAK_SIGNATURE=1     a signed resource is changed after signing
#   FIXTURE_UNSIGNED=1            no bundle signature at all
#   FIXTURE_PAYLOAD_BYTES=<n>     extra incompressible data file of n bytes
#
# Needs clang (Xcode command line tools): exit 3 if it is missing. Signing is
# ad hoc (`codesign -s -`); zipping is `ditto -c -k --keepParent`, the layout
# MacosAdapter expects (the bundle is the only top-level entry).
set -euo pipefail

if [ $# -lt 2 ]; then
	echo "usage: $0 <out_dir> <version> [arm64|x86_64|universal]" >&2
	exit 2
fi
OUT="$1"
VERSION="$2"
ARCH="${3:-arm64}"
BUNDLE_ID="${FIXTURE_BUNDLE_ID:-game.theolddays.client}"
EXECUTABLE="The Old Days"

if ! /usr/bin/xcrun --find clang >/dev/null 2>&1; then
	echo "clang not found (install the Xcode command line tools)" >&2
	exit 3
fi
case "$ARCH" in
	arm64) ARCH_FLAGS=(-arch arm64) ;;
	x86_64) ARCH_FLAGS=(-arch x86_64) ;;
	universal) ARCH_FLAGS=(-arch arm64 -arch x86_64) ;;
	*) echo "unknown arch: $ARCH" >&2; exit 2 ;;
esac

APP="$OUT/TheOldDays.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$OUT/fixture_main.c" <<'EOF'
#include <stdlib.h>
#include <unistd.h>
int main(int argc, char **argv) {
	sleep(argc > 1 ? (unsigned)atoi(argv[1]) : 30);
	return 0;
}
EOF
/usr/bin/clang "${ARCH_FLAGS[@]}" -O1 -o "$APP/Contents/MacOS/$EXECUTABLE" "$OUT/fixture_main.c"
rm -f "$OUT/fixture_main.c"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>$EXECUTABLE</string>
	<key>CFBundleIdentifier</key>
	<string>$BUNDLE_ID</string>
	<key>CFBundleName</key>
	<string>The Old Days</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>CFBundleVersion</key>
	<string>$VERSION</string>
</dict>
</plist>
EOF
echo "fixture data for version $VERSION" > "$APP/Contents/Resources/data.txt"
if [ -n "${FIXTURE_PAYLOAD_BYTES:-}" ]; then
	head -c "$FIXTURE_PAYLOAD_BYTES" /dev/urandom > "$APP/Contents/Resources/payload.bin"
fi
if [ -n "${FIXTURE_NO_EXEC:-}" ]; then
	chmod 644 "$APP/Contents/MacOS/$EXECUTABLE"
fi
if [ -z "${FIXTURE_UNSIGNED:-}" ]; then
	/usr/bin/codesign -s - --force --deep "$APP" 2>/dev/null
fi
if [ -n "${FIXTURE_BREAK_SIGNATURE:-}" ]; then
	echo "changed after signing" >> "$APP/Contents/Resources/data.txt"
fi

ZIP="$OUT/TheOldDays-$VERSION-macos-$ARCH.zip"
rm -f "$ZIP"
/usr/bin/ditto -c -k --keepParent "$APP" "$ZIP"
echo "$ZIP"
