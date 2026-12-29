extends SceneTree
## An autopilot drives part of the real route and reports problems.
## Fast check, no window:  godot --headless --fixed-fps 120 --path . --script tests/drive_test.gd -- from_km to_km
## Frame rate, in a window: godot --path . --script tests/drive_test.gd -- from_km to_km fps [seconds] [screenshot folder]

func _initialize() -> void:
	_run()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var from := float(args[0]) * 1000.0
	var to := float(args[1]) * 1000.0
	var timing := args.size() > 2 and args[2] == "fps"
	var seconds := float(args[3]) if args.size() > 3 else 40.0
	var main: Node3D = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	paused = false
	if timing:
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var world: WorldStreamer = main.world
	var car: Vehicle = main.car
	var route: TripRoute = main.route
	var start := route.position_at(from)
	world.jump_to(start)
	route.update(start)
	main._put_on_road(start, route.direction_at(from))
	car.auto_input = false

	var shifts := [0]
	world.origin_shifted.connect(func(_o: Vector3) -> void: shifts[0] += 1)
	var problems := []
	var last := world.to_map(car.global_position)
	var ticks := 0
	var off_road := 0
	var stuck := 0
	var top := 0.0
	var peak := 0.0
	var worst_bump := 0.0
	var last_rise := 0.0
	var bumps := []
	var frames := PackedFloat32Array()
	var clock_start := Time.get_ticks_usec()
	var frame_at := clock_start
	var shots := 0
	while route.progress < to and problems.size() < 12:
		if timing:
			await process_frame
			paused = false
			var now := Time.get_ticks_usec()
			frames.append((now - frame_at) / 1000.0)
			if now - frame_at > 25000:
				print("slow frame %.0f ms at %.1f s, km %.2f" % [frames[-1], (now - clock_start) / 1e6, route.progress / 1000.0])
			frame_at = now
			if args.size() > 4 and now - clock_start > (shots + 1) * seconds * 1e6 / 6.0:
				shots += 1
				root.get_texture().get_image().save_png("%s/drive%d.png" % [args[4], shots])
				frame_at = Time.get_ticks_usec()
			if now - clock_start > seconds * 1e6:
				break
		else:
			await physics_frame
		ticks += 1
		var here := world.to_map(car.global_position)
		route.update(here)
		var speed := absf(car.speed_kmh) / 3.6
		_steer(car, world, route, here, speed)
		top = maxf(top, car.speed_kmh)
		peak = maxf(peak, here.y)
		if not timing:
			var moved := here.distance_to(last)
			if moved > speed / 120.0 + 0.25:
				problems.append("jumped %.2f m at km %.2f" % [moved, route.progress / 1000.0])
			var rise := (here.y - last.y) * 120.0
			if ticks > 240 and absf(rise - last_rise) > 0.6:
				bumps.append("%.1f m/s at km %.3f" % [rise - last_rise, route.progress / 1000.0])
			worst_bump = maxf(worst_bump, absf(rise - last_rise) if ticks > 240 else 0.0)
			last_rise = rise
			if ticks % 12 == 0:
				var road := world.nearest_road(here, -car.global_basis.z)
				if road.is_empty() or road.distance > road.half + 0.5:
					off_road += 1
			if here.y < -7.0 or car.global_basis.y.y < 0.5:
				problems.append("fell or rolled at km %.2f" % (route.progress / 1000.0))
				main._put_on_road(here, route.direction_at(route.progress))
			stuck = stuck + 1 if speed < 0.5 and ticks > 600 else 0
			if stuck > 600:
				problems.append("stuck at km %.2f, %.0f m off route" % [route.progress / 1000.0, route.gap])
				break
		last = here
	print("km %.1f to %.1f: reached %.2f, top %.0f km/h, clock %s, %d origin shifts, highest point %.1f m" % [
			from / 1000.0, to / 1000.0, route.progress / 1000.0, top, main.clock.text(), shifts[0], peak])
	print("finish reached: %s" % main.finished)
	if timing:
		frames.sort()
		var mean := 0.0
		for f in frames:
			mean += f / frames.size()
		print("frames %d, average %.0f fps, 99%% under %.1f ms, slowest %.1f ms, static memory %.0f MB, video memory %.0f MB" % [
				frames.size(), 1000.0 / mean, frames[int(frames.size() * 0.99)], frames[-1],
				OS.get_static_memory_usage() / 1e6, Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1e6])
	else:
		print("off road %.1f s, worst bump %.2f m/s, bumps over 0.6 m/s: %s" % [off_road * 0.1, worst_bump, bumps.slice(0, 8)])
	for p: String in problems:
		print("PROBLEM: ", p)
	quit(1 if problems else 0)


func _steer(car: Vehicle, world: WorldStreamer, route: TripRoute, here: Vector3, speed: float) -> void:
	var reach := 7.0 + speed * 0.55
	var aim := route.position_at(route.progress + reach)
	var ahead := -car.global_basis.z
	var to_aim := aim - here
	var angle := Vector2(ahead.x, ahead.z).angle_to(Vector2(to_aim.x, to_aim.z))
	car.input_steer = clampf(angle * (2.2 + speed * 0.06), -1.0, 1.0)
	# Slow down for the sharpest turn within braking distance.
	var target := 100.0 / 3.6
	var facing := route.direction_at(route.progress + 2.0)
	var look := 10.0
	while look < 25.0 + speed * speed / 9.0:
		var bend := absf(facing.signed_angle_to(route.direction_at(route.progress + look), Vector3.UP))
		if bend > 0.12:
			var corner := clampf(4.6 / bend, 5.0, 28.0)
			target = minf(target, sqrt(corner * corner + 2.0 * 4.0 * maxf(look - 12.0, 0.0)))
		look += 6.0
	car.input_throttle = clampf((target - speed) * 0.5, 0.0, 1.0)
	car.input_brake = clampf((speed - target - 0.5) * 0.35, 0.0, 1.0)
