#!/usr/bin/env bash
# Writes the signed manifest for the packages build.sh made (step 2 of a
# release), then runs verify_release.sh on the result.
#
#   tools/release/make_manifest.sh --notes "What changed."
#   tools/release/make_manifest.sh --notes-file notes.txt --mandatory --min-game-version 0.6.0
#
#   --notes TEXT | --notes-file FILE   release notes, plain text (default: empty)
#   --mandatory                        every older install must update before playing
#   --min-game-version N.N.N           installs older than this must update (default 0.0.0: nobody)
#   --min-launcher-version N.N.N       default 1.0.0
#   --launcher-url URL                 where to get a newer launcher (https; optional)
#   --protocol N                       network protocol version; default: const
#                                      PROTOCOL_VERSION in game/network/network.gd
#                                      (OLDDAYS_PROTOCOL_VERSION also overrides)
#   --version N.N.N                    default: config/version in project.godot
#   --dir DIR                          the channel directory; default
#                                      build/release/<version>/publish/stable
#
# Every packages/TheOldDays-<version>-<platform>.zip found in DIR goes in the
# manifest (one platform alone is fine). The channel is DIR's name. Signs
# with ~/.olddays-release/signing_key.pem (OLDDAYS_SIGNING_KEY or
# OLDDAYS_KEY_DIR to use another). Output: DIR/manifest.json and
# DIR/manifest.json.sig. Formats: docs/UPDATE_SYSTEM.md.
set -eu
. "$(dirname "$0")/common.sh"

NOTES="" MANDATORY=false MIN_GAME="0.0.0" MIN_LAUNCHER="1.0.0" LAUNCHER_URL=""
PROTOCOL="${OLDDAYS_PROTOCOL_VERSION:-}" VERSION="" DIR=""
while [ $# -gt 0 ]; do
	case "$1" in
	--notes) NOTES="$2"; shift ;;
	--notes-file) NOTES="$(cat "$2")"; shift ;;
	--mandatory) MANDATORY=true ;;
	--min-game-version) MIN_GAME="$2"; shift ;;
	--min-launcher-version) MIN_LAUNCHER="$2"; shift ;;
	--launcher-url) LAUNCHER_URL="$2"; shift ;;
	--protocol) PROTOCOL="$2"; shift ;;
	--version) VERSION="$2"; shift ;;
	--dir) DIR="$2"; shift ;;
	*) die "unknown argument: $1" ;;
	esac
	shift
done

[ -n "$VERSION" ] || VERSION=$(project_version .)
[ -n "$DIR" ] || DIR="build/release/$VERSION/publish/stable"
[ -d "$DIR/packages" ] || die "no $DIR/packages (run tools/release/build.sh first)"
DIR="$(cd "$DIR" && pwd)"
CHANNEL="$(basename "$DIR")"
if [ -z "$PROTOCOL" ]; then
	PROTOCOL=$(sed -n -E 's/^const PROTOCOL_VERSION *(: *int *|:)?= *([0-9]+).*/\2/p' game/network/network.gd)
	[ -n "$PROTOCOL" ] || die "no \"const PROTOCOL_VERSION := N\" in game/network/network.gd (or pass --protocol N)"
fi
for v in "$VERSION" "$MIN_GAME" "$MIN_LAUNCHER"; do
	is_semver "$v" || die "\"$v\" is not a version (N.N.N)"
done
[[ "$PROTOCOL" =~ ^[1-9][0-9]*$ ]] || die "protocol version \"$PROTOCOL\" is not a positive integer"
KEY=$(signing_key)

# One tab-separated line per package: key, platform, arch, url, size, sha256,
# signature. The signature is over the contract's canonical text.
ENTRIES=""
for key in windows-x86_64 macos-arm64 linux-x86_64; do
	url="packages/TheOldDays-$VERSION-$key.zip"
	[ -f "$DIR/$url" ] || continue
	size=$(size_of "$DIR/$url")
	sha=$(sha256_of "$DIR/$url")
	sig=$(printf 'olddays-package-v1\nthe-old-days\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' \
		"$CHANNEL" "${key%%-*}" "${key#*-}" "$VERSION" "$url" "$size" "$sha" |
		openssl dgst -sha256 -sign "$KEY" | openssl base64 -A)
	[ -n "$sig" ] || die "signing $url failed"
	ENTRIES+="$key	${key%%-*}	${key#*-}	$url	$size	$sha	$sig"$'\n'
	echo "  $key: $size bytes, sha256 $sha"
done
[ -n "$ENTRIES" ] || die "no TheOldDays-$VERSION-<platform>.zip in $DIR/packages"

# Python only writes the JSON (escaping of the notes).
CHANNEL="$CHANNEL" VERSION="$VERSION" NOTES="$NOTES" MANDATORY="$MANDATORY" \
MIN_GAME="$MIN_GAME" MIN_LAUNCHER="$MIN_LAUNCHER" LAUNCHER_URL="$LAUNCHER_URL" \
PROTOCOL="$PROTOCOL" ENTRIES="$ENTRIES" python3 - >"$DIR/manifest.json" <<'EOF'
import json, os, sys, time
e = os.environ
manifest = {
	"schema_version": 1,
	"game_id": "the-old-days",
	"channel": e["CHANNEL"],
	"version": e["VERSION"],
	"release_date": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
	"release_notes": e["NOTES"],
	"mandatory": e["MANDATORY"] == "true",
	"min_launcher_version": e["MIN_LAUNCHER"],
	"min_game_version": e["MIN_GAME"],
	"network_protocol_version": int(e["PROTOCOL"]),
}
if e["LAUNCHER_URL"]:
	manifest["launcher_url"] = e["LAUNCHER_URL"]
manifest["packages"] = {}
for line in e["ENTRIES"].splitlines():
	key, platform, arch, url, size, sha, sig = line.split("\t")
	manifest["packages"][key] = {"platform": platform, "arch": arch, "url": url,
			"size": int(size), "sha256": sha, "signature": sig}
json.dump(manifest, sys.stdout, indent=2, ensure_ascii=False)
sys.stdout.write("\n")
EOF

# The signature covers these exact bytes: never edit manifest.json afterwards.
openssl dgst -sha256 -sign "$KEY" -out "$DIR/manifest.json.sig" "$DIR/manifest.json"
echo "Wrote $DIR/manifest.json (+ .sig): $VERSION, protocol $PROTOCOL, mandatory $MANDATORY, min game $MIN_GAME"
tools/release/verify_release.sh "$DIR"
