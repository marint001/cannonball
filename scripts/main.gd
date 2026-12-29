extends Node3D
## Test drive: Independence Monument to a finish line on National Road 4.

const ROUTE := "res://data/routes/nr4.json"
const FINISH_AT := 25000.0  ## Metres along the route.
## Private settings: in the project folder, or for the exe in %APPDATA%/Godot/app_userdata/Cambodia Cannonball.
const LOCAL_CONFIGS := ["res://config/local.cfg", "user://local.cfg"]

var route: TripRoute
var finished := false

var _finish_gate: Node3D
var _monument: Node3D
var _road_check := 0.0

@onready var world: WorldStreamer = $World
@onready var car: Vehicle = $Car
@onready var camera: ChaseCamera = $Camera
@onready var clock: TripClock = $Clock
@onready var hud: Hud = $Hud
@onready var panel: RoutePanel = $RoutePanel


func _ready() -> void:
	route = TripRoute.new(ROUTE)
	car.handles_reset = false
	clock.car = car
	hud.car = car
	hud.clock = clock
	hud.restart_requested.connect(_restart)
	world.origin_shifted.connect(_on_origin_shifted)
	_finish_gate = _make_gate()
	_monument = MeshInstance3D.new()
	_monument.mesh = PropMeshes.monument()
	add_child(_monument)
	panel.setup(world, route, car)
	_restart()


func _restart() -> void:
	var start := _start_position()
	world.jump_to(start)
	route.update(start)
	_put_on_road(start, route.direction_at(route.progress))
	world.target = car
	camera.target = car
	camera.snap()
	finished = false
	panel.show_message("")
	clock.stop()
	clock.elapsed = 0.0
	clock.distance = 0.0
	_place_landmarks()


func _physics_process(delta: float) -> void:
	if Input.is_action_just_pressed("reset_car"):
		_put_on_road(world.to_map(car.global_position), -car.global_basis.z)
	if not clock.running and not finished and (car.input_throttle > 0.0 or car.input_brake > 0.0):
		clock.start()  # the trip starts at the first press of a pedal
	_road_check -= delta
	if _road_check > 0.0:
		return
	_road_check = 0.2
	var here := world.to_map(car.global_position)
	var road := world.nearest_road(here, -car.global_basis.z)
	if road and road.distance < road.half + 15.0:
		var info: Dictionary = road.info
		hud.set_road(info.name if info.name else info.name_en, info.ref)
	else:
		hud.set_road("", "")
	route.update(here)
	panel.show_distance(maxf(FINISH_AT - route.progress, 0.0), route.gap > 40.0)
	if not finished and route.progress >= FINISH_AT and route.gap < 40.0:
		finished = true
		clock.stop()
		panel.show_message("Finish!  %s" % clock.text())


## The public landmark, unless a local config gives a private start. Never print this value.
func _start_position() -> Vector3:
	for path: String in LOCAL_CONFIGS:
		var config := ConfigFile.new()
		if config.load(path) == OK and config.has_section_key("start", "lat"):
			var projection := MapProjection.new(world.index.origin.lat, world.index.origin.lon)
			return projection.to_map(config.get_value("start", "lat"), config.get_value("start", "lon"))
	return route.position_at(0.0)


func _put_on_road(map_position: Vector3, facing: Vector3) -> void:
	var road := world.nearest_road(map_position, facing)
	var spot := map_position
	var ahead := facing
	if road:
		ahead = road.direction
		if not road.info.oneway and ahead.dot(facing) < 0.0:
			ahead = -ahead
		spot = road.point + ahead.cross(Vector3.UP).normalized() * road.half * 0.5
	ahead = Vector3(ahead.x, 0, ahead.z).normalized()
	car.place(Transform3D(Basis.looking_at(ahead), world.to_scene(spot) + Vector3.UP * 0.05))


func _on_origin_shifted(offset: Vector3) -> void:
	car.shift_origin(offset)
	camera.shift_origin(offset)
	_place_landmarks()


func _place_landmarks() -> void:
	_monument.position = world.to_scene(Vector3.ZERO)
	var ahead := route.direction_at(FINISH_AT)
	_finish_gate.transform = Transform3D(Basis.looking_at(ahead), world.to_scene(route.position_at(FINISH_AT)))


func _make_gate() -> Node3D:
	var gate := Node3D.new()
	var red := StandardMaterial3D.new()
	red.albedo_color = Color(0.75, 0.12, 0.10)
	for part: Array in [[Vector3(-14, 4, 0), Vector3(0.6, 8, 0.6)], [Vector3(14, 4, 0), Vector3(0.6, 8, 0.6)],
			[Vector3(0, 8, 0), Vector3(28.6, 2.2, 0.4)]]:
		var box := MeshInstance3D.new()
		box.mesh = BoxMesh.new()
		box.mesh.size = part[1]
		box.mesh.material = red
		box.position = part[0]
		gate.add_child(box)
	var sign_text := Label3D.new()
	sign_text.text = "FINISH"
	sign_text.font_size = 256
	sign_text.pixel_size = 0.008
	sign_text.position = Vector3(0, 8, 0.25)
	gate.add_child(sign_text)
	add_child(gate)
	return gate
