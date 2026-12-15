extends RefCounted

# Use the lens to schedule work, never to decide which nearby meshes survive.
# Section centres are in world coordinates, keys in DF block coordinates.
const EXTENT := Vector3(9.5, 1.75, 9.5)
const PLAN_STEP := 2.0
const TURN_STEP := .065
const DETAIL_STEP := 4.0
const NEIGHBOURHOOD := 40.0
var wanted := {} # visible or close enough to prewarm, true = full detail
var detail: Array[Vector3i] = []
var coverage: Array[Vector3i] = []
var victims: Array[Vector3i] = []
var revision := -1
var last_eye := Transform3D.IDENTITY
var last_lens := Projection()
var last_levels := Vector2i(-1, -1)
var last_radius := -1.0
var eye_anchor := Vector3.INF
var focus_anchor := Vector3.INF
var ranked := []
var fine := {}
var recent := {} # recently viewed bases, oldest first, for maps over budget


func intersects(planes: Array[Plane], center: Vector3, margin: float) -> bool:
	for plane in planes:
		if plane.distance_to(center) > margin:
			return false
	return true


func rank_sections(terrain, eye: Vector3, focus: Vector3, low: int, high: int, radius: float, live: bool) -> void:
	eye_anchor = eye
	focus_anchor = focus
	ranked.clear()
	for key: Vector3i in terrain.blocks:
		if key.z < low or key.z > high:
			continue
		var center := Vector3(key.x * 16 + 8, key.z + .5, key.y * 16 + 8)
		var offset := center - focus
		if absf(offset.x) > radius + 16 or absf(offset.z) > radius + 16:
			continue
		offset.y *= 2.0
		var score := offset.length_squared()
		if live:
			score = minf(score, eye.distance_squared_to(center))
		# A challenger must be significantly closer to displace a reserved
		# section. Base this on the plan, independent of worker completion.
		if live and fine.has(key):
			score *= .75
		ranked.append([score, key, center])
	ranked.sort()
	fine.clear()
	for i in mini(terrain.MAX_SECTIONS, ranked.size()):
		fine[ranked[i][1]] = true


func refresh(terrain, camera: Camera3D, focus: Vector3, low: int, high: int, radius: float) -> void:
	var eye := camera.get_camera_transform() if camera else Transform3D(Basis.IDENTITY, focus)
	var lens := camera.get_camera_projection() if camera else Projection()
	var levels := Vector2i(low, high)
	var changed: bool = revision != terrain.revision or last_levels != levels or last_radius != radius
	# At walking distance the eye is the only anchor. Aiming up or turning
	# around must not drive the high resolution neighbourhood across the map.
	if camera and (eye.origin.y <= high or eye.origin.distance_squared_to(focus) <= 24.0 * 24.0):
		focus = eye.origin
	var rerank := changed or eye_anchor.distance_to(eye.origin) >= DETAIL_STEP or focus_anchor.distance_to(focus) >= DETAIL_STEP
	if not camera:
		rerank = changed or focus_anchor != focus
	if not rerank and last_lens == lens and last_eye.origin.distance_to(eye.origin) < PLAN_STEP:
		if last_eye.basis.get_rotation_quaternion().angle_to(eye.basis.get_rotation_quaternion()) < TURN_STEP:
			return
	if rerank:
		rank_sections(terrain, eye.origin, focus, low, high, radius, camera != null)
	revision = terrain.revision
	last_eye = eye
	last_lens = lens
	last_levels = levels
	last_radius = radius
	var planes: Array[Plane] = []
	if camera:
		planes = camera.get_frustum()
		for i in planes.size():
			planes[i].d += planes[i].normal.abs().dot(EXTENT) + PLAN_STEP
	wanted.clear()
	detail.clear()
	coverage.clear()
	victims.clear()
	var warm: Array[Vector3i] = []
	var nearby: Array[Vector3i] = []
	var background: Array[Vector3i] = []
	for entry in ranked:
		var key: Vector3i = entry[1]
		var full := fine.has(key)
		if not camera and not full:
			break
		var center: Vector3 = entry[2]
		var distance := eye.origin.distance_to(center)
		# Cover the entire sweep between plans, including the corners of
		# distant sections. Godot culls resident geometry every frame.
		var visible := intersects(planes, center, TURN_STEP * (distance + EXTENT.length()))
		var stale: bool = terrain.dirty.has(key)
		# Fill a saturated detail ring on all sides, even if its outer edge
		# extends past the minimum warm radius in a sparsely populated area.
		if not visible and distance > NEIGHBOURHOOD and not (full and fine.size() == terrain.MAX_SECTIONS):
			background.append(key)
			continue
		wanted[key] = full
		if full and (stale or not terrain.detailed.has(key)):
			if visible:
				detail.append(key)
			else:
				warm.append(key)
		if camera and (not terrain.nodes.has(key) or (stale and not full)):
			if visible:
				coverage.append(key)
			else:
				nearby.append(key)
	detail.append_array(warm)
	detail.reverse()
	coverage.append_array(nearby)
	# Only build an eviction set if the active levels won't fit. A large
	# overview can use all its visible pages, with no extra background pages.
	var limited: bool = not camera or ranked.size() > terrain.MAX_RESIDENT
	var keep := wanted.duplicate() if limited else {}
	if camera and limited:
		# Reuse the last view before spending slots on speculative loads.
		for key in wanted:
			recent.erase(key)
			recent[key] = true
		var order := recent.keys()
		for i in maxi(0, order.size() - terrain.MAX_RESIDENT):
			recent.erase(order[i])
		for key: Vector3i in recent:
			if not wanted.has(key) and terrain.nodes.has(key) and key.z >= low and key.z <= high:
				keep[key] = false
	else:
		recent.clear()
	for key in background:
		if limited:
			if keep.has(key):
				if terrain.dirty.has(key):
					coverage.append(key)
				continue
			if keep.size() >= terrain.MAX_RESIDENT:
				continue
			keep[key] = false
		if not terrain.nodes.has(key) or terrain.dirty.has(key):
			coverage.append(key)
	coverage.reverse()
	if limited or changed:
		for key: Vector3i in terrain.nodes.keys():
			if key.z < low or key.z > high or (limited and not keep.has(key)):
				terrain.evict(key)
	for key: Vector3i in terrain.detailed:
		if not fine.has(key):
			victims.append(key)
