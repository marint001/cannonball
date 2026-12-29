class_name TripClock
extends Node
## Times a trip. The clock keeps counting while the car is stopped or parked.
## It stops only while the game is paused, or after the trip is saved and quit.

## Seconds since the trip started. Set it to resume a saved trip.
var elapsed := 0.0
## Metres driven.
var distance := 0.0
var running := false
## The car being timed.
var car: RigidBody3D


func _init() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE


func start(from_elapsed := 0.0, from_distance := 0.0) -> void:
	elapsed = from_elapsed
	distance = from_distance
	running = true


func stop() -> void:
	running = false


func _physics_process(delta: float) -> void:
	if not running:
		return
	elapsed += delta
	if car:
		# Speed is used, not position, so teleports and origin shifts do not count.
		var speed := car.linear_velocity.length()
		if speed > 0.2:
			distance += speed * delta


func text() -> String:
	return format(elapsed)


static func format(seconds: float) -> String:
	var s := int(seconds)
	return "%d:%02d:%02d" % [s / 3600, s / 60 % 60, s % 60]
