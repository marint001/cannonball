class_name ChaseCamera
extends Camera3D
## Mouse-orbit chase camera. Swings back behind the car when the mouse rests.

@export var target: Node3D
@export var pivot_height := 1.25
@export var distance := 6.2
@export var min_distance := 3.6
@export var max_distance := 14.0
@export var mouse_sensitivity := 0.0025
@export var recentre_delay := 2.0
## Seconds for most of a turn to be followed. Higher is lazier.
@export var follow_time := 0.28
@export var base_fov := 62.0
@export var fast_fov := 74.0

const REST_PITCH := 0.16

var _heading := 0.0 ## Smoothed heading of the car.
var _orbit := Vector2(0, REST_PITCH) ## Yaw offset from the heading, and pitch.
var _idle := 100.0
var _distance := 6.2
var _started := false


func _ready() -> void:
	# The camera moves every frame, using the car's interpolated position.
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	process_priority = 100
	near = 0.1
	_distance = distance
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_orbit.x = wrapf(_orbit.x - event.screen_relative.x * mouse_sensitivity, -PI, PI)
		_orbit.y = clampf(_orbit.y + event.screen_relative.y * mouse_sensitivity, -0.05, 1.35)
		_idle = 0.0
	elif event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			distance = maxf(min_distance, distance * 0.9)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			distance = minf(max_distance, distance * 1.1)


## Jump straight behind the target, e.g. after it has been teleported.
func snap() -> void:
	_started = false
	_orbit = Vector2(0, REST_PITCH)


## The camera is placed from the target each frame, so a shift of the world
## origin only has to be applied to the current position.
func shift_origin(offset: Vector3) -> void:
	global_position += offset


func _process(delta: float) -> void:
	if not is_instance_valid(target):
		return
	var car := target.get_global_transform_interpolated()
	var forward := -car.basis.z
	var car_heading := atan2(-forward.x, -forward.z)
	var speed := 0.0
	if target is RigidBody3D:
		speed = target.linear_velocity.length()
	if not _started:
		_started = true
		_heading = car_heading
		_distance = distance
	_heading = lerp_angle(_heading, car_heading, 1.0 - exp(-delta / follow_time))
	_idle += delta
	if _idle > recentre_delay:
		var ease_back := 1.0 - exp(-delta * 2.5)
		_orbit.x = lerp_angle(_orbit.x, 0.0, ease_back)
		_orbit.y = lerpf(_orbit.y, REST_PITCH, ease_back)
	_distance = lerpf(_distance, distance, 1.0 - exp(-delta * 8.0))

	var yaw := _heading + _orbit.x
	if Input.is_action_pressed("look_back"):
		yaw = car_heading + PI
	var pivot := car.origin + Vector3.UP * pivot_height
	var arm := Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, -_orbit.y) * Vector3.BACK
	var position_wanted := pivot + arm * _distance

	# Stay out of walls and above the road.
	var query := PhysicsRayQueryParameters3D.create(pivot, position_wanted + arm * 0.3, 1)
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit:
		position_wanted = pivot + arm * maxf(0.8, pivot.distance_to(hit.position) - 0.3)
	global_transform = Transform3D(Basis.looking_at(-arm), position_wanted)
	fov = lerpf(fov, lerpf(base_fov, fast_fov, clampf(speed / 50.0, 0.0, 1.0)), 1.0 - exp(-delta * 3.0))
