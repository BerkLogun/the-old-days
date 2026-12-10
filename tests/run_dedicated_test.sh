#!/usr/bin/env bash
# A dedicated server (no player of its own) with four players over real ENet
# connections (tests/social_probe.gd runs the real game on every process).
#
#   tests/run_dedicated_test.sh [path-to-godot]
#
# Timeline (seconds after the server starts):
#   0  Server starts with --server, metrics every 5 s and a stop file
#   2  Alice joins and smokes, drinks, drops and picks up; Bob walks in circles,
#      sends forged requests for Alice's items and drinks and smokes some of
#      his own; Cem opens a beer and sips
#  ~23 Bob stops, is put at the shop by the server and gets a fresh beer and
#      cigarette (Cem watches)
#  24  Late joins (the 4th player)
#  27  Extra tries to join: must be told the server is full
#  36  The stop file appears: the server closes the session and exits
# Checks:
#   - the server is in nobody's player list, and has no player node itself
#   - every machine (server included) sees Alice's and Cem's actions in order
#   - the server refuses Bob's forged requests
#   - item state and dropped items are the same on the server and every client
#   - others see Bob walking (movement relayed through the server)
#   - shop refill: only Bob's items are fresh again, everyone sees that; only
#     Bob gets the REFILL events; Cem's own items are untouched
#   - Extra is refused as "full"; players are told the server closed; the
#     server exits with code 0 within a few seconds of the stop file
set -u
. "$(dirname "$0")/log_errors.sh"

GODOT="${1:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=7806
LOGS="$(mktemp -d)"
STOP_FILE="$LOGS/stop"
PIDS=()
FAILURES=0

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

echo "Logs: $LOGS"
start Server --server --metrics-interval=5 --stop-file="$STOP_FILE" --probe-report=33
SERVER_PID=$LAST_PID
sleep 2
start Alice --join=127.0.0.1 --probe-players=3 --probe-smoke --probe-report=30 --quit-after-seconds=40
start Bob --join=127.0.0.1 --probe-players=3 --probe-wander --probe-spoof=Alice --probe-refill --probe-report=30 --quit-after-seconds=40
start Cem --join=127.0.0.1 --probe-players=3 --probe-drink --probe-refill-watch=Bob --probe-report=30 --quit-after-seconds=40
sleep 22
start Late --join=127.0.0.1 --probe-report=8 --quit-after-seconds=18
sleep 3
start Extra --join=127.0.0.1 --quit-after-seconds=8
sleep 9
touch "$STOP_FILE"
STOPPED_AT=$SECONDS
wait "$SERVER_PID"
SERVER_EXIT=$?
SERVER_SECONDS=$((SECONDS - STOPPED_AT))
for pid in "${PIDS[@]}"; do wait "$pid" 2>/dev/null; done

id_of() { grep -m1 '^\[Social self\]' "$LOGS/$1.log" | sed -E 's/.*id=([0-9]+).*/\1/'; }
ALICE_ID=$(id_of Alice); BOB_ID=$(id_of Bob); CEM_ID=$(id_of Cem)
[ -n "$ALICE_ID" ] && [ -n "$BOB_ID" ] && [ -n "$CEM_ID" ] && [ -n "$(id_of Late)" ] \
	&& [ -n "$(id_of Server)" ] || { echo "Probes did not report; see $LOGS"; exit 1; }

echo "Server"
grep -q "^\[Network server 1\] dedicated server on \*:$PORT, up to 4 players" "$LOGS/Server.log"
check $? "started as a dedicated server"
VERSION=$(sed -n 's/^config\/version="\(.*\)"/\1/p' "$PROJECT/project.godot")
PROTOCOL=$(sed -n 's/^const PROTOCOL_VERSION := \([0-9]*\)$/\1/p' "$PROJECT/game/network/network.gd")
grep -q "^\[Network server 1\] dedicated server on .*, version $VERSION, protocol $PROTOCOL\$" "$LOGS/Server.log" \
	&& [ -n "$VERSION" ] && [ -n "$PROTOCOL" ]
check $? "its start line says version $VERSION, protocol $PROTOCOL"
[ "$(grep -c "^\[Network server 1\] player [0-9]* joined as \".*\" ([0-9]/4), game version $VERSION\$" "$LOGS/Server.log")" -eq 4 ]
check $? "four players joined, each logged with game version $VERSION"
grep -q "^\[Server\] active: 60 fps" "$LOGS/Server.log"; check $? "went from idle to active pacing"
grep -q "^\[Server\] players=4 " "$LOGS/Server.log"; check $? "metrics line with 4 players"
for observer in Server Alice Bob Cem Late; do
	! grep -q "^\[Social state\] player=1 " "$LOGS/$observer.log"
	check $? "$observer: the server has no player"
done
[ "$(grep -c '^\[Social state\]' "$LOGS/Alice.log")" -eq 4 ]; check $? "Alice sees 4 players"

echo "Events"
events_of() { # observer, player-id -> space-separated events
	grep "^\[Social event\] player=$2 " "$LOGS/$1.log" | sed -E 's/.*event=//' | tr '\n' ' ' | sed 's/ $//'
}
ALICE_EXPECTED="EQUIP LIGHT DRAG DRAG DROP EQUIP OPEN SIP DROP"
CEM_EXPECTED="EQUIP OPEN SIP"
for observer in Server Alice Bob Cem; do
	got=$(events_of $observer "$ALICE_ID"); [ "$got" = "$ALICE_EXPECTED" ]; check $? "$observer saw Alice: $got"
	got=$(events_of $observer "$CEM_ID"); [ "$got" = "$CEM_EXPECTED" ]; check $? "$observer saw Cem: $got"
done
[ -z "$(events_of Late "$ALICE_ID")$(events_of Late "$CEM_ID")" ]; check $? "Late saw no replayed events"

echo "Forged requests"
[ "$(grep -c "peer $BOB_ID tried to control player $ALICE_ID's items; ignored" "$LOGS/Server.log")" -eq 2 ]
check $? "server refused both of Bob's forged requests"

echo "Same state everywhere"
state_of() { grep "^\[Social state\] player=$2 " "$LOGS/$1.log" | sed -E 's/^\[Social state\] //'; }
ALICE_STATE="player=$ALICE_ID name=Alice equipped=none carried=lighter beer(open=true,sips_left=5)"
CEM_STATE="player=$CEM_ID name=Cem equipped=beer carried=cigarette(drags_left=10,lit=false) lighter beer(open=true,sips_left=5)"
for observer in Server Alice Bob Cem Late; do
	[ "$(state_of $observer "$ALICE_ID")" = "$ALICE_STATE" ]; check $? "$observer: Alice $(state_of $observer "$ALICE_ID" | cut -d' ' -f3-)"
	[ "$(state_of $observer "$CEM_ID")" = "$CEM_STATE" ]; check $? "$observer: Cem $(state_of $observer "$CEM_ID" | cut -d' ' -f3-)"
done
drops_of() { grep "^\[Social drop\]" "$LOGS/$1.log" | sed -E 's/ fell=.*//'; }
SERVER_DROPS=$(drops_of Server)
[ "$(echo "$SERVER_DROPS" | grep -c kind=)" -eq 1 ] && echo "$SERVER_DROPS" | grep -q "kind=BUTT"
check $? "server has Alice's butt on the ground (she picked her can up again)"
for observer in Alice Bob Cem Late; do
	[ "$(drops_of $observer)" = "$SERVER_DROPS" ]; check $? "$observer has the same dropped items at the same spots"
done
! grep -q "^\[Interaction\] refused" "$LOGS/Server.log"; check $? "server refused no honest interaction"

echo "Movement"
moved() { # observer, player-id -> metres seen moving
	grep "^\[Social moved\] player=$2 " "$LOGS/$1.log" | sed -E 's/.*metres=//' | cut -d. -f1
}
for observer in Server Alice Cem; do
	m=$(moved $observer "$BOB_ID"); [ "${m:-0}" -ge 20 ]; check $? "$observer saw Bob walk ${m:-0} m"
done

echo "Shop refill"
. "$(dirname "$0")/refill_checks.sh"
refill_checks Server Cem Bob "Server Alice Bob Cem Late" "Server Alice Cem" \
	"equipped=beer carried=cigarette(drags_left=10,lit=false) lighter beer(open=true,sips_left=5)"

echo "Full server, stopping"
grep -q "The game is full (4 players)" "$LOGS/Extra.log"; check $? "Extra was told the server is full"
grep -q "^\[Server\] stopping: stop file" "$LOGS/Server.log"; check $? "server saw the stop file"
[ "$SERVER_EXIT" -eq 0 ] && [ "$SERVER_SECONDS" -le 4 ]
check $? "server exited cleanly (code $SERVER_EXIT) ${SERVER_SECONDS} s after the stop file"
for name in Alice Bob Cem; do
	grep -q "disconnected: The host closed the game." "$LOGS/$name.log"; check $? "$name was told the server closed"
done

echo "Errors"
for name in Server Alice Bob Cem Late Extra; do
	errors=$(log_errors "$LOGS/$name.log" | sort -u)
	[ -z "$errors" ]; check $? "$name: no errors${errors:+ ($errors)}"
done

if [ "$FAILURES" -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES failure(s)); logs in $LOGS"; fi
[ "$FAILURES" -eq 0 ]
