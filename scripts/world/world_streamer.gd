class_name WorldStreamer
extends Node3D
## Loads map tiles around a target and keeps the target near the scene origin.
##
## "Map" positions are metres from the public start landmark. "Scene" positions are what Godot
## uses. They differ by `origin`, which moves in whole tiles as the car travels.

signal origin_shifted(offset: Vector3)

const WORLD := "res://data/world/"
const SHIFT_DISTANCE := 1500.0

@export var load_distance := 1300.0
var target: Node3D
var index: Dictionary
var origin := Vector3.ZERO

var _tile_size := 1000.0
var _exists := {}
var _tiles := {}  # Vector2i -> {node, lines}
var _jobs := {}  # Vector2i -> task id
var _done := []
var _lock := Mutex.new()
var _road_material := ShaderMaterial.new()
var _paint_material := ShaderMaterial.new()
var _ground_material := ShaderMaterial.new()
var _plain_material := StandardMaterial3D.new()
var _ground_mesh := PlaneMesh.new()
var _lamp_mesh := PropMeshes.lamp()
var _palm_mesh := PropMeshes.palm()
var _far_ground := MeshInstance3D.new()


func _ready() -> void:
	index = JSON.parse_string(FileAccess.get_file_as_string(WORLD + "index.json"))
	_tile_size = index.tile_size
	for t: Array in index.tiles:
		_exists[Vector2i(t[0], t[1])] = true
	var grain := _make_grain()
	for pair: Array in [[_road_material, "road"], [_paint_material, "marking"], [_ground_material, "ground"]]:
		pair[0].shader = load("res://shaders/%s.gdshader" % pair[1])
		pair[0].set_shader_parameter("grain", grain)
	_plain_material.vertex_color_use_as_albedo = true
	_plain_material.roughness = 0.9
	_lamp_mesh.surface_set_material(0, _plain_material)
	_palm_mesh.surface_set_material(0, _plain_material)
	_ground_mesh.size = Vector2.ONE * _tile_size
	_ground_mesh.material = _ground_material
	# Plain ground under and beyond the loaded tiles.
	var far := PlaneMesh.new()
	far.size = Vector2.ONE * 16000.0
	var far_material := StandardMaterial3D.new()
	far_material.albedo_color = Color(0.36, 0.36, 0.21)
	far_material.roughness = 1.0
	far.material = far_material
	_far_ground.mesh = far
	_far_ground.position.y = -9.0
	add_child(_far_ground)


func _exit_tree() -> void:
	for id: int in _jobs.values():
		WorkerThreadPool.wait_for_task_completion(id)


func to_map(scene_position: Vector3) -> Vector3:
	return scene_position + origin


func to_scene(map_position: Vector3) -> Vector3:
	return map_position - origin


## Move the origin near a map position and load the tiles there before returning.
func jump_to(map_position: Vector3) -> void:
	_set_origin(_tile_corner(_tile_at(map_position)))
	for key: Vector2i in _wanted(map_position, 200.0):
		if not _tiles.has(key):
			_place(key, _build(key))


func _physics_process(_delta: float) -> void:
	if target == null:
		return
	var at := target.global_position
	if Vector2(at.x, at.z).length() > SHIFT_DISTANCE:
		_set_origin(_tile_corner(_tile_at(to_map(at))))
	# Never let the car outrun the loader: anything this close is loaded at once.
	var here := to_map(target.global_position)
	for key: Vector2i in _wanted(here, 60.0):
		if not _tiles.has(key):
			_place(key, _build(key))


func _process(_delta: float) -> void:
	if target == null:
		return
	var here := to_map(target.global_position)
	_far_ground.position = Vector3(target.global_position.x, -9.0, target.global_position.z)
	var wanted := _wanted(here, load_distance)
	for key: Vector2i in wanted:
		if not _tiles.has(key) and not _jobs.has(key):
			_jobs[key] = WorkerThreadPool.add_task(_build_async.bind(key))
	for key: Vector2i in _tiles.keys():
		if _distance(key, here) > load_distance + 300.0:
			_tiles[key].node.queue_free()
			_tiles.erase(key)
	_lock.lock()
	var ready_tile: Variant = _done.pop_front()
	_lock.unlock()
	if ready_tile != null:  # one per frame keeps frame times even
		var key: Vector2i = ready_tile[0]
		WorkerThreadPool.wait_for_task_completion(_jobs[key])
		_jobs.erase(key)
		if not _tiles.has(key) and _distance(key, here) <= load_distance + 300.0:
			_place(key, ready_tile[1])


func is_busy() -> bool:
	return not _jobs.is_empty()


## Nearest road to a map position: {info, distance, half, point, direction}, or {} if none is loaded.
## `facing` prefers roads that run the same way as the car.
func nearest_road(map_position: Vector3, facing := Vector3.ZERO) -> Dictionary:
	var best := {}
	var best_score := INF
	for key: Vector2i in _wanted(map_position, 60.0):
		if not _tiles.has(key):
			continue
		var corner := _tile_corner(key)
		var p := map_position - corner
		for line: Dictionary in _tiles[key].lines:
			var points: PackedVector3Array = line.points
			for k in points.size() - 1:
				var q := Geometry3D.get_closest_point_to_segment(p, points[k], points[k + 1])
				var gap := p - q
				var d := Vector2(gap.x, gap.z).length()
				var score := maxf(0.0, d - line.half[k]) + d * 0.05 + absf(gap.y) * 2.0
				if score > best_score:
					continue
				var way := (points[k + 1] - points[k]).normalized()
				if facing != Vector3.ZERO:
					score += 4.0 * (1.0 - absf(way.dot(facing)))
				if score < best_score:
					best_score = score
					best = {"info": index.roads[line.road], "distance": d, "half": line.half[k],
							"point": q + corner, "direction": way}
	return best


## The point on one given road (its place in index.roads) nearest to a map position on the ground plan,
## in the same form as nearest_road(), or {} if that road is not loaded here.
func point_on_road(road: int, map_position: Vector3) -> Dictionary:
	var best := {}
	var best_gap := INF
	for key: Vector2i in _wanted(map_position, 200.0):
		if not _tiles.has(key):
			continue
		var corner := _tile_corner(key)
		var flat := Vector2(map_position.x - corner.x, map_position.z - corner.z)
		for line: Dictionary in _tiles[key].lines:
			if line.road != road:
				continue
			var points: PackedVector3Array = line.points
			for k in points.size() - 1:
				var a := Vector2(points[k].x, points[k].z)
				var b := Vector2(points[k + 1].x, points[k + 1].z)
				var q := Geometry2D.get_closest_point_to_segment(flat, a, b)
				var gap := q.distance_to(flat)
				if gap < best_gap:
					best_gap = gap
					var t := a.distance_to(q) / maxf(a.distance_to(b), 0.001)
					best = {"info": index.roads[road], "distance": gap, "half": line.half[k],
							"point": points[k].lerp(points[k + 1], t) + corner,
							"direction": (points[k + 1] - points[k]).normalized()}
	return best


## Road centre lines near a map position, for the small map. Points are tile-local.
func lines_near(map_position: Vector3, reach: float) -> Array:
	var out := []
	for key: Vector2i in _wanted(map_position, reach):
		if _tiles.has(key):
			out.append({"corner": _tile_corner(key), "lines": _tiles[key].lines})
	return out


func _tile_at(p: Vector3) -> Vector2i:
	return Vector2i(floori(p.x / _tile_size), floori(p.z / _tile_size))


func _tile_corner(key: Vector2i) -> Vector3:
	return Vector3(key.x * _tile_size, 0, key.y * _tile_size)


func _distance(key: Vector2i, p: Vector3) -> float:
	var c := _tile_corner(key)
	var dx := maxf(maxf(c.x - p.x, p.x - c.x - _tile_size), 0.0)
	var dz := maxf(maxf(c.z - p.z, p.z - c.z - _tile_size), 0.0)
	return Vector2(dx, dz).length()


func _wanted(p: Vector3, reach: float) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var low := _tile_at(p - Vector3(reach, 0, reach))
	var high := _tile_at(p + Vector3(reach, 0, reach))
	for x in range(low.x, high.x + 1):
		for y in range(low.y, high.y + 1):
			if _distance(Vector2i(x, y), p) <= reach:
				out.append(Vector2i(x, y))
	out.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return _distance(a, p) < _distance(b, p))
	return out


func _set_origin(value: Vector3) -> void:
	var offset := origin - value
	if offset == Vector3.ZERO:
		return
	origin = value
	for tile: Dictionary in _tiles.values():
		tile.node.position += offset
		tile.node.reset_physics_interpolation()
	origin_shifted.emit(offset)


func _build_async(key: Vector2i) -> void:
	var result := _build(key)
	_lock.lock()
	_done.append([key, result])
	_lock.unlock()


func _build(key: Vector2i) -> Dictionary:
	if not _exists.has(key):
		return {"lines": []}
	return TileBuilder.build(WORLD + "tiles/%d_%d.json" % [key.x, key.y], index.roads)


func _place(key: Vector2i, built: Dictionary) -> void:
	var node := Node3D.new()
	node.name = "Tile_%d_%d" % [key.x, key.y]
	node.position = _tile_corner(key) - origin
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	if not built.get("ground"):  # tiles with tunnels bring their own ground, with holes
		var ground := CollisionShape3D.new()
		ground.shape = BoxShape3D.new()
		ground.shape.size = Vector3(_tile_size, 4.0, _tile_size)
		ground.position = Vector3(_tile_size * 0.5, -2.0, _tile_size * 0.5)
		body.add_child(ground)
	if built.get("shape"):
		var shape := CollisionShape3D.new()
		shape.shape = built.shape
		body.add_child(shape)
	node.add_child(body)

	var grass := MeshInstance3D.new()
	if built.get("ground"):
		grass.mesh = built.ground
		grass.material_override = _ground_material
	else:
		grass.mesh = _ground_mesh
		grass.position = Vector3(_tile_size * 0.5, 0, _tile_size * 0.5)
	node.add_child(grass)
	for part: Array in [["road", _road_material, false], ["paint", _paint_material, false],
			["solid", _plain_material, true]]:
		if built.get(part[0]):
			var mesh := MeshInstance3D.new()
			mesh.mesh = built[part[0]]
			mesh.material_override = part[1]
			mesh.cast_shadow = (GeometryInstance3D.SHADOW_CASTING_SETTING_ON if part[2]
					else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
			node.add_child(mesh)
	_add_props(node, _lamp_mesh, built.get("lamps", []))
	_add_props(node, _palm_mesh, built.get("palms", []))
	add_child(node)
	_tiles[key] = {"node": node, "lines": built.lines}


func _add_props(node: Node3D, mesh: Mesh, transforms: Array) -> void:
	if transforms.is_empty():
		return
	var multi := MultiMesh.new()
	multi.transform_format = MultiMesh.TRANSFORM_3D
	multi.mesh = mesh
	multi.instance_count = transforms.size()
	for k in transforms.size():
		multi.set_instance_transform(k, transforms[k])
	var instance := MultiMeshInstance3D.new()
	instance.multimesh = multi
	node.add_child(instance)


func _make_grain() -> ImageTexture:
	var noise := FastNoiseLite.new()
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.frequency = 0.03
	noise.fractal_octaves = 5
	var image := noise.get_seamless_image(512, 512)
	image.generate_mipmaps()
	return ImageTexture.create_from_image(image)
