#!/usr/bin/env bash
# Four players over this machine's LAN address, everyone walking and smoking or
# drinking at once, with a crash, a normal leave, a late join into the freed
# slot and the host closing the game mid-session (tests/social_probe.gd).
#
#   tests/run_lan_test.sh [path-to-godot]
#
# Timeline (seconds after the host starts):
#   0  Host hosts, walks in circles, opens a beer and sips
#   2  Alice and Bob join, walk and smoke (a drag every 3 s); Cem joins, walks, drinks
#  14  Bob's process is killed mid-cigarette (crash: no goodbye)
#  16  Cem quits normally while holding an open beer
#  26  Dana joins into the free slot and walks
#  36  Host quits: Alice and Dana must be told the host closed the game
# Note: all processes still run on one machine; joining via the LAN address
# exercises the real network interface path, not a second computer.
set -u

GODOT="${1:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=7803
LOGS="$(mktemp -d)"
PIDS=()
FAILURES=0
LAN=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || hostname -I 2>/dev/null | cut -d' ' -f1)
[ -n "$LAN" ] || { echo "No LAN address found (not on a network?)"; exit 1; }

start() { # name, args...
	local name=$1
	shift
	"$GODOT" --headless --path "$PROJECT" res://tests/social_probe.tscn \
		-- --name="$name" --port=$PORT "$@" >"$LOGS/$name.log" 2>&1 &
	LAST_PID=$!
	PIDS+=($LAST_PID)
}
cleanup() { kill -9 "${PIDS[@]}" 2>/dev/null; [ -n "${WATCHDOG:-}" ] && kill "$WATCHDOG" 2>/dev/null; }
trap cleanup EXIT
# Watchdog: if a game process fails to start (e.g. a script error), nothing
# would ever quit; give up after 90 s instead of hanging.
( sleep 90; echo "Timed out after 90 s; killing the game processes." >&2; pkill -9 -P $$ ) &
WATCHDOG=$!
ok() { echo "  [ok] $1"; }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }
check() { if [ "$1" -eq 0 ]; then ok "$2"; else fail "$2"; fi; }

echo "Logs: $LOGS (joining via $LAN:$PORT)"
start Host --host --probe-players=1 --probe-drink --probe-wander --probe-report=33 --quit-after-seconds=36
sleep 2
start Alice --join="$LAN" --probe-smoke-loop --probe-wander --probe-report=31 --quit-after-seconds=40
start Bob --join="$LAN" --probe-smoke-loop --probe-wander
BOB_PID=$LAST_PID
start Cem --join="$LAN" --probe-drink --probe-wander --quit-after-seconds=14
sleep 12
kill -9 "$BOB_PID"
KILLED_AT=$(date +%s)
id_of() { grep -m1 '^\[Social\] started as' "$LOGS/$1.log" | sed -E 's/.*as ([0-9]+).*/\1/'; }
BOB_ID=$(id_of Bob)
# How long until the host notices the crash.
NOTICED=""
for i in $(seq 1 40); do
	if grep -q "player $BOB_ID left" "$LOGS/Host.log"; then NOTICED=$(($(date +%s) - KILLED_AT)); break; fi
	sleep 0.5
done
sleep $((10 - ${NOTICED:-10} > 0 ? 10 - ${NOTICED:-10} : 0))
start Dana --join="$LAN" --probe-wander --probe-report=7 --quit-after-seconds=14
for pid in "${PIDS[@]}"; do wait "$pid" 2>/dev/null; done

HOST_ID=1; ALICE_ID=$(id_of Alice); CEM_ID=$(id_of Cem); DANA_ID=$(id_of Dana)
[ -n "$ALICE_ID" ] && [ -n "$BOB_ID" ] && [ -n "$CEM_ID" ] && [ -n "$DANA_ID" ] \
	|| { echo "Probes did not start; see $LOGS"; exit 1; }

echo "Four players"
grep -q '(4/4)' "$LOGS/Host.log"; check $? "four players in the game at once"
grep -q "^\[Players $ALICE_ID\] 4 in world" "$LOGS/Alice.log"; check $? "Alice had all four players in her world"
grep -q "^\[Social event\] player=$BOB_ID event=LIGHT" "$LOGS/Alice.log"; check $? "Alice saw Bob light up while everyone moved"
grep -q "^\[Social event\] player=$CEM_ID event=OPEN" "$LOGS/Alice.log"; check $? "Alice saw Cem open his beer"

echo "Crash and leave"
[ -n "$NOTICED" ] && [ "$NOTICED" -le 12 ]; check $? "host dropped Bob ${NOTICED:-never} s after his game was killed (limit 12 s)"
grep -q "player $CEM_ID left" "$LOGS/Host.log"; check $? "Cem left normally"
grep -q "^\[Players $ALICE_ID\] 2 in world" "$LOGS/Alice.log"; check $? "Bob and Cem disappeared from Alice's world"

echo "Late join into the free slot"
grep -q "player $DANA_ID joined as \"Dana\" (3/4)" "$LOGS/Host.log"; check $? "Dana took a free slot"
for flag in lit_cigarette; do
	grep -q "^\[Social seen\] player=$ALICE_ID $flag$" "$LOGS/Dana.log"; check $? "Dana sees Alice: $flag"
done
grep -q "^\[Social seen\] player=$HOST_ID open_can$" "$LOGS/Dana.log"; check $? "Dana sees the host's open can"
moved() { grep "^\[Social moved\] player=$2 " "$LOGS/$1.log" | sed -E 's/.*metres=//'; }
for pair in "Dana $ALICE_ID 4" "Dana $HOST_ID 4" "Alice $HOST_ID 15" "Host $ALICE_ID 15"; do
	set -- $pair
	m=$(moved "$1" "$2")
	awk -v v="${m:-0}" -v min="$3" 'BEGIN { exit !(v > min) }'; check $? "$1 saw player $2 walk ${m:-0} m (> $3)"
done

echo "Host closes"
for name in Alice Dana; do
	grep -q "disconnected: The host closed the game." "$LOGS/$name.log"; check $? "$name was told the host closed the game"
done

echo "Bandwidth"
NET=$(grep '^\[Social net\]' "$LOGS/Host.log")
SENT=$(echo "$NET" | sed -E 's/.*sent_bytes_per_sec=([0-9]+).*/\1/')
RECV=$(echo "$NET" | sed -E 's/.*received_bytes_per_sec=([0-9]+).*/\1/')
awk -v v="${SENT:-999999}" 'BEGIN { exit !(v < 30000) }'
check $? "host upload averaged ${SENT:-?} B/s, download ${RECV:-?} B/s (limit 30 KB/s up)"

echo "Errors"
for name in Host Alice Cem Dana; do
	errors=$(grep -E "SCRIPT ERROR|^ERROR|Node not found" "$LOGS/$name.log" | sort -u)
	[ -z "$errors" ]; check $? "$name: no errors${errors:+ ($errors)}"
done

if [ "$FAILURES" -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES failure(s)); logs in $LOGS"; fi
[ "$FAILURES" -eq 0 ]
