#!/usr/bin/env bash
# Resilience of the deployed server (the VPS) over the internet: network
# hiccups and outages, crashed players, rejoining, a full server, a server
# restart and a server crash. Players are real game processes on this machine
# (tests/social_probe.gd, walking and smoking).
#
#   tests/run_resilience_test.sh
#
# Needs the server empty (it uses all 4 slots), SSH to the VPS (restarts and
# crashes only the game's own container) and about 4 minutes. Disconnects
# everyone who is playing. Settings (environment):
#   SERVER=92.5.57.199:7777
#   SSH="ssh -i ~/.ssh/oracle_ebakim.key -o IdentitiesOnly=yes ubuntu@92.5.57.199"
#   CONTAINER_FILTER=name=5zlrk2x6nggop2zgn3jhx2kk   (Coolify's application id)
#
# Scenario (each step checked on the server's log and the players' own):
#   1 Alice and Bob join directly, Cem through a local relay (udp_impair.py
#     with no impairment), so Cem's network can be cut by pausing the relay
#   2 Cem's network stops for 3 s: Cem stays in the game
#   3 Cem's network stops for 15 s: Cem is told "Lost connection", the server
#     drops Cem, Alice sees Cem leave
#   4 Bob's game is killed (crash): the server drops Bob within ~10 s
#   5 Bob and Cem join again; then Dana (4/4) and Extra, who is refused as full
#   6 The container is restarted (docker restart, as a redeploy does): everyone
#     is told the server closed; players can join again once it is back
#   7 The server process is killed (crash): players time out, Docker restarts
#     the container by itself, players can join again
set -u
. "$(dirname "$0")/log_errors.sh"

GODOT=/Applications/Godot.app/Contents/MacOS/Godot
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
SERVER="${SERVER:-92.5.57.199:7777}"
HOST=${SERVER%:*}; PORT=${SERVER##*:}
SSH="${SSH:-ssh -i $HOME/.ssh/oracle_ebakim.key -o IdentitiesOnly=yes ubuntu@$HOST}"
FILTER="${CONTAINER_FILTER:-name=5zlrk2x6nggop2zgn3jhx2kk}"
RELAY_PORT=7795
LOGS="$(mktemp -d)"
PIDS=()
FAILURES=0
ok() { echo "  [ok] $1"; }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }
check() { if [ "$1" -eq 0 ]; then ok "$2"; else fail "$2"; fi; }
cleanup() {
	kill -CONT "${RELAY_PID:-0}" 2>/dev/null
	kill -9 "${PIDS[@]}" 2>/dev/null
}
trap cleanup EXIT

remote() { $SSH "$@"; }
container() { remote "sudo -n docker ps -a --filter $FILTER --format '{{.Names}}' | head -1"; }
server_log() { remote "sudo -n docker logs --since $SINCE \$(sudo -n docker ps -a --filter $FILTER --format '{{.Names}}' | head -1) 2>&1"; }
# Waits up to $2 seconds for a line matching $3 in file $1; prints the seconds taken.
wait_for() {
	local start=$SECONDS
	while [ $((SECONDS - start)) -lt "$2" ]; do
		grep -qE "$3" "$1" 2>/dev/null && { echo $((SECONDS - start)); return 0; }
		sleep 0.5
	done
	return 1
}
wait_server() { # seconds, pattern: polls the server's log
	local start=$SECONDS
	while [ $((SECONDS - start)) -lt "$1" ]; do
		server_log >"$LOGS/server.log"
		grep -qE "$2" "$LOGS/server.log" && { echo $((SECONDS - start)); return 0; }
		sleep 1
	done
	return 1
}
player() { # name, address, port: starts a player that walks and smokes
	"$GODOT" --headless --path "$PROJECT" res://tests/social_probe.tscn -- --name="$1" \
		--join="$2" --port="$3" --probe-wander --probe-smoke-loop --quit-after-seconds=400 \
		>"$LOGS/$1.log" 2>&1 &
	LAST_PID=$!
	PIDS+=($LAST_PID)
}
id_of() { sed -nE 's/.*\[Network client ([0-9]+)\] joined.*/\1/p' "$LOGS/$1.log" | head -1; }

echo "Logs: $LOGS (server $SERVER)"
C=$(container)
[ -n "$C" ] || { echo "No container matches $FILTER"; exit 1; }
SINCE=$(remote date -u +%Y-%m-%dT%H:%M:%SZ)
players_now=$(remote "sudo -n docker logs --tail 200 $C 2>&1" | grep -c 'joined as' )
echo "Container $C"

echo "1 Three players join"
python3 "$PROJECT/tests/udp_impair.py" --listen=$RELAY_PORT --target-host="$HOST" --target="$PORT" \
	>"$LOGS/relay.log" 2>&1 &
RELAY_PID=$!
PIDS+=($RELAY_PID)
player Alice "$HOST" "$PORT"
player Bob "$HOST" "$PORT"; BOB_PID=$LAST_PID
player Cem 127.0.0.1 $RELAY_PORT; CEM_PID=$LAST_PID
for name in Alice Bob Cem; do
	t=$(wait_for "$LOGS/$name.log" 20 '\] joined, players') && ok "$name joined (${t} s)" || fail "$name did not join"
done
sleep 8
CEM_ID=$(id_of Cem); BOB_ID=$(id_of Bob)

echo "2 Cem's network stops for 3 s"
kill -STOP $RELAY_PID; sleep 3; kill -CONT $RELAY_PID
sleep 8
! grep -q 'disconnected' "$LOGS/Cem.log"; check $? "Cem is still connected"
server_log >"$LOGS/server.log"
! grep -q "player $CEM_ID left" "$LOGS/server.log"; check $? "the server kept Cem"

echo "3 Cem's network stops for 15 s"
kill -STOP $RELAY_PID
t=$(wait_for "$LOGS/Cem.log" 15 'disconnected: Lost connection to the host') \
	&& ok "Cem was told \"Lost connection to the host.\" after ${t} s" || fail "Cem was not told the connection was lost"
t=$(wait_server 15 "player $CEM_ID left") && ok "the server dropped Cem" || fail "the server did not drop Cem"
grep -q "player $CEM_ID left" "$LOGS/Alice.log"; check $? "Alice saw Cem leave"
kill -CONT $RELAY_PID
kill -9 $CEM_PID 2>/dev/null

echo "4 Bob's game crashes"
kill -9 $BOB_PID
t=$(wait_server 20 "player $BOB_ID left") && ok "the server dropped Bob ${t} s after the crash" \
	|| fail "the server did not drop Bob"
t=$(wait_for "$LOGS/Alice.log" 5 "player $BOB_ID left") && ok "Alice saw Bob leave" || fail "Alice did not see Bob leave"

echo "5 Rejoining, a full server"
mv "$LOGS/Bob.log" "$LOGS/Bob-crashed.log"; mv "$LOGS/Cem.log" "$LOGS/Cem-cut-off.log"
player Bob "$HOST" "$PORT"
player Cem "$HOST" "$PORT"
player Dana "$HOST" "$PORT"
for name in Bob Cem Dana; do
	t=$(wait_for "$LOGS/$name.log" 20 '\] joined, players') && ok "$name joined (${t} s)" || fail "$name did not join"
done
sleep 2
player Extra "$HOST" "$PORT"; EXTRA_PID=$LAST_PID
t=$(wait_for "$LOGS/Extra.log" 20 'connection failed: The game is full') \
	&& ok "Extra was refused: the game is full" || fail "Extra was not refused as full"
kill -9 $EXTRA_PID 2>/dev/null
sleep 8

echo "6 The server restarts (as a redeploy does)"
start=$SECONDS
remote "sudo -n docker restart -t 10 $C" >/dev/null
restart_s=$((SECONDS - start))
for name in Alice Bob Cem Dana; do
	grep -q 'disconnected: The host closed the game.' "$LOGS/$name.log"
	check $? "$name was told the server closed"
done
echo "  docker restart took ${restart_s} s"
mkdir -p "$LOGS/before-restart"; mv "$LOGS"/{Alice,Bob,Cem,Dana}.log "$LOGS/before-restart/"
player Alice "$HOST" "$PORT"
t=$(wait_for "$LOGS/Alice.log" 30 '\] joined, players') && ok "Alice joined the restarted server (${t} s after it was back)" \
	|| fail "Alice could not join after the restart"
player Bob "$HOST" "$PORT"
t=$(wait_for "$LOGS/Bob.log" 20 '\] joined, players') && ok "Bob joined too" || fail "Bob could not join after the restart"
sleep 8

echo "7 The server process crashes"
restarts_before=$(remote "sudo -n docker inspect -f '{{.RestartCount}}' $C")
# By process name: the command line would also match this sh -c itself.
remote "sudo -n docker exec $C sh -c 'for p in /proc/[0-9]*; do [ \"\$(cat \$p/comm 2>/dev/null)\" = olddays-server ] && kill -9 \${p#/proc/}; done'"
crash_time=$SECONDS
for name in Alice Bob; do
	t=$(wait_for "$LOGS/$name.log" 15 'disconnected: Lost connection to the host') \
		&& ok "$name was told \"Lost connection to the host.\" after ${t} s" || fail "$name was not told the connection was lost"
done
up=""
for _ in $(seq 1 30); do
	state=$(remote "sudo -n docker inspect -f '{{.State.Running}} {{.RestartCount}}' $C")
	if [ "${state%% *}" = true ] && [ "${state##* }" != "$restarts_before" ]; then up=yes; break; fi
	sleep 1
done
[ -n "$up" ]; check $? "Docker restarted the container by itself (restarts: $restarts_before -> ${state##* })"
mkdir -p "$LOGS/before-crash"; mv "$LOGS"/{Alice,Bob}.log "$LOGS/before-crash/"
player Alice "$HOST" "$PORT"
t=$(wait_for "$LOGS/Alice.log" 30 '\] joined, players') \
	&& ok "Alice joined again, $((SECONDS - crash_time)) s after the crash" || fail "Alice could not join after the crash"
sleep 5

echo "Server log"
kill -9 "${PIDS[@]}" 2>/dev/null
sleep 12   # the server notices the players are gone
server_log >"$LOGS/server.log"
echo "  $(grep -c 'joined as' "$LOGS/server.log") joins, $(grep -c ' left$' "$LOGS/server.log") leaves, $(grep -c 'rejecting' "$LOGS/server.log") refused"
grep -q 'players=0' <(remote "sudo -n docker logs --tail 3 $C 2>&1") || true
errors=$(log_errors "$LOGS/server.log" | grep -v "Attempt to disconnect a nonexistent connection from .*Signal: 'tree_exit\(ed\|ing\)', callable: ''")
[ -z "$errors" ]; check $? "no errors in the server log (the known release-build shutdown line aside)"
[ -n "$errors" ] && echo "$errors" | sort | uniq -c | head -5
for f in "$LOGS"/*.log "$LOGS"/*/*.log; do
	case "$f" in *server.log|*relay.log) continue ;; esac
	e=$(log_errors "$f")
	[ -z "$e" ] || { fail "errors in $(basename "$(dirname "$f")")/$(basename "$f")"; echo "$e" | head -3; }
done

echo
if [ $FAILURES -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES)"; exit 1; fi
