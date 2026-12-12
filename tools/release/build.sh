#!/usr/bin/env bash
# Exports the game and packages it for the update server (step 1 of a
# release; docs/UPDATE_SERVER.md has the whole workflow).
#
#   tools/release/build.sh                    Windows x86_64, macOS arm64, Linux x86_64
#   tools/release/build.sh macos-arm64        one platform only
#
# The version is config/version in project.godot. The macOS preset's version
# fields are set to it in place if they differ (commit that change).
# Output, under build/release/<version>/:
#   export/<platform>/                        the raw exports + export.log
#   publish/stable/packages/TheOldDays-<version>-windows-x86_64.zip   TheOldDays.exe (+ side files) at the root
#   publish/stable/packages/TheOldDays-<version>-macos-arm64.zip      TheOldDays.app/ at the root
#   publish/stable/packages/TheOldDays-<version>-linux-x86_64.zip     TheOldDays.x86_64 + voice .so at the root
# Each export is validated the way the launcher validates an install, and the
# macOS zip is extracted again with ditto and re-validated. Any manifest from
# an earlier run is deleted: run make_manifest.sh next.
# Needs the Godot 4.7.2 export templates (Editor > Manage Export Templates)
# and the Xcode command line tools. Set GODOT to use another Godot binary.
set -eu
. "$(dirname "$0")/common.sh"

[ $# -gt 0 ] || set -- windows-x86_64 macos-arm64 linux-x86_64
VERSION=$(project_version .)
OUT="$ROOT/build/release/$VERSION"
PACKAGES="$OUT/publish/stable/packages"
BUNDLE_ID="game.theolddays.client"
mkdir -p "$PACKAGES"
rm -f "$OUT/publish/stable/manifest.json" "$OUT/publish/stable/manifest.json.sig"

for platform in "$@"; do
	zip="$PACKAGES/TheOldDays-$VERSION-$platform.zip"
	case "$platform" in
	windows-x86_64)
		echo "Exporting Windows x86_64 ($VERSION)..."
		godot_export . "Windows" "$OUT/export/$platform/TheOldDays.exe"
		validate_windows_exe "$OUT/export/$platform/TheOldDays.exe"
		zip_dir_contents "$OUT/export/$platform" "$zip"
		;;
	macos-arm64)
		echo "Exporting macOS arm64 ($VERSION)..."
		sync_macos_preset_version . "$VERSION"
		tools/release/make_macos_template.sh
		godot_export . "macOS" "$OUT/export/$platform/TheOldDays.app"
		validate_macos_app "$OUT/export/$platform/TheOldDays.app" "$BUNDLE_ID" "$VERSION"
		zip_macos_app "$OUT/export/$platform/TheOldDays.app" "$zip" "$BUNDLE_ID" "$VERSION"
		;;
	linux-x86_64)
		echo "Exporting Linux x86_64 ($VERSION)..."
		godot_export . "Linux" "$OUT/export/$platform/TheOldDays.x86_64"
		validate_linux_exe "$OUT/export/$platform/TheOldDays.x86_64"
		[ -f "$OUT/export/$platform/libtwovoip.linux.template_release.x86_64.so" ] ||
			die "the Linux export has no voice library (addons/twovoip/twovoip.gdextension)"
		zip_dir_contents "$OUT/export/$platform" "$zip"
		;;
	*)
		die "unknown platform \"$platform\" (windows-x86_64, macos-arm64, linux-x86_64)"
		;;
	esac
	echo "  $zip ($(size_of "$zip") bytes)"
done
echo "Next: tools/release/make_manifest.sh --notes \"...\""
