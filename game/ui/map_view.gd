class_name MapView
extends Control
## The in-game map (M): a north-up map of the place ([MapInfo]) over the game,
## the local player as an arrow pointing where they look, everyone else as a
## dot with their name, a north arrow, a scale bar and the map's title.
##
## Pure UI, like the pause menu: Main opens and closes it (M again or Esc;
## [method Main.open_map]) and switches the player's input off meanwhile (no
## walking, the mouse is free); the game keeps running underneath.
##
## Opens centred on the player and keeps following them until the map is
## dragged; Space centres on them again. Mouse wheel or +/- zooms in steps of
## whole screen pixels per map pixel ([constant ZOOM_STEPS]), so the pixel-art
## map stays crisp at any window size; the texture is placed on whole screen
## pixels too.

const ZOOM_STEPS: Array[float] = [0.5, 1.0, 2.0, 3.0, 4.0, 6.0]
const DEFAULT_ZOOM_INDEX := 2
const BACKGROUND := Color8(34, 29, 25)
const ARROW_FILL := Color(1.0, 0.42, 0.22)
const ARROW_EDGE := Color(0.1, 0.07, 0.05)
const OTHER_FILL := Color(0.45, 0.78, 1.0)
const NAME_COLOR := Color(1.0, 0.95, 0.82)
const INK := Color(0.11, 0.094, 0.082, 0.85)
const GOLD := Color(0.93, 0.79, 0.45)
## The local player's arrow (canvas units, pointing up = facing).
const ARROW: Array[Vector2] = [Vector2(0, -15), Vector2(10, 11), Vector2(0, 5), Vector2(-10, 11)]
const OTHER_RADIUS := 5.0
const NAME_FONT_SIZE := 14
const SCALE_BAR_METRES: Array[int] = [5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000]
const SCALE_BAR_MIN := 60.0

var _info: MapInfo
var _world: World
var _zoom_index := DEFAULT_ZOOM_INDEX
## Map pixel shown at the canvas centre.
var _center := Vector2.ZERO
## Centre on the local player every frame (until the map is dragged).
var _follow := true
var _dragging := false

@onready var _canvas: Control = %Canvas
@onready var _title: Label = %Title
@onready var _attribution: Label = %Attribution


func _ready() -> void:
	_canvas.draw.connect(_draw_canvas)
	_canvas.gui_input.connect(_on_canvas_input)
	_canvas.resized.connect(_canvas.queue_redraw)
	_apply_zoom()


## What to show: [param info] for the world [param world] (players are read
## from it every frame).
func setup(info: MapInfo, world: World) -> void:
	_info = info
	_world = world
	_title.text = info.title if not info.title.is_empty() else info.map_id
	_attribution.text = info.attribution
	recenter()


## Centres on the local player again and keeps following them.
func recenter() -> void:
	_follow = true
	_update_follow()
	_canvas.queue_redraw()


func get_info() -> MapInfo:
	return _info


## Screen pixels per map pixel.
func get_zoom() -> float:
	return ZOOM_STEPS[_zoom_index]


func set_zoom_index(index: int, anchor := Vector2.INF) -> void:
	index = clampi(index, 0, ZOOM_STEPS.size() - 1)
	if index == _zoom_index:
		return
	var keep := Vector2.ZERO
	if anchor != Vector2.INF:
		keep = canvas_to_map(anchor)
	_zoom_index = index
	if anchor != Vector2.INF:
		# The map pixel under the anchor (the mouse) stays under it.
		_center = keep - (anchor - _canvas.size / 2.0) / _view_scale()
		_follow = false
		_clamp_center()
	_apply_zoom()


func zoom_in(anchor := Vector2.INF) -> void:
	set_zoom_index(_zoom_index + 1, anchor)


func zoom_out(anchor := Vector2.INF) -> void:
	set_zoom_index(_zoom_index - 1, anchor)


func get_center() -> Vector2:
	return _center


func is_following() -> bool:
	return _follow


## Canvas position (its local units) of map pixel [param pixel].
func map_to_canvas(pixel: Vector2) -> Vector2:
	return _origin() + pixel * _view_scale()


## Map pixel under canvas position [param point].
func canvas_to_map(point: Vector2) -> Vector2:
	return (point - _origin()) / _view_scale()


## Where the local player's arrow is drawn (canvas units), or Vector2.INF.
func get_marker_position() -> Vector2:
	var player := _local_player()
	return map_to_canvas(_info.world_to_pixel(player.get_visual_position())) if player != null else Vector2.INF


## The arrow's rotation (radians, clockwise on screen from pointing up).
func get_marker_rotation() -> float:
	var player := _local_player()
	return -player.get_look().x if player != null else 0.0


## The map canvas (for tests and screenshots).
func get_map_canvas() -> Control:
	return _canvas


func _process(_delta: float) -> void:
	_update_follow()
	_canvas.queue_redraw()


func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed:
		return
	match key.keycode:
		KEY_EQUAL, KEY_PLUS, KEY_KP_ADD:
			zoom_in()
		KEY_MINUS, KEY_KP_SUBTRACT:
			zoom_out()
		KEY_SPACE:
			recenter()
		_:
			return
	get_viewport().set_input_as_handled()


func _on_canvas_input(event: InputEvent) -> void:
	var button := event as InputEventMouseButton
	if button != null:
		if button.pressed and button.button_index == MOUSE_BUTTON_WHEEL_UP:
			zoom_in(button.position)
		elif button.pressed and button.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			zoom_out(button.position)
		elif button.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
			_dragging = button.pressed
		_canvas.accept_event()
		return
	var motion := event as InputEventMouseMotion
	if motion != null and _dragging:
		_center -= motion.relative / _view_scale()
		_follow = false
		_clamp_center()
		_canvas.accept_event()


func _local_player() -> Player:
	return _world.get_local_player() if is_instance_valid(_world) else null


func _update_follow() -> void:
	var player := _local_player()
	if _follow and player != null and _info != null:
		_center = _info.world_to_pixel(player.get_visual_position())


func _clamp_center() -> void:
	if _info != null and _info.texture != null:
		_center = _center.clamp(Vector2.ZERO, Vector2(_info.texture.get_size()))


func _apply_zoom() -> void:
	# Magnified pixel art stays sharp; shrunk it is averaged instead of losing lines.
	_canvas.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST if get_zoom() >= 1.0 \
			else CanvasItem.TEXTURE_FILTER_LINEAR
	_canvas.queue_redraw()


## Canvas-to-screen transform (the window's stretch included).
func _screen_transform() -> Transform2D:
	return _canvas.get_viewport().get_final_transform() * _canvas.get_global_transform_with_canvas()


## Canvas units per map pixel: [method get_zoom] screen pixels whatever the UI scale.
func _view_scale() -> float:
	var screen := _screen_transform().get_scale().x
	return get_zoom() / (screen if screen > 0.0 else 1.0)


## Canvas position of map pixel (0, 0), on a whole screen pixel.
func _origin() -> Vector2:
	var origin := _canvas.size / 2.0 - _center * _view_scale()
	var to_screen := _screen_transform()
	return to_screen.affine_inverse() * (to_screen * origin).round()


func _draw_canvas() -> void:
	var area := _canvas.size
	_canvas.draw_rect(Rect2(Vector2.ZERO, area), BACKGROUND)
	if _info == null:
		return
	var s := _view_scale()
	_canvas.draw_texture_rect(_info.texture, Rect2(_origin(), _info.texture.get_size() * s), false)
	var font := get_theme_default_font()
	var local := _local_player()
	if is_instance_valid(_world):
		var players := _world.get_node_or_null("Players")
		if players != null:
			for child in players.get_children():
				var other := child as Player
				if other == null or other == local:
					continue
				var at := map_to_canvas(_info.world_to_pixel(other.get_visual_position()))
				_canvas.draw_circle(at, OTHER_RADIUS + 1.5, ARROW_EDGE)
				_canvas.draw_circle(at, OTHER_RADIUS, OTHER_FILL)
				var label := other.player_name
				if not label.is_empty():
					var w := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, NAME_FONT_SIZE).x
					var p := at + Vector2(-w / 2.0, -OTHER_RADIUS - 6.0)
					_canvas.draw_string_outline(font, p, label, HORIZONTAL_ALIGNMENT_LEFT, -1, NAME_FONT_SIZE, 4,
							ARROW_EDGE)
					_canvas.draw_string(font, p, label, HORIZONTAL_ALIGNMENT_LEFT, -1, NAME_FONT_SIZE, NAME_COLOR)
	if local != null:
		var at := get_marker_position()
		var turn := get_marker_rotation()
		var points := PackedVector2Array()
		for v in ARROW:
			points.append(at + v.rotated(turn))
		_canvas.draw_colored_polygon(points, ARROW_FILL)
		points.append(points[0])
		_canvas.draw_polyline(points, ARROW_EDGE, 2.5)
		_canvas.draw_circle(at, 2.0, ARROW_EDGE)
	_draw_north_arrow(font, Vector2(area.x - 30.0, 18.0))
	_draw_scale_bar(font, Vector2(16.0, area.y - 18.0), s)


func _draw_north_arrow(font: Font, top: Vector2) -> void:
	_canvas.draw_rect(Rect2(top + Vector2(-16, -8), Vector2(32, 52)), INK)
	var tri := PackedVector2Array([top + Vector2(0, 0), top + Vector2(8, 20), top + Vector2(0, 15),
			top + Vector2(-8, 20)])
	_canvas.draw_colored_polygon(tri, GOLD)
	var w := font.get_string_size("N", HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x
	_canvas.draw_string(font, top + Vector2(-w / 2.0, 39), "N", HORIZONTAL_ALIGNMENT_LEFT, -1, 16, GOLD)


func _draw_scale_bar(font: Font, bottom_left: Vector2, view_scale: float) -> void:
	var canvas_per_metre := view_scale / _info.metres_per_pixel
	var metres := SCALE_BAR_METRES[-1]
	for m in SCALE_BAR_METRES:
		if m * canvas_per_metre >= SCALE_BAR_MIN:
			metres = m
			break
	var length := metres * canvas_per_metre
	var text := "%d m" % metres if metres < 1000 else "%d km" % int(metres / 1000.0)
	_canvas.draw_rect(Rect2(bottom_left + Vector2(-8, -26), Vector2(length + 16, 34)), INK)
	var y := bottom_left.y - 2.0
	_canvas.draw_rect(Rect2(bottom_left.x, y - 4.0, length / 2.0, 4.0), NAME_COLOR)
	_canvas.draw_rect(Rect2(bottom_left.x + length / 2.0, y - 4.0, length / 2.0, 4.0), ARROW_EDGE)
	_canvas.draw_rect(Rect2(bottom_left.x, y - 4.0, length, 4.0), NAME_COLOR, false, 1.0)
	_canvas.draw_string(font, Vector2(bottom_left.x, y - 9.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, NAME_COLOR)
