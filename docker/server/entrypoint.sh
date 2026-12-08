#!/bin/sh
# PID 1 of the server container. Godot can't catch SIGTERM, so this shell
# does: on TERM or INT it creates the stop file, the server sees it within a
# second, tells every player the server closed, and exits 0. Extra arguments
# go to the server (e.g. --max-players=2).
STOP="${OLDDAYS_STOP_FILE:-/tmp/olddays.stop}"
export OLDDAYS_STOP_FILE="$STOP"

/srv/olddays-server --headless -- "$@" &
pid=$!
trap 'echo "[Entrypoint] stop requested"; touch "$STOP"' TERM INT

# wait returns early when a signal arrives; keep waiting until the server is
# gone, then pass its exit code on.
status=0
while kill -0 "$pid" 2>/dev/null; do
	wait "$pid"
	status=$?
done
exit "$status"
