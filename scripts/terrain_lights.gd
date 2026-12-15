extends RefCounted

const Model = preload("res://scripts/buildings/lamps.gd")
const CAVERN := 1 << 14
const EXCAVATED := 1 << 15
const OUTSIDE := 1 << 20
const MOSS := 1 << 21
# The wick has its own orange emissive material. The light illuminating
# the room is the integrated colour of the whole flame, including its core.
const FIRE := Color("#ffd4a3")
const SIDES := [Vector3i.LEFT, Vector3i.RIGHT, Vector3i.DOWN, Vector3i.UP]
enum Kind { NONE, MUSHROOM, CARPET, TORCH, OIL }
const KEYS := ["", "auto_lamp_mushroom", "auto_lamp_carpet", "auto_lamp_torch", "auto_lamp_oil"]
const COLORS := [Color.WHITE, Color("#50d8ff"), Color("#54ffbc"), FIRE, Color("#ffdeb9")]

# Cache only for the duration of a section build. Values are rank, kind
# and the direction from the walking surface towards the supporting wall.
var sites := {}
var sources := {}
var stains: Array[Transform3D] = []
static var soot: GradientTexture2D


static func initialize(meshes: Dictionary, fixtures) -> void:
	soot = GradientTexture2D.new()
	soot.width = 64
	soot.height = 96
	soot.gradient = Gradient.new()
	soot.gradient.offsets = PackedFloat32Array([.0,.35,.85,1.0])
	soot.gradient.colors = PackedColorArray([Color(.075,.049,.028,.52),Color(.09,.065,.04,.35),Color(.12,.089,.067,.04),Color(.12,.089,.067,0)])
	soot.fill = GradientTexture2D.FILL_RADIAL
	soot.fill_from = Vector2(.5,.5)
	soot.fill_to = Vector2(1,.5)
	for key in KEYS.slice(1) + ["wick_oil","wick_torch"]:
		var model := Model.new()
		model.draw(key)
		meshes[key] = model.finish(key, fixtures.material)


func site(terrain, at: Vector3i) -> Vector3i:
	if not sites.has(at):
		sites[at] = candidate(terrain, at)
	return sites[at]


func candidate(terrain, at: Vector3i) -> Vector3i:
	const BLOCKED := Vector3i(-1, 0, 0)
	var code: int = terrain.get_cell(at.x, at.y, at.z)
	var paving: bool = terrain.building_tiles.get(at) in ["building_road_paved","building_road_dirt"]
	if not code or code & (7<<16) or (terrain.building_tiles.has(at) and not paving):
		return BLOCKED
	var outside := bool(code & OUTSIDE)
	var info: Array = terrain.tile_info(at.x, at.y, at.z)
	if info[0] != "FLOOR" or info[1] in ["TREE", "ROOT", "MUSHROOM", "MAGMA", "FIRE", "CAMPFIRE"]:
		return BLOCKED
	var flags: int = terrain.material_word(at.x, at.y, at.z)
	var cave := bool(flags & CAVERN) or (bool(code & MOSS) and not (flags & EXCAVATED))
	var finished: bool = info[1] == "CONSTRUCTION" or info[2] in ["SMOOTH", "TRACK"]
	# Rank competing mounts in world space, including across page edges.
	var seed := (at.x * 73856093 ^ at.y * 19349663 ^ at.z * 83492791) & 0xffffffff
	seed = (seed ^ (seed >> 16)) * 0x45d9f3b
	var jitter := seed & 0xffffff
	var best := Vector3i.ZERO
	if not outside and cave and not finished and info[1] not in ["FROZEN_LIQUID", "GRASS_DEAD"]:
		var mat: bool = bool(code & MOSS) or info[1].begins_with("GRASS_")
		best = Vector3i((1 << 24) + jitter, Kind.CARPET if mat else Kind.MUSHROOM, -1)
	for i in 4:
		var q: Vector3i = at + SIDES[i]
		if terrain.engravings.on_wall(q,-SIDES[i]):
			continue
		var wall: Array = terrain.tile_info(q.x, q.y, q.z)
		if wall[0] != "WALL" or wall[1] in ["TREE", "ROOT", "MUSHROOM", "MAGMA", "FIRE"]:
			continue
		var oil: bool = wall[1] == "CONSTRUCTION"
		if outside and (not oil or not (finished or paving)):
			continue
		if not oil and (cave or (not finished and not (flags & EXCAVATED) and wall[2] != "SMOOTH")):
			continue
		var along := at.y if i < 2 else at.x
		var across := at.x if i < 2 else at.y
		var priority := (4 if oil else 2) + int((along + 2 * across + at.z) % 5 == 0)
		var rank := (priority << 24) + jitter
		if rank > best.x or (rank == best.x and seed & (1 << i)):
			best = Vector3i(rank, Kind.OIL if oil else Kind.TORCH, i)
	return best


func preferred(terrain, at: Vector3i, rank: int) -> bool:
	# Only competing sites reachable in two floor steps share a pool of light.
	for step: Vector3i in SIDES:
		var q := at + step
		var other := site(terrain, q)
		if other.x < 0:
			continue
		if other.x > rank:
			return false
		for offset: Vector3i in SIDES:
			if site(terrain, q + offset).x > rank:
				return false
	return true


func place(terrain, batch, at: Vector3i) -> void:
	var choice := site(terrain, at)
	if choice.x <= 0 or not preferred(terrain, at, choice.x):
		return
	var p := Vector3(at.x+.5, at.z, at.y+.5)
	var kind := choice.y
	if choice.z >= 0:
		var wall: Vector3i = SIDES[choice.z]
		var n := Vector3(-wall.x, 0, -wall.y)
		var base := p - n*.5
		var support := at+wall
		var tangent := Vector3i(-wall.y,wall.x,0)
		if terrain.craft and kind==Kind.OIL and posmod(support.x+support.y,3)==0 and (
			terrain.tile_info(support.x+tangent.x,support.y+tangent.y,support.z)[0]=="WALL" and
			terrain.tile_info(support.x-tangent.x,support.y-tangent.y,support.z)[0]=="WALL"):
			base += n*.035
		stains.append(Transform3D(Basis(Vector3.UP.cross(n),n,Vector3.DOWN),base+Vector3.UP*.625))
		batch.put_basis(KEYS[kind], base, Basis(Vector3.UP.cross(n), Vector3.UP, n), 0)
		p = base + (n*.166 + Vector3.UP*.535 if kind == Kind.OIL else n*.193 + Vector3.UP*.562)
		batch.put_basis("wick_oil" if kind == Kind.OIL else "wick_torch",p,
			Basis(Vector3.UP.cross(n),Vector3.UP,n),0)
	else:
		batch.put(KEYS[kind], p, Vector3.ONE, 0, 0, 1, 0, (choice.x & 255) / 64.0)
		p.y += .145 if kind == Kind.CARPET else .32
	sources[p] = [COLORS[kind],kind in [Kind.TORCH,Kind.OIL]]


func add_stains(section: Node3D) -> void:
	for pose in stains:
		var mark := Decal.new()
		mark.texture_albedo = soot
		mark.size = Vector3(.29,.16,.37)
		mark.transform = pose
		mark.normal_fade = .6
		mark.distance_fade_enabled = true
		mark.distance_fade_begin = 7.5
		mark.distance_fade_length = 3
		section.add_child(mark)
