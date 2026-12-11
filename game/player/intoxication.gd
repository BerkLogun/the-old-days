class_name Intoxication
extends Node
## How tipsy and light-headed one player is, from what they drank and smoked.
##
## Purely cosmetic and kept on every machine on its own: it adds up the item
## events (ItemHolder.event_played) that every machine already hears, so it
## needs no network traffic and no protocol change. It moves nobody: the
## local player's camera sways and the screen wobbles (Player, retro_screen
## shader), other players' bodies sway (PlayerAnimator). Someone who joins
## later sees a player sober until their next sip; nothing is saved.
##
## Two levels, in item units (a sip of beer, a drag of a cigarette; see
## ItemDefinition.intake):
##   alcohol   goes in slowly (absorbed over a little while), wears off slowly
##   nicotine  hits at once (a head rush), wears off within a minute
##
## There is no ceiling: past "properly drunk" (level 1) every few more sips
## add another level, and the effects keep growing with it, into the absurd.
## It only wears off with time.

## Says how the player feels, on the local player only ("You feel tipsy.").
signal felt(text: String)

const ALCOHOL := &"alcohol"
const NICOTINE := &"nicotine"

## Drunk feelings, from the mildest: [level of drunkenness, what is said].
const DRUNK_FEELINGS := [
	[0.2, "You feel a bit tipsy."],
	[0.65, "You're getting drunk."],
	[1.5, "You're wasted."],
	[2.5, "The street won't stop spinning."],
	[4.0, "You can taste the colours."],
	[6.0, "You are one with the pavement."],
	[9.0, "You have seen the other side."],
]
## Head-rush feelings, the same way.
const HEAD_RUSH_FEELINGS := [[0.45, "Head rush..."], [1.5, "Your ears are ringing."], [3.0, "Your lungs are a chimney."]]
## A feeling is said again only after dropping this far below its level.
const FEELING_HYSTERESIS := 0.1

## Alcohol taken in per second, from what was drunk but not absorbed yet.
@export var absorb_rate := 0.3
## Alcohol worn off per second (one sip in 30 s).
@export var alcohol_decay := 1.0 / 30.0
## Drunkenness starts at this much alcohol and is "properly drunk" (level 1)
## at alcohol_full; past that, each alcohol_per_level more adds a level.
@export var alcohol_onset := 1.5
@export var alcohol_full := 8.0
@export var alcohol_per_level := 5.0
## Nicotine worn off per second.
@export var nicotine_decay := 1.0 / 6.0
## The head rush starts at this much nicotine, is level 1 at nicotine_full
## and keeps growing by a level per nicotine_per_level.
@export var nicotine_onset := 3.0
@export var nicotine_full := 6.0
@export var nicotine_per_level := 3.0

## Alcohol in the blood, in sips.
var alcohol := 0.0
## Drunk but not absorbed yet.
var alcohol_pending := 0.0
## Nicotine, in drags.
var nicotine := 0.0

var _said := {}
var _speaks := false


func _ready() -> void:
	var items := get_parent().get_node_or_null(^"Items") as ItemHolder
	if items != null:
		items.event_played.connect(_on_item_event)


## Called by the local Player: say how it feels (signal felt).
func set_local(local: bool) -> void:
	_speaks = local


## 0 sober, 1 properly drunk, and on without limit.
func drunkenness() -> float:
	return _level(alcohol, alcohol_onset, alcohol_full, alcohol_per_level)


## 0 none, 1 a strong head rush, and on without limit.
func head_rush() -> float:
	return _level(nicotine, nicotine_onset, nicotine_full, nicotine_per_level)


## How much the world sways (0 still, 1 a lot, more is absurd): mostly the
## drink, a little the smoke.
func dizziness() -> float:
	return drunkenness() + 0.5 * head_rush()


## Eases in from [param onset] to 1 at [param full], then a level per
## [param per_level] more.
static func _level(amount: float, onset: float, full: float, per_level: float) -> float:
	if amount <= full:
		return smoothstep(onset, full, amount)
	return 1.0 + (amount - full) / per_level


## Adds what an item event put in (see ItemDefinition.intake).
func take(intake: Dictionary) -> void:
	alcohol_pending += maxf(float(intake.get(ALCOHOL, 0.0)), 0.0)
	nicotine += maxf(float(intake.get(NICOTINE, 0.0)), 0.0)


## Sober again at once.
func sober_up() -> void:
	alcohol = 0.0
	alcohol_pending = 0.0
	nicotine = 0.0
	_said.clear()


func _process(delta: float) -> void:
	advance(delta)


## Lets [param seconds] pass: absorbing, wearing off.
func advance(seconds: float) -> void:
	var absorbed := minf(alcohol_pending, absorb_rate * seconds)
	alcohol_pending -= absorbed
	alcohol = maxf(alcohol + absorbed - alcohol_decay * seconds, 0.0)
	nicotine = maxf(nicotine - nicotine_decay * seconds, 0.0)
	if _speaks:
		_tell_feelings()


func _tell_feelings() -> void:
	var drunk := drunkenness()
	var strongest := ""
	for feeling: Array in DRUNK_FEELINGS:
		if _crossed(feeling, drunk):
			strongest = feeling[1]
	var rush := head_rush()
	var strongest_rush := ""
	for feeling: Array in HEAD_RUSH_FEELINGS:
		if _crossed(feeling, rush):
			strongest_rush = feeling[1]
	# One line at a time: the drink's, else the smoke's.
	if strongest.is_empty():
		strongest = strongest_rush
	if not strongest.is_empty():
		felt.emit(strongest)


## True once when [param level] first reaches the feeling's level (again
## after having dropped clearly below it).
func _crossed(feeling: Array, level: float) -> bool:
	var text: String = feeling[1]
	if level >= feeling[0] and not _said.has(text):
		_said[text] = true
		return true
	if level < feeling[0] - FEELING_HYSTERESIS:
		_said.erase(text)
	return false


func _on_item_event(item_id: StringName, event: StringName) -> void:
	var item := ItemCatalog.find(item_id)
	if item != null:
		take(item.intake(event))
