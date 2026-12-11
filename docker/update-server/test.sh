#!/usr/bin/env bash
# Builds the update server image and checks it on a local port: health,
# cache headers, Range requests, 404s. Needs a running Docker; removes its
# container when done.
#
#   docker/update-server/test.sh
set -eu
cd "$(dirname "$0")"
docker info >/dev/null 2>&1 || { echo "Docker is not running"; exit 1; }
NAME=olddays-updates-test
PORT="${PORT:-18080}"
URL="http://127.0.0.1:$PORT"
# Under the repository's build/ (gitignored): Docker Desktop shares /Users.
mkdir -p ../../build
DATA="$(cd ../../build && pwd)/update-server-test"
rm -rf "$DATA"
mkdir -p "$DATA/stable/packages"
echo '{"fake": "manifest"}' >"$DATA/stable/manifest.json"
head -c 384 /dev/urandom >"$DATA/stable/manifest.json.sig"
head -c 100000 /dev/urandom >"$DATA/stable/packages/TheOldDays-9.9.9-macos-arm64.zip"
echo "half-uploaded" >"$DATA/stable/.manifest.json.new"
echo "half-uploaded" >"$DATA/stable/packages/.TheOldDays-9.9.9-windows-x86_64.zip.tmp"
ZIP=stable/packages/TheOldDays-9.9.9-macos-arm64.zip

docker build -q -t "$NAME" . >/dev/null
docker rm -f "$NAME" >/dev/null 2>&1 || true
docker run -d --name "$NAME" -p "127.0.0.1:$PORT:8080" -v "$DATA:/srv/updates:ro" "$NAME" >/dev/null
trap 'docker rm -f "$NAME" >/dev/null; rm -rf "$DATA"' EXIT
for _ in $(seq 50); do
	curl -fs "$URL/healthz" >/dev/null 2>&1 && break
	sleep 0.2
done

check() { # name, command...
	local name="$1"
	shift
	if "$@" >/dev/null 2>&1; then echo "ok   $name"; else echo "FAIL $name"; exit 1; fi
}
status() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
header() { curl -s -D - -o /dev/null "$2" | tr -d '\r' | grep -i "^$1:" | cut -d' ' -f2-; }   # header name, url
same() { curl -fs "$@" >"$DATA/../update-server-test.got" && cmp "$DATA/../update-server-test.got" "$DATA/../update-server-test.want"; }
want() { "$@" >"$DATA/../update-server-test.want"; }

check "/healthz is 200 ok" test "$(curl -fs "$URL/healthz")" = ok
check "runs as a non-root user" test "$(docker exec "$NAME" id -u)" != 0
want cat "$DATA/stable/manifest.json"
check "manifest is served intact" same "$URL/stable/manifest.json"
check "manifest is no-cache" test "$(header cache-control "$URL/stable/manifest.json")" = "no-cache"
want cat "$DATA/stable/manifest.json.sig"
check "signature is served intact" same "$URL/stable/manifest.json.sig"
check "signature is no-cache" test "$(header cache-control "$URL/stable/manifest.json.sig")" = "no-cache"
want cat "$DATA/$ZIP"
check "package is served intact" same "$URL/$ZIP"
check "package is cached forever" test "$(header cache-control "$URL/$ZIP")" = "public, max-age=31536000, immutable"
check "package advertises Range support" test "$(header accept-ranges "$URL/$ZIP")" = bytes
check "Range 0-99 is 206" test "$(status -r 0-99 "$URL/$ZIP")" = 206
want head -c 100 "$DATA/$ZIP"
check "Range 0-99 returns the first 100 bytes" same -r 0-99 "$URL/$ZIP"
want tail -c 40000 "$DATA/$ZIP"
check "Range 60000- returns the rest (a resumed download)" same -r 60000- "$URL/$ZIP"
check "package is not gzipped" test -z "$(curl -s -D - -o /dev/null -H 'Accept-Encoding: gzip' "$URL/$ZIP" | grep -i '^content-encoding:')"
for path in / /stable /stable/ /stable/packages/ /stable/nope.json /stable/packages/nope.zip \
		/stable/.manifest.json.new /stable/packages/.TheOldDays-9.9.9-windows-x86_64.zip.tmp /nginx.conf; do
	check "$path is 404" test "$(status "$URL$path")" = 404
done
check "/servers.json is 404 while there is none" test "$(status "$URL/servers.json")" = 404
echo '{"version": 1, "servers": []}' >"$DATA/servers.json"
want cat "$DATA/servers.json"
check "server list is served intact" same "$URL/servers.json"
check "server list is no-cache" test "$(header cache-control "$URL/servers.json")" = "no-cache"
check "server list is JSON" test "$(header content-type "$URL/servers.json")" = "application/json"
check "/stable/servers.json is 404" test "$(status "$URL/stable/servers.json")" = 404
check "POST is 405" test "$(status -X POST "$URL/stable/manifest.json")" = 405
check "no nginx version in the Server header" test "$(header server "$URL/healthz")" = nginx
rm -f "$DATA/../update-server-test.got" "$DATA/../update-server-test.want"
echo "Update server image OK."
