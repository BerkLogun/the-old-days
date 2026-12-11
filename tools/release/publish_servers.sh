#!/usr/bin/env bash
# Puts the game's server list (docker/update-server/servers.json, or the file
# given) on the update server. Games pick it up the next time the main menu
# opens; no release needed. See docs/UPDATE_SERVER.md, "Server list".
#
#   OLDDAYS_UPDATE_SSH=user@host OLDDAYS_UPDATE_PATH=/srv/olddays-updates \
#     tools/release/publish_servers.sh [servers.json]
#   tools/release/publish_servers.sh --local <dir> [servers.json]
#
# The file is checked first (the same rules as game/network/server_list.gd;
# the game would skip a bad entry, this refuses the file), uploaded under a
# temporary name and renamed in, then read back over HTTPS.
set -eu
. "$(dirname "$0")/common.sh"
cd "$OLDPWD"

LOCAL="" FILE=""
while [ $# -gt 0 ]; do
	case "$1" in
	--local) LOCAL="$2"; shift ;;
	-*) die "unknown argument: $1" ;;
	*) FILE="$1" ;;
	esac
	shift
done
[ -n "$FILE" ] || FILE="$ROOT/docker/update-server/servers.json"
[ -f "$FILE" ] || die "no file $FILE"

python3 - "$FILE" <<'PY' || die "$FILE is not a valid server list; nothing was published"
import json, sys
data = json.load(open(sys.argv[1]))
assert data.get("version") == 1, "version must be 1"
servers = data.get("servers")
assert isinstance(servers, list) and 0 < len(servers) <= 20, "servers must list 1 to 20 servers"
for s in servers:
    assert isinstance(s.get("name"), str) and s["name"].strip(), f"name missing: {s}"
    assert isinstance(s.get("address"), str) and s["address"].strip() and " " not in s["address"].strip(), f"bad address: {s}"
    assert isinstance(s.get("port"), int) and 1024 <= s["port"] <= 65535, f"bad port: {s}"
print(f"{len(servers)} server(s): " + ", ".join(f'{s["name"]} {s["address"]}:{s["port"]}' for s in servers))
PY

if [ -n "$LOCAL" ]; then
	mkdir -p "$LOCAL"
	cp "$FILE" "$LOCAL/.servers.json.new" && mv "$LOCAL/.servers.json.new" "$LOCAL/servers.json"
	cmp "$FILE" "$LOCAL/servers.json" || die "read-back differs"
	echo "Server list copied to $LOCAL/servers.json."
	exit 0
fi
SSH="${OLDDAYS_UPDATE_SSH:?set OLDDAYS_UPDATE_SSH (user@host) or use --local <dir>}"
BASE="${OLDDAYS_UPDATE_PATH:?set OLDDAYS_UPDATE_PATH (the served directory on the host)}"
[[ "$BASE" =~ ^/[A-Za-z0-9_./-]+$ ]] || die "target path \"$BASE\" must be absolute, without spaces or special characters"
URL="${OLDDAYS_UPDATE_URL:-$(sed -n 's/^const UPDATE_BASE_URL := "\(.*\)"$/\1/p' "$ROOT/launcher/core/config.gd")}"
URL="${URL%/}"
[[ "$URL" == https://* ]] || die "update URL \"$URL\" is not https://"

scp -q "$FILE" "$SSH:$BASE/.servers.json.new"
ssh "$SSH" "chmod 644 $BASE/.servers.json.new && mv $BASE/.servers.json.new $BASE/servers.json"
GOT="$(mktemp)"
trap 'rm -f "$GOT"' EXIT
curl -fsS "$URL/servers.json" -o "$GOT" || die "$URL/servers.json could not be read back (is the update server image 2 or newer?)"
cmp -s "$FILE" "$GOT" || die "$URL/servers.json differs from $FILE"
echo "Server list live at $URL/servers.json."
