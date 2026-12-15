extends RefCounted

# Low four bits are top edges in Terrain.CARDINAL order. High four bits
# are upright corners between edge i and i+1. All distances are tile units.
const SIDE := [Vector3.BACK, Vector3.RIGHT, Vector3.FORWARD, Vector3.LEFT]
const LIP := .022
const NOSE := .014
const MIN_PIXELS := .55
var meshes := {}
var enabled := true
var eye := Vector3.ZERO
var focal := 0.0
var ortho := false
var active := {}
var last := Vector3.INF
var last_zoom := -1.0


static func corners(exposed: int) -> int:
	return (exposed & ((exposed >> 1) | (exposed << 3))) << 4


# Clip a convex brush with a single mitre plane. Keep clockwise polygons
# and make a closed cap, even where three bevels meet at one corner.
static func trim(faces: Array, normal: Vector3, limit: float) -> Array:
	var clipped := []
	var cap: Array[Vector3] = []
	for polygon in faces:
		var ring: Array[Vector3] = []
		var a: Vector3 = polygon.back()
		var da := a.dot(normal) - limit
		for b: Vector3 in polygon:
			var db := b.dot(normal) - limit
			if da * db < 0.0 and minf(absf(da), absf(db)) > .000001:
				var cross_point := a.lerp(b, da / (da - db))
				ring.append(cross_point)
				cap.append(cross_point)
			if db <= .000001:
				ring.append(b)
				if absf(db) <= .000001:
					cap.append(b)
			a = b
			da = db
		if ring.size() >= 3:
			clipped.append(ring)
	var points: Array[Vector3] = []
	var center := Vector3.ZERO
	for p in cap:
		if points.any(func(q: Vector3): return q.distance_squared_to(p) < 1e-11):
			continue
		points.append(p)
		center += p
	if points.size() >= 3:
		center /= points.size()
		var u := (points[0] - center).normalized()
		var v := u.cross(normal.normalized())
		points.sort_custom(func(a: Vector3, b: Vector3):
			return atan2((a-center).dot(v), (a-center).dot(u)) < atan2((b-center).dot(v), (b-center).dot(u)))
		clipped.append(points)
	return clipped


static func solid(half: Vector3, mask: int, radius: float) -> Array:
	var bottom: Array[Vector3] = []
	var top: Array[Vector3] = []
	for i in 4:
		var point: Vector3 = (SIDE[i] + SIDE[(i+1)%4]) * half
		bottom.append(point - Vector3.UP * half.y)
		top.append(point + Vector3.UP * half.y)
	var faces := [bottom]
	for i in 4:
		var j := (i+1)%4
		faces.append([bottom[j], bottom[i], top[i], top[j]])
	top.reverse()
	faces.append(top)
	for i in 4:
		if mask & (1 << i):
			var plane: Vector3 = SIDE[i] + Vector3.UP
			faces = trim(faces, plane, plane.abs().dot(half) - radius)
		if mask & (16 << i):
			var plane: Vector3 = SIDE[i] + SIDE[(i+1)%4]
			faces = trim(faces, plane, plane.abs().dot(half) - radius)
	return faces


func mesh_for(key: String, mask: int, size: Vector3, library) -> Mesh:
	if not mask:
		return library.meshes[key]
	var variant := [key, mask, size]
	if meshes.has(variant):
		return meshes[variant]
	var source: Vector3 = library.sizes[key]
	var count := int(source.x) if key == "steps" else 1
	var half := size * .5 / Vector3(count, count, 1)
	var radius := minf(NOSE if key == "steps" else LIP, half[half.min_axis_index()] * .85)
	var scale := source / size
	var faces := solid(half, mask, radius)
	var builder := SurfaceTool.new()
	builder.begin(Mesh.PRIMITIVE_TRIANGLES)
	builder.set_custom_format(0, SurfaceTool.CUSTOM_RGBA_FLOAT)
	for i in count:
		var center := Vector3((count-1-2*i)*half.x, (2*i+1)*half.y, 0)
		for polygon in faces:
			for j in range(1, polygon.size() - 1):
				var a: Vector3 = polygon[0]
				var b: Vector3 = polygon[j]
				var c: Vector3 = polygon[j+1]
				var normal := (c-a).cross(b-a)
				if normal.length_squared() < 1e-16:
					continue
				builder.set_normal((normal / scale).normalized())
				for p: Vector3 in [a,b,c]:
					# Uncut corner for continuous subpixel collapse. Sharing its
					# world position keeps adjacent blocks and shadow passes in sync.
					var anchor := (center + p.sign()*half)*scale
					builder.set_custom(0, Color(anchor.x, anchor.y, anchor.z, radius))
					builder.set_uv(Vector2(-radius, (center.y+p.y)/size.y))
					builder.add_vertex((center+p)*scale)
	builder.index()
	var mesh := builder.commit()
	mesh.surface_set_material(0, library.shader)
	mesh.resource_name = "bevel_%s_%d" % [key, mask]
	meshes[variant] = mesh
	return mesh


# Keep the original MultiMesh for distance views. Only split batches into
# visible masks when at least one brush can cover a fraction of a pixel.
func register(base: MultiMeshInstance3D, key: String, variants: Dictionary, bounds: AABB, library) -> void:
	var holder := Node3D.new()
	base.add_sibling(holder)
	base.set_meta(&"edge_set",holder)
	var group := {"key":key, "parts":variants, "near":holder, "box":bounds, "library":weakref(library)}
	base.tree_entered.connect(func():
		active[base] = group
		select(base, group))
	base.tree_exiting.connect(func(): active.erase(base))
	if base.is_inside_tree():
		active[base] = group
		select(base,group)


func select(base: MultiMeshInstance3D, group: Dictionary) -> void:
	var box: AABB = group.box
	var distance := 1.0 if ortho else eye.distance_to(eye.clamp(box.position,box.end))
	var near := enabled and focal > 0.0 and focal * (NOSE if group.key == "steps" else LIP) > MIN_PIXELS * (distance if ortho else maxf(.001, distance-1.1))
	if near and not group.parts.is_empty():
		var detail: Node3D = group.near
		var library = group.library.get_ref()
		for variant in group.parts:
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = true
			mm.mesh = mesh_for(group.key, variant[0], variant[1], library)
			var data: PackedFloat32Array = group.parts[variant]
			mm.instance_count = data.size()/16
			mm.buffer = data
			var child := MultiMeshInstance3D.new()
			child.layers = base.layers
			child.cast_shadow = base.cast_shadow
			child.multimesh = mm
			detail.add_child(child)
		group.parts.clear()
	base.visible = not near
	group.near.visible = near


func update(camera: Camera3D, shader: ShaderMaterial) -> void:
	var viewport := camera.get_viewport()
	eye = camera.global_position
	var projection := camera.get_camera_projection()
	ortho = camera.projection == Camera3D.PROJECTION_ORTHOGONAL
	var height := viewport.get_texture().get_size().y
	if height <= 0.0 or DisplayServer.get_name() == "headless":
		height = viewport.get_visible_rect().size.y
	focal = absf(projection.y.y) * height * viewport.scaling_3d_scale * .5
	shader.set_shader_parameter("bevel_view", Vector4(eye.x,eye.y,eye.z,-focal if ortho else focal))
	var zoom := -focal if ortho else focal
	if eye.distance_squared_to(last) < 1.0 and is_equal_approx(last_zoom, zoom):
		return
	last = eye
	last_zoom = zoom
	for base in active:
		select(base, active[base])
