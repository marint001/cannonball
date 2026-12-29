class_name MeshKit
extends RefCounted
## Helpers for building smooth car parts in code.

## Builds a smooth sheet from surface(u, v) with u and v in 0..1.
## Faces point away from `inside`.
static func sheet(surface: Callable, columns: int, rows: int, inside: Vector3, material: Material) -> MeshInstance3D:
	var points := PackedVector3Array()
	for i in columns + 1:
		for j in rows + 1:
			points.append(surface.call(float(i) / columns, float(j) / rows))
	return grid(points, rows + 1, inside, material)


## Same, from ready-made points: columns of `stride` points each.
static func grid(points: PackedVector3Array, stride: int, inside: Vector3, material: Material) -> MeshInstance3D:
	var columns := points.size() / stride
	var normals := PackedVector3Array()
	normals.resize(points.size())
	var facing := 0.0
	for i in columns - 1:
		for j in stride - 1:
			var a := i * stride + j
			var b := a + stride
			for tri: Array in [[a, b, a + 1], [b, b + 1, a + 1]]:
				var n := (points[tri[1]] - points[tri[0]]).cross(points[tri[2]] - points[tri[0]])
				facing += n.dot(points[tri[0]] - inside)
				for k: int in tri:
					normals[k] += n
	var outward := signf(facing) if facing != 0.0 else 1.0
	for k in normals.size():
		normals[k] = (normals[k] * outward).normalized()
	var indices := PackedInt32Array()
	for i in columns - 1:
		for j in stride - 1:
			var a := i * stride + j
			var b := a + stride
			# Godot front faces are clockwise.
			if outward > 0.0:
				indices.append_array([a, a + 1, b, b, a + 1, b + 1])
			else:
				indices.append_array([a, b, a + 1, b, b + 1, a + 1])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = points
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, material)
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	return instance


## Spins a profile of (radius, x) points around the X axis.
static func lathe(profile: Array[Vector2], segments: int, inside: Vector3, material: Material) -> MeshInstance3D:
	var points := PackedVector3Array()
	for i in segments + 1:
		var angle := TAU * i / segments
		for p in profile:
			points.append(Vector3(p.y, cos(angle) * p.x, sin(angle) * p.x))
	return grid(points, profile.size(), inside, material)


static func box(size: Vector3, centre: Vector3, material: Material) -> MeshInstance3D:
	var mesh := BoxMesh.new()
	mesh.size = size
	mesh.material = material
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.position = centre
	return instance


static func paint(colour: Color, roughness := 0.5, metallic := 0.0) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = colour
	material.roughness = roughness
	material.metallic = metallic
	return material
