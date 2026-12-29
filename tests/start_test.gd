extends SceneTree
## Checks the map projection against known values and the car's position at the start of a trip.
## godot --headless --path . --script tests/start_test.gd

func _initialize() -> void:
	_run()


func _run() -> void:
	var projection := MapProjection.new(11.55640, 104.92820)
	# Expected values come from Projection in tools/build_roads.py.
	for c: Array in [[11.40, 104.70, Vector3(-24905.25, 0, 17290.89)], [10.6096, 103.5297, Vector3(-153050.51, 0, 104386.65)]]:
		var gap := projection.to_map(c[0], c[1]).distance_to(c[2])
		print("projection differs by %.3f m" % gap)
		if gap > 0.1:
			quit(1)
			return
	var main: Node3D = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await create_timer(2.0).timeout
	var here: Vector3 = main.world.to_map(main.car.global_position)
	var road: Dictionary = main.world.nearest_road(here)
	var on_road: bool = road.distance < road.half and absf(here.y) < 10.0
	print("on a road: %s, upright: %s, clock waiting: %s" % [
			on_road, main.car.global_basis.y.y > 0.99, not main.clock.running])
	quit(0 if on_road and not main.clock.running else 1)
