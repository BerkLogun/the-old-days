#!/usr/bin/env bash
# Every launcher and release-tooling test, one after another (about 5 minutes).
#
#   launcher/tests/run_all.sh [path-to-godot]
#
# Prints one line per suite; exits 0 only if all passed. The game's own
# regression suite is tests/run_all.sh in the repository root.
set -u

GODOT="${1:-${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}}"
cd "$(dirname "$0")/../.."
LOGS="$(mktemp -d)"
FAILED=()

run() { # name, command...
	local name=$1
	shift
	local started=$SECONDS
	if "$@" >"$LOGS/$name.log" 2>&1; then
		echo "  [ok]   $name ($((SECONDS - started)) s): $(grep -E '^PASS' "$LOGS/$name.log" | tail -1)"
	else
		echo "  [FAIL] $name ($((SECONDS - started)) s), see $LOGS/$name.log"
		FAILED+=("$name")
	fi
}

echo "Logs: $LOGS"
run core launcher/tests/run_core_test.sh "$GODOT"
run view launcher/tests/run_view_test.sh "$GODOT"
run install launcher/tests/run_install_test.sh "$GODOT"
run launcher launcher/tests/run_launcher_test.sh "$GODOT"
run release tools/release/test_release.sh

if [ ${#FAILED[@]} -eq 0 ]; then
	echo "ALL PASS"
	exit 0
fi
echo "FAILED: ${FAILED[*]}"
exit 1
