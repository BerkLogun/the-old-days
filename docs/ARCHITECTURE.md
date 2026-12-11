# Architecture

How the code of The Old Days fits together, and where new things go. Written
at the end of the v0.2 refactor; keep it true when the shape of the code
changes. Networking has its own page: [NETWORKING.md](NETWORKING.md). Models
and textures: [ASSET_PIPELINE.md](ASSET_PIPELINE.md).

## Principles

- **Feature folders.** `game/<feature>/` holds the scenes and scripts of one
  feature side by side (`player/`, `items/`, `interaction/`, `world/`, `ui/`,
  `network/`, `server/`, `audio/`, `chat/`, `voice/`, `persistence/`, `core/`). An item gets its own folder under `items/`.
- **Rules apart from looks.** Code that decides (may I light this? is that
  within reach?) never draws or plays anything; code that shows things only
  listens. `ItemHolder` decides, `HeldItemPresenter` and the item models show.
  The same split makes the network simple: decisions run on the host, looks
  run everywhere from replicated state.
- **Data over code.** An item is a `.tres` (`ItemDefinition`), the look of
  the screen is a `.tres` (`RenderProfile`), a building is letters on an
  `ApartmentBlock`. New content should rarely need new code.
- **Two autoloads, no more.** `Network` (the session) and `Settings` (saved
  preferences). Everything else is found through the scene: the World is in
  the `world` group, players are under `World/Players`, the services are
  World children (`Chat`, `Voice`, `Persistence`).
- **No framework before a second user.** There is no general entity system,
  event bus or networking layer. A pattern becomes shared code when the
  second thing needs it (the `Interactable` contract waited for picking up
  dropped items).

## The scene tree at run time

```
root
├── Network (autoload)             session, roster, transport (ENet)
├── Settings (autoload)            mouse, volume, voice; user://settings.cfg
└── Main                           game/core/main.gd: menus, world, Esc menu
    ├── RetroScreen / GameViewport  ~240p 3D view, upscaled (RenderProfile)
    │   └── World                   game/world/world.tscn
    │       ├── Street, Park, …     the level (KitAssembly nodes, props)
    │       ├── SpawnPoints
    │       ├── Players             PlayerSpawner puts players here
    │       ├── DroppedItems        DroppedItemSpawner puts dropped items here
    │       ├── InteractionService
    │       ├── MovementReplicator
    │       ├── Chat                ChatService: text chat and slash commands
    │       ├── Voice               VoiceService: routes voice packets by distance
    │       └── Persistence         PersistenceService: identities, the host's save
    └── UI (CanvasLayer, full resolution)
        ├── Hud                     follows the local player
        ├── ChatBox                 bottom-left chat, bound to World/Chat
        ├── MainMenu                only outside a session (and while connecting)
        ├── PauseMenu               only while Esc menu is open
        └── MapView                 only while the map (M) is open; World.get_map_info()
                                    (a generated map's minimap, docs/mapgen/DESIGN.md)
```

`Main` owns the switching: main menu ⇄ world, the Esc menu, the HUD. It is the
only code that reacts to `Network.session_started / session_ended`.

On a dedicated server (`--server`, docs/DEDICATED_SERVER.md) the tree is the
same except that Main also has a `DedicatedServer` child, the UI layer stays
empty and nothing is drawn. The World keeps its path: RPCs and synchronizers
address nodes by path, so it must match the clients'.

## The player

One scene (`game/player/player.tscn`) for everyone. On the machine that owns
it (its multiplayer authority) it is the local player; everywhere else it is a
remote one, and the local-only parts free themselves in `_ready`.

| Node | Local player | Remote players |
|---|---|---|
| `Player` (CharacterBody3D) | turns intent into numbered `MoveInput`s, predicts (`_step`), sends them, reconciles with the server; camera | server: simulates the owner's inputs (`_step`, `ServerInputQueue`); clients: follows `PlayerSync`, measures its speed |
| `PlayerInput` | reads keys and mouse, owns mouse capture | freed |
| `PlayerSync` | unused | buffers snapshots, draws them ~100 ms in the past (more on a jittery connection) |
| `VisualRoot` (`PlayerAnimator`) | hidden (first person) | poses the skeleton from movement |
| `Items` (`ItemHolder`) | host-owned state of what they carry | same |
| `FirstPersonItems` | hands and items in your view | freed |
| `ThirdPersonItems` | freed | hands and items on the body |
| `InteractionController` | item keys → item requests, key hints | freed |
| `Interactor` | crosshair target, prompt, interact key | freed |

The Player tells the World when it is the local one
(`World.set_local_player`); `Main` passes that on to the HUD.

Movement goes through `World/MovementReplicator` (one node, same path
everywhere): clients' input batches up, one combined snapshot per client
down. The server's `Player` is the real one; a client's own player is a
prediction of it, and other players are drawn from snapshots. On a listen
host, other players' bodies are simulated where the server says, while
their `VisualRoot` and name plate are drawn through `PlayerSync` like on
clients (so a burst of late inputs doesn't show as a stutter).

## Input

- Every key is an InputMap action (project settings). Nothing checks a key
  code; hints get the key's name from the InputMap (`PlayerInput.key_label`),
  so rebinding later is a settings screen, not a code change.
- **`PlayerInput` is the only gameplay code that reads input.** It turns it
  into intent: `get_move()`, `is_sprinting()`, `is_jump_pressed()`,
  `take_look()` (radians, sensitivity applied), and `action_pressed(action)`
  for one-off actions (use, drop, interact, item slots). The Player,
  `InteractionController` and `Interactor` act on that intent. A seat or a
  vehicle can later switch `PlayerInput` off and feed its own intent.
- **Ownership.** Menus are UI and use Godot's GUI input. While no menu is open
  the local `PlayerInput` owns the mouse: the first click captures it and does
  nothing else. `Main` switches the player's input off while the Esc menu is
  open (`PlayerInput.enabled`), which also frees the mouse; Resume captures it
  again. The chat works the same way: Enter (`open_chat`) opens it, `Main`
  switches the player's input off until it closes (Enter sends, Esc cancels
  without opening the Esc menu). Looking and item actions need the captured mouse; walking only needs
  the input to be on.
- Tests drive the same paths: key presses through `Input.action_press`, looks
  through `Player.set_look`, actions through `InteractionController.perform`
  and `Interactor.interact`.

## UI

- UI scenes contain no gameplay rules. `MainMenu` and `PauseMenu` validate
  their fields and emit requests (`host_requested`, `leave_requested`…);
  `Main` acts on them. `PauseMenu` edits `Settings` directly: they are
  preferences, not game state.
- The HUD only listens. `Hud.bind_player(player)` connects to the local
  player's `PlayerInput.looking_changed`, `InteractionController.hint_changed
  / refused` and `Interactor.prompt_changed / refused`. Gameplay code never
  looks the HUD up.
- Menus share `game/ui/menu_theme.tres` (panel and button styles).

## Items

An item is an `ItemDefinition` resource (rules, counts, texts, its key slot)
plus a model scene whose root extends `ItemModel` (looks and animations).
`ItemHolder` is generic: carrying, equipping, the busy lock, host checks,
replication. Item-specific rules go in a definition subclass
(`CigaretteDefinition`). Adding an item: README, "Adding an item".

## Interacting with the world

Anything usable gets a child `Interactable` (an `Area3D` on layer 4) and three
methods on its owner: `interaction_prompt`, `interaction_check`, `interact`.
The local `Interactor` aims at it; the World's `InteractionService` checks the
request on the host and calls `interact` there. Dropped items are the first
user. Doors, seats and switches will be the next, and bring the world-object
snapshot for late joiners (see NETWORKING.md).

## The world

`world.tscn` is the level. Buildings are `ApartmentBlock` nodes and repeated
street pieces are `KitRow` nodes; both are `KitAssembly`s, which merge their
Blender modules into one mesh per material and one collision body, in the
game and in the editor. Props are placed straight from their `.glb`.
`GreyboxBlock` stays for blockouts and the movement test area.

## Rendering

The 3D view renders at about 240p in a SubViewport and is upscaled with
nearest filtering; the screen shader adds 15-bit colour and dither. All of it
is set by one `RenderProfile` resource. World surfaces use `retro_world`
(textures projected by world size), models use `retro_model` (their own UVs);
both include `shaders/retro.gdshaderinc` (vertex snap). Sky, light and fog are
in `game/world/afternoon_environment.tres`.

## Audio

The only sounds so far are players' voices (proximity voice chat,
docs/VOICE.md); the structure is ready for the rest.

- **Buses** (`game/audio/bus_layout.tres`, names in `AudioBuses`):
  `Master` ← `World` (footsteps, lighter, cans, doors, engines), `Voice`
  (proximity voice chat), `Music` (radios), `Ambience` (street, wind), `UI`.
  The volume setting acts on `Master`; per-bus sliders can follow.
- **Who plays sounds: presentation only.** Item models play their own sounds
  in their animations (the lighter's click where the flame appears, the can's
  hiss on opening); `PlayerAnimator` plays footsteps on its stride phase;
  world props play their own. Rules code (`ItemHolder`, `InteractionService`,
  `Network`) never plays a sound. Because presentation runs on every machine
  from replicated state and events, everyone hears the same thing without
  any audio networking.
- Positional sounds are `AudioStreamPlayer3D` nodes placed under the thing
  that makes them (on markers where there is one), on the `World` bus.
- **Voice chat:** a `VoiceSpeaker` (`AudioStreamPlayer3D`) per remote player
  on the `Voice` bus at the character's `Mouth` socket (also used for
  breathed-out smoke), fed with Opus packets that the server routes to the
  players in range over their own unreliable ENet channel (`World/Voice`).
  No change to the player controller or the session code; see docs/VOICE.md.
- Sound files will go in `assets/audio/<category>/`.

## Chat

`World/Chat` (`ChatService`) is the chat on every machine; `ChatBox` (UI)
only calls `submit` and draws `message_added`. Lines starting with `/` are
commands from a `ChatCommandRegistry` that any system can add to without
touching the chat. The server takes the sender from the connection.
Details, and how to add a command: [CHAT.md](CHAT.md).

## Settings

`Settings` (autoload, `game/core/settings.gd`) holds the player's
preferences, loads `user://settings.cfg` on start (every value is validated;
a bad one falls back to its default) and saves it when the Esc menu closes:

| Setting | Range (default) |
|---|---|
| `mouse_sensitivity` | multiplier 0.2–3 (1) |
| `master_volume` | 0–1 (1) |
| `voice_enabled` | on / off (on) |
| `voice_mode` | push-to-talk / open mic (push-to-talk) |
| `push_to_talk_keycode` | any key (V), the only rebindable key |
| `voice_input_device` | an AudioServer device name ("Default"); a missing device falls back to the default without losing the choice |
| `voice_volume` | 0–1 (1) |
| `mic_gain` | 0–2 (1) |
| `voice_activation_sensitivity` | 0–1 (0.6), the open-mic threshold |

 It emits `changed`. Readers use
the values directly (`PlayerInput` reads the sensitivity on every mouse
motion). Tests point `Settings.path` at a test file. Only preferences go here;
game state does not (that is the host's save, PERSISTENCE.md).

## Persistence

Since 0.8.0 the host keeps players and the ground between
sessions; details, the file format and the trust model in
[PERSISTENCE.md](PERSISTENCE.md). All of it is in `game/persistence/`:

| Part | Does | Doesn't |
|---|---|---|
| `PlayerIdentity` | this machine's id and secret (`user://identity.cfg`), the validators the server runs on what clients send, the secret's hash | network or storage beyond its own file |
| `SaveStore` | the host's JSON file: claims (new, returning, wrong secret), per-identity state (a record only once a new player is first saved, from a budget; players in the game never evicted), world state, saves through a temp file with a backup it falls back to (PERSISTENCE.md, "Where the save lives"), corrupt files, skipped records and newer files | know what a state contains; it stores opaque Dictionaries |
| `PersistenceService` (`World/Persistence`) | the two RPCs, the host's checks, binding players to identities, when to save (leaving, autosave, `save_all`), putting the ground back | decide what a player or item state is |

The state itself comes from the objects that own it, through one pair of
methods: `get_state() -> Dictionary` (plain, JSON-safe data) and
`apply_state(Dictionary)` (host only, checks everything as if hand-edited):
`Player` (position, yaw, pitch, items; `restore_pose` also runs on the
owner), `ItemHolder` (pockets) and `DroppedItemSpawner` (the ground). No
gameplay code talks to storage, and `SaveStore` doesn't know a player from a
can. The same pair is the plan for static world objects (a door, a switch):
a stable `persist_id`, `get_state` / `apply_state`, used both by the save and
to bring late joiners up to date (NETWORKING.md), built with the first such
object. `Main` decides where saves go and turns persistence off in tests
(`Main.persistence_settings`), and calls `save_all()` before it closes a
hosted session.

## Tests

| What | How |
|---|---|
| Menu, settings, dedicated-server config, Esc menu, HUD binding, controller, items, interaction, chat (core, box, keys), voice, animator, sync maths, rendering, assets, persistence | `tests/test_local.tscn` (one process; modules in `tests/local/`) |
| Joining, leaving, crashes, full game | `tests/run_multiplayer_test.sh` |
| Version handshake: parser, joins with other game versions and protocols | `tests/test_local.tscn -- --only=handshake` |
| Movement, look and animation as others see it | `tests/run_sync_test.sh` |
| Smoking, drinking, dropping, picking up, late join | `tests/run_social_test.sh` |
| Chat on a listen host and a dedicated server: delivery, order, names, forging, commands, leaving mid-chat | `tests/run_chat_test.sh` |
| 4 players over the LAN address | `tests/run_lan_test.sh` |
| Dedicated server: 4 players, full server, clean stop | `tests/run_dedicated_test.sh` |
| Persistence: identities, the host's checks, saving, restoring, files that can't be used | `tests/test_local.tscn -- --only=persistence` (and `persistence_store`) |
| A returning player restored after a real server restart; a new one starts fresh | `tests/run_persistence_test.sh` |
| Everything above | `tests/run_all.sh` |

The screenshot scenes (`item_shots`, `pose_shots`, `street_shots`) are for
looking, not pass/fail. The sync test's walkers walk 17 m from the spawn
points towards the street; keep that route clear of scenery.
