# Server list in the main menu — design

Date: 2026-12-11. Size: small change.

## Why

Every time the game starts, the player has to type the server's IP again: the
main menu remembers nothing (name, address and port reset on each launch).
Joining the official server should be one click, and a new player should not
need to ask anyone for an IP.

## Goals

- The menu shows a list of servers; one click joins the chosen one.
- The list comes from the update server, so a new IP or a new server needs no
  game release, only an updated file.
- The menu remembers the player's name and the last address/port typed by hand.

## Non-goals

- Live player count or ping per server (approach 3, possible later on top of
  this list).
- Editing favourites in the game; signing the list.
- Any change to the game server or the network protocol.

## Approaches

1. Remember the last name/IP/port only. Smallest, but an IP change still
   means everyone types again, and new players still need the IP from someone.
2. **Chosen by the user:** a server list fetched from the update server, plus
   remembering. No game server change.
3. A live server browser (players, ping) through a status query answered by the
   game server. Needs a client + server release together; can be added later.

## Design

**List file.** `https://olddays-updates.berkod.dev/servers.json`:

```json
{ "version": 1,
  "servers": [ { "name": "The Old Days", "address": "92.5.57.199", "port": 7777 } ] }
```

Entries are validated (address non-empty without spaces, port 1024–65535, name
trimmed and capped); bad entries are skipped, at most 20 are kept. HTTPS only,
not signed: a forged list can only point players at another game server.

**Where the list comes from, in order.** The game ships a built-in list (the
official server) so the menu works on the first launch and when the update
server is down. On opening the menu it fetches `servers.json` (short timeout);
a valid answer replaces what is shown and is cached in
`user://servers_cache.json`, which is used on the next launch until a fresh
fetch arrives.

**Menu.** Name field on top, then the server list (name + address:port, a Join
button per row), then the existing manual row (IP, port, Join) and Host, Quit,
status line. Text stays in English like the rest of the menu.

**Remembering.** Name, last manual address and port go into `user://settings.cfg`
(new `[menu]` section in the Settings autoload), saved when a join or host is
requested.

**Update server.** nginx only serves manifests and packages today, so its
config gets one more exact path, `/servers.json` (`Cache-Control: no-cache`),
which means a new image (`olddays-updates:2`) and a Coolify redeploy. The file
is copied over SSH into `/srv/olddays-updates`, like releases.

**Release.** Game 0.9.0, protocol stays 3 (old clients keep playing on the
server). The update-server redeploy and the 0.9.0 release happen only with the
user's OK.

## Left to the builder

Node layout of the list in the scene, fetch timeout, cache format details,
tests (list parsing/validation, settings round-trip, menu fallback without
network).
