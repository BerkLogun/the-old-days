#!/usr/bin/env bash
# Runs the whole regression suite, one test after another (about 6 minutes).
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

if [ ${#FAILED[@]} -eq 0 ]; then
	echo "ALL PASS"
	exit 0
fi
echo "FAILED: ${FAILED[*]}"
exit 1
