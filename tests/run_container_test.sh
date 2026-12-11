#!/usr/bin/env bash
# The server's container image, as the VPS runs it: starts, takes players,
# and stops cleanly on `docker stop` (SIGTERM -> entrypoint -> stop file).
#
#   tests/run_container_test.sh [image]     # default olddays-server:<version>
#
# Build the image first: tools/build_server_image.sh. Needs Docker; not in
# run_all.sh. Checks:
#   - the server starts as a non-root user with the image's defaults
#   - two players join through the published UDP port and see each other move
#   - docker stop: the entrypoint creates the stop file, the players are told
#     the server closed, the container exits 0 well before Docker's 10 s kill
#   - no errors in the server log
set -u
. "$(dirname "$0")/log_errors.sh"

GODOT=/Applications/Godot.app/Contents/MacOS/Godot
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=$(sed -n 's/^config\/version="\(.*\)"/\1/p' "$PROJECT/project.godot")
IMAGE="${1:-olddays-server:$VERSION}"
PORT=7812
NAME=olddays-container-test-$$
LOGS="$(mktemp -d)"
PIDS=()
FAILURES=0
# -v: also the container's anonymous /data volume (the image declares one).
cleanup() { kill -9 "${PIDS[@]}" 2>/dev/null; docker rm -f -v "$NAME" >/dev/null 2>&1; }
trap cleanup EXIT
ok() { echo "  [ok] $1"; }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }
check() { if [ "$1" -eq 0 ]; then ok "$2"; else fail "$2"; fi; }

echo "Logs: $LOGS (image $IMAGE)"
# The container listens on 7777 inside, as on the VPS; only the host side differs.
docker run -d --name "$NAME" -p $PORT:7777/udp -e OLDDAYS_METRICS_INTERVAL=5 "$IMAGE" >/dev/null \
	|| { echo "FAIL: docker run"; exit 1; }
sleep 3
for name in Alice Bob; do
	"$GODOT" --headless --path "$PROJECT" res://tests/social_probe.tscn -- --name=$name \
		--join=127.0.0.1 --port=$PORT --probe-players=2 --probe-wander --probe-report=12 \
		>"$LOGS/$name.log" 2>&1 &
	PIDS+=($!)
done
sleep 15
user=$(docker exec "$NAME" id -un 2>/dev/null)
[ "$user" = olddays ]; check $? "runs as user olddays (got '$user')"

start=$(date +%s)
docker stop "$NAME" >/dev/null
seconds=$(( $(date +%s) - start ))
code=$(docker inspect -f '{{.State.ExitCode}}' "$NAME")
docker logs "$NAME" >"$LOGS/server.log" 2>&1
sleep 2

grep -q 'joined as "Alice"' "$LOGS/server.log" && grep -q 'joined as "Bob"' "$LOGS/server.log"
check $? "both players joined the container"
grep -q '^\[Server\] players=2 fps=60' "$LOGS/server.log"; check $? "metrics with 2 players at 60 fps"
for name in Alice Bob; do
	grep -q "disconnected: The host closed the game." "$LOGS/$name.log"
	check $? "$name was told the server closed"
done
grep -q "^\[Entrypoint\] stop requested" "$LOGS/server.log" && grep -q "stopping: stop file" "$LOGS/server.log"
check $? "SIGTERM reached the server through the stop file"
[ "$code" = 0 ] && [ "$seconds" -lt 8 ]; check $? "exited with code $code after ${seconds} s"
# Until the server leaves the session no engine message is tolerated. After
# it, Godot 4.7.2's release template (not the debug one) logs "Attempt to
# disconnect a nonexistent connection" for the nodes the multiplayer API had
# cached; harmless, see docs/KNOWN_ISSUES.md. Anything else fails.
sed '/leaving the session/q' "$LOGS/server.log" >"$LOGS/server_running.log"
sed -n '/leaving the session/,$p' "$LOGS/server.log" >"$LOGS/server_shutdown.log"
errors=$(log_errors "$LOGS/server_running.log")
[ -z "$errors" ]; check $? "no errors in the server log while running"
[ -n "$errors" ] && echo "$errors" | head -5
errors=$(log_errors "$LOGS/server_shutdown.log" | grep -v "Attempt to disconnect a nonexistent connection from .*Signal: 'tree_exit\(ed\|ing\)', callable: ''")
[ -z "$errors" ]; check $? "no errors at shutdown other than the known release-build one"
[ -n "$errors" ] && echo "$errors" | head -5

if [ $FAILURES -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES)"; exit 1; fi
