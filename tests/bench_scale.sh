#!/usr/bin/env bash
# Server cost by player count: bots join in steps (1, 2, 4, 8, ... players),
# all of them walking in circles and smoking and drinking the whole time (the
# busiest a player gets), and at each step the server's own metrics are
# averaged: CPU, slowest frame, memory and traffic.
#
#   tests/bench_scale.sh ["1 2 4 8 16 32"] [docker|native|remote]
#
# docker (default): the Linux ARM64 export (build/server/olddays-server.arm64,
# see tools/export_server.sh) in a container, as on the VPS. native: this
# Mac's Godot with --server (no CPU figure). remote: an already running
# server (SERVER, SSH, CONTAINER_FILTER as in tests/run_resilience_test.sh)
# started with --max-players at least the largest step; it must be empty.
# Bots are this Mac's Godot running tests/social_probe.tscn, capped at 60 fps.
#
# Prints a table and writes $LOGS/scale.csv. Bot health is shown too: input
# batches per player per second fall if this Mac can't keep the bots going,
# which would make the server look cheaper than it is.
set -u
. "$(dirname "$0")/log_errors.sh"

LEVELS=${1:-"1 2 4 8 16 32"}
MODE=${2:-docker}
GODOT="${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
PORT=7913
JOIN=127.0.0.1
INTERVAL=${INTERVAL:-10}   # seconds between metrics lines
SAMPLES=${SAMPLES:-3}      # metrics lines averaged per step
SETTLE=${SETTLE:-10}       # seconds after the last join before measuring
MAX=$(echo $LEVELS | tr ' ' '\n' | sort -n | tail -1)
LOGS="$(mktemp -d)"
CONTAINER=olddays-bench-$$
SERVER_PID=""
BOT_PIDS=()
echo "Logs: $LOGS (steps: $LEVELS, server: $MODE)"

cleanup() {
	for pid in "${BOT_PIDS[@]}"; do kill -9 "$pid" 2>/dev/null; done
	[ -n "$SERVER_PID" ] && kill -9 "$SERVER_PID" 2>/dev/null
	[ "$MODE" = docker ] && docker rm -f "$CONTAINER" >/dev/null 2>&1
}
trap cleanup EXIT

if [ "$MODE" = remote ]; then
	SERVER="${SERVER:-92.5.57.199:7777}"
	JOIN=${SERVER%:*}; PORT=${SERVER##*:}
	SSH="${SSH:-ssh -i $HOME/.ssh/oracle_ebakim.key -o IdentitiesOnly=yes ubuntu@$JOIN}"
	FILTER="${CONTAINER_FILTER:-name=5zlrk2x6nggop2zgn3jhx2kk}"
	SINCE=$($SSH date -u +%Y-%m-%dT%H:%M:%SZ)
	server_log() { $SSH "sudo -n docker logs --since $SINCE \$(sudo -n docker ps --filter $FILTER --format '{{.Names}}' | head -1) 2>&1"; }
elif [ "$MODE" = docker ]; then
	docker run -d --name "$CONTAINER" -p $PORT:$PORT/udp -v "$PROJECT/build/server:/srv:ro" node:24-bookworm \
		/srv/olddays-server.arm64 --headless -- --port=$PORT --max-players=$MAX \
		--metrics-interval=$INTERVAL --no-persistence >/dev/null || exit 1
	server_log() { docker logs "$CONTAINER" 2>&1; }
else
	"$GODOT" --headless --path "$PROJECT" -- --server --port=$PORT --max-players=$MAX \
		--metrics-interval=$INTERVAL --no-persistence >"$LOGS/server.log" 2>&1 &
	SERVER_PID=$!
	server_log() { cat "$LOGS/server.log"; }
fi

metrics() { server_log | grep '^\[Server\] players='; }
# Waits until the server has written $1 metrics lines in all.
wait_lines() {
	local deadline=$((SECONDS + ($1 - $(metrics | wc -l)) * INTERVAL + 60))
	while [ "$(metrics | wc -l)" -lt "$1" ]; do
		[ $SECONDS -gt $deadline ] && return 1
		sleep 2
	done
}
wait_lines 2 || { echo "The server wrote no metrics"; server_log | tail -5; exit 1; }

echo "players,cpu,worst_avg_ms,worst_max_ms,rss_mb,up_Bps,down_Bps,up_pps,down_pps,snapshot_payload_Bps,batches_per_player,mac_bot_cpu" \
	>"$LOGS/scale.csv"
bots=0
for level in $LEVELS; do
	while [ $bots -lt "$level" ]; do
		bots=$((bots + 1))
		"$GODOT" --headless --max-fps 60 --path "$PROJECT" res://tests/social_probe.tscn -- --name="Bot$bots" \
			--join=$JOIN --port=$PORT --probe-wander --probe-smoke-loop --quit-after-seconds=7200 \
			>"$LOGS/bot$bots.log" 2>&1 &
		BOT_PIDS+=($!); disown $!
		sleep 0.5
	done
	# Everyone in, then settle, then SAMPLES whole intervals with exactly
	# $level players.
	deadline=$((SECONDS + 90))
	until metrics | tail -1 | grep -q "players=$level "; do
		if [ $SECONDS -gt $deadline ]; then
			echo "Step $level: the server never reported $level players; stopping."
			metrics | tail -1 | cut -c1-80
			break 2
		fi
		sleep 2
	done
	sleep "$SETTLE"
	start=$(metrics | wc -l)
	wait_lines $((start + SAMPLES + 1)) || { echo "Step $level: metrics stopped"; break; }
	mac_cpu=$(ps -o %cpu= -p "$(IFS=,; echo "${BOT_PIDS[*]}")" | awk '{ s += $1 } END { printf "%.0f", s }')
	metrics | tail -n +$((start + 2)) | head -$SAMPLES | awk -v level=$level -v mac=$mac_cpu '{
		for (i = 2; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
		if (v["players"] != level) { bad++; next }
		split(v["worst_ms"], w, "/"); n++
		cpu += v["cpu"]; wa += w[1]; if (w[2] > wm) wm = w[2]; if (v["rss_mb"] > rss) rss = v["rss_mb"]
		up += v["up_Bps"]; down += v["down_Bps"]; upp += v["up_pps"]; downp += v["down_pps"]
		snap += v["snapshot_payload_Bps"]; batches += v["batches_ps"] }
		END { if (!n) exit 1
		printf "%d,%.1f,%.2f,%.2f,%.1f,%.0f,%.0f,%.0f,%.0f,%.0f,%.1f,%s\n", level, cpu / n, wa / n, wm, rss,
			up / n, down / n, upp / n, downp / n, snap / n, batches / n / level, mac }' >>"$LOGS/scale.csv" \
		|| echo "Step $level: player count changed while measuring"
	tail -1 "$LOGS/scale.csv"
done

server_log >"$LOGS/server_full.log"
echo
column -t -s, "$LOGS/scale.csv"
joined=$(grep -c 'joined as' "$LOGS/server_full.log")
echo "Bots started: $bots, joined: $joined"
errors=$(log_errors "$LOGS/server_full.log")
if [ -n "$errors" ]; then echo "Errors in the server log:"; echo "$errors" | sort | uniq -c | sort -rn | head -5; exit 1; fi
echo "No errors in the server log"
