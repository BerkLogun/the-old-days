class_name CigaretteDefinition
extends ItemDefinition
## A cigarette: light it (needs a lighter), then take drags until it's done.
## A lit cigarette can't be put away: smoke it or flick it away.
##
## State: { "lit": bool, "drags_left": int }

const LIGHT := &"light"
const DRAG := &"drag"

@export var drags := 10
## What lights it.
@export var lighter_id := &"lighter"
@export var light_time := 1.8
@export var drag_time := 2.6
## The next drag may follow this long into a drag, while the cigarette is
## still at the lips (CigaretteModel lowers it at DRAG_LOWER_AT).
@export var drag_continue_at := 1.1
## Nicotine in one drag (Intoxication units; a cigarette is 10 drags).
@export var nicotine_per_drag := 1.0


func initial_state() -> Dictionary:
	return {"lit": false, "drags_left": drags}


func check_use(holder: ItemHolder, state: Dictionary) -> String:
	if not state.lit and not holder.has_item(lighter_id):
		return "No lighter."
	if state.lit and state.drags_left <= 0:
		return "It's finished."
	return ""


func use(_holder: ItemHolder, state: Dictionary) -> StringName:
	if not state.lit:
		state.lit = true
		return LIGHT
	state.drags_left -= 1
	return DRAG


func check_put_away(state: Dictionary, swapping: bool) -> String:
	if not state.lit:
		return ""
	return "Finish your cigarette or flick it away first." if swapping else "Finish it or flick it away first."


## A dropped lit cigarette is a butt: it stays where it was flicked.
func check_pick_up(state: Dictionary) -> String:
	return "Leave it, it's a butt." if state.lit else ""


func use_verb(state: Dictionary) -> String:
	return "Smoke" if state.lit else "Light it"


func drop_verb(state: Dictionary) -> String:
	return "Flick it" if state.lit else "Drop"


func intake(event: StringName) -> Dictionary:
	return {Intoxication.NICOTINE: nicotine_per_drag} if event == DRAG else {}


func continue_after(event: StringName) -> float:
	return drag_continue_at if event == DRAG else -1.0


func duration_of(event: StringName) -> float:
	match event:
		LIGHT:
			return light_time
		DRAG:
			return drag_time
	return super(event)


## How much is left, 0..1.
func remaining(state: Dictionary) -> float:
	return float(state.get("drags_left", drags)) / drags
