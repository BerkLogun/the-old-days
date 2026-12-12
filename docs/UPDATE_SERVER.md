# Update server and release workflow

How a release of The Old Days is built, signed, checked and published, and
how the server that hands it to the launcher is deployed. The formats
(manifest, signatures, server layout) are the contract in
[UPDATE_SYSTEM.md](UPDATE_SYSTEM.md); this file is the how-to.

**Status (2026-12-11): deployed.** `https://olddays-updates.berkod.dev`
serves the `stable` channel from the Coolify application `olddays-updates`
(project `olddays`, environment `production`), image
`ghcr.io/berklogun/olddays-updates:2` (since 2026-12-11; 1 had no server list), data in `/srv/olddays-updates` on the
VPS. Releases so far:

| Date | Game | Minimum launcher | Notes |
|---|---|---|---|
| 2026-12-10 | 0.6.0 | 1.0.0, then 1.0.1 | first launcher release; manifest re-signed to require launcher 1.0.1 (macOS microphone fix) |
| 2026-12-10 | 0.6.1 | 1.0.1 | microphone works after the first-time permission without a restart |
| 2026-12-10 | 0.7.0 | 1.0.1 | fresh cigarettes and beer at the bakkal (the crates in front of the shop) |
| 2026-12-11 | 0.8.0 | 1.0.1 | the game remembers players and the ground between sessions; network protocol 3, so the dedicated server was redeployed with it |
| 2026-12-11 | 0.9.0 | 1.0.1 | server list in the main menu (one click to join), name and last address remembered; protocol still 3, the game server was not redeployed |
| 2026-12-11 | 0.10.0 | 1.0.1 | hold the mouse button to keep smoking/drinking; drinking and chain-smoking make you tipsy / give a head rush (cosmetic); protocol still 3, the game server was not redeployed |
| 2026-12-11 | 0.11.0 | 1.0.1 | holding keeps the can or cigarette at the lips (sip after sip, one long drag); protocol still 3, the game server was redeployed with it (`0.11.0-3819acf`) because the host now accepts a follow-on use |
| 2026-12-11 | 0.12.0 | 1.0.1 | drunk with no ceiling (stronger, absurd screen effects), drunk players stagger and everyone sees it, smoke follows the mouth and grows with long drags; protocol still 3, the game server was not redeployed |
| 2026-12-12 | 0.12.1 | 1.0.1 | first Linux x86_64 build (needs launcher 1.1.0, the first Linux launcher); nothing changed for Windows and macOS players; protocol still 3, the game server was not redeployed |

The launchers are attached to the GitHub release `v0.6.0` (Windows and macOS
1.0.1, Linux 1.1.0; 1.1.0 only adds Linux, so the others were not replaced). The
dedicated server runs image `0.11.0-3819acf` (protocol 3): 0.7.0 and older
clients are told to update when they try to join it. 0.8.0 is not marked
mandatory, so an older install can still start and host its own game.

## What the update server is

A static file server. It holds, per channel:

```
/srv/updates/stable/manifest.json          what the current release is (signed)
/srv/updates/stable/manifest.json.sig      its signature
/srv/updates/stable/packages/*.zip         the game, one zip per version and platform
```

and answers HTTPS GETs for exactly those paths. It runs no game code, has no
database, no accounts, no secrets and no upload endpoint. Releases get onto
it as files copied over SSH into the directory it serves.

It does not need to be trusted: the launcher checks the manifest against the
public key compiled into it, and each package against the size, SHA-256 and
signature in that manifest, before anything is extracted or run. Someone who
took over the server could withhold updates or serve an old signed manifest
(which a launcher never downgrades to), but could not make a launcher install
anything the release key did not sign. The private key is only on the release
Mac (`~/.olddays-release/signing_key.pem`), never on the server.

### Why nginx on Coolify and not GitHub Releases

The repository is private, so its release assets need an authenticated
request; a token inside every launcher would be a secret handed to every
player. Making the repo public only for downloads is not wanted. The VPS
already runs Coolify with Traefik and has 89 GB of disk free, a release is
about 70 MB, and static files cost almost nothing to serve.

### Separate from everything else on the VPS

- Its own Coolify application (`olddays-updates`) in the `olddays` project,
  next to `olddays-server` but sharing nothing with it: different image,
  different container, no common volume, no link between them. Either can be
  redeployed, stopped or broken without touching the other. The game server
  stays UDP 7777 straight on the host; the update server is HTTP behind
  Traefik on 443.
- Other Coolify apps are untouched: it gets its own hostname, and Traefik
  routes by hostname. It publishes no host port.
- The launcher never updates the dedicated server, and the update server
  never serves the server build.

## The image

`docker/update-server/`: `nginxinc/nginx-unprivileged:stable-alpine`
(multi-arch, has linux/arm64) plus one config file.

- Runs as uid 101, listens on 8080 (plain HTTP; Traefik terminates TLS).
- Serves `/srv/updates` and only the three kinds of path above, plus the
  game's server list `/servers.json` (image 2 and newer); anything else
  is 404, including directory listings and the temporary names an upload in
  progress uses.
- `manifest.json`, `manifest.json.sig` and `servers.json`: `Cache-Control: no-cache`.
- `packages/*.zip`: `Cache-Control: public, max-age=31536000, immutable`
  (a version's zip is never replaced).
- Range requests work without configuration: nginx answers them for static
  files (`Accept-Ranges: bytes`, `206`). The launcher resumes downloads with
  them. gzip is off (zips do not shrink, and it would break Range).
- `/healthz` returns `200 ok` for Coolify's healthcheck; the Dockerfile also
  has a `HEALTHCHECK` on it.
- Limits: GET/HEAD only (405 otherwise), 1 kB request bodies, header/body
  timeouts 10 s, 8 parallel connections per client address (taken from
  `X-Forwarded-For`, set by Traefik).

`docker/update-server/test.sh` builds the image, runs it on
`127.0.0.1:18080` with fake files and checks all of the above (health,
headers, Range, 404s, 405, non-root, the server list), then removes the
container. Last run 2026-12-11 on the MacBook: all pass.

Expected footprint (estimates, not measured): image about 20 MB compressed,
5 to 10 MB of RAM, no CPU to speak of. A 64 MB memory limit is plenty. Disk:
each release adds its packages (0.5.0 measured: Windows 39.5 MB + macOS
31.1 MB = 70.6 MB); old packages are never deleted automatically, remove
versions nobody can still need by hand.

## Server list

From game 0.9.0 the main menu lists servers to join with one click. The list
is `/servers.json` at the top of the served directory (not per channel, so
`/srv/olddays-updates/servers.json` on the VPS):

```json
{ "version": 1,
  "servers": [ { "name": "The Old Days", "address": "92.5.57.199", "port": 7777 } ] }
```

The copy in the repository is `docker/update-server/servers.json`. To change
the list (a new address, another server), edit it and run

```
OLDDAYS_UPDATE_SSH=user@host OLDDAYS_UPDATE_PATH=/srv/olddays-updates \
  tools/release/publish_servers.sh
```

which checks the file, renames it in, and reads it back over HTTPS. Games see
it the next time the menu opens; no release is needed.

In the game (`game/network/server_list.gd`): at most 20 servers, names cut
to 32 characters, an entry with a bad address or port is skipped. The list is
not signed (a forged one can only point players at another game server). If
the file can't be fetched, the menu shows the last list it got (cached in
`user://servers_cache.json`), or the official server compiled into the game.
Image 1 has no `/servers.json` (404): the game then keeps its built-in list.

## First deploy (Coolify, admin.berkod.dev)

Done once, on 2026-12-10; kept as the record of how. Where the deploy
differed from these steps it says so.

1. **Confirm the domain.** The launcher has it compiled in as
   `UPDATE_BASE_URL` in `launcher/core/config.gd`, currently
   `https://olddays-updates.berkod.dev` (confirmed).
   Launchers already handed out keep the URL they were built with, so settle
   it before the first launcher goes to a player. Create a DNS A record for
   it pointing at the VPS.
2. **Create the data directory on the VPS**, owned by the account that will
   upload releases over SSH, readable by everyone (nginx runs as uid 101):

   ```sh
   sudo mkdir -p /srv/olddays-updates
   sudo chown "$USER" /srv/olddays-updates
   chmod 755 /srv/olddays-updates
   ```

3. **Get the image to the VPS.** Like the game server, build it on the Mac
   and push it to the private registry the VPS can already pull from
   (`docker login ghcr.io` as in DEDICATED_SERVER.md):

   ```sh
   docker/update-server/test.sh
   docker buildx build --platform linux/arm64 \
     -t ghcr.io/berklogun/olddays-updates:1 --push docker/update-server
   ```

   (Alternative, if Coolify has access to the repository: build pack
   "Dockerfile", base directory `/docker/update-server`. Then nothing is
   pushed, but the VPS builds the image.)
4. **New application in Coolify:** project `olddays`, environment
   `production`, server `localhost`, type Docker Image,
   `ghcr.io/berklogun/olddays-updates:1`, name `olddays-updates`.
   - Domain: `https://olddays-updates.berkod.dev`. Coolify adds the Traefik
     labels and Traefik gets the Let's Encrypt certificate.
   - Ports exposes: `8080`. No host port mapping.
   - Persistent storage: a directory (bind) mount, host
     `/srv/olddays-updates` to container `/srv/updates`, read-only if the
     form offers it (the container only reads).
   - Healthcheck: on, host `127.0.0.1` (nginx listens on IPv4 only, so
     `localhost` can fail), path `/healthz`, port 8080, expect 200.
   - Memory limit 64 MB. Restart policy `unless-stopped` (the default).
     As deployed, no memory limit is set yet.
5. Deploy, then check from the Mac: `curl https://olddays-updates.berkod.dev/healthz`
   prints `ok`. `https://olddays-updates.berkod.dev/stable/manifest.json` is
   404 until the first release is published.

Redeploying or updating the image does not touch the data directory.

## Release workflow

On the release Mac (Apple Silicon), for all three platforms. The steps are the
spec's order: export, package, SHA-256, signed metadata, verify, upload
packages, publish the manifest last.

Once: `tools/release/keygen.sh` made the signing key and wrote its public
half into `launcher/core/release_key.gd`. Back the key up; a launcher only
trusts that one key.

```sh
# 0. Set config/version in project.godot (N.N.N, higher than the last
#    release) and commit. If netcode changed, PROTOCOL_VERSION in
#    game/network/network.gd changed too.

# 1. Export, validate and package every platform.
tools/release/build.sh

# 2. SHA-256, sizes, signatures, manifest. Runs step 3 itself at the end.
tools/release/make_manifest.sh --notes-file notes.txt
#    --mandatory                 every older install must update before playing
#    --min-game-version 0.6.0    installs older than this must update (default 0.0.0: nobody)
#    --min-launcher-version 1.1.0 --launcher-url https://...   when the launcher itself must be replaced

# 3. Verify with the launcher's public key only (publish.sh also runs it).
tools/release/verify_release.sh build/release/<version>/publish/stable

# 4. Upload: packages first, then signature + manifest; then read back over HTTPS.
OLDDAYS_UPDATE_SSH=<user>@<vps> OLDDAYS_UPDATE_PATH=/srv/olddays-updates \
  tools/release/publish.sh
```

What each step does:

- **build.sh** reads the version from `project.godot`, sets the macOS
  preset's `application/short_version` and `application/version` to it if
  they differ (it edits `export_presets.cfg` and says so: commit that), makes
  the arm64-only export template if missing, and exports into
  `build/release/<version>/export/`.
  - **Windows x86_64:** `TheOldDays.exe` (the pck is embedded) and the voice
    chat library `libtwovoip.windows.template_release.x86_64.dll` beside it.
    Checked: the exe exists and starts with `MZ`. Zipped with both files at
    the zip root. Windows builds cannot be run on the Mac: try the zip on a
    Windows PC before publishing.
  - **macOS arm64:** `TheOldDays.app`, ad-hoc signed by Godot, not
    notarized. Checked, the same things the launcher checks after
    extraction: bundle id `game.theolddays.client`, `CFBundleShortVersionString`
    equal to the version, the executable present and executable,
    `lipo -archs` exactly `arm64`, `codesign --verify --deep --strict`.
    Zipped with `ditto -c -k --keepParent --norsrc --noextattr` so the zip
    root is `TheOldDays.app/`, permissions are kept and there are no `._`
    entries; the zip is then extracted with `ditto -x -k` and the copy is
    validated again.
  - **Linux x86_64:** `TheOldDays.x86_64` (the pck is embedded) and the
    voice library `libtwovoip.linux.template_release.x86_64.so` beside it.
    Checked: a 64-bit little-endian x86_64 ELF file, and the library is
    there. Zipped with both at the root. The launcher unzips it with
    ZIPReader (no permissions) and sets the executable's mode to 755 itself.
    `tests/run_linux_test.sh` installs it with a Linux launcher in an x86_64
    Docker container and has it join a server; a real desktop (window,
    sound, microphone) still needs a try on a Linux PC.
  - Result: `build/release/<version>/publish/stable/packages/TheOldDays-<version>-<platform>.zip`.
    No "How to play.txt" in these (that is `tools/export_release.sh`, the
    by-hand zips). `tools/release/build.sh macos-arm64` builds one platform;
    a manifest with one platform is valid.
- **make_manifest.sh** writes `manifest.json` (schema 1) and
  `manifest.json.sig` next to `packages/`, signing with the private key. The
  protocol number comes from the game source, the date is now (UTC).
- **verify_release.sh** checks the manifest signature, the schema, every
  package signature, size and SHA-256, using the public key in
  `launcher/core/release_key.gd`. A release signed with any other key fails
  here.
- **publish.sh** verifies again, refuses to replace a package that is
  already on the server with different bytes, refuses to lower the served
  version (unless `--allow-older`), uploads each package under a temporary
  name and renames it, then uploads `manifest.json.sig` and `manifest.json`
  under temporary names and renames the signature, then the manifest, in one
  command. Finally it fetches both back from `UPDATE_BASE_URL` and compares
  them, and fetches the first 100 bytes of each package with a Range request.
  - Between the two renames (milliseconds) the server has the new signature
    with the old manifest. A launcher that fetches both in that moment sees a
    bad signature, reports the update service as unavailable, keeps the
    current install and succeeds on the next start.
  - `tools/release/publish.sh --local <dir>` does the same into a local
    directory, for trying things out.

If the network protocol changed, publish the release and redeploy the
dedicated server (DEDICATED_SERVER.md) together: players on the old version
are told to update by the server's reject message.

### The launcher itself

Players get the launcher once, by hand (it does not update itself):

```sh
tools/release/build_launcher.sh
```

exports `launcher/` for every platform into `build/launcher/` and packs them
(`TheOldDaysLauncher-<version>-windows-x86_64.zip`,
`TheOldDaysLauncher-<version>-macos-arm64.zip`, the macOS one with ditto,
and `TheOldDaysLauncher-<version>-linux-x86_64.tar.gz`, a tarball so the
executable keeps its execute bit). The Linux launcher installs the game in
`$XDG_DATA_HOME/TheOldDays` (default `~/.local/share/TheOldDays`). It
keeps the launcher's macOS preset version equal to `launcher/project.godot`,
and refuses to build if `UPDATE_BASE_URL` is not `https://` or if the public
key in `launcher/core/release_key.gd` does not belong to the signing key.

## Checking from outside

```sh
BASE=https://olddays-updates.berkod.dev
curl -fsS $BASE/healthz
curl -fsS $BASE/stable/manifest.json                       # the manifest
curl -sI  $BASE/stable/manifest.json | grep -i cache-control      # no-cache

# The signature, against the launcher's public key:
sed -n '/BEGIN PUBLIC KEY/,/END PUBLIC KEY/p' launcher/core/release_key.gd >/tmp/olddays-pub.pem
curl -fsS -o /tmp/manifest.json $BASE/stable/manifest.json
curl -fsS -o /tmp/manifest.json.sig $BASE/stable/manifest.json.sig
openssl dgst -sha256 -verify /tmp/olddays-pub.pem -signature /tmp/manifest.json.sig /tmp/manifest.json

# A Range request: 206, Content-Range: bytes 0-99/<size>, 100 bytes.
curl -s -r 0-99 -o /dev/null -D - $BASE/stable/packages/TheOldDays-<version>-macos-arm64.zip

# Everything: download into the release layout and run the verifier.
mkdir -p /tmp/check/stable/packages && cd /tmp/check/stable
curl -fsS -O $BASE/stable/manifest.json -O $BASE/stable/manifest.json.sig
(cd packages && curl -fsS -O $BASE/stable/packages/TheOldDays-<version>-macos-arm64.zip \
                          -O $BASE/stable/packages/TheOldDays-<version>-windows-x86_64.zip)
<repo>/tools/release/verify_release.sh /tmp/check/stable
```

## A bad release

The launcher never downgrades: an install newer than the manifest stays as
it is. So a broken release is **fixed by publishing a higher version** (the
fix, or the previous code with a bumped version number). That reaches
everyone, including players who already took the bad one.

Republishing the previous manifest only stops the bleeding: new installs and
players who have not updated yet get the previous version again (the launcher
takes whatever verified manifest the server has now, also an older one).
Players who already installed the bad release keep it until a higher version
is published. The old
packages are still on the server, so only the manifest changes:

```sh
OLDDAYS_UPDATE_SSH=... OLDDAYS_UPDATE_PATH=/srv/olddays-updates \
  tools/release/publish.sh --allow-older build/release/<previous version>/publish/stable
```

If that directory is gone from the Mac: download the previous version's zips
from the server into `<dir>/stable/packages/`, run
`tools/release/make_manifest.sh --dir <dir>/stable --version <previous version> ...`
(the packages are identical, so this is the same release with a new date)
and publish that with `--allow-older`.

A package is never replaced, even a bad one: launchers that have it
half-downloaded resume by SHA-256, and caches may keep it forever. Leave it
or delete it; do not reuse its version number.

On each machine the launcher also keeps the previous installed version and
falls back to it if the current one is missing or corrupt (UPDATE_SYSTEM.md).

## What was tested (2026-12-10, on the release Mac, nothing remote)

- `tools/release/test_release.sh` (throwaway key, fake packages, a few
  seconds): 47 checks pass. Manifest generation and verification; 19 kinds of
  broken release are rejected (tampered manifest, signature, package; wrong
  size; swapped, garbage or stale package signature; missing fields; bad
  version, type, platform key, sha256, URL, channel); `publish.sh --local`
  refuses unverified releases, replaced packages and older versions, skips
  identical packages, and rolls back with `--allow-older`; the SSH path is
  run with stand-in `ssh`/`scp`/`curl` commands that act on a local
  directory, and the order of operations is checked from their log.
- Signatures made by `make_manifest.sh` (openssl) verify with Godot 4.7.2's
  `Crypto.verify`, the call the launcher uses; a tampered manifest does not.
- A real `build.sh` run of 0.5.0 for both platforms, a manifest signed with a
  throwaway key, and `publish.sh --local`. The macOS app is thin arm64,
  ad-hoc signed, and the extracted zip passes `codesign`; the exported macOS
  game starts headless. The Windows build was not run (no Windows here).
- `build_launcher.sh` for both platforms (the launcher scene was a stub).
- **Not run then:** `docker/update-server/test.sh` and the image (Docker was
  not running), anything over real SSH, anything on the VPS or in Coolify.

Later the same day, at the deploy: `docker/update-server/test.sh` passed (24
checks); on the VPS `/healthz` 200, the manifest 200 and a Range request 206
through Traefik; the published releases were downloaded over public HTTPS and
passed `verify_release.sh`; a release launcher on the Mac mini installed
0.6.0 from scratch and later updated itself to 0.6.1.
