#!/usr/bin/env bash
# Uploads a verified release to the update server's data directory (the last
# step of a release). Players see it the moment the manifest is renamed in.
#
#   OLDDAYS_UPDATE_SSH=user@host OLDDAYS_UPDATE_PATH=/srv/olddays-updates \
#     tools/release/publish.sh                      build/release/<version>/publish/stable
#   tools/release/publish.sh <channel dir>          another release directory (a rollback)
#   tools/release/publish.sh --local <dir> [...]    copy into a local directory instead of SSH
#   tools/release/publish.sh --allow-older [...]    let the manifest's version go down
#
# OLDDAYS_UPDATE_PATH (or --local's <dir>) is the directory the server serves:
# the release lands in <dir>/<channel>/. Order:
#   1. verify_release.sh; nothing is touched if it fails.
#   2. Packages, each under a temporary name, then renamed. A package that is
#      already there is skipped if identical and REFUSED if different:
#      published packages are immutable (bump the version instead).
#   3. manifest.json.sig and manifest.json, both under temporary names, then
#      renamed: the signature first, the manifest last. Between the two
#      renames (one command, milliseconds) the server has the new signature
#      with the old manifest; a launcher that fetches right then sees a bad
#      signature, reports "update service unavailable", keeps its install and
#      is fine on the next try.
#   4. Read back: over SSH the manifest and signature are fetched from
#      OLDDAYS_UPDATE_URL (default: UPDATE_BASE_URL in launcher/core/config.gd,
#      https only) and compared, and the first 100 bytes of each package are
#      fetched with a Range request; with --local the files are compared.
# The target needs sha256sum (Linux has it); this Mac needs ssh, scp and curl.
set -eu
. "$(dirname "$0")/common.sh"
cd "$OLDPWD"

LOCAL="" ALLOW_OLDER=0 SRC=""
while [ $# -gt 0 ]; do
	case "$1" in
	--local) LOCAL="$2"; shift ;;
	--allow-older) ALLOW_OLDER=1 ;;
	-*) die "unknown argument: $1" ;;
	*) SRC="$1" ;;
	esac
	shift
done
[ -n "$SRC" ] || SRC="$ROOT/build/release/$(project_version "$ROOT")/publish/stable"
[ -d "$SRC" ] || die "no release directory $SRC"
SRC="$(cd "$SRC" && pwd)"
CHANNEL="$(basename "$SRC")"

if [ -n "$LOCAL" ]; then
	mkdir -p "$LOCAL"
	BASE="$(cd "$LOCAL" && pwd)"
	WHERE="$BASE"
else
	SSH="${OLDDAYS_UPDATE_SSH:?set OLDDAYS_UPDATE_SSH (user@host) or use --local <dir>}"
	BASE="${OLDDAYS_UPDATE_PATH:?set OLDDAYS_UPDATE_PATH (the served directory on the host)}"
	URL="${OLDDAYS_UPDATE_URL:-$(sed -n 's/^const UPDATE_BASE_URL := "\(.*\)"$/\1/p' "$ROOT/launcher/core/config.gd")}"
	URL="${URL%/}"
	[[ "$URL" == https://* ]] || die "update URL \"$URL\" is not https://"
	WHERE="$SSH:$BASE"
fi
# The path goes into remote shell commands unquoted, so keep it plain.
[[ "$BASE" =~ ^/[A-Za-z0-9_./-]+$ ]] || die "target path \"$BASE\" must be absolute, without spaces or special characters"
T="$BASE/$CHANNEL"

run() { if [ -n "$LOCAL" ]; then sh -c "$1"; else ssh "$SSH" "$1"; fi; }           # a command on the target
put() { if [ -n "$LOCAL" ]; then cp "$1" "$2"; else scp -q "$1" "$SSH:$2"; fi; }   # local file -> target path
manifest_field() { python3 -c 'import json, sys
m = json.load(sys.stdin)
print(m["version"] if sys.argv[1] == "version" else "\n".join(p["url"] for p in m["packages"].values()))' "$1"; }
version_lt() {
	[ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" = "$1" ]
}

echo "1/4 Verifying $SRC"
"$ROOT/tools/release/verify_release.sh" "$SRC" || die "release does not verify; nothing was published"
VERSION=$(manifest_field version <"$SRC/manifest.json")
URLS=$(manifest_field urls <"$SRC/manifest.json")
case "$URLS" in *https://*) die "a package has an absolute URL; this script only publishes packages/ files" ;; esac

LIVE=$(run "cat $T/manifest.json 2>/dev/null || true" | manifest_field version 2>/dev/null || true)
if [ -n "$LIVE" ] && version_lt "$VERSION" "$LIVE" && [ "$ALLOW_OLDER" = 0 ]; then
	die "$WHERE serves $LIVE, newer than $VERSION (--allow-older to publish anyway; launchers never downgrade)"
fi
echo "    $WHERE/$CHANNEL: ${LIVE:-nothing} -> $VERSION"

echo "2/4 Packages"
run "mkdir -p $T/packages"
for url in $URLS; do
	name="$(basename "$url")"
	sha=$(sha256_of "$SRC/$url")
	there=$(run "[ ! -e $T/$url ] || sha256sum $T/$url | cut -d' ' -f1")
	if [ "$there" = "$sha" ]; then
		echo "    $name: already published, identical"
		continue
	fi
	[ -z "$there" ] || die "$name is already published with different content; packages are immutable (nothing changed, manifest not published)"
	put "$SRC/$url" "$T/packages/.$name.tmp"
	run "chmod 644 $T/packages/.$name.tmp && mv $T/packages/.$name.tmp $T/$url"
	[ "$(run "sha256sum $T/$url | cut -d' ' -f1")" = "$sha" ] || die "$name arrived damaged; manifest not published"
	echo "    $name: uploaded"
done

echo "3/4 Manifest (signature first, manifest last)"
put "$SRC/manifest.json.sig" "$T/.manifest.json.sig.new"
put "$SRC/manifest.json" "$T/.manifest.json.new"
run "chmod 644 $T/.manifest.json.sig.new $T/.manifest.json.new && mv $T/.manifest.json.sig.new $T/manifest.json.sig && mv $T/.manifest.json.new $T/manifest.json"

echo "4/4 Reading it back"
if [ -n "$LOCAL" ]; then
	cmp "$SRC/manifest.json" "$T/manifest.json" && cmp "$SRC/manifest.json.sig" "$T/manifest.json.sig" ||
		die "published manifest differs from the release"
else
	WORK="$(mktemp -d)"
	trap 'rm -rf "$WORK"' EXIT
	for f in manifest.json manifest.json.sig; do
		curl -fsS -o "$WORK/$f" "$URL/$CHANNEL/$f" || die "cannot fetch $URL/$CHANNEL/$f"
		cmp "$SRC/$f" "$WORK/$f" || die "$URL/$CHANNEL/$f differs from the release"
	done
	for url in $URLS; do
		curl -fsS -r 0-99 -o "$WORK/head" "$URL/$CHANNEL/$url" || die "cannot fetch $URL/$CHANNEL/$url"
		head -c 100 "$SRC/$url" | cmp - "$WORK/head" || die "$URL/$CHANNEL/$url: Range request did not return the package's first 100 bytes"
	done
fi
echo "Published $VERSION to $WHERE/$CHANNEL"
