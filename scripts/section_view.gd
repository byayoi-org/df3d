extends RefCounted

const Compiler = preload("res://scripts/scene_compiler.gd")
var leases := {}
var wanted := {}
var backlog := 0
var events := PackedInt32Array()
var ready: Array[Vector3i] = []
var resident_bytes := 0
var staged_bytes := 0
var revision := -1
var last_eye := Transform3D.IDENTITY
var last_lens := Projection()
var last_levels := Vector2i(-1,-1)
var layout := -1
var focus_anchor := Vector3.INF
var nearby := {}
var order := {}
var preheat := {}
var dressing := {}
var dress_queue := {}
var portal_revision := -1
var next_update := 0
var plan_retry_at := 0


func pin(key: Vector3i) -> void:
	if not leases.has(key):
		next_update = 0
	leases[key] = Time.get_ticks_msec()+1500


func preload_route(start: Vector3, end: Vector3) -> void:
	var count := ceili(start.distance_to(end)/4.)
	for i in count:
		var point := start.lerp(end,float(i+1)/count)
		for x in range(floori((point.x-3.)/16.),floori((point.x+3.)/16.)+1):
			for y in range(floori((point.z-3.)/16.),floori((point.z+3.)/16.)+1):
				for dz in range(-1,2):
					pin(Vector3i(x,y,floori(point.y)+dz))


func note(key: Vector3i, state: int, bytes := 0) -> void:
	events.append_array(PackedInt32Array([key.x,key.y,key.z,state,bytes]))


func schedule(count: int) -> Array[Vector3i]:
	var data := PackedInt32Array([count])
	data.append_array(events)
	events.clear()
	var result := Compiler.submit(&"work",data.to_byte_array())
	var tasks: Array[Vector3i] = []
	ready.clear()
	if result.size()<24:
		return tasks
	backlog = result.decode_u32(0)
	var completed := result.decode_u32(4)
	resident_bytes = result.decode_s64(8)
	staged_bytes = result.decode_s64(16)
	for i in range(24,result.size(),12):
		var key := Vector3i(result.decode_s32(i),result.decode_s32(i+4),result.decode_s32(i+8))
		if ready.size()<completed:
			ready.append(key)
		else:
			tasks.append(key)
	return tasks


func priority(key: Vector3i) -> float:
	if nearby.has(key):
		return nearby[key]
	return order.get(key,INF)


static func distance_squared(key: Vector3i, eye: Vector3, focus: Vector3) -> float:
	var box := AABB(Vector3(key.x*16,key.z,key.y*16),Vector3(16,1,16))
	return minf(eye.distance_squared_to(eye.clamp(box.position,box.end)),
			focus.distance_squared_to(focus.clamp(box.position,box.end)))


func refresh(terrain, camera: Camera3D, focus: Vector3, low: int, high: int, tour_radius: int) -> void:
	var eye := camera.get_camera_transform()
	var lens := camera.get_camera_projection()
	var now := Time.get_ticks_msec()
	var levels := Vector2i(low,high)
	var rooms = terrain.rooms
	var order_only := false
	if portal_revision!=rooms.portals.revision:
		portal_revision = rooms.portals.revision
		if rooms.portals.all_changed:
			for key: Vector3i in terrain.ranges:
				for q in terrain.ranges[key]:
					terrain.ranges[key][q].visible = rooms.portals.terrain_range(key,q)
		else:
			for p: Vector3i in rooms.portals.changed:
				var key := Vector3i(p.x>>1,p.y>>1,p.z)
				var q := (p.x&1)+2*(p.y&1)
				if terrain.ranges.has(key) and terrain.ranges[key].has(q):
					terrain.ranges[key][q].visible = rooms.portals.admits(p)
	if now<plan_retry_at:
		return
	if not plan_retry_at and revision==terrain.revision and last_levels==levels and layout==terrain.layout and last_lens==lens:
		# Visibility has already been updated. A pure turn only needs a new
		# work order if there is outstanding work to reprioritize.
		var turning := last_eye.basis.z.dot(eye.basis.z)<=.998
		var reorder: bool = turning and (backlog>0 or not terrain.pending.is_empty())
		if now<next_update and last_eye.origin.distance_squared_to(eye.origin)<.16 and focus_anchor.distance_squared_to(focus)<.16:
			if not reorder:
				return
			order_only = true
	var openings := {}
	for at: Vector3 in rooms.exits:
		var key := Vector3i(floori(at.x/16.),floori(at.z/16.),floori(at.y))
		openings[key] = true
		leases[key] = now+2000
		if openings.size()>=4:
			break
	var height: float = terrain.budget.reference_height
	var focal := height*.5*lens.y.y
	if camera.projection==Camera3D.PROJECTION_ORTHOGONAL:
		focal = -focal
	var request := Compiler.matrix(camera)
	var d := -eye.basis.z
	request.append_array(PackedFloat32Array([eye.origin.x,eye.origin.y,eye.origin.z,focus.x,focus.y,focus.z,d.x,d.y,d.z,focal]).to_byte_array())
	var params := PackedInt32Array([low,high,now,terrain.resident_limit,terrain.detail_limit,
		int(rooms.portals.indoor),tour_radius,int(terrain.budget.pressure),int(order_only),terrain.landing_pages.size()])
	for key: Vector3i in terrain.landing_pages:
		params.append_array(PackedInt32Array([key.x,key.y,key.z]))
	for key: Vector3i in leases.keys():
		if leases[key]<now:
			leases.erase(key)
		else:
			params.append_array(PackedInt32Array([key.x,key.y,key.z]))
	request.append_array(params.to_byte_array())
	var packet := Compiler.submit(&"plan",request)
	# Each change is four int32s (x, y, z, flags). An empty delta is valid.
	if packet.size()%16:
		if not plan_retry_at:
			var reason := "场景扩展返回错误" if packet.size()==1 and packet[0]==255 else "返回了不完整的记录（%d 字节）" % packet.size()
			push_error("地形规划失败，%s。已保留上次规划，将自动重试。若刚更新了原生代码，请重新构建并重启查看器。" % reason)
		plan_retry_at = now+1000
		return
	plan_retry_at = 0
	if not order_only:
		next_update = now+350
	revision = terrain.revision
	layout = terrain.layout
	last_levels = levels
	last_eye = eye
	last_lens = lens
	focus_anchor = focus
	var result := packet.to_int32_array()
	for i in range(0,result.size(),4):
		var key := Vector3i(result[i],result[i+1],result[i+2])
		var flags := result[i+3]
		nearby.erase(key)
		preheat.erase(key)
		order.erase(key)
		if flags<0:
			wanted.erase(key)
			dressing.erase(key)
			dress_queue.erase(key)
			terrain.cancel(key)
			if flags==-2 and terrain.nodes.has(key):
				terrain.evict(key)
			continue
		var bucket := flags&3
		wanted[key] = ((flags>>2)&7)-2
		if bucket==0:
			nearby[key] = -1. if flags&128 else (0. if flags&64 else 16.)
		else:
			order[key] = 128.+bucket*128.+distance_squared(key,eye.origin,focus)
			if bucket>=2:
				preheat[key] = true
		if bool(flags&32)!=dressing.has(key):
			if flags&32:
				dressing[key] = true
			else:
				dressing.erase(key)
			if terrain.nodes.has(key):
				dress_queue[key] = 15
	for key in terrain.waiting_for_floor.keys():
		if terrain.waiting_for_floor.has(key) and not terrain.needs_floor(key):
			terrain.show_column(key)
