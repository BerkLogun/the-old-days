# Server List Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The main menu lists servers (from the update server, with a built-in fallback) and joins one with a click, and remembers name / last address / port.

**Architecture:** A pure `ServerList` script parses and validates the list and reads/writes its cache. `MainMenu` fetches the list with an `HTTPRequest` child, draws one row per server and keeps the manual row. `Settings` stores the remembered fields. nginx on the update server serves one more path.

**Tech Stack:** Godot 4.7.2 GDScript, nginx (update-server image).

**Spec:** docs/superpowers/specs/2026-12-11-server-list-design.md

## Global Constraints

- List URL: `https://olddays-updates.berkod.dev/servers.json`; format `{"version": 1, "servers": [{"name", "address", "port"}]}`.
- Built-in entry: name "The Old Days", address "92.5.57.199", port 7777.
- At most 20 entries; port 1024–65535; address non-empty, no spaces; name trimmed, capped at 32 chars, empty name → address.
- No game-server or protocol change (PROTOCOL_VERSION stays 3). Game version 0.9.0.
- Tests never read/write the player's user://settings.cfg or user://servers_cache.json, and make no network request.
- Menu text in English.

## Review Focus

- Update server unreachable / slow / returns HTML or 404 → built-in or cached list stays, no error dialog, Join still works.
- Malformed JSON, wrong `version`, entries of wrong types → skipped, never a script error.
- Fetch answer arrives after the player already clicked Join (menu hidden/freed) → nothing breaks.
- Remembered name with spaces / over-long name in settings.cfg → sanitized on load.
- Pressing a server row's Join with an empty name → "Enter a name first." like the manual Join.

---

### Task 1: ServerList parsing, validation and cache

**Files:** Create `game/network/server_list.gd`; Test `tests/local/test_server_list.gd` (add to `tests/test_local.gd` MODULES).

**Interfaces — Produces:**
- `class_name ServerList extends RefCounted`
- `const URL := "https://olddays-updates.berkod.dev/servers.json"`, `const MAX_SERVERS := 20`, `const MAX_NAME_LENGTH := 32`, `const FORMAT_VERSION := 1`
- `static func built_in() -> Array[Dictionary]` (each `{name: String, address: String, port: int}`)
- `static func parse(text: String) -> Array[Dictionary]` — `[]` when unusable
- `static func load_cache(path: String) -> Array[Dictionary]`, `static func save_cache(path: String, servers: Array[Dictionary]) -> Error`

- [ ] Tests: valid file parses; bad JSON / wrong version / non-array → `[]`; bad entries skipped (port 80, "a b" address, port as string "7777" rejected, float 7777.0 accepted); >20 entries capped; blank name → address; cache round-trip; missing cache → `[]`.
- [ ] Implement; run `Godot --headless --path . res://tests/test_local.tscn -- --only=server_list`; commit.

### Task 2: Remembered menu fields in Settings

**Files:** Modify `game/core/settings.gd`; Test in `tests/local/test_server_list.gd`.

**Produces:** `var last_player_name := ""`, `var last_address := ""`, `var last_port := 7777` saved under `[menu]` keys `player_name`, `address`, `port`; reset() clears them; load validates types (name sanitized via NetworkSession.sanitize_player_name, port via range check).

- [ ] Tests: save→load round-trip; wrong types keep defaults. Implement; run; commit.

### Task 3: Menu shows the list, joins by click, remembers

**Files:** Modify `game/ui/main_menu.gd`, `game/ui/main_menu.tscn`, `tests/test_local.gd` (isolate cache + URL), `tests/local/test_menu.gd`.

**Produces on MainMenu:** `static var list_url := ServerList.URL`, `static var cache_path := "user://servers_cache.json"` (tests set `""` / a test path), `func show_servers(servers: Array[Dictionary]) -> void`, a `%ServerRows` VBoxContainer; each row has a Join button; `join_requested` is reused. Fields prefilled from Settings on `_ready`; Settings saved on host/join request. Address default becomes the first list entry when nothing is remembered.

- [ ] Tests: menu shows built-in row on start with no URL; `show_servers` with 2 entries → 2 rows; row Join emits `join_requested(name, address, port)`; row Join with empty name rejected; join remembers name/address/port in Settings file; reopening menu prefills them; an answer to the fetch after the menu is freed doesn't error.
- [ ] Implement; run `--only=menu` and `--only=server_list`; commit.

### Task 4: Update server serves /servers.json; docs and version

**Files:** Modify `docker/update-server/nginx.conf`, `docker/update-server/test.sh`; Create `docker/update-server/servers.json`, `tools/release/publish_servers.sh`; Modify `project.godot` (0.9.0), `docs/UPDATE_SERVER.md`, `docs/PLAYING.md`.

- [ ] nginx: `location = /servers.json` with `Cache-Control: no-cache`, `application/json`. test.sh: 200 when present, 404 when absent.
- [ ] Run `docker/update-server/test.sh` (Docker) and the full local suite; commit.
- [ ] Live steps (image :2, Coolify redeploy, copying servers.json, 0.9.0 release) wait for the user's OK.
