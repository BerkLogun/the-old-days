class_name VoiceLevelMeter
extends Control
## A horizontal microphone level meter with an optional mark where the
## open-mic gate opens. Levels are linear (0..1, as VoiceClient reports them)
## but drawn on a decibel scale from [constant FLOOR_DB] to 0 dB: speech
## peaks sit around -30..-6 dB, which a linear bar would squeeze into its
## first few pixels.
##
## Redraws only when what it shows changes.

const FLOOR_DB := -60.0
## How fast the bar falls back (fraction of the scale per second), so short
## peaks stay readable instead of flickering.
const FALL_PER_SECOND := 1.5

const BACKGROUND := Color(0.08, 0.06, 0.05, 0.9)
const BORDER := Color(0.79, 0.69, 0.53, 1)
const BAR := Color(0.79, 0.69, 0.53, 1)
## The bar above the open-mic mark: this would be sent.
const BAR_ACTIVE := Color(1.0, 0.72, 0.42, 1)
const MARK := Color(0.93, 0.79, 0.45, 1)

## The shown level, 0..1 of the meter's width (already on the dB scale).
var _shown := 0.0
## The open-mic mark, 0..1 of the width; negative hides it.
var _mark := -1.0


## Where [param linear] (0..1 amplitude) sits on the meter, 0..1.
static func position_of(linear: float) -> float:
	if linear <= 0.0:
		return 0.0
	return clampf((linear_to_db(linear) - FLOOR_DB) / -FLOOR_DB, 0.0, 1.0)


## Feeds the latest level; the bar jumps up and falls back slowly.
func update_level(linear: float, delta: float) -> void:
	var target := position_of(linear)
	var shown := maxf(target, _shown - FALL_PER_SECOND * delta)
	if not is_equal_approx(shown, _shown):
		_shown = shown
		queue_redraw()


## Shows the open-mic mark at [param linear]; a negative value hides it.
func set_mark(linear: float) -> void:
	var mark := position_of(linear) if linear >= 0.0 else -1.0
	if not is_equal_approx(mark, _mark):
		_mark = mark
		queue_redraw()


## Empties the meter at once (no microphone).
func clear() -> void:
	if _shown != 0.0:
		_shown = 0.0
		queue_redraw()


func get_shown_level() -> float:
	return _shown


func get_mark() -> float:
	return _mark


func _draw() -> void:
	var rect := Rect2(Vector2.ZERO, size)
	draw_rect(rect, BACKGROUND)
	var inner := rect.grow(-2.0)
	if _shown > 0.0:
		var width := inner.size.x * _shown
		var active_from := inner.size.x * _mark if _mark >= 0.0 else inner.size.x
		draw_rect(Rect2(inner.position, Vector2(minf(width, active_from), inner.size.y)), BAR)
		if width > active_from:
			draw_rect(Rect2(inner.position + Vector2(active_from, 0.0),
					Vector2(width - active_from, inner.size.y)), BAR_ACTIVE)
	if _mark >= 0.0:
		var x := inner.position.x + inner.size.x * _mark
		draw_rect(Rect2(x - 1.0, rect.position.y, 2.0, rect.size.y), MARK)
	draw_rect(rect, BORDER, false, 1.0)
