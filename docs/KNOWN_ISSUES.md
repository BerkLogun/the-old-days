# Known issues and limitations

Kept up to date during the v0.2 architecture refactor. Each entry says where it
will be dealt with, or why it is accepted.

## Open

- **0.5.0 and 0.6.0 can't play together, and the VPS still runs 0.5.0.**
  0.6.0 added the network protocol number to the join handshake (protocol 2;
  0.5.0 counts as 1). Until the server is redeployed with a 0.6.0 image,
  0.6.0 players are refused by it with 0.5.0's message ("Version mismatch:
  host has 0.5.0, you have 0.6.0+proto.2."), which doesn't say who has to
  update. Publish the 0.6.0 client release and redeploy the server together
  (docs/DEDICATED_SERVER.md, "Same protocol everywhere"). From 0.6.0 on the
  messages say which side is behind.
- **Bumping `PROTOCOL_VERSION` is a manual decision.** Nothing detects that a
  change touched an RPC, a replicated node or a packet format; forget the
  bump and old and new builds join each other and then misbehave (Godot drops
  RPCs whose node checksum differs, with errors in the log only). The list of
  what needs a bump is in docs/NETWORKING.md, "Versions".
- **The RPCs of `network.gd` are frozen.** Adding, removing or renaming one,
  or changing its arguments, makes older clients time out ("Lost connection to
  the host.") instead of being told to update. New session messages go on
  another node.
- **A server can't tell which game versions it works with, only the
  protocol.** The game version a client reports is logged and not checked
  (it is the client's own claim). A fix that changes behaviour without
  changing the protocol is not enforced on anyone.
- **Server upload grows with the square of the player count.** Every player
  gets every other moving player in each snapshot (14 bytes each, 20 a
  second): 7.4 KB/s at 4 players, 311 KB/s at 32 (measured on the VPS, Phase
  8). Fine for one street; a bigger world would send only nearby players
  (`MovementReplicator._recipients`).
- **A release-build server logs "Attempt to disconnect a nonexistent
  connection" when it stops** (one line per node the multiplayer API had
  cached, `Signal: 'tree_exited', callable: ''`). Godot 4.7.2's release
  template only; the debug template and the editor are silent. It comes after
  the players have been told and the session is closed, and the exit code is
  0; harmless. `tests/run_container_test.sh` lets exactly this line through
  after "leaving the session" and fails on anything else.

- **On a very poor connection others can pause and catch up.** Around 330 ms
  round trip with 5 % loss, a lost snapshot followed by a late one leaves a
  watcher with nothing newer to draw: the player stops for a moment, then
  jumps up to ~0.5 m (0-3 times in 12 s in the Phase 7 tests). The drawing
  delay grows after such a gap, not before. Fixes would be a longer base
  delay for everyone, or continuing the player's last motion briefly
  (extrapolation) until the late snapshot arrives. Your own movement is
  unaffected.

- **No automatic reconnect.** After a lost connection, a server restart or a
  redeploy, players are back in the menu and join again by hand. A redeploy
  disconnects everyone (Coolify can't do rolling updates with a fixed host
  port).

- **A crashed player is sometimes dropped late (~15 s instead of ~8 s).**
  Seen once in about 15 LAN test runs (its limit is 12 s, so that run fails).
  ENet checks for a timeout only when an unacknowledged packet is due to be
  resent, and the wait between resends doubles up to 32 round trips, so the
  check after the 8 s limit can come seconds late. Lowering that to 8 gave
  6-8 s in 6 runs, but it changes resending for every connection and its
  effect on lossy internet links is unmeasured, so it was not kept. Better
  fix, when it matters: the host drops a player whose movement updates (20 a
  second) stop for a few seconds.
- **The sync test's smoothness check is flaky under sustained load.** When
  run after other network tests (as in `tests/run_all.sh`), one player
  sometimes gets another's movement updates in 0.2-0.3 s bursts and the
  "jumpy" / "choppy" checks fail. Same rate before and after B3 when run
  alternately (B2 1 in 4, B3 2 in 4); on its own it nearly always passes.
  Probably several headless games competing for the CPU on one machine;
  not yet confirmed. Rerun `tests/run_sync_test.sh` on its own before
  suspecting a regression, and check the walkers' route is clear (B7's
  failure was a wall in their way, not load). Not looked at further in v0.2.
- **Others are drawn in the past.** Movement is server-authoritative with
  client prediction (NETWORKING.md), so your own movement is immediate, but
  other players are drawn about 0.1 s behind the server (more on a jittery or
  bursty connection, up to +0.4 s), and the server sees a player's inputs half
  a round trip plus its jitter buffer late. Nothing compensates for that yet
  (no lag compensation, by design for now): host-validated interactions keep
  a 1 m allowance instead.
- **Positions travel as 16-bit centimetres,** so a level must fit within
  +-327 m of the origin (today: 64 m). A bigger world needs a different
  scale or relative positions (the snapshot format in movement_replicator.gd).
- **A player who stops can look a little short of where they stopped** for
  up to a second, if the last 4 snapshots with their movement were all lost:
  unchanged players are left out of snapshots until the next full one.
- **No limit on packet size below ENet's own (32 MB).** Godot doesn't expose
  ENet's maximum packet size; the server refuses malformed inputs and item
  states whole and rate-limits requests, but a client can still send large
  packets. Revisit if the server is ever public.
- **A "lag switch" works a little.** A client that holds back its inputs and
  then sends them all freezes, then hurries for up to 0.75 s to where it
  would have been. It never gets further than real time allows. Accepted.
- **Collisions between players are predicted with stale positions.** Your
  machine predicts your movement against where it draws the others (in the
  past); when you bump into someone moving, the server may disagree and your
  view is corrected (eased over ~0.1 s). Rare in a walking game.
- **Interactions: the host checks distance, not line of sight.** A modified
  client could pick something up through a wall within 3.4 m (reach, the
  item's size and the lag allowance). Accepted for a game among friends; add
  a host-side ray when something valuable becomes interactable.
- **Pockets hold one of each item.** Picking up a second cigarette or beer is
  refused ("You already have one."). Lifting this needs stacks or an
  inventory, which is out of scope for v0.2.
- **No world-object snapshot for late joiners yet.** Planned for B3 as a
  shared get_state/apply_state contract, but the world has no stateful static
  object yet (dropped items are spawned, and the spawner already brings late
  joiners up to date). Build it with the first door, seat or switch, so its
  first user tests it.
- **Asset scripts overwrite hand edits.** The three props are built by Python
  scripts next to their `.blend`; running a script again replaces the `.blend`
  and its texture. Fine while all art is scripted; once someone edits a
  `.blend` by hand, its script is retired (docs/ASSET_PIPELINE.md).
- **Nodes added in wrapper scenes hang off Blender part names.** The
  cigarette's tip smoke sits under `Body/Ember`, the lighter's light under
  `Flame`. Renaming those parts in Blender detaches them (Godot warns on load;
  the item tests fail). Part names are part of the contract.
- **Prop and character textures have no mipmaps,** so small text (the can's
  label) shimmers a little at a distance. Matches the PS1 look. The street
  kit's textures got mipmaps in B7: without them whole facades turned into
  flickering noise at 20 m.
- **Buildings are shells.** No interiors and no roofs (the flat roofs are open,
  which can't be seen from the street or the test platform); windows, doors
  and shop fronts are pictures. Going inside needs interior modules and doors,
  which need the world-object snapshot below.
- **The ground and the movement test area are still greybox.** The lot south
  of the street is one flat dirt block; the ramp, platform and steps stay as
  blocks to test movement. A ground and terrain pass comes with the next level
  work; the test area can move out of the level then.
- **The street is a closed piece.** The road ends at a railing wall at both
  ends, with a building beyond each wall as a backdrop (it can't be reached).
  Buildings all come from one kit, so they differ by paint colour, shops and
  window and balcony variants; more modules (other window types, roof tanks,
  a corner shop) add variety later.
- **Name plates are hard to read in front of busy walls.** They are drawn in
  the 240p view like everything else; B7 thickened their outline and filters
  them, which helps but doesn't make them crisp. A screen-space name UI would.
- **Saving a `.blend` always changes its bytes.** Rerunning an asset script
  gives a new `.blend` even when nothing changed (exports and textures come
  out byte-identical). Don't commit a `.blend` whose asset didn't change.
- **Everyone has the same body.** One character model; players differ only by
  shirt colour. More bodies, hair and clothes need a second model that keeps
  the same skeleton and sockets (docs/ASSET_PIPELINE.md); none is planned for
  v0.2.
- **Limbs are posed in code, not animated.** No foot placement on slopes or
  steps (feet can sink into the ramp or hover over a step edge), no
  turn-in-place steps, and a limb that swings far can twist a little around
  itself, as each bone takes the shortest turn to its direction. Accepted for
  v0.2; hand-made clips or foot IK would replace parts of `PlayerAnimator`
  later, with the same bone names.
- **The screenshot scenes hang on macOS if their window is covered.** macOS
  stops drawing a hidden window, so the frame they wait for never comes. Run
  them with `--always-on-top` (the README does).
- **No sound yet.** B8 set up the buses and the rule for who plays sounds
  (docs/ARCHITECTURE.md); footsteps, the lighter and the can come with the
  first sound pass.
- **Keys can't be rebound in the game.** Every key is an InputMap action and
  the hints read their labels from it, so a rebinding screen needs no
  gameplay changes; there isn't one yet. Only sensitivity and volume are
  settings.
- **First-person hands can poke into walls** (from the v0.1 report). A
  second camera for the hands, or pulling them back near walls, would fix it.

## Changed on purpose

- **Item architecture (B2).** The lighter flame is one marker (`FlameTip`) for
  first and third person, so in third person the flame now sits right under
  the cigarette tip (it was a few cm off). A dropped lit cigarette shows how
  much was actually left instead of a fixed stub. Everything else matched the
  v0.1 screenshots.
- **Props from Blender (B5).** The cigarette, lighter and can keep their size
  and markers, so they sit in the hands as before. Small differences: the can's
  rim is 6 mm lower (real 330 ml can), it is turned a little in your own hand so
  the label faces you, and the lit ember brightens on a drag by colour (it is
  unshaded, so the old emission change was invisible).

- **The character (B6).** The box body is now a skinned Blender model with a
  skeleton, posed by the same code ideas as before (leg swing, arm IK, look
  pitch). On purpose: shoulders sit at a real width (0.18 m from the middle,
  the boxes had 0.3 m), so the hand targets for holding and hand-to-mouth
  moved with them; the body dips with the stride instead of bobbing up
  (feet stayed planted only this way); running has a longer stride with the
  knees bent behind; and the look pitch others see is shared between neck and
  head instead of turning one head box. The synced pitch itself is unchanged.

- **The street (B7).** The greybox street, buildings, kiosk, benches,
  bollards and walls are now Blender kit pieces. On purpose: the buildings'
  fronts stand at the back of the sidewalk (z = -6.5, was -7 to -7.5); the
  sidewalk is 0.11 m and the road 0.02 m (were 0.1 and 0.05), so the kerb is a
  9 cm step with a chamfer; bollards stand at the kerb, the kiosk and benches
  face the street, the low wall is 8 m and stands west of the spawn points
  (was 14 m across their path: the sync test's walkers ran into it); the
  boundary is a 1.8 m garden wall with a railing (was a 1.2 m concrete
  block); two more buildings
  close the lot to the south. The ground block is 128 m so the backdrops stand
  on something; the play area is still 64 m. The old plaster and asphalt
  placeholder materials are gone.

- **Esc (B8).** Esc opens a menu over the game instead of leaving at once;
  leaving is a button in it (the host's says "Close session"). The game is
  not paused: friends keep playing and your character stands still. While
  connecting, Esc still gives up and returns to the main menu.

## Fixed

- **"Unable to send packet on channel 0, max channels: 0" when several
  players left at once (Phase 6).** Seen on the VPS over the internet when
  four players quit at the same moment. Godot's server relay told the others
  that a player had left while ENet was still handing over a batch of
  disconnects, so the notice to a player whose disconnect was in the same
  batch failed (ENet frees a peer's channels when its disconnect arrives,
  Godot drops the peer only when it handles the event). The relay is now off:
  clients only ever talk to the server, so it did nothing else, and with it
  off the server no longer forwards one client's messages to the others.

- **A dedicated server stopped with SIGTERM didn't tell the players (Phase 6).**
  Godot can't catch SIGTERM. The container's entrypoint
  (`docker/server/entrypoint.sh`) turns it into the stop file, so
  `docker stop` and a Coolify redeploy close the session cleanly: players see
  "The host closed the game." and the server exits 0 within 1-2 s. A server
  run by hand still needs `--stop-file` for this.

- **Dropped items couldn't be picked up (v0.1).** `E` picks them up (B3).
- **"Unable to send packet on channel N, max channels: 0" when players left
  (B3).** Seen in about 1 run of the network tests in 5. Cause (from the
  Godot 4.7 and ENet sources): when a disconnect arrives, ENet frees that
  peer's channels at once, but Godot keeps listing the peer as connected
  until it handles the disconnect event, later in the same update or, for a
  peer the host is disconnecting, a round trip later. Anything sent to it in
  between fails. A graceful ENet disconnect (the earlier guess) would have
  made that window longer. Fixes: the host handles a leave after the network
  update (so other leavers in the same update are already gone), and a
  rejected player now hangs up itself instead of being disconnected by the
  host (which is kept as a fallback after 3 s).

- **Flaky network tests (v0.1).** Test probes started their scripts once N
  players existed, but a client's own player can be replicated after the
  others; `run_lan_test.sh` failed about 2 runs in 3. Probes now also wait for
  their own player.
