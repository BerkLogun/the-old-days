# Persistence

What the game keeps between sessions, who keeps it, and how far it can be
trusted. Code overview: [ARCHITECTURE.md](ARCHITECTURE.md). How it travels:
[NETWORKING.md](NETWORKING.md).

Status: built for 0.7.0 (network protocol 3), not yet released. No accounts
and no passwords: each copy of the game has an identity file, and the server
remembers what that identity had.

## What is kept

| What | Kept by | Saved |
|---|---|---|
| Where a player stands, which way they look (yaw and head pitch) | the host, per identity | when they leave, every autosave, when the host closes the session |
| What a player carries: each item and its state (lit, drags and sips left), what is in the hand | the host, per identity | the same |
| The name they last joined with, when they were first and last seen | the host, per identity | with the state; a new name or a last_seen alone is written with the next save that happens anyway (last_seen forces one at most once an hour per player) |
| Items lying on the ground (up to 48: type, state, position, turn) | the host, for the world | every autosave, when the host closes the session |

Not kept: chat, anything the server doesn't own (settings stay in
`user://settings.cfg` on each machine), peer ids. The name shown in the game
is still the one typed when joining; the saved one is only for the server's
own records.

A returning player gets their things back: the pockets as they were (an
empty pocket stays empty, it doesn't refill with the starting items), and the
place and look direction they left with. A new identity starts as before: a
spawn point and the starting items. So does everyone on a server that saves
nothing (see "Off").

## Identity

`PlayerIdentity` (`game/persistence/player_identity.gd`), in
`user://identity.cfg`:

- `id`: 32 lowercase hex characters (16 random bytes). Public: the server
  keys the save by it and logs its first 8 characters.
- `secret`: 64 lowercase hex characters (32 random bytes). Proves the id is
  yours. Never shown, never logged. The server stores only its SHA-256.

The file is made the first time it is needed (the first join, or the first
time a listen host starts) and never overwritten while it is valid. One that
exists but isn't valid (a bad hand-edit) is moved aside as
`identity.corrupt-<time>.cfg` before a new one is made, so it can be
repaired; the new file is written to `identity.cfg.tmp` and renamed into
place. It is
kept apart from `settings.cfg`, so resetting preferences doesn't lose the
character. The same identity is used for every server you join and for your
own hosted games. It sits in the user data folder, which the launcher's
updates don't touch (docs/UPDATE_SYSTEM.md):

- Windows: `%APPDATA%\Godot\app_userdata\The Old Days\identity.cfg`
- macOS: `~/Library/Application Support/Godot/app_userdata/The Old Days/identity.cfg`

## How it works

`PersistenceService` (`game/persistence/persistence_service.gd`) is the node
`World/Persistence`, the last child of the World, at the same path on every
machine (like `World/Chat`), reached through `World.get_persistence()`. There
is no autoload. The host side opens the `SaveStore`
(`game/persistence/save_store.gd`), the one JSON file.

```
client   session_started -> _identify(id, secret)                    ---> host
host     sender = the connection's peer id; must be on the roster;
         only its first identify counts; both strings must pass
         PlayerIdentity.is_valid_id / is_valid_secret before anything reads them
         id already playing on another connection -> anonymous
         SaveStore.claim(id, secret, name, now):
           NEW           bound to the id; keeps the fresh spawn; no record yet
           RETURNING     bound; Player.apply_state(saved); if a pose was applied:
                         _restore_pose(position, yaw, pitch) to that client  <---
           WRONG_SECRET  anonymous, one log line
client   Player.restore_pose(position, yaw, pitch) on its own player
```

- **Two RPCs**, both reliable on channel 0: `_identify(id: String, secret:
  String)` (any peer → host) and `_restore_pose(position: Vector3, yaw: float,
  pitch: float)` (host → the owner only, an `authority` RPC). The look
  direction needs the second one: the owner's camera and its movement inputs
  carry the yaw and pitch, so the server setting them alone would be undone
  by the owner's next inputs. The position needs no message (the owner's
  prediction is corrected by the next snapshot); `restore_pose` sets it
  there at once anyway, with the look.
- **One identify per connection.** A malformed identify, a wrong secret or a
  second one all use it up: a client gets one guess per connection, and a
  player who sent garbage plays unsaved until they reconnect. The `_identify`
  RPC is rate-limited per peer (a burst of 3, then one every 2 s, like the
  other client requests), and the ones ignored (not a player yet, already
  identified) are logged once per connection, so a flood can't fill the log.
- **New identities cost a record only when saved.** A NEW claim is only
  remembered; the record is created at that player's first save (leaving, an
  autosave, the host closing). Records are created out of a budget shared by
  everyone: a burst of 8, then 30 an hour (`SaveStore.NEW_RECORDS_*`). A
  player refused by the budget stays unsaved; if still in the game they are
  tried again at the next autosave, if leaving they are not saved. Refusals are
  logged with a count, at most every 5 s.
- **The save is full at 2000 identities** (`SaveStore.MAX_PLAYERS`). A new
  record then drops the one seen longest ago, but never one whose player is in
  the game; if every record is in the game, the new one is refused. A player
  in the game has their last_seen refreshed at every save, so standing still
  doesn't make them "old".
- **Anonymous players** play normally and are never saved: their leaving
  writes nothing.
- **Two windows, one identity.** Two copies of the game on one PC share the
  identity file. The second to identify while the first plays is anonymous,
  instead of the two overwriting one record.
- **The listen host's own player** has no RPC to itself: the host identifies
  it with its own identity file as its World comes up.
- **The ground** is put back once, as a host's World comes up
  (`DroppedItemSpawner.apply_state`), before anyone has joined.
- **Saving.** When a bound player leaves (`Network.player_left`: the roster
  name is already gone, the player node not yet), every `autosave-interval`
  seconds (60 by default; 0 = off) and from `save_all()`, every bound player
  (the leaving one included) and the ground are compared with what the store
  holds and marked only if they changed, and the file is written only if
  something was. So a leave saves the ground as it is now, not as of the last
  autosave (otherwise a crash after "pick up, leave" would duplicate the item
  and after "drop, leave" lose it), and an autosave or a leave with nothing
  changed writes nothing. World keys this version doesn't know are kept. `Main.quit()` and `Main.leave_session()` call `save_all()`
  before `Network.leave()` when hosting: a host leaving tells nobody's
  `player_left`. A dedicated server stopped through its stop file (`docker
  stop`, a Coolify redeploy) goes through `Main.quit()`.
- **Nothing is fatal.** A `save.json` that is missing or can't be read is
  replaced by `save.json.bak` if that is good (logged); an unreadable file is
  moved aside (`save.corrupt-<time>.json`), and with no good backup a new save
  is started. A player record that can't be read is skipped (logged) after
  the whole file is copied to `save.skipped-<time>.json`, so the next save
  can't lose it for good. A save written by a newer version is left alone and
  nothing is saved that session; a folder that can't be created or a write
  that fails is logged. Players play on in every case.

Log lines (all `[Persistence]`), for example on the server:

```
[Persistence] saving to /data/save.json: 12 player(s) known, autosave every 60.0 s
[Persistence] put 3 item(s) back on the ground
[Persistence] Alice (1218257481) is back (identity 5f0c2a9e): at (0.45, 0.11, 8.21) with lighter, beer
[Persistence] Bob (991820233) is new (identity 0c41e7d2)
[Persistence] Mallory (88123311) gave the wrong secret for identity 5f0c2a9e; plays unsaved
[Persistence] saved (player 1218257481 left): 13 player(s) known
```

## Where the save lives

| Host | Folder | Set by |
|---|---|---|
| Listen host (a player hosting from the menu) | `user://` (the user data folder above), so a game hosted on someone's PC is saved on that PC | `--data-dir=DIR` |
| Dedicated server | `user://` of the server's account, or `data-dir` | `--data-dir` / `OLDDAYS_DATA_DIR` (docs/DEDICATED_SERVER.md) |
| The container image | `/data`, a volume | `OLDDAYS_DATA_DIR=/data` in the image |

The container's `/data` must be persistent storage, or the save is lost every
time the container is replaced, which is every redeploy (DEDICATED_SERVER.md,
"Deployment").

Files in the folder: `save.json`, `save.json.bak` (the previous save),
`save.json.tmp` (only during a save) and any `save.corrupt-*.json` or
`save.skipped-*.json` kept aside.

How a save is written, and what that guarantees:

1. The whole file is written to `save.json.tmp`, flushed, and checked for
   errors (a full disk is an error, and the old files stay as they were).
2. If `save.json` is a file this run loaded or wrote, the old `.bak` is
   deleted and `save.json` renamed to `save.json.bak`.
3. `save.json.tmp` is renamed to `save.json`.

Each rename is atomic on one file system; the three steps together are not.
A crash between 2 and 3 leaves no `save.json` but a good `.bak`, and loading
falls back to it. So at any moment either a good `save.json` or a good `.bak`
is there, and a crash loses at most the save being written. The `.bak` is only
ever replaced by a `save.json` that this run trusted: after a fall back to the
`.bak`, the first save writes `save.json` and leaves the `.bak` alone. Nothing
calls `fsync`: a power cut right after a save can still lose what the
operating system had not written out yet.

## File format

```json
{
	"version": 1,
	"players": {
		"5f0c2a9e…(32 hex)": {
			"secret_hash": "…(SHA-256 of the secret, 64 hex)",
			"name": "Alice",
			"created": 1797000000,
			"last_seen": 1797003600,
			"state": {
				"position": [0.45, 0.11, 8.21],
				"yaw": 0.3,
				"pitch": -0.2,
				"items": {"equipped": 1, "carried": [
					{"id": "lighter", "state": {}},
					{"id": "beer", "state": {"open": true, "sips_left": 5}}
				]}
			}
		}
	},
	"world": {
		"dropped_items": [
			{"id": "cigarette", "state": {"lit": true, "drags_left": 4}, "position": [3.5, 0.02, -2.25], "yaw": 1.25}
		]
	}
}
```

- `version` is `SaveStore.FORMAT_VERSION`. A file with a higher one makes the
  store read-only, so an older server can't destroy a newer save.
- Times are Unix seconds. JSON has no integers: everything numeric comes back
  as a float, and `ItemHolder.state_from` turns whole numbers back into ints.
- Everything read is checked as if hand-edited: unknown item ids and repeated
  ones are dropped, counts are clamped to the item's own limits, a position
  must be three finite numbers within 320 m of the origin (positions travel
  as 16-bit centimetres), angles must be finite. A bad pose leaves the player
  at the spawn point with their items; a bad item record is skipped.
- At most 2000 identities (`SaveStore.MAX_PLAYERS`); beyond that the one seen
  longest ago and not in the game is dropped (see "How it works").

## Trust model

The server decides everything a save contains: the state is read from the
server's own player nodes, never sent by a client. What a client sends is
only who it is, and the server takes its peer id from the connection. The
identity is a bearer secret, nothing more: whoever has the file is that
player. That fits a game among friends; it is not an account system.

Limits, known and accepted for now:

- **The secret travels unencrypted.** ENet doesn't encrypt; anyone who can
  read the traffic between a player and the server can copy the id and secret
  and play as them on that server. Fixing it needs DTLS or a key exchange,
  not a change here.
- **Losing `identity.cfg` loses the character** on every server (a new file
  is a new player), and **copying it clones it**: two copies are one player.
  With both online at once, the second plays unsaved; one after the other,
  each picks up where the other left.
- **The server never forgets on its own** except past 2000 identities, and has
  no command to delete or rename a record. Edit `save.json` with the server
  stopped.
- **Made-up identities can still wear the save down, slowly.** Every new
  identity is free for a client to make; the budget (30 new records an hour
  after a burst of 8) bounds the damage but doesn't stop it: a client
  reconnecting with new identities for about 67 hours fills a full save's
  2000 places, and from then on pushes out the players not seen for longest
  at 30 an hour. Real new players arriving during such a flood can be refused
  too. Nothing limits it per address yet.
- **Two hosts on one machine overwrite each other.** Two copies of the game
  hosting at the same time from one user folder (or two servers with the same
  `data-dir`) both use `save.json`; each writes what it knows, and the last
  write wins, losing the other's changes. Run them with different
  `--data-dir`.
- **What a player picks up before they identify is lost when they are
  restored.** A returning player's saved pockets replace what they carry. The
  game identifies as the session starts, before the player can do anything,
  but a modified client that waits, picks something up and then identifies
  loses that item (it is not put back on the ground).
- **Rejoining right after a crash plays unsaved.** Until the server notices
  the old connection is gone (about 8 s, sometimes 15, see KNOWN_ISSUES.md),
  the identity counts as playing, so a player whose game crashed and who
  rejoins at once is anonymous for that session (and the old connection's
  state is saved when it times out). The rule is there for two windows on one
  PC; telling the two cases apart would need the new connection to take the
  record over from the old one.
- **For a moment after a restore the server can still get inputs with the old
  look direction.** The server drops the inputs it had queued, but inputs the
  owner sent before `_restore_pose` arrived (about half a round trip) still
  carry the old yaw and pitch; others may see the head turn back for a few
  frames until the owner's new inputs arrive.
- **Saved dropped items stay until something removes them.** Nothing on the
  ground expires; they go only when picked up or when the 48-item cap pushes
  the oldest out. A lit butt is saved lit and comes back lit.
- **A saved position is not checked against the map.** If the level changes
  under a saved spot (a new wall, a building moved), the player is put there
  anyway: inside a wall, or in the air above a removed floor. Only the 320 m
  range is checked. A changed map should come with clearing or moving those
  positions.
- **Up to one autosave interval is lost on a crash.** A server killed without
  its stop file (`kill -9`, the machine going down, Docker's kill after 10 s)
  keeps what was saved last: when each player left, or the last autosave.
- **The listen host keeps the save of its own games.** A friend's progress on
  your hosted game lives in your user folder; on someone else's server it is
  theirs. Different hosts don't share anything.
- **A newer save makes an older server save nothing** that session (logged),
  rather than lose the newer data.

## Off

Persistence is off (no identity file read or written, no save opened,
identifies ignored) with `--no-persistence`, and whenever `Main` is not the
scene the game started with, unless `--data-dir` or `--identity-file` says
where: a test or probe scene that embeds Main can't reach the player's own
files by accident. There, only what was named is used: with `--identity-file`
alone a host saves nothing, and with `--data-dir` (or `OLDDAYS_DATA_DIR` for
a server) alone no identity file is read and the player doesn't identify. The
default of the other is never used, because it is the player's own file. A World created without Main (tests, tools) is off too:
`PersistenceService.enabled` starts false and only `Main` turns it on
(`Main.persistence_settings`).

Command line (after `--`), for the game and the dedicated server:

| Option | Meaning |
|---|---|
| `--data-dir=DIR` | where a host keeps `save.json` (the dedicated server's `data-dir`, `OLDDAYS_DATA_DIR`) |
| `--identity-file=PATH` | this machine's identity (default `user://identity.cfg`) |
| `--autosave-interval=S` | dedicated server only (`OLDDAYS_AUTOSAVE_INTERVAL`): seconds between autosaves, 0 = off |
| `--no-persistence` | save nothing, read no identity |

## Tests

- `tests/local/test_persistence_store.gd` (`persistence_store`): identity
  files (an invalid one kept aside), the validators, `SaveStore` claims (NEW
  makes no record), round trips, the backup (used when `save.json` is missing
  or torn, and never replaced by an untrusted file), a failed write, corrupt
  files, skipped records, newer files, eviction that spares players in the
  game, the budget for new records, last_seen writes.
- `tests/local/test_items.gd` (`items`, "Saved state"): `get_state` /
  `apply_state` of pockets, dropped items and a player, through JSON and
  hostile data.
- `tests/local/test_persistence.gd` (`persistence`): the service on a host in
  one process, with fake peers: new and returning identities, leave and
  rejoin, a simulated restart, a wrong secret (the record untouched),
  malformed and repeated identifies, one identity twice, the ground after a
  restart, autosaves that write nothing when nothing changed, newer, corrupt
  and unwritable saves, a leave saving the ground and the others with it (and
  nothing when nothing changed), unknown world keys kept, a flood of made-up
  identities that can't push out a player in the game, repeated identifies
  logged once and rate-limited, `Main.leave_session()` saving everyone before
  it closes, the listen host's own player, persistence off (and only the named
  path used), and the client applying `_restore_pose`.
- `tests/run_persistence_test.sh` (in `run_all.sh`): a real dedicated server
  with a scratch folder and real clients with their own identity files.
  Alice walks, turns, drops her cigarette and opens her beer, leaves; the
  server is stopped with its stop file and started again; Alice comes back to
  the same place, look and items, the cigarette lies where it lay, and Bob
  (a new identity) starts fresh. Also checks that the save holds the hash of
  the secret and no log holds the secret.

**Keeping tests away from the player's files.** No test may read or write the
real `user://save.json` or `user://identity.cfg`, and no test may depend on a
save an earlier one left:

- The local tests (`tests/test_local.tscn`) embed Main in a test scene, so
  Main saves nothing; Worlds the tests make themselves are off unless the test
  configures them, always with a scratch folder. The runner also points
  `PersistenceService.default_data_dir` / `default_identity_path` at
  `user://test_data/` (removed at the end), and fails if the real save or
  identity changed during the run.
- The probe scenes (`social_probe`, `sync_probe`, `chat_probe`,
  `voice_probe`, `voice_e2e_probe`) and the screenshot scenes embed Main too:
  off, unless the command line names a folder, as `run_persistence_test.sh`
  does (with a folder under its own temporary log directory).
- `run_multiplayer_test.sh`, `bench_scale.sh` and `soak_server.sh` run the
  game's own main scene, so they pass `--no-persistence`.
- `run_container_test.sh` runs the image, which saves to its own anonymous
  `/data` volume; the test removes it with the container.
- `run_all.sh` checks at the end that the save and identity in this project's
  user data folder are unchanged.
