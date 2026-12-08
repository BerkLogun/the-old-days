class_name LocalTest
extends Node
## Base for single-process test modules run by tests/test_local.gd.
##
## A module overrides [method run] (may await) and reports with [method check].
## The runner adds the module to the tree, awaits run(), and counts failures.
## Helpers here are shared by every module.

const MAIN_SCENE := "res://game/core/main.tscn"
const PLAYER_SCENE := "res://game/player/player.tscn"
const TEST_PORT := 7795

var failures := 0


## Module name for the --only filter, e.g. "items".
func module_name() -> String:
	return ""


## The tests. Override; may await.
func run() -> void:
	pass


func check(condition: bool, description: String) -> void:
	print("  [%s] %s" % ["ok" if condition else "FAIL", description])
	if not condition:
		failures += 1


# --- Shared helpers -----------------------------------------------------------

## Loads Main, hosts a session on TEST_PORT and returns Main.
func start_hosting() -> Main:
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(main)
	await get_tree().process_frame
	main._host("Tester", TEST_PORT)
	await get_tree().process_frame
	return main


## Leaves the session, waits until the port is free again, frees [param main].
func end_session(main: Main) -> void:
	Network.leave()
	if Network.is_closing():
		await Network.transport_closed
	main.queue_free()
	await get_tree().process_frame


func physics_steps(count: int) -> void:
	for i in count:
		await get_tree().physics_frame


func hold(action: StringName, steps: int) -> void:
	Input.action_press(action)
	await physics_steps(steps)
	Input.action_release(action)


func place(player: Player, position: Vector3, yaw: float) -> void:
	player.teleport(Transform3D(Basis(Vector3.UP, yaw), position))
	await physics_steps(30)  # settle on the ground


func seconds(time: float) -> void:
	await get_tree().create_timer(time).timeout


func menu_of(main: Main) -> MainMenu:
	for child in main.get_node("UI").get_children():
		if child is MainMenu:
			return child
	return null
