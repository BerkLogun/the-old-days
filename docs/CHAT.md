# Text chat and commands

Players type in a chat box in the bottom-left corner. A line that starts with
`/` is a command, and anything else goes to everyone. The server decides who
said what. The same code runs on clients, the listen host and the dedicated
server, which has no UI. Code overview: [ARCHITECTURE.md](ARCHITECTURE.md).
How it travels: [NETWORKING.md](NETWORKING.md).

## Using it

| Key | What it does |
|---|---|
| Enter | opens the chat (the `open_chat` action: Enter or keypad Enter) |
| Enter while typing | sends the line and closes the chat (an empty line just closes it) |
| Esc while typing | closes the chat without sending (it does not open the Esc menu) |

While the chat is open your character doesn't move or act and the mouse is
free, as with the Esc menu. Closing the chat gives control back. Lines fade
out a few seconds after they arrive and all come back while the chat is open.
`/help` lists the commands you can use.

## The parts

All of them are in `game/chat/`.

| Part | Does | Doesn't |
|---|---|---|
| `ChatBox` (`chat_box.tscn`) | opens and closes, takes the typed line, draws the last few lines by kind, fades old ones | know about the network or commands; it calls `ChatService.submit` and listens to `message_added` |
| `ChatService` (`World/Chat`) | the dispatcher (`submit`), the history (capped), server checks, the RPCs, join and leave notices, permissions | draw anything; it runs on the dedicated server as is |
| `ChatCommandRegistry` (`ChatService.commands`) | registers commands, parses `/name args`, checks permission and argument count, runs the handler, returns a result | network or UI work: pure logic |
| `ChatCommand` | one command: name, description, usage, argument counts, permission, where it runs, handler | — |
| `ChatMessage` | one history line: kind, sender id and name (players only), text, arrival time | — |

`Main` creates the `ChatBox` next to the HUD (never on a dedicated server),
binds it to `World.get_chat()` and switches the player's input off while it
is open. `Main` is already the one place that switches player input, for the
Esc menu.

Message kinds (`ChatMessage.Kind`): `PLAYER` (someone's words, with their
server-given name), `SYSTEM` (notices such as "Alice joined."),
`COMMAND_RESULT` and `COMMAND_ERROR` (answers to your own commands, shown
only to you). Each kind is drawn in its own colour. A notice or a command
answer never has a player's name.

## A message, start to finish

```
client                                    server (peer 1)
submit("hi")  trims, not empty, no "/"
_send_message("hi")  ------------------>  sender = get_remote_sender_id()
                                          name = Network roster (not a player: refused)
                                          cleaned, 1-200 characters (else refused)
                                          print "[Chat] Alice: hi"
              <------------------------   _deliver_message(id, "Alice", "hi") to every player
message_added -> ChatBox draws it         (listen host: added to its own history too)
```

- The client never sends a name. `_deliver_message`, `_deliver_notice` and
  `_command_reply` are `authority` RPCs, so only the server can call them.
  Godot's server relay is off, so a client can't reach another client at
  all.
- New lines, line separators and other control characters become spaces
  on both ends, and invisible format characters (direction overrides,
  zero-width) are removed, so a message can't fake a second line or reorder
  itself. Player names get the same cleaning when they join, and the host
  numbers a name that is already taken ("Alice 2"), so nobody can pass for
  someone else. Text is drawn without BBCode, so
  `[color=red]` shows as typed.
- On a listen host the host's own lines go through the same check
  (`_accept_message` with the host's id) without a network hop. On a
  dedicated server, which has no player, nothing is added to its history.
  It only logs the line and passes it on.
- If a player leaves while a line is on its way, the server refuses lines
  from a peer that is no longer in the roster. It sends only to players who
  are still connected. Everyone left sees "Name left."
- Cost: one reliable RPC up and one down per player for each line, on
  channel 0. Nothing in the chat runs per frame. Each machine keeps
  `history_limit` lines (50) and the box draws `visible_lines` (8) from a
  fixed set of nodes.

## Commands

```
"/help foo"  -> ChatCommandRegistry.parse      name "help", args ["foo"]
             -> registry.find("help")          unknown: "Unknown command. Use /help to see available commands."
             -> where == LOCAL:  check permission and args, run here, show the result
                where == SERVER: check args here (fast feedback), send _request_command("/...")
                                 server: sender from the connection, its permission_of(sender),
                                 check again, run, _command_reply(ok, text) to the caller only
             -> COMMAND_RESULT / COMMAND_ERROR line in the caller's chat
```

**Permissions** (`ChatCommand.Permission`, ordered): `PLAYER` < `ADMIN` <
`SERVER`. Only the server decides a caller's level (`ChatService.permission_of`):

- the listen host is `ADMIN`;
- the dedicated server itself is `SERVER` (through `run_as_server`, for a
  console later);
- everyone else is `PLAYER`.

A client can't claim more. A client runs `LOCAL` commands with `PLAYER`
level. The server never runs a `LOCAL` command for a client.

**Where a command runs** (`ChatCommand.Where`): `LOCAL` runs on the machine
that typed it, with no network: help, and anything that changes only what
you see. `SERVER` runs on the server and must be used for anything that
changes shared game state.

The only command today is **/help** (`LOCAL`). `/help` lists what you may
use, with usage and description, and `/help <command>` describes one.

### Adding a command

Register it from the system it belongs to, on every machine. The client
needs it for `/help` and usage errors, and the server needs it to run
`SERVER` commands. The chat files don't change. For example, a future
vehicle system:

```gdscript
func _ready() -> void:
	var chat := (get_tree().get_first_node_in_group(World.GROUP) as World).get_chat()
	chat.commands.register(ChatCommand.new("horn", "Sounds your vehicle's horn.", _horn_command)
			.on_server())                                   # changes shared state: server
	chat.commands.register(ChatCommand.new("respawn_car", "Puts a car back on the road.",
			_respawn_command, "/respawn_car <id>")
			.takes_args(1, 1).needs(ChatCommand.Permission.ADMIN).on_server())


func _horn_command(call: ChatCommand.Call) -> ChatCommand.Result:
	# Runs on the server; call.caller_id comes from the connection.
	var world := get_tree().get_first_node_in_group(World.GROUP) as World
	var player := world.get_node_or_null("Players/%d" % call.caller_id) as Player
	if player == null:
		return ChatCommand.error("You are not in a vehicle.")
	...
	return ChatCommand.ok()  # an empty text shows nothing
```

A system that can be freed before the World should
`chat.commands.unregister("horn")` in its `_exit_tree` (a command whose
handler is gone answers "not available" instead of running).

What a handler gets in `ChatCommand.Call`: `caller_id`, `permission` (decided
by the machine running it), `args` (words), `raw_args` (the rest of the line,
for free text such as `/me waves`), `chat` (to `announce` or read the
registry). It returns `ChatCommand.ok(text)` or `ChatCommand.error(text)`.
`registry.get_commands(permission)` lists commands with their metadata, for
autocomplete later.

## Where future features go

- **Whisper / private messages:** a `SERVER` command that delivers to one
  peer. It needs a new message kind and an `_deliver_*` RPC sent to that
  peer only.
- **Emotes / roleplay (`/me`):** a `SERVER` command whose handler sends a
  new kind (or `SYSTEM`) to everyone.
- **Proximity chat:** a filter in `_accept_message` (where `_recipients` is
  chosen) using the players' positions on the server.
- **Admin commands and admins on a dedicated server:** an admin list in the
  server's configuration read by `permission_of`. Commands just use
  `.needs(ChatCommand.Permission.ADMIN)`.
- **Server announcements:** `ChatService.announce(text)` exists.
- **Autocomplete and suggestions:** read `commands.get_commands(local_permission())`.
- **Rich presentation:** `ChatBox` draws from `ChatMessage.kind`. Add the
  style there.
- **Persistence:** history is in memory only. A storage backend would save
  `get_history()`.

## Not built (on purpose)

No spam detection, rate limiting, moderation, profanity filter, reports, or
saved history. They are out of scope for this step. The project's
`RateLimiter` (used for item and interaction requests) is one line away when
flood protection is wanted: see the limits in NETWORKING.md.

## Tests

- `tests/local/test_chat.gd` covers the dispatcher, parser, registry,
  permissions, history limit, and listen-host and dedicated-server routing.
- `tests/local/test_chat_ui.gd` covers the box, the keys and input gating.
- `tests/run_chat_test.sh` uses real processes: a listen host with 2
  clients, then a dedicated server with clients joining, leaving and trying
  to forge messages.
