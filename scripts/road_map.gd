class_name RoadMap
extends RefCounted
## Every road on the ground plan, for the full map: main roads that are built and small streets that
## are not. Finds roads under the mouse and the way along the roads between two points.
## Positions are Vector2(x, z) in map metres. "Along" is metres from the start of a road's line.

const WORLD := "res://data/world/"
const CELL := 250.0
const BLOCK := 1000.0  ## Small streets are drawn in blocks of this size.
const TOUCH := 2.5  ## Road ends this close to another road are joined to it.
const SEARCH_LIMIT := 400

var roads: Array[Dictionary] = []  ## way, class, name, name_en, ref, lanes, width, oneway, bridge, small
var lines: Array[PackedVector2Array] = []
var boxes: Array[Rect2] = []
var main_count := 0
var blocks := {}  ## Vector2i -> {segments: PackedVector2Array, mesh: ArrayMesh}
var by_way := {}  ## Way id -> index in roads
var bounds := Rect2()

var _along: Array[PackedFloat32Array] = []
var _cells := {}
var _joins := {}


## Takes about a second, so call it from a worker thread. False if the files cannot be read.
func load_files(folder := WORLD) -> bool:
	var index: Variant = JSON.parse_string(FileAccess.get_file_as_string(folder + "index.json"))
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(folder + "map.json"))
	if not index is Dictionary or not data is Dictionary or index.roads.size() != data.main.size():
		return false
	main_count = data.main.size()
	for k in main_count:
		var r: Dictionary = index.roads[k]
		_add({"way": int(r.id), "class": r["class"], "name": r.name, "name_en": r.name_en, "ref": r.ref,
				"lanes": int(r.lanes), "width": float(r.width), "oneway": bool(r.oneway),
				"bridge": bool(r.get("bridge", false)), "small": false}, data.main[k])
	var segments := {}
	for r: Array in data.small:
		_add({"way": int(r[0]), "class": r[1], "name": r[2], "name_en": r[3], "ref": "", "lanes": 0,
				"width": 5.0, "oneway": false, "bridge": false, "small": true}, r[4])
		var line := lines[-1]
		for k in line.size() - 1:
			var key := Vector2i((line[k] / BLOCK).floor())
			if not segments.has(key):
				segments[key] = []
			segments[key].append(line[k])
			segments[key].append(line[k + 1])
	for key: Vector2i in segments:
		var flat := PackedVector2Array(segments[key])
		var points := PackedVector3Array()
		for p in flat:
			points.append(Vector3(p.x, p.y, 0.0))
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = points
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arrays)
		blocks[key] = {"segments": flat, "mesh": mesh}
	return true


func length_of(road: int) -> float:
	return _along[road][-1]


## Roads with a line through the cells that a rectangle touches.
func roads_in(area: Rect2, with_small := true) -> Array[int]:
	var found := {}
	var low := Vector2i((area.position / CELL).floor())
	var high := Vector2i((area.end / CELL).floor())
	for x in range(low.x, high.x + 1):
		for y in range(low.y, high.y + 1):
			for road: int in _cells.get(Vector2i(x, y), []):
				if with_small or road < main_count:
					found[road] = true
	var out: Array[int] = []
	out.assign(found.keys())
	return out


## The road at a point: {road, along, point, distance}, or {} if there is none within reach.
## Roads in `prefer` win over others that are only a little closer.
func pick(at: Vector2, reach: float, with_small := true, prefer := {}) -> Dictionary:
	var best := {}
	var best_score := INF
	for road in roads_in(Rect2(at, Vector2.ZERO).grow(reach), with_small):
		var hit := closest(road, at)
		var gap := maxf(0.0, hit.distance - roads[road].width * 0.5)
		if gap > reach:
			continue
		var score: float = gap + hit.distance * 0.05
		if road >= main_count:
			score += reach * 0.3
		if prefer and not prefer.has(road):
			score += reach * 0.4
		if score < best_score:
			best_score = score
			best = hit
	return best


func closest(road: int, at: Vector2) -> Dictionary:
	var line := lines[road]
	var best := {"road": road, "along": 0.0, "point": line[0], "distance": INF}
	for k in line.size() - 1:
		var q := Geometry2D.get_closest_point_to_segment(at, line[k], line[k + 1])
		var d := q.distance_to(at)
		if d < best.distance:
			best.distance = d
			best.point = q
			best.along = _along[road][k] + line[k].distance_to(q)
	return best


func point_at(road: int, along: float) -> Vector2:
	var k := clampi(_along[road].bsearch(along), 1, lines[road].size() - 1)
	var before := _along[road][k - 1]
	var t := (along - before) / maxf(_along[road][k] - before, 0.001)
	return lines[road][k - 1].lerp(lines[road][k], clampf(t, 0.0, 1.0))


## The part of a road between two positions along it, in that order.
func piece(road: int, from: float, to: float) -> PackedVector2Array:
	var out := PackedVector2Array([point_at(road, minf(from, to))])
	for k in lines[road].size():
		if _along[road][k] > minf(from, to) + 0.01 and _along[road][k] < maxf(from, to) - 0.01:
			out.append(lines[road][k])
	out.append(point_at(road, maxf(from, to)))
	if from > to:
		out.reverse()
	return out


## Pieces [{road, from, to}] that lead from one place to another along joined roads, or [] if none is found.
## Both places are {road, along}.
func path(a: Dictionary, b: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if a.road == b.road:
		out.append({"road": a.road, "from": a.along, "to": b.along})
		return out
	var with_small: bool = a.road >= main_count or b.road >= main_count
	var goal := point_at(b.road, b.along)
	var best := {a.road: 0.0}
	var entry := {a.road: a.along}
	var came := {}  # road -> [road before, where it was left]
	var open := {a.road: point_at(a.road, a.along).distance_to(goal)}
	var done := {}
	for step in SEARCH_LIMIT:
		var road := -1
		var least := INF
		for r: int in open:
			if open[r] < least:
				least = open[r]
				road = r
		if road < 0:
			return out
		if road == b.road:
			break
		open.erase(road)
		done[road] = true
		for join: Array in _joins_of(road):
			var next: int = join[0]
			if done.has(next) or (next >= main_count and not with_small):
				continue
			var cost: float = best[road] + absf(join[1] - entry[road])
			var left: float = (absf(join[2] - b.along) if next == b.road
					else point_at(next, join[2]).distance_to(goal))
			if cost + left < open.get(next, INF):
				best[next] = cost
				entry[next] = join[2]
				came[next] = [road, join[1]]
				open[next] = cost + left
	if not came.has(b.road):
		return out
	var here: int = b.road
	var end: float = b.along
	while true:
		if absf(entry[here] - end) > 0.05:
			out.push_front({"road": here, "from": entry[here], "to": end})
		if here == a.road:
			break
		end = came[here][1]
		here = came[here][0]
	return out


func _add(info: Dictionary, steps: Array) -> void:
	var line := PackedVector2Array()
	var along := PackedFloat32Array()
	var p := Vector2.ZERO
	var x := 0
	var z := 0
	var total := 0.0
	var box := Rect2()
	for k in range(0, steps.size(), 2):
		x += int(steps[k])
		z += int(steps[k + 1])
		var q := Vector2(x * 0.1, z * 0.1)
		if k == 0:
			box = Rect2(q, Vector2.ZERO)
		else:
			total += p.distance_to(q)
			box = box.expand(q)
		line.append(q)
		along.append(total)
		p = q
	var road := roads.size()
	roads.append(info)
	lines.append(line)
	boxes.append(box)
	_along.append(along)
	by_way[info.way] = road
	bounds = box if road == 0 else bounds.merge(box)
	for k in line.size() - 1:
		var low := Vector2i((line[k].min(line[k + 1]) / CELL).floor())
		var high := Vector2i((line[k].max(line[k + 1]) / CELL).floor())
		for i in range(low.x, high.x + 1):
			for j in range(low.y, high.y + 1):
				var key := Vector2i(i, j)
				if not _cells.has(key):
					_cells[key] = [road]
				elif _cells[key][-1] != road:
					_cells[key].append(road)


## Where a road meets others: [[other road, along this one, along the other]].
func _joins_of(road: int) -> Array:
	if _joins.has(road):
		return _joins[road]
	var out := []
	var line := lines[road]
	for other in roads_in(boxes[road].grow(TOUCH)):
		if other == road or not boxes[other].grow(TOUCH).intersects(boxes[road].grow(TOUCH)):
			continue
		var theirs := lines[other]
		var found := out.size()
		for along: float in [0.0, length_of(road)]:
			var hit := closest(other, point_at(road, along))
			if hit.distance < TOUCH:
				out.append([other, along, hit.along])
		for along: float in [0.0, length_of(other)]:
			var hit := closest(road, point_at(other, along))
			if hit.distance < TOUCH:
				out.append([other, hit.along, along])
		if out.size() > found or roads[road].bridge != roads[other].bridge:
			continue
		for i in line.size() - 1:
			for j in theirs.size() - 1:
				var q: Variant = Geometry2D.segment_intersects_segment(line[i], line[i + 1], theirs[j], theirs[j + 1])
				if q != null:
					out.append([other, _along[road][i] + line[i].distance_to(q), _along[other][j] + theirs[j].distance_to(q)])
	_joins[road] = out
	return out
