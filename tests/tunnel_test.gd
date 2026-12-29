extends SceneTree
## Drives the car down through every underpass and up the other side, with traffic roads passing overhead.
## godot --headless --fixed-fps 120 --path . --script tests/tunnel_test.gd
## In a window, with "-- folder", it also saves a picture in front of and inside each tunnel.

const TUNNELS := {  # OSM way ids in driving order
	"Chaom Chau": [826418671, 826423801, 603923677],
	"Russian Boulevard": [375504250, 280624760, 309553816],
	"Steung Meanchey": [619003496, 619003495, 297817878],
}

func _initialize() -> void:
	_run()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var main: Node3D = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	paused = false
	var world: WorldStreamer = main.world
	var car: Vehicle = main.car
	car.auto_input = false
	var index: Array = JSON.parse_string(FileAccess.get_file_as_string("res://data/world/index.json")).roads
	var lines: Array = JSON.parse_string(FileAccess.get_file_as_string("res://data/world/map.json")).main
	var failed := false
	for title: String in TUNNELS:
		var path := PackedVector3Array()
		for id: int in TUNNELS[title]:
			var at := index.find_custom(func(r: Dictionary) -> bool: return int(r.id) == id)
			var flat: Array = lines[at]
			var p := Vector3.ZERO
			for k in range(0, flat.size(), 2):
				p += Vector3(flat[k], 0, flat[k + 1]) / 10.0
				if path.is_empty() or path[-1].distance_to(p) > 0.5:
					path.append(p)
		var curve := Curve3D.new()
		curve.bake_interval = 1.0
		for p in path:
			curve.add_point(p)
		var length := curve.get_baked_length()
		world.jump_to(path[0])
		main._put_on_road(curve.sample_baked(4.0), path[0].direction_to(path[1]))
		var along := 0.0
		var lowest := 0.0
		var ticks := 0
		var wide := 0.0
		var bump := 0.0
		var rise := 0.0
		var before := world.to_map(car.global_position)
		var shots := 0
		while along < length - 15.0 and ticks < 120 * 60:
			await physics_frame
			ticks += 1
			var here := world.to_map(car.global_position)
			var flat_here := Vector3(here.x, 0, here.z)
			along = curve.get_closest_offset(flat_here)
			if ticks > 240:
				wide = maxf(wide, curve.sample_baked(along).distance_to(flat_here))
			lowest = minf(lowest, here.y)
			var now := (here.y - before.y) * 120.0
			if ticks > 240:
				bump = maxf(bump, absf(now - rise))
			rise = now
			before = here
			var speed := absf(car.speed_kmh) / 3.6
			var to_aim := curve.sample_baked(minf(along + 7.0 + speed * 0.5, length)) - flat_here
			var ahead := -car.global_basis.z
			var angle := Vector2(ahead.x, ahead.z).angle_to(Vector2(to_aim.x, to_aim.z))
			car.input_steer = clampf(angle * 2.5, -1.0, 1.0)
			car.input_throttle = clampf((12.0 - speed) * 0.5, 0.0, 1.0)
			car.input_brake = clampf((speed - 12.5) * 0.35, 0.0, 1.0)
			if args and ((shots == 0 and here.y < -1.5) or (shots == 1 and here.y < -4.8)):
				shots += 1
				await process_frame
				await RenderingServer.frame_post_draw
				root.get_texture().get_image().save_png("%s/%s %d.png" % [args[0], title, shots])
		var end := world.to_map(car.global_position)
		var ok := along >= length - 15.0 and lowest < -4.0 and end.y > -1.0 and wide < 2.0 and bump < 0.6
		failed = failed or not ok
		print("%s %s: %.0f of %.0f m, lowest %.1f m, end %.1f m, %.1f m off the line, worst bump %.2f m/s" % [
				"ok    " if ok else "FAILED", title, along, length, lowest, end.y, wide, bump])
	quit(1 if failed else 0)
