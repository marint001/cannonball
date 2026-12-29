class_name RoadMarks
extends RefCounted
## Road problems marked by the player, kept in one file per computer.
##
## The file is outside the project, because marks may be close to someone's home. Never print marks.
## Every change starts from what is on disk, so tools/show_marks.py can edit the file while the game runs.

const FILE := "user://road_marks.json"
const HEADER := "Cannonball road marks"
const KINDS := {
	"build": "Build this street", "narrow": "Too narrow", "wide": "Too wide", "lanes": "Wrong lanes",
	"shape": "Wrong shape", "junction": "Junction is wrong", "missing": "Road is missing",
	"extra": "Should not exist", "height": "Bridge or height", "paint": "Markings or kerbs",
	"other": "Something else",
}

var path := FILE
var items: Array[Dictionary] = []

var _projection := MapProjection.new(11.55640, 104.92820)


func _init(file := FILE) -> void:
	path = file
	reload()


func reload() -> void:
	var found: Variant = _read(path)
	if found == null and FileAccess.file_exists(path):
		# Keep the damaged file for repair and go on from the last good copy.
		var spare := "%s.damaged-%d" % [path, int(Time.get_unix_time_from_system())]
		DirAccess.rename_absolute(path, spare)
	if found == null:
		found = _read(path + ".bak")
	items.clear()
	if found != null:
		items.assign(found)


func find(id: String) -> Dictionary:
	for m in items:
		if m.id == id:
			return m
	return {}


## Save a new mark, or new details of an existing one if `id` is given. Returns its id, or "" on failure.
func put(section: RoadSection, kinds: Array, note: String, id := "", extra := {}) -> String:
	reload()
	var mark := find(id)
	if mark.is_empty():
		mark = {"id": _new_id(), "created": Time.get_datetime_string_from_system(), "status": "open"}
		items.append(mark)
	mark.merge(_describe(section), true)
	mark.merge(extra, true)
	mark.kinds = kinds.duplicate()
	mark.note = note.strip_edges()
	mark.changed = Time.get_datetime_string_from_system()
	return mark.id if _write() else ""


func set_status(id: String, status: String) -> bool:
	reload()
	var mark := find(id)
	if mark.is_empty():
		return false
	mark.status = status
	mark.changed = Time.get_datetime_string_from_system()
	return _write()


func remove(id: String) -> bool:
	reload()
	items.assign(items.filter(func(m: Dictionary) -> bool: return m.id != id))
	return _write()


func open_count() -> int:
	return items.filter(func(m: Dictionary) -> bool: return m.status == "open").size()


## Open marks as text to paste into a chat. The last line is for tools/show_marks.py.
func as_text() -> String:
	var open := items.filter(func(m: Dictionary) -> bool: return m.status == "open")
	var out := PackedStringArray(["%s: %d open" % [HEADER, open.size()]])
	for m: Dictionary in open:
		var ways := PackedStringArray()
		for r: Dictionary in m.roads:
			ways.append(str(int(r.way)))
		out.append("%s | %s | %s | %d m | way %s | %.6f, %.6f%s" % [m.id, title(m), kinds_text(m), m.length,
				" ".join(ways) if ways else "none", m.lat, m.lon, " | " + m.note.replace("\n", " ") if m.note else ""])
	out.append("DATA " + JSON.stringify({"marks": open}))
	return "\n".join(out)


static func title(mark: Dictionary) -> String:
	if mark.roads.is_empty():
		return "Spot on the map"
	var longest: Dictionary = mark.roads[0]
	for r: Dictionary in mark.roads:
		if absf(r.to - r.from) > absf(longest.to - longest.from):
			longest = r
	return road_title(longest)


static func road_title(road: Dictionary) -> String:
	if road.name:
		return road.name
	if road.name_en:
		return road.name_en
	return "Road %s" % road.ref if road.ref else "Unnamed %s" % ("street" if road.small else "road")


static func kinds_text(mark: Dictionary) -> String:
	var out := PackedStringArray()
	for k: String in mark.kinds:
		out.append(KINDS.get(k, k))
	return ", ".join(out) if out else "No details yet"


func _describe(section: RoadSection) -> Dictionary:
	var used := []
	for part in section.parts:
		var r: Dictionary = section.map.roads[part.road]
		used.append({"way": r.way, "name": r.name, "name_en": r.name_en, "ref": r.ref, "class": r["class"],
				"small": r.small, "lanes": r.lanes, "width": r.width, "from": snappedf(part.from, 0.1),
				"to": snappedf(part.to, 0.1), "way_length": snappedf(section.map.length_of(part.road), 0.1)})
	var points := []
	for p in section.points:
		points.append([snappedf(p.x, 0.1), snappedf(p.y, 0.1)])
	var mid := section.middle()
	var place := _projection.to_lat_lon(mid.x, mid.y)
	return {"roads": used, "points": points, "length": snappedf(section.length, 0.1),
			"x": snappedf(mid.x, 0.1), "z": snappedf(mid.y, 0.1),
			"lat": snappedf(place[0], 0.0000001), "lon": snappedf(place[1], 0.0000001)}


## The marks in a file, or null if it is missing or damaged.
func _read(file: String) -> Variant:
	if not FileAccess.file_exists(file):
		return null
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(file)) != OK or not json.data is Dictionary:
		return null
	if not json.data.get("marks") is Array:
		return null
	for m: Variant in json.data.marks:
		if not m is Dictionary or not m.has_all(["id", "status", "kinds", "note", "roads", "points", "length", "lat", "lon"]):
			return null
		for r: Dictionary in m.roads:
			r.way = int(r.way)  # JSON turns every number into a float
	return json.data.marks


func _write() -> bool:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path).get_base_dir())
	var fresh := path + ".new"
	var file := FileAccess.open(fresh, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify({"version": 1, "marks": items}, "\t", false, true))
	file.close()
	if _read(fresh) == null:  # for example a full disk
		return false
	if _read(path) != null:
		DirAccess.copy_absolute(path, path + ".bak")
	return DirAccess.rename_absolute(fresh, path) == OK


func _new_id() -> String:
	const LETTERS := "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
	while true:
		var id := ""
		for i in 4:
			id += LETTERS[randi() % LETTERS.length()]
		if find(id).is_empty():
			return id
	return ""
