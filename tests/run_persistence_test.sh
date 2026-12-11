#!/usr/bin/env bash
# Saving across a server restart, over real ENet connections: a dedicated
# server with a scratch data folder, clients with their own identity files
# (tests/social_probe.gd runs the real game on every process).
#
#   tests/run_persistence_test.sh [path-to-godot]
#
# Run 1: the server starts with --data-dir; Alice joins with her identity
#   file, turns, walks, drops her cigarette, opens her beer and sips, then
#   quits (the server saves her as she leaves). The stop file stops the
#   server (it saves everything again on the way out).
# Run 2: the same server folder; Alice rejoins with the same identity file,
#   Bob joins with a new one.
# Checks:
#   - run 1: Alice is new; the save file holds her id, her hashed secret and
#     the cigarette on the ground, never her secret
#   - run 2: Alice is back where she stood, looking the same way (that needs
#     the _restore_pose message), with the same items; the cigarette lies
#     where it lay; Bob gets a fresh start (starting items, a spawn point)
#   - both servers exit 0 after the stop file; no errors; the secret is in
#     no log
set -u
. "$(dirname "$0")/log_errors.sh"

GODOT="${1:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=7815
LOGS="$(mktemp -d)"
DATA="$LOGS/data"
STOP_FILE="$LOGS/stop"
PIDS=()
FAILURES=0

start() { # name, args...
	local name=$1
	shift
	"$GODOT" --headless --path "$PROJECT" res://tests/social_probe.tscn \
		-- --name="${name%[0-9]}" --port=$PORT "$@" >"$LOGS/$name.log" 2>&1 &
	LAST_PID=$!
	PIDS+=($LAST_PID)
}
cleanup() { kill -9 "${PIDS[@]}" 2>/dev/null; [ -n "${WATCHDOG:-}" ] && kill "$WATCHDOG" 2>/dev/null; }
trap cleanup EXIT
( sleep 90; echo "Timed out after 90 s; killing the game processes." >&2; pkill -9 -P $$ ) &
WATCHDOG=$!
ok() { echo "  [ok] $1"; }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }
check() { if [ "$1" -eq 0 ]; then ok "$2"; else fail "$2"; fi; }

# Stops the server through its stop file; sets SERVER_EXIT.
stop_server() { # pid
	touch "$STOP_FILE"
	wait "$1"
	SERVER_EXIT=$?
}

echo "Logs: $LOGS"
echo "Run 1"
start Server1 --server --data-dir="$DATA" --stop-file="$STOP_FILE" --metrics-interval=0 --probe-report=13
SERVER_PID=$LAST_PID
sleep 2
start Alice1 --join=127.0.0.1 --identity-file="$LOGS/alice.cfg" --probe-look=0.3,-0.2 --probe-walk=1.5 \
	--probe-persist --probe-report=11 --quit-after-seconds=12
ALICE_PID=$LAST_PID
wait "$ALICE_PID"
sleep 2  # the server report (13 s) is out, and Alice's leaving handled
stop_server "$SERVER_PID"
SERVER1_EXIT=$SERVER_EXIT

echo "Run 2"
start Server2 --server --data-dir="$DATA" --stop-file="$STOP_FILE" --metrics-interval=0 --probe-report=9
SERVER_PID=$LAST_PID
sleep 2
start Alice2 --join=127.0.0.1 --identity-file="$LOGS/alice.cfg" --probe-report=5 --quit-after-seconds=7
ALICE_PID=$LAST_PID
sleep 1
start Bob2 --join=127.0.0.1 --identity-file="$LOGS/bob.cfg" --probe-report=5 --quit-after-seconds=7
BOB_PID=$LAST_PID
wait "$ALICE_PID" "$BOB_PID"
sleep 1
stop_server "$SERVER_PID"
SERVER2_EXIT=$SERVER_EXIT

value_of() { # file, key -> value in an identity.cfg
	sed -n "s/^$2=\"\(.*\)\"$/\1/p" "$1"
}
id_of() { grep -m1 '^\[Social self\]' "$LOGS/$1.log" | sed -E 's/.*id=([0-9]+).*/\1/'; }
ALICE_ID=$(value_of "$LOGS/alice.cfg" id); ALICE_SECRET=$(value_of "$LOGS/alice.cfg" secret)
BOB_ID=$(value_of "$LOGS/bob.cfg" id); BOB_SECRET=$(value_of "$LOGS/bob.cfg" secret)
A1=$(id_of Alice1); A2=$(id_of Alice2); B2=$(id_of Bob2)
[ -n "$A1" ] && [ -n "$A2" ] && [ -n "$B2" ] && [ -n "$(id_of Server1)" ] && [ -n "$(id_of Server2)" ] \
	|| { echo "Probes did not report; see $LOGS"; exit 1; }
[ ${#ALICE_ID} -eq 32 ] && [ ${#ALICE_SECRET} -eq 64 ] && [ ${#BOB_ID} -eq 32 ] && [ "$ALICE_ID" != "$BOB_ID" ]
check $? "each client made its own identity file (Alice ${ALICE_ID:0:8}, Bob ${BOB_ID:0:8})"

state_of() { # log, player id -> "equipped=... carried=..."
	grep "^\[Social state\] player=$2 " "$LOGS/$1.log" | tail -1 | sed -E 's/^.* (equipped=)/\1/'
}
pose_of() { # log, player id -> "x y z yaw pitch"
	grep "^\[Social pose\] player=$2 " "$LOGS/$1.log" | tail -1 \
		| sed -E 's/.* at=([^,]*),([^,]*),([^ ]*) yaw=([^ ]*) pitch=([^ ]*).*/\1 \2 \3 \4 \5/'
}
same_pose() { # "x y z yaw pitch" twice -> 0 if within 5 cm and 0.01 rad
	echo "$1 $2" | awk '{ d = ($1-$6)^2 + ($2-$7)^2 + ($3-$8)^2;
		exit !(d < 0.0025 && ($4-$9) < 0.01 && ($9-$4) < 0.01 && ($5-$10) < 0.01 && ($10-$5) < 0.01) }'
}
drops_of() { grep "^\[Social drop\]" "$LOGS/$1.log" | sed -E 's/^\[Social drop\] [^ ]* //; s/ fell=.*//'; }

echo "Run 1: Alice is new and saved"
grep -q "^\[Persistence\] saving to $DATA/save.json: 0 player(s) known" "$LOGS/Server1.log"
check $? "server 1 opened a new save in the scratch folder"
grep -q "^\[Persistence\] Alice ($A1) is new (identity ${ALICE_ID:0:8})" "$LOGS/Server1.log"; check $? "Alice is new"
grep -q "^\[Persistence\] saved (player $A1 left)" "$LOGS/Server1.log"; check $? "Alice was saved as she left"
[ "$SERVER1_EXIT" -eq 0 ]; check $? "server 1 exited cleanly (code $SERVER1_EXIT)"
ALICE_BEFORE=$(state_of Alice1 "$A1")
[ "$ALICE_BEFORE" = "equipped=beer carried=lighter beer(open=true,sips_left=5)" ]
check $? "Alice left with: $ALICE_BEFORE"
POSE_BEFORE=$(pose_of Alice1 "$A1")
[ -n "$POSE_BEFORE" ] && echo "$POSE_BEFORE" | awk '{ exit !(($1-2)^2 + ($3-13)^2 > 4 && $4 > 0.25 && $5 < -0.15) }'
check $? "Alice turned and walked away from her spawn point (2, 13): $POSE_BEFORE"
DROPS_BEFORE=$(drops_of Server1)
[ "$(echo "$DROPS_BEFORE" | grep -c 'kind=CIGARETTE')" -eq 1 ]; check $? "her cigarette lies on the ground: $DROPS_BEFORE"
SAVE="$DATA/save.json"
[ -f "$SAVE" ] && grep -q "\"$ALICE_ID\"" "$SAVE" && grep -q "\"cigarette\"" "$SAVE"
check $? "save.json holds Alice and the cigarette"
grep -q "$(printf %s "$ALICE_SECRET" | shasum -a 256 | cut -d' ' -f1)" "$SAVE" && ! grep -q "$ALICE_SECRET" "$SAVE"
check $? "it holds the hash of her secret, not the secret"

echo "Run 2: Alice is back, Bob is new"
grep -q "^\[Persistence\] saving to $DATA/save.json: 1 player(s) known" "$LOGS/Server2.log"
check $? "server 2 read the save (1 player known)"
grep -q "^\[Persistence\] put 1 item(s) back on the ground" "$LOGS/Server2.log"; check $? "the cigarette was put back"
grep -q "^\[Persistence\] Alice ($A2) is back (identity ${ALICE_ID:0:8}): at " "$LOGS/Server2.log"; check $? "Alice is back"
grep -q "^\[Persistence\] Bob ($B2) is new (identity ${BOB_ID:0:8})" "$LOGS/Server2.log"; check $? "Bob is new"
POSE_AFTER=$(pose_of Alice2 "$A2")
same_pose "$POSE_BEFORE" "$POSE_AFTER"; check $? "Alice stands and looks where she left: $POSE_AFTER (was $POSE_BEFORE)"
same_pose "$POSE_BEFORE" "$(pose_of Server2 "$A2")"; check $? "the server agrees: $(pose_of Server2 "$A2")"
ALICE_AFTER=$(state_of Alice2 "$A2")
[ "$ALICE_AFTER" = "$ALICE_BEFORE" ]; check $? "Alice carries what she left with: $ALICE_AFTER"
[ "$(state_of Server2 "$A2")" = "$ALICE_BEFORE" ] && [ "$(state_of Bob2 "$A2")" = "$ALICE_BEFORE" ]
check $? "the server and Bob see her items the same way"
[ "$(drops_of Server2)" = "$DROPS_BEFORE" ] && [ "$(drops_of Alice2)" = "$DROPS_BEFORE" ]
check $? "the cigarette lies where it lay, for the server and for Alice"
BOB_STATE=$(state_of Bob2 "$B2")
[ "$BOB_STATE" = "equipped=none carried=cigarette(drags_left=10,lit=false) lighter beer(open=false,sips_left=6)" ]
check $? "Bob starts with the starting items: $BOB_STATE"
BOB_POSE=$(pose_of Bob2 "$B2")
spawned=1
for spawn in "2 13" "5 15" "8 13" "11 16"; do
	echo "$BOB_POSE $spawn" | awk '{ exit !(($1-$6)^2 + ($3-$7)^2 < 0.25 && $4 == 0 && $5 == 0) }' && spawned=0
done
[ $spawned -eq 0 ]; check $? "Bob stands at a spawn point, looking ahead: $BOB_POSE"
[ "$SERVER2_EXIT" -eq 0 ]; check $? "server 2 exited cleanly (code $SERVER2_EXIT)"
grep -q "\"$BOB_ID\"" "$SAVE" && grep -q "\"$ALICE_ID\"" "$SAVE"; check $? "save.json now holds both"

echo "Secrets and errors"
! grep -rqF -e "$ALICE_SECRET" -e "$BOB_SECRET" "$LOGS"/*.log; check $? "no secret in any log"
for name in Server1 Alice1 Server2 Alice2 Bob2; do
	errors=$(log_errors "$LOGS/$name.log" | sort -u)
	[ -z "$errors" ]; check $? "$name: no errors${errors:+ ($errors)}"
done

if [ "$FAILURES" -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES failure(s)); logs in $LOGS"; fi
[ "$FAILURES" -eq 0 ]
