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
set -u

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
		-- --name="$name" --port=$PORT --probe-players=3 --quit-after-seconds=40 "$@" >"$LOGS/$name.log" 2>&1 &
	PIDS+=($!)
}
cleanup() { kill -9 "${PIDS[@]}" 2>/dev/null; }
trap cleanup EXIT

echo "Logs: $LOGS"
start Host --host --probe-walk
sleep 2
start Alice --join=127.0.0.1 --probe-walk
start Cem --join=127.0.0.1
for pid in "${PIDS[@]}"; do wait "$pid"; done

ok() { echo "  [ok] $1"; }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }

self_line() { grep '^\[Probe self\]' "$LOGS/$1.log"; }
id_of() { self_line "$1" | sed -E 's/.*id=([0-9]+).*/\1/'; }
final_of() { self_line "$1" | sed -E 's/.*final=([^ ]+).*/\1/'; }

HOST_ID=$(id_of Host); ALICE_ID=$(id_of Alice)
[ -n "$HOST_ID" ] && [ -n "$ALICE_ID" ] && [ -n "$(id_of Cem)" ] || { echo "Probes did not report; see $LOGS"; exit 1; }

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

check_pair Host Alice "$ALICE_ID"
check_pair Alice Host "$HOST_ID"
check_pair Cem Host "$HOST_ID"
check_pair Cem Alice "$ALICE_ID"

echo "Errors"
for name in Host Alice Cem; do
	if grep -qE 'SCRIPT ERROR|ERROR:|Node not found' "$LOGS/$name.log"; then
		fail "errors in $name.log"; grep -E 'SCRIPT ERROR|ERROR:|Node not found' "$LOGS/$name.log" | head -5 | sed 's/^/         /'
	else
		ok "no errors in $name.log"
	fi
done

echo
if [ $FAILURES -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES)"; fi
exit $FAILURES
