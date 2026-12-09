class_name ChatMessage
extends RefCounted
## One line in the chat history. The kind says who it comes from, so the UI
## can draw a player's words, the server's notices and command answers
## differently, and nothing else has to pretend to be a player.

enum Kind {
	## Something a player said. [member sender_id] and [member sender_name]
	## are the server's (taken from the connection, never from the message).
	PLAYER,
	## A notice from the game or the server ("Alice joined.").
	SYSTEM,
	## The answer to a command this machine ran (shown only here).
	COMMAND_RESULT,
	## A command that could not run, or a line that could not be sent, and
	## why (shown only here).
	COMMAND_ERROR,
}

var kind := Kind.PLAYER
## The player's peer id for [constant Kind.PLAYER], otherwise 0.
var sender_id := 0
## The player's name for [constant Kind.PLAYER], otherwise "".
var sender_name := ""
var text := ""
## When it arrived on this machine (Time.get_ticks_msec).
var time_ms := 0


func _init(p_kind := Kind.PLAYER, p_text := "", p_sender_id := 0, p_sender_name := "") -> void:
	kind = p_kind
	text = p_text
	sender_id = p_sender_id
	sender_name = p_sender_name
	time_ms = Time.get_ticks_msec()


func is_from_player() -> bool:
	return kind == Kind.PLAYER
