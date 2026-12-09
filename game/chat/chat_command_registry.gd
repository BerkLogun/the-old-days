class_name ChatCommandRegistry
extends RefCounted
## The slash commands this machine knows, and how a line of text becomes a
## command run. Pure logic: no networking, no UI, so the same registry works
## on a client, the listen host and the dedicated server, and in tests.
##
## Systems add their commands with [method register] on every machine (the
## client needs them to explain usage and list them in /help, the server to
## run the ones marked [constant ChatCommand.Where.SERVER]). The chat core is
## never edited to add one. See docs/CHAT.md, "Adding a command".

const PREFIX := "/"
const UNKNOWN_TEXT := "Unknown command. Use /help to see available commands."
const EMPTY_TEXT := "Type a command after /. Use /help to see available commands."
## Command names: lower-case letters, digits, "_" and "-".
const NAME_PATTERN := "^[a-z0-9_-]+$"

## A typed command split up: [member name] (lower case, no slash) and the
## words after it.
class Parsed:
	extends RefCounted
	var name := ""
	var args := PackedStringArray()
	var raw_args := ""

var _commands: Dictionary[String, ChatCommand] = {}
var _name_regex := RegEx.create_from_string(NAME_PATTERN)


## True if [param text] (already trimmed) is a command rather than a message.
static func is_command(text: String) -> bool:
	return text.begins_with(PREFIX)


## Splits "/name a b" into name and arguments. The name is lower-cased.
static func parse(text: String) -> Parsed:
	var parsed := Parsed.new()
	var body := text.strip_edges().trim_prefix(PREFIX)
	var space := _first_space(body)
	if space < 0:
		parsed.name = body.to_lower()
		return parsed
	parsed.name = body.left(space).to_lower()
	parsed.raw_args = body.substr(space).strip_edges()
	parsed.args = parsed.raw_args.split(" ", false)
	return parsed


## Adds [param command]. Returns false (and changes nothing) if its name is
## not valid or already taken.
func register(command: ChatCommand) -> bool:
	if command == null or _name_regex.search(command.name) == null:
		push_error("ChatCommandRegistry: invalid command name \"%s\"." % (command.name if command else ""))
		return false
	if _commands.has(command.name):
		push_error("ChatCommandRegistry: /%s is already registered." % command.name)
		return false
	if not command.handler.is_valid():
		push_error("ChatCommandRegistry: /%s has no handler." % command.name)
		return false
	_commands[command.name] = command
	return true


## Removes the command called [param command_name], if there is one.
func unregister(command_name: String) -> void:
	_commands.erase(command_name.to_lower())


## The command called [param command_name] (no slash), or null.
func find(command_name: String) -> ChatCommand:
	return _commands.get(command_name.to_lower())


## Every command [param permission] may run, by name. For /help and, later,
## autocomplete.
func get_commands(permission := ChatCommand.Permission.SERVER) -> Array[ChatCommand]:
	var names := _commands.keys()
	names.sort()
	var found: Array[ChatCommand] = []
	for command_name: String in names:
		var command := _commands[command_name]
		if command.permission <= permission:
			found.append(command)
	return found


## "" if [param command] may run with [param permission] and [param args],
## otherwise why not.
func check(command: ChatCommand, permission: ChatCommand.Permission, args: PackedStringArray) -> String:
	if command.permission > permission:
		return "You are not allowed to use /%s." % command.name
	if args.size() < command.min_args or (command.max_args >= 0 and args.size() > command.max_args):
		return "Usage: %s" % command.usage
	return ""


## Checks and runs [param command] for [param call] (filled in except for
## the command). Always returns a result; a handler that returns something
## else counts as an error.
func execute(command: ChatCommand, call: ChatCommand.Call) -> ChatCommand.Result:
	var reason := check(command, call.permission, call.args)
	if not reason.is_empty():
		return ChatCommand.error(reason)
	if not command.handler.is_valid():
		# Its system was freed without unregistering it.
		return ChatCommand.error("/%s is not available right now." % command.name)
	call.command = command
	var result: Variant = command.handler.call(call)
	if result is ChatCommand.Result:
		return result
	push_error("ChatCommandRegistry: /%s did not return a ChatCommand.Result." % command.name)
	return ChatCommand.error("/%s failed." % command.name)


static func _first_space(text: String) -> int:
	for i in text.length():
		if text[i] == " " or text[i] == "\t":
			return i
	return -1
