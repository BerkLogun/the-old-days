#!/usr/bin/env bash
# The install side of the launcher (launcher/install): adapters, journal,
# crash recovery, rollback. See tests/test_install.gd for what is covered.
#
#   launcher/tests/run_install_test.sh [path-to-godot]
#
# Imports the launcher project first (new class_name scripts are only known
# to a headless run after an import), then runs the test scene. Exits with
# the test's status; a run that hangs (a parse error can do that) is killed
# after WATCHDOG_SEC and counts as a failure.
set -u

GODOT="${1:-${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}}"
LAUNCHER="$(cd "$(dirname "$0")/.." && pwd)"
WATCHDOG_SEC="${WATCHDOG_SEC:-900}"

if [ ! -x "$GODOT" ]; then
	echo "Godot not found at $GODOT (pass its path as the first argument)" >&2
	exit 2
fi

# with_watchdog <seconds> <command...>: runs the command, kills it if it is
# still running after that long.
with_watchdog() {
	local limit="$1"
	shift
	"$@" &
	local pid=$!
	# Its output goes nowhere: a sleep left holding our stdout would keep a
	# pipe reading this script open long after the test is done.
	( sleep "$limit"; kill -9 "$pid" 2>/dev/null ) >/dev/null 2>&1 &
	local watchdog=$!
	wait "$pid"
	local status=$?
	kill "$watchdog" 2>/dev/null
	wait "$watchdog" 2>/dev/null
	return "$status"
}

with_watchdog 120 "$GODOT" --headless --path "$LAUNCHER" --import >/dev/null 2>&1
with_watchdog "$WATCHDOG_SEC" "$GODOT" --headless --path "$LAUNCHER" res://tests/test_install.tscn
STATUS=$?
if [ "$STATUS" -ne 0 ]; then
	echo "install test FAILED (exit $STATUS)" >&2
fi
exit "$STATUS"
