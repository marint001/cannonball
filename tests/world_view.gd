extends SceneTree
## Saves screenshots of the generated world for checking by eye. Needs a window, not --headless.
## godot --path . --script tests/world_view.gd -- <output folder> x,z,height,size [x,z,height,size ...]
## size > 0: straight down, covering that many metres. size = 0: eye level, looking along the road.
## r<km>: driver's view at that distance along the National Road 4 route.
## All views are also joined into sheet.png, three to a row.

func _initialize() -> void:
	_run()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var world := WorldStreamer.new()
	root.add_child(world)
	var env := WorldEnvironment.new()
	env.environment = load("res://scenes/environment.tres")
	root.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-52, 35, 0)
	sun.shadow_enabled = true
	root.add_child(sun)
	var camera := Camera3D.new()
	camera.far = 6000.0
	root.add_child(camera)
	camera.make_current()
	await process_frame
	var route := TripRoute.new("res://data/routes/nr4.json")
	var cell := Vector2i(640, 480)
	var sheet := Image.create(cell.x * mini(3, args.size() - 1), cell.y * ceili((args.size() - 1) / 3.0), false, Image.FORMAT_RGB8)
	for k in range(1, args.size()):
		var on_route := args[k].begins_with("r")
		var metres := float(args[k].substr(1)) * 1000.0
		var v := PackedFloat64Array([0, 0, 0, 0]) if on_route else args[k].split_floats(",")
		var at := route.position_at(metres) if on_route else Vector3(v[0], 0, v[1])
		var started := Time.get_ticks_msec()
		world.jump_to(at)
		if Time.get_ticks_msec() - started > 100:
			print("shot %d: jump took %d ms" % [k, Time.get_ticks_msec() - started])
		var road := world.nearest_road(at)
		if on_route:
			var ahead := route.direction_at(metres)
			camera.projection = Camera3D.PROJECTION_PERSPECTIVE
			road = world.nearest_road(at, ahead)
			camera.global_position = world.to_scene(road.point) + ahead.cross(Vector3.UP) * road.half * 0.4 + Vector3.UP * 2.6
			camera.look_at(camera.global_position + ahead * 30.0 + Vector3.DOWN * 2.0)
		elif v[3] > 0.0:
			camera.projection = Camera3D.PROJECTION_ORTHOGONAL
			camera.size = v[3]
			camera.global_position = world.to_scene(at) + Vector3.UP * 400.0
			camera.rotation_degrees = Vector3(-90, 0, 0)
		else:
			camera.projection = Camera3D.PROJECTION_PERSPECTIVE
			var foot := world.to_scene(road.point)
			camera.global_position = foot + Vector3.UP * v[2]
			camera.look_at(foot + road.direction * 40.0 + Vector3.UP * v[2] * 0.6)
		for i in 4:
			await process_frame
		var image := root.get_texture().get_image()
		image.save_png("%s/%d.png" % [args[0], k])
		image.convert(Image.FORMAT_RGB8)
		image.resize(cell.x, cell.y, Image.INTERPOLATE_LANCZOS)
		sheet.blit_rect(image, Rect2i(Vector2i.ZERO, cell), Vector2i((k - 1) % 3, (k - 1) / 3) * cell)
	sheet.save_png(args[0] + "/sheet.png")
	quit()
