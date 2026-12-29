extends SceneTree
## Measures the car on flat ground and checks it against its class.
## Run: godot --headless --path . --script res://tests/car_test.gd

const CAR := "res://cars/tevy/car.tscn"

var _car: Vehicle
var _failures := 0


func _initialize() -> void:
	var ground := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	# A box, because Jolt's world boundary ends after a kilometre or so.
	var slab := BoxShape3D.new()
	slab.size = Vector3(40000, 10, 40000)
	shape.shape = slab
	shape.position.y = -5.0
	ground.add_child(shape)
	root.add_child(ground)
	_car = load(CAR).instantiate()
	_car.auto_input = false
	root.add_child(_car)
	_run()


func _run() -> void:
	await process_frame
	await _parked()
	await _acceleration()
	await _braking()
	await _cornering()
	await _tapped_steering()
	await _handbrake()
	await _reverse()
	await _origin_shift()
	print("FAILED: %d" % _failures if _failures else "All car checks passed")
	quit(1 if _failures else 0)


func _check(label: String, value: float, low: float, high: float, unit := "") -> void:
	var ok := value >= low and value <= high
	_failures += int(not ok)
	print("%s  %s: %.2f %s (expected %s to %s)" % ["ok  " if ok else "FAIL", label, value, unit, low, high])


func _controls(throttle := 0.0, brake := 0.0, steer := 0.0, handbrake := 0.0) -> void:
	_car.input_throttle = throttle
	_car.input_brake = brake
	_car.input_steer = steer
	_car.input_handbrake = handbrake


func _step(seconds: float) -> void:
	for i in roundi(seconds * Engine.physics_ticks_per_second):
		await physics_frame


func _reset() -> void:
	_controls()
	_car.place(Transform3D.IDENTITY)
	await _step(1.0)


## Drive straight until the speed is reached. Returns the time taken.
func _reach(kmh: float, limit := 60.0) -> float:
	var ticks := 0
	_controls(1.0)
	while _car.speed_kmh < kmh and ticks < limit * 120:
		await physics_frame
		ticks += 1
	return ticks / 120.0


func _parked() -> void:
	await _reset()
	var start := _car.global_position
	await _step(10.0)
	_check("Parked drift over 10 s", _car.global_position.distance_to(start) * 1000.0, 0, 5, "mm")
	# Same again on an 8 % slope, made by tilting gravity.
	var space := root.get_world_3d().space
	var tilted := Vector3(0, -1, 0.08).normalized()
	PhysicsServer3D.area_set_param(space, PhysicsServer3D.AREA_PARAM_GRAVITY_VECTOR, tilted)
	await _step(2.0)
	_check("Slope pulls on the car", _car.global_position.distance_to(start) * 1000.0, 0.5, 30, "mm")
	start = _car.global_position
	await _step(10.0)
	_check("Parked drift on 8 % slope", _car.global_position.distance_to(start) * 1000.0, 0, 10, "mm")
	PhysicsServer3D.area_set_param(space, PhysicsServer3D.AREA_PARAM_GRAVITY_VECTOR, Vector3.DOWN)


func _acceleration() -> void:
	await _reset()
	_check("0-100 km/h", await _reach(100.0), 9.0, 12.5, "s")
	await _step(90.0)
	_check("Top speed", _car.speed_kmh, 180, 205, "km/h")
	_check("Sideways wander at top speed", absf(_car.global_position.x), 0, 1, "m")


func _braking() -> void:
	await _reset()
	await _reach(102.0)
	_controls(0.0, 1.0)
	while _car.speed_kmh > 100.0:
		await physics_frame
	var from := _car.global_position
	while _car.speed_kmh > 0.5:
		await physics_frame
	_check("100-0 km/h", _car.global_position.distance_to(from), 36, 48, "m")


func _cornering() -> void:
	await _reset()
	await _reach(70.0)
	var best := 0.0
	var lean := 0.0
	var before := _car.linear_velocity
	var smooth := 0.0
	for i in 8 * 120:
		_controls(1.0 if _car.speed_kmh < 70.0 else 0.0, 0.0, 1.0)
		await physics_frame
		var a := (_car.linear_velocity - before) * 120.0
		before = _car.linear_velocity
		smooth = lerpf(smooth, absf(a.dot(_car.global_basis.x)), 0.05)
		best = maxf(best, smooth)
		lean = maxf(lean, absf(rad_to_deg(asin(_car.global_basis.x.y))))
	_check("Max lateral g", best / 9.81, 0.75, 0.98, "g")
	_check("Body roll", lean, 1, 7, "deg")
	_check("Steers right", -_car.angular_velocity.y, 0.1, 2.0, "rad/s")


func _tapped_steering() -> void:
	for kmh: float in [130.0, 180.0]:
		await _reset()
		await _reach(kmh, 90.0)
		var worst := 0.0
		var pull := 0.0
		# Swerve right, left, right, then let go.
		for steer: float in [1.0, -1.0, 1.0, 0.0]:
			_controls(0.6, 0.0, steer)
			for i in roundi((3.0 if steer == 0.0 else 0.5) * 120):
				await physics_frame
				var v := _car.linear_velocity.normalized()
				worst = maxf(worst, absf(rad_to_deg(asin(v.dot(_car.global_basis.x)))))
				pull = maxf(pull, absf(_car.angular_velocity.y) * _car.linear_velocity.length() / 9.81)
		_check("Swerve strength at %d" % kmh, pull, 0.3, 0.85, "g")
		_check("Worst slide angle at %d" % kmh, worst, 0, 8, "deg")
		_check("Yaw rate 3 s after release at %d" % kmh, absf(_car.angular_velocity.y), 0, 0.02, "rad/s")
		_check("Upright", _car.global_basis.y.y, 0.98, 1.01)


func _handbrake() -> void:
	await _reset()
	await _reach(60.0)
	_controls(0.0, 0.0, 1.0, 1.0)
	var turned := 0.0
	while _car.speed_kmh > 2.0:
		await physics_frame
		turned += -_car.angular_velocity.y / 120.0
	_check("Handbrake turn from 60", rad_to_deg(turned), 45, 270, "deg")


func _reverse() -> void:
	await _reset()
	_controls(0.0, 1.0)
	await _step(4.0)
	_check("Reverses when brake is held at rest", _car.global_position.z, 2, 40, "m")
	_controls(1.0)
	await _step(6.0)
	_check("Forward gear after reverse", _car.gear, 1, 4)


func _origin_shift() -> void:
	await _reset()
	await _reach(90.0)
	var speed := _car.speed_kmh
	var from := _car.global_position
	_car.shift_origin(Vector3(2000, 0, 2000))
	await physics_frame
	await physics_frame
	var moved := _car.global_position - from - Vector3(2000, 0, 2000)
	_check("Position error after origin shift", moved.length(), 0, 0.7, "m")
	_check("Speed change after origin shift", absf(_car.speed_kmh - speed), 0, 1, "km/h")
