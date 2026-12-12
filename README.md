# The Old Days

A small multiplayer first-person hangout: walk around with friends, smoke, have a beer.
Godot 4.7.2, GDScript, Compatibility renderer.

![A session: you with an open beer, a friend taking a drag](docs/screenshots/02_overview.png)

Full report with screenshots and test results: [docs/REPORT.md](docs/REPORT.md).
The dedicated server and internet play: [docs/SERVER_REPORT.md](docs/SERVER_REPORT.md).

## Status: PoC v0.1, Milestone 5 (tested over LAN, Windows build, distribution)

Send friends the Windows zip from `tools/export_release.sh`; `docs/PLAYING.md` (included
in the zip as "How to play.txt") explains starting the game, controls, LAN play,
port forwarding, CGNAT and the Tailscale / ZeroTier route.

- Main menu with name / host IP / port, Host, Join, Quit (input validated), and a
  list of servers to join with one click (fetched from the update server, see
  docs/UPDATE_SERVER.md); name and last address are remembered.
- ENet multiplayer, up to 4 players (host + 3). The host owns the roster: it validates
  join requests (network protocol, free slot), assigns players by their network peer id,
  spawns and despawns them for everyone (including players who join later).
- Disconnects: leaving, crashing (dropped within ~8 s), a full game ("The game is full"),
  an incompatible version ("This server needs a newer game ... Please update with the
  launcher."), and the host closing the game ("The host closed the game.") all return
  players to the menu with a message; the host keeps running when clients leave.
- Saved between sessions (0.8.0, network protocol 3): the host keeps
  where each player stood, which way they looked and what they carried, and what lies on
  the ground. Coming back to the same server (or a friend's hosted game) puts you back.
  No accounts: each copy of the game has an identity file (`user://identity.cfg`) and the
  host's save stores only a hash of its secret. A dedicated server saves to `--data-dir`
  (`/data` in the container). Design, file format, trust model and limits:
  docs/PERSISTENCE.md.
- Movement: server-authoritative with client prediction. Clients send numbered inputs
  (30 batches a second, each input three times); the server simulates them with the same
  rule and sends each client one snapshot 20 times a second; your own movement is
  predicted and corrected if the server disagrees, everyone else is drawn ~100 ms in the
  past, blending between snapshots (longer on a jittery connection) (`MovementReplicator`,
  `ServerInputQueue`, `PlayerSync`; docs/NETWORKING.md).
- Compact replication: snapshots list only players who moved, positions to 1 cm; inputs
  and carried items travel as small byte arrays; movement has its own ENet channel; the
  server rate-limits each client's requests (`RateLimiter`). About 2 KB/s per player at
  the server while walking, 1 KB/s standing (docs/DEDICATED_SERVER.md).
- Character from Blender (`Character_Player_Base`): a young man in a T-shirt and jeans,
  skinned to a humanoid Skeleton3D. `PlayerAnimator` poses the bones in code from actual
  movement: walk / run cycles with knee bend, jump, head and neck follow the look pitch,
  arms reach with two-bone IK. Shirt colour differs per player. Your own first-person
  hands are Blender models too (`Character_ArmFP_01`, mirrored for the left).
- Local camera has a small walking bob (`view_bob_amount` on the Player, 0 disables).
- The street: a side street of an Izmir neighbourhood around 2000, built from a Blender
  kit. 1980s-90s apartment blocks (shops with steel shutters and signs, entrances,
  balconies with satellite dishes, air conditioners) line the north side; a dirt lot
  with benches, a büfe (kiosk) and a garden wall is to the south, with more apartments
  behind it. Paved sidewalks with a kerb, patched asphalt with a manhole, bollards,
  street lamps; garden walls with railings close the area. A greybox ramp, platform
  and steps stay in the corner for testing movement. 4 spawn points.
- Retro rendering: the 3D view renders at ~240p and is upscaled with nearest filtering,
  15-bit colour with ordered dithering, distance fog. PS1 vertex snapping exists but is
  off. All of these are in one resource, `game/core/render_profile.tres` (set
  `vertex_snap` to e.g. 480 for a subtle wobble, lower for more). Surfaces use the retro
  shaders: `retro_world` (level geometry, textures projected by world size) and
  `retro_model` (anything with its own UVs: items, characters, Blender props); both
  share `shaders/retro.gdshaderinc`. Sky, light and fog: `game/world/afternoon_environment.tres`.
- First-person controls: click to capture the mouse, WASD to walk, Shift to sprint,
  Space to jump, gravity and collision. Esc opens the in-game menu (the game goes on
  behind it): mouse sensitivity, volume, Resume, Leave (the host: Close session), Quit.
  Settings are saved in `user://settings.cfg`. Hints show the keys from the InputMap,
  so rebinding later needs no code changes.
- Proximity voice chat: hold V to talk (or switch to open mic); nearby players hear you
  from where you stand, quieter with distance, not at all beyond 20 m. Esc → Voice chat...
  sets the mode and key, microphone, input level (with a live meter), voice volume and
  per-player mute/volume; `/mute name`, `/unmute name`, `/voice` in chat. The top-right
  corner shows the mic state. Details: docs/VOICE.md.

  ![The Esc menu over the street](docs/screenshots/12_pause_menu.png)

- Items: everyone starts with one cigarette, a lighter and one beer, and uses them on
  their own (nothing is shared or group-based).
  - `1` takes the cigarette out / puts it away; `2` the beer.
  - Left click uses what is in your hand: light the cigarette (lighter comes up, flame,
    ember catches), take a drag (hand to mouth, ember flares, smoke breathed out), open
    the can (tab), take a sip. A cigarette lasts 10 drags, a can 6 sips; the cigarette
    burns down and smokes from the tip while lit. Holding the button keeps going: the
    can or cigarette stays at the lips and the next sip or drag follows on before
    the hand would lower (`ItemDefinition.continue_after`; the host accepts that
    use while the last one still plays). Let go and the hand comes down.
  - Drink a lot and you get tipsy, chain-smoke and you get a head rush
    (`game/player/intoxication.gd`): your view sways and the retro screen pass wobbles,
    doubles and darkens at the edges; other players see your upper body sway. No
    ceiling: every few sips past "properly drunk" add a level, and the effects grow
    with it (triple vision, colour swim, turning and zooming screen, faster sway).
    Drunk, the walk wanders (sideways drift, stumbles, a wandering heading, shuffling
    in place): the local player's own move inputs are bent (DrunkWalk), so the server
    simulates the stagger and everyone sees it, with no extra traffic. Others also see
    arms out for balance and a lolling head.
    Breathed-out smoke follows the mouth and grows with the number of drags drawn
    in one go. Cosmetic
    only: every machine adds up the sip/drag events it already receives, so there is
    no new network message, movement is untouched and nothing is saved. Sober again
    after a few minutes (the head rush within a minute).
  - `G` drops what is in your hand: an unlit cigarette, a smouldering butt, or a can
    (closed, open, or empty on its side). Dropped items stay on the ground for everyone,
    also for players who join later (at most 48; the oldest goes first).
  - A lit cigarette can't be put away: smoke it or flick it away with `G`.
  - `E` picks up what you look at (within 2 m): a dropped cigarette or can goes back in
    your pockets, with what was left in it. You carry one of each; a flicked butt stays
    where it is.
  - The HUD shows what the keys do right now, what `E` would do with what you look at,
    and why something can't be done ("No lighter.", "It's empty.").
- Interacting with the world: anything with an `Interactable` area can be used with `E`.
  The host checks it: the request comes from your own connection, the thing still
  exists, you are within reach (with some slack, as the host sees you 0.1 s late) and
  it is allowed right now. Picking up dropped items is the first such thing.
- Item networking: the host owns everyone's item state (`ItemHolder`). Your click is
  a request to the host, which checks it came from the item's owner and is allowed
  right now, then changes the state (replicated to all, also to late joiners) and
  announces the action so everyone plays the animation. Forged requests for someone
  else's items are refused and logged.
- Others see it in third person: arms with elbows reach the hand to the mouth (two-bone
  solve), the left hand brings the lighter under the cigarette tip, smoke comes from the
  mouth, the can tips to the lips. Items are drawn 1.4x life size so they read at 240p.
- Art from Blender: the street kit, buildings, kiosk, bench, the character, first-person
  arms, cigarette, lighter and beer can are Blender models (`.blend` → `.glb`), textured with small pixel textures and drawn
  with the game's retro materials (docs/ASSET_PIPELINE.md).
  `tools/export_assets.sh` validates and exports them; the rules (scale, names, `SOCKET_`
  markers, `M_` materials, triangle budgets) are in [docs/ASSET_PIPELINE.md](docs/ASSET_PIPELINE.md).

## Running

```bash
# Editor
/Applications/Godot.app/Contents/MacOS/Godot -e --path .

# Game
/Applications/Godot.app/Contents/MacOS/Godot --path .

# Two instances on one machine, skipping the menu
/Applications/Godot.app/Contents/MacOS/Godot --path . -- --host --name=Berk &
/Applications/Godot.app/Contents/MacOS/Godot --path . -- --join=127.0.0.1 --name=Cem &

# Single-process tests (menu, hosting, player controller); exit code 0 = pass
/Applications/Godot.app/Contents/MacOS/Godot --headless --path . res://tests/test_local.tscn
# One module only (menu, server, sync, animator, controller, items, interaction, rendering, assets; files in tests/local/)
/Applications/Godot.app/Contents/MacOS/Godot --headless --path . res://tests/test_local.tscn -- --only=items

# Dedicated server (no player of its own; see docs/DEDICATED_SERVER.md)
/Applications/Godot.app/Contents/MacOS/Godot --headless --path . -- --server

# Multi-instance connection test (5 real processes, about a minute)
tests/run_multiplayer_test.sh

# Voice chat over real connections: routing by distance, forgery, floods, leavers
# (listen + dedicated; IMPAIR=..., SERVER_BINARY=... modes), about a minute
tests/run_voice_test.sh

# Voice chat end to end: each process's real VoiceClient with a synthetic microphone,
# push-to-talk, open mic, mutes, 3D playback (SOAK=180 adds a memory soak), about 2 minutes
tests/run_voice_e2e_test.sh

# The whole suite: the local test and every network test here (about 9 minutes)
tests/run_all.sh

# Movement / animation sync test (3 real processes, about 20 s)
tests/run_sync_test.sh

# The same over bad connections: ~100 ms and ~200 ms round trip with jitter and 2% / 5%
# loss, and Wi-Fi-style bursts, through tests/udp_impair.py (about a minute)
tests/run_impairment_test.sh

# Smoking / drinking / dropping / picking up (4 real processes incl. a late joiner, about 40 s)
tests/run_social_test.sh

# 4 players over this machine's LAN address: everyone walking and smoking/drinking,
# a crash, a normal leave, a late join into the free slot, host closing (about 45 s)
tests/run_lan_test.sh

# A dedicated server with 4 players, a late joiner, a refused 5th, a clean stop (about 45 s)
tests/run_dedicated_test.sh

# Long run: a server with bots joining, leaving and crashing for N minutes, then checks for
# leaks (nodes, objects, memory) and errors; "docker" runs the Linux ARM64 export in a container
tests/soak_server.sh 60 docker

# Against the deployed server, over the internet: movement sync (also with IMPAIR=...),
# outages / crashes / restarts (disconnects everyone; needs SSH to the VPS), a long churn run
SERVER=92.5.57.199:7777 tests/run_sync_test.sh
tests/run_resilience_test.sh
tests/soak_server.sh 30 remote

# The server's container image as the VPS runs it: players join, docker stop closes cleanly
tools/build_server_image.sh && tests/run_container_test.sh

# The Linux x86_64 client in an x86_64 container: the launcher installs the real
# package from a local update server, the game joins a server on this Mac (slow: emulated)
tests/run_linux_test.sh

# Screenshots of the item animations, first and third person (opens a window)
/Applications/Godot.app/Contents/MacOS/Godot --always-on-top --path . res://tests/item_shots.tscn -- --out=/tmp/shots

# Screenshots of the character's poses: walk and run cycles, jump, holding, hand to mouth
/Applications/Godot.app/Contents/MacOS/Godot --always-on-top --resolution 480x540 --path . res://tests/pose_shots.tscn -- --out=/tmp/poses

# Screenshots of the street from six places (also prints draw calls per view)
/Applications/Godot.app/Contents/MacOS/Godot --always-on-top --path . res://tests/street_shots.tscn -- --out=/tmp/street
```

The screenshot scenes need their window visible: macOS stops drawing a covered window
and the capture then waits forever, hence `--always-on-top`.

Command-line options (after `--`): `--host`, `--join=ADDRESS`, `--port=PORT` (default 7777),
`--name=NAME`, `--quit-after-seconds=N`, `--server` (dedicated server; its options are in
[docs/DEDICATED_SERVER.md](docs/DEDICATED_SERVER.md)).

## Releasing

Players get the game through the launcher (`launcher/`), which installs and
updates signed packages from the update server: see
[docs/UPDATE_SYSTEM.md](docs/UPDATE_SYSTEM.md), [docs/UPDATE_SERVER.md](docs/UPDATE_SERVER.md)
and `tools/release/`. The scripts below make plain zips to hand over by hand.

```bash
tools/export_release.sh           # build/TheOldDays-<version>-windows-x86_64.zip
tools/export_release.sh --macos   # also build/TheOldDays-<version>-macos.zip (Apple Silicon)
tools/export_release.sh --linux   # also build/TheOldDays-<version>-linux-x86_64.tar.gz
tools/export_server.sh            # build/server/olddays-server.arm64 (Linux ARM64 dedicated server)
```

- Needs the Godot 4.7.2 export templates (Editor > Manage Export Templates).
- Presets are in `export_presets.cfg`. Windows: x86_64, release, game data embedded in
  the .exe (one file), unsigned, so SmartScreen warns once. macOS: arm64 only (Apple Silicon), ad-hoc
  signed, not notarized, so Gatekeeper needs "Open Anyway" once.
- `tests/`, `tools/`, `build/` and Markdown files are left out of the builds.
- Bump `config/version` in `project.godot` for every build you send out (and the two
  macOS version fields in `export_presets.cfg` to the same). It is what players see; it
  does not decide who can play together.
- Bump `const PROTOCOL_VERSION` in `game/network/network.gd` when old and new builds can't
  play together (RPCs, replicated nodes, packet formats; the list is in
  [docs/NETWORKING.md](docs/NETWORKING.md), "Versions"). Players with another protocol are
  refused with a message telling them to update, and the dedicated server has to be
  redeployed with that release ([docs/DEDICATED_SERVER.md](docs/DEDICATED_SERVER.md)).

## Networking notes

- UDP port 7777 by default. The host's screen shows its LAN address(es) in the top-left
  corner. The host's firewall must allow the game (Windows asks on first host).
- Over the internet: the host forwards UDP 7777 on their router, or everyone uses a
  private-network app (Tailscale / ZeroTier), which also works behind CGNAT. Details
  for players in `docs/PLAYING.md`.
- Bandwidth: measured ~13.7 KB/s up and ~12.3 KB/s down at a listen host with 4 players
  walking and smoking (ENet's own counters, 2026-12-08; the older "7 KB/s" was averaged
  over a run that was mostly waiting). Dedicated server figures: docs/DEDICATED_SERVER.md.
- Voice chat uses the same connection and port (its own ENet channel); each talker costs
  ~3 KB/s up, and each listener in range ~3 KB/s down (docs/VOICE.md).
- Join addresses may be IPv4, IPv6 or host names (ENet resolves them). IPv6 play over
  the internet would avoid CGNAT, but is untested.
- ENet code lives only in the "Transport" section of `game/network/network.gd`,
  so Steam networking or a relay can replace it later.
- Who owns what, what is replicated and how to make a new thing networked:
  [docs/NETWORKING.md](docs/NETWORKING.md). How the code is organised:
  [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

Tuning (Player scene / script, inspector): `walk_speed`, `sprint_speed`, `jump_velocity`,
acceleration, `eye_height`, `view_bob_amount`. Look speed: `LOOK_RADIANS_PER_PIXEL` in
`game/player/player_input.gd`, times the player's sensitivity setting.
Items: counts, durations, number key and texts in each item's `.tres`
(`game/items/cigarette/cigarette.tres`, `beer/beer.tres`, `lighter/lighter.tres`);
timing inside an animation (flame on, ember catches, hand lowers) and how the item sits
in the hand at the top of its model script (`cigarette_model.gd`, ...); the shared
first-person hand poses in `game/items/item_model.gd`; third-person hand targets in
`game/player/player_animator.gd`.

Adding an item: a folder `game/items/<item>/` with a model scene whose root script
extends `ItemModel` (with `Marker3D`s for the points other code aims at, like `Tip`),
an `ItemDefinition` `.tres` (subclass it for items with rules or state, like
`CigaretteDefinition`), an entry in `game/items/item_catalog.tres`, and, to start with
it, an entry in `starting_items` on the Player scene's `Items` node. Number keys
`item_slot_1`... map to `slot`.

Making something usable: give the object a child `Interactable` (an `Area3D` with a
collision shape) and three methods on the object: `interaction_prompt(player)` (what `E`
does, e.g. "Pick up the beer"), `interaction_check(player)` ("" or why not) and
`interact(player)` (host only; change host-owned, replicated state there). See
`game/items/dropped_item.gd`.

## Layout

| Path | Contents |
|---|---|
| `game/` | The game, one folder per feature; each scene sits next to its script |
| `game/core/` | App root (`main.tscn`): low-res 3D viewport + UI layer, menu/world switching, Esc menu; `Settings` autoload (saved preferences); `RenderProfile` (how the game looks on screen) |
| `game/network/` | `Network` autoload (sessions, roster), `PlayerSpawner`, `MovementReplicator` (inputs up, snapshots down), `ServerInputQueue`, `PlayerSync` (snapshot interpolation), `RateLimiter` |
| `game/server/` | `DedicatedServer`: configuration, frame pacing, metrics and stop file of the headless dedicated server |
| `game/persistence/` | Saving between sessions: `PlayerIdentity` (this machine's id and secret), `SaveStore` (the host's JSON save), `PersistenceService` (in the World: identify, restore, autosave); see docs/PERSISTENCE.md |
| `game/player/` | Player (CharacterBody3D): character model, first-person hands, items, sync; `PlayerInput` (the only reader of keys and mouse for gameplay: intent, mouse capture); `PlayerAnimator` (poses the skeleton) |
| `game/items/` | `ItemDefinition` (an item's rules, one `.tres` each) + `ItemCatalog`; `ItemHolder` (host-validated carried items and actions); `ItemModel` (base of item scenes); `FirstPersonItems` / `ThirdPersonItems` (from `HeldItemPresenter`); `DroppedItem` + spawner |
| `game/items/<item>/` | One folder per item: definition (`.tres` + script), model scene + script; cigarette (and breathed-out smoke), beer, lighter |
| `game/interaction/` | `Interactable` (area on a world object), `InteractionService` (in the World: host-side checks), `Interactor` (local: aiming, prompt, `E`); `InteractionController` (local item keys and their hints) |
| `game/world/` | The level (`world.tscn`); `ApartmentBlock` and `KitRow` (buildings and rows of street pieces from kit modules, merged by `KitAssembly`); `GreyboxBlock` |
| `game/voice/` | Proximity voice chat: `VoiceService` (in the World: server routing by distance, RPCs; all a dedicated server has), `VoiceClient` (clients and the listen host: microphone, mute, per-player volume, chat commands), `VoiceCapture` (mic → Opus), `VoiceSpeaker` (one 3D voice per remote player, jitter buffer), `VoiceConfig` (every tunable), `VoicePacket` (wire format); see docs/VOICE.md |
| `addons/twovoip/` | TwoVoIP 7.0.2 GDExtension (Opus codec, MIT), macOS and Windows libraries only; left out of the server build |
| `game/chat/` | Text chat and slash commands: `ChatService` (in the World: dispatcher, server checks, RPCs), `ChatCommandRegistry` + `ChatCommand` (add a command without touching the chat), `ChatMessage`, `ChatBox` (UI); see docs/CHAT.md |
| `game/ui/` | Host / Join menu and Esc menu (UI only, emit signals), in-game HUD (follows the local player), shared `menu_theme.tres` |
| `game/audio/` | Audio bus layout (`Master` ← World, Voice, Music, Ambience, UI) and `AudioBuses` names; voices play on `Voice` |
| `shaders/` | `retro_world` (level surfaces), `retro_model` (UV-mapped models), `retro.gdshaderinc` (shared: vertex snap), `retro_screen` (dither / colour depth) |
| `assets/source/` | Blender sources (`blender/<category>/`) and pipeline scripts; ignored by Godot |
| `assets/models/` | Exported `.glb` models |
| `assets/materials/`, `assets/textures/` | Game materials (`M_*.tres` matched to Blender materials by name) and textures; also the greybox ground and smoke textures |
| `assets/import/` | `model_post_import.gd`: maps materials and markers on every model import |
| `tools/` | `export_assets.sh` (Blender → game), placeholder texture generator, `export_release.sh`, `export_server.sh` |
| `docs/` | `PLAYING.md`: the guide for players (shipped with the build); `ARCHITECTURE.md`: how the code fits together; `NETWORKING.md`: authority and replication; `DEDICATED_SERVER.md`: the headless server; `PERSISTENCE.md`: what is saved and how far to trust it; `ASSET_PIPELINE.md`: making models; `KNOWN_ISSUES.md` |
| `tests/` | Single-process tests, multi-instance network / sync / social tests, screenshot scenes (items, character poses, street) |

Building the level: an `ApartmentBlock` node is a whole building. Its letters say what each
3 m bay is (`front_ground = "SEW"`: shop, entrance, window; `front_upper = "WTB"`: window,
stairwell, balcony; see the script), plus `upper_storeys` and `plaster_color`. A `KitRow`
repeats street pieces (road, sidewalk, wall) along a line. Both merge their modules into one
mesh and one collision body and rebuild in the editor as you change them. Other street
furniture (kiosk, benches, bollards, lamps) is placed straight from its `.glb`.

`GreyboxBlock` (`game/world/greybox_block.gd`) is a tool script for blockouts: set `size`
and `material` in the inspector and it builds the mesh and collision, also in the editor.
The level keeps it only for the ground and the movement test area.
