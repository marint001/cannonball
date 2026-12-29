class_name RoadSection
extends RefCounted
## A stretch of road picked on the map, or a single spot away from any road.

var map: RoadMap
var ends: Array[Dictionary] = []  ## Two {road, along}. Empty for a spot.
var parts: Array[Dictionary] = []  ## Pieces of road between them: {road, from, to}.
var points := PackedVector2Array()
var length := 0.0


static func spot(at: Vector2) -> RoadSection:
	var s := RoadSection.new()
	s.points = PackedVector2Array([at])
	return s


## A stretch of one road from `behind` metres before a place to `ahead` metres after it.
static func around(road_map: RoadMap, place: Dictionary, behind: float, ahead: float) -> RoadSection:
	var s := RoadSection.new()
	s.map = road_map
	var full := road_map.length_of(place.road)
	s.ends = [{"road": place.road, "along": maxf(place.along - behind, 0.0)},
			{"road": place.road, "along": minf(place.along + ahead, full)}]
	s._join_ends()
	return s


## Rebuild the section of a saved mark. Without its roads on this map, only its points are known.
static func from_mark(road_map: RoadMap, mark: Dictionary) -> RoadSection:
	var s := RoadSection.new()
	for p: Array in mark.points:
		s.points.append(Vector2(p[0], p[1]))
	s.length = mark.length
	for r: Dictionary in mark.roads:
		if not road_map.by_way.has(int(r.way)):
			s.parts.clear()
			return s
		var road: int = road_map.by_way[int(r.way)]
		var full := road_map.length_of(road)
		s.parts.append({"road": road, "from": minf(r.from, full), "to": minf(r.to, full)})
	if s.parts:
		s.map = road_map
		s.ends = [{"road": s.parts[0].road, "along": s.parts[0].from},
				{"road": s.parts[-1].road, "along": s.parts[-1].to}]
	return s


func is_spot() -> bool:
	return points.size() == 1


## Move one end (0 or 1) to another place. False if the roads do not join up.
func move_end(which: int, place: Dictionary) -> bool:
	var before := ends.duplicate()
	ends[which] = {"road": place.road, "along": place.along}
	if _join_ends():
		return true
	ends = before
	return false


func uses() -> Dictionary:
	var out := {}
	for part in parts:
		out[part.road] = true
	return out


func has_small() -> bool:
	return parts.any(func(p: Dictionary) -> bool: return p.road >= map.main_count)


func has_main() -> bool:
	return parts.any(func(p: Dictionary) -> bool: return p.road < map.main_count)


## The road that makes up most of the section.
func main_road() -> int:
	var best := -1
	var most := -1.0
	for part in parts:
		if absf(part.to - part.from) > most:
			most = absf(part.to - part.from)
			best = part.road
	return best


func middle() -> Vector2:
	var left := length * 0.5
	for k in points.size() - 1:
		var d := points[k].distance_to(points[k + 1])
		if d >= left and d > 0.0:
			return points[k].lerp(points[k + 1], left / d)
		left -= d
	return points[-1]


func box() -> Rect2:
	var out := Rect2(points[0], Vector2.ZERO)
	for p in points:
		out = out.expand(p)
	return out


func _join_ends() -> bool:
	var found := map.path(ends[0], ends[1])
	if found.is_empty():
		return false
	parts = found
	points = PackedVector2Array()
	length = 0.0
	for part in parts:
		points.append_array(map.piece(part.road, part.from, part.to))
		length += absf(part.to - part.from)
	return true
