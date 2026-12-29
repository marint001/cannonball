class_name Hud
extends CanvasLayer
## On-screen display and pause menu.

signal restart_requested
signal quit_requested

var car: Vehicle
var clock: TripClock

@onready var _clock: Label = %Clock
@onready var _distance: Label = %Distance
@onready var _speed: Label = %Speed
@onready var _gear: Label = %Gear
@onready var _road: Label = %Road
@onready var _road_ref: Label = %RoadRef
@onready var _road_box: Control = %RoadBox
@onready var _menu: Control = %PauseMenu


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_menu.hide()
	set_road("", "")
	%Resume.pressed.connect(set_paused.bind(false))
	%Restart.pressed.connect(func() -> void:
			set_paused(false)
			restart_requested.emit())
	%Quit.pressed.connect(func() -> void:
			quit_requested.emit()
			get_tree().quit())


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		set_paused(not get_tree().paused)
		get_viewport().set_input_as_handled()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT and is_node_ready() and not get_tree().paused:
		set_paused(true)


func set_paused(paused: bool) -> void:
	get_tree().paused = paused
	_menu.visible = paused
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if paused else Input.MOUSE_MODE_CAPTURED
	if paused:
		%Resume.grab_focus()


## Names may be in Khmer or Latin script. Pass empty strings off the road.
func set_road(name_km: String, ref: String) -> void:
	_road.text = name_km
	_road.visible = name_km != ""
	_road_ref.text = ref
	_road_ref.visible = ref != ""
	_road_box.visible = name_km != "" or ref != ""


func _process(_delta: float) -> void:
	if car:
		_speed.text = str(roundi(car.speed_kmh))
		_gear.text = "R" if car.gear < 0 else "D%d" % car.gear
	if clock:
		_clock.text = clock.text()
		_distance.text = "%.1f km" % (clock.distance / 1000.0)
