class_name ChatCommand
extends RefCounted
## A slash command ("/help"): what it is called, what it says about itself,
## who may run it, where it runs, and the function that does it. Register one
## with [method ChatCommandRegistry.register] (the World's chat:
## [code]world.get_chat().commands[/code]) on every machine, usually from the
## [code]_ready[/code] of the system it belongs to. See docs/CHAT.md.

## Who may run a command. Ordered: a caller may run anything at or below
## their own level. The server decides a caller's level
## ([method ChatService.permission_of]); a client's own claim never counts.
enum Permission {
	## Every player.
	PLAYER,
	## The listen-server host; on a dedicated server nobody yet.
	ADMIN,
	## The server itself only (its console, its own code).
	SERVER,
}

## Where a command runs.
enum Where {
	## On the machine that typed it, without asking the server (help,
	## settings, anything that changes only what this player sees).
	LOCAL,
	## Sent to the server, which checks the caller's permission and runs it
	## there; the answer comes back to the caller only. Anything that changes
	## shared game state must be this.
	SERVER,
}

## One way of running a command: who, with what. Handed to [member handler].
class Call:
	extends RefCounted
	## The command being run.
	var command: ChatCommand
	## Peer id of the caller (1: the listen host, or the server itself).
	var caller_id := 0
	## The caller's permission as this machine knows it (on the server: the
	## server's own decision).
	var permission := Permission.PLAYER
	## The words after the command name.
	var args := PackedStringArray()
	## Everything after the command name as typed (trimmed), for commands
	## that take free text ("/me waves at everyone").
	var raw_args := ""
	## The chat that runs it (to post messages, read the registry).
	var chat: ChatService

## What running a command gave: shown to the caller as a command result, or
## as a command error when [member ok] is false. An empty text shows nothing.
class Result:
	extends RefCounted
	var ok := true
	var text := ""

	func _init(p_ok := true, p_text := "") -> void:
		ok = p_ok
		text = p_text

## Name without the slash, lower case ("help").
var name := ""
## One line about what it does, for /help.
var description := ""
## How to type it, for /help and usage errors ("/help [command]").
var usage := ""
## Fewest and most words after the name (-1: no limit).
var min_args := 0
var max_args := 0
var permission := Permission.PLAYER
var where := Where.LOCAL
## Called with a [ChatCommand.Call]; returns a [ChatCommand.Result] (see
## [method ok] / [method error]).
var handler: Callable


func _init(p_name: String, p_description: String, p_handler: Callable, p_usage := "") -> void:
	name = p_name.to_lower()
	description = p_description
	handler = p_handler
	usage = p_usage if not p_usage.is_empty() else "/" + name


## A successful result with [param text] to show the caller.
static func ok(text := "") -> Result:
	return Result.new(true, text)


## A failed result with [param text] to show the caller.
static func error(text: String) -> Result:
	return Result.new(false, text)


## Builder: the number of words after the name ([param most] -1: no limit).
func takes_args(least: int, most: int) -> ChatCommand:
	min_args = least
	max_args = most
	return self


## Builder: who may run it.
func needs(level: Permission) -> ChatCommand:
	permission = level
	return self


## Builder: run it on the server (see [constant Where.SERVER]).
func on_server() -> ChatCommand:
	where = Where.SERVER
	return self
