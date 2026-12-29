class_name RoutePanel
extends CanvasLayer
## Small map, distance left and the finish message.

@onready var map: MiniMap = %Map
@onready var _left: Label = %Left
@onready var _message: Label = %Message


func setup(world: WorldStreamer, route: TripRoute, car: Node3D) -> void:
	map.world = world
	map.route = route
	map.car = car


func show_distance(metres: float, off_route: bool) -> void:
	_left.text = "Finish %.1f km%s" % [metres / 1000.0, "  ·  off route" if off_route else ""]


func show_message(text: String) -> void:
	_message.text = text
	_message.visible = text != ""
