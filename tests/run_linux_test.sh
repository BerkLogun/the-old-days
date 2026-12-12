#!/usr/bin/env bash
# The Linux x86_64 build, end to end, in an x86_64 Linux container (Docker;
# on Apple Silicon it runs under emulation, so it is slow):
#   - tools/release/build.sh linux-x86_64 makes the real game package
#   - a debug export of the launcher installs it from a local update server
#     (signed with a throwaway key) and starts it
#   - the installed game joins a dedicated server running on this Mac
# Checks: the package validates and installs, the executable keeps its
# execute bit, the game joins the server, the voice library (TwoVoIP) loads,
# and the game's log has no script errors. A headless container has no
# window, sound card or microphone: those need a real Linux desktop.
#
#   tests/run_linux_test.sh            KEEP=1 keeps the scratch directory
#
# Needs Docker and the Godot 4.7.2 export templates. Not in run_all.sh.
set -u
. "$(dirname "$0")/log_errors.sh"

GODOT="${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=$(sed -n 's/^config\/version="\(.*\)"/\1/p' "$REPO/project.godot")
PROTOCOL=$(sed -n 's/^const PROTOCOL_VERSION := \([0-9]*\).*/\1/p' "$REPO/game/network/network.gd")
IMAGE="${IMAGE:-ubuntu:24.04}"
UPDATE_PORT="${UPDATE_PORT:-18474}"
GAME_PORT="${GAME_PORT:-7813}"
WORK="$(mktemp -d)"
SERVER_PID="" HTTP_PID=""
FAILURES=0

cleanup() {
	kill "$SERVER_PID" "$HTTP_PID" 2>/dev/null
	if [ -n "${KEEP:-}" ]; then echo "Kept: $WORK"; else rm -rf "$WORK"; fi
}
trap cleanup EXIT
ok() { echo "  [ok] $1"; }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }
check() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else fail "$1"; fi; }
die() { echo "FAIL: $*"; exit 1; }

docker info >/dev/null 2>&1 || die "Docker is not running"
echo "Linux build test ($VERSION, protocol $PROTOCOL); scratch: $WORK"

echo " Building"
"$REPO/tools/release/build.sh" linux-x86_64 >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; die "build.sh linux-x86_64"; }
PACKAGE="$REPO/build/release/$VERSION/publish/stable/packages/TheOldDays-$VERSION-linux-x86_64.zip"
ok "build.sh linux-x86_64 made $(basename "$PACKAGE") ($(wc -c <"$PACKAGE" | tr -d ' ') bytes)"
check "the package holds the executable and the voice library" \
	'unzip -l "$PACKAGE" | grep -q " TheOldDays.x86_64$" && unzip -l "$PACKAGE" | grep -q "libtwovoip.linux.template_release.x86_64.so"'
mkdir -p "$WORK/bin" "$WORK/key" "$WORK/served/stable/packages"
"$GODOT" --headless --path "$REPO/launcher" --export-debug "Linux" "$WORK/bin/TheOldDaysLauncher.x86_64" \
	>"$WORK/launcher-export.log" 2>&1
[ -x "$WORK/bin/TheOldDaysLauncher.x86_64" ] && ! grep -q ERROR "$WORK/launcher-export.log" ||
	{ cat "$WORK/launcher-export.log"; die "debug export of the Linux launcher"; }
ok "debug export of the Linux launcher"

echo " Publishing to a local update server"
openssl genrsa -out "$WORK/key/signing_key.pem" 3072 2>/dev/null
openssl rsa -in "$WORK/key/signing_key.pem" -pubout -out "$WORK/key/public.pem" 2>/dev/null
cp "$PACKAGE" "$WORK/served/stable/packages/"
OLDDAYS_SIGNING_KEY="$WORK/key/signing_key.pem" OLDDAYS_PUBLIC_KEY="$WORK/key/public.pem" \
	"$REPO/tools/release/make_manifest.sh" --dir "$WORK/served/stable" --version "$VERSION" \
	--protocol "$PROTOCOL" --notes "Linux test release." >"$WORK/manifest.log" 2>&1 ||
	{ cat "$WORK/manifest.log"; die "make_manifest.sh"; }
check "the signed manifest has a linux-x86_64 entry" 'grep -q "\"linux-x86_64\"" "$WORK/served/stable/manifest.json"'
python3 "$REPO/launcher/tests/range_server.py" --dir "$WORK/served" --port "$UPDATE_PORT" \
	--log "$WORK/http.log" >"$WORK/http.out" 2>&1 &
HTTP_PID=$!

echo " Dedicated server on this Mac"
"$GODOT" --headless --path "$REPO" -- --server --port="$GAME_PORT" --data-dir="$WORK/serverdata" \
	>"$WORK/server.log" 2>&1 &
SERVER_PID=$!
sleep 4

echo " Launcher and game in $IMAGE (linux/amd64)"
# The launcher exits once the game is started; the container stays up until
# the game quits by itself, then prints what the install looks like.
docker run --rm --platform linux/amd64 --add-host=host.docker.internal:host-gateway \
	-v "$WORK/bin:/opt/launcher:ro" -v "$WORK/key:/key:ro" \
	-e OLDDAYS_UPDATE_URL="http://host.docker.internal:$UPDATE_PORT" \
	-e OLDDAYS_TEST_PUBLIC_KEY=/key/public.pem \
	"$IMAGE" bash -c '
		/opt/launcher/TheOldDaysLauncher.x86_64 --headless -- --auto \
			--game:--headless --game:-- --game:--join=host.docker.internal --game:--port='"$GAME_PORT"' \
			--game:--name=Tux --game:--no-persistence --game:--quit-after-seconds=60 >/tmp/launcher.log 2>&1
		echo "LAUNCHER_EXIT $?"
		root="$HOME/.local/share/TheOldDays"
		pid=$(sed -n "s/.*\"pid\": *\([0-9]*\).*/\1/p" "$root/run.json")
		# Started again while the game runs, then after it quit.
		/opt/launcher/TheOldDaysLauncher.x86_64 --headless -- --auto --no-play 2>&1 |
			grep -q "LAUNCHER GAME_RUNNING" && echo "WHILE_RUNNING game running"
		for _ in $(seq 180); do [ -d "/proc/$pid" ] || break; sleep 1; done
		/opt/launcher/TheOldDaysLauncher.x86_64 --headless -- --auto --no-play 2>&1 |
			grep -q "LAUNCHER GAME_RUNNING" || echo "AFTER_EXIT not running"
		echo "--- launcher"; cat /tmp/launcher.log
		echo "--- install"; cat "$root/current.json"; ls -l "$root/versions/"*/
	' >"$WORK/container.log" 2>&1
echo "  container output: $WORK/container.log"

check "the launcher exits 0" 'grep -q "^LAUNCHER_EXIT 0$" "$WORK/container.log"'
check "it installs into ~/.local/share/TheOldDays and launches" \
	'grep -q "LAUNCHER INSTALLING" "$WORK/container.log" && grep -q "LAUNCHER LAUNCHING" "$WORK/container.log"'
check "$VERSION is current" 'grep -q "\"version\": *\"$VERSION\"" "$WORK/container.log"'
check "the installed executable is -rwxr-xr-x" 'grep -q "^-rwxr-xr-x .* TheOldDays.x86_64$" "$WORK/container.log"'
check "started again while the game runs, the launcher says GAME_RUNNING" 'grep -q "^WHILE_RUNNING game running$" "$WORK/container.log"'
check "started again after the game quit, it does not" 'grep -q "^AFTER_EXIT not running$" "$WORK/container.log"'
check "the server saw Tux join" 'grep -q "joined as \"Tux\"" "$WORK/server.log"'
# The game's stdout is the launcher's (it is a child process): Tux's lines
# are in the launcher log inside container.log.
check "the game joined (its own log says so)" 'grep -q "\[Network client .*joined, players" "$WORK/container.log"'
check "the voice library loaded (no \"voice chat unavailable\")" \
	'! grep -q "voice chat unavailable" "$WORK/container.log" && ! grep -qi "libtwovoip.*\(cannot\|can.t open\|error\)" "$WORK/container.log"'
check "Tux left when the game quit" 'grep -q "player [0-9]* left" "$WORK/server.log"'
# Godot 4.7.2's Linux release template logs one "Attempt to disconnect a
# nonexistent connection ... tree_exited, callable: ''" per cached node at
# exit (docs/KNOWN_ISSUES.md); the macOS release build of the same game does
# not. Exactly that line is let through.
if errors=$(log_errors "$WORK/container.log" |
	grep -v "Attempt to disconnect a nonexistent connection from .*Signal: 'tree_exit\(ed\|ing\)', callable: ''") ; then
	fail "errors in the game's log:"; echo "$errors" | head -10
else
	ok "no errors in the game's log"
fi

echo
if [ "$FAILURES" -eq 0 ]; then echo "PASS"; exit 0; fi
echo "FAIL ($FAILURES)"; KEEP=1; exit 1
