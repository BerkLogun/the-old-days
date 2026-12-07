# The Old Days: proof of concept report (v0.1.0)

A first-person hangout for 2 to 4 friends: walk around an old neighbourhood,
smoke a cigarette, have a beer, each at your own pace. Godot 4.7.2 (GDScript,
Compatibility renderer), ENet multiplayer, low-resolution PS1-style look.
All five planned milestones are done and tested on macOS; the Windows build
exists but has not been run on a Windows PC yet.

![Main menu](screenshots/01_menu.png)

## What you can do

- **Host or join** from the menu (name, host IP, port). Up to 4 players. The host
  sees the address friends on the same network should type (top-left corner).
- **Walk around**: WASD, Shift to run, Space to jump, gravity and collision, a small
  walking bob. A greybox street with apartment blocks, sidewalks, a kiosk, benches,
  a low wall and a ramp to a platform.
- **Smoke**: `1` takes the cigarette out. Left click lights it (the lighter comes up,
  the flame reaches the tip, the ember catches), then each click is a drag (hand to
  mouth, ember glows, smoke breathed out). It burns down over 10 drags and smokes
  from the tip while lit. `G` flicks the butt away.
- **Drink**: `2` takes the beer out. Click opens it (tab flips), then sips (6 per can).
- **Drop** anything with `G`: it falls and stays on the ground for everyone,
  including players who join later.
- Everyone has their own cigarette, lighter and beer; nothing is a group activity.
- The bottom of the screen always says what the keys do right now, and why
  something can't be done ("No lighter.", "It's empty.").

![A session: you with an open beer, Alice taking a drag](screenshots/02_overview.png)

![Along the sidewalk: Alice drinking](screenshots/03_street.png)

## Your own view

| Lighting | Breathing out | Drinking |
|---|---|---|
| ![](screenshots/04_fp_lighting.png) | ![](screenshots/05_fp_exhale.png) | ![](screenshots/06_fp_sip.png) |

## What your friends see

The character has arms with elbows; a two-bone solve brings the hand to the mouth.
While lighting, the left hand holds the flame under the cigarette tip. Items are
drawn 1.4x life size so they read at 240p.

| Lighting, at normal distance | Lighting, close | A drag | A sip |
|---|---|---|---|
| ![](screenshots/07_tp_lighting.png) | ![](screenshots/08_tp_close_lighting.png) | ![](screenshots/09_tp_close_drag.png) | ![](screenshots/10_tp_close_sip.png) |

Dropped items (unlit cigarette, smouldering butt, closed / open / empty can):

![Dropped items](screenshots/11_dropped.png)

## How it works

- **Host-authoritative sessions.** The host owns the player list: it checks the game
  version and free slots, gives every player their network id, spawns and removes
  players for everyone, and tells people why they were refused or dropped
  ("The game is full", "Version mismatch: ...", "The host closed the game.").
- **Movement**: each player moves their own character and sends position, facing,
  head pitch and grounded state 20 times a second. Everyone else draws them 100 ms
  in the past, blending between updates, so they move smoothly.
- **Items**: the host owns everyone's item state. A click is a request; the host
  checks it came from the owner and is allowed right now, changes the state
  (replicated to all, also to late joiners) and announces the action so everyone
  plays the same animation. Forged requests for someone else's items are refused.
- **Look**: the 3D view renders at ~240 lines and is upscaled with nearest
  filtering, with 15-bit colour, ordered dithering and fog. PS1 vertex wobble exists
  but is off (a shader global turns it on).
- **Bandwidth**: about 7 KB/s each way at the host with 4 players walking and smoking.

## Testing

Everything below runs from the command line and was green on the final run:

| Test | What it covers | Result |
|---|---|---|
| `tests/test_local.tscn` | Menu validation, menu/world round trip, hosting on a busy port, player controller (gravity, walk, sprint, jump, walls, curbs, ramp), interpolation maths, animation states, arm poses, every item rule and timing, dropped items, LAN address display | 123 checks pass |
| `tests/run_multiplayer_test.sh` | 5 processes: joins, late join, a 5th player refused as full, wrong version refused, leave, crash, host closing | pass |
| `tests/run_sync_test.sh` | Movement, facing, head pitch and animation as seen by others: smooth, no jumps, ends within 5 cm of the true position | pass |
| `tests/run_social_test.sh` | 4 processes: every machine sees the same smoking/drinking actions in order and the same final state; forged requests refused; a late joiner gets dropped items already on the ground | pass (3 of 3 runs) |
| `tests/run_lan_test.sh` | 4 players joining via the LAN address, all walking and smoking/drinking; a crash (dropped after ~7 s), a normal leave, a late join into the free slot, the host closing | pass |
| Exported builds | The exported macOS app hosted; the Windows build's game data and the dev build joined it over the LAN address | worked, no errors |
| `tests/item_shots.tscn` | Real mouse/keyboard input through the window; the screenshots in this report | input works |

## Builds

`tools/export_release.sh --macos` produces:

- `TheOldDays-0.1.0-windows-x86_64.zip`: one `TheOldDays.exe` and "How to play.txt"
- `TheOldDays-0.1.0-macos.zip`: the app for Apple Silicon and Intel Macs

Both are unsigned (ad-hoc signed on macOS), so Windows SmartScreen and macOS
Gatekeeper warn once; [PLAYING.md](PLAYING.md) tells players how to get past that,
how to play on a LAN, how to forward the port, how to recognise CGNAT, and how to use
Tailscale / ZeroTier when port forwarding is not possible.

## Not tested yet

1. **Windows itself.** The .exe is a valid 64-bit Windows program with exactly the
   tested game data, but launching it, graphics drivers (older Intel GPUs are the
   usual trouble), the firewall prompt and SmartScreen have not been tried on a PC.
2. **Two real computers.** All test players ran on one Mac.
3. **Internet play** through port forwarding, Tailscale or IPv6.

## Known problems and open questions

- One item in hand at a time; should cigarette and beer be held together?
- Dropped items can't be picked up, and nothing restocks: after one cigarette and
  one beer there is nothing left to use.
- First-person hands and items can poke into walls when standing against one.
- No sound yet (lighter, can, footsteps).
- Animations are placeholder quality: the first-person forearm is a plain block, and
  drinking covers much of the view.
- A dropped item lands a few centimetres from where its owner saw their hand (the host
  sees other players 0.1 s in the past).
- No in-game mouse sensitivity setting.
- Art is greybox: boxes, generated textures, no characters beyond blocks.
