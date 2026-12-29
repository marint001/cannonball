extends SceneTree
## Saves screenshots of the generated world for checking by eye. Needs a window, not --headless.
## godot --path . --script tests/world_view.gd -- <output folder> x,z,height,size [x,z,height,size ...]
## size > 0: straight down, covering that many metres. size = 0: eye level, looking along the road.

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
	for k in range(1, args.size()):
		var v := args[k].split_floats(",")
		var at := Vector3(v[0], 0, v[1])
		var started := Time.get_ticks_msec()
		world.jump_to(at)
		print("shot %d: jump %d ms" % [k, Time.get_ticks_msec() - started])
		var road := world.nearest_road(at)
		if v[3] > 0.0:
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
		root.get_texture().get_image().save_png("%s/%d.png" % [args[0], k])
	quit()
