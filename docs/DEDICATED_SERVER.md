# Dedicated server

A headless build of the game that hosts a session without playing in it, so
friends can meet on an always-on server (the Oracle Cloud VPS) instead of one
of them hosting. The listen server (a player hosts from the menu) still works
and uses the same gameplay code.

Status: complete (Phases 1-9; summary and test results in SERVER_REPORT.md).
The server runs on the VPS in Docker, deployed through Coolify, at
`92.5.57.199`, UDP port 7777 (see "Deployment"). Movement is server-authoritative with client prediction
(NETWORKING.md).

## Running it

```bash
# From the project, on this Mac (same tree as the clients, see "Same build")
/Applications/Godot.app/Contents/MacOS/Godot --headless --path . -- --server

# The Linux ARM64 release build for the VPS
tools/export_server.sh                       # build/server/olddays-server.arm64
./olddays-server.arm64 --headless            # a server build needs no --server

# The container image (from that export), and the same pushed for the VPS
tools/build_server_image.sh                  # olddays-server:<version>
tools/build_server_image.sh --push           # ghcr.io/berklogun/olddays-server
docker run -p 7777:7777/udp -v olddays-data:/data olddays-server:0.8.0
```

Clients join it like any host: Join, the server's address, port 7777.

## Configuration

Command line (after `--`) or environment variable; the command line wins.

| Option | Environment | Default | Meaning |
|---|---|---|---|
| `--port` | `OLDDAYS_PORT` | 7777 | UDP port |
| `--max-players` | `OLDDAYS_MAX_PLAYERS` | 4 | 1-32; above 4 needs clients built from 0.3.0-a963da1 or later (see Phase 8) |
| `--bind` | `OLDDAYS_BIND` | `*` | address to listen on, `*` = all |
| `--metrics-interval` | `OLDDAYS_METRICS_INTERVAL` | 60 | seconds between summary lines, 0 = off |
| `--idle-fps` | `OLDDAYS_IDLE_FPS` | 10 | frame and physics rate while nobody is connected |
| `--stop-file` | `OLDDAYS_STOP_FILE` | none | path; when it appears the server shuts down cleanly |
| `--voice-range` | `OLDDAYS_VOICE_RANGE` | 20 | voice hearing distance in metres (3-100); the server forwards voice only this far + 2 m, and tells clients (docs/VOICE.md) |
| `--data-dir` | `OLDDAYS_DATA_DIR` | `user://` (`/data` in the image) | folder of the save (`save.json`, docs/PERSISTENCE.md); created if missing; not a `res://` path |
| `--autosave-interval` | `OLDDAYS_AUTOSAVE_INTERVAL` | 60 | seconds between saves of everyone still playing, 0 = off (players are also saved when they leave and when the server stops) |

`--no-persistence` (command line only) turns saving off: no save is read or
written and everyone plays unsaved. A server started from a test or probe
scene saves nothing unless `--data-dir` or `OLDDAYS_DATA_DIR` names a folder,
and reads no identity file unless `--identity-file` names one (the defaults
are the player's own files; PERSISTENCE.md, "Off").

A bad value stops the server at once with exit code 2 and a message; failing
to open the port exits with code 1.

## What it does differently

- **No menus, HUD or drawing.** Main sees `--server` (or the
  `dedicated_server` feature tag of a server export), hosts through a
  `DedicatedServer` node (`game/server/dedicated_server.gd`) and loads the
  world at the same node path as the clients (`Main/RetroScreen/GameViewport/World`):
  RPCs and synchronizers address nodes by path, so this path must not change.
- **No player of its own.** `Network.host_dedicated()`: the roster starts
  empty, all four slots are for players, and `Network.is_dedicated_server()`
  is true. Everything else asks `Network.is_host()` / `multiplayer.is_server()`
  as before.
- **Players without looks.** On the server a player keeps its collision
  shape, items and position (reach checks and drops need them); its body,
  skeleton animation, name plate and held-item models are removed
  (`Player._strip_presentation`).
- **No audio.** Voice chat is routed (`World/Voice`) as opaque bytes: no
  microphone, no playback, no codec. The server build leaves the TwoVoIP
  extension out (`exclude_filter` of the preset), and the headless build
  uses Godot's dummy audio driver.
- **Frame pacing.** Nothing is drawn, so frames only run the network and
  gameplay: with players, capped at the physics rate (60); with nobody
  connected, frames and physics drop to `idle-fps` (10). Connections are
  still accepted within a frame or two.
- **Logging.** Events (start, joins, leaves, refusals, stop) and one metrics
  line per interval, to stdout. Stdout is flushed per line
  (`application/run/flush_stdout_on_print`), so `docker logs` shows it live;
  server builds write no log file of their own
  (`debug/file_logging/enable_file_logging.dedicated_server=false`).
- **Saving.** Players who identify themselves get back where they were and
  what they carried, and what lies on the ground survives a restart
  (`World/Persistence`, docs/PERSISTENCE.md). The save is written when a
  player leaves, every `autosave-interval` and on a graceful stop; a server
  killed without its stop file loses what changed since. A `save.json` that
  is missing or unreadable after a crash is replaced by `save.json.bak` (the
  log says so); an unreadable one is moved aside, and only with no good backup
  is a new save started. A save written by a newer version is left alone
  (that session saves nothing). None of these stops the server. Two servers
  must not share a `data-dir`: they would overwrite each other's players.
- **Graceful stop.** Godot can't catch SIGTERM: on Linux and macOS it dies at
  once (players see a timeout ~8 s later), and as PID 1 in a container it
  ignores it until Docker kills it. The container's entrypoint
  (`docker/server/entrypoint.sh`) turns SIGTERM into the stop file; the
  server checks for it once a second,
  tells every player "The host closed the game.", and exits with code 0.
  A stop file left over from before a restart is removed at start.

The metrics line (one per `--metrics-interval`, 4 players walking and smoking, the Linux ARM64 build in Docker):

```
[Server] players=4 fps=60 worst_ms=3.77/4.37 cpu=11.8 rss_mb=55.7 nodes=1280 objects=3075 resources=258 orphans=0 up_Bps=7335 down_Bps=4932 up_pps=94.6 down_pps=133.2 snapshot_payload_Bps=6160 input_payload_Bps=3240 snapshots_ps=80.0 batches_ps=120.0
```

| Field | Meaning |
|---|---|
| `fps` | frames in the last second (60 with players, 10 idle) |
| `worst_ms` | the slowest frame of each second (process + physics), averaged over the interval / the slowest of all. A frame at 60 fps has 16.7 ms. Godot's `TIME_PROCESS` monitors hold the worst frame of the previous second, not the last frame's time, so this is not an average load |
| `cpu` | the process's CPU time (all threads) over the interval, in % of one core, from `/proc/self/stat`; `n/a` where there is no `/proc` (macOS). This is the average load |
| `rss_mb` | resident memory from `/proc` on Linux (Godot's own allocation counter elsewhere, which release builds don't keep) |
| `nodes`, `objects`, `resources`, `orphans` | Godot's object counts; they come back to their idle values when everyone has left, and grow without end if something leaks |
| `up_Bps`, `down_Bps`, `up_pps`, `down_pps` | ENet's count (payload and ENet headers, not UDP/IP headers) |
| `*_payload_Bps`, `snapshots_ps`, `batches_ps` | the movement messages alone (see NETWORKING.md) |
| `voice_in_pps`, `voice_in_Bps`, `voice_out_pps`, `voice_out_Bps`, `voice_refused` | voice packets and payload from speakers / to listeners, and packets refused since the last line (rate limit, unknown sender, malformed); see docs/VOICE.md |

## Same protocol everywhere

Clients and server must have the same network protocol
(`const PROTOCOL_VERSION` in `game/network/network.gd`; see
[NETWORKING.md](NETWORKING.md), "Versions"). Their game versions may differ:
the server logs each client's and never compares it. The first log line says
what the server is:

```
[Network server 1] dedicated server on *:7777, up to 4 players, version 0.8.0, protocol 3
[Network server 1] player 1218257481 joined as "Ali" (1/4), game version 0.8.0
[Network server 1] rejecting peer 1992988357 (game version 0.6.1): This server needs a newer game (network protocol 3, yours 2). Please update with the launcher.
```

**The launcher never updates the server.** Players get the game from the
launcher (docs/UPDATE_SYSTEM.md); the server is still built and deployed by
hand (`tools/export_server.sh`, `tools/build_server_image.sh`, "Deployment"
below). So:

- A client release with the **same protocol** needs nothing here; the server
  can stay on its older game version (it only misses server-side fixes).
- A client release that **bumps the protocol** must go out together with the
  server: build and push the image first, then publish the client release and
  redeploy the server within the same few minutes. In between, players who
  already updated are told "This server is out of date ... The host needs to
  update", and players who haven't are told to update once the server is
  redeployed. Nobody can play across the bump.
- 0.5.0 → 0.6.0 is such a release (protocol 1 → 2). A 0.5.0 server answers a
  0.6.0 client with its old message, "Version mismatch: host has 0.5.0, you
  have 0.6.0+proto.2."
- 0.7.0 → 0.8.0 is one too (protocol 2 → 3: the `World/Persistence` node and
  its RPCs). The server image and the client release went out together on
  2026-12-11, with the `/data` storage below in place first.

Both ends also need the same scene tree: replication finds nodes
by path. The test probes (`tests/social_probe.tscn`, `tests/sync_probe.tscn`)
therefore put the game's Main at `/root/Main`, as `main.tscn` does, so probe
clients can talk to the exported server.

## Measurements

All on the developer's M-series Mac unless noted; 4 players walking in circles
and smoking (a drag every 3 s). CPU is of one core. The VPS itself, measured
in Phase 6, needs less: see "Deployment".

| | Listen host (before) | Dedicated server |
|---|---|---|
| Idle, nobody connected | 9-11 %, 145 fps | **0.4 %**, 10 fps |
| 4 players | 17 % (host + 3 remote) | **9 %** (4 remote) |
| Idle again after everyone left | 6.4 % | 0.5 % |
| Nodes per player on the server | ~41 | ~6 |
| Linux ARM64 release build in Docker, idle | 10.2 %, 92 MiB | **0.5 %, 73 MiB** |
| Traffic at the server, 4 players | 13.7 KB/s up, 12.3 KB/s down, ~180 packets/s each way | 18.6 KB/s up, 21.9 KB/s down, 240 / 307 packets/s |
| Server build size | — | 64 MB (the engine; game data is ~0.5 MB) |

(The last row is Phase 2; Phase 3's numbers are below.) Traffic grew because all four players are now remote, and a player's movement
synchronizer sends each update once per other peer through the server's relay
(so traffic grows with the square of the player count). Phase 3/4 replaces this
with the server sending one combined snapshot per player per tick.

## Movement networking (Phase 3), measured

Same setup as above: dedicated server on this Mac, 4 clients on the same
machine walking in circles and smoking. Traffic is the server's ENet byte
counters (UDP payload, no IP/UDP headers), the middle of three 10 s windows.
CPU is the server process, of one core, over 30 s.

| Configuration | Server sends | Server receives | Packets/s out / in | Server CPU |
|---|---|---|---|---|
| Phase 2 (client-owned movement, synchronizers) | 18.0 KB/s | 21.9 KB/s | 238 / 307 | 9 % |
| **Phase 3 default: 60 Hz physics, 20 Hz snapshots** | **11.6 KB/s** | **7.2 KB/s** | **100 / 135** | **9.8 %** |
| 60 Hz physics, 30 Hz snapshots | 16.7 KB/s | 7.3 KB/s | 139 / 136 | 9.8 % |
| 60 Hz physics, 10 Hz snapshots | 6.5 KB/s | 7.3 KB/s | 61 / 135 | 9.6 % |
| 30 Hz physics (snapshots every 2 ticks = 15 Hz) | 9.0 KB/s | 6.1 KB/s | 79 / 137 | 5.7 % |

- Simulating 4 players' movement on the server costs about 45 µs per player
  per tick (of which `move_and_slide` ~31 µs) and building/sending snapshots
  about 150 µs per tick on average: a few percent of one core. Total CPU
  did not change measurably from Phase 2. The VPS's cores are slower; not
  measured there yet (Phase 5).
- Movement quality (`tests/run_sync_test.sh`, remote players' fastest frame
  and freezes, own prediction corrections) passed at every rate tried when
  the drawing delay is two snapshot intervals: 20 Hz / 100 ms (default),
  30 Hz / 67 ms, 10 Hz / 200 ms; and at 30 Hz physics. 10 Hz with the
  default 100 ms delay fails (freezes): the delay must cover two intervals.
- Choice: keep 60 Hz physics and 20 Hz snapshots. 30 Hz physics would save
  about 40 % of the server's CPU and passed the tests; worth switching if the
  VPS measurements in Phase 5 show CPU matters.

Over bad connections (`tests/run_impairment_test.sh`, through
`tests/udp_impair.py`; one-way latency / random extra delay / loss per
direction), all checks pass, with no prediction corrections:

| Profile | Result |
|---|---|
| 50 ms / 0-15 ms / 2 % | smooth, no catch-up frames, delay stays ~100 ms |
| 100 ms / 0-30 ms / 5 % | passes; at most 2 catch-up frames per pair |
| 20 ms, delivered in 200 ms bursts | smooth; drawing delay grows to ~200 ms |
| 150 ms / 0-50 ms / 10 % (not in the suite) | passed 2 of 2 runs; ≤2 catch-up frames per pair, delay ~120-230 ms |

Found and fixed on the way: ENet's packet throttle dropped up to 23 % of
snapshots on loopback under load (now off), the snapshot timer sometimes
sent two in a row (now whole ticks), and a fixed 3-tick server jitter
buffer froze players on bursty connections (now adaptive).

## Replication (Phase 4), measured

Same setup; the server's ENet counters, middle 10 s window. "Walking": the
clients walk in circles and smoke; "standing": they stand and smoke.

| 4 players | Phase 3 sent / received | Phase 4 sent / received |
|---|---|---|
| Walking | 11.6 / 7.0 KB/s | **7.6 / 4.9 KB/s** (-34 % / -29 %) |
| Standing | 11.6 / 7.1 KB/s | **4.4 / 3.8 KB/s** (-62 % / -47 %) |

Where it came from (payload per message):
- Snapshot: 114 → 77 bytes walking, 35 standing (16-bit positions to 1 cm,
  16-bit yaw, 8-bit head pitch, 32-bit time; players who haven't moved for
  4 snapshots left out except once a second).
- Input batch: 47 → 17-27 bytes (values that repeat the previous input left
  out).
- Item state: 332 → 16 bytes per change (catalog index and the state's
  values, instead of Godot's Dictionary encoding with its key strings),
  sent to every other player on each light, drag, sip.
- Headers (ENet + Godot's RPC) are ~13 bytes per packet; packets per second
  did not change (100 out, 135 in): 20 snapshots/s and 30 input batches/s
  per player. Fewer would add delay.

ENet compression, both ends (`--compression=`, benchmarking only), walking:

| Mode | Sent | Received | Server CPU |
|---|---|---|---|
| none | 7.6 KB/s | 4.9 KB/s | 6.7-7.3 % |
| range coder | 6.9 KB/s (-9 %) | 4.7 KB/s (-5 %) | 7.1-7.2 % |
| FastLZ / zlib / Zstandard | 7.6 KB/s (0-1 %) | 4.8-4.9 KB/s | 7.2-7.8 % |

Kept off. The packets are small and already compact, so the dictionary
coders find nothing; the range coder saves 0.7 KB/s, and costs the "please
update" message: compression must match on both ends before the protocol
check can even be read, so an older client would just time out.

CPU figures on this Mac vary by +-1.5 points between identical runs (the
Mac runs other apps); differences smaller than that are not real.

## Resources and long runs (Phase 5), measured

The Linux ARM64 release build in a Docker container on the developer's Mac
(Docker Desktop's Linux VM), clients on the Mac itself. Not the VPS: its
cores are slower and it is shared with other apps.

| | Idle, nobody connected | 4 players walking and smoking |
|---|---|---|
| CPU (`/proc`, % of one core) | 0.4-0.6 % | 9.4-12.5 % once settled, 13.7 % average (18.4 % worst 30 s) during the soak below with the Mac busy |
| Memory (RSS) | 51-61 MB | 55-58.5 MB |
| `docker stats` memory | 49-71 MiB | 63-71 MiB |
| Frame rate | 10 | 60 (55-59 while the Mac is busy) |
| Slowest frame per second (`worst_ms`) | ~0.6 ms | 4-5 ms once settled, up to 320 ms while the bots start on the same Mac |

60-minute soak (`tests/soak_server.sh 60 docker`): 150 joins and 150 leaves,
38 of them bots killed with `kill -9` (the server notices by timeout), up to
4 players at a time. **Passed:** everyone gone at the end, nodes back to 1255,
no orphan nodes, objects 3018 → 3030 (they rise and fall with the player
count, no trend over the hour), memory 61.4 → 56.6 MB (flat at 55-57 MB
throughout, peak 58.5 MB), no errors in the log. The worst single frame,
722 ms, came in the first minute while the bots started on the same Mac and
the Docker VM was short of CPU; the server's own CPU then was 18 %.

Where the memory and CPU go:
- The memory is the engine's. The game's imported assets total 1.1 MB, and
  the server has about 1,250 nodes, 1,100 of them collision shapes (the
  street's static colliders); only the players' bodies run physics.
  Exporting with Godot's "strip visuals" option (meshes and textures
  replaced by placeholders on the server) was measured and not kept: idle
  RSS 52.5 MB against 51.1 MB without it, binary 0.3 MB smaller.
- CPU per player is the movement step (~45 µs) and the snapshot round
  (~150 µs per tick for 4 players), measured in Phase 3. Physics at 30 Hz
  instead of 60 saved about 40 % of the server's CPU in Phase 3; not applied
  until it is measured on the VPS, since it changes how movement feels.

Container limits for Phase 6, from these numbers: memory, about 4x the
measured peak (256 MB) so a leak is stopped before it hurts the other apps
on the VPS; CPU, none at first (a CPU limit throttles frames into hitches),
to be revisited with VPS measurements.

## Deployment (Phase 6)

The server runs on the VPS as a Coolify application, from a prebuilt image;
nothing is built on the VPS.

- **Image:** `docker/server/Dockerfile`, Debian 12 slim with the Linux ARM64
  export, 165 MB (the server binary is 67 MB of it). Runs as user `olddays`
  (uid 10001). Settings through `OLDDAYS_*` environment variables, as above;
  the image sets port 7777, metrics every 60 s, the stop file and
  `OLDDAYS_DATA_DIR=/data`. From 0.8.0 the image has a `/data` folder owned
  by `olddays` and declares it a `VOLUME`: the save lives there.
- **Registry:** GitHub Container Registry, private:
  `ghcr.io/berklogun/olddays-server`, tags `<version>-<commit>` (one per
  build, what Coolify deploys), `<version>` and `latest`. Pushing from this
  Mac needs `docker login ghcr.io` with a token that can write packages (the
  `gh` login has it: `gh auth token | docker login ghcr.io -u BerkLogun
  --password-stdin`). The VPS pulls with a read-only token, stored for root
  (Coolify connects as root) by `sudo docker login ghcr.io`.
- **Coolify** (admin.berkod.dev): project `olddays`, environment
  `production`, application `olddays-server`, type Docker Image, on the
  `localhost` server.
  - Port mapping `7777:7777/udp`, exposed port 7777. No domain: the game
    doesn't go through Traefik, and with no domain Coolify adds no proxy
    labels.
  - Healthcheck off (Coolify's checks are HTTP; the server is UDP only).
  - Memory limit 256 MB, memory + swap 256 MB; no CPU limit.
  - Restart policy `unless-stopped` (Coolify's default).
  - Environment variables `OLDDAYS_MAX_PLAYERS=4`, `OLDDAYS_METRICS_INTERVAL=60`
    (the image's defaults, set explicitly). Image `0.11.0-3819acf`
    (protocol 3, follow-on sips and drags) since 2026-12-11 (game 0.11.0);
    `0.8.0-a8d0bb5` (protocol 3, saving) from 2026-12-11 13:48 UTC; `0.6.1-4f6e754`
    (protocol 2, the bakkal refill of game 0.7.0, built before the version
    bump) from 2026-12-10 19:00; `0.6.0-f0e9112` (launcher release) earlier
    that day, `0.5.0-716344a` (voice chat) before it; `0.4.0-ab59d2f` (text
    chat) from 2026-12-09, `0.3.0-a963da1` before. Game 0.6.1 changed no
    netcode, so the server stayed on 0.6.0 for it. The refill needs the new
    server (old servers don't have the shop's nodes), though not a protocol
    bump: deploy the server with or before the client.
  - **Persistent storage for `/data`:** a Docker volume, added in Coolify
    (the application → Persistent Storage → Volume mount) with name
    `olddays-server-data` and destination path `/data`; on the VPS it is
    `5zlrk2x6nggop2zgn3jhx2kk-olddays-server-data`. Without it Docker gives
    each new container an empty anonymous volume, so every redeploy (which
    replaces the container) would start with an empty save. A Docker volume
    takes the image folder's owner (uid 10001) when it is first mounted; a
    bind mount to a host directory does not, and needs `chown 10001:10001`.
    Checked on 2026-12-11: the log says `[Persistence] saving to
    /data/save.json`, and a player who walked off, left and joined again
    stood where they had left. Not checked yet: the save surviving the next
    redeploy.
  - With a host port mapped, Coolify can't do rolling updates: a redeploy
    stops the old container (players are told the server closed) and
    starts the new one. The server was unreachable for about 8 s.
- **Updating:** commit, then `tools/build_server_image.sh --push`, set the
  printed `<version>-<commit>` tag in Coolify (Configuration → Build & deploy
  → Tag) and press Redeploy. Clients must have the same network protocol
  ("Same protocol everywhere" above): when a release bumps it, redeploy at
  the moment the client release is published. A client-only release (like
  0.6.1) needs no redeploy.
- **Logs:** Coolify → olddays-server → Runtime Logs, or on the VPS
  `sudo docker logs <container>`; Docker rotates them (10 MB x 3).

Measured on the VPS (Ampere, 2 cores shared with Coolify and another app),
4 players on this Mac connected over the internet, walking and smoking:

| | Idle | 4 players |
|---|---|---|
| CPU (`/proc`, % of one core) | 0.2-1.5 % | 2.7-4.0 % (`docker stats` 3.8-4.3 %) |
| Memory (`docker stats`) | 39.5 MiB | 39.8-40.2 MiB of the 256 MiB limit |
| Slowest frame per second | 1.6 ms | 2.3-2.7 ms (worst 6.8 ms) |
| Frame rate | 10 | 60 |
| Traffic sent / received | 0 | 7.3 / 4.9 KB/s, 94 / 133 packets/s |
| VPS load average | 0.3 | 1.3 (both cores, everything on the VPS) |

The VPS uses about a third of the CPU the same build took in Docker on the
Mac (11-13 %): Docker Desktop's VM, shared with the bots, was the slow part.
At this cost physics stays at 60 Hz; 30 Hz is not needed. `rss_mb` in the
metrics line reads 84 MB in this image while `docker stats` shows 40 MiB:
RSS counts the binary's file pages (46 MB), which the kernel shares and can
drop; the server's own memory is the 40 MB anonymous part.

Checked over the internet: four players join, see each other walk and smoke
(each counted the same 36 drags), and leave at the same moment without an
error; `docker stop` / redeploy close the session cleanly. Latency, loss,
outages and crashes: Phase 7, below.

## Internet and resilience (Phase 7), measured

All against the deployed server on the VPS, players on the developer's Mac
(home internet). The server sits about 85-100 ms round trip away.

Movement over the real internet (`SERVER=92.5.57.199:7777
tests/run_sync_test.sh`: Alice and Bob walk, turn, sprint and jump, Cem
watches; every pair is checked for smoothness and final position), and the
same with `tests/udp_impair.py` adding a bad connection on top:

| Connection | Round trip (median) | Snapshots lost | Result |
|---|---|---|---|
| Home internet as it is | 83-99 ms | 0 % | pass; 0 corrections of the own player's prediction |
| + 50 ms, 0-15 ms jitter, 2 % loss each way | 215-220 ms | 2.4-4.2 % | pass |
| + 100 ms, 0-30 ms jitter, 5 % loss each way | 320-340 ms | 3.4-6.2 % | 1 of 2 runs failed the "at most 2 visible jumps" check (3) |
| + Wi-Fi bursts (20 ms, delivered every 200 ms) | 335-348 ms | 0-0.3 % | pass; the drawing delay grew to 0.22 s |

The jumps on the poorest connection are buffer underruns: a snapshot is lost
and the next one comes late, so the watcher has nothing newer than the moment
it is drawing; the player pauses for a moment, then catches up in one frame
(up to ~0.5 m). The adaptive delay grows after it happens, not before. Your
own movement is unaffected (predicted; 0 corrections in every run). See
KNOWN_ISSUES.md.

Resilience (`tests/run_resilience_test.sh`; it uses all 4 slots, restarts
and crashes the game's container, and disconnects anyone playing):

| What happens | What players see | Measured |
|---|---|---|
| A player's network stops for 3 s | nothing; they stay in the game | kept by the server |
| A player's network stops for 15 s | "Lost connection to the host."; the others see them leave | 11-12 s |
| A player's game crashes | the others see them leave | dropped after 9-11 s |
| Players join again after either | normal join | about 1 s |
| A 5th player | "The game is full (4 players)." | |
| The server restarts (`docker restart`, as a redeploy) | "The host closed the game." at once | back after 3 s, joinable 1 s later |
| The server process crashes | "Lost connection to the host." | ~12 s; Docker restarts the container by itself (`unless-stopped`), joinable again 16 s after the crash |

There is no automatic reconnect: after any of these, players join again from
the menu.

Churn over the internet (`tests/soak_server.sh 30 remote`): 90 joins and 90
leaves (20 of them crashes), up to 4 players at a time, about 26 minutes with
players. **Passed:** nodes back to 1257, objects 3021 → 3031, memory flat
(84.2 → 84.1 MB RSS), no orphans, no errors; CPU 2.7 % of a core on average
with players (3.8 % at most), slowest frame 6.6 ms, traffic 4.1 / 3.0 KB/s.
The Mac running the bots went to sleep during the run, so it lasted 7.9 hours
in all, most of it with nobody connected; the bots cut off by the sleep were
timed out and dropped normally, and the server's numbers stayed flat.

## Scalability (Phase 8), measured

`tests/bench_scale.sh` adds bots in steps; every bot walks in circles and
smokes and drinks the whole time, the busiest a player gets. At each step
three 10 s metrics lines with exactly that many players are averaged. Bots
ran on a Mac over home internet; every one kept sending its 30 input batches
a second at every step, so the Mac wasn't the bottleneck.

**Measured on the VPS (image 0.3.0-a963da1, 2026-12-09):**

| Players | CPU (one core) | Slowest frame, avg / max | Memory (RSS) | Server upload | Server download |
|---|---|---|---|---|---|
| 1 | 2.3 % | 2.2 / 6.7 ms | 84.4 MB | 1.0 KB/s | 1.2 KB/s |
| 2 | 3.1 % | 2.8 / 8.7 ms | 84.4 MB | 2.5 KB/s | 2.5 KB/s |
| 4 | 3.8 % | 2.5 / 7.4 ms | 84.4 MB | 7.4 KB/s | 4.9 KB/s |
| 8 | 5.9 % | 3.4 / 6.0 ms | 84.4 MB | 23.8 KB/s | 9.9 KB/s |
| 12 | 8.1 % | 4.8 / 13.7 ms | 84.4 MB | 49.0 KB/s | 14.8 KB/s |
| 16 | 10.1 % | 5.9 / 18.0 ms | 84.4 MB | 83.3 KB/s | 19.7 KB/s |
| 24 | 15.6 % | 10.2 / 21.4 ms | 85.0 MB | 180 KB/s | 29.7 KB/s |
| 32 | 21.7 % | 11.2 / 22.3 ms | 85.8 MB | 311 KB/s | 39.7 KB/s |

"Slowest frame" is the worst frame of each second (average over the step /
highest). The server held 60 fps in every metrics line at every step; all 32
bots joined; no errors. Upload and download are ENet totals without IP/UDP
headers (add 28 bytes per packet: 789 packets/s up at 32, about 22 KB/s).

The same run with the server in Docker on the Mac gave the same traffic to
the byte but CPU of 12-25 % and 100 ms+ frames even at 1-2 players: Docker's
VM there pauses the server while the bots load the Mac. Its CPU and frame
figures are not used.

**Traffic follows the snapshot format exactly.** Each player gets 20
snapshots a second of 35 bytes plus 14 per other player who is moving:

    server upload   ~ N x 20 x (35 + 14 (N - 1))  bytes/s payload  (+ about 13 B
                      ENet/RPC and 28 B IP/UDP per packet, ~24 packets/s per player)
    server download ~ 1.2 KB/s per player (inputs; grows linearly)

The prediction matches the measured payload within 0.1 % at every step
(32 players: 300,160 vs 299,814 B/s). Upload grows with the square of the
player count; each player's own download grows linearly (9.7 KB/s at 32).
A snapshot stays inside one UDP packet up to about 80 players.

**What this means for capacity (estimates from the measurements above):**
- **CPU is not the limit.** About 0.6 % of one core per player; 32 players
  use a fifth of one of the VPS's two cores.
- **Frame time is the first limit.** The slowest frame grows about 0.3 ms per
  player (5.9 ms at 16, 11.2 ms at 32). Extrapolated, the average slowest
  frame would reach the 16.7 ms frame budget at about 45-50 players; past
  that, ticks start to run late. 32 leaves a safe margin.
- **Memory is flat** (84-86 MB RSS; about 40 MiB anonymous), well under the
  256 MB limit, whatever the player count.
- **Bandwidth stays small:** about 2.7 Mbit/s up at 32 players, about
  0.9 TB a month if 32 people played around the clock.
- So one server process handles **32 players comfortably**, and a second
  process on the other core could host another session if ever needed.
- The game itself is the tighter limit today: one street, and released
  clients that can show only 4 players.

**Limits in the code today:**
- 32 players: `MAX_DEDICATED_PLAYERS` and the spawner's `spawn_limit`. The
  listen server stays at 4.
- v0.3.0 clients had a spawn limit of 4 and could not show a 5th player.
  v0.4.0, the current release, is built with 32, so the live server's count
  can be raised in Coolify (`OLDDAYS_MAX_PLAYERS`) without a new client. It
  still runs with `OLDDAYS_MAX_PLAYERS=4`.
- Four spawn points; more players start on them shifted by 1.2-1.5 m.
- Everyone hears about everyone (`MovementReplicator._recipients`). If the
  world ever grows beyond one street, distance-based relevance there is the
  lever for the N² upload and for the snapshot-building time.

## The VPS (inspected read-only, 2026-12-08)

Ubuntu 24.04.5 aarch64, 2 cores, 5.8 GB RAM, no swap, 89 GB disk free; about
92 % CPU idle and 4.2 GB RAM available. Docker (systemd cgroup v2, overlayfs)
already rotates container logs (`json-file`, 10 MB x 3, set globally in
`/etc/docker/daemon.json`). Running: Coolify 4.7.10 (with its Postgres and
Redis), Traefik 3.8 (`coolify-proxy`: TCP 80/443/8080, UDP 443), Coolify
Sentinel, one app and its Postgres. UDP 7777 is free.

Firewall: iptables INPUT allows 22, 80, 443 and then rejects; there is no ufw.
Ports Docker publishes go through FORWARD (`DOCKER-USER` / `DOCKER-FORWARD`),
not INPUT, so a published UDP port needs no host rule. Oracle's Security List
allows UDP 7777 inbound (added in the cloud console, Phase 6). ICMP gets no
answer, so `ping` doesn't work against the VPS.

## Tests

- `tests/local/test_server.gd` (in `tests/test_local.tscn`): configuration
  parsing and defaults (including `data-dir` and `autosave-interval`),
  dedicated hosting with no player, player limit, a listen server afterwards.
- `tests/run_persistence_test.sh` (in `tests/run_all.sh`): a server with a
  scratch `--data-dir`, a player who changes things and leaves, the server
  stopped with its stop file and started again, the player restored, a new
  player starting fresh (docs/PERSISTENCE.md).
- `tests/run_dedicated_test.sh` (in `tests/run_all.sh`): a server and four
  players; items, forged requests, the same state and drops everywhere,
  movement relayed, a late joiner, a fifth player refused as full, the stop
  file closing the session for everyone.
- `tests/soak_server.sh [minutes] [docker]` (not in `run_all.sh`, it takes
  long): the server alone for a minute, then four bot slots for the given
  time, each bot staying 30-150 s and one in five killed instead of leaving,
  then a minute empty. Fails if a player is still listed, nodes are not back
  to the idle count, there are orphan nodes, objects grew by more than 100 or
  memory by more than 10 MB, or the log has errors. Writes `metrics.csv`.
  With `docker` the server is the Linux ARM64 export in a container.
- `tests/run_container_test.sh [image]` (needs Docker; not in `run_all.sh`):
  the container image as the VPS runs it (with an anonymous `/data` volume,
  removed afterwards): non-root user, two players
  joining through the published port, `docker stop` telling them the server
  closed and exiting 0 within 8 s, no errors (the release build's known
  shutdown line aside, KNOWN_ISSUES.md).
- `SERVER=host:port tests/run_sync_test.sh` (optionally with `IMPAIR=...`):
  the movement sync test against a running server instead of a local host;
  each client also reports its round trip and snapshot loss.
- `tests/run_resilience_test.sh`: the deployed server under network
  outages, crashed players, a full server, a restart and a crash (needs the
  server empty and SSH to the VPS; see Phase 7 above).
- `tests/soak_server.sh [minutes] remote`: the churn soak against the
  deployed server over the internet.
- `tests/bench_scale.sh ["1 2 4 8 16 32"] [docker|native|remote]`: server
  cost by player count (Phase 8); `remote` needs the server started with a
  high enough `--max-players` and nobody playing.
