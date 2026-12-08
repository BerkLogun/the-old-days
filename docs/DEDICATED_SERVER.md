# Dedicated server

A headless build of the game that hosts a session without playing in it, so
friends can meet on an always-on server (the Oracle Cloud VPS) instead of one
of them hosting. The listen server (a player hosts from the menu) still works
and uses the same gameplay code.

Status (Phase 2 of the dedicated-server work): the server mode, its ARM64
build and its tests exist. Movement is still client-owned and relayed by the
server (server-authoritative movement with client prediction is Phase 3);
Docker/Coolify deployment is Phase 6.

## Running it

```bash
# From the project, on this Mac (same tree as the clients, see "Same build")
/Applications/Godot.app/Contents/MacOS/Godot --headless --path . -- --server

# The Linux ARM64 release build for the VPS
tools/export_server.sh                       # build/server/olddays-server.arm64
./olddays-server.arm64 --headless            # a server build needs no --server
```

Clients join it like any host: Join, the server's address, port 7777.

## Configuration

Command line (after `--`) or environment variable; the command line wins.

| Option | Environment | Default | Meaning |
|---|---|---|---|
| `--port` | `OLDDAYS_PORT` | 7777 | UDP port |
| `--max-players` | `OLDDAYS_MAX_PLAYERS` | 4 | 1-4 (the level has 4 spawn points) |
| `--bind` | `OLDDAYS_BIND` | `*` | address to listen on, `*` = all |
| `--metrics-interval` | `OLDDAYS_METRICS_INTERVAL` | 60 | seconds between summary lines, 0 = off |
| `--idle-fps` | `OLDDAYS_IDLE_FPS` | 10 | frame and physics rate while nobody is connected |
| `--stop-file` | `OLDDAYS_STOP_FILE` | none | path; when it appears the server shuts down cleanly |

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
- **Frame pacing.** Nothing is drawn, so frames only run the network and
  gameplay: with players, capped at the physics rate (60); with nobody
  connected, frames and physics drop to `idle-fps` (10). Connections are
  still accepted within a frame or two.
- **Logging.** Events (start, joins, leaves, refusals, stop) and one metrics
  line per interval, to stdout. Stdout is flushed per line
  (`application/run/flush_stdout_on_print`), so `docker logs` shows it live;
  server builds write no log file of their own
  (`debug/file_logging/enable_file_logging.dedicated_server=false`).
- **Graceful stop.** Godot can't catch SIGTERM: on Linux and macOS it dies at
  once (players see a timeout ~8 s later), and as PID 1 in a container it
  ignores it until Docker kills it. The container entrypoint (Phase 6) will
  turn SIGTERM into the stop file; the server checks for it once a second,
  tells every player "The host closed the game.", and exits with code 0.
  A stop file left over from before a restart is removed at start.

The metrics line:

```
[Server] players=4 fps=60 frame_ms=1.94 physics_ms=1.94 rss_mb=37.8 nodes=1279 up_Bps=18632 down_Bps=21851 up_pps=239.2 down_pps=306.7
```

`rss_mb` is the process's resident memory from `/proc` on Linux (Godot's own
allocation counter elsewhere, which release builds don't keep). Traffic is
ENet's count (payload and ENet headers, not UDP/IP headers) since the last line.

## Same build everywhere

Clients and server must have the same `config/version` (the server refuses
others, saying both versions) and the same scene tree. Tests run every process
under `tests/social_probe.tscn` for that reason: a server on `main.tscn` and
clients on the probe scene would have different node paths and nothing would
replicate.

## Measurements

All on the developer's M-series Mac unless noted; 4 players walking in circles
and smoking (a drag every 3 s). CPU is of one core. The VPS's Ampere cores are
slower: expect higher numbers there (not measured yet).

| | Listen host (before) | Dedicated server |
|---|---|---|
| Idle, nobody connected | 9-11 %, 145 fps | **0.4 %**, 10 fps |
| 4 players | 17 % (host + 3 remote) | **9 %** (4 remote) |
| Idle again after everyone left | 6.4 % | 0.5 % |
| Nodes per player on the server | ~41 | ~6 |
| Linux ARM64 release build in Docker, idle | 10.2 %, 92 MiB | **0.5 %, 73 MiB** |
| Traffic at the server, 4 players | 13.7 KB/s up, 12.3 KB/s down, ~180 packets/s each way | 18.6 KB/s up, 21.9 KB/s down, 240 / 307 packets/s |
| Server build size | — | 64 MB (the engine; game data is ~0.5 MB) |

Traffic grew because all four players are now remote, and a player's movement
synchronizer sends each update once per other peer through the server's relay
(so traffic grows with the square of the player count). Phase 3/4 replaces this
with the server sending one combined snapshot per player per tick.

## The VPS (inspected read-only, 2026-12-08)

Ubuntu 24.04.5 aarch64, 2 cores, 5.8 GB RAM, no swap, 89 GB disk free; about
92 % CPU idle and 4.2 GB RAM available. Docker (systemd cgroup v2, overlayfs)
already rotates container logs (`json-file`, 10 MB x 3, set globally in
`/etc/docker/daemon.json`). Running: Coolify 4.7.10 (with its Postgres and
Redis), Traefik 3.8 (`coolify-proxy`: TCP 80/443/8080, UDP 443), Coolify
Sentinel, one app and its Postgres. UDP 7777 is free.

Firewall: iptables INPUT allows 22, 80, 443 and then rejects; there is no ufw.
Ports Docker publishes go through FORWARD (`DOCKER-USER` / `DOCKER-FORWARD`),
not INPUT, so a published UDP port needs no host rule; Oracle's Security List
(cloud console) must still allow UDP 7777 inbound. Not checked yet.

## Tests

- `tests/local/test_server.gd` (in `tests/test_local.tscn`): configuration
  parsing and defaults, dedicated hosting with no player, player limit, a
  listen server afterwards.
- `tests/run_dedicated_test.sh` (in `tests/run_all.sh`): a server and four
  players; items, forged requests, the same state and drops everywhere,
  movement relayed, a late joiner, a fifth player refused as full, the stop
  file closing the session for everyone.
