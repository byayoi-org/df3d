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
var across := Vector3.UP
var transverse := Vector3.BACK
var part_origin := Vector3.ZERO
var face_normal := Vector3.UP
var curved_uv := Vector2.INF
var shift := 0.0
var distant := false
var level := 0
var family := 0
var fitting := 0
var parts := PackedInt32Array()
var part_code := 0


func resolution(n: int, minimum := 5) -> int:
	return maxi(minimum,roundi(n*[1.65,1.,.82,.65,.5,.35,.24][level+1]))


func _init() -> void:
	# In Compatibility, MultiMesh modulates COLOR with instance data.
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.set_custom_format(0, SurfaceTool.CUSTOM_RGBA8_UNORM)


func draw(_kind: String) -> bool:
	return false


func finish(key: String, material: Material) -> ArrayMesh:
	var arrays := tool.commit_to_arrays()
	var mesh := ArrayMesh.new()
	var format := Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, format)
	mesh.surface_set_material(0, material)
	const Rays = preload("res://scripts/ray_scene.gd")
	Rays.retain(mesh,arrays,Rays.PAINTED if material is ShaderMaterial and material.shader==preload("res://shaders/building.gdshader") else 0)
	mesh.resource_name = key
	return mesh


# A local part key survives bevel removal, skipped fittings and changes
# in tessellation. No instance translation participates in the projection.
func surface(paint: Color, axis: Vector3, center := Vector3.ZERO) -> void:
	tool.set_custom(0, paint)
	part_origin = center
	grain = axis.normalized()
	across = grain.cross(Y if absf(grain.y) < .95 else X).normalized()
	transverse = grain.cross(across)
	var part_id := hash([center,grain,paint])
	part_code = part_id
	shift = (part_id & 65535)/65536.


func vertex(p: Vector3) -> void:
	var q := (p-part_origin)*.01
	var end_cut := absf(face_normal.dot(grain))>.85
	var along := across if end_cut else grain
	var crosswise := transverse if end_cut or absf(face_normal.dot(across))>.707 else across
	var uv := Vector2(q.dot(along),q.dot(crosswise))
	if curved_uv.is_finite():
		uv = curved_uv
		end_cut = false
	tool.set_uv(uv+Vector2(shift,shift*.73))
	tool.set_uv2(Vector2(float(end_cut),0.))
	tool.add_vertex(p * .01)
	parts.append(part_code)
	count += 1


func set_normal(direction: Vector3) -> void:
	face_normal = direction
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
	surface(paint, basis[size.max_axis_index()],p)
	var r := size * .5
	if level>=4 and size[size.max_axis_index()]<1.5*(level-2):
		return
	var stone := paint==SLATE
	edge = minf(minf(edge,.78 if stone else .28), r[r.min_axis_index()] * .52)
	if edge<.12*level or distant:
		edge = 0.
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


# Unwrap the side once around the axis. Reprojecting each face separately
# reverses the grain twice and changes its scale at every corner.
func mantle(lo: PackedVector3Array, hi: PackedVector3Array, radius: float, start: float, end: float) -> void:
	var n := lo.size()
	var step_uv := TAU*radius*.01/n
	for i in n:
		var j := (i+1)%n
		set_normal((lo[j]-lo[i]).cross(hi[i]-lo[i]).normalized())
		for k in [0,1,2,0,2,3]:
			tool.add_index(count+k)
		curved_uv = Vector2(start*.01,i*step_uv)
		vertex(lo[i])
		curved_uv.x = end*.01
		vertex(hi[i])
		curved_uv.y = (i+1)*step_uv
		vertex(hi[j])
		curved_uv.x = start*.01
		vertex(lo[j])
	curved_uv = Vector2.INF


func rod(a: Vector3, b: Vector3, r: float, paint: Color, n := 12, end_radius := -1.0) -> void:
	if level>=3 and r<.4*(level-1) and a.distance_to(b)<10.:
		return
	n = resolution(n)
	var basis := frame(a.direction_to(b))
	surface(paint, basis.z,(a+b)*.5)
	var lo := circle(a, basis, r, n)
	var top := r if end_radius < 0 else end_radius
	var hi := circle(b, basis, top, n)
	mantle(lo,hi,(r+top)*.5,0.,a.distance_to(b))
	cap(lo, -basis.z, false)
	cap(hi, basis.z, true)


func rim(p: Vector3, axis: Vector3, radius: float, width: float, depth: float, paint: Color, n := 24) -> void:
	if level>=3 and radius<float(level-2):
		return
	n = resolution(n,6)
	var basis := frame(axis)
	surface(paint, basis.x,p)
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
	if level>=3 and r[r.max_axis_index()]<level*.62:
		return
	n = resolution(n)
	surface(paint, basis.y,p)
	var rows := maxi(3, n >> 1)
	# Duplicate the seam so the longitudinal UV never wraps inside a
	# triangle. Latitude and longitude are independent of segment count.
	var circumference := TAU*(r.x+r.z)*.005
	for j in rows + 1:
		var lat := PI * (float(j) / rows - .5)
		for i in n+1:
			var a := TAU * i / n
			var dir := Vector3(cos(lat)*cos(a), sin(lat), -cos(lat)*sin(a))
			set_normal(basis * (dir / r).normalized())
			curved_uv = Vector2(lat*r.y*.01,float(i)/n*circumference)
			if j and i:
				var prev := count-1
				if j > 1:
					for k in [prev-n-1, prev, count-n-1]:
						tool.add_index(k)
				if j < rows:
					for k in [prev, count, count-n-1]:
						tool.add_index(k)
			vertex(p + basis * (dir * r))
	curved_uv = Vector2.INF


func stud(p: Vector3, r := 1.25, paint := BRASS) -> void:
	rod(p, p + Z * r * .75, r, paint, 8, r * .63)

# Closed lathed cross section. The two sides of the lip never share
# vertices or a projection cage.
func turned(profile: Array, paint: Color, facets := 24) -> void:
	var basis := frame(Y)
	var n := resolution(facets,7)
	var last := PackedVector3Array()
	for i in profile.size():
		var ring := circle(Y*profile[i].y,basis,profile[i].x,n)
		surface(paint,Y,Y*profile[i].y+X*(.01*i))
		if i:
			mantle(last,ring,(profile[i].x+profile[i-1].x)*.5,profile[i-1].y,profile[i].y)
		else:
			cap(ring,-Y,false)
		last = ring
	cap(last,Y,true)
