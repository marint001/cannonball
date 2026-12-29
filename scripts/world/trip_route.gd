class_name TripRoute
## A route from data/routes/, with the car's progress along it.

const STRAYED := 150.0

var title: String
var points := PackedVector2Array()
var along := PackedFloat64Array()  ## Metres from the start to each point.
var length := 0.0
var progress := 0.0  ## Metres from the route start to the car.
var gap := 0.0  ## Metres between the car and the route.

var _segment := 0


func _init(path: String) -> void:
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	title = data.name
	for p: Array in data.points:
		var q := Vector2(p[0], p[1])
		if not points.is_empty():
			length += points[-1].distance_to(q)
		points.append(q)
		along.append(length)


func update(map_position: Vector3) -> void:
	var p := Vector2(map_position.x, map_position.z)
	_search(p, maxi(_segment - 5, 0), mini(_segment + 15, points.size() - 1))
	if gap > STRAYED:
		_search(p, 0, points.size() - 1)


func position_at(metres: float) -> Vector3:
	var k := clampi(along.bsearch(metres), 1, points.size() - 1)
	var t := (metres - along[k - 1]) / maxf(along[k] - along[k - 1], 0.001)
	var p := points[k - 1].lerp(points[k], clampf(t, 0.0, 1.0))
	return Vector3(p.x, 0, p.y)


func direction_at(metres: float) -> Vector3:
	return (position_at(metres + 10.0) - position_at(metres)).normalized()


func _search(p: Vector2, from: int, to: int) -> void:
	gap = INF
	for k in range(from, to):
		var q := Geometry2D.get_closest_point_to_segment(p, points[k], points[k + 1])
		var d := p.distance_to(q)
		if d < gap:
			gap = d
			_segment = k
			progress = along[k] + points[k].distance_to(q)
