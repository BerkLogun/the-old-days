# Sourced by the tests/run_*_test.sh scripts.
#
#   log_errors FILE   prints the error lines in a game log (nothing if clean)
#
# No engine messages are tolerated. (Until v0.2 B3 this let through
# "Unable to send packet on channel N, max channels: 0", which the host
# logged when sending to a player who was leaving; see docs/KNOWN_ISSUES.md.)

log_errors() {
	grep -E 'SCRIPT ERROR|ERROR:|^ERROR|Node not found' "$1"
}
