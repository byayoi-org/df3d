extends RefCounted

const M = preload("res://scripts/brushes.gd").Mat
const FRAME_DEPTH := .085
const FRAME_OFFSET := .45
const LEAF_SPAN := .86
const LANDING := .18
const DEPTH := .10
const HALF_FLIGHT := Vector3(1.0 - 2.0 * LANDING, .5, .48)
# The brush rises towards local -X. In DF coordinates its low end faces
# east, north, west or south after 0, 1, 2 or 3 quarter turns.
const ENTRIES := [Vector3i.RIGHT, Vector3i(0, -1, 0), Vector3i.LEFT, Vector3i(0, 1, 0)]

# The tile supplies the same finish as its floor slab. Only the slab
# receives the floor engraving flag.
var tread: int
var riser: int
var shade: float
var style: int


func _init(mat: int, side: int, light: float, tint: int) -> void:
	tread = mat
	riser = side
	shade = light
	style = tint


class Layout:
	var turn: int
	var frame: Basis
	var folded: bool
	var paired: bool
	var landing_offset: Vector3
	var lane: Vector3
	var run := 1.0
	var offset := Vector3.ZERO
	var lip := 0.0

	func _init(rotation: int, switchback: bool, connected: bool, side_entry := false) -> void:
		turn = rotation
		frame = Basis(Vector3.UP, turn * PI / 2.0)
		folded = switchback
		paired = connected
		landing_offset = frame.x * (.5 - LANDING * .5)
		lane = frame.z * .25
		if side_entry:
			# Leave a strip of floor to turn onto the first tread. The flat
			# lip on the collision slope lets the capsule clear the exit.
			lip = .02
			run = 1.0 - LANDING + lip
			offset = -frame.x * ((1.0 - run) * .5)


# Two usable ends always outrank a lone floor. An empty tile has no
# footing, but is less restrictive than a wall when a stair is incomplete.
static func access(terrain, at: Vector3i) -> int:
	var info: Array = terrain.tile_info(at.x, at.y, at.z)
	if info[1] in ["TREE", "ROOT", "MUSHROOM"]:
		return -1 if terrain.is_trunk(info) else 0
	match info[0]:
		"FLOOR", "PEBBLES", "SAPLING", "SHRUB", "BROOK_TOP", "BROOK_BED":
			return 3
		"RAMP", "STAIR_UP", "STAIR_DOWN", "STAIR_UPDOWN":
			return 2
		"WALL", "FORTIFICATION", "BOULDER":
			return -1
	return 0


static func shaft_turn(terrain, bottom: Vector3i, top: Vector3i) -> int:
	# The two ends take priority. Break ties by counting accessible floors
	# in between, without letting an enclosed storey rotate its own lanes.
	var best := -INF
	var rotation := 0
	for turn in 4:
		var d: Vector3i = ENTRIES[turn]
		var score := (access(terrain, bottom + d) + access(terrain, top + d)) * (top.z - bottom.z + 1)
		for z in range(bottom.z + 1, top.z):
			score += int(access(terrain, Vector3i(bottom.x, bottom.y, z) + d) > 0)
		if score > best:
			best = score
			rotation = turn
	return rotation


static func layout(terrain, at: Vector3i, shape: String) -> Layout:
	# Follow only reciprocal connections, including levels outside the cut.
	var bottom := at
	var top := at
	var first := shape
	var last := shape
	while first != "STAIR_UP":
		var below: String = terrain.tile_info(at.x, at.y, bottom.z - 1)[0]
		if below not in ["STAIR_UP", "STAIR_UPDOWN"]:
			break
		bottom.z -= 1
		first = below
	while last != "STAIR_DOWN":
		var above: String = terrain.tile_info(at.x, at.y, top.z + 1)[0]
		if above not in ["STAIR_DOWN", "STAIR_UPDOWN"]:
			break
		top.z += 1
		last = above

	var paired := bottom != top
	if top.z - bottom.z > 1 or first == "STAIR_UPDOWN" or last == "STAIR_UPDOWN":
		terrain.stair_spans[bottom] = top.z
		return Layout.new(shaft_turn(terrain, bottom, top), true, paired)
	if not paired:
		if shape == "STAIR_DOWN":
			bottom.z -= 1
		else:
			top.z += 1

	var best := -INF
	var rotation := 0
	var folded := false
	var side_entry := false
	# Try north/south first so equally good corners agree across a wall.
	for turn in [1, 3, 0, 2]:
		var d: Vector3i = ENTRIES[turn]
		var entry := access(terrain, bottom + d)
		var exit := access(terrain, top - d)
		# Prefer a straight approach, then a return to the same side, then
		# an entrance at right angles. Keep the high end against the exit.
		var turn_back := false
		var from_side := false
		if paired and entry > 0 and exit <= 0:
			var same_side := access(terrain, top + d)
			if same_side > 0:
				exit = same_side
				turn_back = true
		elif paired and entry <= 0 and exit > 0:
			var side := Vector3i(-d.y, d.x, 0)
			var approach := maxi(access(terrain, bottom + side), access(terrain, bottom - side))
			if approach > 0:
				entry = approach
				from_side = true
		var score := float(entry + exit)
		if turn_back:
			score -= .25
		elif from_side:
			score -= .5
		elif exit == 0:
			# With no visible upper walkway, use the supporting wall to break ties.
			var back := bottom - d
			if terrain.tile_info(back.x, back.y, back.z)[0] == "WALL":
				score += .25
		if score > best:
			best = score
			rotation = turn
			folded = turn_back
			side_entry = from_side
	return Layout.new(rotation, folded, paired, side_entry)


static func hatch(batch, closed: bool, clearance: float) -> void:
	# Recess the leaf into a timber frame. Only the leaf pivots, so the
	# opening and the hinge stay on the same tile in both states.
	for side in [-1, 1]:
		batch.put("beam", Vector3(0, -FRAME_DEPTH, side * FRAME_OFFSET), Vector3(.99, .10, .09), M.WOOD, M.PLANK)
		batch.put("beam", Vector3(side * FRAME_OFFSET, -FRAME_DEPTH, 0), Vector3(.09, .10, .81), M.WOOD, M.PLANK)
	var pose := hatch_pose(batch.brushes,closed,clearance)
	batch.put_basis("hatch",pose.origin,pose.basis,0)


static func hatch_pose(library, closed: bool, clearance: float) -> Transform3D:
	var bounds: AABB = library.meshes.hatch.get_aabb()
	var pivot := bounds.get_center()
	pivot.z = bounds.position.z
	var hinge := Vector3(0, .012, -LEAF_SPAN * .5)
	var scale := LEAF_SPAN / bounds.size.z
	# Only the open leaf stands upright. Keep the closed panel full length.
	var length := LEAF_SPAN if closed else minf(LEAF_SPAN, clearance - hinge.y)
	var basis := Basis(Vector3.RIGHT, 0.0 if closed else -PI / 2.0).scaled_local(
		Vector3(scale, scale, length / bounds.size.z))
	return Transform3D(basis,hinge-basis*pivot)


static func support_landing(terrain, batch, p: Vector3, at: Vector3i, frame: Basis, foot: float, rise: float) -> void:
	# A hatch over a freestanding stair has no surrounding floor to carry
	# its frame. Rest the posts opposite the exit on the first tread or
	# the half-storey landing, leaving the entrance between them clear.
	if terrain.building_tiles.get(at) != "building_hatch":
		return
	for d: Vector2i in terrain.CARDINAL:
		var neighbor: Array = terrain.tile_info(at.x + d.x, at.y + d.y, at.z)
		if neighbor[0] not in terrain.OPEN_SHAPES and neighbor[0] not in ["BRANCH", "TWIG"]:
			return
	var finish: int = batch.finish_id
	batch.finish_id = 0
	for side in [-1, 1]:
		var base := p + frame * Vector3(foot, rise - 1.0, side * FRAME_OFFSET)
		var height := 1.0 - rise - FRAME_DEPTH
		batch.put("post", base, Vector3(.08, height, .08), M.WOOD)
		for h in [0.0, height - .055]:
			batch.put("beam", base + Vector3.UP * h, Vector3(.09, .055, .09), M.IRON)
	batch.finish_id = finish


func steps(batch, p: Vector3, size: Vector3, turn: int) -> void:
	batch.put("steps", p, size, tread, riser, shade, style, turn, 2)


func bottom_flight(batch, p: Vector3, size: Vector3, plan: Layout) -> void:
	steps(batch, p, size, plan.turn)
	# Only the foot of the staircase rests on solid masonry.
	var count := int(batch.brushes.sizes.steps.x)
	var run := size.x / count
	for i in range(1, count):
		var x := size.x * .5 - (i + .5) * run
		batch.put("block", p + plan.frame.x * x, Vector3(run, i * size.y / count, size.z * .94),
			tread, riser, shade, style, plan.turn)


func landing(batch, p: Vector3, turn: int, sides: int) -> void:
	batch.put("beam", p + Vector3.DOWN * DEPTH, Vector3(LANDING, DEPTH, 1), tread, riser, shade, style, turn, sides)


func half_flight(batch, foot: Vector3, turn: int) -> void:
	steps(batch, foot, HALF_FLIGHT, turn)
	# The brush's treads only touch at their corners. Slope a thin slab
	# under them, keeping its ends vertical and flush with both landings.
	var slope := Vector3(HALF_FLIGHT.x, -.5, 0)
	var slab := Basis(slope, Vector3.UP * DEPTH, Vector3.BACK * (HALF_FLIGHT.z - .04))
	slab = Basis(Vector3.UP, turn * PI / 2.0) * slab
	batch.put_basis("beam", foot + Vector3.UP * (.25 - DEPTH),
		slab.scaled_local(Vector3.ONE / batch.brushes.sizes.beam), tread, riser, shade, style)


func switchback(batch, p: Vector3, shape: String, plan: Layout, sides: int) -> void:
	# Each tile owns both halves meeting at its floor, even in a single-level
	# cut. Only the lower tile builds the shared landing halfway up.
	if shape != "STAIR_UP":
		landing(batch, p + plan.landing_offset, plan.turn, sides)
		half_flight(batch, p - plan.lane + Vector3.DOWN * .5, (plan.turn + 2) % 4)
	if shape != "STAIR_DOWN":
		landing(batch, p - plan.landing_offset + Vector3.UP * .5, plan.turn, sides)
		var foot := p + plan.lane
		if shape == "STAIR_UP":
			bottom_flight(batch, foot, HALF_FLIGHT, plan)
		else:
			half_flight(batch, foot, plan.turn)


func draw(terrain, batch, p: Vector3, at: Vector3i, shape: String, artificial: bool) -> void:
	var plan := layout(terrain, at, shape)
	var down := shape == "STAIR_DOWN"
	if plan.folded:
		var sides := 0
		for i in [0,2]:
			var d: Vector2i = terrain.CARDINAL[(i + plan.turn) % 4]
			var neighbour: Array = terrain.tile_info(at.x+d.x,at.y+d.y,at.z)
			if neighbour[0] in terrain.OPEN_SHAPES:
				sides |= 1 << i
		switchback(batch, p, shape, plan, sides)
		if down and artificial and at.z > terrain.lower:
			support_landing(terrain, batch, p, at, plan.frame, -FRAME_OFFSET, .5)
		return

	# A single straight flight belongs to the lower tile.
	p += plan.offset
	if not down:
		# A gear can share an up-stair with no landing above. Keep the
		# treads below the gear mount so they don't cut through the drive.
		var size := Vector3(plan.run, 1, 1)
		if not plan.paired and terrain.building_tiles.get(at) == "building_gear_assembly":
			size.y = .10
		bottom_flight(batch, p, size, plan)
	elif at.z <= terrain.lower or not plan.paired:
		steps(batch, p + Vector3.DOWN * .48, Vector3(plan.run, .48, 1), plan.turn)
	elif artificial:
		var rise: float = 1.0 / batch.brushes.sizes.steps.x
		support_landing(terrain, batch, p, at, plan.frame, plan.run * (.5 - rise * .5), rise)
