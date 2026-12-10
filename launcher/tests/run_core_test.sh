#!/usr/bin/env bash
# Runs the launcher's core tests (tests/test_core.gd): Semver, UpdateManifest,
# UpdatePolicy, and Downloader against local range_server.py processes.
# Needs python3; openssl is optional (its interop check prints SKIP without it).
# Usage: launcher/tests/run_core_test.sh [path/to/godot] [-- --only=<section>]
# Exits with the test's status.
set -u
GODOT="${1:-/Applications/Godot.app/Contents/MacOS/Godot}"
[ $# -gt 0 ] && shift
LAUNCHER="$(cd "$(dirname "$0")/.." && pwd)"

# New class_name scripts are only visible to a headless run after an import.
"$GODOT" --headless --path "$LAUNCHER" --import >/dev/null 2>&1

# The test has its own 120 s guard; this one covers a Godot that never gets
# that far (a parse error in a loaded script can hang a headless run).
"$GODOT" --headless --path "$LAUNCHER" res://tests/test_core.tscn "$@" &
PID=$!
# Polls rather than sleeping 180 s in one go, so it is gone a second after the
# test ends; its output is detached so it never holds a caller's pipe open.
( for _ in $(seq 180); do sleep 1; kill -0 "$PID" 2>/dev/null || exit 0; done; kill -9 "$PID" ) >/dev/null 2>&1 &
wait "$PID"
STATUS=$?
[ "$STATUS" -gt 128 ] && echo "FAIL (the test run was killed after 180 s)"
exit "$STATUS"
