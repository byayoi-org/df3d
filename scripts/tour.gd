extends CharacterBody3D

# World units are DF tiles. The player's origin is at the soles.
const Stairs = preload("res://scripts/stairs.gd")
const Ramps = preload("res://scripts/ramps.gd")
const RADIUS := .105
const HEIGHT := .48
const WALK := 1.32
const RUN := 6.25 / 3.2
const GRAVITY := 3.8
const JUMP := 1.35
const FOV := 66.0
const DECKS := ["building_bridge", "building_grate_floor", "building_bars_floor"]

var terrain
var entities
var dims: Vector3i
var spawn: Vector3
var jump_requested := false
var dirty := true
var anchor: Vector3i
var patch: StaticBody3D
var patches := {}
var expiry := {}
var approach := Vector3i.ZERO
var ramp_shapes := {}
var arrival := PackedVector3Array()
var arrival_speed := 0.


func _init(map, objects, dimensions: Vector3i) -> void:
	terrain = map
	entities = objects
	dims = dimensions
	top_level = true
	floor_max_angle = deg_to_rad(51)
	floor_snap_length = .065
	floor_constant_speed = true
	safe_margin = .001


func _ready() -> void:
	var capsule := CapsuleShape3D.new()
	capsule.radius = RADIUS
	capsule.height = HEIGHT
	var collider := CollisionShape3D.new()
	collider.shape = capsule
	collider.position.y = HEIGHT * .5
	add_child(collider)
	position = spawn
	rebuild()


func fixture(at: Vector3i) -> String:
	return entities.fixture_at(at)


func can_land(at: Vector3i) -> bool:
	if not terrain.known(at) or terrain.get_cell(at.x,at.y,at.z)&(7<<16):
		return false
	var kind := fixture(at)
	if kind in DECKS:
		return kind!="building_bridge" or (entities.details[at][2]&1)==0
	var info: Array = terrain.tile_info(at.x,at.y,at.z)
	if info[0] not in ["FLOOR","PEBBLES","SHRUB","SAPLING","BROOK_TOP"] or info[1] in ["TREE","ROOT","MUSHROOM"]:
		return false
	return kind.is_empty() or kind in ["building_road_paved","building_road_dirt","building_farmplot"]


func clear_for_eye(at: Vector3i, height: float) -> bool:
	if not terrain.rooms.passable.has(at) or not terrain.known(at):
		return false
	var center := Vector3(at.x+.5,at.z+height,at.y+.5)
	var page := Vector3i(at.x>>3,at.y>>3,at.z)
	for obstacle: AABB in entities.obstacles.get(page,[]):
		if obstacle.grow(RADIUS).has_point(center):
			return false
	return true


# Only short, unobstructed paths are camera moves. A distant destination,
# a different storey or a missing corridor requires a fresh view history.
func arrival_path(eye: Vector3, height: float) -> void:
	if eye.distance_squared_to(spawn)>16. or floori(eye.y)!=floori(spawn.y) or fposmod(eye.y,1.)<.12 or fposmod(eye.y,1.)>.7:
		return
	var start := Vector3i(floori(eye.x),floori(eye.z),floori(eye.y))
	var goal := Vector3i(floori(spawn.x),floori(spawn.z),floori(spawn.y))
	var path := [start]
	var parent := {start:start}
	if not clear_for_eye(start,height):
		return
	var index := 0
	while index<path.size() and not parent.has(goal):
		var current: Vector3i = path[index]
		index += 1
		for d: Vector3i in [Vector3i.RIGHT,Vector3i.DOWN,Vector3i.LEFT,Vector3i.UP]:
			var next := current+d
			if parent.has(next) or (next-start).length_squared()>16 or not clear_for_eye(next,height):
				continue
			if not can_land(next) and fixture(next)!="building_door":
				continue
			parent[next] = current
			path.append(next)
	if not parent.has(goal):
		return
	var at := goal
	while at!=start:
		arrival.append(Vector3(at.x+.5,at.z+height+.04,at.y+.5))
		at = parent[at]
	arrival.append(Vector3(at.x+.5,at.z+height+.04,at.y+.5))
	arrival.reverse()
	var last := eye
	for point in arrival:
		var page := Vector3i(floori(point.x/8),floori(point.z/8),floori(point.y))
		for obstacle: AABB in entities.obstacles.get(page,[]):
			if obstacle.grow(.055).intersects_segment(last,point)!=null:
				arrival.clear()
				return
		arrival_speed += point.distance_to(last)
		last = point
	if arrival_speed>5.:
		arrival.clear()
	arrival_speed /= clampf(arrival_speed*.17,.32,.85)


func approach_eye(eye: Vector3, dt: float, height: float) -> Vector3:
	var next := arrival[0]
	var cell := Vector3i(floori(next.x),floori(next.z),floori(next.y))
	if not clear_for_eye(cell,height):
		arrival.clear()
		return position+Vector3.UP*height
	var result := eye.move_toward(next,arrival_speed*dt)
	if result.is_equal_approx(next):
		arrival.remove_at(0)
	return result


# Prefer the requested storey. An overhead view can be many empty layers
# above the surface. Only search populated blocks near the chosen point.
func find_spawn(point: Vector3) -> Vector3:
	var best := Vector3.INF
	var score := INF
	var center := Vector2(point.x, point.z)
	var top := floori(point.y)
	var occupied := {}
	for actor in entities.actors.values():
		var target: Vector3 = actor.target
		occupied[Vector3i(floori(target.x), floori(target.z), floori(target.y))] = true
	for key: Vector3i in terrain.blocks:
		if key.z > top or absf(key.x * 16 + 8 - point.x) > 20 or absf(key.y * 16 + 8 - point.z) > 20:
			continue
		var drop := (top - key.z) * 16.0
		if drop >= score:
			continue
		var cells: PackedInt32Array = terrain.blocks[key]
		for i in 256:
			if not cells[i] or (cells[i] >> 16) & 7:
				continue
			var x := key.x * 16 + (i & 15)
			var y := key.y * 16 + (i >> 4)
			var distance := center.distance_squared_to(Vector2(x + .5, y + .5))
			if distance > 144 or distance + drop >= score:
				continue
			var at := Vector3i(x, y, key.z)
			if not can_land(at):
				continue
			# An occupied square can put the lens inside a resident or a stack.
			var penalty := 9.0 if occupied.has(at) or entities.item_counts.has(at) else 0.0
			if distance + drop + penalty >= score:
				continue
			score = distance + drop + penalty
			best = Vector3(x + .5, key.z + .04, y + .5)
	return best


func solid(shape: Shape3D, center: Vector3) -> void:
	var shape_owner := patch.create_shape_owner(patch)
	patch.shape_owner_set_transform(shape_owner, Transform3D(Basis.IDENTITY, center))
	patch.shape_owner_add_shape(shape_owner, shape)


func box(center: Vector3, size: Vector3) -> void:
	var shape := BoxShape3D.new()
	shape.size = size
	shape.margin = .001
	solid(shape, center)


# A continuous walking surface avoids catching the capsule on each riser.
# Keep the underside of suspended flights clear for the next turn below.
func incline(base: Vector3, run: Vector3, width: float, filled: bool, lip := 0.0) -> void:
	var side := Vector3(-run.z, 0, run.x).normalized() * (width * .5)
	var rise := Vector3.UP * run.y
	var points := PackedVector3Array()
	for edge in [side, -side]:
		var bottom: Vector3 = edge - run * .5
		var top: Vector3 = edge + run * .5
		points.append(bottom)
		if lip > 0:
			points.append(top - (run - rise).normalized() * lip)
		points.append(top)
		points.append(bottom - Vector3.UP * Stairs.DEPTH)
		points.append(top - Vector3.UP * (run.y if filled else Stairs.DEPTH))
	var hull := ConvexPolygonShape3D.new()
	hull.margin = .001
	hull.points = points
	solid(hull, base + rise * .5)


func stairs(at: Vector3i, p: Vector3, shape: String) -> void:
	var plan := Stairs.layout(terrain, at, shape)
	var down := shape == "STAIR_DOWN"
	if plan.folded:
		var landing := (plan.frame * Vector3(Stairs.LANDING, Stairs.DEPTH, 1)).abs()
		var run := plan.frame.x * Stairs.HALF_FLIGHT.x
		if shape != "STAIR_UP":
			box(p + plan.landing_offset - Vector3.UP * Stairs.DEPTH * .5, landing)
			incline(p - plan.lane + Vector3.DOWN * .5, run + Vector3.UP * .5, Stairs.HALF_FLIGHT.z, false)
		if not down:
			box(p - plan.landing_offset + Vector3.UP * (.5 - Stairs.DEPTH * .5), landing)
			incline(p + plan.lane, -run + Vector3.UP * .5, Stairs.HALF_FLIGHT.z, shape == "STAIR_UP")
	elif not down:
		if not plan.paired and fixture(at) == "building_gear_assembly":
			return
		incline(p + plan.offset, Vector3.UP - plan.frame.x * plan.run, 1, true, plan.lip)


func tile(at: Vector3i) -> void:
	var p := Vector3(at.x + .5, at.z, at.y + .5)
	var depth: float = terrain.SLAB_DEPTH
	if not terrain.known(at):
		box(p + Vector3.UP * (.5 - depth), Vector3.ONE)
		return
	var info: Array = terrain.tile_info(at.x, at.y, at.z)
	var shape: String = info[0]
	var floor_tile: bool = shape not in terrain.OPEN_SHAPES
	if info[1] in ["TREE", "ROOT"]:
		if not terrain.is_trunk(info):
			return
		var form: int = terrain.tree_form(at.x, at.y, at.z, shape)
		floor_tile = bool(form & terrain.GROUND)
		if form:
			var width := .48 if floor_tile else .30
			box(p + Vector3.UP * .5, Vector3(width, 1, width))
	elif info[1] == "MUSHROOM" and not terrain.canopy:
		return
	elif shape in ["WALL", "FORTIFICATION"]:
		box(p + Vector3.UP * ((1 - depth) * .5), Vector3(1, 1 + depth, 1))
		return
	elif Ramps.built(info):
		# A convex hull would fill the inside turn. Reuse the actual ramp
		# triangles, including the slab, on the static collision patch.
		var profile: int = terrain.ramp_profile(at.x, at.y, at.z)
		if not ramp_shapes.has(profile):
			var key := Ramps.mesh_key(terrain.brushes, profile, depth)
			ramp_shapes[profile] = terrain.brushes.meshes[key].create_trimesh_shape()
		solid(ramp_shapes[profile], p)
		return
	elif shape == "RAMP":
		var d: Vector2i = terrain.CARDINAL[terrain.climb(at.x, at.y, at.z)]
		incline(p, Vector3(d.x, 1, d.y), 1, true)
	elif shape.begins_with("STAIR"):
		stairs(at, p, shape)
	elif shape == "BOULDER":
		box(p + Vector3.UP * .31, Vector3(.67, .62, .67))
	var kind := fixture(at)
	if kind in ["building_door","building_hatch"]:
		var id: int = entities.details[at][0]
		var joint: Dictionary = entities.joints.get(id,{})
		if not joint.is_empty():
			var pose: Transform3D = joint.frame if kind=="building_door" else joint.down
			if not joint.shut:
				pose = joint.swing*pose
			var bounds: AABB = pose*terrain.brushes.prototypes.bounds(joint.mesh)
			box(bounds.get_center(),bounds.size)
		elif entities.details[at][2]&16:
			# A known closed gate can arrive before its render allocation.
			if kind=="building_hatch":
				floor_tile = true
				depth = .06
			else:
				var rotated: bool = entities.wall_at(at.x,at.y-1,at.z) and entities.wall_at(at.x,at.y+1,at.z)
				box(p+Vector3.UP*.34,Vector3(.08,.68,.72) if rotated else Vector3(.72,.68,.08))
	if kind=="building_bridge" and entities.details[at][2]&1:
		var state: int = entities.details[at][2]
		var direction: Vector3 = preload("res://scripts/fixture_state.gd").EXTENSION[state>>8]
		box(p-direction*.435+Vector3.UP*.5,Vector3(1.,1.,1.)-direction.abs()*.87)
	elif kind in DECKS:
		floor_tile = true
		depth = maxf(depth,.125 if kind=="building_bridge" else .10)
	if floor_tile:
		box(p - Vector3.UP * (depth * .5), Vector3(1, depth, 1))


# A patch covers four by four cells of a single floor. A change to the
# underlying facts retires old collision immediately, including leased pages.
func rebuild() -> void:
	anchor = Vector3i(position.floor())
	if dirty:
		for body: StaticBody3D in patches.values():
			body.free()
		patches.clear()
		expiry.clear()
		dirty = false
	var now := Time.get_ticks_msec()
	var low := anchor.min(anchor+approach)-Vector3i(3,2,3)
	var high := anchor.max(anchor+approach)+Vector3i(3,2,3)
	for z in range(maxi(0,low.y),mini(dims.z,high.y+1)):
		for py in range(maxi(0,low.z)>>2,(mini(dims.y-1,high.z)>>2)+1):
			for px in range(maxi(0,low.x)>>2,(mini(dims.x-1,high.x)>>2)+1):
				var key := Vector3i(px,py,z)
				expiry[key] = now+1500
				if patches.has(key):
					continue
				patch = StaticBody3D.new()
				patch.top_level = true
				for y in range(py*4,mini(dims.y,py*4+4)):
					for x in range(px*4,mini(dims.x,px*4+4)):
						tile(Vector3i(x,y,z))
				for bounds: AABB in entities.obstacles.get(Vector3i(px>>1,py>>1,z),[]):
					var point := bounds.get_center()
					if floori(point.x/4)==px and floori(point.z/4)==py:
						box(point,bounds.size)
				add_child(patch)
				patches[key] = patch


func walk(dt: float, direction: Vector3, fast: bool) -> void:
	var motion := direction.normalized() * (RUN if fast else WALK)
	var forward := Vector3i((motion*.65).round())
	if dirty or anchor!=Vector3i(position.floor()) or approach!=forward:
		approach = forward
		rebuild()
	var now := Time.get_ticks_msec()
	for key: Vector3i in expiry.keys():
		if expiry[key]<now:
			if absi(key.x*4+2-anchor.x)<=5 and absi(key.y*4+2-anchor.z)<=5 and absi(key.z-anchor.y)<=2:
				expiry[key] = now+1500
			else:
				patches[key].free()
				patches.erase(key)
				expiry.erase(key)
	velocity.x = motion.x
	velocity.z = motion.z
	if is_on_floor():
		velocity.y = JUMP if jump_requested else 0.0
	velocity.y = maxf(-10, velocity.y - GRAVITY * dt)
	jump_requested = false
	move_and_slide()
	position.x = clampf(position.x, RADIUS, dims.x - RADIUS)
	position.z = clampf(position.z, RADIUS, dims.y - RADIUS)
