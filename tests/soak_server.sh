#!/usr/bin/env bash
# Long-running server test: bots keep joining, playing (walking, smoking,
# drinking), leaving and sometimes crashing, while the server's metrics are
# collected. Looks for leaks (memory, objects, nodes that don't come back
# down) and errors.
#
#   tests/soak_server.sh [minutes] [docker|remote]
#
# minutes: how long (default 10). "docker": run the Linux ARM64 export
# (build/server/olddays-server.arm64, see tools/export_server.sh) in a
# container, as on the VPS; otherwise this Mac's Godot with --server.
# "remote": the deployed server (SERVER, SSH and CONTAINER_FILTER as in
# tests/run_resilience_test.sh), over the internet; it must be empty, and its
# log is read over SSH (metrics every 60 s there).
# Bots are this Mac's Godot running tests/social_probe.tscn.
#
# Writes $LOGS/metrics.csv and prints a summary; exits non-zero if memory or
# objects grow, nodes don't return to the empty-server count, or errors appear.
set -u
. "$(dirname "$0")/log_errors.sh"

MINUTES=${1:-10}
MODE=${2:-native}
GODOT="${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=7911
JOIN=127.0.0.1
INTERVAL=30   # seconds between metrics lines
SLOTS=4
LOGS="$(mktemp -d)"
CONTAINER=olddays-soak-$$
SERVER_PID=""
BOT_PIDS=()
echo "Logs: $LOGS ($MINUTES min, server: $MODE)"

cleanup() {
	for pid in "${BOT_PIDS[@]}"; do pkill -9 -P "$pid" 2>/dev/null; kill -9 "$pid" 2>/dev/null; done
	[ -n "$SERVER_PID" ] && kill -9 "$SERVER_PID" 2>/dev/null
	[ "$MODE" = docker ] && docker rm -f "$CONTAINER" >/dev/null 2>&1
}
trap cleanup EXIT

if [ "$MODE" = remote ]; then
	SERVER="${SERVER:-92.5.57.199:7777}"
	JOIN=${SERVER%:*}; PORT=${SERVER##*:}; INTERVAL=60
	SSH="${SSH:-ssh -i $HOME/.ssh/oracle_ebakim.key -o IdentitiesOnly=yes ubuntu@$JOIN}"
	FILTER="${CONTAINER_FILTER:-name=5zlrk2x6nggop2zgn3jhx2kk}"
	SINCE=$($SSH date -u +%Y-%m-%dT%H:%M:%SZ)
	server_log() { $SSH "sudo -n docker logs --since $SINCE \$(sudo -n docker ps --filter $FILTER --format '{{.Names}}' | head -1) 2>&1"; }
elif [ "$MODE" = docker ]; then
	docker run -d --name "$CONTAINER" -p $PORT:$PORT/udp -v "$PROJECT/build/server:/srv:ro" node:24-bookworm \
		/srv/olddays-server.arm64 --headless -- --port=$PORT --metrics-interval=30 --no-persistence >/dev/null || exit 1
	server_log() { docker logs "$CONTAINER" 2>&1; }
else
	"$GODOT" --headless --path "$PROJECT" -- --server --port=$PORT --metrics-interval=30 --no-persistence >"$LOGS/server.log" 2>&1 &
	SERVER_PID=$!
	server_log() { cat "$LOGS/server.log"; }
fi
sleep $((INTERVAL * 2 + 5))   # two metrics lines of the empty server: the baseline

# Each slot: a bot plays for 30-150 s, then quits (or, one time in five, is
# killed like a crash), waits 0-10 s, and a new one takes its place.
slot() { # slot number
	local n=0 pid life
	while :; do
		n=$((n + 1))
		life=$((30 + RANDOM % 120))
		"$GODOT" --headless --path "$PROJECT" res://tests/social_probe.tscn -- --name="Bot$1-$n" \
			--join=$JOIN --port=$PORT --probe-wander --probe-smoke-loop --quit-after-seconds=$life \
			>>"$LOGS/bot$1.log" 2>&1 &
		pid=$!
		if [ $((RANDOM % 5)) -eq 0 ]; then
			sleep $((life / 2)); kill -9 $pid 2>/dev/null; echo "crash" >>"$LOGS/crashes"
		fi
		wait $pid 2>/dev/null
		sleep $((RANDOM % 10))
	done
}
for s in $(seq 1 $SLOTS); do slot "$s" & BOT_PIDS+=($!); done

sleep $((MINUTES * 60))
for pid in "${BOT_PIDS[@]}"; do
	kill -STOP "$pid" 2>/dev/null   # no new bot while its current one is stopped
	pkill -9 -P "$pid" 2>/dev/null  # the bot (or its sleep)
	kill -9 "$pid" 2>/dev/null
done
sleep $((INTERVAL + 15))   # crashed bots time out (~10 s), then an idle line
[ "$MODE" = remote ] && sleep $INTERVAL   # one more: the first may still count the leavers
server_log >"$LOGS/server_full.log"

echo "minute,players,fps,worst_avg_ms,worst_max_ms,cpu,rss_mb,nodes,objects,resources,orphans,up_Bps,down_Bps" >"$LOGS/metrics.csv"
grep '^\[Server\] players=' "$LOGS/server_full.log" | awk -v interval=$INTERVAL '{
	n++; line = "";
	for (i = 2; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
	split(v["worst_ms"], b, "/");
	printf "%.1f,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n", n * interval / 60, v["players"], v["fps"], b[1], b[2], v["cpu"],
		v["rss_mb"], v["nodes"], v["objects"], v["resources"], v["orphans"], v["up_Bps"], v["down_Bps"] }' >>"$LOGS/metrics.csv"

joins=$(grep -c 'joined as' "$LOGS/server_full.log")
leaves=$(grep -c ' left$' "$LOGS/server_full.log")
crashes=$(cat "$LOGS/crashes" 2>/dev/null | wc -l | tr -d ' ')
echo "Joins: $joins, leaves: $leaves (of which $crashes crashes)"
FAILURES=0
ok() { echo "  [ok] $1"; }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }

# Compare the empty server at the start (2nd line) with the end (last line).
first_idle=$(awk -F, 'NR == 3' "$LOGS/metrics.csv")
last_idle=$(tail -1 "$LOGS/metrics.csv")
echo "Empty server, start: $first_idle"
echo "Empty server, end:   $last_idle"
field() { echo "$1" | cut -d, -f"$2"; }
[ "$(field "$last_idle" 2)" = 0 ] && ok "everyone gone at the end" || fail "players still listed at the end"
[ "$(field "$last_idle" 8)" = "$(field "$first_idle" 8)" ] && ok "nodes back to $(field "$first_idle" 8)" \
	|| fail "nodes $(field "$first_idle" 8) -> $(field "$last_idle" 8)"
[ "$(field "$last_idle" 11)" = 0 ] && ok "no orphan nodes" || fail "$(field "$last_idle" 11) orphan nodes"
awk -v a="$(field "$first_idle" 9)" -v b="$(field "$last_idle" 9)" 'BEGIN { exit !(b - a <= 100) }' \
	&& ok "objects $(field "$first_idle" 9) -> $(field "$last_idle" 9)" \
	|| fail "objects grew $(field "$first_idle" 9) -> $(field "$last_idle" 9)"
awk -v a="$(field "$first_idle" 7)" -v b="$(field "$last_idle" 7)" 'BEGIN { exit !(b - a <= 10) }' \
	&& ok "memory $(field "$first_idle" 7) -> $(field "$last_idle" 7) MB" \
	|| fail "memory grew $(field "$first_idle" 7) -> $(field "$last_idle" 7) MB"
echo "While busy (lines with players):"
awk -F, 'NR > 1 && $2 > 0 { n++; cpu += $6; if ($6 > maxcpu) maxcpu = $6; if ($5 > maxb) maxb = $5; if ($7 > maxr) maxr = $7;
	up += $12; down += $13 }
	END { if (n) printf "  %d samples: cpu avg %.1f%% max %.1f%%, worst frame %.1f ms, peak memory %.1f MB, traffic avg %.0f / %.0f B/s\n",
		n, cpu / n, maxcpu, maxb, maxr, up / n, down / n }' "$LOGS/metrics.csv"
errors=$(log_errors "$LOGS/server_full.log")
if [ -n "$errors" ]; then fail "errors in the server log"; echo "$errors" | sort | uniq -c | sort -rn | head -5; else ok "no errors in the server log"; fi
echo
if [ $FAILURES -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES)"; fi
exit $FAILURES
