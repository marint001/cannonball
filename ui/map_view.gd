class_name MapView
extends Control
## The drawn map: roads, names, route and marks. Moves with the mouse and picks sections of road.

signal section_changed  ## The player picked or resized a section.
signal mark_clicked(id: String)
signal emptied  ## A click away from any road.

const COLORS := {
	"motorway": Color(0.96, 0.58, 0.26), "trunk": Color(0.98, 0.78, 0.40),
	"primary": Color(0.95, 0.90, 0.66), "secondary": Color(0.84, 0.85, 0.86),
}
const PLAIN := Color(0.70, 0.71, 0.72)
const SMALL := Color(0.42, 0.45, 0.47)
const LAND := Color(0.115, 0.135, 0.14)
const ROUTE := Color(0.25, 0.60, 1.0)
const PICKED := Color(1.0, 0.55, 0.05)
const OPEN_MARK := Color(0.96, 0.24, 0.24)
const FIXED_MARK := Color(0.25, 0.78, 0.38)
const THIN := {"motorway": 4.0, "trunk": 3.4, "primary": 2.8, "secondary": 2.0}
const ORDER := ["other", "secondary", "primary", "trunk", "motorway"]
const SMALL_FROM := 0.13  ## Pixels per metre at which small streets appear.
const MIN_ZOOM := 0.02
const MAX_ZOOM := 14.0
const CLICK := 6.0  ## Pixels the mouse may move during a click.
const HANDLE := 13.0

var map: RoadMap
var marks: RoadMarks
var section: RoadSection
var section_mark := ""  ## Id of the mark being edited, so it is not drawn twice.
var centre := Vector2.ZERO
var zoom := 0.6
var car := Vector2.ZERO
var car_heading := Vector2.UP
var start := Vector2.ZERO
var finish := Vector2.ZERO
var route := PackedVector2Array()

var _over := {}
var _press := Vector2.ZERO
var _pressed := false
var _panning := false
var _handle := -1
var _flight: Tween
var _layers := []
var _marks_layer := Control.new()


func _ready() -> void:
	clip_contents = true
	focus_mode = Control.FOCUS_CLICK
	_marks_layer.set_anchors_preset(Control.PRESET_FULL_RECT)
	_marks_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_marks_layer.draw.connect(_draw_top)
	add_child(_marks_layer)
	resized.connect(refresh)
	mouse_exited.connect(func() -> void:
			_over = {}
			_marks_layer.queue_redraw())


func set_map(value: RoadMap) -> void:
	map = value
	_layers.clear()
	for kind: String in ORDER:
		var group: Array[int] = []
		for road in map.main_count:
			var c: String = map.roads[road]["class"]
			if c == kind or (kind == "other" and not ORDER.has(c)):
				group.append(road)
		_layers.append(group)
	refresh()


func refresh() -> void:
	queue_redraw()
	_marks_layer.queue_redraw()


func to_screen(p: Vector2) -> Vector2:
	return (p - centre) * zoom + size * 0.5


func to_map(p: Vector2) -> Vector2:
	return (p - size * 0.5) / zoom + centre


func shown() -> Rect2:
	return Rect2(to_map(Vector2.ZERO), size / zoom)


func look_at_point(p: Vector2, at_zoom: float) -> void:
	_stop_flight()
	centre = p
	zoom = clampf(at_zoom, MIN_ZOOM, MAX_ZOOM)
	refresh()


func fly_to(area: Rect2, closest := 3.0) -> void:
	_stop_flight()
	var room := size * 0.6 / area.size.max(Vector2.ONE)
	var goal := clampf(minf(room.x, room.y), MIN_ZOOM, closest)
	_flight = create_tween().set_parallel().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN_OUT)
	_flight.tween_property(self, "centre", area.get_center(), 0.45)
	_flight.tween_method(func(v: float) -> void:
			zoom = exp(v)
			refresh(), log(zoom), log(goal), 0.45)


func _stop_flight() -> void:
	if _flight:
		_flight.kill()
		_flight = null


# --- Mouse ------------------------------------------------------------------

func _gui_input(event: InputEvent) -> void:
	if map == null:
		return
	if event is InputEventMouseMotion:
		_move(event)
	elif event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
				if event.pressed:
					var factor := 1.0 + 0.22 * maxf(event.factor, 0.2)
					_zoom_at(event.position, factor if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / factor)
			MOUSE_BUTTON_LEFT:
				if event.pressed:
					_begin(event.position)
				else:
					_end(event)
			MOUSE_BUTTON_MIDDLE:
				_pressed = event.pressed
				_panning = event.pressed
				_handle = -1
			MOUSE_BUTTON_RIGHT:
				if event.pressed:
					section = RoadSection.spot(to_map(event.position))
					section_changed.emit()
					refresh()
	accept_event()


func _begin(at: Vector2) -> void:
	_stop_flight()
	_press = at
	_pressed = true
	_panning = false
	_handle = -1
	if section and section.ends:
		var a := at.distance_to(to_screen(section.points[0]))
		var b := at.distance_to(to_screen(section.points[-1]))
		if minf(a, b) < HANDLE + 7.0:
			_handle = 0 if a < b else 1


func _move(event: InputEventMouseMotion) -> void:
	if _pressed and _handle >= 0:
		var reach := 45.0 / zoom
		var place := map.pick(to_map(event.position), reach, section.has_small(), section.uses())
		if place and section.move_end(_handle, place):
			section_changed.emit()
			refresh()
	elif _pressed:
		if _panning or event.position.distance_to(_press) > CLICK:
			if not _panning:
				_panning = true
				centre -= (event.position - _press - event.relative) / zoom
			centre -= event.relative / zoom
			refresh()
	else:
		var before: int = _over.get("road", -1)
		_over = map.pick(to_map(event.position), 10.0 / zoom, zoom >= SMALL_FROM)
		if before != _over.get("road", -1):
			_marks_layer.queue_redraw()
		var on_handle := section and section.ends and minf(event.position.distance_to(to_screen(section.points[0])),
				event.position.distance_to(to_screen(section.points[-1]))) < HANDLE + 7.0
		mouse_default_cursor_shape = (CURSOR_DRAG if on_handle
				else CURSOR_POINTING_HAND if _over or _mark_at(event.position) else CURSOR_ARROW)


func _end(event: InputEventMouseButton) -> void:
	var clicked := _pressed and not _panning and _handle < 0
	_pressed = false
	_panning = false
	_handle = -1
	if not clicked:
		return
	var id := _mark_at(event.position)
	if id:
		mark_clicked.emit(id)
		return
	var place := map.pick(to_map(event.position), 10.0 / zoom, zoom >= SMALL_FROM)
	if place.is_empty():
		emptied.emit()
		return
	if event.shift_pressed and section and section.ends:
		var near := 0 if section.points[0].distance_to(place.point) < section.points[-1].distance_to(place.point) else 1
		if section.move_end(near, place):
			section_changed.emit()
			refresh()
			return
	# A small street is picked whole, because it is usually wanted whole.
	var half := INF if place.road >= map.main_count else clampf(80.0 / zoom, 30.0, 600.0)
	section = RoadSection.around(map, place, half, half)
	section_changed.emit()
	refresh()


func _zoom_at(at: Vector2, factor: float) -> void:
	_stop_flight()
	var fixed := to_map(at)
	zoom = clampf(zoom * factor, MIN_ZOOM, MAX_ZOOM)
	centre = fixed - (at - size * 0.5) / zoom
	refresh()


func _mark_at(at: Vector2) -> String:
	for m in marks.items:
		if m.id != section_mark and at.distance_to(_pin(m) + Vector2(0, -20)) < 15.0:
			return m.id
	return ""


func _pin(mark: Dictionary) -> Vector2:
	return to_screen(Vector2(mark.x, mark.z))


# --- Drawing ----------------------------------------------------------------

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), LAND)
	if map == null:
		return
	var area := shown()
	draw_set_transform_matrix(Transform2D(0.0, Vector2.ONE * zoom, 0.0, size * 0.5 - centre * zoom))
	if zoom >= SMALL_FROM:
		_draw_small(area)
	var visible_roads := []
	for group: Array[int] in _layers:
		var part: Array[int] = []
		for road in group:
			if map.boxes[road].grow(12.0).intersects(area):
				part.append(road)
		visible_roads.append(part)
	if zoom > 0.15:  # dark edges keep crossing roads apart
		for part: Array[int] in visible_roads:
			for road in part:
				draw_polyline(map.lines[road], LAND.darkened(0.35), _width(road) + 2.5 / zoom)
	for part: Array[int] in visible_roads:
		for road in part:
			draw_polyline(map.lines[road], COLORS.get(map.roads[road]["class"], PLAIN), _width(road))
	if route.size() > 1:
		draw_polyline(route, Color(ROUTE, 0.75), maxf(3.5 / zoom, 2.0))
	draw_set_transform_matrix(Transform2D())
	if zoom > 0.9:
		for part: Array[int] in visible_roads:
			for road in part:
				if map.roads[road].oneway:
					_draw_arrows(road, area)
	_draw_names(visible_roads, area)


func _width(road: int) -> float:
	return maxf(map.roads[road].width, THIN.get(map.roads[road]["class"], 1.8) * clampf(zoom * 8.0, 0.55, 1.0) / zoom)


func _draw_small(area: Rect2) -> void:
	var color := Color(SMALL, clampf((zoom - SMALL_FROM) * 4.0 + 0.45, 0.0, 1.0))
	var low := Vector2i((area.position / RoadMap.BLOCK).floor()) - Vector2i.ONE
	var high := Vector2i((area.end / RoadMap.BLOCK).floor()) + Vector2i.ONE
	for x in range(low.x, high.x + 1):
		for y in range(low.y, high.y + 1):
			var block: Dictionary = map.blocks.get(Vector2i(x, y), {})
			if block.is_empty():
				continue
			if zoom < 0.5:
				draw_mesh(block.mesh, null, Transform2D(), color)
			else:
				draw_multiline(block.segments, color, maxf(2.0 / zoom, 2.5))


func _draw_arrows(road: int, area: Rect2) -> void:
	var gap := 130.0 / zoom
	var along := fposmod(gap * 0.5, gap)
	var s := clampf(map.roads[road].width * zoom * 0.22, 4.0, 16.0)
	while along < map.length_of(road):
		var p := map.point_at(road, along)
		if area.has_point(p):
			var d := (map.point_at(road, along + 2.0) - map.point_at(road, along - 2.0)).normalized()
			var side := d.orthogonal() * s * 0.7
			var c := to_screen(p)
			draw_colored_polygon(PackedVector2Array([c + d * s, c - d * s * 0.6 + side, c - d * s * 0.6 - side]),
					Color(0.1, 0.12, 0.13, 0.75))
		along += gap


func _draw_names(visible_roads: Array, area: Rect2) -> void:
	var placed := []
	var layers := visible_roads.duplicate()
	layers.reverse()
	for k in layers.size():
		if zoom < [0.03, 0.03, 0.07, 0.2, 0.5][k]:
			break
		for road: int in layers[k]:
			_draw_name(road, area, placed, 19 if k < 3 else 17)
	if zoom > 1.1:
		for road in map.roads_in(area):
			if road >= map.main_count:
				_draw_name(road, area, placed, 15)


func _draw_name(road: int, area: Rect2, placed: Array, font_size: int) -> void:
	var info: Dictionary = map.roads[road]
	var text: String = info.name if info.name else info.name_en
	if text == "" or placed.size() > 70:
		return
	var at := map.length_of(road) * 0.5
	var p := map.point_at(road, at)
	if not area.has_point(p):  # the middle is off the screen
		var near := map.closest(road, area.get_center())
		at = near.along
		p = near.point
		if not area.grow(-60.0 / zoom).has_point(p):
			return
	var font := get_theme_default_font()
	var wide := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	if map.length_of(road) * zoom < wide * (1.0 if info.small else 0.6):
		return
	var c := to_screen(p)
	for other: Array in placed:
		var d := c.distance_to(other[0])
		if d < (wide + other[1]) * 0.42 + 14.0 or (other[2] == text and d < 420.0):
			return
	placed.append([c, wide, text])
	var reach := minf(wide * 0.5 / zoom, map.length_of(road) * 0.5)
	var angle := (map.point_at(road, at + reach) - map.point_at(road, at - reach)).angle()
	if absf(angle) > PI * 0.5:
		angle += PI
	draw_set_transform(c, angle)
	var from := Vector2(-wide * 0.5, font_size * 0.36)
	draw_string_outline(font, from, text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, 7, Color(0.06, 0.07, 0.08, 0.95))
	draw_string(font, from, text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color(0.72, 0.74, 0.76) if info.small else Color.WHITE)
	draw_set_transform(Vector2.ZERO)


## Everything that changes without the map moving.
func _draw_top() -> void:
	if map == null:
		return
	var top := _marks_layer
	if _over and not _pressed:
		top.draw_polyline(_on_screen(map.lines[_over.road]), Color(1, 1, 1, 0.55), maxf(_width(_over.road) * zoom, 5.0))
	for m in marks.items:
		if m.id != section_mark and m.points.size() > 1:
			var line := PackedVector2Array()
			for p: Array in m.points:
				line.append(to_screen(Vector2(p[0], p[1])))
			top.draw_polyline(line, Color(_mark_color(m), 0.85), 6.0, true)
	if section and section.points.size() > 1:
		var line := _on_screen(section.points)
		top.draw_polyline(line, Color(0, 0, 0, 0.6), maxf(12.0 * zoom, 13.0), true)
		top.draw_polyline(line, PICKED, maxf(10.0 * zoom, 9.0), true)
	_draw_flag(start, "Start", Color(0.25, 0.70, 0.40))
	_draw_flag(finish, "Finish", Color(0.80, 0.18, 0.15))
	for m in marks.items:
		if m.id != section_mark:
			_draw_pin(_pin(m), _mark_color(m), "✓" if m.status == "fixed" else "!")
	if section and section.is_spot():
		_draw_pin(to_screen(section.points[0]), PICKED, "?")
	elif section and section.ends:
		for p: Vector2 in [section.points[0], section.points[-1]]:
			top.draw_circle(to_screen(p), HANDLE + 2.0, Color(0, 0, 0, 0.7), true, -1.0, true)
			top.draw_circle(to_screen(p), HANDLE, Color.WHITE, true, -1.0, true)
			top.draw_circle(to_screen(p), HANDLE - 4.0, PICKED, true, -1.0, true)
	_draw_car()
	_draw_scale()


func _on_screen(line: PackedVector2Array) -> PackedVector2Array:
	return Transform2D(0.0, Vector2.ONE * zoom, 0.0, size * 0.5 - centre * zoom) * line


func _mark_color(mark: Dictionary) -> Color:
	return FIXED_MARK if mark.status == "fixed" else OPEN_MARK


func _draw_pin(at: Vector2, color: Color, text: String) -> void:
	if not Rect2(Vector2.ZERO, size).grow(40.0).has_point(at):
		return
	var top := _marks_layer
	var c := at + Vector2(0, -20)
	top.draw_circle(c, 15.0, Color(0, 0, 0, 0.7), true, -1.0, true)
	top.draw_colored_polygon(PackedVector2Array([at, c + Vector2(-9, 8), c + Vector2(9, 8)]), color)
	top.draw_circle(c, 13.0, color, true, -1.0, true)
	var font := get_theme_default_font()
	var wide := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 20).x
	top.draw_string(font, c + Vector2(-wide * 0.5, 7), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 20)


func _draw_flag(at: Vector2, text: String, color: Color) -> void:
	var p := to_screen(at)
	if not Rect2(Vector2.ZERO, size).grow(80.0).has_point(p):
		return
	var top := _marks_layer
	var font := get_theme_default_font()
	var wide := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 17).x
	top.draw_line(p, p + Vector2(0, -44), Color.WHITE, 3.0)
	top.draw_rect(Rect2(p + Vector2(0, -46), Vector2(wide + 14, 24)), color)
	top.draw_string(font, p + Vector2(7, -28), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 17)


func _draw_car() -> void:
	var c := to_screen(car)
	var d := car_heading.normalized()
	var side := d.orthogonal()
	var shape := PackedVector2Array([c + d * 17.0, c - d * 12.0 + side * 11.0, c - d * 6.0, c - d * 12.0 - side * 11.0])
	_marks_layer.draw_circle(c, 23.0, Color(0.15, 0.55, 1.0, 0.28), true, -1.0, true)
	_marks_layer.draw_colored_polygon(shape, Color(0.20, 0.62, 1.0))
	shape.append(shape[0])
	_marks_layer.draw_polyline(shape, Color.WHITE, 2.5, true)


func _draw_scale() -> void:
	var metres := 1.0
	for step: float in [10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000]:
		if step * zoom < 190.0:
			metres = step
	var wide := metres * zoom
	var right := size + Vector2(-28, -30)
	var top := _marks_layer
	top.draw_rect(Rect2(right - Vector2(wide + 14, 36), Vector2(wide + 28, 50)), Color(0.05, 0.06, 0.07, 0.8))
	top.draw_line(right - Vector2(wide, 0), right, Color.WHITE, 3.0)
	for x: float in [0.0, wide]:
		top.draw_line(right - Vector2(x, 8), right - Vector2(x, -1), Color.WHITE, 3.0)
	var text := "%d km" % (metres / 1000.0) if metres >= 1000.0 else "%d m" % metres
	top.draw_string(get_theme_default_font(), right - Vector2(wide, 14), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 18)
