# Update system: the shared contract

How The Old Days is released, verified, installed and updated on Windows
x86_64 and macOS arm64. This file is the contract between the release
tooling (`tools/release/`), the launcher (`launcher/`), the update server
(`docker/update-server/`) and the game. Change it first, then the code.

One backend, one manifest, one launcher codebase with two install adapters.
No database, no service: the update server is static files over HTTPS.

## Identifiers

| Thing | Value |
| --- | --- |
| Game id | `the-old-days` |
| Channels | `stable` (active); `beta`, `dev` (reserved, not published) |
| Platform keys | `windows-x86_64`, `macos-arm64`, `linux-x86_64` (from launcher 1.1.0) |
| Game version | semver `MAJOR.MINOR.PATCH`, `config/version` in `project.godot` |
| Network protocol version | integer, `Network.PROTOCOL_VERSION` in the game; independent of the game version |
| Launcher version | semver, `config/version` in `launcher/project.godot` |
| macOS bundle ids | game `game.theolddays.client`, launcher `game.theolddays.launcher` (never change) |

Versions compare as three integers. Anything that is not `N.N.N` is invalid
and is rejected (no pre-release tags yet).

## Server layout (static)

```
<base>/stable/manifest.json
<base>/stable/manifest.json.sig
<base>/stable/packages/TheOldDays-<version>-windows-x86_64.zip
<base>/stable/packages/TheOldDays-<version>-macos-arm64.zip
<base>/stable/packages/TheOldDays-<version>-linux-x86_64.zip
```

`<base>` is `UPDATE_BASE_URL` in `launcher/core/config.gd`. Release builds of
the launcher accept only `https://`. Package files are immutable: a version's
zip is never replaced, so they can be cached forever; the manifest and its
signature are served with `no-cache`.

## Manifest (schema 1)

```json
{
  "schema_version": 1,
  "game_id": "the-old-days",
  "channel": "stable",
  "version": "0.6.0",
  "release_date": "2026-12-10T00:00:00Z",
  "release_notes": "Plain text shown in the launcher.",
  "mandatory": false,
  "min_launcher_version": "1.0.0",
  "min_game_version": "0.6.0",
  "network_protocol_version": 2,
  "launcher_url": "https://example.invalid/where-to-get-a-new-launcher",
  "packages": {
    "windows-x86_64": {
      "platform": "windows",
      "arch": "x86_64",
      "url": "packages/TheOldDays-0.6.0-windows-x86_64.zip",
      "size": 123456789,
      "sha256": "<64 lowercase hex>",
      "signature": "<base64>"
    },
    "macos-arm64": {
      "platform": "macos",
      "arch": "arm64",
      "url": "packages/TheOldDays-0.6.0-macos-arm64.zip",
      "size": 123456789,
      "sha256": "<64 lowercase hex>",
      "signature": "<base64>"
    }
  }
}
```

- `url` is relative to the manifest's directory, or an absolute `https://` URL.
- `min_game_version`: installs older than this must update before playing.
- `mandatory`: installs older than `version` must update before playing.
- `min_launcher_version`: a launcher older than this must not install this
  release; it shows "download the new launcher" with `launcher_url` (optional
  field).
- `network_protocol_version` is informational for the launcher (shown in the
  release details); the game server enforces it.
- A manifest may carry one platform only. A launcher whose platform key is
  missing reports "no build for this platform". Launchers only read their own
  key, so adding `linux-x86_64` changes nothing for Windows and macOS players.
- Unknown fields are ignored. A `schema_version` other than 1 is rejected
  with "launcher too old for this update service".
- Size limit: the launcher refuses a manifest over 1 MiB and a package whose
  `size` is over `MAX_PACKAGE_BYTES` (2 GiB), and aborts a download the moment
  it exceeds the signed `size`.

## Signing

RSA-3072, PKCS#1 v1.5, SHA-256 (what `openssl dgst -sha256 -sign` writes and
Godot's `Crypto.verify(HashingContext.HASH_SHA256, ...)` checks).

- Private key: `~/.olddays-release/signing_key.pem` (mode 600), outside the
  repo, never committed. `.gitignore` blocks `*.pem` (the public key is a GDScript constant).
- Public key: the `PEM` constant in `launcher/core/release_key.gd`, written by
  `tools/release/keygen.sh` and compiled into the launcher.
- **Manifest signature**: `manifest.json.sig` is the raw binary signature of
  the exact bytes of `manifest.json`.
- **Package signature**: each `packages.*.signature` is the base64 signature
  of this canonical UTF-8 text (each line ends with `\n`, including the last):

  ```
  olddays-package-v1
  <game_id>
  <channel>
  <platform>
  <arch>
  <version>
  <url exactly as in the manifest>
  <size as decimal>
  <sha256 lowercase hex>
  ```

Launcher verification order, all before anything is extracted or run:

1. Manifest signature over the downloaded bytes. Only then parse the JSON.
2. `schema_version`, `game_id`, channel, own platform key; the entry's
   `platform`/`arch` must equal the launcher's own.
3. The package entry's signature over the canonical text.
4. Download: byte count must equal `size`; streaming SHA-256 must equal
   `sha256`.
5. Extract into staging with path checks, then validate the result (below).

An unsigned or badly signed manifest is treated as "update service
unavailable": nothing in it is used.

## Launcher policy

`installed` = version in `current.json` (none on a fresh machine).
`manifest` = the freshly fetched manifest, or if the fetch fails (or what
came back does not verify) the cached copy (`cache/manifest.json` + `.sig`,
signature re-checked on every load). A manifest that verifies always
replaces the cache, also when it is an older release than the cached one:
that is how a bad release is withdrawn. When the server answers but its
manifest is refused, the launcher shows why ("launcher too old for this
update service", "no build for this platform", "could not be verified")
instead of blaming the connection.

| Situation | Result |
| --- | --- |
| launcher version < `min_launcher_version` | no install/update; "get the new launcher". Play allowed only if the install is not below `min_game_version` and not blocked by `mandatory` |
| nothing installed | install required |
| installed == manifest version | up to date, Play |
| installed < manifest version | update available; **required** if installed < `min_game_version`, or `mandatory` |
| installed > manifest version | no downgrade, ever; Play (a replayed old manifest cannot roll players back) |
| fetch failed, cached manifest verifies | offline: Play unless the cached manifest makes an update required |
| fetch failed, no cache | offline: Play if something is installed |

The launcher checks once at startup (and on the Retry button). No polling, no
background process.

## Install layout

Root (user-writable, no admin):

- Windows: `%LOCALAPPDATA%\TheOldDays\`
- macOS: `~/Library/Application Support/TheOldDays/`
- `OLDDAYS_INSTALL_ROOT` overrides it (tests, or a player who wants it
  elsewhere). The folder must be new, empty, or one the launcher made before
  (it holds the marker file `.olddays-install`): the launcher empties and
  prunes folders under its root, so it refuses to adopt a folder with other
  files in it. If the root cannot be created or written, the launcher says
  so and names the variable; it never asks for admin rights.

```
<root>/
  current.json        {"version": "0.6.0", "previous": "0.5.0"}   the pointer
  state.json          the transaction journal (below)
  run.json            {"pid": 1234, "version": "0.6.0"}            last launched game
  versions/<version>/ Windows: TheOldDays.exe (+ files)   macOS: TheOldDays.app
  staging/<version>/  extraction target, never run from here
  downloads/<file>.part and <file>
  cache/manifest.json, cache/manifest.json.sig
  launcher.lock       pid of the launcher using this root (one at a time)
  .olddays-install    marks the folder as the launcher's own
```

Every JSON file is written to `<name>.tmp` and renamed over the old one.
Versions live side by side: an update never writes into the directory of a
build that may be running. "Switching" is one rename of `current.json`:
atomic on macOS; on Windows Godot deletes the old file first, so for an
instant only the complete `.tmp` exists, and readers and recovery accept it.

Game executable inside `versions/<version>/`:

- Windows: `TheOldDays.exe`
- macOS: `TheOldDays.app/Contents/MacOS/The Old Days` (read from
  `CFBundleExecutable`, not hardcoded)

## Update transaction (journal)

`state.json`: `{"phase": ..., "target": "<version>", "file": "<zip name>", "sha256": ..., "size": ...}`

| Phase | Meaning | On next launcher start |
| --- | --- | --- |
| `idle` | nothing in progress | nothing |
| `downloading` | `.part` may exist | keep the `.part` if `sha256` matches the manifest's (resume with Range), else delete it |
| `verified` | zip complete, size + hash checked | wipe `staging/`; zip is re-hashed before reuse |
| `staged` | extracted and validated in `staging/<target>` | wipe `staging/`, restart from the zip |
| `installed` | moved to `versions/<target>`, pointer not switched | delete `versions/<target>` (it is not current), restart from the zip |
| `switched` | `current.json` points at target | finish cleanup: delete the zip, prune old versions |

Rules:

- Recovery is idempotent: running it twice, or crashing inside it, is safe.
- Before `switched`, the old version is untouched and stays current.
- After the switch the previous version is kept (`previous` in
  `current.json`). Versions other than current and previous are pruned, and
  only when no game is running. A prune that fails (locked file on Windows)
  is retried on a later start; it is never an error.
- One launcher at a time per root (`launcher.lock`, a pid file): a second
  one says "the launcher is already open" and touches nothing.
- The launcher refuses to install, switch or prune while the game from
  `run.json` is still running (pid alive), and says "close the game first".
- At startup, if the current version fails validation (missing/corrupt) and
  `previous` validates, the pointer rolls back to `previous` and the UI says
  so. If neither validates, the launcher reinstalls from the manifest.
- Disk space: free space under the root must be at least 2.5 x package size
  before download, else "not enough disk space" (nothing is touched).

## Extraction and validation

All platforms reject any entry whose path is absolute, contains `..`, a
drive letter or a backslash escape, or resolves outside the staging dir; and
abort when the extracted total exceeds `MAX_EXTRACTED_BYTES` (4 GiB).

- **Windows**: Godot `ZIPReader`. Valid when `TheOldDays.exe` exists, is
  non-empty and starts with `MZ`.
- **macOS**: entries are listed and path-checked first (a symlink entry
  must have a relative target that stays inside the bundle and never goes
  up after going down, so it cannot pass through another link), then extracted with
  `/usr/bin/ditto -x -k` (keeps permissions and symlinks). Valid when:
  `TheOldDays.app/Contents/Info.plist` has `CFBundleIdentifier` =
  `game.theolddays.client` and `CFBundleShortVersionString` = the manifest
  version; `Contents/MacOS/<CFBundleExecutable>` exists and is executable;
  the executable's Mach-O header says thin arm64 (read directly: `lipo` only
  exists with the Xcode command line tools, which players do not have; a
  universal or x86_64 binary is rejected); `/usr/bin/codesign --verify --deep
  --strict` passes. The launcher never modifies a bundle after extraction, so a future
  Developer ID signature and notarization ticket stay intact.

## Multiplayer compatibility

- The client sends one handshake string in the existing
  `_request_join(name, version)` RPC: `"<game_version>+proto.<N>"`, for
  example `0.6.0+proto.2`. The RPC signature and the set of RPCs in
  `network.gd` do not change, so 0.5.0 peers still parse each other's
  messages.
- A string without `+proto.` is a pre-launcher client (0.5.0): protocol 1.
- The server accepts a client when the protocol numbers are equal. It logs
  the client's game version, and does not compare it.
- Reject message, shown in the client's menu: "This server needs a newer
  game (network protocol N, yours M). Please update with the launcher." (or
  "... needs an older game ..." / "the server is out of date" when the client
  is ahead).
- A 0.5.0 server rejects a new client with its old exact-match message
  ("Version mismatch: host has 0.5.0, you have 0.6.0+proto.2").
- The launcher never updates the dedicated server. Server releases stay on
  `tools/export_server.sh` + `tools/build_server_image.sh`.

## User data

Settings and future saves live in Godot's `user://`:
`%APPDATA%\Godot\app_userdata\The Old Days\` and
`~/Library/Application Support/Godot/app_userdata/The Old Days/`. That is
outside the install root, so installs, updates, rollbacks and pruning never
touch it. The launcher keeps nothing of the player's in `versions/`.

## Decisions

- **Launcher is a second Godot project** (`launcher/`): same language and
  theme as the game, one codebase, and Godot already has HTTPS, Range
  requests, streaming SHA-256, RSA verification and zip reading. Go was the
  fallback and was not needed.
- **Side-by-side versions + pointer file** instead of replacing a bundle in
  place: nothing running is ever overwritten, rollback is a pointer change,
  and no helper process is needed.
- **No launcher self-update**: `min_launcher_version` + a download link.
  Swapping the running launcher needs a helper process on both platforms;
  not worth it until the launcher changes often.
- **Hosting: a static nginx container on Coolify** (`docker/update-server/`).
  GitHub Releases was ruled out: the repository is private, so its release
  assets need a token.
- **The handshake string carries the protocol** rather than a new RPC
  argument: Godot numbers RPCs by sorted name and checks argument counts, so
  a new argument or RPC would make old and new peers drop each other's
  messages instead of showing a reason.
