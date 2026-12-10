#!/usr/bin/env bash
# The whole launcher, end to end, against a local update server: first
# install, update, interrupted download + resume, crash recovery, rollback,
# bad signatures, damaged packages, offline starts, mandatory updates.
# macOS only (the packages are .app bundles).
#
#   launcher/tests/run_launcher_test.sh [path-to-godot]
#
# By default it runs the launcher scene headless from the project, and
# installs stand-in game bundles from make_fixture_app.sh (a signed arm64
# app that only sleeps). To run the real thing instead:
#
#   LAUNCHER_BIN=<exported debug launcher executable>
#   PACKAGE_DIR=<dir with TheOldDays-0.6.0-macos-arm64.zip and ...-0.6.1-...>
#   GAME_ARGS="--game:--headless --game:-- --game:--quit-after-seconds=6"
#   WINDOWED=1   with LAUNCHER_BIN: show the launcher's window (not headless)
#   KEEP=1       keep the scratch directory (its path is printed)
#
# Releases are signed by tools/release/make_manifest.sh with a throwaway key;
# the launcher (a debug build) is pointed at its public half with
# OLDDAYS_TEST_PUBLIC_KEY, and at the local server with OLDDAYS_UPDATE_URL.
# Exits 0 only if every check passed.
set -u

GODOT="${1:-${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}}"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
TESTS="$REPO/launcher/tests"
OLD=0.6.0 NEW=0.6.1
PORT="${PORT:-18473}"
GAME_ARGS="${GAME_ARGS:---game:4}"
WORK="$(mktemp -d)"
ROOT="$WORK/install root"   # a space on purpose: the real one has one too
SERVED="$WORK/served"
STABLE="$SERVED/stable"
FAILURES=0
CHECKS=0
SERVER_PID=""

cleanup() {
	stop_server
	pkill -f "$ROOT/versions" 2>/dev/null
	if [ -n "${KEEP:-}" ]; then echo "Kept: $WORK"; else rm -rf "$WORK"; fi
}
trap cleanup EXIT

check() { # description, command...
	local name=$1
	shift
	CHECKS=$((CHECKS + 1))
	if "$@" >/dev/null 2>&1; then
		echo "  [ok] $name"
	else
		echo "  [FAIL] $name"
		FAILURES=$((FAILURES + 1))
	fi
}

start_server() { # extra range_server.py flags...
	stop_server
	: >"$WORK/server.log"
	python3 "$TESTS/range_server.py" --dir "$SERVED" --port "$PORT" --log "$WORK/server.log" "$@" \
		>"$WORK/server.out" 2>&1 &
	SERVER_PID=$!
	for _ in $(seq 50); do
		curl -s -o /dev/null "http://127.0.0.1:$PORT/" && return
		sleep 0.1
	done
	echo "update server did not start"; exit 1
}

stop_server() {
	[ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null && wait "$SERVER_PID" 2>/dev/null
	SERVER_PID=""
}

# Runs the launcher with --auto plus the given arguments; output in $LOG,
# exit status in $STATUS. Extra environment goes in $LAUNCHER_ENV.
launcher() {
	LOG="$WORK/launcher.log"
	local command=("$GODOT" --headless --path "$REPO/launcher")
	[ -n "${LAUNCHER_BIN:-}" ] && command=("$LAUNCHER_BIN" --headless)
	[ -n "${LAUNCHER_BIN:-}" ] && [ -n "${WINDOWED:-}" ] && command=("$LAUNCHER_BIN")
	# shellcheck disable=SC2086
	env OLDDAYS_INSTALL_ROOT="$ROOT" OLDDAYS_UPDATE_URL="http://127.0.0.1:$PORT" \
		OLDDAYS_TEST_PUBLIC_KEY="$WORK/key/public.pem" ${LAUNCHER_ENV:-} \
		"${command[@]}" -- --auto "$@" $GAME_ARGS >"$LOG" 2>&1 &
	local pid=$!
	(sleep 120; kill -9 $pid 2>/dev/null) >/dev/null 2>&1 &
	local watchdog=$!
	wait $pid
	STATUS=$?
	kill $watchdog 2>/dev/null
	wait $watchdog 2>/dev/null
	LAUNCHER_ENV=""
}

publish() { # version, make_manifest.sh flags...
	local version=$1
	shift
	OLDDAYS_SIGNING_KEY="$WORK/key/signing_key.pem" OLDDAYS_PUBLIC_KEY="$WORK/key/public.pem" \
		"$REPO/tools/release/make_manifest.sh" --dir "$STABLE" --version "$version" --protocol 2 \
		--notes "Test release $version." "$@" >"$WORK/manifest.log" 2>&1 \
		|| { echo "make_manifest.sh failed:"; cat "$WORK/manifest.log"; exit 1; }
}

said() { grep -q "LAUNCHER $1" "$LOG"; }
installed() { grep -q "\"version\": *\"$1\"" "$ROOT/current.json"; }
phase() { grep -q "\"phase\": *\"$1\"" "$ROOT/state.json"; }
game_pid() { sed -n 's/.*"pid": *\([0-9]*\).*/\1/p' "$ROOT/run.json"; }
game_running() { kill -0 "$(game_pid)"; }
game_is() { /bin/ps -p "$(game_pid)" -o command= | grep -q "versions/$1/"; }
stop_game() {
	kill "$(game_pid)" 2>/dev/null
	for _ in $(seq 50); do kill -0 "$(game_pid)" 2>/dev/null || return 0; sleep 0.1; done
}
package() { echo "$STABLE/packages/TheOldDays-$1-macos-arm64.zip"; }
no_leftovers() { [ -z "$(ls -A "$ROOT/staging" 2>/dev/null)" ]; }

# --- Setup --------------------------------------------------------------------

mkdir -p "$WORK/key" "$STABLE/packages"
openssl genrsa -out "$WORK/key/signing_key.pem" 3072 2>/dev/null
openssl rsa -in "$WORK/key/signing_key.pem" -pubout -out "$WORK/key/public.pem" 2>/dev/null
if [ -n "${PACKAGE_DIR:-}" ]; then
	cp "$PACKAGE_DIR/TheOldDays-$OLD-macos-arm64.zip" "$PACKAGE_DIR/TheOldDays-$NEW-macos-arm64.zip" \
		"$STABLE/packages/" || exit 1
else
	for version in $OLD $NEW; do
		FIXTURE_PAYLOAD_BYTES=3000000 "$TESTS/make_fixture_app.sh" "$WORK/fixture-$version" $version >/dev/null \
			|| { echo "could not build the fixture app (needs clang)"; exit 1; }
		cp "$WORK/fixture-$version/TheOldDays-$version-macos-arm64.zip" "$STABLE/packages/"
	done
	"$GODOT" --headless --path "$REPO/launcher" --import >/dev/null 2>&1
fi
# The player's data lives outside the install root; it must come through
# everything below untouched.
mkdir -p "$WORK/userdata"
echo "mouse_sensitivity=0.42" >"$WORK/userdata/settings.cfg"
USERDATA_BEFORE=$(cd "$WORK/userdata" && find . -type f -exec shasum -a 256 {} + | sort)
REAL_SETTINGS="$HOME/Library/Application Support/Godot/app_userdata/The Old Days/settings.cfg"
REAL_BEFORE=$(shasum -a 256 "$REAL_SETTINGS" 2>/dev/null)

echo "Launcher end to end (${LAUNCHER_BIN:-project, headless}; packages: ${PACKAGE_DIR:-fixtures})"

echo " Nothing installed, update service down"
launcher
check "says the service is unavailable" said SERVICE_UNAVAILABLE
check "exits with failure, installs nothing" test "$STATUS" -ne 0 -a ! -e "$ROOT/current.json"

echo " First install ($OLD)"
publish $OLD
start_server
launcher
check "downloads, verifies, installs, launches" eval 'said DOWNLOADING && said VERIFYING && said INSTALLING && said LAUNCHING'
check "exit 0 and $OLD is current" eval '[ "$STATUS" -eq 0 ] && installed $OLD'
check "the game process is running from versions/$OLD" game_is $OLD
check "the zip and staging are cleaned up" eval 'no_leftovers && [ -z "$(ls -A "$ROOT/downloads")" ]'
if [ "$(uname)" = Darwin ]; then
	APP="$ROOT/versions/$OLD/TheOldDays.app"
	check "installed bundle: codesign --verify --deep --strict" codesign --verify --deep --strict "$APP"
	check "installed executable is thin arm64" eval '[ "$(lipo -archs "$APP/Contents/MacOS/"*)" = arm64 ]'
	check "installed executable kept its execute permission" eval 'test -x "$APP/Contents/MacOS/"*'
	echo "  [info] quarantine xattr on the installed bundle: $(xattr -p com.apple.quarantine "$APP" 2>/dev/null || echo none)"
fi

stop_game

echo " No update"
: >"$WORK/server.log"
launcher
check "up to date, launches, downloads no package" eval 'said UP_TO_DATE && [ "$STATUS" -eq 0 ] && ! grep -q packages/ "$WORK/server.log"'

echo " Update published while the game runs"
publish $NEW
launcher --no-play
check "says the game is running and does not update" eval 'said GAME_RUNNING && installed $OLD && ! said DOWNLOADING'
stop_game

echo " Update to $NEW: download cut off, then resumed"
publish $NEW
start_server --truncate-after 1000000
launcher --no-play
check "the cut-off download is reported as a failed update" eval 'said UPDATE_FAILED && [ "$STATUS" -ne 0 ]'
check "$OLD is still current, a .part is kept" eval 'installed $OLD && ls "$ROOT/downloads/"*.part'
start_server
launcher --no-play
check "the next start resumes with a Range request" grep -q "packages/.*range=bytes=[1-9][0-9]*- status=206" "$WORK/server.log"
check "$NEW is current, $OLD kept as previous" eval 'installed $NEW && grep -q "\"previous\": *\"$OLD\"" "$ROOT/current.json" && [ -d "$ROOT/versions/$OLD" ]'

echo " Rollback after the new version is damaged (service down)"
stop_server
rm -rf "$ROOT/versions/$NEW/TheOldDays.app/Contents/MacOS"
launcher
check "recovery rolls back to $OLD and says so" eval 'installed $OLD && grep -qi "LAUNCHER SERVICE_UNAVAILABLE.*$OLD" "$LOG"'
check "offline start: $OLD launches" eval '[ "$STATUS" -eq 0 ] && game_is $OLD'
stop_game

echo " Crash at every phase of the update, then recovery"
start_server
for at in downloading verified staged installed; do
	LAUNCHER_ENV="OLDDAYS_FAIL_AT=$at"
	launcher --no-play
	check "stopped dead at '$at': journal says so, $OLD still current" eval 'phase $at && installed $OLD'
	rm -rf "$ROOT/cache"  # so the offline start below has no cached manifest
	stop_server
	launcher
	check "... next start (offline) recovers and $OLD launches" eval '[ "$STATUS" -eq 0 ] && game_is $OLD && no_leftovers'
	stop_game
	start_server
done
LAUNCHER_ENV="OLDDAYS_FAIL_AT=switched"
launcher --no-play
check "stopped dead at 'switched': $NEW is already current" eval 'phase switched && installed $NEW'
launcher
check "... next start finishes the cleanup and $NEW launches" eval '[ "$STATUS" -eq 0 ] && game_is $NEW && phase idle && [ -z "$(ls -A "$ROOT/downloads")" ]'
stop_game

echo " Launcher killed (SIGKILL) during an update"
rm -rf "$ROOT" && launcher --no-play   # fresh install of $NEW...
rm -rf "$ROOT" && publish $OLD && launcher --no-play && publish $NEW   # ...and back to $OLD with $NEW published
(
	for _ in $(seq 2000); do
		if grep -qE '"phase": *"(verified|staged|installed)"' "$ROOT/state.json" 2>/dev/null; then
			pkill -9 -f "OLDDAYS_KILL_MARKER" 2>/dev/null
			break
		fi
		sleep 0.005
	done
) &
KILLER=$!
launcher --no-play --game:OLDDAYS_KILL_MARKER
wait $KILLER 2>/dev/null
KILLED_AT=$(sed -n 's/.*"phase": *"\([a-z]*\)".*/\1/p' "$ROOT/state.json")
if [ "$STATUS" -eq 137 ] || [ "$STATUS" -eq 9 ]; then
	echo "  [info] launcher killed with the journal at '$KILLED_AT'"
	check "after the kill $OLD is still current" installed $OLD
	launcher --no-play
	check "the next start recovers and completes the update to $NEW" eval '[ "$STATUS" -eq 0 ] && installed $NEW && phase idle && no_leftovers'
else
	echo "  [SKIP] the update finished before the kill landed (exit $STATUS); crash recovery is covered by the phase checks above"
	launcher --no-play
fi

echo " Tampered manifest (signature no longer matches)"
cp "$STABLE/manifest.json" "$WORK/manifest.good"
sed -i '' 's/"mandatory": *false/"mandatory": true/' "$STABLE/manifest.json"
rm -rf "$ROOT/cache"
launcher
check "treated as service unavailable, nothing from it is used" eval 'said SERVICE_UNAVAILABLE && grep -q "could not be verified" "$LOG"'
check "the installed game still launches" eval '[ "$STATUS" -eq 0 ] && game_is $NEW'
stop_game
cp "$WORK/manifest.good" "$STABLE/manifest.json"

echo " Corrupted package (0.6.2: a byte changed after signing)"
cp "$(package $NEW)" "$(package 0.6.2)"
publish 0.6.2
SIZE=$(wc -c <"$(package 0.6.2)" | tr -d ' ')
printf 'X' | dd of="$(package 0.6.2)" bs=1 seek=$((SIZE / 2)) conv=notrunc 2>/dev/null
launcher --no-play
check "rejected before extraction (checksum), reported as failed" eval 'said UPDATE_FAILED && ! said INSTALLING && [ "$STATUS" -ne 0 ]'
check "$NEW still current, no .part or staging left" eval 'installed $NEW && no_leftovers && ! ls "$ROOT/downloads/"*.part'

echo " Correctly signed package with the wrong build inside (0.6.3 holding $NEW)"
rm -f "$(package 0.6.2)"
cp "$(package $NEW)" "$(package 0.6.3)"
publish 0.6.3
launcher --no-play
check "extracted, fails bundle validation, reported as failed" eval 'said INSTALLING && said UPDATE_FAILED && [ "$STATUS" -ne 0 ]'
check "$NEW still current and launchable, staging clean" eval 'installed $NEW && no_leftovers && [ ! -d "$ROOT/versions/0.6.3" ]'
rm -f "$(package 0.6.3)"

echo " Package missing on the server (404)"
publish $NEW
rm -rf "$ROOT" && publish $OLD && launcher --no-play && publish $NEW
mv "$(package $NEW)" "$WORK/held.zip"
launcher
check "reported as a failed update (404)" eval 'said UPDATE_FAILED && grep -q "http_404" "$LOG"'
check "$OLD still current" installed $OLD
mv "$WORK/held.zip" "$(package $NEW)"

echo " Launcher too old for the release"
publish $NEW --min-launcher-version 9.0.0 --launcher-url https://example.invalid/launcher
launcher
check "says the launcher is outdated, does not update" eval 'said LAUNCHER_OUTDATED && installed $OLD && ! said DOWNLOADING'
check "the installed game may still be played" eval '[ "$STATUS" -eq 0 ] && game_is $OLD'
stop_game

echo " Mandatory update"
publish $NEW --mandatory
LAUNCHER_ENV="OLDDAYS_FAIL_AT=downloading"
launcher
check "update required; when it fails, $OLD is not started" eval 'said UPDATE_REQUIRED && [ "$STATUS" -ne 0 ] && ! game_running'
stop_server
launcher
check "service down: the cached signed manifest still blocks $OLD" eval 'said SERVICE_UNAVAILABLE && [ "$STATUS" -ne 0 ] && ! game_running'
start_server
launcher
check "service back: updates to $NEW and launches it" eval '[ "$STATUS" -eq 0 ] && installed $NEW && game_is $NEW'
stop_game

echo " Replayed old manifest (server serves $OLD again)"
publish $OLD
launcher
check "no downgrade: $NEW stays and launches" eval '[ "$STATUS" -eq 0 ] && installed $NEW && game_is $NEW && ! said DOWNLOADING'
stop_game

echo " Release withdrawn (server back on $OLD), fresh machine"
rm -rf "$ROOT"
launcher --no-play
check "a new install gets $OLD, the version the server has now" eval '[ "$STATUS" -eq 0 ] && installed $OLD'

echo " Install folder that is not the launcher's"
mkdir -p "$WORK/home/Downloads" && echo mine >"$WORK/home/Downloads/precious.txt"
SAVED_ROOT=$ROOT ROOT="$WORK/home"
launcher
check "refused, and the files in it are untouched" eval '[ "$STATUS" -ne 0 ] && grep -q "already holds other files" "$LOG" && [ "$(cat "$WORK/home/Downloads/precious.txt")" = mine ] && [ ! -e "$WORK/home/staging" ]'
ROOT=$SAVED_ROOT

echo " Second launcher on the same install folder"
echo $$ >"$ROOT/launcher.lock"   # this script stands in for a launcher that is open
launcher --no-play
check "says the launcher is already open and changes nothing" eval '[ "$STATUS" -ne 0 ] && grep -q "Another launcher window" "$LOG" && installed $OLD'
rm -f "$ROOT/launcher.lock"

echo " Player data"
USERDATA_AFTER=$(cd "$WORK/userdata" && find . -type f -exec shasum -a 256 {} + | sort)
check "files next to the install root are untouched" test "$USERDATA_BEFORE" = "$USERDATA_AFTER"
check "the real settings file ($([ -n "$REAL_BEFORE" ] && echo present || echo absent)) is unchanged" \
	test "$REAL_BEFORE" = "$(shasum -a 256 "$REAL_SETTINGS" 2>/dev/null)"
check "the install root holds only the contract's entries" eval \
	'[ -z "$(ls "$ROOT" | grep -vxE "current.json|state.json|run.json|launcher.lock|versions|staging|downloads|cache")" ]'

echo
if [ "$FAILURES" -eq 0 ]; then
	echo "PASS ($CHECKS checks)"
	exit 0
fi
echo "FAIL ($FAILURES of $CHECKS checks); last launcher output:"
tail -20 "$LOG"
exit 1
