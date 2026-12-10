#!/usr/bin/env bash
# Proximity voice chat END TO END: the real VoiceClient pipeline across real
# processes (tests/voice_e2e_probe.gd). Every process runs the real game;
# each player's own VoiceClient records from a VoiceTestSource (a synthetic
# microphone: speech-like tone bursts) through its set_input_source hook,
# encodes with Opus, sends through VoiceService; the server routes by
# distance; every listener's VoiceSpeaker (AudioStreamPlayer3D under the
# speaker's drawn body) decodes and plays it. Headless runs use the Dummy
# audio driver: no microphone, but 3D playback is mixed (the Voice bus peak
# is measured), so decode / queue / underflow numbers are real.
#
#   tests/run_voice_e2e_test.sh [path-to-godot]
#   SOAK=180 tests/run_voice_e2e_test.sh     also d) (measurements, ~4 min)
#   ONLY=a|b|d tests/run_voice_e2e_test.sh   one scenario
#
# Ports 7871-7873 only.
#
# The server places players along the road (z = 1), x as below, by
# Player.teleport on the server (the owner's prediction reconciles to it):
# a) Listen server (7871), default hearing distance 20 m (reach 22 m):
#    Host -20, Alice -17 (3 m), Bob -5 (12 m from Alice), Cem 23 (40 m).
#    Alice push-to-talk; Host open mic (silence sends nothing); Alice
#    switches PTT -> open mic -> PTT; Alice mutes her mic; Bob mutes Alice
#    locally, then unmutes; Bob turns voice off and on; the host moves Alice
#    (the voice follows her drawn body); chat during voice.
# b) Dedicated server (7872, --voice-range=25, reach 27 m): Alice -17,
#    Dan -14, Bob -5, Cem 25, then Eve -11 (late joiner). One talker, three
#    at once, Cem (out of range) talks to nobody, Dan leaves while talking,
#    Eve joins late (while Alice talks) and hears / talks, the stop file comes while Alice and
#    Bob talk: server exits 0.
# c) Attenuation sanity on listeners of a) and b): the gain the engine
#    applies (AudioStreamPlayer3D unit_size / max_distance /
#    attenuation_model / max_db, Godot's formula) falls with distance and is
#    0 beyond max_distance; max_distance is the server's hearing distance;
#    the Voice bus peak is louder for the near speaker.
# d) (SOAK=seconds) Dedicated server (7873): Alice, Bob, Cem talk (open
#    mic), Dan listens; idle, 1 talker, 3 talkers windows (CPU, traffic),
#    then SOAK seconds of talk spurts (memory / object counts / RSS).
set -u
. "$(dirname "$0")/log_errors.sh"

GODOT="${1:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
LOGS="$(mktemp -d)"
FAILURES=0
PIDS=()
SAMPLER_PID=""
SOAK="${SOAK:-0}"
ONLY="${ONLY:-}"

cleanup() {
	kill -9 "${PIDS[@]}" 2>/dev/null
	[ -n "$SAMPLER_PID" ] && kill "$SAMPLER_PID" 2>/dev/null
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
since_t0() { python3 -c "import time; print('%.3f' % (time.time() - $T0))"; }
sleep_until() { # seconds after T0
	sleep "$(python3 -c "import time; print(max(0.0, $T0 + $1 - time.time()))")"
}

start() { # name, args...
	local name=$1
	shift
	"$GODOT" --headless --path "$PROJECT" res://tests/voice_e2e_probe.tscn \
		-- --name="$name" --e2e-t0="$T0" "$@" >"$DIR/$name.log" 2>&1 &
	LAST_PID=$!
	PIDS+=($LAST_PID)
	echo "$LAST_PID $name" >>"$DIR/pids.txt"
}

# CPU time and RSS of every process of the scenario, once a second (ps).
start_sampler() {
	python3 -I - "$DIR/pids.txt" "$DIR/ps.txt" "$T0" <<'PYTHON' &
import subprocess, sys, time
pids_file, out_file, t0 = sys.argv[1], sys.argv[2], float(sys.argv[3])
def seconds(text):
    total = 0.0
    for part in text.split(":"):
        total = total * 60 + float(part)
    return total
with open(out_file, "w") as out:
    while True:
        try:
            pids = [l.split()[0] for l in open(pids_file) if l.strip()]
        except OSError:
            pids = []
        if pids:
            r = subprocess.run(["ps", "-o", "pid=,time=,rss=", "-p", ",".join(pids)], capture_output=True, text=True)
            now = time.time() - t0
            for line in r.stdout.splitlines():
                pid, cpu, rss = line.split()
                out.write("%.3f %s %.2f %s\n" % (now, pid, seconds(cpu), rss))
            out.flush()
        time.sleep(1.0)
PYTHON
	SAMPLER_PID=$!
}
stop_sampler() { [ -n "$SAMPLER_PID" ] && kill "$SAMPLER_PID" 2>/dev/null; wait "$SAMPLER_PID" 2>/dev/null; SAMPLER_PID=""; }

cat >"$LOGS/e2e_check.py" <<'PYTHON'
"""Checks one scenario's probe logs (see tests/run_voice_e2e_test.sh)."""
import argparse, json, math, os, re, statistics, sys

ap = argparse.ArgumentParser()
ap.add_argument("--dir", required=True)
ap.add_argument("--scenario", required=True)
ap.add_argument("--server", required=True)
ap.add_argument("--hear", type=float, required=True)
ap.add_argument("--server-end", type=float, default=math.inf)
ap.add_argument("--soak-start", type=float, default=0)
ap.add_argument("--soak-end", type=float, default=0)
a = ap.parse_args()
MARGIN = 2.0
REACH = a.hear + MARGIN
FRAME = 0.02

failures = 0
def check(cond, text):
    global failures
    print("  [%s] %s" % ("ok" if cond else "FAIL", text))
    if not cond:
        failures += 1
def info(text):
    print("  [info] %s" % text)

ERR = re.compile(r"SCRIPT ERROR|ERROR:|^ERROR|Node not found")
P = {}
for file in sorted(os.listdir(a.dir)):
    if not file.endswith(".log"):
        continue
    name = file[:-4]
    p = P[name] = dict(name=name, id=None, dedicated=0, available=0, selfs=0, config=[], steps=[], tx=[], rx=[],
                       dec=[], ind=[], speaking=[], ticks=[], spk=[], mem=[], chat_sent=[], chat_got=set(),
                       stats=None, end=math.inf, reason="", cut=False, errors=[], lines=[], place=[])
    for line in open(os.path.join(a.dir, file), errors="replace"):
        line = line.rstrip("\n")
        p["lines"].append(line)
        if ERR.search(line):
            p["errors"].append(line)
        if not line.startswith("[E2E"):
            continue
        tag, _, rest = line.partition("] ")
        kv = dict(re.findall(r"(\w+)=(\S+)", rest))
        if tag == "[E2E self":
            p.update(id=int(kv["id"]), dedicated=int(kv["dedicated"]), available=int(kv["available"]),
                     start=float(kv["t"]))
            p["selfs"] += 1
        elif tag == "[E2E config":
            p["config"].append((float(kv["t"]), float(kv["max"])))
        elif tag == "[E2E step":
            p["steps"].append((float(kv["t"]), kv["action"]))
        elif tag == "[E2E tx":
            p["tx"].append((int(kv["q"]), int(kv["e"]), int(kv["b"]), float(kv["tm"]), float(kv["t"])))
        elif tag == "[E2E rx":
            p["rx"].append((int(kv["s"]), int(kv["q"]), int(kv["e"]), float(kv["t"])))
        elif tag == "[E2E dec":
            p["dec"].append((int(kv["s"]), int(kv["q"]), int(kv["ql"]), float(kv["t"])))
        elif tag == "[E2E ind":
            p["ind"].append((int(kv["s"]), int(kv["on"]), float(kv["t"])))
        elif tag == "[E2E speaking":
            p["speaking"].append((int(kv["s"]), int(kv["on"]), float(kv["t"])))
        elif tag == "[E2E tick":
            p["ticks"].append(json.loads(rest))
        elif tag == "[E2E spk":
            p["spk"].append(json.loads(rest))
        elif tag == "[E2E mem":
            p["mem"].append(json.loads(rest))
        elif tag == "[E2E chat-sent":
            m = re.match(r"t=(\S+) (.*)$", rest)
            p["chat_sent"].append((m.group(2), float(m.group(1))))
        elif tag == "[E2E chat-got":
            p["chat_got"].add(rest)
        elif tag == "[E2E stats":
            p["stats"] = json.loads(rest)
        elif tag == "[E2E end":
            p["end"] = float(kv["t"])
            p["reason"] = rest.split("reason=", 1)[1]
        elif tag == "[E2E cut":
            p["cut"] = True

server = P[a.server]
players = {n: p for n, p in P.items() if p["id"] is not None and not p["dedicated"]}
ids = {p["id"]: n for n, p in players.items()}
missing = [n for n, p in P.items() if p["id"] is None]
check(not missing, "every process started (%s)" % ", ".join(sorted(P)))
if missing:
    sys.exit(1)
server_end = min(a.server_end, server["end"])

def pid(n): return players[n]["id"]
def tx(n, t0, t1, audio_only=False):
    return [x for x in players[n]["tx"] if t0 <= x[4] < t1 and (not audio_only or not (x[1] and x[2] <= 3))]
def rx(ln, sn, t0, t1):
    return [x for x in players[ln]["rx"] if x[0] == pid(sn) and t0 <= x[3] < t1]
def spk_at(ln, sn, t, field):
    """A speaker counter on listener ln for speaker sn at the last tick <= t (0 if none yet)."""
    best = None
    for e in players[ln]["spk"]:
        if e["s"] == pid(sn) and e["t"] <= t and e.get("exists"):
            best = e
    return best[field] if best else 0
def spk_delta(ln, sn, t0, t1, field):
    return spk_at(ln, sn, t1, field) - spk_at(ln, sn, t0, field)
def tick_at(n, t):
    best = None
    for e in P[n]["ticks"]:
        if e["t"] <= t:
            best = e
    return best
def fwd_to(t, ln):
    tk = tick_at(a.server, t)
    return tk["svc"]["forwarded_to"].get(str(pid(ln)), 0) if tk else 0
def steps(n, prefix):
    return [(t, s) for t, s in P[n]["steps"] if s.startswith(prefix)]
def windows(n):
    """[(press, release)] push-to-talk windows of n."""
    out, down = [], None
    for t, s in P[n]["steps"]:
        if s == "ptt:1":
            down = t
        elif s == "ptt:0" and down is not None:
            out.append((down, t))
            down = None
    return out
def position(n):
    pos = [tuple(e["pos"]) for e in players[n]["ticks"] if "pos" in e and e["t"] > 0.5]
    return tuple(statistics.median(v[i] for v in pos) for i in range(3)) if pos else None
def dist(n1, n2):
    return math.dist(position(n1), position(n2))
def heard(ln, sn, t0, t1):
    """Frames listener ln's speaker for sn decoded or skipped (to catch up) in the window."""
    return spk_delta(ln, sn, t0, t1, "played") + spk_delta(ln, sn, t0, t1, "dropped")

print(" Setup")
for n, p in sorted(players.items()):
    check(p["available"] == 1 and p["selfs"] == 1, "%s: voice available with the test microphone, one session (id %d)"
          % (n, p["id"]))
    check(p["config"] and abs(p["config"][-1][1] - a.hear) < 1e-3, "%s has the server's hearing distance %.1f m (%s)"
          % (n, a.hear, p["config"][-1][1] if p["config"] else "none"))
    pos = position(n)
    print("  [--] %s stands at (%.1f, %.1f)" % (n, pos[0], pos[2]))

print(" Self")
for n, p in sorted(players.items()):
    own = [x for x in p["rx"] if x[0] == p["id"]]
    own_speaker = any(e.get("client", {}).get("own_speaker") for e in p["ticks"])
    check(not own and not own_speaker and all(e["s"] != p["id"] for e in p["spk"]),
          "%s never received its own voice (%d) and has no speaker for itself" % (n, len(own)))
    refused = max((e.get("client", {}).get("refused", 0) for e in p["ticks"]), default=0)
    check(refused == 0, "%s's VoiceClient refused no packet (%d)" % (n, refused))

def routing(exclude=lambda ln, t: False):
    """Every packet a player sent while a listener was in and in range arrived; none out of range."""
    print(" Routing (reach %.1f m)" % REACH)
    in_pairs = out_pairs = 0
    for sn, S in sorted(players.items()):
        for ln, L in sorted(players.items()):
            if ln == sn:
                continue
            d = dist(ln, sn)
            got = {x[1] for x in L["rx"] if x[0] == S["id"] and x[3] > 0.5}
            lo = max(L["start"], S["start"], 0.5) + 0.5
            hi = min(L["end"], S["end"], server_end) - 0.5
            sent = [x for x in S["tx"] if lo <= x[4] <= hi and not exclude(ln, x[4])]
            if d >= REACH + 0.25:
                out_pairs += 1
                check(not got, "%s -> %s (%.1f m, out of range): nothing (%d)" % (sn, ln, d, len(got)))
                continue
            if not sent:
                continue
            in_pairs += 1
            n_got = len({x[0] for x in sent} & got)
            ends = {x[0] for x in sent if x[1]}
            got_ends = {x[1] for x in L["rx"] if x[0] == S["id"] and x[2]}
            check(n_got >= 0.98 * len(sent) and ends <= got_ends,
                  "%s -> %s (%.1f m, in range): %d of %d packets, %d of %d END packets"
                  % (sn, ln, d, n_got, len(sent), len(ends & got_ends), len(ends)))
    check(in_pairs > 0 and out_pairs > 0, "the layout has in-range (%d) and out-of-range (%d) pairs" % (in_pairs, out_pairs))

def decoded_spurt(ln, sn, t0, t1, expected, tolerance=6):
    """ln's speaker for sn decoded (or skipped) about `expected` frames in the window."""
    played = spk_delta(ln, sn, t0, t1, "played")
    dropped = spk_delta(ln, sn, t0, t1, "dropped")
    concealed = spk_delta(ln, sn, t0, t1, "fec") + spk_delta(ln, sn, t0, t1, "plc")
    errors = spk_delta(ln, sn, t0, t1, "dec_err") + spk_delta(ln, sn, t0, t1, "late")
    check(abs(played + dropped - expected) <= tolerance and errors == 0 and played >= expected - 4 * tolerance,
          "%s decoded %s's spurt: %d frames played + %d skipped to catch up (sent %d audio), %d concealed, "
          "%d errors/late" % (ln, sn, played, dropped, expected, concealed, errors))
    return played, dropped

def attenuation(ln, t):
    """The gains the engine would apply on listener ln at time t."""
    entries = {}
    for e in players[ln]["spk"]:
        if e.get("exists") and abs(e["t"] - t) <= 0.6:
            entries[e["name"]] = e
    rows = sorted(entries.values(), key=lambda e: e["dist"])
    text = ", ".join("%s %.1f m gain %.3f (%.1f dB)" % (e["name"], e["dist"], e["gain"],
                     20 * math.log10(e["gain"]) if e["gain"] > 0 else -math.inf) for e in rows)
    mono = all(r1["gain"] > r2["gain"] or (r1["gain"] == 0 and r2["gain"] == 0) for r1, r2 in zip(rows, rows[1:])
               if r2["dist"] - r1["dist"] > 0.5)
    beyond = all(e["gain"] == 0 for e in rows if e["dist"] > e["maxd"])
    inside = all(e["gain"] > 0 for e in rows if e["dist"] < e["maxd"])
    check(len(rows) >= 2 and mono and beyond and inside,
          "%s at t=%.0f: gain falls with distance, 0 beyond max_distance: %s" % (ln, t, text))
    check(all(abs(e["maxd"] - a.hear) < 1e-3 and abs(e["unit"] - min(2.0, a.hear / 2)) < 1e-3 and e["model"] == 0
              and abs(e["max_db"] - 3.0) < 1e-3 and e["bus"] == "Voice" for e in rows),
          "%s's speakers: max_distance = the server's %.0f m, unit_size %.1f, inverse distance, max_db 3, Voice bus"
          % (ln, a.hear, min(2.0, a.hear / 2)))
    return {e["name"]: e for e in rows}

def speaker_placement(ln):
    entries = [e for e in players[ln]["spk"] if e.get("exists") and e["t"] > 1.0]
    bad = [e for e in entries if not (e["under_player"] and e["off_h"] < 0.3 and 1.0 < e["off_y"] < 2.0)]
    check(entries and not bad, "%s: every speaker is under its player's node, at the drawn body's mouth "
          "(%d samples; worst horizontal offset %.2f m, height %.2f-%.2f m)%s"
          % (ln, len(entries), max((e["off_h"] for e in entries), default=0),
             min((e["off_y"] for e in entries), default=0), max((e["off_y"] for e in entries), default=0),
             " BAD: %s" % bad[:2] if bad else ""))

def chat_and_movement():
    print(" Chat and movement during voice")
    for ln, L in sorted(players.items()):
        hi = min(L["end"], server_end) - 0.5
        want = [(sn, text) for sn, S in players.items() for text, t in S["chat_sent"] if L["start"] + 0.5 <= t <= hi]
        lost = [w for w in want if "%s: %s" % w not in L["chat_got"]]
        check(want and not lost, "%s got all %d chat messages sent while it was in%s"
              % (ln, len(want), " (lost %s)" % lost if lost else ""))
        if ln == a.server:
            continue
        ticks = [e for e in L["ticks"] if max(L["start"], 0) + 1 <= e["t"] <= hi - 0.5]
        if len(ticks) >= 3:
            rate = (ticks[-1]["snaps"] - ticks[0]["snaps"]) / (ticks[-1]["t"] - ticks[0]["t"])
            check(rate >= 18.0, "%s: movement snapshots at %.1f/s" % (ln, rate))

def latency(pairs):
    print(" Latency (one machine, shared clock)")
    for sn, ln in pairs:
        S, L = players[sn], players[ln]
        mouth = {x[0]: x[3] for x in S["tx"] if not (x[1] and x[2] <= 3)}
        sent = {x[0]: x[4] for x in S["tx"]}
        arrive = {x[1]: x[3] for x in L["rx"] if x[0] == S["id"]}
        net = [arrive[q] - sent[q] for q in arrive if q in sent and arrive[q] > sent[q] - 0.001]
        cap = [sent[q] - mouth[q] for q in mouth]
        ear = []
        first = []
        firsts_seen = set()
        for s, q, ql, t in L["dec"]:
            if s != S["id"] or q not in mouth:
                continue
            ear.append(t + ql / 48000.0 - mouth[q])
        # First decode of each spurt: from the spurt's first sample spoken.
        spurt_start = {}
        prev = None
        for x in S["tx"]:
            if prev is None or prev[1]:
                spurt_start[x[0]] = x[3] - FRAME
            prev = x
        starts = sorted(spurt_start.items(), key=lambda kv: kv[1])
        dec = [d for d in L["dec"] if d[0] == S["id"]]
        for q0, t_first_sample in starts:
            later = [d for d in dec if d[3] > t_first_sample]
            if later and later[0][3] - t_first_sample < 1.0:
                first.append(later[0][3] - t_first_sample)
        def stat(v):
            v = sorted(v)
            return "median %.0f ms, p95 %.0f ms, max %.0f ms (n=%d)" % (
                1000 * v[len(v) // 2], 1000 * v[min(len(v) - 1, int(0.95 * len(v)))], 1000 * v[-1], len(v)) if v else "n/a"
        info("%s -> %s: sample->packet sent %s" % (sn, ln, stat(cap)))
        info("%s -> %s: packet sent->arrived %s" % (sn, ln, stat(net)))
        info("%s -> %s: first sample of a spurt -> first frame decoded %s" % (sn, ln, stat(first)))
        info("%s -> %s: newest sample -> played out (decode time + queued audio) %s" % (sn, ln, stat(ear)))

def playback_stats(ln):
    spk = {}
    for e in players[ln]["spk"]:
        if e.get("exists"):
            spk[e["name"]] = e
    for name, e in sorted(spk.items()):
        info("%s hearing %s: played %d, skipped %d, late %d, dup %d, fec %d, plc %d, decode errors %d, spurts %d, "
             "queue ahead %d ms, decode %.3f ms per s of audio" % (ln, name, e["played"], e["dropped"], e["late"],
             e["dup"], e["fec"], e["plc"], e["dec_err"], e["spurts"], e["queue_ahead"] / 48,
             e["decode_usec"] / 1000.0 / max(e["played"] * FRAME, 0.001)))

def net_window(n, t0, t1, key):
    v = [e[key] for e in P[n]["ticks"] if t0 <= e["t"] <= t1 and key in e]
    return sum(v) / len(v) if v else float("nan")

def errors():
    print(" Errors")
    for n, p in sorted(P.items()):
        check(not p["errors"], "%s: no errors%s" % (n, " (%s)" % " | ".join(p["errors"][:3]) if p["errors"] else ""))

# --- a) listen server -------------------------------------------------------------------
if a.scenario == "listen":
    al, bo, ce, ho = pid("Alice"), pid("Bob"), pid("Cem"), pid("Host")
    print(" Layout")
    for n1, n2, want in [("Host", "Alice", 3), ("Alice", "Bob", 12), ("Alice", "Cem", 40), ("Host", "Bob", 15)]:
        check(abs(dist(n1, n2) - want) < 0.5, "%s-%s %.1f m (want %d)" % (n1, n2, dist(n1, n2), want))
    routing(exclude=lambda ln, t: ln == "Bob" and 22.8 <= t <= 25.8)  # Bob had voice off then

    print(" Push-to-talk (Alice, 4-6 s)")
    (p0, p1) = windows("Alice")[0]
    before = [x for x in players["Alice"]["tx"] if x[4] < p0]
    check(not before, "Alice sent nothing before pressing the key (%d), though her microphone was loud" % len(before))
    spurt = tx("Alice", p0, p1 + 0.2)
    audio = [x for x in spurt if not x[1] or x[2] > 3]
    ends = [x for x in spurt if x[1]]
    check(abs(len(audio) - 100) <= 3 and len(ends) == 1 and ends[0][4] - p1 < 0.05,
          "Alice sent %d audio packets in 2 s and one END %.0f ms after release" % (len(audio), 1000 * (ends[0][4] - p1) if ends else -1))
    after = tx("Alice", p1 + 0.2, 12.0)
    check(not after, "nothing after the release until the next test step (%d)" % len(after))
    for ln in ["Host", "Bob"]:
        decoded_spurt(ln, "Alice", p0 - 0.6, p1 + 1.0, len(audio))
    check(not [x for x in players["Cem"]["rx"] if x[3] > 0.5], "Cem (40 m+) received nothing at all")
    info("payload: %.1f bytes per packet on average" % (sum(x[2] for x in audio) / max(len(audio), 1)))

    print(" Open mic (Host)")
    silent = tx("Host", 7.0, 8.0)
    check(not silent and steps("Host", "mode:open"), "open mic with a silent microphone sends nothing (%d)" % len(silent))
    host_spurt = tx("Host", 8.0, 10.9)
    h_audio = [x for x in host_spurt if not x[1] or x[2] > 3]
    h_end = [x for x in host_spurt if x[1]]
    check(110 <= len(h_audio) <= 130 and len(h_end) == 1 and 10.3 <= h_end[0][4] <= 10.6,
          "loud for 2 s: %d packets (2 s + %d ms hang), END at %.2f s" % (len(h_audio), 400, h_end[0][4] if h_end else -1))
    for ln in ["Alice", "Bob"]:
        decoded_spurt(ln, "Host", 7.6, 11.5, len(h_audio))
    check(not rx("Cem", "Host", 0, 99), "Cem received nothing from the host")
    quiet = tx("Host", 10.9, 13.0)
    check(not quiet, "back to push-to-talk without the key: a loud microphone sends nothing (%d)" % len(quiet))

    print(" Mode switch PTT -> open mic -> PTT (Alice, no reconnect)")
    open_part = tx("Alice", 12.0, 13.1)
    gap = tx("Alice", 13.1, 13.5)
    ptt_part = tx("Alice", 13.5, 14.7)
    check(open_part and open_part[-1][1] == 1 and 45 <= len(open_part) <= 58,
          "open mic sent at once (%d packets), the switch back ended the spurt with END" % len(open_part))
    check(not gap and 48 <= len(ptt_part) <= 54 and ptt_part[-1][1] == 1,
          "then silence until the key (%d), push-to-talk works again (%d packets with END)" % (len(gap), len(ptt_part)))
    modes = [(e["t"], e["client"]["mode"]) for e in players["Alice"]["ticks"] if "client" in e and 11.5 < e["t"] < 15]
    check(any(m == 1 for t, m in modes) and modes[-1][1] == 0 and players["Alice"]["selfs"] == 1
          and players["Alice"]["reason"] == "quit", "Settings.voice_mode changed live; same session throughout")

    print(" Microphone mute (Alice)")
    muted = tx("Alice", 15.0, 17.0)
    flags = [e["client"]["mic_muted"] for e in players["Alice"]["ticks"] if 15.2 < e["t"] < 16.8]
    check(not muted and flags and all(flags), "muted, the key held 15.5-16.5 s sent nothing (%d)" % len(muted))

    print(" Bob mutes Alice locally (18-20.5 s)")
    w0, w1 = 18.3, 20.4
    sent = len(tx("Alice", w0, w1))
    check(spk_delta("Bob", "Alice", w0, w1 + 0.1, "played") == 0 and spk_delta("Bob", "Alice", w0, w1 + 0.1, "muted_pk") >= 0.9 * sent,
          "Bob played nothing from Alice (%d played, %d packets dropped as muted of %d sent)"
          % (spk_delta("Bob", "Alice", w0, w1 + 0.1, "played"), spk_delta("Bob", "Alice", w0, w1 + 0.1, "muted_pk"), sent))
    check(not [s for s in players["Bob"]["speaking"] if s[0] == al and w0 < s[2] < w1]
          and not [s for s in players["Bob"]["ind"] if s[0] == al and s[1] and w0 < s[2] < w1],
          "Bob saw Alice neither speaking nor her microphone icon")
    check(spk_delta("Host", "Alice", w0, w1 + 0.6, "played") >= sent - 10, "the host still heard Alice (%d played)"
          % spk_delta("Host", "Alice", w0, w1 + 0.6, "played"))
    fw = fwd_to(w1 + 0.1, "Bob") - fwd_to(w0, "Bob")
    check(fw >= 0.98 * sent, "the server still forwarded Alice to Bob (%d packets): the mute is local only" % fw)
    w2, w3 = 20.6, 22.6
    unmuted = len(tx("Alice", w2, w3))
    decoded_spurt("Bob", "Alice", w2, w3 + 0.5, unmuted - 1)

    print(" Bob turns voice off (23-25.5 s) and on again")
    fw_off = fwd_to(25.3, "Bob") - fwd_to(23.3, "Bob")
    arrived = tick_at("Bob", 25.3)["svc"]["arrived"] - tick_at("Bob", 23.3)["svc"]["arrived"]
    check(fw_off == 0 and arrived == 0, "the server forwarded nothing to Bob (%d), nothing arrived (%d)" % (fw_off, arrived))
    bob_tx = tx("Bob", 23.0, 25.6)
    check(not bob_tx, "Bob held the key: sent nothing (%d)" % len(bob_tx))
    check(spk_delta("Host", "Alice", 23.3, 25.6, "played") >= 60, "the host heard Alice meanwhile (%d)"
          % spk_delta("Host", "Alice", 23.3, 25.6, "played"))
    fw_on = fwd_to(27.4, "Bob") - fwd_to(25.8, "Bob")
    on_sent = len(tx("Alice", 25.8, 27.4))
    check(fw_on >= 0.98 * on_sent and on_sent > 40, "voice on again: the server forwards to Bob (%d of %d)" % (fw_on, on_sent))
    decoded_spurt("Bob", "Alice", 25.8, 27.45, on_sent - 1)
    bob_back = [x for x in tx("Bob", 27.4, 28.7) if not x[1]]
    check(45 <= len(bob_back) <= 55, "Bob talks again (%d packets)" % len(bob_back))
    decoded_spurt("Host", "Bob", 27.3, 29.2, len(bob_back))
    check(players["Bob"]["selfs"] == 1 and players["Bob"]["reason"] == "quit", "no reconnect: one session for Bob")

    print(" Speaking indicator (Alice, on the host)")
    on_delays, off_delays = [], []
    for w0, w1 in windows("Alice"):
        if 15.0 <= w0 <= 17.0:
            continue  # mic muted
        first_rx = [x for x in players["Host"]["rx"] if x[0] == al and x[3] >= w0]
        ons = [x for x in players["Host"]["ind"] if x[0] == al and x[1] and x[2] >= w0 - 0.1]
        offs = [x for x in players["Host"]["ind"] if x[0] == al and not x[1] and x[2] >= w0]
        if first_rx and ons and offs:
            on_delays.append(ons[0][2] - first_rx[0][3])
            off_delays.append(offs[0][2] - w1)
    check(on_delays and max(on_delays) < 0.1 and min(off_delays) > 0.0 and max(off_delays) < 0.6,
          "on %s ms after her first packet arrived; off %s ms after she let go"
          % ([round(1000 * d) for d in on_delays], [round(1000 * d) for d in off_delays]))
    quiet_ticks = [e for e in players["Host"]["spk"] if e["s"] == al and e.get("exists") and 6.8 < e["t"] < 11.8]
    check(quiet_ticks and not any(e["indicator"] or e["speaking"] for e in quiet_ticks), "off while she is quiet")

    print(" The voice follows Alice's drawn body (on the host and on Bob)")
    speaker_placement("Host")
    speaker_placement("Bob")
    before = [e["spk_pos"] for e in players["Host"]["spk"] if e["s"] == al and e.get("exists") and 27 < e["t"] < 29]
    after = [e["spk_pos"] for e in players["Host"]["spk"] if e["s"] == al and e.get("exists") and 30 < e["t"] < 31.5]
    moved = math.dist(before[-1], after[-1]) if before and after else 0
    check(abs(moved - 4.0) < 0.3, "the host moved Alice 4 m: her voice moved %.2f m with her" % moved)

    print(" c) Attenuation (listener: the host)")
    gains = attenuation("Host", 15.0)
    attenuation("Bob", 15.0)
    peak_alice = max(e.get("bus_peak_db", -200) for e in players["Host"]["ticks"] if 4.5 < e["t"] < 6.1)
    peak_bob = max(e.get("bus_peak_db", -200) for e in players["Host"]["ticks"] if 28.0 < e["t"] < 28.7)
    want = 20 * math.log10(gains["Alice"]["gain"] / gains["Bob"]["gain"])
    check(peak_alice > peak_bob + 6, "the host's Voice bus peak: Alice (3 m) %.1f dB, Bob (15 m) %.1f dB: %.1f dB "
          "apart (the gains predict %.1f dB)" % (peak_alice, peak_bob, peak_alice - peak_bob, want))

    chat_and_movement()
    latency([("Alice", "Host"), ("Alice", "Bob"), ("Host", "Alice")])
    for n in ["Host", "Bob"]:
        playback_stats(n)
    errors()

# --- b) dedicated server ------------------------------------------------------------
if a.scenario == "dedicated":
    print(" Layout")
    for n1, n2, want in [("Alice", "Dan", 3), ("Alice", "Bob", 12), ("Alice", "Cem", 42), ("Bob", "Cem", 30), ("Eve", "Alice", 6)]:
        check(abs(dist(n1, n2) - want) < 0.5, "%s-%s %.1f m (want %d)" % (n1, n2, dist(n1, n2), want))
    check(any(re.match(r"^\[Server\] voice range 25\.0 m", l) or "voice range 25.0 m" in l for l in server["lines"]),
          "the server's --voice-range=25 is in effect")
    routing()
    print(" Spurts")
    p0, p1 = windows("Alice")[0]
    sent = [x for x in tx("Alice", p0, p1 + 0.2) if not x[1]]
    for ln in ["Bob", "Dan"]:
        decoded_spurt(ln, "Alice", p0 - 0.6, p1 + 1.0, len(sent))
    cem = tx("Cem", 10.0, 12.5)
    check(len(cem) > 90 and not any(x[0] == pid("Cem") for n in players for x in players[n]["rx"]),
          "Cem (out of range) talked (%d packets) and nobody received any" % len(cem))
    fw = server["stats"]["forwarded_to"] if server["stats"] else {}
    check(server["stats"] is not None and server["stats"]["received"] > 0, "server routed %d packets in, %d out"
          % (server["stats"]["received"], server["stats"]["forwarded"]) if server["stats"] else "server stats")
    print(" Three at once (Alice, Bob, Dan 13-16 s)")
    for ln, talkers in [("Alice", ["Bob", "Dan"]), ("Bob", ["Alice", "Dan"]), ("Dan", ["Alice", "Bob"])]:
        for sn in talkers:
            n_sent = len([x for x in tx(sn, 13.0, 16.2) if not x[1]])
            decoded_spurt(ln, sn, 12.6, 17.0, n_sent, tolerance=8)
    print(" Dan leaves while talking, Eve joins late")
    dan = players["Dan"]
    check(dan["cut"] and dan["reason"] == "quit", "Dan quit in the middle of a spurt")
    check(any(re.search(r"\] player %d left$" % dan["id"], l) for l in server["lines"]), "the server saw Dan leave")
    for ln in ["Alice", "Bob"]:
        late = [e for e in players[ln]["spk"] if e["s"] == dan["id"] and e["t"] > 20.0]
        stopped = [s for s in players[ln]["speaking"] if s[0] == dan["id"] and not s[1] and 18.0 < s[2] < 20.0]
        check(not late and stopped, "%s: Dan's speaker went with him, speaking ended" % ln)
    e0, e1 = windows("Eve")[0]
    eve = players["Eve"]
    mid = [x for x in rx("Eve", "Alice", 0, 21.6)]
    check(eve["start"] < 21.0 and mid and spk_delta("Eve", "Alice", eve["start"], 22.5, "played") >= len(mid) - 8
          and spk_delta("Eve", "Alice", eve["start"], 22.5, "dec_err") == 0,
          "Eve joined (t=%.1f) while Alice was talking: she got the rest of the spurt (%d packets) and played %d frames"
          % (eve["start"], len(mid), spk_delta("Eve", "Alice", eve["start"], 22.5, "played")))
    a0, a1 = [w for w in windows("Alice") if w[0] > 22][0]
    decoded_spurt("Eve", "Alice", a0 - 0.6, a1 + 1.0, len([x for x in tx("Alice", a0, a1 + 0.2) if not x[1]]))
    for ln in ["Alice", "Bob"]:
        decoded_spurt(ln, "Eve", e0 - 0.6, e1 + 1.0, len([x for x in tx("Eve", e0, e1 + 0.2) if not x[1]]))
    print(" The stop file while Alice and Bob talk")
    for n in ["Alice", "Bob", "Cem", "Eve"]:
        check("The host closed the game." in players[n]["reason"], "%s was told the server closed (mid-talk: %s)"
              % (n, "yes" if players[n]["cut"] else "no"))
    check(players["Alice"]["cut"] and players["Bob"]["cut"], "Alice and Bob were talking when it closed")
    check(not server["rx"] and (server["stats"] is None or server["stats"]["delivered"] == 0),
          "the dedicated server heard nothing itself")
    print(" c) Attenuation (listeners: Alice, Eve)")
    attenuation("Alice", 15.0)
    attenuation("Eve", 27.0)
    speaker_placement("Alice")
    speaker_placement("Eve")
    chat_and_movement()
    latency([("Alice", "Bob"), ("Alice", "Dan"), ("Eve", "Alice")])
    print(" Traffic (ENet totals, bytes/s)")
    for n in ["Bob", "Dan"]:
        info("%s down: idle %.0f, 1 talker %.0f, 3 talkers %.0f" % (n, net_window(n, 1.0, 3.5, "down_Bps"),
             net_window(n, 4.5, 5.8, "down_Bps"), net_window(n, 13.5, 15.8, "down_Bps")))
    info("Alice up: idle %.0f, talking %.0f" % (net_window("Alice", 1.0, 3.5, "up_Bps"), net_window("Alice", 4.5, 5.8, "up_Bps")))
    for n in ["Alice", "Eve"]:
        playback_stats(n)
    errors()

# --- d) soak / measurements ---------------------------------------------------------
if a.scenario == "soak":
    print(" Voice arriving (per second, from the probes' tick lines)")
    for n, idle, one, three in [("Dan", 0, 50, 150), ("Bob", 0, 50, 100), ("Alice", 0, 0, 100)]:
        got = (net_window(n, 4, 14, "voice_rx_pps"), net_window(n, 17, 27, "voice_rx_pps"), net_window(n, 30, 40, "voice_rx_pps"))
        check(got[0] < 0.5 and abs(got[1] - one) <= 3 and abs(got[2] - three) <= 6,
              "%s received %.1f / %.1f / %.1f packets/s (idle / 1 talker / 3 talkers; want %d / %d / %d)"
              % ((n,) + got + (idle, one, three)))
    ps = {}
    names = {}
    for line in open(os.path.join(a.dir, "pids.txt")):
        pid_, n = line.split()
        names[pid_] = n
    for line in open(os.path.join(a.dir, "ps.txt")):
        t, pid_, cpu, rss = line.split()
        ps.setdefault(names.get(pid_, pid_), []).append((float(t), float(cpu), int(rss)))
    def cpu(n, t0, t1):
        s = [x for x in ps.get(n, []) if t0 - 0.6 <= x[0] <= t1 + 0.6]
        return 100.0 * (s[-1][1] - s[0][1]) / (s[-1][0] - s[0][0]) if len(s) >= 2 else float("nan")
    def rss(n, t):
        s = [x for x in ps.get(n, []) if x[0] <= t]
        return s[-1][2] / 1024.0 if s else float("nan")
    s0, s1 = a.soak_start, a.soak_end
    print(" CPU (ps cputime over the window, % of one core)")
    for n in ["Alice", "Bob", "Dan", a.server]:
        info("%s: idle %.1f %%, 1 talker (Alice talks) %.1f %%, 3 talkers %.1f %%, spurt churn %.1f %%"
             % (n, cpu(n, 4, 14), cpu(n, 17, 27), cpu(n, 30, 40), cpu(n, s0 + 5, s1 - 5)))
    print(" Traffic (ENet totals incl. movement, bytes/s)")
    for n in ["Alice", "Dan"]:
        info("%s: up idle %.0f / 1 talker %.0f / 3 talkers %.0f; down idle %.0f / 1 talker %.0f / 3 talkers %.0f; "
             "voice payload down 1 talker %.0f / 3 talkers %.0f"
             % (n, net_window(n, 4, 14, "up_Bps"), net_window(n, 17, 27, "up_Bps"), net_window(n, 30, 40, "up_Bps"),
                net_window(n, 4, 14, "down_Bps"), net_window(n, 17, 27, "down_Bps"), net_window(n, 30, 40, "down_Bps"),
                net_window(n, 17, 27, "voice_rx_Bps"), net_window(n, 30, 40, "voice_rx_Bps")))
    print(" Memory over %.0f s of talk spurts" % (s1 - s0))
    for n in ["Alice", "Bob", "Cem", "Dan"]:
        mem = {m["label"]: m for m in players[n]["mem"]}
        if "start" not in mem or "end" not in mem:
            check(False, "%s logged mem start/end" % n)
            continue
        m0, m1 = mem["start"], mem["end"]
        spurts = m1["spurts"] - m0["spurts"]
        info("%s: objects %d -> %d, nodes %d -> %d, resources %d -> %d, orphans %d -> %d, static %.1f -> %.1f MB, "
             "RSS %.1f -> %.1f MB, %d spurts heard" % (n, m0["objects"], m1["objects"], m0["nodes"], m1["nodes"],
             m0["resources"], m1["resources"], m0["orphans"], m1["orphans"], m0["static_mem"] / 1048576.0,
             m1["static_mem"] / 1048576.0, rss(n, m0["t"]), rss(n, m1["t"]), spurts))
        check(m1["nodes"] - m0["nodes"] <= 2 and m1["objects"] - m0["objects"] <= 50 and m1["orphans"] <= m0["orphans"]
              and m1["speakers"] == m0["speakers"] == 3 and m1["voice_nodes"] == 3 and m1["pending"] == 0 and m1["playing"] == 0,
              "%s: no growth in nodes/objects over %d spurts; 3 speakers, nothing pending or playing at the end" % (n, spurts))
        check(m1["static_mem"] - m0["static_mem"] < 2 * 1048576, "%s: static memory grew %.2f MB"
              % (n, (m1["static_mem"] - m0["static_mem"]) / 1048576.0))
        samples = [x for x in ps.get(n, []) if s0 + 20 <= x[0] <= s1]
        if len(samples) > 10:
            xs = [x[0] for x in samples]
            ys = [x[2] / 1024.0 for x in samples]
            mx, my = statistics.mean(xs), statistics.mean(ys)
            slope = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / sum((x - mx) ** 2 for x in xs)
            info("%s: RSS slope during the churn %.3f MB/min (%.1f-%.1f MB)" % (n, 60 * slope, min(ys), max(ys)))
            check(60 * slope < 1.0, "%s: RSS not climbing (< 1 MB/min)" % n)
    for n in ["Alice", "Dan"]:
        playback_stats(n)
    errors()

sys.exit(1 if failures else 0)
PYTHON

e2e_check() { # dir, args...
	local dir=$1
	shift
	python3 -I "$LOGS/e2e_check.py" --dir "$dir" "$@"
	check $? "all checks above"
}

echo "Logs: $LOGS"

# --- a) Listen server -----------------------------------------------------------------
if [ -z "$ONLY" ] || [ "$ONLY" = a ]; then
	DIR="$LOGS/listen"
	mkdir -p "$DIR"
	PIDS=()
	T0=$(python3 -c 'import time; print(int(time.time()) + 7)')
	watchdog 70
	start_sampler
	start Host --host --port=7871 --quit-after-seconds=60 \
		--e2e-place="Host:-20:1|Alice:-17:1|Bob:-5:1|Cem:23:1" \
		--e2e-steps="3:chat|7:mode:open|8:level:0.3|9:chat|10:level:0|11:mode:ptt|11:level:0.3|19:chat|24:chat|29:move:Alice:-17:-3|31.5:report|33.5:quit"
	sleep_until -4
	common=(--join=127.0.0.1 --port=7871 --quit-after-seconds=60 --e2e-level=0.3)
	start Alice "${common[@]}" --e2e-steps="3:chat|4:ptt:1|6:ptt:0|9:chat|12:mode:open|13:mode:ptt|13.5:ptt:1|14.5:ptt:0|15:micmute:1|15.5:ptt:1|16.5:ptt:0|17:micmute:0|18.5:ptt:1|19:chat|20:ptt:0|21:ptt:1|22:ptt:0|23.5:ptt:1|24:chat|25:ptt:0|26:ptt:1|27:ptt:0|29.5:ptt:1|30.5:ptt:0|32:quit"
	sleep 0.5
	start Bob "${common[@]}" --e2e-steps="3:chat|9:chat|18:peermute:Alice:1|19:chat|20.5:peermute:Alice:0|23:voice:0|23.5:ptt:1|24:chat|25:ptt:0|25.5:voice:1|27.5:ptt:1|28.5:ptt:0|32:quit"
	sleep 0.5
	start Cem "${common[@]}" --e2e-steps="3:chat|4.5:ptt:1|5.5:ptt:0|9:chat|16:ptt:1|17:ptt:0|19:chat|24:chat|32:quit"
	for pid in "${PIDS[@]}"; do wait "$pid"; done
	stop_sampler
	stop_watchdog
	echo "a) Listen server: Host, Alice (3 m), Bob (12 m), Cem (40 m)"
	e2e_check "$DIR" --scenario listen --server Host --hear 20
fi

# --- b) Dedicated server --------------------------------------------------------------
if [ -z "$ONLY" ] || [ "$ONLY" = b ]; then
	DIR="$LOGS/dedicated"
	mkdir -p "$DIR"
	PIDS=()
	T0=$(python3 -c 'import time; print(int(time.time()) + 7)')
	watchdog 70
	start_sampler
	start Server --server --port=7872 --voice-range=25 --max-players=6 --stop-file="$DIR/stop" \
		--e2e-place="Alice:-17:1|Dan:-14:1|Bob:-5:1|Cem:25:1|Eve:-11:1" --e2e-steps="29.5:report"
	SERVER_PID=$LAST_PID
	sleep_until -4
	common=(--join=127.0.0.1 --port=7872 --quit-after-seconds=60 --e2e-level=0.3)
	start Alice "${common[@]}" --e2e-steps="4:ptt:1|5:chat|6:ptt:0|13:ptt:1|14:chat|16:ptt:0|18.8:ptt:1|21.5:ptt:0|23:ptt:1|24:chat|25:ptt:0|29:ptt:1|33:quit"
	sleep 0.4
	start Bob "${common[@]}" --e2e-steps="5:chat|7:ptt:1|9:ptt:0|13:ptt:1|14:chat|16:ptt:0|24:chat|29:mode:open|33:quit"
	sleep 0.4
	start Cem "${common[@]}" --e2e-steps="5:chat|10:ptt:1|12:ptt:0|14:chat|24:chat|33:quit"
	sleep 0.4
	start Dan "${common[@]}" --e2e-steps="5:chat|13:ptt:1|14:chat|16:ptt:0|17:ptt:1|18.5:quit"
	sleep_until 19
	start Eve "${common[@]}" --e2e-steps="24:chat|26:ptt:1|28:ptt:0|33:quit"
	sleep_until 30
	SERVER_END=$(since_t0)
	touch "$DIR/stop"
	for pid in "${PIDS[@]}"; do [ "$pid" != "$SERVER_PID" ] && wait "$pid"; done
	wait "$SERVER_PID"
	SERVER_EXIT=$?
	stop_sampler
	stop_watchdog
	echo "b) Dedicated server --voice-range=25: Alice, Dan (3 m), Bob (12 m), Cem (42 m), Eve (late)"
	[ "$SERVER_EXIT" -eq 0 ]; check $? "the server exited with 0 after the stop file (mid-talk)"
	! grep -qiE 'gdextension|twovoip' "$DIR/Server.log"; check $? "the server loaded no TwoVoIP"
	e2e_check "$DIR" --scenario dedicated --server Server --hear 25 --server-end "$SERVER_END"
fi

# --- d) Soak and measurements -----------------------------------------------------------
if [ "$SOAK" -gt 0 ] && { [ -z "$ONLY" ] || [ "$ONLY" = d ]; }; then
	DIR="$LOGS/soak"
	mkdir -p "$DIR"
	PIDS=()
	T0=$(python3 -c 'import time; print(int(time.time()) + 7)')
	S0=45
	S1=$((45 + SOAK))
	END=$((S1 + 3))
	watchdog $((S1 + 40))
	start_sampler
	start Server --server --port=7873 --max-players=6 --stop-file="$DIR/stop" \
		--e2e-place="Alice:-10:1|Bob:-6:1|Cem:-8:-2|Dan:-8:3" --e2e-steps="$END:report" --e2e-tick=2
	SERVER_PID=$LAST_PID
	sleep_until -4
	common=(--join=127.0.0.1 --port=7873 --quit-after-seconds=$((S1 + 30)) --e2e-mode=open --e2e-quiet --e2e-tick=1)
	mem="44:mem:start|$END:mem:end|$((END + 0)):report|$((END + 5)):quit"
	start Alice "${common[@]}" --e2e-steps="15:level:0.3|42:level:0|$mem" --e2e-churn="$S0:$S1:1.6:0.8:0:0.3"
	sleep 0.4
	start Bob "${common[@]}" --e2e-steps="28:level:0.3|42:level:0|$mem" --e2e-churn="$S0:$S1:1.2:1.0:0.5:0.3"
	sleep 0.4
	start Cem "${common[@]}" --e2e-steps="28:level:0.3|42:level:0|$mem" --e2e-churn="$S0:$S1:2.0:0.6:1.1:0.3"
	sleep 0.4
	start Dan "${common[@]}" --e2e-steps="$mem"
	sleep_until $((END + 2))
	touch "$DIR/stop"
	for pid in "${PIDS[@]}"; do [ "$pid" != "$SERVER_PID" ] && wait "$pid"; done
	wait "$SERVER_PID"
	SERVER_EXIT=$?
	stop_sampler
	stop_watchdog
	echo "d) Soak: dedicated server, Alice/Bob/Cem open mic, Dan listens; $SOAK s of talk spurts"
	[ "$SERVER_EXIT" -eq 0 ]; check $? "the server exited with 0"
	e2e_check "$DIR" --scenario soak --server Server --hear 20 --soak-start "$S0" --soak-end "$S1"
fi

if [ "$FAILURES" -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES failure(s)); logs in $LOGS"; fi
[ "$FAILURES" -eq 0 ]
