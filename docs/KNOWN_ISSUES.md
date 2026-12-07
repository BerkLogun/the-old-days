# Known issues and limitations

Kept up to date during the v0.2 architecture refactor. Each entry says where it
will be dealt with, or why it is accepted.

## Open

- **Host sends to a departing peer (engine log noise).** When a client leaves,
  the host can send it one last message after ENet has reset the connection:
  `ERROR: Unable to send packet on channel N, max channels: 0`. Nothing is
  lost. The tests tolerate exactly this message (`tests/log_errors.sh`).
  Likely cause: `Network` ends the connection with a hard `close()` instead of
  a graceful ENet disconnect. Fix in the networking milestone, then remove the
  tolerance.
- **Movement is client-authoritative.** Each player moves their own character
  and the host does not check speed or position. Accepted: the game is for
  friends, and it keeps movement lag-free. Host-validated interactions must
  allow for the host seeing other players about 0.1 s in the past.
- From the v0.1 report: dropped items can't be picked up, first-person hands
  can poke into walls, no sound, no sensitivity setting, art is greybox. The
  refactor milestones address the first, fourth and fifth (pickups, settings,
  Blender assets) and prepare for sound.

## Changed on purpose

- **Item architecture (B2).** The lighter flame is one marker (`FlameTip`) for
  first and third person, so in third person the flame now sits right under
  the cigarette tip (it was a few cm off). A dropped lit cigarette shows how
  much was actually left instead of a fixed stub. Everything else matched the
  v0.1 screenshots.

## Fixed

- **Flaky network tests (v0.1).** Test probes started their scripts once N
  players existed, but a client's own player can be replicated after the
  others; `run_lan_test.sh` failed about 2 runs in 3. Probes now also wait for
  their own player.
