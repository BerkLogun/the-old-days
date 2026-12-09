# Dedicated server and internet multiplayer: final report

The Old Days, version 0.3.0, Godot 4.7.2. Work done 2026-12-08 to 2026-12-09
in nine phases. Details and the raw numbers are in DEDICATED_SERVER.md
(server, deployment, measurements), NETWORKING.md (protocol) and
KNOWN_ISSUES.md.

Every number below is marked **measured** (with where) or **estimate**.
"The Mac" is the developer's M-series Mac; "the VPS" is the Oracle Cloud
server (Ampere ARM64, 2 cores, 5.8 GB RAM, shared with Coolify and another
app).

## Summary

- A headless dedicated server runs on the VPS in Docker, deployed through
  Coolify, at **92.5.57.199, UDP port 7777**, always on, 4 players.
- Movement is now server-authoritative with client prediction; replication
  was made compact. Server traffic for 4 walking players fell from 18.6 /
  21.9 KB/s (first dedicated build) to 7.4 / 4.9 KB/s (measured).
- On the VPS the server uses 0.2-1.5 % of one core and about 40 MiB idle,
  3.8 % with 4 players, 21.7 % with 32 (measured).
- Internet play was tested from one home connection (85-100 ms round trip):
  movement, outages, crashes, restarts and a 30-minute churn soak all
  passed. On a very poor link (~330 ms, 5 % loss) others occasionally pause
  and catch up.
- The listen server (a player hosts from the menu) still works; all
  automated suites pass.
- **Not tested:** a Windows client, and two computers on different networks
  playing together (all internet tests ran from one Mac on one network).

## Architecture

```
 Players (Windows / macOS builds)             Oracle VPS (Ubuntu 24.04, ARM64)
 ┌──────────────┐                              ┌───────────────────────────────┐
 │ Godot client │  UDP 7777 (ENet)             │ Docker (Coolify app)          │
 │ predicts own ├─────────────────────────────▶│  olddays-server.arm64         │
 │ movement,    │  inputs 30/s, item requests  │  --headless, no player        │
 │ interpolates │◀─────────────────────────────┤  simulates all players 60 Hz  │
 │ others       │  snapshots 20/s, item state  │  validates item requests      │
 └──────────────┘                              └───────────────────────────────┘
       Oracle Security List: UDP 7777 in.  Not behind Traefik or any proxy.
```

- **One codebase, three roles.** The same project runs as a client, a
  listen-server host, or a dedicated server (`--server`, or a server export
  with the `dedicated_server` feature). The dedicated server is a
  `DedicatedServer` node (`game/server/dedicated_server.gd`) that hosts
  through `Network.host_dedicated()`: no own player, no menus, HUD or
  drawing, players stripped of their visuals, 60 fps with players and 10
  when empty.
- **Movement** (`MovementReplicator`, `ServerInputQueue`, `PlayerSync`,
  `MoveInput`): clients send input batches; the server runs every player's
  movement and sends each client one snapshot per tick with everyone's
  position. Clients predict their own player and correct from the server's
  state; others are drawn about 0.1 s in the past, interpolated, with an
  adaptive delay.
- **Items** (smoking, drinking): requests go to the server, which validates
  and rate-limits them and sends compact state changes reliably.
- **Transport:** Godot's ENet, unchanged. Separate channel for movement;
  ENet's packet throttle off; peer timeout 8 s; server relay off (clients
  only talk to the server).
- **Container:** Debian 12 slim, non-root user, the Linux ARM64 release
  export. An entrypoint turns `docker stop` (SIGTERM) into a clean shutdown.

## Files changed

From the v0.2 merge (e96a965) to main (3fabdf0): 48 files, +3,764 / -274
lines.

- **New:** `game/server/dedicated_server.gd`,
  `game/network/movement_replicator.gd`, `server_input_queue.gd`,
  `rate_limiter.gd`, `game/player/move_input.gd`, `docker/server/Dockerfile`,
  `docker/server/entrypoint.sh`, `tools/export_server.sh`,
  `tools/build_server_image.sh`, and the tests `run_dedicated_test.sh`,
  `run_container_test.sh`, `run_resilience_test.sh`, `soak_server.sh`,
  `bench_scale.sh`, `udp_impair.py`, `tests/local/test_server.gd`.
- **Changed:** `game/network/network.gd`, `player_sync.gd`,
  `game/player/player.gd` and `player.tscn`, `game/core/main.gd`,
  `game/items/item_holder.gd` and `item_catalog.gd`,
  `game/interaction/interaction_service.gd`, `game/world/world.gd` and
  `world.tscn`, `project.godot`, `export_presets.cfg`, the sync, impairment
  and social tests and probes.
- **Docs:** DEDICATED_SERVER.md (new), NETWORKING.md, KNOWN_ISSUES.md,
  ARCHITECTURE.md, PLAYING.md, README.md, and this report.

Merged as GitHub pull requests #2, #3 and #4.

## Deployment

**Build and publish an image** (on the Mac, needs Docker and the Godot 4.7.2
export templates):

```bash
tools/build_server_image.sh --push
```

It exports the Linux ARM64 server, builds the image for `linux/arm64` and
pushes `ghcr.io/berklogun/olddays-server:<version>-<commit>` (plus
`<version>` and `latest`) to GitHub's registry (private). Logging in once:
`gh auth token | docker login ghcr.io -u BerkLogun --password-stdin`.

**Deploy:** in Coolify set the printed `<version>-<commit>` tag (Configuration
→ Build & deploy → Tag), then Redeploy. Nothing is built on the VPS. Players
on the server are disconnected for about 8 s and join again by hand. Clients
must have the same game version.

### Coolify configuration

| Setting | Value |
|---|---|
| Project / environment / app | `olddays` / `production` / `olddays-server`, server `localhost` |
| Type | Docker Image `ghcr.io/berklogun/olddays-server`, tag `0.3.0-a963da1` |
| Ports | mapping `7777:7777/udp`, exposed 7777 |
| Domain | none (the game must not go through Traefik) |
| Healthcheck | off (Coolify's checks are HTTP) |
| Memory | limit 256 MB, memory + swap 256 MB |
| CPU limit | none (measured use is low; a limit causes frame hitches) |
| Restart policy | `unless-stopped` |
| Environment | `OLDDAYS_MAX_PLAYERS=4`, `OLDDAYS_METRICS_INTERVAL=60` |
| Registry access | the VPS's root user is logged in to ghcr.io with a read-only token |

No other Coolify application, Docker setting or system setting was changed.

### Firewall and port

- **Port:** UDP 7777 only. No TCP port is used.
- **Oracle Security List:** one ingress rule, source `0.0.0.0/0`, protocol
  UDP, destination port 7777 (added by the user in Phase 6).
- **On the VPS:** no rule needed. Docker's published ports go through the
  FORWARD chain, not the INPUT chain that rejects other traffic.
- ICMP is not answered, so `ping` to the VPS doesn't work; that is expected.

### Startup and shutdown

| Action | How | What happens (measured) |
|---|---|---|
| Start | Coolify Deploy / Redeploy, or `docker run -p 7777:7777/udp <image>` | joinable within a few seconds |
| Stop | Coolify Stop, or `docker stop` | entrypoint turns SIGTERM into the stop file; players see "The host closed the game."; exit 0 within 8 s |
| Restart | Coolify Restart, or `docker restart` | back after 3 s, joinable 1 s later |
| Crash | (the server process dies) | players time out after ~12 s; Docker restarts it; joinable 16 s after the crash |
| Locally | `Godot --headless --path . -- --server` | the same server from the project, for development |

Logs: Coolify → olddays-server → Runtime Logs, or `sudo docker logs
<container>` on the VPS. One metrics line per minute.

## Performance

### Before and after (4 players walking and smoking, server's ENet counters)

| Stage | Server sends | Server receives | Server CPU | Where |
|---|---|---|---|---|
| Listen host, before the work | 13.7 KB/s | 12.3 KB/s | 17 % (host plays too) | Mac, measured |
| Phase 2: first dedicated server | 18.6 KB/s | 21.9 KB/s | 9 % | Mac, measured |
| Phase 3: server-authoritative movement | 11.6 KB/s | 7.2 KB/s | 9.8 % | Mac, measured |
| Phase 4: compact replication | 7.6 KB/s | 4.9 KB/s | 6.7-7.3 % | Mac, measured |
| Deployed | 7.3 KB/s | 4.9 KB/s | 2.7-4.0 % | VPS, measured |

Standing players cost less: 4.4 / 3.8 KB/s after Phase 4 (Mac, measured).
Compression and 30 Hz physics were measured and not kept (no useful saving,
or not needed; DEDICATED_SERVER.md).

### Resource use on the VPS (all measured)

| | Idle (nobody connected) | 4 players | 32 players (benchmark) |
|---|---|---|---|
| CPU, % of one core | 0.2-1.5 % | 2.7-4.0 % | 21.7 % |
| Frame rate | 10 | 60 | 60 |
| Slowest frame per second | 1.6 ms | 2.3-2.7 ms (worst 6.8) | 11.2 ms avg (worst 22.3) |
| Memory, `docker stats` | 39.5 MiB | 40 MiB | not taken |
| Memory, RSS (incl. 46 MB of shared binary pages) | 84 MB | 84 MB | 85.8 MB |
| Upload / download | 0 | 7.3 / 4.9 KB/s | 311 / 39.7 KB/s |
| Disk I/O | none (0 B block I/O in 33 min) | none | none |

- **Disk:** the server reads and writes no files while running. Its only
  writes are the log through Docker: about 11 KB in 33 minutes (one line a
  minute, plus joins and leaves). Docker rotates logs at 10 MB x 3.
- **Bandwidth** grows with the square of the player count: each player gets
  20 snapshots a second of 35 bytes plus 14 per other moving player. This
  formula matched the measured traffic within 0.1 % from 1 to 32 players.
  Add 28 bytes of IP/UDP header per packet (about 24 packets/s per player).

### Scalability (Phase 8)

Measured on the VPS, 1 to 32 bots all walking and smoking: 60 fps held at
every step; CPU 2.3 % → 21.7 %; slowest frame 2.2 → 11.2 ms; memory flat; no
errors.

Estimates from that: one server process handles **32 players comfortably**.
The first limit is frame time, which would reach the 16.7 ms budget at about
45-50 players. CPU, memory and bandwidth are far from limits (2.7 Mbit/s at
32). The game is the tighter limit today: one street, and released v0.3.0
clients can show only 4 players.

### RTT and packet loss (Phase 7, measured against the VPS)

| Connection | Round trip (median) | Snapshots lost | Result |
|---|---|---|---|
| Home internet | 83-99 ms | 0 % | pass, 0 prediction corrections |
| + 50 ms, jitter 0-15 ms, 2 % loss | 215-220 ms | 2.4-4.2 % | pass |
| + 100 ms, jitter 0-30 ms, 5 % loss | 320-340 ms | 3.4-6.2 % | 1 of 2 runs failed (3 visible jumps, limit 2) |
| + Wi-Fi-style bursts every 200 ms | 335-348 ms | 0-0.3 % | pass |

The added conditions are simulated by `tests/udp_impair.py` on top of the
real connection.

## Tests performed

### Passed

| Test | What it covers | Where |
|---|---|---|
| `tests/run_all.sh` (7 suites: local, multiplayer, sync, impairment, social, lan, dedicated) | listen server, dedicated server, 4 players, late joiner, 5th refused, items, forged requests, movement sync, bad connections | Mac; passed after every phase, last on 2026-12-09 |
| `tests/run_container_test.sh` | the image: non-root, joins through the published port, clean `docker stop` | Mac Docker, Phase 6 |
| `tests/soak_server.sh 60 docker` | 60-minute churn: 150 joins/leaves, 38 crashes; no leaks, no errors | Mac Docker, Phase 5 |
| 4 players over the internet | join, walk, smoke (all counted the same 36 drags), leave together | VPS, Phase 6 |
| `SERVER=... tests/run_sync_test.sh` | movement over the real internet, three of four impairment profiles | VPS, Phase 7 |
| `tests/run_resilience_test.sh` | 3 s hiccup, 15 s outage, crashed player, rejoin, full server, restart, server crash | VPS, Phase 7 |
| `tests/soak_server.sh 30 remote` | 30-minute churn over the internet: 90 joins/leaves, 20 crashes; no leaks, no errors | VPS, Phase 7 |
| `tests/bench_scale.sh ... remote` | 1-32 players, 60 fps held, no errors | VPS, Phase 8 |
| A person playing | the user played on the VPS during Phase 7 and found it smooth | VPS |

### Failed

- The sync test at +100 ms / 5 % loss: 1 of 2 runs had 3 visible jumps
  where 2 are allowed (known issue, below).
- The local sync test is sometimes flaky when run after other network tests
  on the same Mac (known issue; passes when rerun alone).

### Not performed

- **A Windows client.** The Windows build (v0.3.0 release) was built but
  never run on Windows.
- **Two computers on different networks.** All internet tests ran from one
  Mac on one home connection, so two households playing together is
  untested.
- Mobile networks, IPv6, and real (not simulated) poor connections.
- A multi-day run with players. The longest: 60 minutes of churn (Mac
  Docker) and 30 minutes over the internet (VPS); the server then ran for
  7.9 hours, mostly empty, without trouble.
- More than 32 players, and more than one server process on the VPS.

## Known limitations

- Up to 4 players on the live server. The server allows up to 32, but
  released clients can show only 4: raising it needs a new client release.
- On a very poor connection (~330 ms, 5 % loss) other players can pause and
  then jump up to ~0.5 m. Your own movement is unaffected.
- No automatic reconnect: after a lost connection or a redeploy, players
  join again from the menu.
- A crashed player is sometimes dropped after ~15 s instead of ~8-12 s.
- Others are drawn about 0.1 s in the past; there is no lag compensation
  (by design for now).
- Positions travel as 16-bit centimetres: a level must fit within ±327 m.
- A release-build server logs one harmless line per cached node when it
  stops.

## Remaining risks

- **Single server, no redundancy.** If the VPS or Docker goes down, nobody
  can play until it is back. Docker restarts a crashed server by itself.
- **Updates disconnect everyone** for about 8 s (Coolify can't do rolling
  updates with a fixed host port).
- **Open to anyone who has the game.** There are no accounts: any client
  with the right version can join with any name. Requests are validated and
  rate-limited by the server, but a flood of UDP traffic to port 7777 is
  only limited by Oracle's network.
- **Shared VPS.** No CPU limit is set (measured use is low); a bug that spins
  the CPU would compete with the other apps for one of the two cores. The
  256 MB memory limit protects them from a leak.
- **Registry token.** The VPS pulls with a read-only GitHub token stored for
  root; if it expires, deploys of new images fail (the running server is
  unaffected).
- **Version coupling.** Server and clients must have the same version and
  scene tree; an update to one needs the other.

## Definition of success

| # | Criterion | Status |
|---|---|---|
| 1 | Listen server still works | passed (automated suites) |
| 2 | Headless dedicated server mode | passed |
| 3 | Native Linux ARM64 release build | done (`tools/export_server.sh`) |
| 4 | Runs in Docker | passed |
| 5 | Deployed and managed through Coolify | done |
| 6 | Reachable over the public internet through UDP | passed |
| 7 | Windows x86_64 clients can connect | **not tested** |
| 8 | Two real computers on different networks | **not tested** |
| 9 | Four-player sessions | passed (internet) |
| 10 | Gameplay synchronization correct | passed |
| 11 | Local movement responsive | passed (prediction, 0 corrections) |
| 12 | Remote movement smooth | passed up to ~220 ms; poorer links: known issue |
| 13 | Prediction and reconciliation | passed |
| 14 | Critical events reliable | passed (items, joins, leaves) |
| 15 | Late joining and disconnects | passed |
| 16 | Startup, shutdown, restart | passed |
| 17 | CPU, RAM, bandwidth, disk measured | done |
| 18 | Traffic reduced where benchmarks justify it | done (-60 % / -78 % vs Phase 2) |
| 19 | Idle use minimized | done (0.2-1.5 % CPU, 40 MiB) |
| 20 | Long runs stable | passed (60 min and 30 min churn) |
| 21 | Impairment tests | performed |
| 22 | Other VPS apps unaffected | nothing of theirs was changed; load stayed low |
| 23 | Compatible with future public multiplayer | yes: server authority, validation, rate limits, 32-player headroom |
| 24 | Optimizations have repeatable verification | yes: the scripts above |
| 25 | Minimum practical resources | yes, as measured |

## Next steps

- Test a Windows client and two computers on different networks (needs a
  friend with the Windows build).
- Optional fixes: brief extrapolation for poor connections; automatic
  reconnect after a redeploy.
- To go beyond 4 players: release new clients (spawn limit 32), then raise
  `OLDDAYS_MAX_PLAYERS` in Coolify.
