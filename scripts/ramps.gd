extends RefCounted

# In terrain.CARDINAL order, side i runs from corner i to i+1.
# The low four bits mark raised corners, the next four omit shared sides.
const CORNERS := [Vector3(-.5, 0, .5), Vector3(.5, 0, .5), Vector3(.5, 0, -.5), Vector3(-.5, 0, -.5)]
const EDGE := [3, 6, 12, 9]
const HIGH := 15
enum Support { NONE, OVERHANG, WALL, LANDING }


static func built(info: Array) -> bool:
	return info[0] == "RAMP" and info[1] == "CONSTRUCTION"


static func support(terrain, x: int, y: int, z: int) -> int:
	var info: Array = terrain.tile_info(x, y, z)
	if info[1] in ["TREE", "ROOT", "MUSHROOM"]:
		return Support.NONE
	var wall: bool = info[0] == "WALL"
	# A ceiling over an adjacent walkable floor must leave the approach open.
	if not wall and info[0] not in terrain.OPEN_SHAPES:
		return Support.NONE
	var above: Array = terrain.tile_info(x, y, z + 1)
	if above[0] in ["WALL", "FORTIFICATION"] or above[1] in ["TREE", "ROOT", "MUSHROOM"]:
		return Support.NONE
	if above[0] in ["FLOOR", "RAMP", "STAIR_UP", "PEBBLES", "SHRUB", "SAPLING", "BROOK_TOP"]:
		return Support.LANDING if wall else Support.OVERHANG
	return Support.WALL if wall else Support.NONE


# Prefer a wall with an upper landing. Ignore opposing side walls when
# there is an exit at the end of a passage.
static func anchors(terrain, x: int, y: int, z: int) -> int:
	var best := 0
	var exits := 0
	for i in 4:
		var d: Vector2i = terrain.CARDINAL[i]
		var score := support(terrain, x + d.x, y + d.y, z)
		if score > best:
			best = score
			exits = 0
		if score and score == best:
			exits |= 1 << i
	if not exits:
		# A lone ramp can approach just the corner of a platform.
		var tips := 0
		for i in 4:
			var d: Vector2i = terrain.CARDINAL[i] + terrain.CARDINAL[(i + 3) % 4]
			if support(terrain, x + d.x, y + d.y, z):
				tips |= 1 << i
		return tips
	var unopposed := exits & ~((exits >> 2) | (exits << 2))
	if not unopposed:
		# Opposite walls alone cannot define a rise. With two equally
		# usable landings, keep one run open instead of filling the tile.
		if best == Support.WALL:
			return 0
		return EDGE[0 if exits & 1 else 1]
	var raised := 0
	for i in 4:
		if unopposed & (1 << i):
			raised |= EDGE[i]
	return raised


static func profile(terrain, x: int, y: int, z: int) -> int:
	var result := anchors(terrain, x, y, z)
	# All four tiles incident on a grid vertex contribute to the same
	# height, even at a section boundary. Never sample an already built mesh.
	for i in 4:
		var side: Vector2i = terrain.CARDINAL[i]
		var prev := (i + 3) % 4
		var next := (i + 1) % 4
		if built(terrain.tile_info(x + side.x, y + side.y, z)):
			result |= 16 << i
			var other := anchors(terrain, x + side.x, y + side.y, z)
			if other & (1 << prev):
				result |= 1 << i
			if other & (1 << (i ^ 2)):
				result |= 1 << next
		var diagonal: Vector2i = side + terrain.CARDINAL[prev]
		if built(terrain.tile_info(x + diagonal.x, y + diagonal.y, z)):
			if anchors(terrain, x + diagonal.x, y + diagonal.y, z) & (1 << (i ^ 2)):
				result |= 1 << i
	return result


# The centre fan gives both inside and outside turns a 1:1 grade. Each
# triangle interpolates its two edge corners and the half-height centre.
static func height(raised: int, point: Vector3) -> float:
	if raised == 0 or raised == HIGH:
		return float(raised == HIGH)
	var x := point.x - .5
	var z := point.z - .5
	var side: int
	var along: float
	if absf(z) >= absf(x):
		side = 0 if z > 0 else 2
		along = x if z > 0 else -x
	else:
		side = 1 if x > 0 else 3
		along = -z if x > 0 else z
	var radius := maxf(absf(x), absf(z))
	var a := (raised >> side) & 1
	var b := (raised >> ((side + 1) % 4)) & 1
	return .5 - radius + (radius - along) * a + (radius + along) * b


static func face(builder: SurfaceTool, points: Array) -> void:
	var a: Vector3 = points[0]
	var b: Vector3 = points[1]
	var c: Vector3 = points[2]
	builder.set_normal((c - a).cross(b - a).normalized())
	for j in range(1, points.size() - 1):
		for p: Vector3 in [a, points[j], points[j + 1]]:
			builder.set_uv(Vector2(0, float(p.y >= 0.0)))
			builder.add_vertex(p)


static func mesh_key(brushes, profile_bits: int, depth: float) -> String:
	var key := "ramp_%d" % profile_bits
	if brushes.meshes.has(key):
		return key
	var builder := SurfaceTool.new()
	builder.begin(Mesh.PRIMITIVE_TRIANGLES)
	var base := []
	var top := []
	for i in 4:
		base.append(CORNERS[i] - Vector3.UP * depth)
		top.append(CORNERS[i] + Vector3.UP * ((profile_bits >> i) & 1))
	face(builder, base)
	var center := Vector3.UP * height(profile_bits & HIGH, Vector3(.5, 0, .5))
	for i in 4:
		var j := (i + 1) % 4
		face(builder, [center, top[j], top[i]])
		if not (profile_bits & (16 << i)):
			face(builder, [base[i], top[i], top[j], base[j]])
	builder.index()
	var arrays := builder.commit_to_arrays()
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays)
	preload("res://scripts/ray_scene.gd").retain(mesh,arrays)
	mesh.surface_set_material(0, brushes.shader)
	brushes.meshes[key] = mesh
	brushes.sizes[key] = Vector3.ONE
	return key
