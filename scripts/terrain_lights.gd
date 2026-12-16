extends RefCounted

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
# Cache only for the duration of a section build. Values are rank, kind
# and the direction from the walking surface towards the supporting wall.
var installed := 0
var sites := {}
var candidates := []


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
	var finished: bool = info[1] == "CONSTRUCTION" or info[2] in ["SMOOTH", "TRACK"]
	# Outdoor lamps require paving or a finished floor. An ordinary path
	# remains walkable for the two-step competition between nearby mounts.
	if outside and not (finished or paving):
		return Vector3i.ZERO
	var flags: int = terrain.material_word(at.x, at.y, at.z)
	var cave := bool(flags & CAVERN) or (bool(code & MOSS) and not (flags & EXCAVATED))
	# Rank competing mounts in world space, including across page edges.
	var site_hash := (at.x * 73856093 ^ at.y * 19349663 ^ at.z * 83492791) & 0xffffffff
	site_hash = (site_hash ^ (site_hash >> 16)) * 0x45d9f3b
	var jitter := site_hash & 0xffffff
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
		if outside and not oil:
			continue
		if not oil and (cave or (not finished and not (flags & EXCAVATED) and wall[2] != "SMOOTH")):
			continue
		var along := at.y if i < 2 else at.x
		var across := at.x if i < 2 else at.y
		if not terrain.venues.mount(terrain,at,SIDES[i]):
			continue
		var rhythm: int = terrain.venues.period(at,i)
		var rest: bool = terrain.venues.weights(at).x==terrain.venues.Use.REST
		var priority := (4 if oil else 2)+int(posmod(along+2*across+at.z,rhythm)==0)
		if rest:
			if posmod(along+2*across+at.z,rhythm)!=0:
				continue
			priority -= 1
		var rank := (priority << 24) + jitter
		if rank > best.x or (rank == best.x and site_hash & (1 << i)):
			best = Vector3i(rank, Kind.OIL if oil else Kind.TORCH, i)
	return best


func preferred(terrain, at: Vector3i, rank: int) -> bool:
	# Thin nearby mounts only along reachable floor steps.
	for step: Vector3i in SIDES:
		var q := at + step
		var other := site(terrain, q)
		if other.x < 0:
			continue
		if other.x>rank or (other.x==rank and q<at):
			return false
		for offset: Vector3i in SIDES:
			var rival := site(terrain,q+offset)
			if rival.x>rank or (rival.x==rank and q+offset<at):
				return false
	return true


func place(terrain, at: Vector3i) -> void:
	var choice := site(terrain, at)
	if choice.x <= 0 or not preferred(terrain, at, choice.x):
		return
	candidates.append([choice.x,at,choice,terrain])


func assemble(batch) -> void:
	candidates.sort_custom(func(a,b): return a[1]<b[1] if a[0]==b[0] else a[0]>b[0])
	for row in candidates:
		if installed>=24:
			break
		installed += 1
		install(row[3],batch,row[1],row[2])
	candidates.clear()


func install(terrain,batch,at: Vector3i,choice: Vector3i) -> void:
	var p := Vector3(at.x+.5, at.z, at.y+.5)
	var kind := choice.y
	if choice.z >= 0:
		var wall: Vector3i = SIDES[choice.z]
		var n := Vector3(-wall.x, 0, -wall.y)
		var base := p - n*.5
		var support := at+wall
		var tangent := Vector3i(-wall.y,wall.x,0)
		if terrain.craft and kind==Kind.OIL and posmod(support.x+support.y,terrain.venues.period(at,choice.z))==0 and (
			terrain.tile_info(support.x+tangent.x,support.y+tangent.y,support.z)[0]=="WALL" and
			terrain.tile_info(support.x-tangent.x,support.y-tangent.y,support.z)[0]=="WALL"):
			base += n*.035
		batch.put_basis(KEYS[kind], base, Basis(Vector3.UP.cross(n), Vector3.UP, n), 0)
	else:
		batch.put(KEYS[kind], p, Vector3.ONE, 0, 0, 1, 0, (choice.x & 255) / 64.0)
