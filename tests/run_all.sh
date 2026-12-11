#!/usr/bin/env bash
# Runs the whole regression suite, one test after another (about 7 minutes).
#
#   tests/run_all.sh [path-to-godot]
#
# Single-process tests first (fast, catch script errors), then the
# multi-process network tests. Each test's output goes to a log; this prints
# one line per test and exits 0 only if every test passed.
set -u

GODOT="${1:-${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
LOGS="$(mktemp -d)"
FAILED=()

run() { # name, command...
	local name=$1
	shift
	local started=$SECONDS
	if "$@" >"$LOGS/$name.log" 2>&1; then
		echo "  [ok]   $name ($((SECONDS - started)) s)"
	else
		echo "  [FAIL] $name ($((SECONDS - started)) s), see $LOGS/$name.log"
		FAILED+=("$name")
	fi
}

# The player's own save and identity (user:// of this project): no test may
# change them (docs/PERSISTENCE.md, "Tests").
case "$(uname)" in
Darwin) USER_DATA="$HOME/Library/Application Support/Godot/app_userdata/The Old Days" ;;
*) USER_DATA="${XDG_DATA_HOME:-$HOME/.local/share}/godot/app_userdata/The Old Days" ;;
esac
player_files() {
	for f in save.json save.json.bak identity.cfg; do
		if [ -f "$USER_DATA/$f" ]; then cksum <"$USER_DATA/$f"; else echo "no $f"; fi
	done
}
PLAYER_FILES_BEFORE=$(player_files)

cd "$PROJECT"
echo "Logs: $LOGS"
run local "$GODOT" --headless --path "$PROJECT" res://tests/test_local.tscn
run multiplayer tests/run_multiplayer_test.sh "$GODOT"
run sync tests/run_sync_test.sh "$GODOT"
run impairment tests/run_impairment_test.sh "$GODOT"
run social tests/run_social_test.sh "$GODOT"
run chat tests/run_chat_test.sh "$GODOT"
run voice tests/run_voice_test.sh "$GODOT"
run voice_e2e tests/run_voice_e2e_test.sh "$GODOT"
run lan tests/run_lan_test.sh "$GODOT"
run dedicated tests/run_dedicated_test.sh "$GODOT"
run persistence tests/run_persistence_test.sh "$GODOT"

if [ "$(player_files)" = "$PLAYER_FILES_BEFORE" ]; then
	echo "  [ok]   player_files (the save and identity in $USER_DATA are untouched)"
else
	echo "  [FAIL] player_files: a test changed the save or identity in $USER_DATA"
	FAILED+=(player_files)
fi

if [ ${#FAILED[@]} -eq 0 ]; then
	echo "ALL PASS"
	exit 0
fi
echo "FAILED: ${FAILED[*]}"
exit 1
