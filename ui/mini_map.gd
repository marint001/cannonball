class_name MiniMap
extends Control
## Heading-up map of the loaded roads, with the route in blue.

const REACH := 420.0  ## Metres from the car to the edge.
const ROAD_COLORS := {
	"motorway": Color(0.95, 0.62, 0.30), "trunk": Color(0.98, 0.80, 0.45),
	"primary": Color(0.93, 0.90, 0.72), "secondary": Color(0.86, 0.87, 0.88),
}

var world: WorldStreamer
var route: TripRoute
var car: Node3D

var _wait := 0.0


func _process(delta: float) -> void:
	_wait -= delta
	if car and _wait <= 0.0:
		_wait = 0.05
		queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.10, 0.13, 0.12, 0.82))
	if car == null:
		return
	var here := world.to_map(car.global_position)
	var ahead := -car.global_basis.z
	var turn := -PI * 0.5 - Vector2(ahead.x, ahead.z).angle()
	var zoom := size.x * 0.5 / REACH
	var view := Transform2D(turn, Vector2.ONE * zoom, 0.0, size * Vector2(0.5, 0.66))
	for tile: Dictionary in world.lines_near(here, REACH * 1.5):
		var shift: Vector3 = tile.corner - here
		for line: Dictionary in tile.lines:
			var flat := PackedVector2Array()
			for p: Vector3 in line.points:
				flat.append(view * Vector2(p.x + shift.x, p.z + shift.z))
			if flat.size() > 1:
				var kind: String = world.index.roads[line.road]["class"]
				draw_polyline(flat, ROAD_COLORS.get(kind, Color(0.7, 0.7, 0.7)), maxf(2.0, line.half[0] * 2.0 * zoom))
	var path := PackedVector2Array()
	for metres in range(int(maxf(route.progress - 200.0, 0.0)), int(minf(route.progress + 1200.0, route.length)), 12):
		var p := route.position_at(metres)
		path.append(view * Vector2(p.x - here.x, p.z - here.z))
	if path.size() > 1:
		draw_polyline(path, Color(0.25, 0.62, 1.0), 4.0, true)
	var c := view.origin
	draw_colored_polygon(PackedVector2Array([c + Vector2(0, -11), c + Vector2(8, 9), c + Vector2(0, 5), c + Vector2(-8, 9)]),
			Color(1.0, 0.35, 0.25))
