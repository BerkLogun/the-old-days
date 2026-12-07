# Sourced by the tests/run_*_test.sh scripts.
#
#   log_errors FILE   prints the error lines in a game log (nothing if clean)
#
# Known, tolerated engine message (remove once fixed):
#   "Unable to send packet on channel N, max channels: 0"
#   "max channels: 0" means ENet has already reset that peer: it is leaving.
#   Godot still lists the peer for the rest of that update, so the host may
#   send it one more message (a movement update, or "player X left" when two
#   players leave at the same moment). Nothing is lost; the peer is gone.
#   Probably because Network closes the transport with a hard close() instead
#   of a graceful ENet disconnect; to be fixed in the networking milestone of
#   the v0.2 refactor.
KNOWN_ENGINE_ERROR='Unable to send packet on channel [0-9]+, max channels: 0'

log_errors() {
	grep -E 'SCRIPT ERROR|ERROR:|^ERROR|Node not found' "$1" | grep -vE "$KNOWN_ENGINE_ERROR"
}
