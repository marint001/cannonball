class_name Vehicle
extends RigidBody3D
## A road car driven by the numbers in its stats.json.
##
## The body origin is on the ground, midway between the axles. The car faces -Z.
## Suspension is one ray per wheel. Tyres use a slip-angle curve with load
## sensitivity and a friction circle; ABS and traction control are built in.

const REVERSE := -1
## Below this speed (m/s) with no drive demand, tyres hold the car in place.
const HOLD_SPEED := 0.15
const REVERSE_DELAY := 0.35

@export_file("*.json") var stats_path := ""
## When true, reset_car sets the car upright where it is. Turn it off to
## handle the action elsewhere, e.g. to put the car back on the road.
@export var handles_reset := true

var controls_enabled := true
## Direct control for tests and AI drivers: set auto_input to false, then
## write input_throttle, input_brake, input_steer (+1 is right), input_handbrake.
var auto_input := true
var input_throttle := 0.0
var input_brake := 0.0
var input_steer := 0.0
var input_handbrake := 0.0

var stats: Dictionary
var speed_kmh := 0.0
var gear := 1
var rpm := 0.0
var throttle := 0.0
var braking := false
var steer_angle := 0.0

var _wheels: Array[Wheel] = []
var _brake := 0.0
var _steer := 0.0
var _shift_timer := 0.0
var _since_throttle := 0.0
var _reverse_wait := 0.0
var _torque_rpm := PackedFloat32Array()
var _torque_nm := PackedFloat32Array()
var _mass := 0.0
var _model: Node


class Wheel:
	var node: Node3D
	var mount: Vector3 ## Hub position at static ride height.
	var front: bool
	var driven: bool
	var other: Wheel ## Wheel on the same axle.
	var spring: float
	var damper: float
	var droop: float
	var anti_roll: float
	var static_load: float
	var peak_slip: float
	var compression := 0.0
	var spin := 0.0
	var grounded := false
	var contact: Vector3
	var normal := Vector3.UP
	var load := 0.0
	var anchor: Vector3
	var anchored := false


func _ready() -> void:
	stats = JSON.parse_string(FileAccess.get_file_as_string(stats_path))
	assert(stats, "Cannot read car stats: " + stats_path)
	_mass = stats.mass_kg
	mass = _mass
	var i: Array = stats.inertia_pitch_yaw_roll
	inertia = Vector3(i[0], i[1], i[2])
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	var com_z: float = -(stats.front_weight - 0.5) * stats.wheelbase
	center_of_mass = Vector3(0, stats.centre_of_mass_height, com_z)
	can_sleep = false
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp = 0.0
	collision_layer = 2
	collision_mask = 1 | 2
	physics_material_override = PhysicsMaterial.new()
	physics_material_override.friction = 0.35
	rpm = stats.engine.idle_rpm
	for point in stats.engine.torque_curve_nm:
		_torque_rpm.append(point[0])
		_torque_nm.append(point[1])
	_model = get_node_or_null("Model")
	_add_collision()
	_add_axle(true)
	_add_axle(false)


## Teleport with no speed. The origin of the transform is a point on the ground.
func place(target: Transform3D) -> void:
	global_transform = target.orthonormalized()
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	gear = 1
	_steer = 0.0
	_shift_timer = 0.0
	_reverse_wait = 0.0
	throttle = 0.0
	_brake = 0.0
	if stats:
		rpm = stats.engine.idle_rpm
	for w in _wheels:
		w.anchored = false
		w.compression = w.droop
	reset_physics_interpolation()


## Move with the world when its origin is shifted.
func shift_origin(offset: Vector3) -> void:
	global_position += offset
	for w in _wheels:
		w.anchor += offset
		w.contact += offset
	reset_physics_interpolation()


func _physics_process(delta: float) -> void:
	_read_input(delta)
	var forward := -global_basis.z
	var speed := linear_velocity.dot(forward)
	speed_kmh = linear_velocity.length() * 3.6

	var pedals := _select_gear(speed, delta)
	var drive := _engine_force(speed, pedals.x, delta)
	var brake_force: float = pedals.y * stats.brakes.max_force_n
	_update_steering(speed, delta)

	var parked := linear_velocity.length() < HOLD_SPEED * (3.0 if _wheels[0].anchored else 1.0) \
			and pedals.x < 0.02
	_update_suspension(delta)
	for w in _wheels:
		if w.grounded:
			_apply_tyre(w, drive, brake_force, parked, delta)
		else:
			w.anchored = false
	_apply_air_and_rolling(delta)
	_apply_stability(speed)
	_update_visuals(speed, pedals, delta)


func _read_input(delta: float) -> void:
	if auto_input:
		var on := controls_enabled
		input_throttle = Input.get_action_strength("throttle") if on else 0.0
		input_brake = Input.get_action_strength("brake") if on else 0.0
		input_steer = Input.get_axis("steer_left", "steer_right") if on else 0.0
		input_handbrake = Input.get_action_strength("handbrake") if on else 1.0
		if on and handles_reset and Input.is_action_just_pressed("reset_car"):
			_set_upright()
	# Keys are on or off, so ease the pedals in. Release is quicker than press.
	throttle = move_toward(throttle, input_throttle, delta * (3.0 if input_throttle > throttle else 8.0))
	_brake = move_toward(_brake, input_brake, delta * (4.5 if input_brake > _brake else 10.0))


func _set_upright() -> void:
	var flat := global_basis.z
	flat.y = 0.0
	if flat.length() < 0.1:
		flat = Vector3.BACK
	place(Transform3D(Basis.looking_at(-flat.normalized()), global_position + Vector3.UP * 0.4))


## Returns the pedals as (drive, brake) after allowing for reverse gear.
func _select_gear(speed: float, delta: float) -> Vector2:
	var slow := absf(speed) < 0.8
	if gear == REVERSE:
		if slow and throttle > 0.05 and input_brake < 0.05:
			gear = 1
	elif slow and input_brake > 0.05 and input_throttle < 0.05:
		_reverse_wait += delta
		if _reverse_wait > REVERSE_DELAY:
			gear = REVERSE
			_reverse_wait = 0.0
	else:
		_reverse_wait = 0.0
	return Vector2(_brake, throttle) if gear == REVERSE else Vector2(throttle, _brake)


## Runs the engine and automatic gearbox. Returns total force at the driven wheels.
func _engine_force(speed: float, pedal: float, delta: float) -> float:
	var engine: Dictionary = stats.engine
	var box: Dictionary = stats.gearbox
	var ratios: Array = box.ratios
	var rpm_per_ratio: float = absf(speed) / stats.wheel_radius * 60.0 / TAU * box.final_drive
	_since_throttle = 0.0 if pedal > 0.1 else _since_throttle + delta
	_shift_timer = maxf(0.0, _shift_timer - delta)

	if gear > 0 and _shift_timer == 0.0:
		var now: float = rpm_per_ratio * ratios[gear - 1]
		var up: float = lerpf(box.upshift_rpm[0], box.upshift_rpm[1], pedal)
		var down: float = lerpf(box.downshift_rpm[0], box.downshift_rpm[1], pedal)
		# Wait a moment after lifting off, so a short lift does not upshift.
		var may_upshift := pedal > 0.1 or _since_throttle > 1.2
		if gear < ratios.size() and now > up and may_upshift:
			gear += 1
			_shift_timer = box.shift_time
		elif gear > 1 and now < down and rpm_per_ratio * ratios[gear - 2] < up * 0.9:
			gear -= 1
			_shift_timer = box.shift_time

	var ratio: float = box.reverse if gear == REVERSE else ratios[gear - 1]
	var wheel_rpm := rpm_per_ratio * ratio
	# Torque converter: at low speed the engine turns faster than the gearbox.
	var stall := lerpf(engine.idle_rpm, box.launch_rpm, pedal)
	var target := maxf(wheel_rpm, stall)
	var multiplier := 1.0
	if gear == 1 or gear == REVERSE:
		multiplier = lerpf(box.launch_multiplier, 1.0, clampf(wheel_rpm / box.launch_rpm, 0.0, 1.0))
	rpm = lerpf(rpm, target, 1.0 - exp(-delta * 14.0))

	var gearing: float = ratio * box.final_drive / stats.wheel_radius
	var force: float = _torque_at(target) * pedal * multiplier * gearing * box.efficiency
	if _shift_timer > 0.0:
		force *= 0.25
	var direction := -1.0 if gear == REVERSE else 1.0
	if gear == REVERSE and speed < -9.0:
		force = 0.0
	# Engine braking fades out near idle.
	var drag_share := (1.0 - pedal) * clampf((wheel_rpm - engine.idle_rpm) / 1000.0, 0.0, 1.5)
	force -= engine.braking_torque_nm * drag_share * gearing
	return force * direction


func _torque_at(at_rpm: float) -> float:
	for k in range(1, _torque_rpm.size()):
		if at_rpm <= _torque_rpm[k]:
			var t := inverse_lerp(_torque_rpm[k - 1], _torque_rpm[k], at_rpm)
			return lerpf(_torque_nm[k - 1], _torque_nm[k], maxf(t, 0.0))
	return 0.0


## Full key press asks for as much steering as the tyres can use at this speed.
func _update_steering(speed: float, delta: float) -> void:
	var s: Dictionary = stats.steering
	var v := absf(speed)
	var fast := clampf(v / 36.0, 0.0, 1.0)
	var time: float = lerpf(s.time_to_full_low_speed, s.time_to_full_high_speed, fast)
	if input_steer == 0.0 or signf(input_steer) != signf(_steer):
		time = s.time_to_centre
	_steer = move_toward(_steer, input_steer, delta / time)

	var lateral: float = lerpf(s.lateral_g_low_speed, s.lateral_g_high_speed, fast) * 9.81
	var turn := atan(stats.wheelbase * lateral / maxf(v * v, 1.0))
	# Extra angle for front tyre slip and the car's natural understeer.
	var slip := deg_to_rad(stats.tyres.peak_slip_front_deg) * 0.24 * fast * minf(1.0, 36.0 / maxf(v, 1.0))
	var limit := minf(deg_to_rad(s.max_angle_deg), turn + slip)
	# Gentle around the centre, so short taps make small corrections.
	var shaped := lerpf(_steer, _steer * absf(_steer), 0.4)
	steer_angle = shaped * limit


func _update_suspension(delta: float) -> void:
	var space := get_world_3d().direct_space_state
	var up := global_basis.y
	var bump: float = stats.suspension.bump_travel
	var radius: float = stats.wheel_radius
	for w in _wheels:
		var top := global_transform * (w.mount + Vector3.UP * 0.4)
		var reach := 0.4 + radius + w.droop
		var query := PhysicsRayQueryParameters3D.create(top, top - up * reach, 1, [get_rid()])
		var hit := space.intersect_ray(query)
		var before := w.compression
		w.grounded = not hit.is_empty() and hit.normal.dot(up) > 0.3
		if not w.grounded:
			w.compression = maxf(0.0, w.compression - delta * 2.0)
			w.load = 0.0
			continue
		w.contact = hit.position
		w.normal = hit.normal
		w.compression = clampf(reach - top.distance_to(hit.position), 0.0, w.droop + bump + 0.1)
		var rate := clampf((w.compression - before) / delta, -3.0, 3.0)
		w.load = w.spring * w.compression + w.damper * rate
		var over := w.compression - w.droop - bump
		if over > 0.0:
			w.load += w.spring * 8.0 * over
	for w in _wheels:
		if w.grounded:
			w.load = maxf(0.0, w.load + w.anti_roll * (w.compression - w.other.compression))
			apply_force(w.normal * w.load, w.contact - global_position)


func _apply_tyre(w: Wheel, drive: float, brake: float, parked: bool, delta: float) -> void:
	if w.load <= 0.0:
		w.anchored = false
		return
	var tyres: Dictionary = stats.tyres
	var arm := w.contact - global_position
	var com := global_basis * center_of_mass
	var velocity := linear_velocity + angular_velocity.cross(arm - com)
	velocity -= w.normal * velocity.dot(w.normal)
	var heading := -global_basis.z.rotated(global_basis.y, -steer_angle if w.front else 0.0)
	heading = (heading - w.normal * heading.dot(w.normal)).normalized()
	var side := heading.cross(w.normal)
	var v_long := velocity.dot(heading)
	var v_side := velocity.dot(side)

	var overload := w.load / w.static_load - 1.0
	var grip: float = tyres.grip * clampf(1.0 - tyres.load_sensitivity * overload, 0.6, 1.15) * w.load
	var share := w.static_load / 9.81
	# Raise the point where grip acts, for less body roll and no tipping.
	var point := arm + global_basis.y * 0.04

	if parked:
		if not w.anchored:
			w.anchored = true
			w.anchor = w.contact
		var stiffness := share * 160.0
		var hold := (w.anchor - w.contact) * stiffness - velocity * share * 18.0
		hold -= w.normal * hold.dot(w.normal)
		apply_force(hold.limit_length(grip), point)
		return
	w.anchored = false

	# No force may do more than bring the wheel to rest within a few steps.
	var stop_limit := share / delta * 0.35

	var slip := atan2(v_side, absf(v_long) + 0.5)
	const SHAPE := 1.35
	var lateral := -sin(SHAPE * atan(tan(PI / (2.0 * SHAPE)) * slip / w.peak_slip)) * grip
	lateral = clampf(lateral, -absf(v_side) * stop_limit, absf(v_side) * stop_limit)

	var bias: float = stats.brakes.front_bias
	var braking_force := brake * (bias if w.front else 1.0 - bias) * 0.5
	var handbraked := not w.front and input_handbrake > 0.05
	if handbraked:
		braking_force = maxf(braking_force, input_handbrake * grip * 0.75)
		lateral *= 0.55
	var driven := drive * 0.5 if w.driven else 0.0
	# Traction control and ABS stop just short of the limit.
	driven = clampf(driven, -grip * 0.92, grip * 0.92)
	braking_force = minf(braking_force, grip * 0.96)
	var longitudinal := driven - clampf(v_long * stop_limit, -braking_force, braking_force)

	var force := heading * longitudinal + side * lateral
	apply_force(force.limit_length(grip), point)


func _apply_air_and_rolling(_delta: float) -> void:
	var v := linear_velocity
	var speed := v.length()
	if speed < 0.01:
		return
	var drag: float = 0.5 * 1.18 * stats.drag_area * speed
	var grounded := 0
	for w in _wheels:
		grounded += int(w.grounded)
	var rolling: float = stats.rolling_resistance * _mass * 9.81 * grounded / 4.0
	apply_central_force(-v * (drag + rolling / maxf(speed, 1.0)))


## Mild stability control: nudges the yaw rate toward what the steering asks for.
func _apply_stability(speed: float) -> void:
	if absf(speed) < 4.0 or input_handbrake > 0.05 or not (_wheels[0].grounded and _wheels[3].grounded):
		return
	var characteristic := 24.0
	var wanted: float = -speed * tan(steer_angle) / stats.wheelbase / (1.0 + pow(speed / characteristic, 2))
	var grip_limit: float = stats.tyres.grip * 9.81 / absf(speed)
	wanted = clampf(wanted, -grip_limit, grip_limit)
	var up := global_basis.y
	var error := wanted - angular_velocity.dot(up)
	var fade := clampf((absf(speed) - 4.0) / 8.0, 0.0, 1.0)
	apply_torque(up * error * inertia.y * stats.assists.stability * fade)


func _update_visuals(speed: float, pedals: Vector2, delta: float) -> void:
	for w in _wheels:
		var locked := not w.front and input_handbrake > 0.05
		if not locked:
			w.spin = wrapf(w.spin - speed / float(stats.wheel_radius) * delta, -PI, PI)
		var turn := Basis(Vector3.UP, -steer_angle if w.front else 0.0)
		w.node.transform = Transform3D(turn * Basis(Vector3.RIGHT, w.spin),
				w.mount + Vector3.UP * (w.compression - w.droop))
	braking = pedals.y > 0.03
	if _model and _model.has_method("set_lights"):
		_model.set_lights(braking, gear == REVERSE)


func _add_axle(front: bool) -> void:
	var s: Dictionary = stats.suspension
	var axle_share: float = stats.front_weight if front else 1.0 - stats.front_weight
	var corner := _mass * axle_share * 0.5
	var omega: float = TAU * (s.frequency_front_hz if front else s.frequency_rear_hz)
	var pair: Array[Wheel] = []
	for x_sign: float in [-1.0, 1.0]:
		var w := Wheel.new()
		var track: float = stats.track_front if front else stats.track_rear
		w.mount = Vector3(x_sign * track / 2.0, stats.wheel_radius, stats.wheelbase * (-0.5 if front else 0.5))
		w.front = front
		w.driven = stats.driven_axle == "all" or stats.driven_axle == ("front" if front else "rear")
		w.spring = corner * omega * omega
		w.damper = 2.0 * s.damping_ratio * corner * omega
		w.droop = 9.81 / (omega * omega)
		w.compression = w.droop
		w.anti_roll = s.anti_roll_front if front else s.anti_roll_rear
		w.static_load = corner * 9.81
		w.peak_slip = deg_to_rad(stats.tyres.peak_slip_front_deg if front else stats.tyres.peak_slip_rear_deg)
		w.node = Node3D.new()
		w.node.name = ("Front" if front else "Rear") + ("Left" if x_sign < 0 else "Right")
		add_child(w.node)
		w.node.position = w.mount
		if _model and _model.has_method("make_wheel"):
			w.node.add_child(_model.make_wheel(stats.wheel_radius, stats.tyre_width, x_sign))
		pair.append(w)
		_wheels.append(w)
	pair[0].other = pair[1]
	pair[1].other = pair[0]


func _add_collision() -> void:
	var l: float = stats.length
	var w: float = stats.width
	var h: float = stats.height
	# [size, centre]: lower body, then cabin.
	for part in [[Vector3(w, h * 0.42, l), Vector3(0, h * 0.40, 0)],
			[Vector3(w * 0.72, h * 0.38, l * 0.42), Vector3(0, h * 0.80, l * 0.05)]]:
		var box := BoxShape3D.new()
		box.size = part[0]
		var shape := CollisionShape3D.new()
		shape.shape = box
		shape.position = part[1]
		add_child(shape)
