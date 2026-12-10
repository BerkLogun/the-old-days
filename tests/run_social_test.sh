#!/usr/bin/env bash
# Smoking / drinking / dropping over real ENet connections.
#
#   tests/run_social_test.sh [path-to-godot]
#
# Host opens a beer and sips; Alice smokes a whole sequence (take out, light,
# two drags, flick the butt) then opens, sips and drops a beer and picks it
# up again; Bob watches
# and tries to use and drop Alice's items with forged requests, drinks and
# smokes some of his own, then (20 s) is put at the shop by the host and gets
# a fresh beer and cigarette while Alice watches; Late joins after everything
# was dropped (tests/social_probe.gd).
# Checks:
#   - every machine sees exactly Alice's and the host's accepted actions, in order
#   - the host refuses Bob's forged requests and nothing changes
#   - Bob sees Alice's lit cigarette, lighter flame, lighting pose, hand to
#     mouth, smoke breathed out and open can; Alice sees the host's open can
#   - everyone (including Late) ends with the same item state for every player
#   - dropped items exist on every machine at the same spot; Late gets them
#     already lying there (no falling animation replayed)
#   - shop refill: only Bob's items are fresh again, everyone sees that; only
#     Bob gets the REFILL events; Alice's own items are untouched
set -u
. "$(dirname "$0")/log_errors.sh"

GODOT="${1:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=7799
LOGS="$(mktemp -d)"
PIDS=()
FAILURES=0

start() { # name, report-after-seconds, args...
	local name=$1 report=$2
	shift 2
	"$GODOT" --headless --path "$PROJECT" res://tests/social_probe.tscn \
		-- --name="$name" --port=$PORT --probe-report="$report" --quit-after-seconds=$((report + 2)) "$@" \
		>"$LOGS/$name.log" 2>&1 &
	PIDS+=($!)
}
cleanup() { kill -9 "${PIDS[@]}" 2>/dev/null; [ -n "${WATCHDOG:-}" ] && kill "$WATCHDOG" 2>/dev/null; }
trap cleanup EXIT
# Watchdog: if a game process fails to start (e.g. a script error), nothing
# would ever quit; give up after 80 s instead of hanging.
( sleep 80; echo "Timed out after 80 s; killing the game processes." >&2; pkill -9 -P $$ ) &
WATCHDOG=$!

echo "Logs: $LOGS"
start Host 34 --host --probe-players=3 --probe-drink
sleep 2
start Alice 32 --join=127.0.0.1 --probe-players=3 --probe-smoke --probe-refill-watch=Bob
start Bob 32 --join=127.0.0.1 --probe-players=3 --probe-spoof=Alice --probe-refill
sleep 22
start Late 8 --join=127.0.0.1
for pid in "${PIDS[@]}"; do wait "$pid"; done

ok() { echo "  [ok] $1"; }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }
check() { # condition-result description
	if [ "$1" -eq 0 ]; then ok "$2"; else fail "$2"; fi
}

id_of() { grep '^\[Social self\]' "$LOGS/$1.log" | sed -E 's/.*id=([0-9]+).*/\1/'; }
HOST_ID=$(id_of Host); ALICE_ID=$(id_of Alice); BOB_ID=$(id_of Bob)
[ -n "$HOST_ID" ] && [ -n "$ALICE_ID" ] && [ -n "$BOB_ID" ] && [ -n "$(id_of Late)" ] \
	|| { echo "Probes did not report; see $LOGS"; exit 1; }

events_of() { # observer, player-id -> space-separated events
	grep "^\[Social event\] player=$2 " "$LOGS/$1.log" | sed -E 's/.*event=//' | tr '\n' ' ' | sed 's/ $//'
}
ALICE_EXPECTED="EQUIP LIGHT DRAG DRAG DROP EQUIP OPEN SIP DROP"
HOST_EXPECTED="EQUIP OPEN SIP"

echo "Events"
for observer in Host Alice Bob; do
	got=$(events_of $observer "$ALICE_ID")
	[ "$got" = "$ALICE_EXPECTED" ]; check $? "$observer saw Alice: $got"
	got=$(events_of $observer "$HOST_ID")
	[ "$got" = "$HOST_EXPECTED" ]; check $? "$observer saw the host: $got"
done
[ -z "$(events_of Late "$ALICE_ID")$(events_of Late "$HOST_ID")" ]; check $? "Late saw no replayed events"

echo "Forged requests"
grep -q "peer $BOB_ID tried to control player $ALICE_ID's items; ignored" "$LOGS/Host.log"
check $? "host refused Bob's forged requests for Alice's items"
[ "$(grep -c "tried to control" "$LOGS/Host.log")" -eq 2 ]; check $? "both forged requests (use, drop) refused"

echo "What others saw"
for flag in cigarette lighter_flame lighting_pose lit_cigarette hand_to_mouth exhale can open_can; do
	grep -q "^\[Social seen\] player=$ALICE_ID $flag$" "$LOGS/Bob.log"; check $? "Bob saw Alice: $flag"
done
for flag in can open_can hand_to_mouth; do
	grep -q "^\[Social seen\] player=$HOST_ID $flag$" "$LOGS/Alice.log"; check $? "Alice saw the host: $flag"
done
grep -q "^\[Social seen\] player=$HOST_ID open_can$" "$LOGS/Late.log"; check $? "Late sees the host holding an open can"

echo "Final state, same everywhere"
state_of() { grep "^\[Social state\] player=$2 " "$LOGS/$1.log" | sed -E 's/^\[Social state\] //'; }
ALICE_STATE="player=$ALICE_ID name=Alice equipped=none carried=lighter beer(open=true,sips_left=5)"
HOST_STATE="player=$HOST_ID name=Host equipped=beer carried=cigarette(drags_left=10,lit=false) lighter beer(open=true,sips_left=5)"
for observer in Host Alice Bob Late; do
	[ "$(state_of $observer "$ALICE_ID")" = "$ALICE_STATE" ]; check $? "$observer: Alice $(state_of $observer "$ALICE_ID" | cut -d' ' -f3-)"
	[ "$(state_of $observer "$HOST_ID")" = "$HOST_STATE" ]; check $? "$observer: Host $(state_of $observer "$HOST_ID" | cut -d' ' -f3-)"
done

echo "Dropped items"
drops_of() { grep "^\[Social drop\]" "$LOGS/$1.log" | sed -E 's/ fell=.*//'; }
HOST_DROPS=$(drops_of Host)
[ "$(echo "$HOST_DROPS" | grep -c kind=)" -eq 1 ] && echo "$HOST_DROPS" | grep -q "kind=BUTT"
check $? "host has Alice's butt on the ground (she picked her can up again)"
grep -q "^\[Social\] pick up beer: asked$" "$LOGS/Alice.log"; check $? "Alice asked to pick up her can"
for observer in Alice Bob Late; do
	[ "$(drops_of $observer)" = "$HOST_DROPS" ]; check $? "$observer has the same dropped items at the same spots"
done
[ "$(grep -c 'fell=true' "$LOGS/Bob.log")" -eq 1 ]; check $? "Bob saw it fall"
[ "$(grep -c 'fell=false' "$LOGS/Late.log")" -eq 1 ]; check $? "Late got it already on the ground"
! grep -q "^\[Interaction\] refused" "$LOGS/Host.log"; check $? "host refused no honest interaction"

echo "Shop refill"
. "$(dirname "$0")/refill_checks.sh"
refill_checks Host Alice Bob "Host Alice Bob Late" "Host Alice" \
	"equipped=none carried=lighter beer(open=true,sips_left=5)"

echo "Errors"
for name in Host Alice Bob Late; do
	errors=$(log_errors "$LOGS/$name.log" | sort -u)
	[ -z "$errors" ]; check $? "$name: no errors${errors:+ ($errors)}"
done

if [ "$FAILURES" -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES failure(s)); logs in $LOGS"; fi
[ "$FAILURES" -eq 0 ]
