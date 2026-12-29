class_name TileBuilder
## Builds the meshes and collision shape for one map tile. Safe to run in a worker thread.
## Tile files are written by tools/build_roads.py.

enum Strip { WHITE, WHITE_DASH, YELLOW, YELLOW_DASH, PARAPET, DECK, SHOULDER, WALL, TUNNEL }
enum Raised { KERB, PAVEMENT, MEDIAN, ASPHALT }

const ROAD_Y := 0.06
const PAINT_Y := 0.09
const SURFACES := {
	"asphalt": Color(0.36, 0.36, 0.36),
	"concrete": Color(0.62, 0.60, 0.56),
	"dirt": Color(0.50, 0.36, 0.24),
}
## Overlapping roads sit a few millimetres apart so they never flicker.
const RANK := {"motorway": 5, "trunk": 4, "primary": 3, "secondary": 2, "other": 1}
const PAINT := {
	Strip.WHITE: Color(0.86, 0.86, 0.84), Strip.WHITE_DASH: Color(0.86, 0.86, 0.84),
	Strip.YELLOW: Color(0.88, 0.66, 0.15), Strip.YELLOW_DASH: Color(0.88, 0.66, 0.15),
}


class Surface:
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var c := PackedColorArray()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var i := PackedInt32Array()

	func vertex(pos: Vector3, normal: Vector3, color: Color, tex: Vector2) -> void:
		v.append(pos)
		n.append(normal)
		c.append(color.srgb_to_linear())
		uv.append(tex)
		uv2.append(Vector2(pos.x, pos.z))

	func quad(a: Vector3, b: Vector3, d: Vector3, e: Vector3, color: Color) -> void:
		var s := v.size()
		var normal := (e - a).cross(b - a).normalized()
		for p: Vector3 in [a, b, d, e]:
			vertex(p, normal, color, Vector2(p.x, p.z))
		i.append_array([s, s + 1, s + 2, s, s + 2, s + 3])

	func mesh() -> ArrayMesh:
		if i.is_empty():
			return null
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = v
		arrays[Mesh.ARRAY_NORMAL] = n
		arrays[Mesh.ARRAY_COLOR] = c
		arrays[Mesh.ARRAY_TEX_UV] = uv
		arrays[Mesh.ARRAY_TEX_UV2] = uv2
		arrays[Mesh.ARRAY_INDEX] = i
		var m := ArrayMesh.new()
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		return m

	func faces() -> PackedVector3Array:
		var out := PackedVector3Array()
		out.resize(i.size())
		for k in i.size():
			out[k] = v[i[k]]
		return out


static func build(path: String, roads: Array) -> Dictionary:
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	var road := Surface.new()
	var paint := Surface.new()
	var solid := Surface.new()
	var lines := []

	for item: Array in data.roads:
		var info: Dictionary = roads[item[0]]
		lines.append(_add_road(road, item[1], info, int(item[0])))
	for item: Array in data.raised:
		_add_raised(road, solid, item)
	for item: Array in data.patches:
		_add_patch(road, solid, item)
	for item: Array in data.strips:
		_add_strip(road, paint, solid, item)
	for z: Array in data.zebras:
		_add_zebra(paint, z)
	for p: Array in data.pillars:
		_add_box(solid, Vector3(p[0], 0, p[2]), Vector3(0.9, p[1] - 0.9, 0.9), Color(0.55, 0.54, 0.51))

	var faces := road.faces()
	faces.append_array(solid.faces())
	var ground: Surface = _ground(data.ground) if data.has("ground") else null
	if ground:
		faces.append_array(ground.faces())
	var shape: ConcavePolygonShape3D = null
	if not faces.is_empty():
		shape = ConcavePolygonShape3D.new()
		shape.backface_collision = true
		shape.set_faces(faces)
	return {
		"ground": ground.mesh() if ground else null,
		"road": road.mesh(), "paint": paint.mesh(), "solid": solid.mesh(), "shape": shape,
		"lines": lines, "lamps": _lamp_transforms(data.lamps), "palms": _palm_transforms(data.palms),
	}


static func _road_y(info: Dictionary) -> float:
	return ROAD_Y + RANK.get(info["class"], 1) * 0.003


static func _add_road(s: Surface, flat: Array, info: Dictionary, index: int) -> Dictionary:
	var centre := PackedVector3Array()
	var half := PackedFloat32Array()
	var base := s.v.size()
	var color: Color = SURFACES[info.surface]
	color.a = 0.0 if info.surface == "concrete" else 1.0
	# A hair of height per road, so overlapping roads never flicker.
	var lift := _road_y(info) + (index % 6) * 0.0005
	for k in range(0, flat.size(), 7):
		var p := Vector3(flat[k], flat[k + 1] + lift, flat[k + 2])
		var side := Vector3(flat[k + 3], 0, flat[k + 4])
		var width := side.length()
		# Lateral position in lanes, 0 at the left edge of the first lane.
		var lanes: float = info.lanes
		centre.append(p)
		half.append(width)
		for e: float in [-1.0, 1.0]:
			var q := p + side * e
			s.vertex(q, Vector3.UP, color, Vector2(q.x, q.z))
			s.uv2[-1] = Vector2(lanes * 0.5 + (flat[k + 6] + width * e) / info.lane_width, flat[k + 5])
	for k in centre.size() - 1:
		var l := base + k * 2
		s.i.append_array([l, l + 2, l + 3, l, l + 3, l + 1])
	return {"road": index, "points": centre, "half": half}


## Kerbs, pavements and medians, and asphalt that fills rounded corners. Width may vary.
static func _add_raised(road: Surface, solid: Surface, item: Array) -> void:
	var kind := int(item[0])
	var flat: Array = item[1]
	var points := PackedVector3Array()
	var sides := PackedVector3Array()
	for k in range(0, flat.size(), 5):
		points.append(Vector3(flat[k], flat[k + 1], flat[k + 2]))
		sides.append(Vector3(flat[k + 3], 0, flat[k + 4]))
	# Sides may point either way; make them point right of the direction of travel.
	if points.size() > 1:
		var d := points[1] - points[0]
		if Vector3(-d.z, 0, d.x).dot(sides[0]) < 0.0:
			for k in sides.size():
				sides[k] = -sides[k]
	match kind:
		Raised.KERB:
			_extrude(solid, points, sides, 1.0, 0.21, 0.0, Color(0.72, 0.71, 0.68))
		Raised.PAVEMENT:
			_extrude(solid, points, sides, 1.0, 0.20, 0.0, Color(0.60, 0.55, 0.50))
		Raised.MEDIAN:
			_extrude(solid, points, sides, 1.0, 0.24, 0.0, Color(0.68, 0.67, 0.64))
		Raised.ASPHALT:
			var color: Color = SURFACES.asphalt
			var base := road.v.size()
			for k in points.size():
				for e: float in [-1.0, 1.0]:
					var q := points[k] + sides[k] * e + Vector3.UP * (ROAD_Y - 0.004)
					road.vertex(q, Vector3.UP, color, Vector2(q.x, q.z))
					road.uv2[-1] = Vector2(-9, 0)
			for k in points.size() - 1:
				var l := base + k * 2
				road.i.append_array([l, l + 2, l + 3, l, l + 3, l + 1])


## A flat piece: asphalt inside a junction, or a small raised island.
static func _add_patch(road: Surface, solid: Surface, item: Array) -> void:
	var island := int(item[0]) == Raised.MEDIAN
	var s := solid if island else road
	var y: float = item[1] + (0.22 if island else ROAD_Y - 0.004)
	var flat: Array = item[2]
	var color := Color(0.60, 0.55, 0.50) if island else Color(SURFACES.asphalt)
	var outline := PackedVector2Array()
	for k in range(0, flat.size(), 2):
		outline.append(Vector2(flat[k], flat[k + 1]))
	if not island:  # reach under the roads around it, so no slit is left
		var wider := Geometry2D.offset_polygon(outline, 0.7)
		if wider.size() > 0:
			outline = wider[0]
	var order := Geometry2D.triangulate_polygon(outline)
	var base := s.v.size()
	for p in outline:
		s.vertex(Vector3(p.x, y, p.y), Vector3.UP, color, p)
		s.uv2[-1] = Vector2(-9, 0)
	for k in range(0, order.size(), 3):
		var a := outline[order[k]]
		var b := outline[order[k + 1]]
		var c := outline[order[k + 2]]
		var up := (b - a).cross(c - a) > 0.0
		s.i.append_array([base + order[k], base + order[k + (1 if up else 2)], base + order[k + (2 if up else 1)]])
	if island:
		var turn := Geometry2D.is_polygon_clockwise(outline)
		for k in outline.size():
			var a := outline[k]
			var b := outline[(k + 1) % outline.size()]
			if turn:
				a = b
				b = outline[k]
			s.quad(Vector3(a.x, 0, a.y), Vector3(b.x, 0, b.y), Vector3(b.x, y, b.y), Vector3(a.x, y, a.y),
					Color(0.72, 0.71, 0.68))


static func _add_strip(road: Surface, paint: Surface, solid: Surface, item: Array) -> void:
	var kind := int(item[0])
	var half: float = item[1] * 0.5
	var along: float = item[2]
	var flat: Array = item[3]
	var points := PackedVector3Array()
	for k in range(0, flat.size(), 3):
		points.append(Vector3(flat[k], flat[k + 1], flat[k + 2]))
	var sides := _sides(points)
	match kind:
		Strip.PARAPET:
			_extrude(solid, points, sides, half, 0.95, -0.6, Color(0.66, 0.65, 0.62))
		Strip.WALL:  # side of an open cutting, up to a low barrier above ground
			_wall(solid, points, sides, half, 0.9, 0.9)
		Strip.TUNNEL:
			for e: float in [-1.0, 1.0]:
				var side_points := PackedVector3Array()
				for k in points.size():
					side_points.append(points[k] + sides[k] * e * half)
				_wall(solid, side_points, sides, 0.15, -0.05, -0.05)
			_roof(solid, points, sides, half)
		Strip.SHOULDER:  # bare earth under the edge of country roads
			var start := road.v.size()
			for k in points.size():
				for e: float in [-half, half]:
					var q := points[k] + sides[k] * e + Vector3.UP * 0.025
					road.vertex(q, Vector3.UP, Color(0.60, 0.43, 0.30), Vector2(q.x, q.z))
					road.uv2[-1] = Vector2(-9, 0)
			for k in points.size() - 1:
				var l := start + k * 2
				road.i.append_array([l, l + 2, l + 3, l, l + 3, l + 1])
		Strip.DECK:
			_deck(solid, points, sides, half)
		_:
			var base := paint.v.size()
			var dashed := 1.0 if kind in [Strip.WHITE_DASH, Strip.YELLOW_DASH] else 0.0
			for k in points.size():
				if k > 0:
					along += points[k].distance_to(points[k - 1])
				for e: float in [-half, half]:
					paint.vertex(points[k] + sides[k] * e + Vector3.UP * PAINT_Y, Vector3.UP, PAINT[kind],
							Vector2(along, dashed))
			for k in points.size() - 1:
				var l := base + k * 2
				paint.i.append_array([l, l + 2, l + 3, l, l + 3, l + 1])


static func _sides(points: PackedVector3Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	for k in points.size():
		var d := points[mini(k + 1, points.size() - 1)] - points[maxi(k - 1, 0)]
		out.append(Vector3(-d.z, 0, d.x).normalized())
	return out


static func _extrude(s: Surface, points: PackedVector3Array, sides: PackedVector3Array, half: float,
		top: float, bottom: float, color: Color) -> void:
	var up := Vector3.UP * top
	var down := Vector3.UP * bottom
	for k in points.size() - 1:
		var l0 := points[k] - sides[k] * half
		var r0 := points[k] + sides[k] * half
		var l1 := points[k + 1] - sides[k + 1] * half
		var r1 := points[k + 1] + sides[k + 1] * half
		s.quad(l0 + up, l1 + up, r1 + up, r0 + up, color)
		s.quad(l0 + down, l1 + down, l1 + up, l0 + up, color)
		s.quad(r1 + down, r0 + down, r0 + up, r1 + up, color)
	for k: int in [0, points.size() - 1]:  # close both ends
		var l := points[k] - sides[k] * half
		var r := points[k] + sides[k] * half
		if k > 0:
			var swap := l
			l = r
			r = swap
		s.quad(r + down, l + down, l + up, r + up, color)


## A wall from the road surface up to a fixed height.
static func _wall(s: Surface, points: PackedVector3Array, sides: PackedVector3Array, half: float,
		top_a: float, top_b: float) -> void:
	var color := Color(0.62, 0.61, 0.58)
	for k in points.size() - 1:
		var a := points[k] + Vector3.DOWN * 0.2
		var b := points[k + 1] + Vector3.DOWN * 0.2
		var a_top := Vector3(a.x, top_a, a.z)
		var b_top := Vector3(b.x, top_b, b.z)
		var sa := sides[k] * half
		var sb := sides[k + 1] * half
		s.quad(a_top - sa, b_top - sb, b_top + sb, a_top + sa, color)
		s.quad(a - sa, b - sb, b_top - sb, a_top - sa, color)
		s.quad(b + sb, a + sa, a_top + sa, b_top + sb, color)


## Ceiling of a tunnel, and the beam above each mouth.
static func _roof(s: Surface, points: PackedVector3Array, sides: PackedVector3Array, half: float) -> void:
	var color := Color(0.50, 0.49, 0.47)
	for k in points.size() - 1:
		var a := Vector3(points[k].x, -0.45, points[k].z)
		var b := Vector3(points[k + 1].x, -0.45, points[k + 1].z)
		s.quad(a + sides[k] * half, b + sides[k + 1] * half, b - sides[k + 1] * half, a - sides[k] * half, color)
	for k: int in [0, points.size() - 1]:
		var side := sides[k] * half
		var ahead := Vector3(sides[k].z, 0, -sides[k].x) * 0.15
		var foot := Vector3(points[k].x, -0.45, points[k].z)
		var top := Vector3.UP * 1.35
		for e: float in [-1.0, 1.0]:
			var p := foot + ahead * e
			s.quad(p + side * e, p - side * e, p - side * e + top, p + side * e + top, color)
		s.quad(foot - side - ahead + top, foot - side + ahead + top, foot + side + ahead + top, foot + side - ahead + top, color)


## Ground with holes where roads go below it: pieces of [z0, z1, left z0, left z1, right z0, right z1].
static func _ground(pieces: Array) -> Surface:
	var s := Surface.new()
	for p: Array in pieces:
		var base := s.v.size()
		for q: Vector3 in [Vector3(p[2], 0, p[0]), Vector3(p[4], 0, p[0]), Vector3(p[5], 0, p[1]), Vector3(p[3], 0, p[1])]:
			s.vertex(q, Vector3.UP, Color.WHITE, Vector2(q.x, q.z) / 1000.0)
		s.i.append_array([base, base + 1, base + 2, base, base + 2, base + 3])
	return s


## Side walls and underside of raised roads: solid to the ground when low, a slab when high.
static func _deck(s: Surface, points: PackedVector3Array, sides: PackedVector3Array, half: float) -> void:
	var color := Color(0.55, 0.54, 0.51)
	for k in points.size() - 1:
		var a := points[k]
		var b := points[k + 1]
		var solid := minf(a.y, b.y) < 2.8
		var a_low := Vector3(a.x, 0.0 if solid else a.y - 1.0, a.z)
		var b_low := Vector3(b.x, 0.0 if solid else b.y - 1.0, b.z)
		var sa := sides[k] * half
		var sb := sides[k + 1] * half
		s.quad(a_low - sa, b_low - sb, b - sb, a - sa, color)
		s.quad(b_low + sb, a_low + sa, a + sa, b + sb, color)
		if not solid:
			s.quad(a_low + sa, b_low + sb, b_low - sb, a_low - sa, color)


static func _add_zebra(s: Surface, z: Array) -> void:
	var centre := Vector3(z[0], z[1] + PAINT_Y + 0.004, z[2])
	var side := Vector3(z[3], 0, z[4])
	var ahead := Vector3(side.z, 0, -side.x) * 1.6
	var off: float = -z[5] + 0.5
	while off + 0.5 < z[5]:
		var a := centre + side * off
		var b := a + side * 0.5
		var base := s.v.size()
		for p: Vector3 in [a - ahead, a + ahead, b + ahead, b - ahead]:
			s.vertex(p, Vector3.UP, PAINT[Strip.WHITE], Vector2.ZERO)
		s.i.append_array([base, base + 1, base + 2, base, base + 2, base + 3])
		off += 1.0


static func _add_box(s: Surface, foot: Vector3, size: Vector3, color: Color) -> void:
	var x := Vector3(size.x, 0, 0)
	var z := Vector3(0, 0, size.z)
	var y := Vector3(0, size.y, 0)
	var corners := [foot - x - z, foot + x - z, foot + x + z, foot - x + z]
	for k in 4:
		var a: Vector3 = corners[k]
		var b: Vector3 = corners[(k + 1) % 4]
		s.quad(b, a, a + y, b + y, color)


static func _lamp_transforms(items: Array) -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	for p: Array in items:
		out.append(Transform3D(Basis(Vector3.UP, p[3]), Vector3(p[0], p[1], p[2])))
	return out


static func _palm_transforms(items: Array) -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	for p: Array in items:
		var turn := Basis(Vector3.UP, fposmod(p[0] * 7.3 + p[2], TAU))
		out.append(Transform3D(turn.scaled(Vector3.ONE * p[3]), Vector3(p[0], p[1], p[2])))
	return out
