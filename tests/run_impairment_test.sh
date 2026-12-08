#!/usr/bin/env bash
# The movement sync test (run_sync_test.sh) over bad connections: the clients'
# traffic goes through tests/udp_impair.py. Same checks as over a clean one.
#
#   tests/run_impairment_test.sh [path-to-godot]
#
# Profiles (one-way latency / extra random delay / loss, each direction):
#   internet  50 ms / 0-15 ms / 2%    (~100-130 ms round trip)
#   poor      100 ms / 0-30 ms / 5%   (~200-260 ms round trip)
#   wifi      20 ms, delivered in bursts every 200 ms (Wi-Fi power saving)
set -u
cd "$(dirname "$0")"
FAILED=()
run() { # name, impair-args
	echo "=== $1: $2"
	local out status
	out=$(IMPAIR="$2" ./run_sync_test.sh "${@:3}")
	status=$?
	echo "$out" | grep -E '^Logs|\[FAIL\]|Impair|Probe prediction|^(PASS|FAIL)'
	[ $status -eq 0 ] || FAILED+=("$1")
}
run internet "--latency=50 --jitter=15 --loss=2 --seed=1" "$@"
run poor "--latency=100 --jitter=30 --loss=5 --seed=2" "$@"
run wifi "--latency=20 --burst=200 --seed=3" "$@"
echo
if [ ${#FAILED[@]} -eq 0 ]; then echo "PASS"; else echo "FAIL (${FAILED[*]})"; exit 1; fi
