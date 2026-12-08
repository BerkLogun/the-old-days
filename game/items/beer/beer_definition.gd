class_name BeerDefinition
extends ItemDefinition
## A can of beer: open it, then sip until it's empty.
##
## State: { "open": bool, "sips_left": int }

const OPEN := &"open"
const SIP := &"sip"

@export var sips := 6
@export var open_time := 0.9
@export var sip_time := 2.2


func initial_state() -> Dictionary:
	return {"open": false, "sips_left": sips}


func check_use(_holder: ItemHolder, state: Dictionary) -> String:
	if state.open and state.sips_left <= 0:
		return "It's empty."
	return ""


func use(_holder: ItemHolder, state: Dictionary) -> StringName:
	if not state.open:
		state.open = true
		return OPEN
	state.sips_left -= 1
	return SIP


func use_verb(state: Dictionary) -> String:
	return "Drink" if state.open else "Open"


func duration_of(event: StringName) -> float:
	match event:
		OPEN:
			return open_time
		SIP:
			return sip_time
	return super(event)
