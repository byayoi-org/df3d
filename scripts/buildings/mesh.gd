extends RefCounted

# Model space is 100 units per tile, +Y up, +Z towards the front.
# All the fittings, trim and boards of a model share one indexed surface.
# Alpha selects the finish in building.gdshader. The first three paints
# follow the building's supplied material. Hardware stays metal.
const BODY := Color(.62, .385, .207, 0)
const DARK := Color(.395, .217, .115, 0)
const TRIM := Color(.775, .54, .29, 0)
const OAK := Color(.57, .32, .16, .2)
const STRAW := Color(.85, .65, .31, .2)
const SLATE := Color(.32, .34, .36, .4)
const IRON := Color(.29, .29, .30, .6)
const STEEL := Color(.53, .53, .51, .6)
const BRASS := Color(.89, .59, .23, .6)
const RED := Color(.59, .17, .11, .8)
const TEAL := Color(.10, .35, .37, .8)
const IVORY := Color(.87, .81, .65, .8)
const X := Vector3.RIGHT
const Y := Vector3.UP
const Z := Vector3.BACK
const BOTH := [-1, 1]

var tool := SurfaceTool.new()
var count := 0
var grain := Vector3.RIGHT
var across := Vector3(0, 1, .71)
var shift := 0.0
var distant := false


func _init() -> void:
	# In Compatibility, MultiMesh modulates COLOR with instance data.
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.set_custom_format(0, SurfaceTool.CUSTOM_RGBA8_UNORM)


func draw(_kind: String) -> bool:
	return false


func finish(key: String, material: Material) -> ArrayMesh:
	# Reuse the same design for both LODs. At distance omit the joinery
	# bevels and small fittings, and use fewer segments on curved parts.
	var arrays := tool.commit_to_arrays()
	var lods := {}
	if arrays[Mesh.ARRAY_INDEX].size() > 1800:
		var first := count
		distant = true
		draw(key.trim_prefix("building_"))
		var combined := tool.commit_to_arrays()
		var near: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		var far: PackedInt32Array = combined[Mesh.ARRAY_INDEX].slice(near.size())
		if count > first and far.size() < near.size():
			arrays = combined
			arrays[Mesh.ARRAY_INDEX] = near
			lods[.014] = far
	var mesh := ArrayMesh.new()
	var format := Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], lods, format)
	mesh.surface_set_material(0, material)
	const Rays = preload("res://scripts/ray_scene.gd")
	Rays.retain(mesh,arrays,Rays.PAINTED if material is ShaderMaterial and material.shader==preload("res://shaders/building.gdshader") else 0)
	mesh.resource_name = key
	return mesh


func surface(paint: Color, axis: Vector3) -> void:
	tool.set_custom(0, paint)
	grain = axis
	var side := axis.cross(Y if absf(axis.y) < .95 else X).normalized()
	across = side + axis.cross(side) * .71
	shift = fmod(count * .618034, 1.0)


func vertex(p: Vector3) -> void:
	tool.set_uv(Vector2(p.dot(grain), p.dot(across)) * .01 + Vector2(shift, shift))
	tool.add_vertex(p * .01)
	count += 1


func set_normal(direction: Vector3) -> void:
	tool.set_normal(direction)


func quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> void:
	set_normal((d - a).cross(b - a).normalized())
	for i in [0, 1, 2, 0, 2, 3]:
		tool.add_index(count + i)
	vertex(a)
	vertex(b)
	vertex(c)
	vertex(d)


func sides(lo: PackedVector3Array, hi: PackedVector3Array) -> void:
	for i in lo.size():
		quad(lo[i-1], hi[i-1], hi[i], lo[i])


func cap(points: PackedVector3Array, normal: Vector3, flip: bool) -> void:
	set_normal(normal)
	for i in range(2, points.size()):
		tool.add_index(count)
		tool.add_index(count + (i if flip else i - 1))
		tool.add_index(count + (i - 1 if flip else i))
	for p in points:
		vertex(p)


func corners(p: Vector3, r: Vector3, cut: float, basis: Basis) -> PackedVector3Array:
	var ring := PackedVector3Array()
	for corner: Vector2 in [Vector2(1, 1), Vector2(1, -1), Vector2(-1, -1), Vector2(-1, 1)]:
		var q := Vector3(corner.x * r.x, r.y, corner.y * r.z)
		var a := q - X * corner.x * cut
		var b := q - Z * corner.y * cut
		if cut == 0:
			ring.append(p + basis * q)
		elif corner.x == corner.y:
			ring.append(p + basis * a)
			ring.append(p + basis * b)
		else:
			ring.append(p + basis * b)
			ring.append(p + basis * a)
	return ring


func box(p: Vector3, size: Vector3, paint: Color, edge := .65, basis := Basis.IDENTITY) -> void:
	surface(paint, basis[size.max_axis_index()])
	var r := size * .5
	edge = 0.0 if distant else minf(edge, r[r.min_axis_index()] * .52)
	var h := r - Y * edge
	var lo := corners(p, Vector3(h.x, -h.y, h.z), edge, basis)
	var hi := corners(p, h, edge, basis)
	sides(lo, hi)
	if edge > 0:
		var top := Vector3(r.x - edge * .7, r.y, r.z - edge * .7)
		var bottom := Vector3(top.x, -top.y, top.z)
		var foot := corners(p, bottom, edge * .5, basis)
		var crown := corners(p, top, edge * .5, basis)
		sides(foot, lo)
		sides(hi, crown)
		lo = foot
		hi = crown
	cap(lo, -basis.y, false)
	cap(hi, basis.y, true)


func frame(axis: Vector3) -> Basis:
	var u := (Y if absf(axis.y) < .99 else -Z).cross(axis).normalized()
	return Basis(u, axis.cross(u), axis)


func beam(a: Vector3, b: Vector3, width: float, depth: float, paint: Color, edge := .5) -> void:
	box((a+b)*.5, Vector3(width, depth, a.distance_to(b)), paint, edge, frame(a.direction_to(b)))


func circle(p: Vector3, basis: Basis, r: float, n: int) -> PackedVector3Array:
	var ring := PackedVector3Array()
	for i in n:
		var t := TAU * i / n
		ring.append(p + (basis.x * cos(t) + basis.y * sin(t)) * r)
	return ring


func rod(a: Vector3, b: Vector3, r: float, paint: Color, n := 12, end_radius := -1.0) -> void:
	if distant:
		if r < 1.5:
			return
		n = mini(n, 7)
	var basis := frame(a.direction_to(b))
	surface(paint, basis.z)
	var lo := circle(a, basis, r, n)
	var hi := circle(b, basis, r if end_radius < 0 else end_radius, n)
	sides(lo, hi)
	cap(lo, -basis.z, false)
	cap(hi, basis.z, true)


func rim(p: Vector3, axis: Vector3, radius: float, width: float, depth: float, paint: Color, n := 24) -> void:
	if distant:
		n = mini(n, 12)
	var basis := frame(axis)
	surface(paint, basis.x)
	var d := axis * depth * .5
	var lo := circle(p-d, basis, radius, n)
	var hi := circle(p+d, basis, radius, n)
	var inner_lo := circle(p-d, basis, radius-width, n)
	var inner_hi := circle(p+d, basis, radius-width, n)
	sides(lo, hi)
	sides(hi, inner_hi)
	sides(inner_hi, inner_lo)
	sides(inner_lo, lo)


func oval(p: Vector3, r: Vector3, paint: Color, n := 12, basis := Basis.IDENTITY) -> void:
	if distant:
		n = mini(n, 8)
	surface(paint, basis.y)
	var rows := maxi(4, n / 2)
	for j in rows + 1:
		var lat := PI * (float(j) / rows - .5)
		for i in n:
			var a := TAU * i / n
			var dir := Vector3(cos(lat)*cos(a), sin(lat), -cos(lat)*sin(a))
			set_normal(basis * (dir / r).normalized())
			if j:
				var prev := count - i + (i+n-1) % n
				if j > 1:
					for k in [prev-n, prev, count-n]:
						tool.add_index(k)
				if j < rows:
					for k in [prev, count, count-n]:
						tool.add_index(k)
			vertex(p + basis * (dir * r))


func stud(p: Vector3, r := 1.25, paint := BRASS) -> void:
	rod(p, p + Z * r * .75, r, paint, 8, r * .63)
