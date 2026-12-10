#!/usr/bin/env bash
# Proximity voice chat over real ENet connections (tests/voice_probe.gd runs
# the real game on every process and talks through World/Voice with real
# Opus packets, without a microphone).
#
#   tests/run_voice_test.sh [path-to-godot]
#
# Players stand on the world's spawn points (in join order: (2,13), (5,15),
# (8,13), (11,16), then (3.5,13); the probes start half a second apart);
# with a hearing distance of 3 m (reach 3 + ROUTE_MARGIN = 5 m) neighbours
# hear each other and the rest don't. Who is in range is computed from the
# positions each probe logs, so a different join order still checks right.
# Every probe turns on the spot the whole time (movement traffic) and sends
# chat lines while voice flows. Times are seconds after a shared T0.
#
# a) Listen server (port 7843, hearing distance 3 m set by the host): Host,
#    Alice, Bob, Cem (voice off). Spurts one after another, then all at once;
#    Alice forges (authority-only RPCs, 8 malformed packets, a packet with
#    another player's id in it) and floods; the host quits while Alice and
#    Bob are talking (server shutdown mid-transmission).
# b) Dedicated server (port 7844, --server --voice-range=3 --stop-file):
#    Alice, Bob, Cem, Dan; Dan quits mid-spurt; Late joins at ~10 s and
#    talks; Bob forges and floods; the stop file comes while Alice and Late
#    are talking.
# c) Dedicated server (port 7845), default hearing distance (20 m): everyone
#    hears everyone (b's out-of-range pairs are in range here).
# Checks (the Python checker below, written to the logs directory):
#   - in-range listeners get >= MIN_RATIO of every packet sent while both
#     were in the session (and every END packet), out-of-range ones none;
#     nobody gets their own voice; a player with voice off gets nothing and
#     the server forwards nothing to them
#   - clients get the server's hearing distance (config_changed)
#   - forged authority-only RPCs refused by the engine (the only whitelisted
#     errors, server only), malformed packets refused and counted, a flood
#     cut to the rate limit's burst, another player's id inside a packet
#     changes nothing (it arrives under the sender's id)
#   - leaving mid-talk, joining late, the server stopping mid-talk: no errors
#   - chat messages sent during voice all arrive; movement snapshots keep
#     arriving at the normal rate and everyone sees the others turn
#   - no errors anywhere else; the dedicated server hears nothing, exits 0
#
# Other modes (not in run_all.sh):
#   IMPAIR="--latency=50 --jitter=15 --loss=2" [PAUSE=3] tests/run_voice_test.sh
#     runs b) with the clients behind tests/udp_impair.py (ports 7846/7847),
#     PAUSE stops the proxy that many seconds at T0+13 (SIGSTOP), and
#     reports received ratio, reordering, latency instead of the strict
#     clean-network thresholds (MIN_RATIO is lowered to fit the loss).
#   SERVER_BINARY=/path/olddays-server.arm64 tests/run_voice_test.sh
#     runs b) against that Linux ARM64 export in Docker (node:24-bookworm,
#     port 7848), clients from source on this Mac.
set -u
. "$(dirname "$0")/log_errors.sh"

GODOT="${1:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
LOGS="$(mktemp -d)"
FAILURES=0
PIDS=()
PROXY_PID=""
CONTAINER=""

cleanup() {
	kill -9 "${PIDS[@]}" 2>/dev/null
	[ -n "$PROXY_PID" ] && kill -CONT "$PROXY_PID" 2>/dev/null && kill -9 "$PROXY_PID" 2>/dev/null
	[ -n "$CONTAINER" ] && docker rm -f "$CONTAINER" >/dev/null 2>&1
	[ -n "${WATCHDOG:-}" ] && stop_watchdog
}
trap cleanup EXIT
watchdog() {
	( sleep "$1" && { echo "Timed out after $1 s; killing the game processes." >&2; pkill -9 -P $$; } ) &
	WATCHDOG=$!
	disown "$WATCHDOG"
}
stop_watchdog() {
	local sleeper
	sleeper=$(pgrep -P "$WATCHDOG")
	kill "$WATCHDOG" 2>/dev/null
	[ -n "$sleeper" ] && kill $sleeper 2>/dev/null
	WATCHDOG=""
}
ok() { echo "  [ok] $1"; }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }
check() { if [ "$1" -eq 0 ]; then ok "$2"; else fail "$2"; fi; }
now() { python3 -c 'import time; print("%.3f" % time.time())'; }
since_t0() { python3 -c "import time; print('%.3f' % (time.time() - $T0))"; }

start() { # name, args...
	local name=$1
	shift
	"$GODOT" --headless --path "$PROJECT" res://tests/voice_probe.tscn \
		-- --name="$name" --voice-t0="$T0" ${AUDIO:+--voice-audio="$AUDIO"} --quit-after-seconds=60 "$@" \
		>"$DIR/$name.log" 2>&1 &
	LAST_PID=$!
	PIDS+=($LAST_PID)
}
sleep_until() { # seconds after T0
	local wait
	wait=$(python3 -c "import time; print(max(0.0, $T0 + $1 - time.time()))")
	sleep "$wait"
}

# Speech to encode: macOS's say, as 48 kHz mono 16-bit WAV (else the probe
# makes up a voice-like signal).
AUDIO=""
if command -v say >/dev/null && command -v afconvert >/dev/null; then
	say -o "$LOGS/speech.aiff" "Hello there, can you hear me? This is the old days. We are standing by the" \
		"kiosk, smoking and talking about nothing at all. The quick brown fox jumps over the lazy dog." \
		2>/dev/null && afconvert -f WAVE -d LEI16@48000 -c 1 "$LOGS/speech.aiff" "$LOGS/speech.wav" 2>/dev/null \
		&& AUDIO="$LOGS/speech.wav"
fi

MIN_RATIO=0.98
CHECK_ARGS=()
if [ -n "${IMPAIR:-}" ]; then
	LOSS=$(echo "$IMPAIR" | sed -nE 's/.*--loss=([0-9.]+).*/\1/p')
	# Each packet crosses the proxy twice (speaker up, listener down).
	MIN_RATIO=$(python3 -c "print(round(max(0.5, (1 - ${LOSS:-0} / 100) ** 2 - 0.05 - ${PAUSE:-0} * 50 / 300), 3))")
	CHECK_ARGS+=(--impaired)
fi

cat >"$LOGS/voice_check.py" <<'PYTHON'
"""Checks one scenario's probe logs (see tests/run_voice_test.sh)."""
import argparse, json, math, os, re, statistics, sys

ap = argparse.ArgumentParser()
ap.add_argument("--dir", required=True)
ap.add_argument("--server", required=True)        # log name of the server (Host / Server)
ap.add_argument("--hear", type=float, required=True)
ap.add_argument("--margin", type=float, default=2.0)
ap.add_argument("--min-ratio", type=float, default=0.98)
ap.add_argument("--server-end", type=float, default=math.inf)
ap.add_argument("--forger", default="")
ap.add_argument("--malformed", type=int, default=0)
ap.add_argument("--flood", default="")
ap.add_argument("--leaver", default="")
ap.add_argument("--late", default="")
ap.add_argument("--closed", default="")             # names told the server closed
ap.add_argument("--impaired", action="store_true")
ap.add_argument("--whitelist", default="")          # extra error regex (server log only)
ap.add_argument("--pause", default="")              # "start:seconds" the proxy was stopped
ap.add_argument("--all-in-range", action="store_true")  # else the layout must have pairs out of range
a = ap.parse_args()

failures = 0
def check(cond, text):
    global failures
    print("  [%s] %s" % ("ok" if cond else "FAIL", text))
    if not cond:
        failures += 1

ERR = re.compile(r"SCRIPT ERROR|ERROR:|^ERROR|Node not found")
probes = {}
for file in sorted(os.listdir(a.dir)):
    if not file.endswith(".log") or file in ("proxy.log",):
        continue
    name = file[:-4]
    p = probes[name] = {"name": name, "id": None, "receiving": 1, "dedicated": 0, "start": None,
                        "end": math.inf, "reason": "", "config": [], "pos": [], "sent": [], "got": [],
                        "chat_sent": [], "chat_got": set(), "moves": [], "stats": None, "names": {},
                        "errors": [], "cut": False, "lines": [], "left_at": None}
    for line in open(os.path.join(a.dir, file), errors="replace"):
        line = line.rstrip("\n")
        p["lines"].append(line)
        if ERR.search(line):
            p["errors"].append((len(p["lines"]), line))
        if p["left_at"] is None and "] leaving the session" in line:
            p["left_at"] = len(p["lines"])
        if not line.startswith("[Voice"):
            continue
        kv = dict(re.findall(r"(\w+)=(\S+)", line))
        if line.startswith("[Voice self]"):
            p.update(id=int(kv["id"]), receiving=int(kv["receiving"]), dedicated=int(kv["dedicated"]),
                     start=float(kv["t"]))
        elif line.startswith("[Voice config]"):
            p["config"].append(float(kv["max"]))
        elif line.startswith("[Voice pos]"):
            p["pos"].append((float(kv["x"]), float(kv["y"]), float(kv["z"])))
        elif line.startswith("[Voice sent]"):
            p["sent"].append((int(kv["q"]), int(kv["e"]), float(kv["t"])))
        elif line.startswith("[Voice got]"):
            p["got"].append((int(kv["s"]), int(kv["q"]), int(kv["e"]), float(kv["t"])))
        elif line.startswith("[Voice chat-sent]"):
            m = re.match(r"\[Voice chat-sent\] t=(\S+) (.*)$", line)
            p["chat_sent"].append((m.group(2), float(m.group(1))))
        elif line.startswith("[Voice chat-got]"):
            p["chat_got"].add(line[len("[Voice chat-got] "):])
        elif line.startswith("[Voice move]"):
            yaws = {}
            for item in kv.get("yaws", "").split(","):
                if ":" in item:
                    i, y = item.split(":")
                    yaws[int(i)] = float(y)
            p["moves"].append((float(kv["t"]), int(kv["snaps"]), yaws))
        elif line.startswith("[Voice stats]"):
            p["stats"] = json.loads(line[len("[Voice stats] "):])
        elif line.startswith("[Voice names]"):
            p["names"] = json.loads(line[len("[Voice names] "):])
        elif line.startswith("[Voice end]"):
            p["end"] = float(kv["t"])
            p["reason"] = line.split("reason=", 1)[1]
        elif line.startswith("[Voice probe] cut mid-spurt"):
            p["cut"] = True

# Seconds when nothing could pass (proxy stopped), plus the catch-up after.
paused = (0.0, 0.0)
if a.pause:
    p0, p1 = (float(x) for x in a.pause.split(":"))
    paused = (p0, p0 + p1 + 1.5)
def in_pause(t0, t1):
    return t0 < paused[1] and t1 > paused[0]

server = probes.get(a.server)
players = {n: p for n, p in probes.items() if p["id"] is not None and not p["dedicated"]}
by_id = {p["id"]: p for p in players.values()}
missing = [n for n, p in probes.items() if n != a.server and p["id"] is None]
check(not missing and len(players) >= 2, "every probe started (%s)" % ", ".join(sorted(players)))
if missing:
    sys.exit(1)
server_end = a.server_end
if a.server in players:
    server_end = min(server_end, players[a.server]["end"])
reach = a.hear + a.margin

def position(p):
    if not p["pos"]:
        return None
    return tuple(statistics.median(v[i] for v in p["pos"]) for i in range(3))

print(" Hearing distance and positions")
for n, p in sorted(players.items()):
    check(p["config"] and abs(p["config"][-1] - a.hear) < 1e-3,
          "%s has the server's hearing distance %.1f m (%s)" % (n, a.hear, p["config"][-1] if p["config"] else "none"))
    pos = position(p)
    spread = max((math.dist(q, pos) for q in p["pos"]), default=0.0) if pos else 99
    check(pos is not None and spread < 0.3, "%s stood still at (%.1f, %.1f, %.1f), spread %.2f m"
          % ((n,) + (pos or (0, 0, 0)) + (spread,)))

print(" Routing (reach %.1f m = hearing distance + margin)" % reach)
in_pairs = out_pairs = 0
total_expected = total_got = 0
reordered = 0
latencies = []
for ln, L in sorted(players.items()):
    own = [g for g in L["got"] if g[0] == L["id"]]
    check(not own, "%s never got its own voice (%d)" % (ln, len(own)))
    if not L["receiving"]:
        check(not L["got"], "%s (voice off) got nothing (%d packets)" % (ln, len(L["got"])))
        if L["stats"] is not None:
            check(L["stats"]["arrived"] == 0, "%s (voice off): nothing even arrived (server sent %d)"
                  % (ln, L["stats"]["arrived"]))
        if server and server["stats"] is not None:
            sent_to = server["stats"]["forwarded_to"].get(str(L["id"]), 0)
            check(sent_to == 0, "the server forwarded nothing to %s (%d)" % (ln, sent_to))
        continue
    if L["stats"] is not None and ln != a.server:
        check(L["stats"]["arrived"] == L["stats"]["delivered"],
              "%s: everything that arrived was delivered (%d / %d; no own voice, nothing malformed)"
              % (ln, L["stats"]["arrived"], L["stats"]["delivered"]))
    for sn, S in sorted(players.items()):
        if S is L:
            continue
        d = math.dist(position(L), position(S))
        got = [g for g in L["got"] if g[0] == S["id"]]
        if d >= reach + 0.25:
            out_pairs += 1
            check(not got, "%s -> %s (%.1f m, out of range): nothing (%d)" % (sn, ln, d, len(got)))
            continue
        if d > reach - 0.25:
            print("  [--] %s -> %s at %.2f m: too close to the edge to judge" % (sn, ln, d))
            continue
        lo = max(L["start"], S["start"]) + 0.5
        hi = min(L["end"], S["end"], server_end) - 0.5
        expected = {q: t for q, e, t in S["sent"] if lo <= t <= hi and q < 50000}
        ends = {q for q, e, t in S["sent"] if lo <= t <= hi and q < 50000 and e}
        got_q = {q for s, q, e, t in got}
        n_got = len(got_q & expected.keys())
        if not expected:
            print("  [--] %s -> %s (%.1f m): %s sent nothing while both were in" % (sn, ln, d, sn))
            continue
        in_pairs += 1
        total_expected += len(expected)
        total_got += n_got
        ratio = n_got / len(expected)
        check(ratio >= a.min_ratio, "%s -> %s (%.1f m, in range): %d of %d packets (%.1f %%)"
              % (sn, ln, d, n_got, len(expected), 100 * ratio))
        if not a.impaired:
            missed_ends = ends - {q for s, q, e, t in got if e}
            check(not missed_ends, "%s -> %s: every END packet (%d)" % (sn, ln, len(ends)))
        high = -1
        sent_at = {q: t for q, e, t in S["sent"]}
        for s, q, e, t in got:
            if q in sent_at:
                latencies.append(t - sent_at[q])
            if q >= 50000:
                continue
            if high >= 0 and 0 < (high - q) % 65536 < 32768:
                reordered += 1
            else:
                high = q
if a.all_in_range:
    check(in_pairs > 0 and out_pairs == 0, "everyone is in range of everyone (%d pairs)" % in_pairs)
else:
    check(in_pairs > 0 and out_pairs > 0, "the layout has in-range (%d) and out-of-range (%d) pairs" % (in_pairs, out_pairs))
if latencies:
    latencies.sort()
    pct = lambda f: latencies[min(len(latencies) - 1, int(f * len(latencies)))] * 1000
    print("  [info] in range overall: %d of %d expected packets (%.2f %%), %d arrived out of order, "
          "latency median %.0f ms, p95 %.0f ms, max %.0f ms"
          % (total_got, max(total_expected, 1), 100.0 * total_got / max(total_expected, 1), reordered,
             pct(0.5), pct(0.95), latencies[-1] * 1000))

def hearers_of(S):
    """Players with voice on in range of S (clearly), present the whole run."""
    return [ln for ln, L in players.items() if L is not S and L["receiving"]
            and math.dist(position(L), position(S)) < reach - 0.25]

if a.forger:
    print(" Forgery and floods")
    F = players[a.forger]
    forged = [(ln, g) for ln, L in players.items() for g in L["got"] if g[1] == 60000]
    hearers = hearers_of(F)
    check(all(g[0] == F["id"] for ln, g in forged) and (len(forged) >= 1 if hearers and not a.impaired else True),
          "the packet with another player's id inside arrived only as %s's (at %s; in range: %s)"
          % (a.forger, sorted(ln for ln, g in forged), sorted(hearers)))
    srv_errors = [e for i, e in server["errors"]]
    auth = [e for e in srv_errors if re.match(r"^ERROR: RPC '(_deliver_voice|_set_config)' is not allowed on node "
            r"/root/Main/RetroScreen/GameViewport/World/Voice from: %d\. Mode is \"authority\", authority is 1\.$" % F["id"], e)]
    check(len(auth) == 2 or (a.impaired and len(auth) <= 2),
          "%s refused the 2 forged authority-only RPCs from %s (engine: \"not allowed\")" % (a.server, a.forger))
    if server["stats"] is not None:
        inv = server["stats"]["refused_invalid"]
        # Through a bad link some are lost, or refused for the rate first
        # (behind a burst); never accepted.
        check(inv == a.malformed or (a.impaired and inv <= a.malformed),
              "%s refused and counted the %d malformed packets (%d as malformed)" % (a.server, a.malformed, inv))
if a.flood:
    F = players[a.flood]
    flood_got = {ln: len([g for g in L["got"] if 50000 <= g[1] < 50200 and g[0] == F["id"]]) for ln, L in players.items()}
    check(max(flood_got.values()) <= 32, "a flood of 200 got through only up to the burst (30): %s" % flood_got)
    if not a.impaired and hearers_of(F):
        check(max(flood_got.values()) >= 25, "the burst itself got through")
    if server and server["stats"] is not None:
        rate = server["stats"]["refused_rate"]
        check(rate >= 160 or a.impaired, "%s refused %d of the flood for the rate" % (a.server, rate))

print(" Chat and movement during voice")
for ln, L in sorted(players.items()):
    hi = min(L["end"], server_end) - 0.5
    want = [(sn, text) for sn, S in players.items() for text, t in S["chat_sent"] if L["start"] + 0.5 <= t <= hi]
    lost = [w for w in want if "%s: %s" % w not in L["chat_got"]]
    check(want and not lost, "%s got all %d chat messages sent while it was in%s" % (ln, len(want), " (lost %s)" % lost if lost else ""))
    moves = [m for m in L["moves"] if L["start"] + 1 <= m[0] <= hi - 0.5]
    if ln != a.server and len(moves) >= 3:
        rate = (moves[-1][1] - moves[0][1]) / (moves[-1][0] - moves[0][0])
        steps = [(m2[1] - m1[1]) / (m2[0] - m1[0]) for m1, m2 in zip(moves, moves[1:])
                 if m2[0] > m1[0] and not in_pause(m1[0], m2[0])]
        floor = 14.0 if a.impaired else 18.0
        check(rate >= floor and min(steps) >= floor / 2,
              "%s: movement snapshots at %.1f/s (slowest second %.1f/s)" % (ln, rate, min(steps)))
    for sn, S in sorted(players.items()):
        if S is L:
            continue
        seen = [m[2][S["id"]] for m in moves if S["id"] in m[2] and not in_pause(m[0] - 1, m[0])
                and max(L["start"], S["start"]) + 1 <= m[0] <= min(S["end"], hi) - 1]
        if len(seen) < 3:
            continue
        turned = sum(1 for y1, y2 in zip(seen, seen[1:]) if abs(y2 - y1) > 0.05)
        check(turned >= 0.7 * (len(seen) - 1), "%s saw %s turning (%d of %d seconds)" % (ln, sn, turned, len(seen) - 1))

print(" Leaving, joining, stopping")
if a.leaver:
    D = players[a.leaver]
    check(D["cut"] and D["reason"] == "quit", "%s quit in the middle of a spurt" % a.leaver)
    check(any(re.search(r"\] player %d left$" % D["id"], l) for l in server["lines"]), "%s saw %s leave" % (a.server, a.leaver))
if a.late:
    L = players[a.late]
    heard = {g[0] for g in L["got"]}
    check(heard, "%s (joined late) hears the players in range: %s" % (a.late, sorted(by_id[i]["name"] for i in heard if i in by_id)))
for n in filter(None, a.closed.split(",")):
    check("The host closed the game." in players[n]["reason"], "%s was told the server closed (mid-talk: %s)"
          % (n, "yes" if players[n]["cut"] else "no"))
if server and server["dedicated"]:
    check(not server["got"] and (server["stats"] is None or server["stats"]["delivered"] == 0),
          "the dedicated server heard nothing itself")

print(" Errors")
white = re.compile(r"^ERROR: RPC '(_deliver_voice|_set_config)' is not allowed on node .*/World/Voice from: [0-9]+\. Mode is \"authority\", authority is 1\.$")
# --whitelist: only once the server has left the session (shutdown).
late_white = re.compile(a.whitelist) if a.whitelist else None
for n, p in sorted(probes.items()):
    errs = [e for i, e in p["errors"] if not (n == a.server and (white.match(e) or (
        late_white and p["left_at"] is not None and i > p["left_at"] and late_white.match(e))))]
    check(not errs, "%s: no errors%s" % (n, " (%s)" % " | ".join(errs[:3]) if errs else ""))
sys.exit(1 if failures else 0)
PYTHON

voice_check() { # dir, args...
	local dir=$1
	shift
	python3 -I "$LOGS/voice_check.py" --dir "$dir" --min-ratio "$MIN_RATIO" ${CHECK_ARGS[@]+"${CHECK_ARGS[@]}"} "$@"
	check $? "all checks above"
}

echo "Logs: $LOGS${AUDIO:+ (speech: $AUDIO)}"

# --- b) Dedicated server (also the IMPAIR and SERVER_BINARY modes) ------------
run_dedicated() { # port, client-port, label
	local port=$1 join_port=$2
	DIR="$LOGS/$3"
	mkdir -p "$DIR"
	local stop_file="$DIR/stop" server_pid="" server_name=Server
	PIDS=()
	T0=$(python3 -c 'import time; print(int(time.time()) + 6)')
	watchdog 70
	if [ -n "${SERVER_BINARY:-}" ]; then
		CONTAINER=olddays-voice-test-$$
		docker run -d --name "$CONTAINER" -p "$port:$port/udp" -v "$(dirname "$SERVER_BINARY"):/srv:ro" node:24-bookworm \
			"/srv/$(basename "$SERVER_BINARY")" --headless -- --port="$port" --voice-range=3 --max-players=5 \
			--metrics-interval=2 --stop-file=/tmp/stop >/dev/null || { fail "docker run"; return; }
		server_name=Container
		# Starting from a mounted binary takes Docker Desktop several seconds.
		local waited=0
		until docker logs "$CONTAINER" 2>&1 | grep -q '^\[Server\] started'; do
			sleep 1; waited=$((waited + 1))
			[ $waited -ge 40 ] && { fail "the container's server did not start in 40 s"; return; }
		done
		echo "  (the server in the container was ready after ~$waited s)"
		T0=$(python3 -c 'import time; print(int(time.time()) + 4)')
	else
		start Server --server --port="$port" --voice-range=3 --max-players=5 --metrics-interval=2 \
			--stop-file="$stop_file" --voice-report=17.5
		server_pid=$LAST_PID
	fi
	if [ -n "${IMPAIR:-}" ]; then
		python3 "$PROJECT/tests/udp_impair.py" --listen="$join_port" --target="$port" $IMPAIR >"$DIR/proxy.log" 2>&1 &
		PROXY_PID=$!
	fi
	sleep_until -3
	# Players quit 3 s after the stop file (6 s in Docker, where the stop
	# file is touched through docker exec and the server checks it once a
	# second), so they are still there to be told the server closed.
	local quit=22
	[ -n "$CONTAINER" ] && quit=25
	local common=(--join=127.0.0.1 --port="$join_port" --voice-players=4 --voice-quit=$quit)
	# Half a second apart, so they join (and get spawn points) in this order.
	start Alice "${common[@]}" --voice-talk="1:1.5|12:2|16:8" --voice-chat="2|12.5|13.5"
	sleep 0.5
	start Bob "${common[@]}" --voice-talk="3:1.5|12:2" --voice-chat="2|12.5|13.5" --voice-forge=15 --voice-flood=15.5
	sleep 0.5
	start Cem "${common[@]}" --voice-talk="5:1.5|12:2" --voice-chat="2|12.5|13.5"
	sleep 0.5
	start Dan --join=127.0.0.1 --port="$join_port" --voice-players=4 --voice-talk="6:4" --voice-chat="4" --voice-quit=8
	sleep_until 9
	start Late --join=127.0.0.1 --port="$join_port" --voice-players=4 --voice-quit=$quit --voice-talk="12:2|16:8" \
		--voice-chat="12.5|13.5"
	if [ -n "${PAUSE:-}" ] && [ -n "$PROXY_PID" ]; then
		sleep_until 13
		kill -STOP "$PROXY_PID"; sleep "$PAUSE"; kill -CONT "$PROXY_PID"
		echo "  (proxy paused for $PAUSE s at T0+13)"
	fi
	sleep_until 19
	local server_end
	server_end=$(since_t0)
	if [ -n "$CONTAINER" ]; then
		docker exec "$CONTAINER" touch /tmp/stop
	else
		touch "$stop_file"
	fi
	sleep_until $((quit + 1))
	for pid in "${PIDS[@]}"; do [ "$pid" != "$server_pid" ] && wait "$pid" 2>/dev/null; done
	local server_exit=0
	if [ -n "$CONTAINER" ]; then
		sleep 2
		docker logs "$CONTAINER" >"$DIR/Container.log" 2>&1
		server_exit=$(docker inspect -f '{{.State.ExitCode}}' "$CONTAINER")
		docker rm -f "$CONTAINER" >/dev/null 2>&1; CONTAINER=""
	fi
	[ -n "$server_pid" ] && { wait "$server_pid"; server_exit=$?; }
	if [ -n "$PROXY_PID" ]; then
		kill -TERM "$PROXY_PID"; wait "$PROXY_PID" 2>/dev/null; PROXY_PID=""
		grep '^\[Impair\]' "$DIR/proxy.log" | sed 's/^/  /'
	fi
	stop_watchdog
	echo "Dedicated server, --voice-range=3 ($3): Alice, Bob, Cem, Dan (quits mid-talk), Late (joins late)"
	local srv="$DIR/$server_name.log"
	! grep -qiE 'gdextension|twovoip' "$srv"; check $? "$server_name: no GDExtension / TwoVoIP messages (the codec is not in the server)"
	grep -q '^\[Server\] voice range 3\.0 m' "$srv"; check $? "$server_name logged its voice range (3 m)"
	grep -qE '^\[Server\] players=[1-5] .* voice_in_pps=[0-9.]+ voice_in_Bps=[0-9]+ voice_out_pps=[0-9.]+ voice_out_Bps=[0-9]+ voice_refused=[0-9]+' "$srv"
	check $? "$server_name's metrics line has the voice counters"
	local refused
	refused=$(grep -oE 'voice_refused=[0-9]+' "$srv" | cut -d= -f2 | paste -sd+ - | bc)
	echo "  [info] voice_refused summed over the metrics lines: ${refused:-0}"
	[ "$server_exit" -eq 0 ]; check $? "$server_name exited with 0 after the stop file (mid-talk)"
	# The release build logs a harmless message at shutdown (see run_container_test.sh).
	local white=""
	[ -n "${SERVER_BINARY:-}" ] && white="^ERROR: Attempt to disconnect a nonexistent connection from .*Signal: 'tree_exit(ed|ing)', callable: ''\\.$"
	voice_check "$DIR" --server "$server_name" --hear 3 --server-end "$server_end" --forger Bob --malformed 8 \
		--flood Bob --leaver Dan --late Late --closed Alice,Bob,Cem,Late ${white:+--whitelist "$white"} \
		${PAUSE:+--pause "13:$PAUSE"}
}

if [ -n "${IMPAIR:-}" ]; then
	echo "Through udp_impair.py $IMPAIR${PAUSE:+, paused $PAUSE s}; in-range threshold $MIN_RATIO"
	run_dedicated 7846 7847 impaired
elif [ -n "${SERVER_BINARY:-}" ]; then
	run_dedicated 7848 7848 container
else
	# --- a) Listen server ------------------------------------------------------
	DIR="$LOGS/listen"
	mkdir -p "$DIR"
	PIDS=()
	T0=$(python3 -c 'import time; print(int(time.time()) + 6)')
	watchdog 60
	start Host --host --port=7843 --voice-players=4 --voice-hear=3 --voice-talk="1:1.5|9:2" \
		--voice-chat="2|10" --voice-report=14.5 --voice-quit=16
	sleep_until -3
	common=(--join=127.0.0.1 --port=7843 --voice-players=4 --voice-quit=19.5)
	start Alice "${common[@]}" --voice-talk="3:1.5|9:2|14:5" --voice-chat="2|10" --voice-forge=12 --voice-flood=12.5
	sleep 0.5
	start Bob "${common[@]}" --voice-talk="5:1.5|9:2|14:5" --voice-chat="2|10"
	sleep 0.5
	start Cem "${common[@]}" --voice-talk="7:1.5|9:2" --voice-chat="2|10" --voice-off
	for pid in "${PIDS[@]}"; do wait "$pid"; done
	stop_watchdog
	echo "Listen server, hearing distance 3 m: Host, Alice, Bob, Cem (voice off); host quits mid-talk"
	voice_check "$DIR" --server Host --hear 3 --forger Alice --malformed 8 --flood Alice --closed Alice,Bob,Cem

	run_dedicated 7844 7844 dedicated

	# --- c) Dedicated server, default hearing distance --------------------------
	DIR="$LOGS/default-range"
	mkdir -p "$DIR"
	PIDS=()
	T0=$(python3 -c 'import time; print(int(time.time()) + 5)')
	watchdog 40
	start Server --server --port=7845 --stop-file="$DIR/stop" --voice-report=8
	SERVER_PID=$LAST_PID
	sleep_until -3
	common=(--join=127.0.0.1 --port=7845 --voice-players=3 --voice-quit=10)
	start Alice "${common[@]}" --voice-talk="1:1.5" --voice-chat="2"
	start Bob "${common[@]}" --voice-talk="3:1.5" --voice-chat="2"
	start Cem "${common[@]}" --voice-talk="5:1.5" --voice-chat="2"
	for pid in "${PIDS[@]}"; do [ "$pid" != "$SERVER_PID" ] && wait "$pid"; done
	touch "$DIR/stop"
	wait "$SERVER_PID"
	SERVER_EXIT=$?
	stop_watchdog
	echo "Dedicated server, default hearing distance (${DIR##*/}): Alice, Bob, Cem all in range"
	grep -q '^\[Server\] voice range 20\.0 m' "$DIR/Server.log"; check $? "default voice range 20 m"
	[ "$SERVER_EXIT" -eq 0 ]; check $? "server exited with 0"
	voice_check "$DIR" --server Server --hear 20 --all-in-range
fi

if [ "$FAILURES" -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES failure(s)); logs in $LOGS"; fi
[ "$FAILURES" -eq 0 ]
