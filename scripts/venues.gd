extends RefCounted

const Fixtures = preload("res://scripts/fixture_catalog.gd")

# Only the display compiler uses these weights. Each DF host votes once.
enum Use { COMMON, DINING, REST, WORK, STORAGE, MEMORIAL }
const GROUPS := {"building_table":Use.DINING,"building_chair":Use.DINING,"building_bed":Use.REST,
	"building_cabinet":Use.REST,"building_workshop":Use.WORK,"building_furnace":Use.WORK,
	"building_box":Use.STORAGE,"building_display_furniture":Use.STORAGE,"building_statue":Use.MEMORIAL,
	"building_slab":Use.MEMORIAL,"building_coffin":Use.MEMORIAL}
var fixtures := {}
var hosts := {}
var cache := {}
var blocked := {}
var generation := 0
var world: WeakRef
var possible := {}
var floors := {}
var related := {}
var partitions := {}
var anchors := {}
const SIDES := [Vector3i.LEFT,Vector3i.RIGHT,Vector3i.UP,Vector3i.DOWN]
const NEUTRAL := Vector4i(Use.COMMON,0,0,0)


func replace(objects: Dictionary, details: Dictionary, map) -> void:
	world = weakref(map)
	possible.clear()
	floors.clear()
	related.clear()
	partitions.clear()
	anchors.clear()
	fixtures = {}
	hosts = {}
	blocked.clear()
	cache.clear()
	generation += 1
	for p: Vector3i in details:
		if not map.known(p) or details[p][1]<=0:
			continue
		var kind: String = objects[p]
		hosts[p] = details[p][0]
		if GROUPS.has(kind):
			fixtures[p] = GROUPS[kind]
			floors[p.z] = true
			for dy in range(-1,2):
				for dx in range(-1,2):
					possible[Vector3i((p.x>>2)+dx,(p.y>>2)+dy,p.z)] = true
		if kind in Fixtures.PARTITIONS:
			partitions[p] = true
			# Full hinge quadrant, expanded past both leaf faces. Also
			# exclude the ladder and the space swept by the viewer capsule.
			var half := Vector3(.62,.55,.62)
			if kind=="building_door":
				var across: bool = map.tile_info(p.x,p.y-1,p.z)[0]=="WALL" and map.tile_info(p.x,p.y+1,p.z)[0]=="WALL"
				half = Vector3(.94,.46,.52) if across else Vector3(.52,.46,.94)
			var center := Vector3(p.x+.5,p.z+.39,p.y+.5)
			blocked[p] = AABB(center-half,half*2.)


func invalidate(block: Vector3i) -> void:
	for sector in related.get(block,{}):
		cache.erase(sector)
		anchors.erase(sector)
	related.erase(block)
	for y in range(-1,5):
		for x in range(-1,5):
			var sector := Vector3i(block.x*4+x,block.y*4+y,block.z)
			cache.erase(sector)
			anchors.erase(sector)


func weights(at: Vector3i) -> Vector4i:
	var sector := Vector3i(at.x>>2,at.y>>2,at.z)
	if not floors.has(at.z) or not world or not world.get_ref():
		return NEUTRAL
	var places: Dictionary = cache.get_or_add(sector,{})
	if places.has(at):
		return places[at]
	var map = world.get_ref()
	var start := at
	if not walkable(map,start):
		places[at] = NEUTRAL
		for d in SIDES:
			var q: Vector3i = at+d
			if walkable(map,q):
				var vote := weights(q)
				if vote.y>places[at].y:
					places[at] = vote
		return places[at]
	# Walls and apertures partition the vote even when two rooms share
	# one page. Cache every cell of this component inside the sector.
	var outside := bool(map.get_cell(at.x,at.y,at.z)&(1<<20))
	if outside and not possible.has(sector):
		return NEUTRAL
	var top := Vector3i(sector.x*4-4,sector.y*4-4,at.z)
	var visited := {start:true}
	var queue := [start]
	var cursor := 0
	var seen := {}
	var sum := PackedInt32Array([0,0,0,0,0,0])
	var lo := at
	var hi := at
	var first_fixture := {}
	while cursor<queue.size():
		var p: Vector3i = queue[cursor]
		cursor += 1
		if fixtures.has(p) and not seen.has(hosts[p]):
			seen[hosts[p]] = true
			var use: int = fixtures[p]
			sum[use] += 1
			if not first_fixture.has(use) or p<first_fixture[use]:
				first_fixture[use] = p
		lo = lo.min(p)
		hi = hi.max(p)
		for d in SIDES:
			var n: Vector3i = p+d
			if visited.has(n) or (outside and (n.x<top.x or n.x>=top.x+12 or n.y<top.y or n.y>=top.y+12)):
				continue
			visited[n] = true
			if walkable(map,n) and bool(map.get_cell(n.x,n.y,n.z)&(1<<20))==outside:
				queue.append(n)
	var best := Use.COMMON
	for i in range(1,sum.size()):
		if sum[i]>sum[best]:
			best = i as Use
	var result := Vector4i(best,sum[best],int(hi.x-lo.x<hi.y-lo.y),seen.size())
	var sectors := {}
	var blocks := {}
	for p: Vector3i in queue:
		var owner := Vector3i(p.x>>2,p.y>>2,p.z)
		if outside and owner!=sector:
			continue
		sectors[owner] = true
		cache.get_or_add(owner,{})[p] = result
		if first_fixture.has(best):
			anchors.get_or_add(owner,{})[p] = first_fixture[best]
	for p: Vector3i in visited:
		blocks[Vector3i(p.x>>4,p.y>>4,p.z)] = true
	for block in blocks:
		var affected: Dictionary = related.get_or_add(block,{})
		affected.merge(sectors)
	return result


func walkable(map, p: Vector3i) -> bool:
	if partitions.has(p) or not map.known(p):
		return false
	return map.tile_info(p.x,p.y,p.z)[0] not in ["WALL","EMPTY","ENDLESS_PIT",""]


func suite(at: Vector3i) -> Variant:
	if not hosts.has(at) or weights(at).x==Use.COMMON:
		return null
	return anchors.get(Vector3i(at.x>>2,at.y>>2,at.z),{}).get(at)


func formal(at: Vector3i) -> bool:
	return weights(at).x in [Use.DINING,Use.MEMORIAL]


func period(at: Vector3i, side: int) -> int:
	var area := weights(at)
	if area.x==Use.COMMON:
		return 4
	return 5 if area.x==Use.REST else (4 if area.z==side%2 else 3)


func overlap(center: Vector3, basis: Basis, r: Vector3, box: AABB) -> bool:
	var d := box.get_center()-center
	var h := box.size*.5
	if absf(d.y)>r.y+h.y:
		return false
	for axis: Vector3 in [Vector3.RIGHT,Vector3.BACK,basis.x,basis.z]:
		if absf(d.dot(axis))>axis.abs().dot(h)+r.x*absf(axis.dot(basis.x))+r.z*absf(axis.dot(basis.z)):
			return false
	return true


func mount(map, at: Vector3i, side: Vector3i) -> bool:
	var normal := Vector3(-side.x,0,-side.y)
	var base := Vector3(at.x+.5,at.z+.48,at.y+.5)
	var center := base-normal*.374
	var basis := Basis(Vector3.UP.cross(normal),Vector3.UP,normal)
	var half := Vector3(.119,.19,.123)
	for y in range(-1,2):
		for x in range(-1,2):
			var near := at+Vector3i(x,y,0)
			if blocked.has(near) and overlap(center,basis,half,blocked[near]):
				return false
			if near!=at+side and map.tile_info(near.x,near.y,near.z)[0].begins_with("STAIR") and abs(x)+abs(y)<2:
				return false
	var page := Vector3i(at.x>>3,at.y>>3,at.z)
	for shape: AABB in map.fittings.get(page,[]):
		if overlap(center,basis,half,shape.grow(.018)):
			return false
	return true
