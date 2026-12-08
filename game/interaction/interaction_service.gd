class_name InteractionService
extends Node
## The one way to use things in the world (see Interactable). Lives in the
## World, so its path is the same on every machine.
##
## Any machine asks with [method request]; the host decides. It identifies the
## player from the connection (never from the message), and checks that the
## thing still exists, is within reach and allows it right now. Refusals are
## logged on the host and otherwise ignored: the asking player was already
## shown the reason locally (the checks run there first).

## How far a player can reach, from the eyes, in metres.
const REACH := 2.0
## The server is a little behind the asking player's own (predicted) view of
## where they stand: half a round trip plus its input buffer. Allow some extra
## distance for that: about 0.15 s of sprinting.
const LAG_TOLERANCE := 1.0
## The aiming ray stops at a thing's surface, but distances are measured to
## its centre: allow for its size.
const TARGET_SIZE := 0.4

## The World this belongs to (its parent).
var world: World:
	get:
		return get_parent() as World


## Asks the host to let [param player] use [param interactable]. Returns ""
## if the request was sent, otherwise why it wasn't (checked locally first).
func request(player: Player, interactable: Interactable) -> String:
	var reason := check(player, interactable, REACH + TARGET_SIZE)
	if not reason.is_empty():
		return reason
	var path := world.get_path_to(interactable)
	if multiplayer.is_server():
		_handle_request(multiplayer.get_unique_id(), path)
	else:
		_request.rpc_id(MultiplayerPeer.TARGET_PEER_SERVER, path)
	return ""


## "" if [param player] can use [param interactable] from where they are.
func check(player: Player, interactable: Interactable, reach: float) -> String:
	if not is_instance_valid(interactable) or not is_instance_valid(player):
		return "Nothing there."
	if player.get_eye_position().distance_to(interactable.global_position) > reach:
		return "Too far away."
	return interactable.check(player)


## Interaction requests per player (a key press each; far fewer in play).
var _limiter := RateLimiter.new("interaction requests", 8.0, 8.0)


@rpc("any_peer", "call_remote", "reliable")
func _request(path: NodePath) -> void:
	if multiplayer.is_server() and _limiter.allow(multiplayer.get_remote_sender_id()):
		_handle_request(multiplayer.get_remote_sender_id(), path)


func _handle_request(sender: int, path: NodePath) -> void:
	var player := world.get_node_or_null("Players/%d" % sender) as Player
	if player == null:
		return
	var interactable := world.get_node_or_null(path) as Interactable
	var reason := check(player, interactable, REACH + TARGET_SIZE + LAG_TOLERANCE)
	if not reason.is_empty():
		print("[Interaction] refused player %d at %s: %s" % [sender, path, reason])
		return
	interactable.interact(player)
