extends RefCounted

# Low four bits are top edges in Terrain.CARDINAL order. High four bits
# are upright corners between edge i and i+1. All distances are tile units.
const SIDE := [Vector3.BACK, Vector3.RIGHT, Vector3.FORWARD, Vector3.LEFT]
const LIP := .022
const NOSE := .014
const REFINE := 1.2
const MERGE := .7
var wanted := {}
var pending := {}
var direction := Vector3.FORWARD
var last_dir := Vector3.ZERO
var selected := Vector3.INF
var retiring := {}
var stamp := 0
var reclaim := true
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


func generate(key: String, mask: int, size: Vector3, source: Vector3) -> Dictionary:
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
				var axis := normal.abs().max_axis_index()
				for p: Vector3 in [a,b,c]:
					# Uncut corner for continuous subpixel collapse. Sharing its
					# world position keeps adjacent blocks and shadow passes in sync.
					var anchor := (center + p.sign()*half)*scale
					builder.set_custom(0, Color(anchor.x, anchor.y, anchor.z, radius))
					# U stays negative for the anchor. Its variation is zero
					# on a flat side and one across a full bevel.
					var inset := (half[axis]-absf(p[axis]))/radius
					builder.set_uv(Vector2(-1.-inset, (center.y+p.y)/size.y))
					builder.add_vertex((center+p)*scale)
	builder.index()
	var arrays := builder.commit_to_arrays()
	return {"streams":[arrays],"flags":0,"format":Mesh.ARRAY_CUSTOM_RGBA_FLOAT<<Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT,
		"bytes":arrays[Mesh.ARRAY_VERTEX].size()*48+arrays[Mesh.ARRAY_INDEX].size()*4}


func install(packet: Dictionary, variant: Array, shader: ShaderMaterial) -> void:
	var mesh: ArrayMesh = packet.meshes.front()
	mesh.surface_set_material(0,shader)
	mesh.resource_name = "bevel_%s_%d" % [variant[0],variant[1]]
	preload("res://scripts/ray_scene.gd").install_geometry(mesh,packet.geometry[0])
	meshes[variant] = mesh
	pending.erase(variant)


func register(base: MultiMeshInstance3D, key: String, variants: Dictionary, bounds: AABB, library) -> void:
	var holder := Node3D.new()
	holder.visible = false
	base.add_sibling(holder)
	base.set_meta(&"edge_set",holder)
	var group := {"key":key,"parts":variants,"near":holder,"box":bounds,"library":weakref(library),
		"loaded":false,"shown":false,"next":0,"ray":[]}
	base.tree_entered.connect(enter.bind(base,group))
	base.tree_exiting.connect(leave.bind(base))
	if base.is_inside_tree():
		enter(base,group)


func enter(base: MultiMeshInstance3D, group: Dictionary) -> void:
	active[base] = group
	select(base,group)


func leave(base: MultiMeshInstance3D) -> void:
	active.erase(base)
	wanted.erase(base)
	retiring.erase(base)


func swap_detail(base: MultiMeshInstance3D, group: Dictionary, high: bool) -> void:
	if group.shown==high:
		return
	group.shown = high
	base.visible = not high
	group.near.visible = high
	base.multimesh.set_meta(&"detail_batches",group.ray if high else [])
	var owner := base.get_parent()
	owner.set_meta(&"joint_revision",int(owner.get_meta(&"joint_revision",0))+1)
	stamp += 1


func select(base: MultiMeshInstance3D, group: Dictionary) -> void:
	var box: AABB = group.box
	var nearest := eye.distance_to(eye.clamp(box.position,box.end))
	var axial := (box.get_center()-eye).dot(direction)-.5*box.size.dot(direction.abs())
	var depth := 1. if ortho else maxf(.001,maxf(axial,nearest*.45))
	var projected: float = focal*(NOSE if group.key=="steps" else LIP)/depth if enabled else 0.
	var strict := selected.is_finite() and box.grow(.51).has_point(selected)
	if projected>(.75 if strict else REFINE):
		retiring.erase(base)
		if group.loaded:
			swap_detail(base,group,true)
		else:
			wanted[base] = nearest
	elif projected<(.45 if strict else MERGE):
		wanted.erase(base)
		if group.shown:
			retiring.get_or_add(base,Time.get_ticks_msec()+350)
	else:
		retiring.erase(base)


func publish(budget, deadline: int) -> void:
	var now := Time.get_ticks_msec()
	for base in retiring.keys():
		if now>=retiring[base]:
			swap_detail(base,active[base],false)
			reclaim = true
			retiring.erase(base)
	if budget.pressure:
		if not reclaim and meshes.is_empty():
			return
		reclaim = false
		for base in active:
			var group: Dictionary = active[base]
			if group.shown or not group.next:
				continue
			for node in group.near.get_children():
				node.queue_free()
			group.ray = []
			group.next = 0
			group.loaded = false
		meshes.clear()
		return
	reclaim = true
	if wanted.is_empty() or Time.get_ticks_usec()>=deadline:
		return
	var order := wanted.keys()
	order.sort_custom(func(a,b):return wanted[a]<wanted[b])
	for base: MultiMeshInstance3D in order:
		var group: Dictionary = active[base]
		var library = group.library.get_ref()
		var variants: Array = group.parts.keys()
		while group.next<variants.size():
			if Time.get_ticks_usec()>=deadline:
				return
			var variant: Array = variants[group.next]
			var key: String = group.key
			var spec := [key,variant[0],variant[1]]
			if variant[0] and not meshes.has(spec):
				if not pending.has(spec):
					pending[spec] = true
					library.resident.jobs.enqueue("bevel/"+str(spec),generate.bind(key,variant[0],variant[1],library.sizes[key]),install.bind(spec,library.shader))
				break
			var data: PackedFloat32Array = group.parts[variant]
			if not budget.reserve(data.size()*4,data.size()*4,2):
				return
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = true
			mm.mesh = meshes[spec] if variant[0] else library.meshes[key]
			mm.instance_count = data.size()>>4
			mm.buffer = data
			var child := MultiMeshInstance3D.new()
			child.layers = base.layers
			child.cast_shadow = base.cast_shadow
			child.multimesh = mm
			group.near.add_child(child)
			preload("res://scripts/ray_scene.gd").batch(mm,key,data)
			group.ray.append(mm)
			group.next += 1
		if group.next==variants.size():
			group.loaded = true
			wanted.erase(base)
			swap_detail(base,group,true)


func update(camera: Camera3D, shader: ShaderMaterial, height: float, selection: Variant) -> void:
	eye = camera.global_position
	direction = -camera.global_basis.z
	var next := Vector3.INF if selection==null else Vector3(selection.x+.5,selection.z+.5,selection.y+.5)
	var projection := camera.get_camera_projection()
	ortho = camera.projection==Camera3D.PROJECTION_ORTHOGONAL
	focal = absf(projection.y.y)*height*.5
	shader.set_shader_parameter("bevel_view",Vector4(eye.x,eye.y,eye.z,-focal if ortho else focal))
	shader.set_shader_parameter("bevel_axis",direction)
	var zoom := -focal if ortho else focal
	if next==selected and eye.distance_squared_to(last)<.0625 and last_dir.dot(direction)>.997 and is_equal_approx(last_zoom,zoom):
		return
	last = eye
	last_dir = direction
	last_zoom = zoom
	selected = next
	for base in active:
		select(base,active[base])
