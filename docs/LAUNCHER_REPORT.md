# Launcher and OTA update system: report

Written 2026-12-10 on the Mac mini (Apple Silicon), branch
`feature/ota-launcher`. Released the same day: merged (PR #9), update
server deployed, GitHub release `v0.6.0`; current state in
[UPDATE_SERVER.md](UPDATE_SERVER.md), "Status". The contract everything follows is
[UPDATE_SYSTEM.md](UPDATE_SYSTEM.md); the server side is
[UPDATE_SERVER.md](UPDATE_SERVER.md).

**Before the first release you must decide or do four things** (details in
section 17). Status 2026-12-10: 1–3 done (domain confirmed, key copied to
the MacBook as well, server redeployed as 0.6.0); 4 is still open.

1. Confirm the update domain. `https://olddays-updates.berkod.dev` is my
   placeholder, compiled into the launcher (`launcher/core/config.gd`).
2. Back up the signing key `~/.olddays-release/signing_key.pem` (it exists
   only on the Mac mini). Launchers only trust this key.
3. Redeploy the dedicated server as 0.6.0 at the same moment the 0.6.0
   client is published: the VPS still runs 0.5.0 and the two cannot play
   together.
4. Run the Windows checklist (section 15) on a PC. No Windows binary was run.

## 1. Existing export and distribution architecture

- Game: Godot 4.7.2, `project.godot` version was 0.5.0, now 0.6.0.
- `export_presets.cfg`: "Windows" (x86_64, pck embedded), "macOS" (was
  universal, now arm64), "Linux Server ARM64" (dedicated server, untouched).
- Builds were zips made by `tools/export_release.sh` and sent by hand. That
  script still works for manual zips.
- The dedicated server pipeline (`tools/export_server.sh`,
  `tools/build_server_image.sh`, ghcr image, Coolify) is unchanged.
- Godot's stock macOS template only has universal binaries and the exporter
  does not thin them, so `tools/release/make_macos_template.sh` cuts an
  arm64-only template out of it (into gitignored `build/templates/`). Both
  macOS presets point at it. Checked: exports are `Mach-O thin (arm64)`.
- `codesign/codesign=1` is Godot's built-in ad-hoc signing. Checked:
  `Signature=adhoc`, `flags=0x10002(adhoc,runtime)`, `TeamIdentifier=not set`.
- Compatibility was an exact version-string match in the join RPC.

## 2. Launcher technology

A second, small Godot 4.7.2 project in `launcher/`, GDScript, one codebase
with two install adapters. Godot covered everything, so the Go fallback was
not needed.

| Part | File | Does |
| --- | --- | --- |
| Config | `core/config.gd` | game id, channel, URL, limits, install root |
| Manifest | `core/update_manifest.gd` | signature, schema, platform, package signature |
| Policy | `core/update_policy.gd` | play / update / required / launcher outdated |
| Download | `core/downloader.gd` | HTTPClient, Range resume, size cap, hash |
| Install | `install/installer.gd` | journal, staging, switch, rollback, recovery |
| Adapters | `install/macos_adapter.gd`, `windows_adapter.gd` | extract + validate |
| View | `ui/launcher_view.gd` | 14 states, real byte progress only |
| Controller | `ui/launcher.gd` | joins the above |

It checks once at startup and on Retry. No polling, no background process;
it quits 1.5 s after starting the game. Launcher version 1.0.0, macOS bundle
id `game.theolddays.launcher`. Screenshots of every state:
`docs/screenshots/launcher/`.

Launcher self-update is not implemented. A manifest's
`min_launcher_version` makes old launchers show "get the new launcher" with
a link (`launcher_url`).

## 3. Windows install adapter

- Root `%LOCALAPPDATA%\TheOldDays\`, no admin rights.
- Extracts with Godot's `ZIPReader`, every entry (the package has
  `TheOldDays.exe` and `libtwovoip...dll`), with path checks.
- Valid when `TheOldDays.exe` exists, is not empty and starts with `MZ`.
- Versions sit side by side in `versions/<version>/`, so a running exe is
  never overwritten. Deleting an old version that is still locked fails
  quietly and is retried on a later start.
- Running-game check: `tasklist` for the pid in `run.json`.
- Godot's rename on Windows deletes the target first; state files are
  written as `.tmp` then renamed, and readers/recovery accept a complete
  `.tmp`.

Only the platform-independent parts ran (on macOS). See the checklist in
section 15.

## 4. macOS ARM64 install adapter

- Root `~/Library/Application Support/TheOldDays/`, no admin rights. It
  never uses `/Applications`. `OLDDAYS_INSTALL_ROOT` moves it; the launcher
  refuses a folder that already holds other files, and says so.
- Zip entries are path-checked first, then `/usr/bin/ditto -x -k` extracts
  (keeps permissions and symlinks), then the result is checked again.
- A bundle is valid when: `CFBundleIdentifier` is `game.theolddays.client`,
  `CFBundleShortVersionString` equals the manifest version, the executable
  exists with its execute bit, its Mach-O header is thin arm64 (universal
  and x86_64 are refused), and `codesign --verify --deep --strict` passes.
- The arch check reads the Mach-O header itself. `lipo` only exists with the
  Xcode command line tools, which players do not have.
- The bundle is never modified after extraction, so a future Developer ID
  signature and notarization ticket stay intact.
- The game is started from its executable, so the recorded pid is the game.

**Gatekeeper, measured here:**

- `spctl -a -vv` says `rejected` for both the game and the launcher app, as
  expected for ad-hoc signatures.
- Packages the launcher downloads carry **no** `com.apple.quarantine`
  attribute (checked on the installed bundle after a real download), so the
  game the launcher installs starts without a Gatekeeper prompt.
- The launcher itself, downloaded with a browser, will be quarantined. The
  player approves it once: right-click the app, Open, Open; or try to open
  it, then System Settings, Privacy & Security, "Open Anyway". I could not
  run that browser path headless, so it is not tested.
**Microphone (fixed in launcher 1.0.1):**

- The launcher starts the game as its own child process, so macOS treats the
  launcher as the game's *responsible* process and asks for the microphone
  on the launcher's behalf. Launcher 1.0.0 had no microphone usage text or
  audio-input entitlement, so macOS refused without asking and voice chat
  recorded silence. The player found this on 0.6.0: the mic test meter
  didn't move.
- Launcher 1.0.1 has both (`launcher/export_presets.cfg`), and
  `build_launcher.sh` refuses to build a launcher without them. Confirmed on
  this Mac: through 1.0.1 the mic test meter moves.
- The prompt and the System Settings entry are named **TheOldDaysLauncher**.
  The permission follows the launcher's signature, not the game's, so a game
  update does not ask again; a new launcher build does.
- The 0.6.0 manifest was republished with `min_launcher_version` 1.0.1, so a
  1.0.0 launcher asks for the new launcher.

## 5. Shared update backend

Static files over HTTPS, nothing else:

```
<base>/stable/manifest.json
<base>/stable/manifest.json.sig
<base>/stable/packages/TheOldDays-<version>-<platform>.zip
```

One manifest and one release workflow serve both platforms. Channels `beta`
and `dev` are reserved in the layout; only `stable` is active.

## 6. Manifest schema

Schema 1, full example in [UPDATE_SYSTEM.md](UPDATE_SYSTEM.md). Fields:
`schema_version`, `game_id`, `channel`, `version`, `release_date`,
`release_notes`, `mandatory`, `min_launcher_version`, `min_game_version`,
`network_protocol_version`, optional `launcher_url`, and per platform
(`windows-x86_64`, `macos-arm64`): `platform`, `arch`, `url`, `size`,
`sha256`, `signature`. The launcher refuses an entry whose platform or arch
is not its own.

## 7. Package formats

| Platform | File | Contents | Size (0.6.0) |
| --- | --- | --- | --- |
| Windows | `TheOldDays-0.6.0-windows-x86_64.zip` | `TheOldDays.exe` + voice DLL at the root | 39,483,807 bytes |
| macOS | `TheOldDays-0.6.0-macos-arm64.zip` | `TheOldDays.app/` at the root | 31,063,328 bytes |

The macOS zip is made on macOS with
`ditto -c -k --keepParent --norsrc --noextattr`, then extracted again and
re-validated by the build script. No DMG.

## 8. Signature verification

- RSA-3072, PKCS#1 v1.5, SHA-256. Private key
  `~/.olddays-release/signing_key.pem` (mode 600, outside the repo; `*.pem`
  and `*.key` are gitignored). Public key compiled into the launcher
  (`launcher/core/release_key.gd`).
- Two signatures: the whole manifest (`manifest.json.sig`), and each package
  entry's canonical text (game id, channel, platform, arch, version, url,
  size, sha256).
- Order in the launcher: manifest signature over the raw bytes, then parse,
  then schema/game/channel/platform, then the package signature, then
  download with a size cap, then SHA-256, then path-checked extraction, then
  bundle validation. Nothing is extracted or run before that.
- A manifest that fails is treated as "update service unavailable" and
  nothing in it is used.
- Release builds accept only `https://`. Three test overrides
  (`OLDDAYS_UPDATE_URL` over http, `OLDDAYS_TEST_PUBLIC_KEY`,
  `OLDDAYS_FAIL_AT`) work in debug builds only. Checked: the release launcher
  ignored an http override.
- Downgrades: an install newer than the manifest is never replaced.

## 9. Rollback strategy

- `state.json` is a journal with phases `downloading`, `verified`, `staged`,
  `installed`, `switched`, `idle`. Until `switched` the old version is
  untouched and current. The switch is one rename of `current.json`.
- At every start the launcher runs recovery: it finishes or undoes whatever
  the journal says, keeps a resumable `.part`, and empties `staging/`.
- The previous version is kept after an update. If the current version
  fails validation at startup, the pointer goes back to the previous one and
  the UI says so. A "Go back to the previous version" button does the same by hand.
- Only versions other than current and previous are deleted, and only when
  no game is running.
- One launcher at a time per install folder (`launcher.lock`, a pid file).

## 10. User data preservation

The game keeps settings in Godot's `user://`:
`~/Library/Application Support/Godot/app_userdata/The Old Days/` and
`%APPDATA%\Godot\app_userdata\The Old Days\`. That is outside the install
root, and the installer only ever builds paths under its root (its delete
helper refuses anything else). I left the location as it was; no migration.

Tested with stand-in files next to the install root through install, update,
rollback, prune and crash recovery: unchanged. This Mac has no real
`settings.cfg` (the game was never configured here), so "my real settings
survived an update" was not observed on a real file.

## 11. Multiplayer compatibility

- New `const PROTOCOL_VERSION := 2` in `game/network/network.gd`,
  independent of the game version. Game version is now 0.6.0.
- The client sends `"<game version>+proto.<N>"` in the existing join RPC.
  No RPC was added or changed: Godot checks the RPC set of a node between
  peers, and a changed set makes old and new peers drop each other without
  a reason (the agent confirmed this with a modified 0.5.0 copy).
- The server accepts equal protocol numbers, logs the client's game version,
  and does not compare game versions.
- Real cross-version run, both directions:
  - 0.5.0 client to 0.6.0 server: "This server needs a newer game (network
    protocol 2, yours 1). Please update with the launcher."
  - 0.6.0 client to 0.5.0 server: "Version mismatch: host has 0.5.0, you
    have 0.6.0+proto.2."
- The launcher never touches the dedicated server.

## 12. Coolify configuration

`docker/update-server/`: `nginxinc/nginx-unprivileged:stable-alpine`, port
8080, serves a read-only bind mount. Only the three path shapes above are
served; manifest and signature are `no-cache`, packages are immutable-cached;
Range works for static files; `/healthz` for Coolify. It is its own Coolify
application and shares nothing with the game server. Exact first-deploy
steps: [UPDATE_SERVER.md](UPDATE_SERVER.md), "First deploy".

GitHub Releases was ruled out because the repository is private, so its
release assets need a token.

**Not run:** the nginx image and `docker/update-server/test.sh`. Docker was
not running on this Mac. Run that test once before deploying.

## 13. Windows release workflow

```sh
tools/release/build.sh                  # exports both platforms, validates, zips
tools/release/make_manifest.sh --notes "What changed."
tools/release/verify_release.sh build/release/<version>/publish/stable
OLDDAYS_UPDATE_SSH=user@host OLDDAYS_UPDATE_PATH=/srv/olddays-updates tools/release/publish.sh
```

`build.sh` exports x86_64, checks the exe starts with `MZ`, and zips it.
`publish.sh` verifies first, uploads packages, then the signature and the
manifest last under temporary names, and reads everything back over HTTPS.

## 14. macOS release workflow

The same four commands (they must run on a Mac). For macOS `build.sh` also
keeps the preset's version fields equal to `project.godot`, validates the
`.app` (bundle id, version, execute bit, `lipo -archs` is exactly `arm64`,
`codesign --verify --deep --strict`), zips with ditto, extracts the zip and
validates the copy again.

`tools/release/build_launcher.sh` exports and zips the launcher for both
platforms. It refuses a non-https `UPDATE_BASE_URL` and a public key that
does not match the signing key.

## 15. Tests executed and actual results

All on the Mac mini, 2026-12-10, after the review fixes.

| Suite | Command | Result |
| --- | --- | --- |
| Game regression | `tests/run_all.sh` (run as its ten scripts) | 10 of 10 pass: local, multiplayer, sync, impairment, social, chat, voice, voice_e2e, lan, dedicated |
| Launcher core | `launcher/tests/run_core_test.sh` | 297 checks pass |
| Launcher view | `launcher/tests/run_view_test.sh` | pass (174 checks) |
| Install side | `launcher/tests/run_install_test.sh` | 343 checks pass, 0 skipped |
| End to end, stand-in game | `launcher/tests/run_launcher_test.sh` | 49 checks pass |
| End to end, exported launcher + real game builds | same script with `LAUNCHER_BIN`, `PACKAGE_DIR` | 49 checks pass |
| Release tooling | `tools/release/test_release.sh` | 47 checks pass |

`launcher/tests/run_all.sh` runs the five launcher and tooling suites.

The game regression ran before the review fixes; those fixes touched only
`launcher/` and docs. The very first baseline run, before any change, had
one failure in `voice_e2e` (a timing check) while five agents were starting
up; it passed in both later runs.

**The real end-to-end run** used the exported arm64 debug launcher, real
arm64 game exports at 0.6.0 and 0.6.1, a local Range server, and manifests
signed by `make_manifest.sh` with a throwaway key. One earlier pass (46
checks, before the fixes) also ran with the launcher window visible and the
game not headless. What it showed:

- Fresh machine with the service down: says so, installs nothing.
- First install of 0.6.0, game process running from `versions/0.6.0`.
- Installed bundle: `codesign --verify --deep --strict` ok, `lipo -archs`
  is `arm64`, execute bit kept, no quarantine attribute.
- No update: launches, downloads no package.
- Update published while the game runs: refuses to update.
- Download cut off at 1 MB: failed update, 0.6.0 still current, `.part`
  kept; next start resumes with a Range request (206) and installs 0.6.1.
- New version damaged, service down: rolls back to 0.6.0 and launches it.
- Stopped dead at each of the five journal phases: next start recovers.
- Launcher killed with SIGKILL during an update (journal at `verified`):
  0.6.0 still current; next start completes the update.
- Tampered manifest: treated as unavailable; installed game still starts.
- Package with one byte changed: refused by checksum before extraction.
- Correctly signed package with the wrong build inside: refused by bundle
  validation.
- Package 404, launcher too old, mandatory update (also offline, from the
  cached manifest), replayed old manifest (no downgrade), withdrawn release.
- Install folder with someone else's files: refused, files untouched.
- Second launcher on the same folder: refused.

Other suites cover: platform and arch selection, version comparison, every
manifest reject code, openssl-to-Godot signature interop, oversize package
and manifest, path traversal (`../`, absolute, backslash, escaping
symlinks), x86_64 and universal bundles, wrong bundle id, missing execute
bit, broken code signature, disk space, unwritable root, corrupt state
files.

**Not run, and why:**

- Any Windows binary (no Wine). The Windows launcher and game exports exist
  and are PE32+ x86-64; the Windows adapter's extraction and validation ran
  on macOS with fabricated zips.
- The nginx image (Docker not running).
- A download over real HTTPS with a trusted certificate. Only the refusal of
  an untrusted certificate is tested.
- Gatekeeper first launch of a browser-downloaded launcher.
- Disk full during a write (the "not enough space" check before download is
  tested with an injected value).

**Windows checklist for your PC.** Use
`build/launcher/TheOldDaysLauncher-1.0.0-windows-x86_64.zip` once a release
is on the server.

1. Unzip and start the launcher. SmartScreen warns once (unsigned): "More
   info", "Run anyway".
2. First install: it downloads, checks, installs, and Play starts the game.
   `%LOCALAPPDATA%\TheOldDays\versions\<version>\TheOldDays.exe` exists.
3. Start the launcher again: "Up to date", no download.
4. Change a setting in the game (mouse sensitivity, voice mode). Publish a
   higher version, update, and confirm the setting is still there.
5. Leave the game open and start the launcher with an update pending: it
   says the game is running and does not update.
6. Start the launcher twice: the second says it is already open.
7. Unplug the network mid-download: "Update failed", old version still
   plays. Reconnect and Retry: it resumes rather than starting over.
8. Kill the launcher from Task Manager during "Installing"; start it again:
   it recovers and the game still starts.
9. Delete `versions\<current>\TheOldDays.exe`, start the launcher: it goes
   back to the previous version and says so.
10. Disconnect the network and start the launcher: Play still works.
11. Use a Windows account whose name has a space or non-ASCII letters.
12. Join the 0.6.0 server; then try a 0.5.0 client against it and read the
    message.

## 16. Known limitations

- **No Windows run-time testing** (above).
- **No launcher self-update.** A new launcher is a manual download.
- **The update domain is compiled in** (`olddays-updates.berkod.dev`,
  confirmed). Moving it means a new launcher for everyone.
- **Ad-hoc signing only.** The launcher app needs one manual Gatekeeper
  approval; Windows shows SmartScreen once.
- **Running-game and launcher locks are pid files.** A reused pid can read
  as "still running" until that process exits; two launchers started within
  a few milliseconds can both get the lock.
- **Windows extraction holds one file in memory at a time**, and the exe
  with its embedded pck is one 110 MB file.
- **No redirects**: the package URL must answer directly.
- **Startup validation runs on the main thread** (`codesign` on macOS, under
  a second here).
- **A bad release that players already installed** can only be fixed by
  publishing a higher version; the launcher never downgrades.
- **`PROTOCOL_VERSION` is bumped by hand**; nothing detects a missed bump.
- **Symlink containment is checked by path text** before extraction and on
  disk after it; exploiting it would need a package signed with your key.
- **The launcher writes Godot's default log files** under
  `app_userdata/The Old Days Launcher/logs`.
- The Coolify steps in UPDATE_SERVER.md are written from the existing server
  docs, not checked against the Coolify instance.

## 17. Exact steps to publish the first release

1. Review and merge the PR. Decide the domain; if it is not
   `olddays-updates.berkod.dev`, change `UPDATE_BASE_URL` in
   `launcher/core/config.gd` first.
2. Back up `~/.olddays-release/signing_key.pem` from the Mac mini to a safe
   place. If it is lost, every player needs a new launcher.
3. Start Docker and run `docker/update-server/test.sh`.
4. Deploy the update server: [UPDATE_SERVER.md](UPDATE_SERVER.md), "First
   deploy" (DNS record, `/srv/olddays-updates`, image, Coolify application).
   `curl https://<domain>/healthz` prints `ok`.
5. On the Mac, from the repository root:

   ```sh
   tools/release/build.sh
   tools/release/make_manifest.sh --notes "First launcher release."
   tools/release/verify_release.sh build/release/0.6.0/publish/stable
   OLDDAYS_UPDATE_SSH=<user>@<vps> OLDDAYS_UPDATE_PATH=/srv/olddays-updates \
     tools/release/publish.sh
   ```

6. Redeploy the dedicated server as 0.6.0 now (`tools/export_server.sh`,
   `tools/build_server_image.sh`, then the new tag in Coolify), because
   0.5.0 and 0.6.0 cannot play together.
7. `tools/release/build_launcher.sh`, then run the macOS launcher from
   `build/launcher/macos/` yourself: it should install 0.6.0 and start it.
8. Run the Windows checklist on a PC.
9. Send friends the two launcher zips from `build/launcher/`, with the
   first-launch notes (Gatekeeper: right-click, Open; SmartScreen: More
   info, Run anyway).

Later releases: bump `config/version`, then step 5. Bump
`PROTOCOL_VERSION` and redeploy the server only when old and new builds
cannot play together.

## 18. Future Developer ID and notarization plan

Nothing in the design has to change:

1. Join the Apple Developer Program; create a Developer ID Application
   certificate in the release Mac's keychain.
2. In both macOS presets set `codesign/identity` to the Developer ID and
   enable notarization, with credentials from the keychain or an App Store
   Connect API key file outside the repo. No passwords in source.
3. `build.sh` gains one stage between export and zip: wait for
   notarization, `xcrun stapler staple TheOldDays.app`, then
   `spctl -a -vv` must say `accepted`. The zip is made after stapling.
4. The launcher needs no change: it never modifies a bundle after
   extraction, `ditto` keeps the signature and ticket, and
   `codesign --verify --deep --strict` already runs on every install. The
   bundle ids stay the same. Our RSA package signature and Apple's code
   signature are independent and both are checked.
5. Optional hardening then: pin the Team ID in the launcher's validation
   (`codesign -dv` TeamIdentifier), and sign the Windows builds with a code
   signing certificate to remove the SmartScreen warning.
