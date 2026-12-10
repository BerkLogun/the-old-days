#!/usr/bin/env bash
# The launcher view's headless checks (launcher/tests/test_view.gd): buttons,
# signals, progress, wording and layout for every state.
#
#   launcher/tests/run_view_test.sh [path-to-godot]
#
# Imports the launcher project first (new class_name scripts and resources are
# invisible to a run until then), then exits with the test's status. Both
# steps are killed after a time limit: a parse error can hang a headless run.
set -u

GODOT="${1:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
LOG="$(mktemp)"
trap 'rm -f "$LOG"' EXIT

# Runs "$@" and kills it after $1 seconds (macOS has no timeout(1)).
limited() {
	local seconds=$1
	shift
	"$@" &
	local pid=$!
	( sleep "$seconds" && kill -9 "$pid" 2>/dev/null ) &
	local watchdog=$!
	disown "$watchdog"  # no "Terminated" job notice when it is stopped
	wait "$pid"
	local status=$?
	# The subshell first, then its sleep (or the sleep would linger).
	local sleeper
	sleeper=$(pgrep -P "$watchdog")
	kill "$watchdog" 2>/dev/null
	[ -n "$sleeper" ] && kill $sleeper 2>/dev/null
	return $status
}

if ! limited 180 "$GODOT" --headless --path "$PROJECT" --import >"$LOG" 2>&1; then
	cat "$LOG"
	echo "FAIL (import of $PROJECT failed)"
	exit 1
fi

limited 60 "$GODOT" --headless --path "$PROJECT" res://tests/test_view.tscn 2>&1 | tee "$LOG"
STATUS=${PIPESTATUS[0]}
# Parse errors do not always change the exit code.
if grep -qE '^(SCRIPT ERROR|ERROR): ' "$LOG"; then
	echo "FAIL (errors in the output)"
	[ "$STATUS" -eq 0 ] && STATUS=1
fi
if [ "$STATUS" -ne 0 ] && ! grep -q '^FAIL' "$LOG"; then
	echo "FAIL (exit code $STATUS)"
fi
exit "$STATUS"
