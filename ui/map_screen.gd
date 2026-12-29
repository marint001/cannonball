class_name MapScreen
extends CanvasLayer
## Full-screen map (M). The game is paused while it is open. Road problems are marked here.

signal drive_requested(road: int, at: Vector2, facing: Vector2)
signal opened

const HINTS := {
	"none": "Click a road to pick it.   Right-click a spot where a road is missing.   Drag to move, wheel to zoom.",
	"road": "Drag the two orange handles to where the problem starts and ends, then press what is wrong.",
	"spot": "Say what is missing here in the note, then save.",
}
const SMALL_KINDS := ["build", "extra", "other"]

var map: RoadMap
var marks: RoadMarks

var _task := -1
var _loaded: RoadMap
var _editing := ""  ## Id of the saved mark shown in the panel.
var _dirty := false  ## The panel holds changes that are not saved.
var _shown: RoadSection  ## The section the panel describes.
var _buttons := {}

@onready var view: MapView = %View
@onready var _hint: Label = %Hint
@onready var _details: Control = %Details
@onready var _list_box: Control = %ListBox
@onready var _list: VBoxContainer = %List
@onready var _name: Label = %Name
@onready var _name_en: Label = %NameEn
@onready var _facts: Label = %Facts
@onready var _kinds: GridContainer = %Kinds
@onready var _note: TextEdit = %Note
@onready var _message: Label = %Message


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	hide()
	if marks == null:
		marks = RoadMarks.new()
	view.marks = marks
	for kind: String in RoadMarks.KINDS:
		var button := Button.new()
		button.text = RoadMarks.KINDS[kind]
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_NONE
		button.custom_minimum_size = Vector2(196, 46)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.toggled.connect(func(_on: bool) -> void: _dirty = true)
		_kinds.add_child(button)
		_buttons[kind] = button
	view.section_changed.connect(_on_section_changed)
	view.mark_clicked.connect(show_mark)
	view.emptied.connect(clear)
	_note.text_changed.connect(func() -> void: _dirty = true)
	%Save.pressed.connect(func() -> void:
			if save():
				clear())
	%Delete.pressed.connect(_delete)
	%Reopen.pressed.connect(_reopen)
	%Drive.pressed.connect(_drive)
	%Back.pressed.connect(clear)
	%Close.pressed.connect(close)
	%CopyAll.pressed.connect(func() -> void:
			DisplayServer.clipboard_set(marks.as_text())
			_say("Copied. Paste it into the chat."))
	%FindCar.pressed.connect(func() -> void: view.fly_to(Rect2(view.car, Vector2.ZERO).grow(300.0)))
	%WholeCity.pressed.connect(func() -> void: view.fly_to(view.map.bounds.grow(-6000.0)) if view.map else null)
	# Reading 32,000 roads takes about a second, so do it in the background.
	_task = WorkerThreadPool.add_task(func() -> void:
			var fresh := RoadMap.new()
			if fresh.load_files():
				_loaded = fresh)


func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)


func _process(_delta: float) -> void:
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		wait_for_map()


## The map data, waiting for it if it is still loading. Null if its files are missing.
func wait_for_map() -> RoadMap:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		map = _loaded
		if map:
			view.set_map(map)
	return map


func _unhandled_input(event: InputEvent) -> void:
	if event.is_echo():
		return
	if visible and (event.is_action_pressed("map") or event.is_action_pressed("pause")):
		close()
		get_viewport().set_input_as_handled()
	elif not visible and event.is_action_pressed("map"):
		open()
		get_viewport().set_input_as_handled()


func open() -> void:
	opened.emit()  # lets the game fill in where the car is
	get_tree().paused = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	marks.reload()
	wait_for_map()
	_hint.visible = true
	show()
	clear()
	view.look_at_point(view.car, 0.75)
	if map == null:
		_say("The map file is missing. Run tools/build_roads.py.")


func close() -> void:
	clear()
	hide()
	get_tree().paused = false
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


## Save what is in the panel, if anything was changed.
func save() -> bool:
	if view.section == null:
		return false
	var kinds := []
	for kind: String in _buttons:
		if _buttons[kind].button_pressed:
			kinds.append(kind)
	var id := marks.put(view.section, kinds, _note.text, _editing)
	if id == "":
		_say("Could not save the mark. Is the disk full?")
		return false
	_editing = id
	view.section_mark = id
	_dirty = false
	_say("Saved")
	return true


## Back to the list. Changes are saved, so nothing is lost by clicking elsewhere.
func clear() -> void:
	_keep_changes()
	view.section = null
	view.section_mark = ""
	_editing = ""
	_show_panel()


func show_mark(id: String) -> void:
	_keep_changes()
	var mark := marks.find(id)
	if mark.is_empty() or map == null:
		return
	view.section = RoadSection.from_mark(map, mark)
	view.section_mark = id
	_editing = id
	_show_panel()
	for kind: String in _buttons:
		_buttons[kind].set_pressed_no_signal(mark.kinds.has(kind))
	_note.text = mark.note
	_dirty = false


func _keep_changes() -> void:
	var filled: bool = _note.text.strip_edges() != "" or _buttons.values().any(
			func(b: Button) -> bool: return b.button_pressed)
	if _dirty and view.section and (_editing != "" or filled):
		save()
	_dirty = false


func _on_section_changed() -> void:
	var picked := view.section
	if picked == _shown:  # the same section with a handle moved
		_dirty = _dirty or _editing != ""
	else:
		view.section = _shown
		_keep_changes()
		view.section = picked
		view.section_mark = ""
		_editing = ""
		_note.text = ""
		for b: Button in _buttons.values():
			b.set_pressed_no_signal(false)
		_buttons.missing.set_pressed_no_signal(picked.is_spot())
		_dirty = false
	_show_panel()


func _show_panel() -> void:
	var s := view.section
	_shown = s
	_details.visible = s != null
	_list_box.visible = s == null
	view.refresh()
	if s == null:
		_hint.text = HINTS.none
		_fill_list()
		return
	_hint.text = HINTS.spot if s.is_spot() else HINTS.road
	var mark := marks.find(_editing)
	%Delete.visible = _editing != ""
	%Reopen.visible = not mark.is_empty() and mark.status == "fixed"
	%Drive.visible = s.map != null and s.has_main()
	if s.map == null:
		_name.text = "Spot on the map" if s.is_spot() else RoadMarks.title(mark)
		_name_en.text = ""
		_facts.text = "No road here yet" if s.is_spot() else "This road has changed since it was marked"
	else:
		var r: Dictionary = map.roads[s.main_road()]
		_name.text = RoadMarks.road_title(r)
		_name_en.text = r.name_en if r.name_en != _name.text else ""
		var facts := PackedStringArray()
		if r.small:
			facts.append("Small street, not built yet")
		else:
			facts.append("%d lane%s%s" % [r.lanes, "" if r.lanes == 1 else "s", ", one way" if r.oneway else ""])
			facts.append("%.1f m wide" % r.width)
			facts.append(r["class"].capitalize() + (" " + r.ref if r.ref else ""))
		var picked := "Picked: %d m" % s.length if s.length < 1000.0 else "Picked: %.1f km" % (s.length / 1000.0)
		var others := s.uses().size() - 1
		if others > 0:
			picked += " over %d pieces of road" % (others + 1)
		_facts.text = "  ·  ".join(facts) + "\n" + picked
	_name_en.visible = _name_en.text != ""
	var only_small := s.map != null and not s.has_main()
	for kind: String in _buttons:
		_buttons[kind].visible = ((kind in SMALL_KINDS) if only_small else kind != "build" or (s.map != null and s.has_small())) \
				or _buttons[kind].button_pressed


func _fill_list() -> void:
	for child in _list.get_children():
		child.queue_free()
	%ListTitle.text = "Marks: %d to fix" % marks.open_count()
	%NoMarks.visible = marks.items.is_empty()
	%CopyAll.disabled = marks.open_count() == 0
	var sorted := marks.items.duplicate()
	sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return a.status == "open" if a.status != b.status else str(a.get("created")) > str(b.get("created")))
	for m: Dictionary in sorted:
		var button := Button.new()
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.clip_text = true
		button.focus_mode = Control.FOCUS_NONE
		button.custom_minimum_size.y = 64
		button.text = "%s\n%s%s" % [RoadMarks.title(m), "Fixed: " if m.status == "fixed" else "", RoadMarks.kinds_text(m)]
		button.add_theme_font_size_override("font_size", 18)
		button.add_theme_color_override("font_color",
				MapView.FIXED_MARK if m.status == "fixed" else Color(1.0, 0.72, 0.70))
		var id: String = m.id
		button.pressed.connect(func() -> void:
				show_mark(id)
				if view.section:
					view.fly_to(view.section.box().grow(30.0)))
		_list.add_child(button)


func _delete() -> void:
	if marks.remove(_editing):
		_dirty = false
		clear()
		_say("Deleted")


func _reopen() -> void:
	if marks.set_status(_editing, "open"):
		_show_panel()


func _drive() -> void:
	var s := view.section
	_keep_changes()
	# Start a little before the section, on its first built road.
	for part in s.parts:
		if part.road >= map.main_count:
			continue
		var forward: bool = part.to >= part.from or map.roads[part.road].oneway
		var first: float = minf(part.from, part.to) if forward else maxf(part.from, part.to)
		var along := clampf(first - 40.0 if forward else first + 40.0, 0.0, map.length_of(part.road))
		var ahead := map.point_at(part.road, along + 3.0) - map.point_at(part.road, along - 3.0)
		close()
		drive_requested.emit(part.road, map.point_at(part.road, along), ahead if forward else -ahead)
		return


func _say(text: String) -> void:
	_message.text = text
	_message.modulate.a = 1.0
	var tween := create_tween()
	tween.tween_interval(2.0)
	tween.tween_property(_message, "modulate:a", 0.0, 0.6)
