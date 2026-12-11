# Networking

Who decides what, what travels over the network, and how to make a new thing
work in multiplayer. Code overview: [ARCHITECTURE.md](ARCHITECTURE.md).
Setting up a game with friends: [PLAYING.md](PLAYING.md).

## The model

- **Listen server or dedicated server.** One player hosts (peer 1), up to 3
  join; or a headless dedicated server is peer 1 without a player and up to 4
  join ([DEDICATED_SERVER.md](DEDICATED_SERVER.md)). Code that decides asks
  `multiplayer.is_server()`, so it runs the same on both. Godot's high-level
  multiplayer (SceneMultiplayer) over ENet, UDP port 7777 by default. Clients
  only ever talk to the host; Godot's server relay (which would forward one
  client's messages to the others) is off.
- **The host decides everything.** The roster, who exists, where everyone is,
  what everyone carries, what lies on the ground, every use of the world: the
  host checks it and changes it, and the result replicates to everyone.
  Movement too: clients send what they pressed, the server simulates it. So
  your own movement never waits for a round trip, your machine predicts it
  with the same rule and corrects itself if the server disagrees.
- **Identity comes from the connection.** The host takes the sender from
  `multiplayer.get_remote_sender_id()`, never from a message's arguments, so a
  client can't act for someone else. Forged requests are refused and logged.
- **Ask, then show.** The local player runs the same checks first to explain a
  refusal at once ("No lighter."), then asks the host, which checks again.
  Nothing changes on the asking machine until the host's answer arrives
  (about one round trip).
- **Same tree everywhere.** RPCs and synchronizers address nodes by path, so
  the World, its spawners and the `InteractionService` sit at the same path
  on every machine, and players and dropped items get the same names
  everywhere (the player node is named after its peer id).

## Ownership table

| Thing | Authority | How it travels | Late joiners |
|---|---|---|---|
| Session, roster, protocol check | host (`Network`) | reliable RPCs in `network.gd` | sent the roster on accept |
| Players existing | host (`PlayerSpawner`, a MultiplayerSpawner) | spawn / despawn, data `{id, name, spawn_index}` | spawned with the others |
| Movement input (move, jump, sprint, yaw, pitch) | that player, as a request | `MovementReplicator._submit_inputs`, 30 batches/s, each input sent 3 times, unreliable | — |
| A player's position, yaw, head pitch, grounded | host (simulates the inputs) | one snapshot per client, 20/s, unreliable (`MovementReplicator`) | next snapshot |
| What a player carries (`ItemHolder.net_state`) | host | `ItemsSync` synchronizer of its compact form `net_bytes` (16 bytes for three items), on change, reliable; also in the spawn | included in the spawn |
| Item actions (light, sip, drop…) | host | request: `ItemHolder._request` (owner → host); result: `_play` event to all + new state | state only (events are one-shot) |
| Dropped items | host (`DroppedItemSpawner`) | spawn with `{id, item, state, from, to, yaw}`; removal = despawn | spawned with the others (max 48) |
| Using a world object | host (`InteractionService`) | request: `_request(path)` (any → host); the object's own replicated state changes | through that state |
| Chat lines | host (`ChatService`): sender from the connection, name from the roster | request: `_send_message(text)` (any → host); result: `_deliver_message(id, name, text)` to each player, reliable | not sent (no history for newcomers) |
| Chat commands | `LOCAL`: the caller; `SERVER`: host, with the permission it decides | `_request_command(line)` (any → host), `_command_reply(ok, text)` to the caller only | — |
| Who a player is across sessions (identity) | the client holds it (`user://identity.cfg`); the host checks it against its save (`PersistenceService`) | `_identify(id, secret)` (any → host), once per session, reliable | sent by each client as its session starts |
| Saved players and dropped items | host (`SaveStore`, a JSON file in its data folder) | never sent as such: a restore changes the host's player and items, which replicate as usual; `_restore_pose(position, yaw, pitch)` (host → that player's owner) for the look direction | — |
| Settings, HUD, menus, camera, sounds | local only | never sent | — |

## Messages in detail

**Joining.** Client connects → sends `_request_join(name, handshake)` → host
checks the network protocol, then the free slot → `_accept_join(roster)` to
the newcomer and `_add_roster_entry` to everyone else → `player_joined` →
`PlayerSpawner` spawns the player node on every machine. Timeouts: 8 s to
connect, 5 s to send the join request, 8 s without traffic drops a peer.

**Versions.** Two numbers, independent of each other:

- the **game version** (`config/version` in `project.godot`, `0.7.0`): what
  players and logs see, and what the launcher installs. Never compared.
- the **network protocol** (`const PROTOCOL_VERSION := 3` in `network.gd`):
  two machines can play together when theirs are equal, whatever their game
  versions. So a patch release that keeps the protocol plays with the release
  before it, and nobody is locked out while the others update.

The handshake is one string, `"<game version>+proto.<N>"`
(`Network.handshake_version()`, e.g. `0.7.0+proto.3`), in the version argument
`_request_join` has always had. `NetworkSession.parse_handshake` reads it on
the host:

| Client sends | Read as | Host (protocol 3) answers |
|---|---|---|
| `0.7.2+proto.3` | game 0.7.2, protocol 3 | accepted; logs `player 5 joined as "Ali" (2/4), game version 0.7.2` |
| `0.6.1+proto.2` (0.6.x) | protocol 2 | "This server needs a newer game (network protocol 3, yours 2). Please update with the launcher." |
| `0.5.0` (no `+proto.`: 0.5.0 and older) | protocol 1 | "This server needs a newer game (network protocol 3, yours 1). Please update with the launcher." |
| `0.8.0+proto.4` | protocol 4 | "This server is out of date: it needs an older game (network protocol 3, yours 4). The host needs to update." |
| anything malformed | protocol 0 | "This server could not read your game's version. Please update with the launcher." |

Protocol history: 1 is every release up to 0.5.0 (no protocol in the
handshake), 2 is 0.6.0 and 0.6.1, 3 is 0.7.0 (not yet released), which added
the `World/Persistence` node and its two RPCs.

The reason is shown in the client's menu (the `_rejected` RPC, as for "The
game is full"), and the host logs `rejecting peer 5 (game version 0.5.0):
<reason>`. The protocol is checked before the free slot, so a full server
still tells an old client to update. The handshake is text from the network:
the protocol must be plain digits (1 to 999999, no sign, no leading zero), the
game version at most 32 characters of letters, digits and `.-_+`; anything
else is refused, and what is logged of it is cut to 32 characters with every
other character as `?`, so a client can't write its own lines into the
server log.

**When to bump `PROTOCOL_VERSION`:** in any change after which an old and a
new build can't play together:

- an `@rpc` function added, removed, renamed or given other arguments, in any
  script;
- the replicated scene tree: a networked node renamed or moved, a spawner or
  synchronizer added or removed, a synchronized property added or removed;
- a packet format (movement inputs and snapshots, voice packets, the item
  state bytes, spawn data), or a rule both sides must agree on (tick rate
  assumptions, channel numbers, ENet compression).

Not for: art, sound, UI, settings, fixes that only change what one machine
does. If unsure, bump: a needless bump costs one "please update", a missing
one costs a broken session. Bumping it means the server must be redeployed
when the client release is published
([DEDICATED_SERVER.md](DEDICATED_SERVER.md), "Same protocol everywhere").

**Why one string and not a new argument or RPC.** Godot sends an RPC as a
number (its place in the node's RPC names, sorted) and checks a checksum of
that list when two machines first talk about a node. Tried on 0.5.0 with one
RPC added to the client's `network.gd`: the server logs "The rpc node
checksum failed" and drops the join request, and the client gets "Lost
connection to the host." after 5 s, with no reason. So the RPCs of
`network.gd` and their arguments are frozen: changing them takes the
"please update" message away from every older client. Put new session
messages on another node.

**0.5.0 and 0.6.0** (tried with both builds, both directions): a 0.5.0 client
joining a 0.6.0 server gets the "needs a newer game ... update with the
launcher" message above. A 0.6.0 client joining a 0.5.0 server gets 0.5.0's
own message, "Version mismatch: host has 0.5.0, you have 0.6.0+proto.2."
(0.5.0 compared the whole string). 0.6.0 is protocol 2 only because protocol
1 had to mean "no protocol in the handshake"; nothing else on the wire
changed.

**Leaving.** A client leaving (or crashing) makes the host remove it from the
roster and free its player node, which despawns it everywhere. The host
leaving sends `_host_closing` first; clients return to the menu with "The host
closed the game." Connections stay open 0.3 s after a goodbye so it arrives.

**Movement** (server-authoritative, with client prediction).

- *Inputs.* Each physics tick the local `Player` turns `PlayerInput` into a
  numbered `MoveInput` (move direction, jump, sprint, yaw, pitch), rounded to
  what the wire carries so client and server simulate exactly the same
  values. 30 times a second it sends the last 6 inputs
  (`MovementReplicator._submit_inputs`, unreliable): each input travels in
  three packets, so a lost packet costs nothing. In a batch, an input only
  carries the values that differ from the one before (17 bytes walking
  straight, 27 turning, instead of 47).
- *Server.* `ServerInputQueue` keeps each player's inputs in order, once, and
  the server simulates one per tick with `Player._step`, the same rule the
  client used. It holds a few in hand as a jitter buffer (3 ticks to start;
  it grows by every tick it ran dry, up to 18, and shrinks after 5 calm
  seconds). Spare inputs are worked off gently (one extra every 8 ticks) or
  two per tick after a long hitch. A client can't move faster by sending more:
  each input costs a tick of credit, earned one per tick.
- *Snapshots.* Every 3rd tick (20/s at 60 Hz) the server sends each client
  one packet: the server time (ms); that client's own state, exact (the last
  input simulated, position, velocity, grounded); and the other players who
  moved recently: position to 1 cm, yaw, head pitch, grounded (14 bytes
  each). Someone standing still is left out (the client keeps them where
  they were), except in a full snapshot once a second and the first ones a
  new client gets. 77 bytes with 4 players walking, 35 standing (was 114).
  Format in `movement_replicator.gd`; positions must stay within +-327 m.
- *Prediction and reconciliation.* The client moves its own player at once
  and remembers each input and the result. When a snapshot says "after input
  N you were here", it compares with what it predicted for N; if they differ
  (more than 1 cm), it takes the server's state and replays the inputs the
  server hasn't simulated yet. The camera eases out the difference over about
  0.1 s instead of jumping. In the tests this almost never happens: the
  movement rule is deterministic and the server runs the same inputs.
- *Everyone else* (`PlayerSync`). Snapshots are buffered with the server's
  time and drawn 100 ms in the past, blending between the two around that
  moment; the clock offset is estimated from the fastest deliveries. If
  snapshots arrive late, in bursts (Wi-Fi), or with some lost, the delay grows
  to cover what it saw (up to +400 ms) and shrinks again slowly. More than
  5 m between two snapshots is a teleport. Remote animation comes from the
  drawn speed. A listen host draws others the same way, from its own
  simulation, so it sees the same smooth (slightly delayed) motion.
- *Clock.* The server's time advances by physics ticks and is steered towards
  real time, so clients' estimates don't drift when the server's physics runs
  late.
- *ENet's packet throttle is off* (`Network._configure_peer`): it discards
  unreliable packets whenever round-trip time rises, which on a loaded
  machine dropped 23% of snapshots with nothing lost on the wire.
- *Own channel.* Inputs and snapshots use ENet channel 1
  (`Network.CHANNEL_MOVEMENT`; voice chat gets 2): unreliable ordered
  messages drop anything older than the newest on their channel, so streams
  must not share one. Reliable messages are separate already.

**Limits.** The server caps what each client may ask for (`RateLimiter`,
token buckets per peer, refusals logged at most every 5 s): input batches
60/s (burst 30; the game sends 30), item requests and interactions 8/s each.
Malformed input batches and item states are refused whole. Far above
normal play; they only stop a flood.

**Items.** `ItemHolder.request(action, item)` → host `_handle_request`: sender
must be the holder's owner, `check()` must pass → state changes → `_play(item,
event)` to everyone (call_local) starts the animation → `net_state`
replicates. Presenters (`FirstPersonItems`, `ThirdPersonItems`) draw from
`state_changed` and animate from `event_played`, on every machine.

**Interactions.** `Interactor` aims locally → `InteractionService.request` →
host `_handle_request(sender, path)`: the player node of the sender, the
target still exists and is enabled, within reach (2 m from the eyes, +1 m lag
allowance, +0.4 m target size), and the target's `interaction_check` passes
→ `interact(player)` on the host. The target changes its own host-owned,
replicated state (picking up: the holder gains the item, the spawner removes
the dropped one).

**Identity and restoring** (docs/PERSISTENCE.md). When its session starts a
client sends `World/Persistence._identify(id, secret)`, once. The host takes
the sender from the connection; it must be on the roster, only its first
identify counts (a second is ignored, even a correct one), and both strings
must pass `PlayerIdentity.is_valid_id` / `is_valid_secret` before anything
reads them. The secret is never logged. A known identity with the right
secret, not already playing on another connection, gets its saved state:
`Player.apply_state` on the host (the items replicate through `ItemsSync`,
the position through the snapshots), then `_restore_pose(position, yaw,
pitch)` to that client only, because the owner's own inputs carry the look
direction and would turn the server's player back. Anything else plays
unsaved. The listen host's own player is identified directly, without an RPC.

**Chat.** `ChatService.submit` → host `_accept_message(sender, text)`: the
sender must be in the roster, the text is cleaned and 1–200 characters →
`_deliver_message` to every connected player (the listen host adds it
locally). Server notices (`announce`, e.g. joins and leaves) and command
answers have their own RPCs and message kinds; all three are `authority`
RPCs. See [CHAT.md](CHAT.md).

## Adding something networked

Pick the narrowest tool:

1. **Only looks?** (a flickering sign, smoke) No networking: run it on every
   machine from state that already replicates.
2. **Created and removed while playing** (dropped items, a placed chair)?
   A MultiplayerSpawner under the World with a `spawn_function` that builds it
   from a small Dictionary. Late joiners get it automatically.
3. **Has state that changes** (an item's sips, a door's open flag)? A
   host-owned `net_state` property replicated by a MultiplayerSynchronizer
   (`replication_mode` on change, spawn = true). Presentation listens to the
   change.
4. **Something a player does to it?** An `Interactable` and the three methods
   (README, "Making something usable"); `interact` runs on the host and only
   changes state from 3.
5. **A one-off moment everyone should see** (a can hiss, a lighter click)?
   A reliable `call_local` RPC from the host, like `ItemHolder._play`. It is
   not replayed for late joiners, so never keep state only in an event.

Rules of thumb: never trust an RPC argument for who sent it; check on the host
again even if the client checked; keep RPCs on nodes whose path is the same
everywhere; prefer state that replicates over messages that must all arrive.

## Not built yet

- **World-object snapshot for late joiners.** Static objects that are part of
  the level (a door, a switch) don't come from a spawner, so a late joiner
  would see their scene default. The plan (ARCHITECTURE.md, "Persistence"): a
  `persist_id`, `get_state()` / `apply_state()` (the pair players, pockets and
  dropped items already have for saving), and the host sending the states of
  all such objects to a newcomer after accept. Built with the first door,
  which tests it; the same pair then lets the save keep the door.
- **Vehicles.** Will follow the player pattern: the driver's inputs go to the
  server, which simulates the vehicle; the driver predicts it, others
  interpolate it from snapshots. Entering and leaving go through the host as
  interactions. The driver's `PlayerInput` is switched off and the vehicle
  reads its own intent.
- **Voice chat.** Its own unreliable channel, captured audio per player,
  played on the `Voice` bus at that player's mouth. No changes to the session
  code beyond the channel.
- **Transport.** ENet is only used in the "Transport" section of
  `game/network/network.gd`; Steam networking or a relay would replace those
  functions.

## Testing it

`tests/run_multiplayer_test.sh` (joining, leaving, crashes, full game),
the `handshake` module of the local tests (`tests/local/test_handshake.gd`:
the handshake parser, and joins over ENet by clients sending other game
versions and protocols), `run_sync_test.sh` (movement and animation as seen by others),
`run_impairment_test.sh` (the same over latency, jitter, loss and Wi-Fi-style
bursts, through `tests/udp_impair.py`),
`run_social_test.sh` (items, dropping, picking up, a late joiner),
`run_lan_test.sh` (4 players on the LAN address), `run_persistence_test.sh`
(a returning player restored after a server restart; the `persistence`
local module covers the host's checks). `tests/run_all.sh` runs them
all with the local tests; they start real game processes headless.
