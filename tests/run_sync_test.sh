#!/usr/bin/env bash
# Movement / orientation / animation sync test over real ENet connections.
#
#   tests/run_sync_test.sh [path-to-godot]
#
# Host and Alice both walk, turn, look up, sprint and jump (tests/sync_probe.gd);
# Cem only watches. Alice's movement reaches Cem through the host's relay.
# Checks, for every observer/player pair:
#   - the player moved, turned (yaw) and looked up (head pitch) on the observer's screen
#   - motion was smooth: at most 2 catch-up frames (>8 m/s), almost no freezes
#   - WALK, RUN and AIR animation states were shown
#   - final position matches the player's own final position (within 5 cm)
#
# IMPAIR="--latency=50 --jitter=15 --loss=2" tests/run_sync_test.sh
#   sends Alice's and Cem's traffic through tests/udp_impair.py with those
#   settings (see there), to check the same things over a bad connection.
# EXTRA_ARGS="--physics-hz=30" passes options to all three games (benchmarks).
# SERVER=92.5.57.199:7777 tests against that (dedicated) server instead of a
#   local host: Alice and Bob walk, Cem watches, all three join it (with
#   IMPAIR through the proxy). Each client also reports its round-trip time
#   and snapshot loss ([Probe link]). The server must have 3 free slots.
set -u
. "$(dirname "$0")/log_errors.sh"

GODOT="${1:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=7793
LOGS="$(mktemp -d)"
PIDS=()
FAILURES=0

start() { # name, args...
	local name=$1
	shift
	"$GODOT" --headless --path "$PROJECT" res://tests/sync_probe.tscn \
		-- --name="$name" --port=$PORT --probe-players=3 --quit-after-seconds=40 ${EXTRA_ARGS:-} "$@" >"$LOGS/$name.log" 2>&1 &
	PIDS+=($!)
}
PROXY_PID=""
cleanup() { kill -9 "${PIDS[@]}" 2>/dev/null; [ -n "$PROXY_PID" ] && kill -9 "$PROXY_PID" 2>/dev/null; }
trap cleanup EXIT

echo "Logs: $LOGS"
JOIN_HOST=127.0.0.1
JOIN_PORT=$PORT
TARGET_HOST=127.0.0.1
if [ -n "${SERVER:-}" ]; then
	TARGET_HOST=${SERVER%:*}; PORT=${SERVER##*:}
	JOIN_HOST=$TARGET_HOST; JOIN_PORT=$PORT
	echo "Server: $SERVER (remote, no local host)"
else
	start Host --host --probe-walk
fi
if [ -n "${IMPAIR:-}" ]; then
	JOIN_HOST=127.0.0.1
	JOIN_PORT=7794
	# shellcheck disable=SC2086
	python3 "$PROJECT/tests/udp_impair.py" --listen=$JOIN_PORT --target-host=$TARGET_HOST --target=$PORT $IMPAIR \
		>"$LOGS/impair.log" 2>&1 &
	PROXY_PID=$!
	echo "Clients connect through udp_impair.py $IMPAIR"
fi
[ -n "${SERVER:-}" ] || sleep 2
start Alice --join=$JOIN_HOST --probe-walk --port=$JOIN_PORT
[ -n "${SERVER:-}" ] && start Bob --join=$JOIN_HOST --probe-walk --port=$JOIN_PORT
start Cem --join=$JOIN_HOST --port=$JOIN_PORT
for pid in "${PIDS[@]}"; do wait "$pid"; done
if [ -n "$PROXY_PID" ]; then
	kill -TERM "$PROXY_PID"; wait "$PROXY_PID" 2>/dev/null; PROXY_PID=""
	sed 's/^/  /' "$LOGS/impair.log"
fi

ok() { echo "  [ok] $1"; }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }

self_line() { grep '^\[Probe self\]' "$LOGS/$1.log"; }
id_of() { self_line "$1" | sed -E 's/.*id=([0-9]+).*/\1/'; }
final_of() { self_line "$1" | sed -E 's/.*final=([^ ]+).*/\1/'; }

# The other walker: the local host, or Bob on a remote server.
OTHER=Host; [ -n "${SERVER:-}" ] && OTHER=Bob
OTHER_ID=$(id_of $OTHER); ALICE_ID=$(id_of Alice)
[ -n "$OTHER_ID" ] && [ -n "$ALICE_ID" ] && [ -n "$(id_of Cem)" ] || { echo "Probes did not report; see $LOGS"; exit 1; }

check_pair() { # observer, walker-name, walker-id
	local line field
	line=$(grep "^\[Probe saw\] peer=$3 " "$LOGS/$1.log")
	echo "$1 watching $2"
	if [ -z "$line" ]; then fail "$1 has no record of $2"; return; fi
	field() { echo "$line" | sed -E "s/.* $1=([^ ]+).*/\1/"; }
	awk -v v="$(field moved)" 'BEGIN { exit !(v > 5) }' && ok "moved $(field moved) m" || fail "moved only $(field moved) m"
	# Fastest real movement is a sprint (6 m/s). A frame above 8 m/s is a visible
	# jump. With several game instances sharing one CPU, an occasional hitch
	# (no update for >100 ms) causes one such catch-up frame; allow two.
	awk -v v="$(field spikes)" 'BEGIN { exit !(v <= 2) }' \
		&& ok "no visible jumps ($(field spikes) catch-up frames, fastest $(field max_speed) m/s)" \
		|| fail "jumpy: $(field spikes) frames faster than 8 m/s (fastest $(field max_speed) m/s)"
	awk -v v="$(field stall)" 'BEGIN { exit !(v < 0.1) }' && ok "smooth (stall ratio $(field stall))" \
		|| fail "choppy: stall ratio $(field stall)"
	for state in WALK RUN AIR; do
		echo "$(field states)" | grep -q "$state" && ok "showed $state" || fail "never showed $state (saw $(field states))"
	done
	awk -v v="$(field yaw)" 'BEGIN { exit !(v > 0.95 && v < 1.05) }' && ok "turned (yaw $(field yaw))" \
		|| fail "yaw $(field yaw), expected 1.0"
	awk -v v="$(field head_pitch)" 'BEGIN { exit !(v > 0.25) }' && ok "head looks up (pitch $(field head_pitch))" \
		|| fail "head pitch $(field head_pitch), expected > 0.25"
	local mine theirs
	mine=$(final_of "$2"); theirs=$(field final)
	awk -v a="$mine" -v b="$theirs" 'BEGIN { split(a, p, ","); split(b, q, ",");
		d = sqrt((p[1]-q[1])^2 + (p[2]-q[2])^2 + (p[3]-q[3])^2); printf "%.3f", d; exit !(d < 0.05) }' >"$LOGS/d"
	[ $? -eq 0 ] && ok "ends where $2 really is ($(cat "$LOGS/d") m off)" || fail "ends $(cat "$LOGS/d") m from where $2 really is"
}

inputs_field() { grep -h '^\[Probe inputs\]' "$LOGS/$1.log" | sed -E "s/.* $2=([0-9]+).*/\1/"; }
if [ -n "${SERVER:-}" ]; then
	echo "Links to the server (round trip min/median/max, ENet's loss estimate, snapshots that arrived)"
	for name in Alice Bob Cem; do echo "  $name: $(grep -h '^\[Probe link\]' "$LOGS/$name.log" | sed 's/^\[Probe link\] //')"; done
	echo "  (input delivery is counted on the server; not checked remotely)"
fi
if [ -z "${SERVER:-}" ]; then
SENT=$(( $(inputs_field Alice sent) + $(inputs_field Cem sent) ))
RECEIVED=$(inputs_field Host received)
echo "Input batches: $SENT sent by the clients, $RECEIVED received by the host"
fi
if [ -z "${IMPAIR:-}" ] && [ -z "${SERVER:-}" ]; then
	# Nothing is lost on this machine's loopback: a gap means something drops
	# packets (it once was a wrong ENet channel count).
	awk -v s="$SENT" -v r="$RECEIVED" 'BEGIN { exit !(r >= s * 0.98) }' && ok "all arrived" \
		|| fail "only $RECEIVED of $SENT input batches arrived over loopback"
fi
echo "Alice's own movement (predicted, corrected by the server)"
echo "  $(grep -h '^\[Probe prediction\]' "$LOGS/Alice.log")"

check_pair $OTHER Alice "$ALICE_ID"
check_pair Alice $OTHER "$OTHER_ID"
check_pair Cem $OTHER "$OTHER_ID"
check_pair Cem Alice "$ALICE_ID"

echo "Errors"
for name in $OTHER Alice Cem; do
	errors=$(log_errors "$LOGS/$name.log")
	if [ -n "$errors" ]; then
		fail "errors in $name.log"; echo "$errors" | head -5 | sed 's/^/         /'
	else
		ok "no errors in $name.log"
	fi
done

echo
if [ $FAILURES -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES)"; fi
exit $FAILURES
