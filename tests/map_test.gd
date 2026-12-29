extends SceneTree
## Checks the full map, road marking and practice driving. Uses its own marks file.
## godot --headless --path . --script tests/map_test.gd

const FILE := "user://test_road_marks.json"

var _failed := 0


func _initialize() -> void:
	_run()


func _check(what: String, good: bool, detail := "") -> void:
	print("%s  %s%s" % ["ok   " if good else "WRONG", what, "  (%s)" % detail if detail else ""])
	if not good:
		_failed += 1


func _clean() -> void:
	for f in DirAccess.get_files_at("user://"):
		if f.begins_with("test_road_marks"):
			DirAccess.remove_absolute("user://" + f)


func _key(code: Key) -> void:
	for down: bool in [true, false]:
		var e := InputEventKey.new()
		e.physical_keycode = code
		e.keycode = code
		e.pressed = down
		Input.parse_input_event(e)
		await process_frame
		await physics_frame


func _run() -> void:
	_clean()
	var projection := MapProjection.new(11.55640, 104.92820)
	var worst := 0.0
	for c: Array in [[0, 0], [-26000, 17000], [14000, -15000], [-153050, 104386]]:
		var ll := projection.to_lat_lon(c[0], c[1])
		var back := projection._project(ll[0], ll[1])
		worst = maxf(worst, Vector2(back[0] - c[0], back[1] - c[1]).length())
	_check("position to latitude and back", worst < 0.1, "%.6f m" % worst)

	var main: Node3D = load("res://scenes/main.tscn").instantiate()
	var screen: MapScreen = main.get_node("MapScreen")
	screen.marks = RoadMarks.new(FILE)
	root.add_child(main)
	for i in 5:
		await process_frame
	paused = false
	var map := screen.wait_for_map()
	_check("map data loads", map != null and map.lines.size() > 10000, "%d roads" % map.lines.size())
	var view := screen.view

	await _key(KEY_M)
	_check("M opens the map and pauses", screen.visible and paused)
	var before: float = main.clock.elapsed
	for i in 10:
		await physics_frame
	_check("clock waits", main.clock.elapsed == before and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED)
	await _key(KEY_ESCAPE)
	_check("Esc closes the map and resumes", not screen.visible and not paused and not main.hud._menu.visible)
	await _key(KEY_ESCAPE)
	await _key(KEY_M)
	_check("M works from the pause menu", screen.visible and paused and not main.hud._menu.visible)

	# Every main road is found at its own middle, unless another lies on top of it.
	var right := 0
	var tried := 0
	for road in range(0, map.main_count, 7):
		var p := map.point_at(road, map.length_of(road) * 0.5)
		var hit := map.pick(p, 5.0)
		tried += 1
		if hit and map.closest(hit.road, p).distance < map.roads[hit.road].width * 0.5 + 0.1:
			right += 1
	_check("picking finds the road under the mouse", right == tried, "%d of %d" % [right, tried])

	# Click a long road, then stretch the section onto a road that joins it.
	var from := -1
	var to: Dictionary = {}
	for road in map.main_count:
		if map.length_of(road) > 300.0 and map.roads[road]["class"] == "primary":
			for join: Array in map._joins_of(road):
				if join[0] < map.main_count and map.length_of(join[0]) > 200.0 and absf(join[1]) < 0.1:
					from = road
					to = {"road": join[0], "along": map.length_of(join[0]) * 0.5}
		if from >= 0:
			break
	var place := {"road": from, "along": 100.0}
	view.section = RoadSection.around(map, place, 30.0, 30.0)
	view.section_changed.emit()
	_check("a click picks 60 m", absf(view.section.length - 60.0) < 0.2 and screen._details.visible)
	_check("the section follows joined roads", view.section.move_end(0, to) and view.section.uses().size() >= 2,
			"%d pieces, %.0f m" % [view.section.parts.size(), view.section.length])
	var gap := 0.0
	for k in view.section.points.size() - 1:
		gap = maxf(gap, view.section.points[k].distance_to(view.section.points[k + 1]))
	var total := 0.0
	for part in view.section.parts:
		total += absf(part.to - part.from)
	_check("its length adds up", absf(total - view.section.length) < 0.01)

	# Save, reload, change, damage.
	screen._buttons.narrow.button_pressed = true
	screen._note.text = "ផ្លូវតូចពេក"
	_check("save", screen.save())
	var again := RoadMarks.new(FILE)
	var mark: Dictionary = again.items[0]
	_check("reload keeps everything", again.items.size() == 1 and mark.kinds == ["narrow"] and mark.note == "ផ្លូវតូចពេក"
			and mark.roads.size() >= 2 and int(mark.roads[0].way) == map.roads[int(view.section.parts[0].road)].way)
	var rebuilt := RoadSection.from_mark(map, mark)
	_check("a saved mark opens as the same section", absf(rebuilt.length - view.section.length) < 0.2 and rebuilt.ends.size() == 2)
	again.set_status(mark.id, "fixed")
	var file := FileAccess.open(FILE, FileAccess.WRITE)
	file.store_string('{"marks": [{"id": "AB')
	file.close()
	again = RoadMarks.new(FILE)
	_check("a damaged file falls back to the copy", again.items.size() == 1)
	again.put(RoadSection.spot(Vector2(10, 20)), ["missing"], "")
	_check("and marks can be saved again", RoadMarks.new(FILE).items.size() == 2)
	screen.marks.reload()
	var text := screen.marks.as_text()
	_check("copied text holds the open marks", text.begins_with(RoadMarks.HEADER) and text.contains("\nDATA {"))

	# Changes are kept when the player just clicks elsewhere.
	screen.clear()
	view.section = RoadSection.around(map, place, 30.0, 30.0)
	view.section_changed.emit()
	screen._buttons.wide.button_pressed = true
	screen.clear()
	_check("clicking away keeps the mark", RoadMarks.new(FILE).items.size() == 3)
	view.section = RoadSection.around(map, place, 30.0, 30.0)
	view.section_changed.emit()
	screen.clear()
	_check("looking at a road does not make a mark", RoadMarks.new(FILE).items.size() == 3)

	# Drive here, onto a raised road as well.
	var bridge := -1
	for road in map.main_count:
		if map.roads[road].bridge and map.length_of(road) > 250.0 and map.roads[road]["class"] == "trunk":
			bridge = road
			break
	view.section = RoadSection.around(map, {"road": bridge, "along": map.length_of(bridge) * 0.5 + 40.0}, 0.1, 50.0)
	view.section_changed.emit()
	screen._drive()
	for i in 60:
		await physics_frame
	var here: Vector3 = main.world.to_map(main.car.global_position)
	var spot := map.closest(bridge, Vector2(here.x, here.z))
	_check("drive here", spot.distance < map.roads[bridge].width * 0.5 and here.y > 1.0 and not paused,
			"%.1f m from the centre line, %.1f m up" % [spot.distance, here.y])
	main.car.input_throttle = 1.0
	await physics_frame
	await physics_frame
	_check("practice is not timed", main.practice and not main.clock.running)

	var count := RoadMarks.new(FILE).items.size()
	await _key(KEY_F)
	for i in 3:
		await physics_frame
	var after := RoadMarks.new(FILE)
	_check("F marks the road under the car", after.items.size() == count + 1
			and int(after.items[-1].roads[0].way) == map.roads[bridge].way and after.items[-1].has("speed"))
	main._restart()
	_check("restart ends practice", not main.practice and not main.hud.practice)

	_clean()
	print("All map checks passed" if _failed == 0 else "%d map checks failed" % _failed)
	quit(1 if _failed else 0)
