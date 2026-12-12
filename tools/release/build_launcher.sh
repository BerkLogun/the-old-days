#!/usr/bin/env bash
# Exports the launcher (the launcher/ project) and zips it for handing out
# by hand: players get the launcher once, it installs and updates the game.
#
#   tools/release/build_launcher.sh                   Windows x86_64, macOS arm64, Linux x86_64
#   tools/release/build_launcher.sh macos-arm64       one platform only
#
# The version is config/version in launcher/project.godot; the launcher's
# macOS preset is set to it in place if it differs (commit that change).
# Refuses to build when UPDATE_BASE_URL in launcher/core/config.gd is not
# https://, or when the public key in launcher/core/release_key.gd is not the
# public half of the signing key (such a launcher would reject every release).
# Output in build/launcher/:
#   windows/, macos/, linux/                               the raw exports
#   TheOldDaysLauncher-<version>-windows-x86_64.zip        TheOldDaysLauncher.exe at the root
#   TheOldDaysLauncher-<version>-macos-arm64.zip           TheOldDaysLauncher.app/ at the root
#   TheOldDaysLauncher-<version>-linux-x86_64.tar.gz       TheOldDaysLauncher.x86_64 (executable) at the root
# The macOS app is ad-hoc signed, not notarized: Gatekeeper asks the player
# to allow it on first start.
set -eu
. "$(dirname "$0")/common.sh"

[ $# -gt 0 ] || set -- windows-x86_64 macos-arm64 linux-x86_64
VERSION=$(project_version launcher)
OUT="$ROOT/build/launcher"
BUNDLE_ID="game.theolddays.launcher"

URL=$(sed -n 's/^const UPDATE_BASE_URL := "\(.*\)"$/\1/p' launcher/core/config.gd)
[[ "$URL" == https://?* ]] || die "UPDATE_BASE_URL in launcher/core/config.gd is \"$URL\": a release launcher needs https://"
embedded=$(sed -n '/-----BEGIN PUBLIC KEY-----/,/-----END PUBLIC KEY-----/p' launcher/core/release_key.gd)
[ "$embedded" = "$(openssl rsa -in "$(signing_key)" -pubout 2>/dev/null)" ] ||
	die "launcher/core/release_key.gd is not the public half of $(signing_key) (tools/release/keygen.sh rewrites it)"
echo "Launcher $VERSION, update server $URL"

for platform in "$@"; do
	zip="$OUT/TheOldDaysLauncher-$VERSION-$platform.zip"
	case "$platform" in
	windows-x86_64)
		echo "Exporting Windows x86_64..."
		godot_export launcher "Windows" "$OUT/windows/TheOldDaysLauncher.exe"
		validate_windows_exe "$OUT/windows/TheOldDaysLauncher.exe"
		zip_dir_contents "$OUT/windows" "$zip"
		;;
	macos-arm64)
		echo "Exporting macOS arm64..."
		sync_macos_preset_version launcher "$VERSION"
		tools/release/make_macos_template.sh
		godot_export launcher "macOS" "$OUT/macos/TheOldDaysLauncher.app"
		validate_macos_app "$OUT/macos/TheOldDaysLauncher.app" "$BUNDLE_ID" "$VERSION"
		# The game is the launcher's child process, so macOS asks for the
		# microphone on the launcher's behalf: without these two the game
		# silently gets no voice input (found in 0.6.0 with launcher 1.0.0).
		/usr/libexec/PlistBuddy -c "Print :NSMicrophoneUsageDescription" \
			"$OUT/macos/TheOldDaysLauncher.app/Contents/Info.plist" >/dev/null 2>&1 ||
			die "the launcher has no NSMicrophoneUsageDescription (privacy/microphone_usage_description in launcher/export_presets.cfg)"
		codesign -d --entitlements - "$OUT/macos/TheOldDaysLauncher.app" 2>/dev/null | grep -q "com.apple.security.device.audio-input" ||
			die "the launcher lacks the audio-input entitlement (codesign/entitlements/audio_input in launcher/export_presets.cfg)"
		zip_macos_app "$OUT/macos/TheOldDaysLauncher.app" "$zip" "$BUNDLE_ID" "$VERSION"
		;;
	linux-x86_64)
		# A tarball, not a zip: players unpack it with their desktop's
		# archive tool, and tar keeps the execute bit (most zip tools drop it).
		zip="$OUT/TheOldDaysLauncher-$VERSION-$platform.tar.gz"
		echo "Exporting Linux x86_64..."
		godot_export launcher "Linux" "$OUT/linux/TheOldDaysLauncher.x86_64"
		validate_linux_exe "$OUT/linux/TheOldDaysLauncher.x86_64"
		chmod 755 "$OUT/linux/TheOldDaysLauncher.x86_64"
		rm -f "$zip"
		COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata -czf "$zip" -C "$OUT/linux" TheOldDaysLauncher.x86_64
		[ "$(tar -tvzf "$zip" | awk '{print $1}')" = "-rwxr-xr-x" ] || die "$zip: the launcher lost its execute bit"
		;;
	*)
		die "unknown platform \"$platform\" (windows-x86_64, macos-arm64, linux-x86_64)"
		;;
	esac
	echo "  $zip ($(size_of "$zip") bytes)"
done
