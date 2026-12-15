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
var ramp_shapes := {}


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
	if not entities.details.has(at) or entities.details[at][1] <= 0:
		return ""
	return entities.objects.get(at, "")


func can_land(at: Vector3i) -> bool:
	if not terrain.known(at) or terrain.get_cell(at.x,at.y,at.z)&(7<<16):
		return false
	var info: Array = terrain.tile_info(at.x,at.y,at.z)
	if info[0] not in ["FLOOR","PEBBLES","SHRUB","SAPLING","BROOK_TOP"] or info[1] in ["TREE","ROOT","MUSHROOM"]:
		return false
	var kind := fixture(at)
	return kind.is_empty() or kind in DECKS or kind in ["building_road_paved","building_road_dirt","building_farmplot"]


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
		occupied[Vector3i(target.x, target.z, target.y)] = true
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
	var owner := patch.create_shape_owner(patch)
	patch.shape_owner_set_transform(owner, Transform3D(Basis.IDENTITY, center))
	patch.shape_owner_add_shape(owner, shape)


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
	if kind in ["building_door","building_hatch"] and entities.details[at][2] & 16:
		if kind=="building_hatch":
			floor_tile = true
			depth = .06
		else:
			var rotated: bool = entities.wall_at(at.x,at.y-1,at.z) and entities.wall_at(at.x,at.y+1,at.z)
			box(p+Vector3.UP*.34,Vector3(.08,.68,.82) if rotated else Vector3(.82,.68,.08))
	if kind in DECKS:
		floor_tile = true
		depth = .10
	if floor_tile:
		box(p - Vector3.UP * (depth * .5), Vector3(1, depth, 1))


# A small, world-fixed neighbourhood is independent of frustum, LOD and
# async mesh publication. Even at terminal velocity we move <1 tile per tick.
func rebuild() -> void:
	if patch:
		patch.free()
	patch = StaticBody3D.new()
	patch.top_level = true
	anchor = Vector3i(position.floor())
	dirty = false
	var area := AABB(Vector3(anchor) - Vector3.ONE * 2, Vector3.ONE * 5)
	for z in range(maxi(0, anchor.y - 2), mini(dims.z, anchor.y + 3)):
		for py in range((anchor.z-2)>>3,((anchor.z+2)>>3)+1):
			for px in range((anchor.x-2)>>3,((anchor.x+2)>>3)+1):
				for bounds: AABB in entities.obstacles.get(Vector3i(px,py,z),[]):
					if area.intersects(bounds):
						box(bounds.get_center(),bounds.size)
		for y in range(maxi(0, anchor.z - 2), mini(dims.y, anchor.z + 3)):
			for x in range(maxi(0, anchor.x - 2), mini(dims.x, anchor.x + 3)):
				tile(Vector3i(x, y, z))
	add_child(patch)


func walk(dt: float, direction: Vector3, fast: bool) -> void:
	if dirty or anchor != Vector3i(position.floor()):
		rebuild()
	var motion := direction.normalized() * (RUN if fast else WALK)
	velocity.x = motion.x
	velocity.z = motion.z
	if is_on_floor():
		velocity.y = JUMP if jump_requested else 0.0
	velocity.y = maxf(-10, velocity.y - GRAVITY * dt)
	jump_requested = false
	move_and_slide()
	position.x = clampf(position.x, RADIUS, dims.x - RADIUS)
	position.z = clampf(position.z, RADIUS, dims.y - RADIUS)
