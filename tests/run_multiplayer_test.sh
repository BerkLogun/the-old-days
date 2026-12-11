#!/usr/bin/env bash
# Multi-instance networking test: runs real game processes (headless) on
# localhost and checks their logs. Every process quits through the normal
# "close window" path (--quit-after-seconds) except Bob, who is killed.
#
#   tests/run_multiplayer_test.sh [path-to-godot]
#
# Steps (each waits for the previous one to show up in the logs):
#   1. host starts; clients Alice, Bob, Cem join  -> everyone sees 4 players
#   2. Dana tries to join                         -> told the game is full
#   3. Alice quits normally                       -> host and Cem see 3 players
#   4. Bob is killed (simulated crash)            -> host notices via timeout, 2 players
#   5. host quits                                 -> Cem is told "The host closed the game."
set -u
. "$(dirname "$0")/log_errors.sh"

GODOT="${1:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=7791
LOGS="$(mktemp -d)"
PIDS=()
FAILURES=0

start() { # name, quit-after-seconds, extra args...
	local name=$1 seconds=$2
	shift 2
	# The game's own main scene, so it would save like the real game: not here.
	"$GODOT" --headless --path "$PROJECT" \
		-- --name="$name" --port=$PORT --quit-after-seconds="$seconds" --no-persistence "$@" >"$LOGS/$name.log" 2>&1 &
	PIDS+=($!)
}

cleanup() { kill -9 "${PIDS[@]}" 2>/dev/null; }
trap cleanup EXIT

# Each step only looks at log lines written after mark_logs was last called,
# so "3 in world" while leaving isn't confused with "3 in world" while joining.
# (Marks are kept in files: macOS ships bash 3.2, without associative arrays.)
mark_logs() {
	for f in "$LOGS"/*.log; do
		wc -l <"$f" | tr -d ' ' >"${f%.log}.mark"
	done
}
new_lines() { # name
	local mark=0
	[ -f "$LOGS/$1.mark" ] && mark=$(cat "$LOGS/$1.mark")
	tail -n +$((mark + 1)) "$LOGS/$1.log" 2>/dev/null
}

wait_for() { # description, file, pattern, timeout-seconds
	local deadline=$((SECONDS + $4))
	while [ $SECONDS -lt $deadline ]; do
		if new_lines "$2" | grep -qE "$3"; then
			echo "  [ok] $1"
			return 0
		fi
		sleep 0.25
	done
	echo "  [FAIL] $1  (no /$3/ in $2.log after $4 s)"
	FAILURES=$((FAILURES + 1))
	return 1
}

check_absent() { # description, file, pattern  (whole log)
	if grep -qE "$3" "$LOGS/$2.log"; then
		echo "  [FAIL] $1"; grep -E "$3" "$LOGS/$2.log" | head -5 | sed 's/^/         /'
		FAILURES=$((FAILURES + 1))
	else
		echo "  [ok] $1"
	fi
}

echo "Logs: $LOGS"
echo "1. Joining"
start Host 55 --host
wait_for "host is hosting" Host "hosting on port $PORT" 20
start Alice 25 --join=127.0.0.1
start Bob 120 --join=127.0.0.1
BOB_PID=${PIDS[${#PIDS[@]}-1]}
start Cem 120 --join=127.0.0.1
wait_for "host world has 4 players" Host '^\[Players 1\] 4 in world' 20
wait_for "Alice was accepted" Alice 'joined, players' 5
wait_for "Alice sees 4 players" Alice '\] 4 in world' 5
wait_for "Cem sees 4 players" Cem '\] 4 in world' 5
wait_for "host registered Bob by name" Host 'joined as "Bob"' 1

echo "2. Capacity"
mark_logs
start Dana 120 --join=127.0.0.1
wait_for "Dana (5th) is told the game is full" Dana 'connection failed: The game is full' 20
check_absent "Dana never got a player list" Dana 'joined, players'
check_absent "host never spawned Dana" Host 'joined as "Dana"'

echo "3. Leaving (Alice quits 25 s after starting)"
mark_logs
wait_for "host sees a player leave" Host 'player [0-9]+ left' 30
wait_for "it was Alice (her game says she left)" Alice 'leaving the session' 1
wait_for "host world drops to 3" Host '^\[Players 1\] 3 in world' 5
wait_for "Cem sees the world drop to 3" Cem '\] 3 in world' 5

echo "4. Crash / timeout"
mark_logs
kill -9 "$BOB_PID" 2>/dev/null; wait "$BOB_PID" 2>/dev/null
wait_for "host drops crashed Bob (2 players)" Host '^\[Players 1\] 2 in world' 15
wait_for "Cem sees the world drop to 2" Cem '\] 2 in world' 5

echo "5. Host shutdown (host quits 55 s after starting)"
mark_logs
wait_for "Cem is told the host closed the game" Cem 'disconnected: The host closed the game' 45

echo "Errors"
for name in Host Alice Cem Dana; do
	errors=$(log_errors "$LOGS/$name.log")
	if [ -n "$errors" ]; then
		echo "  [FAIL] no errors in $name.log"; echo "$errors" | head -5 | sed 's/^/         /'
		FAILURES=$((FAILURES + 1))
	else
		echo "  [ok] no errors in $name.log"
	fi
done

echo
if [ $FAILURES -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES)"; fi
exit $FAILURES
