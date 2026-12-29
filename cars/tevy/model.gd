extends Node3D
## Original compact sedan body, built in code. Used by Vehicle through
## make_wheel() and set_lights().

const HALF_LENGTH := 2.22
const AXLE := 1.32
const ARCH_RADIUS := 0.365
const WHEEL_Y := 0.31
const SILL := 0.21
const INSIDE := Vector3(0, 0.6, 0)
const CORNER := 0.87

@export var colour := Color(0.03, 0.24, 0.30)

var _paint: StandardMaterial3D
var _glass := MeshKit.paint(Color(0.015, 0.02, 0.025), 0.06, 0.2)
var _black := MeshKit.paint(Color(0.02, 0.02, 0.022), 0.6)
var _under := MeshKit.paint(Color(0.012, 0.012, 0.012), 1.0)
var _chrome := MeshKit.paint(Color(0.75, 0.76, 0.78), 0.2, 0.9)
var _alloy := MeshKit.paint(Color(0.62, 0.64, 0.67), 0.35, 0.7)
var _rubber := MeshKit.paint(Color(0.025, 0.025, 0.027), 0.9)
var _plate := MeshKit.paint(Color(0.85, 0.86, 0.88), 0.5)
var _headlamp := MeshKit.paint(Color(0.85, 0.9, 0.95), 0.1, 0.3)
var _tail_lamp := MeshKit.paint(Color(0.35, 0.01, 0.015), 0.15)
var _brake_lamp := MeshKit.paint(Color(0.35, 0.01, 0.015), 0.15)
var _reverse_lamp := MeshKit.paint(Color(0.7, 0.7, 0.7), 0.2)

# Side outline as (z, value) points, nose to tail.
var _deck := _curve([[-2.22, 0.70], [-2.19, 0.745], [-2.10, 0.785], [-1.6, 0.875], [-1.05, 0.945],
		[0.0, 0.965], [1.3, 1.01], [1.9, 1.035], [2.12, 1.035], [2.19, 1.01], [2.22, 0.96]])
var _half_width := _curve([[-2.22, 0.66], [-2.17, 0.715], [-2.05, 0.775], [-1.75, 0.835], [-1.3, 0.865],
		[0.0, 0.868], [1.3, 0.865], [1.8, 0.835], [2.1, 0.775], [2.18, 0.735], [2.22, 0.69]])


func _init() -> void:
	name = "Model"


func _ready() -> void:
	_paint = MeshKit.paint(colour, 0.32, 0.35)
	_paint.clearcoat_enabled = true
	_paint.clearcoat = 0.8
	_paint.clearcoat_roughness = 0.08
	_tail_lamp.emission_enabled = true
	_tail_lamp.emission = Color(1, 0.03, 0.02)
	_tail_lamp.emission_energy_multiplier = 0.25
	for lamp: StandardMaterial3D in [_brake_lamp, _reverse_lamp]:
		lamp.emission_enabled = true
		lamp.emission_energy_multiplier = 0.0
	_brake_lamp.emission = Color(1, 0.04, 0.02)
	_reverse_lamp.emission = Color(1, 1, 0.95)
	_build_shell()
	_build_cabin()
	_build_underside()
	_build_details()


func set_lights(brake: bool, reverse: bool) -> void:
	_brake_lamp.emission_energy_multiplier = 4.0 if brake else 0.25
	_reverse_lamp.emission_energy_multiplier = 2.0 if reverse else 0.0


## side is -1 for the left wheels and +1 for the right.
func make_wheel(radius: float, width: float, side: float) -> Node3D:
	var wheel := Node3D.new()
	var half := width / 2.0
	var rim := radius * 0.68
	var tyre: Array[Vector2] = [Vector2(rim, -half * 0.86), Vector2(radius * 0.86, -half), Vector2(radius * 0.965, -half * 0.92),
			Vector2(radius, -half * 0.72), Vector2(radius, half * 0.72), Vector2(radius * 0.965, half * 0.92),
			Vector2(radius * 0.86, half), Vector2(rim, half * 0.86)]
	wheel.add_child(MeshKit.lathe(tyre, 40, Vector3.ZERO, _rubber))
	var barrel := _black.duplicate() as StandardMaterial3D
	barrel.cull_mode = BaseMaterial3D.CULL_DISABLED
	var dish: Array[Vector2] = [Vector2(rim, half * 0.86 * side), Vector2(rim * 0.95, half * 0.2 * side), Vector2(0.001, half * 0.1 * side)]
	wheel.add_child(MeshKit.lathe(dish, 32, Vector3(-side, 0, 0), barrel))
	var lip: Array[Vector2] = [Vector2(rim * 1.02, half * 0.88 * side), Vector2(rim * 0.99, half * 0.98 * side),
			Vector2(rim * 0.91, half * 0.92 * side), Vector2(rim * 0.90, half * 0.6 * side)]
	var lip_material := _alloy.duplicate() as StandardMaterial3D
	lip_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	wheel.add_child(MeshKit.lathe(lip, 40, Vector3(-side, 0, 0), lip_material))
	for i in 5:
		for offset: float in [-0.13, 0.13]:
			var spoke := MeshKit.box(Vector3(0.022, rim * 0.80, 0.028), Vector3.ZERO, _alloy)
			var turn := Basis(Vector3.RIGHT, TAU * i / 5.0 + offset)
			spoke.transform = Transform3D(turn, Vector3(half * 0.72 * side, 0, 0) + turn * Vector3(0, rim * 0.52, 0))
			wheel.add_child(spoke)
	var hub: Array[Vector2] = [Vector2(rim * 0.24, half * 0.5 * side), Vector2(rim * 0.22, half * 0.86 * side), Vector2(0.001, half * 0.9 * side)]
	wheel.add_child(MeshKit.lathe(hub, 16, Vector3(-side, 0, 0), lip_material))
	return wheel


func _build_shell() -> void:
	var stations := PackedFloat32Array()
	for i in 112:
		stations.append(lerpf(-HALF_LENGTH, HALF_LENGTH, i / 111.0))
	for axle: float in [-AXLE, AXLE]:
		for edge: float in [-ARCH_RADIUS, ARCH_RADIUS]:
			for nudge: float in [-0.0005, 0.0005]:
				stations.append(axle + edge + nudge)
	stations.sort()
	var ring := _ring(0.0).size()
	var points := PackedVector3Array()
	for z in stations:
		points.append_array(_ring(z))
	add_child(MeshKit.grid(_bend_all(points), ring, INSIDE, _paint))
	# Close the nose and tail.
	for z: float in [-HALF_LENGTH, HALF_LENGTH]:
		var edge := _ring(z)
		var cap := PackedVector3Array()
		for k in ring / 2:
			for step in 9:
				cap.append(edge[k].lerp(edge[ring - 1 - k], step / 8.0))
		add_child(MeshKit.grid(_bend_all(cap), 9, Vector3.ZERO, _paint))


## Cross-section of the lower body at z, from the left sill over the top to the right sill.
func _ring(z: float) -> PackedVector3Array:
	var left := PackedVector3Array()
	var low := _lower_edge(z)
	var deck := _deck.sample_baked(z)
	var shoulder := deck - 0.07
	for i in 11:
		var y := lerpf(low, shoulder, i / 10.0)
		left.append(Vector3(-_side_x(z, y), y, z))
	var edge := _side_x(z, shoulder)
	for i in range(1, 7):
		var a := PI / 2.0 * i / 6.0
		left.append(Vector3(-(edge - 0.09 * (1.0 - cos(a))), shoulder + 0.055 * sin(a), z))
	var inner := edge - 0.09
	for i in range(1, 8):
		var t := i / 8.0
		left.append(Vector3(-inner * (1.0 - t), deck - 0.015 + 0.015 * (1.0 - pow(1.0 - t, 2)), z))
	var all := left.duplicate()
	for i in range(left.size() - 1, -1, -1):
		all.append(Vector3(-left[i].x, left[i].y, z))
	return all


## Sweeps the corners of the nose and tail back, so the ends are curved from above.
func _bend(p: Vector3) -> Vector3:
	var amount := smoothstep(1.62, HALF_LENGTH, absf(p.z)) * 0.17
	p.z -= signf(p.z) * amount * pow(p.x / 0.8, 2)
	return p


func _bend_all(points: PackedVector3Array) -> PackedVector3Array:
	for i in points.size():
		points[i] = _bend(points[i])
	return points


func _lower_edge(z: float) -> float:
	var low := SILL
	for axle: float in [-AXLE, AXLE]:
		var d := absf(z - axle)
		if d < ARCH_RADIUS:
			low = WHEEL_Y + sqrt(ARCH_RADIUS * ARCH_RADIUS - d * d)
	return low


## Half width of the body side at a given height: fullest at mid-door.
func _side_x(z: float, y: float) -> float:
	var bulge := (y - 0.62) / 0.42
	return _half_width.sample_baked(z) - 0.045 * bulge * bulge


## Cabin surface. t runs round the outline (0-1 windscreen, 1-2 right side,
## 2-3 rear window, 3-4 left side) and s from the waist (0) to the roof edge (1).
func _cabin(t: float, s: float) -> Vector3:
	t = fposmod(t, 4.0)
	var along := lerpf(-CORNER, CORNER, fmod(t, 1.0))
	var across := pow(1.0 - pow(absf(along), 5.0), 0.2)
	var p: Vector2
	match int(t):
		0: p = Vector2(along, -across)
		1: p = Vector2(across, along)
		2: p = Vector2(-along, across)
		_: p = Vector2(-across, -along)
	var front := lerpf(-1.10, -0.26, s)
	var rear := lerpf(1.62, 0.92, pow(s, 0.9))
	var half := lerpf(0.765, 0.575, pow(s, 1.25))
	return Vector3(p.x * half, lerpf(0.90, 1.405, s), (front + rear) / 2.0 + p.y * (rear - front) / 2.0)


func _build_cabin() -> void:
	add_child(MeshKit.sheet(func(u: float, v: float) -> Vector3: return _cabin(u * 4.0, v), 96, 10, INSIDE, _glass))
	for span: Array in [[0.945, 1.055], [1.475, 1.525], [1.80, 2.06], [2.94, 3.20], [3.475, 3.525], [3.945, 4.055]]:
		_cabin_patch(span[0], span[1], 0.0, 1.0, _black if span[1] - span[0] < 0.06 else _paint)
	_cabin_patch(0.0, 4.0, 0.93, 1.0, _paint, 96)
	# Roof panel with a slight crown, meeting the roof edge.
	add_child(MeshKit.sheet(func(u: float, v: float) -> Vector3:
			var edge := _raised(u * 4.0, 1.0, 0.006)
			var middle := Vector3(0, 0, 0.33)
			var r := 1.0 - v
			var p := middle.lerp(edge, r)
			p.y = edge.y + 0.06 * (1.0 - pow(r, 2.6))
			return p, 96, 10, INSIDE, _paint))


func _cabin_patch(t0: float, t1: float, s0: float, s1: float, material: Material, columns := 10) -> void:
	add_child(MeshKit.sheet(func(u: float, v: float) -> Vector3:
			return _raised(lerpf(t0, t1, u), lerpf(s0, s1, v), 0.006), columns, 8, INSIDE, material))


func _raised(t: float, s: float, by: float) -> Vector3:
	var p := _cabin(t, s)
	var out := Vector3(p.x, 0.0, p.z - 0.33).normalized()
	return p + (out + Vector3.UP * 0.4) * by


func _build_underside() -> void:
	add_child(MeshKit.box(Vector3(1.04, 0.48, 3.9), Vector3(0, 0.46, 0), _under))
	add_child(MeshKit.box(Vector3(1.60, 0.30, 1.86), Vector3(0, 0.36, 0), _under))
	var well := _under.duplicate() as StandardMaterial3D
	well.cull_mode = BaseMaterial3D.CULL_DISABLED
	for axle: float in [-AXLE, AXLE]:
		for side: float in [-1.0, 1.0]:
			add_child(MeshKit.sheet(func(u: float, v: float) -> Vector3:
					var a := PI * u
					var z := axle - cos(a) * ARCH_RADIUS
					var y := WHEEL_Y + sin(a) * ARCH_RADIUS
					return Vector3(side * lerpf(_side_x(z, y) - 0.003, 0.5, v), y, z), 24, 1, INSIDE, well))


func _build_details() -> void:
	for side: float in [-1.0, 1.0]:
		# Wrap-round lamps: a piece on the end of the car and a piece on the side.
		_side_patch(side, -2.215, -1.84, 0.555, 0.63, 0.63, 0.715, _headlamp)
		_end_patch(-1, side * 0.36, side * 0.655, 0.555, 0.63, _headlamp)
		_side_patch(side, 1.93, 2.215, 0.80, 0.90, 0.76, 0.885, _tail_lamp)
		_end_patch(1, side * 0.40, side * 0.685, 0.76, 0.885, _brake_lamp)
		_end_patch(1, side * 0.30, side * 0.395, 0.76, 0.885, _reverse_lamp)
		# Black sill strip, door gaps and handles.
		_side_patch(side, -0.95, 0.95, 0.21, 0.27, 0.21, 0.27, _black)
		for z: float in [-0.93, 0.26]:
			_side_patch(side, z - 0.004, z + 0.004, 0.27, 0.90, 0.27, 0.90, _black)
		_side_patch(side, 1.02, 1.028, 0.62, 0.92, 0.62, 0.92, _black)
		for z: float in [0.08, 0.86]:
			_side_patch(side, z - 0.09, z + 0.09, 0.795, 0.82, 0.80, 0.825, _chrome, 0.012)
		# Door mirrors.
		var mirror := MeshInstance3D.new()
		var ball := SphereMesh.new()
		ball.radius = 0.5
		ball.height = 1.0
		ball.material = _paint
		mirror.mesh = ball
		mirror.scale = Vector3(0.20, 0.13, 0.13)
		mirror.position = Vector3(side * 0.865, 1.02, -0.66)
		add_child(mirror)
		add_child(MeshKit.box(Vector3(0.12, 0.03, 0.06), Vector3(side * 0.77, 0.985, -0.66), _black))
		add_child(MeshKit.box(Vector3(0.15, 0.09, 0.01), Vector3(side * 0.865, 1.02, -0.598), _glass))
	# Grille, lower intake, rear bumper insert and number plates.
	_end_patch(-1, -0.33, 0.33, 0.555, 0.63, _black)
	_end_patch(-1, -0.33, 0.33, 0.594, 0.601, _chrome, 0.009)
	_end_patch(-1, -0.52, 0.52, 0.26, 0.39, _black)
	_end_patch(1, -0.56, 0.56, 0.23, 0.36, _black)
	_end_patch(-1, -0.23, 0.23, 0.42, 0.52, _plate, 0.012)
	_end_patch(1, -0.23, 0.23, 0.60, 0.71, _plate, 0.012)


## A thin panel that follows the body side. Heights are given at both ends.
func _side_patch(side: float, z0: float, z1: float, low0: float, high0: float, low1: float, high1: float, material: Material, raise := 0.004) -> void:
	add_child(MeshKit.sheet(func(u: float, v: float) -> Vector3:
			var z := lerpf(z0, z1, u)
			var y := lerpf(lerpf(low0, low1, u), lerpf(high0, high1, u), v)
			return _bend(Vector3(side * (_side_x(z, y) + raise), y, z)), 10, 6, INSIDE, material))


func _end_patch(end: int, x0: float, x1: float, y0: float, y1: float, material: Material, raise := 0.004) -> void:
	add_child(MeshKit.sheet(func(u: float, v: float) -> Vector3:
			return _bend(Vector3(lerpf(x0, x1, u), lerpf(y0, y1, v), end * (HALF_LENGTH + raise))), 12, 1, INSIDE, material))


func _curve(points: Array) -> Curve:
	var curve := Curve.new()
	curve.min_domain = -HALF_LENGTH
	curve.max_domain = HALF_LENGTH
	curve.bake_resolution = 400
	for p: Array in points:
		curve.add_point(Vector2(p[0], p[1]))
	# Smooth tangents through neighbouring points.
	for i in curve.point_count:
		var a := curve.get_point_position(maxi(i - 1, 0))
		var b := curve.get_point_position(mini(i + 1, curve.point_count - 1))
		var slope := (b.y - a.y) / (b.x - a.x)
		curve.set_point_left_tangent(i, slope)
		curve.set_point_right_tangent(i, slope)
	return curve
