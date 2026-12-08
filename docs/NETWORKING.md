# Networking

Who decides what, what travels over the network, and how to make a new thing
work in multiplayer. Code overview: [ARCHITECTURE.md](ARCHITECTURE.md).
Setting up a game with friends: [PLAYING.md](PLAYING.md).

## The model

- **Listen server or dedicated server.** One player hosts (peer 1), up to 3
  join; or a headless dedicated server is peer 1 without a player and up to 4
  join ([DEDICATED_SERVER.md](DEDICATED_SERVER.md)). Code that decides asks
  `multiplayer.is_server()`, so it runs the same on both. Godot's high-level
  multiplayer (SceneMultiplayer) over ENet, UDP port 7777 by default. The host
  relays clients' messages to each other (Godot's server relay), so clients
  only ever talk to the host.
- **The host decides everything except your own movement.** The roster, who
  exists, what everyone carries, what lies on the ground, every use of the
  world: the host checks it and changes it, and the result replicates to
  everyone. Movement is the exception: each player moves their own character,
  so it never waits for a round trip (accepted for a game among friends;
  KNOWN_ISSUES.md).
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
| Session, roster, version check | host (`Network`) | reliable RPCs in `network.gd` | sent the roster on accept |
| Players existing | host (`PlayerSpawner`, a MultiplayerSpawner) | spawn / despawn, data `{id, name, spawn_index}` | spawned with the others |
| A player's position, yaw, head pitch, grounded | **that player** (`PlayerSync`) | synchronizer, every 50 ms, unreliable | next update |
| What a player carries (`ItemHolder.net_state`) | host | `ItemsSync` synchronizer, on change, reliable; also in the spawn | included in the spawn |
| Item actions (light, sip, drop…) | host | request: `ItemHolder._request` (owner → host); result: `_play` event to all + new state | state only (events are one-shot) |
| Dropped items | host (`DroppedItemSpawner`) | spawn with `{id, item, state, from, to, yaw}`; removal = despawn | spawned with the others (max 48) |
| Using a world object | host (`InteractionService`) | request: `_request(path)` (any → host); the object's own replicated state changes | through that state |
| Settings, HUD, menus, camera, sounds | local only | never sent | — |

## Messages in detail

**Joining.** Client connects → sends `_request_join(name, version)` → host
checks version and free slot → `_accept_join(roster)` to the newcomer and
`_add_roster_entry` to everyone else → `player_joined` → `PlayerSpawner`
spawns the player node on every machine. Timeouts: 8 s to connect, 5 s to
send the join request, 8 s without traffic drops a peer.

**Leaving.** A client leaving (or crashing) makes the host remove it from the
roster and free its player node, which despawns it everywhere. The host
leaving sends `_host_closing` first; clients return to the menu with "The host
closed the game." Connections stay open 0.3 s after a goodbye so it arrives.

**Movement.** The owner's `Player` writes `PlayerSync.capture(...)` every
physics tick; the synchronizer sends the latest values 20 times a second with
the sender's clock time. Receivers keep a short buffer and draw the player
100 ms in the past, blending between the two updates around that moment, so
a lost or late update is skipped over smoothly. A jump of more than 5 m is a
teleport (no blending). Remote animation comes from the measured speed, so it
always matches the motion.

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
  would see their scene default. The plan (ARCHITECTURE.md, persistence): a
  `persist_id`, `get_state()` / `apply_state()`, and the host sending the
  states of all such objects to a newcomer after accept. Built with the first
  door, which tests it.
- **Vehicles.** Will follow the player pattern: whoever drives owns the
  vehicle's movement (`set_multiplayer_authority` on entering), others
  interpolate it like a player; entering and leaving go through the host as
  interactions. The driver's `PlayerInput` is switched off and the vehicle
  reads its own intent.
- **Voice chat.** Its own unreliable channel, captured audio per player,
  played on the `Voice` bus at that player's mouth. No changes to the session
  code beyond the channel.
- **Transport.** ENet is only used in the "Transport" section of
  `game/network/network.gd`; Steam networking or a relay would replace those
  functions.

## Testing it

`tests/run_multiplayer_test.sh` (joining, leaving, crashes, full game, wrong
version), `run_sync_test.sh` (movement and animation as seen by others),
`run_social_test.sh` (items, dropping, picking up, a late joiner),
`run_lan_test.sh` (4 players on the LAN address). `tests/run_all.sh` runs them
all with the local tests; they start real game processes headless.
