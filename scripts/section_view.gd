extends RefCounted

const Compiler = preload("res://scripts/scene_compiler.gd")
var leases := {}
var wanted := {}
var detail: Array[Vector3i] = []
var coverage: Array[Vector3i] = []
var revision := -1
var last_eye := Transform3D.IDENTITY
var last_lens := Projection()
var last_levels := Vector2i(-1,-1)
var layout := -1
var focus_anchor := Vector3.INF
var fine := {}
var nearby := {}
var preheat := {}
var portal_revision := -1
var next_update := 0


func pin(key: Vector3i) -> void:
	if not leases.has(key):
		next_update = 0
	leases[key] = Time.get_ticks_msec()+1500


func preload_route(start: Vector3, end: Vector3) -> void:
	var count := ceili(start.distance_to(end)/4.)
	for i in count:
		var point := start.lerp(end,float(i+1)/count)
		pin(Vector3i(floori(point.x/16.),floori(point.z/16.),floori(point.y)))


func enqueue(terrain, key: Vector3i) -> void:
	var missing: bool = not terrain.nodes.has(key) or terrain.dirty.has(key)
	if missing:
		coverage.append(key)
	if fine.has(key) and not terrain.pending.has(key) and (missing or terrain.detailed.get(key,-1)!=fine[key]):
		detail.append(key)


func refresh(terrain, camera: Camera3D, focus: Vector3, low: int, high: int) -> void:
	var eye := camera.get_camera_transform()
	var lens := camera.get_camera_projection()
	var now := Time.get_ticks_msec()
	var levels := Vector2i(low,high)
	var rooms = terrain.rooms
	if revision==terrain.revision and last_levels==levels and layout==terrain.layout and last_lens==lens and portal_revision==rooms.portals.revision:
		if now<next_update and last_eye.origin.distance_squared_to(eye.origin)<.16 and focus_anchor.distance_squared_to(focus)<.16 and last_eye.basis.z.dot(eye.basis.z)>.998:
			return
	next_update = now+350
	revision = terrain.revision
	layout = terrain.layout
	last_levels = levels
	last_eye = eye
	last_lens = lens
	focus_anchor = focus
	if portal_revision!=rooms.portals.revision:
		portal_revision = rooms.portals.revision
		for key: Vector3i in terrain.ranges:
			for q in terrain.ranges[key]:
				terrain.ranges[key][q].visible = rooms.portals.terrain_range(key,q)
	var remaining := 4
	for at: Vector3 in rooms.exits:
		if not rooms.portals.admits(Vector3i(floori(at.x/8.),floori(at.z/8.),floori(at.y))):
			continue
		leases[Vector3i(floori(at.x/16.),floori(at.z/16.),floori(at.y))] = now+2000
		remaining -= 1
		if not remaining:
			break
	var height := camera.get_viewport().get_visible_rect().size.y*camera.get_viewport().scaling_3d_scale
	var focal := height*.5*lens.y.y
	if camera.projection==Camera3D.PROJECTION_ORTHOGONAL:
		focal = -focal
	var request := Compiler.matrix(camera)
	var d := -eye.basis.z
	request.append_array(PackedFloat32Array([eye.origin.x,eye.origin.y,eye.origin.z,focus.x,focus.y,focus.z,d.x,d.y,d.z,focal]).to_byte_array())
	var params := PackedInt32Array([low,high,now,terrain.resident_limit,terrain.detail_limit,int(rooms.portals.indoor)])
	# A spawn near a block edge can touch four pages outside the old frustum.
	for key: Vector3i in terrain.landing_pages:
		if key.z==terrain.landing.z:
			leases[key] = now+1500
	for key: Vector3i in leases.keys():
		if leases[key]<now:
			leases.erase(key)
		else:
			params.append_array(PackedInt32Array([key.x,key.y,key.z]))
	request.append_array(params.to_byte_array())
	var result := Compiler.submit(&"plan",request).to_int32_array()
	wanted.clear()
	detail.clear()
	coverage.clear()
	fine.clear()
	nearby.clear()
	preheat.clear()
	for i in range(result.size()-4,-1,-4):
		var key := Vector3i(result[i],result[i+1],result[i+2])
		var flags := result[i+3]
		var landing: bool = terrain.landing_pages.has(key)
		if flags&16 and not landing:
			if terrain.nodes.has(key):
				terrain.evict(key)
			terrain.overview.demand(key,{})
			continue
		if not terrain.nodes.has(key) or terrain.dirty.has(key):
			terrain.overview.demand(key,terrain.ranges.get(key,{}))
		var full := bool(flags&1) or landing
		wanted[key] = full
		if flags&4 and not landing:
			preheat[key] = true
		if full:
			fine[key] = flags>>5
		# In the nearest bucket, a sparse canopy can be cheaper than the
		# entire walking surface. Fit the surface under the eye first.
		if landing or (flags&6)==0:
			var box := AABB(Vector3(key.x*16,key.z,key.y*16),Vector3(16,1,16))
			var distance := minf(eye.origin.distance_squared_to(eye.origin.clamp(box.position,box.end)),
					focus.distance_squared_to(focus.clamp(box.position,box.end)))
			nearby[key] = distance
			if landing:
				nearby[key] = -2. if key==terrain.landing else -1.
		else:
			enqueue(terrain,key)
	var close := nearby.keys()
	close.sort_custom(func(a,b): return nearby[a]>nearby[b])
	for key: Vector3i in close:
		enqueue(terrain,key)
	terrain.overview.finish()
	for key in terrain.pending.keys():
		if not fine.has(key):
			terrain.cancel(key)
	for key in terrain.detailed.keys():
		if not fine.has(key):
			terrain.demote(key)
	for key: Vector3i in terrain.nodes.keys():
		if terrain.landing_pages.has(key):
			continue
		if key.z<low or key.z>high or (not wanted.has(key) and terrain.nodes.size()+coverage.size()>terrain.resident_limit):
			terrain.evict(key)
