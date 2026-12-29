class_name PropMeshes
## Simple original meshes for roadside props.


static func lamp() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var grey := Color(0.45, 0.47, 0.48)
	_box(st, Vector3(0, 4.2, 0), Vector3(0.14, 8.4, 0.14), grey)
	_box(st, Vector3(0, 8.3, 0.9), Vector3(0.09, 0.09, 1.9), grey)
	_box(st, Vector3(0, 8.27, 1.9), Vector3(0.26, 0.1, 0.6), Color(0.85, 0.85, 0.8))
	st.generate_normals()
	return st.commit()


## Sugar palm: tall bare trunk with a round crown of fan leaves.
static func palm() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var bark := Color(0.30, 0.25, 0.20)
	for k in 6:
		var a := TAU * k / 6.0
		var b := TAU * (k + 1) / 6.0
		var p := Vector3(cos(a), 0, sin(a))
		var q := Vector3(cos(b), 0, sin(b))
		var top := Vector3.UP * 11.0
		_tri(st, p * 0.28, p * 0.18 + top, q * 0.18 + top, bark)
		_tri(st, p * 0.28, q * 0.18 + top, q * 0.28, bark)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for k in 34:
		var y := 1.0 - 1.75 * (k + 0.5) / 34.0
		var angle := k * 2.399963
		var r := sqrt(1.0 - y * y)
		var out := Vector3(cos(angle) * r, y, sin(angle) * r)
		var side := out.cross(Vector3.UP).normalized().rotated(out, rng.randf_range(-0.7, 0.7))
		var hub := Vector3.UP * 11.2
		var tip := hub + out * rng.randf_range(2.0, 2.5)
		var mid := hub + out * 1.3
		var green := Color(0.17, 0.27, 0.10).lerp(Color(0.33, 0.38, 0.15), rng.randf())
		if y < -0.45:
			green = Color(0.42, 0.34, 0.18)
		for s: float in [-1.0, 1.0]:
			var wing := mid + side * s * 0.75
			_tri(st, hub, wing, tip, green)
			_tri(st, hub, tip, wing, green)
	st.generate_normals()
	return st.commit()


## A simple stand-in for Independence Monument: stacked tiers that narrow towards the top.
static func monument() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var stone := Color(0.52, 0.27, 0.20)
	_box(st, Vector3(0, 0.6, 0), Vector3(22, 1.2, 22), Color(0.72, 0.68, 0.62))
	var y := 1.2
	var width := 13.0
	for tier in 5:
		var height := 9.5 - tier * 1.2
		_box(st, Vector3(0, y + height * 0.5, 0), Vector3(width, height, width), stone)
		_box(st, Vector3(0, y + height, 0), Vector3(width + 1.6, 0.7, width + 1.6), stone.lightened(0.12))
		for corner: Vector2 in [Vector2(1, 1), Vector2(1, -1), Vector2(-1, 1), Vector2(-1, -1)]:
			var at := corner * (width * 0.5 + 0.3)
			_box(st, Vector3(at.x, y + height + 1.0, at.y), Vector3(0.6, 1.6, 0.6), stone.lightened(0.2))
		y += height
		width *= 0.74
	_box(st, Vector3(0, y + 1.5, 0), Vector3(1.0, 3.0, 1.0), stone.lightened(0.2))
	st.generate_normals()
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.roughness = 0.9
	st.set_material(material)
	return st.commit()


static func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, color: Color) -> void:
	for p: Vector3 in [a, b, c]:
		st.set_color(color.srgb_to_linear())
		st.add_vertex(p)


static func _box(st: SurfaceTool, centre: Vector3, size: Vector3, color: Color) -> void:
	for axis in 3:
		for s: float in [-1.0, 1.0]:
			var n := Vector3.ZERO
			n[axis] = s
			var u := Vector3.ZERO
			u[(axis + 1) % 3] = 1.0
			var v := n.cross(u)
			var c := centre + n * size * 0.5
			var du := u * size * 0.5
			var dv := v * size * 0.5
			_tri(st, c - du - dv, c - du + dv, c + du + dv, color)
			_tri(st, c - du - dv, c + du + dv, c + du - dv, color)
