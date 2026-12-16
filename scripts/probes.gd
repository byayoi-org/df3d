extends RefCounted

const Fixtures = preload("res://scripts/fixture_catalog.gd")

# DF tiles, not the signed values used to extract the smooth mesh.
const SIDE_BITS := 6
const AREA_BITS := SIDE_BITS*2
const SIDE := 1<<SIDE_BITS
const AREA := 1<<AREA_BITS
const LEVELS := 3
const CELLS := AREA*LEVELS
const SLAB := 1
const CLOSED := 2
const LEAVES := 4
const WINDOW := 8
const RAMP := 16
# Bits 5-6 are reserved for rotating a density brush.
const TRUNK := 128
const BOULDER := 256
const PEBBLES := 512
const Ramps = preload("res://scripts/ramps.gd")
const RAMP_CORNERS := 10
const DENSITY := RAMP | BOULDER | PEBBLES
const PARTIAL := WINDOW | DENSITY | TRUNK
var density_samples := {}
var shadow_columns := {}
var apertures := {}
var openings := PackedVector3Array()
const M = preload("res://scripts/brushes.gd").Mat
var base := PackedByteArray()
var surface := PackedVector3Array()
const BOUNCES := 8
var propagation: Array[PackedVector3Array] = []
var bounce := PackedVector3Array()
var old_occupancy := PackedInt32Array()
var old_surface := PackedVector3Array()
var old_openings := PackedVector3Array()
var last_invalidation := 0
var moved := true
var tint := {}
var overhead := {}
var unexplored
var refresh := false
const STEPS := [1,-1,SIDE,-SIDE,AREA,-AREA]
var origin := Vector3i(-10000,-10000,-10000)
var texture: ImageTexture
var field := PackedByteArray()
var occupancy := PackedInt32Array()
var sources := PackedByteArray()
# Byte fields remain readable by diagnostics. Transport and GPU storage are HDR.
var injected := PackedVector3Array()
var direct := PackedVector3Array()
var paths := {}
var direct_shares := {}
var aperture_map: Texture2DArray
var accent := []
var accent_serial := 0
var hdr := PackedFloat32Array()
var first_leg := PackedFloat32Array()
var connectivity := PackedByteArray()
var residual: ImageTexture
var materials := []
var roof:MultiMeshInstance3D
var roof_min_y := INF
var object_hash := 0
var light_hash := 0
var dirty := true
var remaining := 0
var frontier := PackedInt32Array()
var depth_ready := PackedByteArray()
var generation := 0
var immersive := false
var below_cut := false
var filtered := true
var links: ImageTexture
var surfaces: ImageTexture
var transport := PackedByteArray() # R = open half-rays, GBA = incoming light direction
var half_rays := {}
var panes := {}
var opening: Array[Image]
var areas: Dictionary
var door_shadows: MultiMeshInstance3D
var lamp_color := preload("res://scripts/terrain_lights.gd").FIRE
const FIRE_RANGE := 4.8
const GLOW_RANGE := 3.6
const Photometry = preload("res://scripts/lamp_table.gd")
var lamp_power := Photometry.FIRE_POWER
const DIRECTIONS := [Vector3.RIGHT,Vector3.LEFT,Vector3.BACK,Vector3.FORWARD,Vector3.UP,Vector3.DOWN]
const VALID := 64
const CLEAR_PATCH := 128


func initialize(parent:Node3D, shaders:Array) -> void:
	materials=shaders
	roof=MultiMeshInstance3D.new()
	roof.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	parent.add_child(roof)
	door_shadows = MultiMeshInstance3D.new()
	door_shadows.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	parent.add_child(door_shadows)
	roof.visible=false


func local_index(p:Vector3i) -> int:
	var q := p-origin
	if q.x<0 or q.y<0 or q.z<0 or q.x>=SIDE or q.y>=LEVELS or q.z>=SIDE:
		return -1
	return q.x + q.z*SIDE + q.y*AREA


func blocked(p:Vector3i) -> bool:
	var i := local_index(p)
	return i>=0 and not occupancy.is_empty() and (occupancy[i]&CLOSED)!=0


func under_visible_roof(cell: Vector3i, upper: int) -> bool:
	var i := local_index(cell)
	if i < 0 or cell.y != origin.y + 1 or occupancy[i] & CLOSED or base[i*4+3] != 0:
		return false
	# The sky channel includes slabs above the cut. Only displayed ones
	# can shade the current room when the viewer hides those upper floors.
	for z in range(cell.y + 1, upper + 1):
		if obstruction(Vector3i(cell.x, z, cell.z)) & SLAB:
			return true
	return false


func accepts_lamp(p:Vector3) -> bool:
	var cell:=Vector3i(p.floor())
	var i:=local_index(cell)
	if i<0 or occupancy.is_empty() or occupancy[i]&CLOSED:
		return false
	return not detail_blocked(occupancy[i],p-Vector3(cell))


func aperture(mask:int) -> Vector3:
	var key:=mask if mask&TRUNK else mask&~SLAB
	if apertures.has(key):
		return apertures[key]
	var result:=Vector3.ZERO
	for axis in 3:
		for u in 8:
			for v in 8:
				# Rays skimming in front of or behind the frame belong to the adjacent air.
				if mask&WINDOW and (mask>>16) not in [3,4] and ((axis==0 and not mask&32 and v in [0,7]) or (axis==1 and (v if mask&32 else u) in [0,7]) or (axis==2 and mask&32 and u in [0,7])):
					continue
				var ray:=Vector3.ZERO
				ray[(axis+1)%3]=(u+.5)/8
				ray[(axis+2)%3]=(v+.5)/8
				var clear_path:=true
				for t in 8:
					ray[axis]=(t+.5)/8
					if detail_blocked(mask,ray):
						clear_path=false
						break
				result[axis]+=float(clear_path)/64.
	if mask&WINDOW:
		var family := mask>>16
		var axis := 1 if family in [3,4] else (0 if mask&32 else 2)
		var panel: String = preload("res://scripts/brushes.gd").PANELS[family]
		result[axis] = areas[panel]
	apertures[key]=Vector3(sqrt(result.x),sqrt(result.y),sqrt(result.z))
	return apertures[key]


func clear() -> void:
	dirty=true
	origin=Vector3i(-10000,-10000,-10000)
	remaining=0
	refresh=false
	moved=true
	roof_min_y=INF
	object_hash=0
	light_hash=0
	unexplored=null
	for samples in [frontier,sources,field,base,surface,openings,occupancy,old_occupancy,old_surface,old_openings,
			injected,direct,bounce,hdr,first_leg,connectivity,transport,depth_ready]:
		samples.clear()
	for cache in [paths,direct_shares,overhead,panes]:
		cache.clear()
	propagation.clear()
	accent.clear()
	accent_serial+=1
	for material: ShaderMaterial in materials:
		material.set_shader_parameter("use_probes",false)
		for parameter in ["probes","probe_links","probe_surfaces"]:
			material.set_shader_parameter(parameter,null)
	texture=null
	links=null
	surfaces=null
	residual=null
	if roof:
		for caster: MultiMeshInstance3D in [roof,door_shadows]:
			caster.visible=false
			caster.multimesh=null


func detail_blocked(mask:int,point:Vector3) -> bool:
	if mask&TRUNK:
		# A centered approximation for probe rays through a partial tile.
		var radius := .24 + (.16 * maxf(0.,1.-point.y*2.) if mask&SLAB else 0.)
		return Vector2(point.x-.5,point.z-.5).length_squared() < radius*radius
	if mask&RAMP and mask >> RAMP_CORNERS:
		return point.y <= Ramps.height(mask >> RAMP_CORNERS, point)
	var x:=clampi(floori(point.x*8),0,7)
	var y:=clampi(floori(point.y*8),0,7)
	var z:=clampi(floori(point.z*8),0,7)
	if mask&WINDOW:
		var u := point.z if mask&32 else point.x
		var depth := absf((point.x if mask&32 else point.z)-.5)
		var h := point.y/(preload("res://scripts/buildings.gd").MAX_HEIGHT if mask&64 else 1.)
		var family := mask>>16
		if family in [3,4]:
			h = point.z
			u = point.x
			depth = absf(point.y-.04)
		if depth>=(.04 if family in [1,2,3,4] else .15 if mask&64 else .36) or h>1.:
			return false
		if mask&32:
			u = 1.-u
		return opening[family].get_pixel(clampi(int(256*u),0,255),clampi(int(256*h),0,255)).r<.5
	if mask&DENSITY:
		var turn:=(mask>>5)&3
		var col:int=[x,7-z,7-x,z][turn]
		var row:int=[z,x,7-z,7-x][turn]
		return density_samples[mask&DENSITY][col+8*y+64*row]>=128
	return false


func obstruction(cell: Vector3i) -> int:
	var index := local_index(cell)
	if index >= 0:
		return occupancy[index]
	if unexplored and unexplored.contains(cell.x, cell.z, cell.y):
		return CLOSED | SLAB
	return overhead.get(cell, 0)


func clear_line(a:Vector3,b:Vector3) -> bool:
	return transmission(a,b)!=Vector3.ZERO


func transmission(a: Vector3,b: Vector3) -> Vector3:
	var throughput := Vector3.ONE
	# Traverse plane crossings in order, including the higher cell's bottom slab.
	var cell := Vector3i(a.floor())
	var end := Vector3i(b.floor())
	var ray := b-a
	var direction := Vector3i(ray.sign())
	var step_size := Vector3(INF,INF,INF)
	var next := Vector3(INF,INF,INF)
	for axis in 3:
		if cell[axis]!=end[axis]:
			step_size[axis]=absf(1.0/ray[axis])
			next[axis]=(cell[axis]+int(direction[axis]>0)-a[axis])/ray[axis]
	# A ray may start and end in the air on opposite sides of the same stone.
	var entry := 0.0
	while true:
		var mask := obstruction(cell)
		if mask&CLOSED:
			return Vector3.ZERO
		var axis := next.min_axis_index()
		if mask&WINDOW:
			var index := local_index(cell)
			var normal := 0 if mask&32 else 2
			var crossing := (float(cell[normal])+.5-a[normal])/ray[normal] if absf(ray[normal])>.00001 else INF
			if panes.has(index) and crossing>=entry and crossing<minf(1.,next[axis]):
				var pane: Color = panes[index]
				throughput *= Vector3.ONE*.82*.7+Vector3(pane.r,pane.g,pane.b)*.3
		if mask&PARTIAL:
			var leave := minf(1.0,next[axis])
			if entry == 0.0 and detail_blocked(mask,a-Vector3(cell)):
				return Vector3.ZERO
			var ticks := maxi(1,ceili((leave-entry)*ray.length()*16))
			for k in ticks:
				var hit := a+ray*lerpf(entry,leave,(k+.5)/ticks)
				if detail_blocked(mask,hit-Vector3(cell)):
					return Vector3.ZERO
		if cell == end:
			break
		var prev := cell
		entry=next[axis]
		cell[axis]+=direction[axis]
		next[axis]=INF if cell[axis]==end[axis] else next[axis]+step_size[axis]
		if axis==1:
			var upper := prev if direction.y<0 else cell
			var ceiling := obstruction(upper)
			if ceiling&SLAB:
				return Vector3.ZERO
	return throughput


func update(terrain,entities,focus:Vector3,level:int,lights:Array,immersion:bool) -> void:
	prepare(terrain,entities,focus,level,immersion)
	illuminate(lights)


# Carry all bounce depths across an eight-tile pan. The fringe on both
# sides is dirty because a neighbour can have entered or left the grid.
func scroll(delta:Vector3i) -> bool:
	if sources.is_empty() or delta.y or maxi(absi(delta.x),absi(delta.z))>=(SIDE>>1):
		return false
	var offset:=delta.x+SIDE*delta.z
	frontier.clear()
	var direction:=1 if offset>0 else -1
	for i in range(0 if offset>0 else CELLS-1,CELLS if offset>0 else -1,direction):
		var x:=i%SIDE
		var z:=((i%AREA)>>SIDE_BITS)
		if x+delta.x<0 or x+delta.x>=SIDE or z+delta.z<0 or z+delta.z>=SIDE:
			old_occupancy[i]=-1
			depth_ready[i]=BOUNCES
			transport.encode_u32(4*i,0)
			continue
		var j:=i+offset
		old_occupancy[i]=-1 if x==0 or x==SIDE-1 or z==0 or z==SIDE-1 else old_occupancy[j]
		old_surface[i]=old_surface[j]
		old_openings[i]=old_openings[j]
		sources.encode_u32(i*4,sources.decode_u32(j*4))
		depth_ready[i]=depth_ready[j]
		if depth_ready[i]<BOUNCES:
			frontier.append(i)
		injected[i]=injected[j]
		direct[i]=direct[j]
		transport.encode_u32(i*4,transport.decode_u32(j*4))
		for layer in propagation:
			layer[i]=layer[j]
		field.encode_u32(i*4,field.decode_u32(j*4))
		for k in 4:
			hdr[i*4+k]=hdr[j*4+k]
	return true


func prepare(terrain, entities, focus:Vector3, level:int, immersion:bool) -> void:
	aperture_map = terrain.brushes.aperture
	opening = terrain.brushes.opening
	areas = terrain.brushes.open_area
	var start := Vector3i(floori(focus.x/8)*8-32,level-1,floori(focus.z/8)*8-32)
	var signature := hash([entities.geometry_revision,terrain.canopy,terrain.upper,terrain.materials.revision,terrain.lower,filtered])
	var delta:=start-origin
	moved=start!=origin
	dirty=dirty or moved or signature!=object_hash or immersive!=immersion
	origin=start
	immersive=immersion
	below_cut=level < terrain.upper
	unexplored = terrain.unexplored
	if unexplored.immersive != immersion:
		unexplored.update_visibility(terrain.lower, terrain.upper, immersion)
	roof.visible=true
	object_hash=signature
	for key:Vector3i in terrain.changes:
		if overlaps(key):
			dirty=true
			break
	terrain.changes.clear()
	if dirty:
		old_occupancy=occupancy.duplicate()
		old_surface=surface.duplicate()
		old_openings=openings.duplicate()
		if moved and scroll(delta):
			moved=false
		rebuild(terrain,entities)
		refresh=true
		dirty=false


func overlaps(key:Vector3i) -> bool:
	var x := key.x*16-origin.x
	var z := key.y*16-origin.z
	return key.z>=origin.y and x>=-15 and z>=-15 and x<SIDE and z<SIDE


func reflectance(terrain, key:Vector3i, index:int, code:int) -> Vector3:
	var raw:Dictionary=terrain.material_at(key.x*16+(index&15),key.y*16+(index>>4),key.z)
	if not raw.is_empty():
		return terrain.Materials.diffuse(raw)
	var style:int=terrain.tile(null,key.x*16+(index&15),key.y*16+(index>>4),key.z,code)
	var form := style & 15
	if form in [terrain.STEM,terrain.FORK,terrain.BRANCH] or form >= terrain.Trees.CAP_WALL:
		var pigment: Vector4 = terrain.trees.palette[(style >> 8) & 127]
		var color := Color(pigment.x, pigment.y, pigment.z).srgb_to_linear()
		return Vector3(color.r, color.g, color.b) * .72
	var mat := (style>>16)&31 if style else M.MASONRY
	if tint.has(mat):
		return tint[mat]
	return terrain.brushes.assets.diffuse.get(mat,Vector3(.2,.18,.16))


func shade_rock(cap: PackedInt32Array, shell: PackedInt32Array) -> void:
	# Only expand the local three levels into probes. Higher layers need
	# one bit per column for skylight, and already cast their own shadows.
	if unexplored.bounds.is_empty():
		return
	var shade := Image.create_empty(SIDE, SIDE, false, Image.FORMAT_L8)
	var area := Rect2i(origin.x, origin.z, SIDE, SIDE)
	for z: int in unexplored.bounds:
		var h := z - origin.y
		if h < 0:
			continue
		for box: AABB in unexplored.bounds[z]:
			var patch := Rect2i(Rect2(box.position.x, box.position.z, box.size.x, box.size.z)).intersection(area)
			if not patch.has_area():
				continue
			patch.position -= area.position
			if h >= LEVELS:
				shade.fill_rect(patch, Color.WHITE)
				continue
			for y in range(patch.position.y, patch.end.y):
				for x in range(patch.position.x, patch.end.x):
					var i := x + y * SIDE + h * AREA
					occupancy[i] = CLOSED | SLAB
					surface[i] = Vector3.ZERO
					shell.append(i)
	var pixels := shade.get_data()
	for i in AREA:
		if pixels[i]:
			cap[i] = LEVELS


# Cache the occupied runs once per orientation, even when hundreds of
# pebble tiles are above the current cut.
func columns(mask: int) -> Array:
	if shadow_columns.has(mask):
		return shadow_columns[mask]
	var result := []
	for z in 8:
		for x in 8:
			var lo := -1
			for y in 9:
				var solid := y < 8 and detail_blocked(mask,Vector3(x+.5,y+.5,z+.5)/8)
				if solid and lo < 0:
					lo = y
				elif not solid and lo >= 0:
					var extent := Vector3(1,y-lo,1)/8
					var midpoint := Vector3(x+.5,(lo+y)*.5,z+.5)/8
					result.append(Transform3D(Basis.from_scale(extent),midpoint))
					lo = -1
	shadow_columns[mask] = result
	return result


# Bits follow STEPS. Two opposing half-rays must agree before samples can
# exchange light. A slab blocks the lower path only, including a shut hatch.
func passage(mask: int) -> int:
	if mask & CLOSED:
		return 0
	if mask&WINDOW:
		if (mask>>16) in [3,4]:
			return VALID | (31 if mask&SLAB else 63)
		# Window bars are evaluated at the crossing, not at cell centre.
		return VALID | (3 if mask&32 else 12)
	if not mask & PARTIAL:
		return VALID | (31 if mask & SLAB else 63)
	# The probe centre is inside the trunk. Air runs vertically along the
	# bark, but cannot pass through the trunk or the slab at its root.
	if mask & TRUNK and not mask & (WINDOW | DENSITY):
		return VALID | (1 << 4) | (0 if mask & SLAB else (1 << 5))
	if half_rays.has(mask):
		return half_rays[mask]
	var bits := VALID
	var center := Vector3(.5,.5,.5)
	# Sample the air above a ramp or boulder, not its buried centre.
	if mask & DENSITY:
		center.y = .78
	for side in 6:
		if side == 5 and mask & SLAB:
			continue
		var end: Vector3 = center + DIRECTIONS[side]*.5
		if side == 4 or side == 5:
			end.y = 1.0 if side == 4 else 0.0
		var free := true
		for sample_index in 8:
			if detail_blocked(mask, center.lerp(end, (sample_index+.5)/8.0)):
				free = false
				break
		if free:
			bits |= 1 << side
	half_rays[mask] = bits
	return bits


func connected(i: int, side: int) -> bool:
	var j := neighbour(i, STEPS[side])
	if j < 0 or (transport[4*j] & (1 << (side^1))) == 0:
		return false
	# Bark receives diffuse light from the air beside it. Keep the centre
	# closed as a source so the opposite face cannot light its neighbour.
	var bark := side < 4 and (occupancy[i] & (PARTIAL | CLOSED)) == TRUNK
	return bark or (transport[4*i] & (1 << side)) != 0


func rebuild(terrain,entities) -> void:
	if density_samples.is_empty():
		density_samples[RAMP]=terrain.brushes.voxels.ramp.cells
		density_samples[BOULDER]=terrain.surface.stones.fields[terrain.Stone.BOULDER]
		density_samples[PEBBLES]=terrain.surface.stones.fields[terrain.Stone.PEBBLES]
	occupancy.resize(CELLS)
	occupancy.fill(0)
	surface.resize(CELLS)
	surface.fill(Vector3.ZERO)
	base.resize(CELLS*4)
	base.fill(0)
	overhead.clear()
	var cap := PackedInt32Array()
	cap.resize(AREA)
	cap.fill(-1)
	var blockers := {}
	for key:Vector3i in terrain.blocks:
		if not overlaps(key):
			continue
		var cells:PackedInt32Array=terrain.blocks[key]
		for i in 256:
			var id := cells[i]&65535
			if not id or id>=terrain.brushes.tiles.size():
				continue
			var x := key.x*16+(i&15)-origin.x
			var z := key.y*16+(i>>4)-origin.z
			if x<0 or z<0 or x>=SIDE or z>=SIDE:
				continue
			var info:Array=terrain.brushes.tiles[id]
			var h := key.z-origin.y
			if info[0] in terrain.OPEN_SHAPES:
				# Treads intercept overhead sky. Leave the shaft open to
				# lamp light and diffuse transport between storeys.
				if info[0] == "STAIR_DOWN" or info[0] == "STAIR_UPDOWN":
					var column := x + z * SIDE
					cap[column] = maxi(cap[column], h)
				continue
			var mask := SLAB
			if not terrain.canopy and info[1] == "MUSHROOM":
				continue
			if info[1] in ["TREE","ROOT"]:
				mask=LEAVES
				if not terrain.canopy and info[0] in ["BRANCH","TWIG"] and not terrain.tree_form(origin.x+x,origin.z+z,key.z,info[0]):
					continue
				if info[0]=="WALL":
					var form:int=terrain.tree_form(origin.x+x,origin.z+z,key.z,info[0])
					if (form&15)==terrain.STEM:
						mask=TRUNK | (SLAB if form&terrain.GROUND else 0)
			elif info[0]=="WALL":
				mask|=CLOSED
			elif Ramps.built(info):
				var corners: int = terrain.ramp_profile(origin.x+x, origin.z+z, key.z) & Ramps.HIGH
				if corners:
					mask |= RAMP | (corners << RAMP_CORNERS)
			elif info[0]=="RAMP":
				mask|=RAMP|(terrain.climb(origin.x+x,origin.z+z,key.z)<<5)
			elif info[0] in ["BOULDER","PEBBLES"]:
				var entry: int = terrain.tile(null,origin.x+x,origin.z+z,key.z,cells[i])
				var turn := (entry >> 4) & 3
				mask |= (BOULDER if (entry & 15) == terrain.Stone.BOULDER else PEBBLES) | (turn << 5)
			elif info[0]=="FORTIFICATION":
				mask|=WINDOW|(5<<16)
			var index := x+z*SIDE+h*AREA
			if h<LEVELS:
				occupancy[index]=mask
				if mask&(SLAB|CLOSED):
					surface[index]=reflectance(terrain,key,i,cells[i])
			if h>=2 or key.z>terrain.upper:
				blockers[origin+Vector3i(x,h,z)]=mask
	var doors := []
	panes.clear()
	accent.clear()
	accent_serial += 1
	for p:Vector3i in entities.details:
		var pos := Vector3i(p.x,p.z,p.y)
		var q := pos-origin
		if q.y<0 or q.x<0 or q.z<0 or q.x>=SIDE or q.z>=SIDE:
			continue
		var details:Array=entities.details[p]
		var kind: String = entities.fixture_at(p)
		if kind.is_empty():
			continue
		var mask := 0
		var i := local_index(pos)
		if i>=0 and kind in Fixtures.ACCENTS:
			var vertical := kind=="building_hatch"
			var across: bool = Fixtures.across(terrain,p)
			var axis := Vector3.UP if vertical else (Vector3.RIGHT if across else Vector3.BACK)
			var center := Vector3(pos)+Vector3(.5,.07 if vertical else .44,.5)
			for side in [-1,1]:
				var location: Vector3 = center+axis*(side*.62)
				accent.append([location,2+side,0])
		if kind=="building_hatch" and (details[2]&16)==0:
			# An open hatch must not erase a real, unbroken supporting slab.
			continue
		if kind=="building_door" and (details[2]&16)==0:
			continue
		var panel := preload("res://scripts/brushes.gd").PANELS.find(kind)
		if panel>0:
			var across: bool = panel<3 and Fixtures.across(terrain,p)
			mask = WINDOW | 64 | (32 if across else 0) | (panel<<16)
		elif kind in Fixtures.WALL_OPENINGS:
			var rotated: bool = Fixtures.across(terrain,p)
			if kind in Fixtures.GLASS:
				mask = WINDOW | 64 | (32 if rotated else 0) | (Fixtures.panel(kind)<<16)
				if i>=0:
					panes[i] = Fixtures.pigment(entities,details[0])
			else:
				mask = CLOSED
				# The display leaf can fade as a visitor walks through. Keep its
				# optical closure independent of the camera and visual animation.
				if i >= 0 and p.z >= terrain.lower and p.z <= terrain.upper:
					var size := Vector3(.12,1,1) if rotated else Vector3(1,1,.12)
					doors.append(Transform3D(Basis.from_scale(size),Vector3(pos)+Vector3(.5,.5,.5)))
		elif kind in ["building_support","building_statue"]:
			mask=CLOSED
		elif kind=="building_bridge" and details[2]&1:
			mask=CLOSED
		elif kind in ["building_hatch","building_bridge"]:
			mask=SLAB
			if i >= 0 and p.z >= terrain.lower and p.z <= terrain.upper and not (occupancy[i] & SLAB):
				doors.append(Transform3D(Basis.from_scale(Vector3(1,.06,1)),Vector3(pos)+Vector3(.5,-.03,.5)))
		elif kind in ["building_workshop","building_furnace"]:
			mask=LEAVES
		if i>=0:
			occupancy[i]|=mask
			if mask&(CLOSED|SLAB):
				var id: int = details[0]
				var data: PackedByteArray = entities.object_rows[id]
				var finish: Dictionary = entities.resolve_parts(data,entities.products.parts.get(id,[]),kind)
				var raw: Dictionary = terrain.materials.entries.get(finish.host,{})
				var stone := kind=="building_statue" or data.decode_s16(14)==0
				surface[i] = terrain.Materials.diffuse(raw,finish.craft) if raw else terrain.brushes.assets.diffuse[M.MASONRY if stone else M.WOOD]
		if (q.y>=2 or pos.y>terrain.upper) and mask:
			blockers[pos]=blockers.get(pos,0)|mask
	door_shadows.multimesh = shadow_boxes(doors)
	door_shadows.visible = filtered and not doors.is_empty()
	var shell := PackedInt32Array()
	shade_rock(cap,shell)
	transport.resize(CELLS*4)
	openings.resize(CELLS)
	openings.fill(Vector3.ONE)
	for i in CELLS:
		transport[4*i] = passage(occupancy[i])
		if occupancy[i]&PARTIAL:
			openings[i]=aperture(occupancy[i])
	var poses := []
	roof_min_y=INF
	for pos:Vector3i in blockers:
		var mask:int=blockers[pos]
		var q := pos-origin
		if q.y>=LEVELS:
			overhead[pos]=mask
		if mask&SLAB:
			var j := q.x+q.z*SIDE
			cap[j]=maxi(cap[j],q.y)
		# Visible storeys have their own meshes, even when the camera is far below the cut.
		if pos.y <= terrain.upper:
			continue
		if mask&TRUNK:
			var center:=Vector3(pos)+Vector3(.5,.5,.5)
			roof_min_y=minf(roof_min_y,center.y)
			poses.append(Transform3D(Basis.from_scale(Vector3(.48,1,.48)),center))
		if mask&(WINDOW|DENSITY):
			for column: Transform3D in columns(mask):
				poses.append(column.translated(Vector3(pos)))
		if mask&(SLAB|CLOSED):
			var height := 1.0 if mask&CLOSED else 0.0
			var thickness := .24 if mask&SLAB else 0.0
			var scale_y := height+thickness
			var center := Vector3(pos)+Vector3(.5,(height-thickness)*.5,.5)
			roof_min_y=minf(roof_min_y,center.y)
			poses.append(Transform3D(Basis.from_scale(Vector3(1,scale_y,1)),center))
	for i in range(AREA,CELLS):
		if occupancy[i]&SLAB:
			cap[i%AREA]=maxi(cap[i%AREA],(i>>AREA_BITS))
	for i in CELLS:
		if occupancy[i]&CLOSED:
			continue
		var local := Vector3i(origin.x+i%SIDE,origin.z+((i%AREA)>>SIDE_BITS),origin.y+(i>>AREA_BITS))
		if not terrain.known(local):
			occupancy[i] |= CLOSED | SLAB
			transport[4*i] = 0
			continue
		if cap[i%AREA]<=(i>>AREA_BITS) and terrain.get_cell(local.x,local.y,local.z)&(1<<20):
			base[4*i+3]=102 if occupancy[i]&LEAVES else 255
			base[4*i]=18
			base[4*i+1]=22
			base[4*i+2]=29
		elif i>=CELLS-AREA and transport[4*i]&16:
			# At the top edge, distinguish a roof touching the room from a
			# higher overhang. Only a known opening can pass a ray onward.
			var above := local+Vector3i.BACK
			if not terrain.known(above) or obstruction(Vector3i(above.x,above.z,above.y))&(SLAB|CLOSED):
				transport[4*i] &= ~16
	# A 4x4 horizontal run may skip interior boundaries only when every
	# cell is revealed and contains no thin or partial obstruction. Always
	# resolve floor crossings and the edge of the patch separately.
	for row in range(0,SIDE*LEVELS,4):
		for col in range(0,SIDE,4):
			var start := row*SIDE+col
			var clear_patch := true
			for k in 16:
				var i := start+(k>>2)*SIDE+(k&3)
				if occupancy[i]&~SLAB or (transport[4*i]&(VALID|15))!=(VALID|15):
					clear_patch=false
					break
			if clear_patch:
				for k in 16:
					transport[4*(start+(k>>2)*SIDE+(k&3))] |= CLEAR_PATCH
	roof.multimesh=shadow_boxes(poses)
	connectivity = ClassDB.class_call_static(&"FortressScene",&"light_regions",transport)
	# Reserve a few angular samples on each side of an abrupt daylight
	# boundary or stair, independent of the current view direction.
	for i in range(AREA+SIDE+1,2*AREA-SIDE-1):
		if occupancy[i]&CLOSED or i%SIDE<1 or i%SIDE>=SIDE-1:
			continue
		var sides := transport[4*i]&15
		if sides not in [5,6,9,10] and occupancy[i]&SLAB:
			continue
		var corner := false
		for d: int in [1,-1,SIDE,-SIDE]:
			if absi(base[4*i+3]-base[4*(i+d)+3])>96 and not occupancy[i+d]&CLOSED:
				corner = true
				break
		if corner:
			var point := Vector3(origin)+Vector3(i%SIDE+.5,1.46,((i%AREA)>>SIDE_BITS)+.5)
			accent.append([point,5,1])
	# Preserve the colour of a surface even when it faces away from the
	# camera. Unobserved cells have zero coverage and cannot return sky.
	var faces := PackedByteArray()
	faces.resize(CELLS*4)
	for i in CELLS:
		if panes.has(i) and not occupancy[i]&CLOSED:
			var color: Color = panes[i]
			faces.encode_u32(4*i,Color(color,(.76 if occupancy[i]&32 else .24) if occupancy[i]>>16==6 else (.62 if occupancy[i]&32 else .38)).to_abgr32())
			continue
		if occupancy[i]&WINDOW and not occupancy[i]&CLOSED:
			var code := (occupancy[i]>>16) if occupancy[i]&64 else 5
			faces.encode_u32(4*i,Color(.25,.23,.21,1.-code*.04 if occupancy[i]&32 else code*.04).to_abgr32())
			continue
		if surface[i]==Vector3.ZERO:
			continue
		for c in 3:
			faces[4*i+c] = clampi(roundi(surface[i][c]*255.0),0,255)
		faces[4*i+3] = 255
	# The exposed boundary reflects like rock. Leave the masked cell's
	# coverage and all of its transmission links at zero in the GPU atlas.
	var rock: Vector3 = terrain.brushes.assets.diffuse[M.ROCK]
	for i in shell:
		surface[i] = rock
	var layer := Image.create_from_data(SIDE,SIDE*LEVELS,false,Image.FORMAT_RGBA8,faces)
	if surfaces:
		surfaces.update(layer)
	else:
		surfaces = ImageTexture.create_from_image(layer)


func shadow_boxes(poses: Array) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format=MultiMesh.TRANSFORM_3D
	mm.mesh=BoxMesh.new()
	mm.instance_count=poses.size()
	for i in poses.size():
		mm.set_instance_transform(i,poses[i])
	return mm


func neighbour(i:int,delta:int) -> int:
	var j:=i+delta
	if j<0 or j>=CELLS or (absi(delta)==1 and (i>>SIDE_BITS)!=(j>>SIDE_BITS)) or (absi(delta)==SIDE and (i>>AREA_BITS)!=(j>>AREA_BITS)):
		return -1
	if absi(delta)==AREA and occupancy[maxi(i,j)]&SLAB:
		return -1
	return j


func illuminate(lights:Array, colors := {}, active := [], flames := {}, shares := {}) -> void:
	# Lamp order and decorative flicker are not changes of irradiance.
	var ordered := lights.duplicate()
	ordered.sort()
	var entries := []
	for p: Vector3 in ordered:
		entries.append([p,colors.get(p,lamp_color),active.has(p),flames.has(p)])
	var signature := hash([entries,lamp_power])
	if not refresh and signature==light_hash:
		return
	generation+=1
	light_hash=signature
	var before:=sources
	var last_injected:=injected
	paths.clear()
	direct_shares = shares.duplicate()
	direct=PackedVector3Array()
	direct.resize(CELLS)
	injected=PackedVector3Array()
	injected.resize(CELLS)
	sources=base.duplicate()
	for p:Vector3 in ordered:
		var i := local_index(Vector3i(p.floor()))
		if accepts_lamp(p):
			var lamp_range := FIRE_RANGE if flames.has(p) else GLOW_RANGE
			var extent := ceili(lamp_range)
			var color: Color = colors.get(p, lamp_color)
			var linear := color.srgb_to_linear()
			var flux := Vector3(linear.r,linear.g,linear.b) * (Photometry.PROBE_UNITS*lamp_power)
			var core2 := lamp_range*lamp_range/144.
			var local := flux/(core2+.25)
			# Unscattered paths are evaluated once per change, before diffuse
			# exchange. Offset samples respect partial window and slab coverage.
			injected[i]+=local
			var explicit_light := active.has(p)
			var share: float = shares.get(p,1.)
			var indices := PackedInt32Array()
			var legs := PackedVector3Array()
			if explicit_light:
				direct[i]+=local*share
				indices.append(i)
				legs.append(local)
			var center:=Vector3i(p.floor())
			for h in LEVELS:
				for x in range(-extent,extent+1):
					for z in range(-extent,extent+1):
						var cell:=Vector3i(center.x+x,origin.y+h,center.z+z)
						var j:=local_index(cell)
						if j<0 or j==i or occupancy[j]&CLOSED:
							continue
						var target:=Vector3(cell)+Vector3(.5,.46,.5)
						var distance:=p.distance_to(target)
						if distance<lamp_range:
							var contribution := flux*transmission(p,target)*pow(1.-distance/lamp_range,2.)/(core2+distance*distance)
							injected[j]+=contribution
							if explicit_light:
								direct[j]+=contribution*share
								indices.append(j)
								legs.append(contribution)
			if explicit_light:
				paths[p] = [indices,legs]
			for k in 3:
				sources[i*4+k] = clampi(roundi(injected[i][k]),0,255)
	var full := moved or before.is_empty()
	var changed := PackedInt32Array()
	var seal := false
	var dirty_cells := PackedByteArray()
	dirty_cells.resize(CELLS)
	for i in CELLS:
		if not full and refresh and old_occupancy[i]>=0:
			var added := occupancy[i]&~old_occupancy[i]
			if added&(CLOSED|SLAB|PARTIAL) or openings[i].min(old_openings[i])!=old_openings[i] or base[4*i+3]<before[4*i+3]:
				seal = true
		if full or injected[i]!=last_injected[i] or (refresh and (occupancy[i]!=old_occupancy[i] or surface[i]!=old_surface[i] or openings[i]!=old_openings[i])) or before.decode_u32(4*i)!=sources.decode_u32(4*i):
			changed.append(i)
			dirty_cells[i]=1
	# Never reuse light that could have crossed a newly sealed opening.
	var first := 0
	for radius in BOUNCES:
		if changed.size()==CELLS or first==changed.size():
			break
		var last:=changed.size()
		for k in range(first,last):
			for d in STEPS:
				var i:=changed[k]
				var j:int=i+d
				if (absi(d)==1 and (i>>SIDE_BITS)!=(j>>SIDE_BITS)) or (absi(d)==SIDE and (i>>AREA_BITS)!=(j>>AREA_BITS)):
					continue
				if j>=0 and j<CELLS and not dirty_cells[j]:
					dirty_cells[j]=1
					changed.append(j)
		first=last
	if full:
		frontier.clear()
		depth_ready.resize(CELLS)
		depth_ready.fill(BOUNCES)
	last_invalidation=changed.size()
	field.resize(CELLS*4)
	hdr.resize(CELLS*4)
	first_leg.resize(CELLS*4)
	# Keep matching bounce depths on both sides of a local update. Reading
	# the final exterior light on pass one would leak extra bounces into
	# shaded cells below a tree base each time a nearby lamp switches.
	if propagation.is_empty():
		for depth in BOUNCES + 1:
			var layer := PackedVector3Array()
			layer.resize(CELLS)
			propagation.append(layer)
	var energy := propagation[0]
	bounce.resize(CELLS)
	# Residual first legs and passage masks publish with the lamp table.
	# Completed indirect RGB and direction remain visible while the next
	# wave advances through the existing per-depth scratch arrays.
	for i in CELLS:
		first_leg[4*i+3] = connectivity.decode_u16(2*i)
		for k in 3:
			first_leg[4*i+k]=maxf(0.,injected[i][k]-direct[i][k])/255.
	for i in changed:
		energy[i]=Vector3(base[i*4],base[i*4+1],base[i*4+2])+injected[i]
		if full or (refresh and old_occupancy[i]<0) or occupancy[i]&CLOSED:
			field.encode_u32(4*i,base.decode_u32(4*i))
			for k in 3:
				transport[4*i+1+k] = 128
				hdr[i*4+k]=base[i*4+k]/255.
		hdr[i*4+3]=base[i*4+3]/255.
		bounce[i]=surface[i]*.44 if occupancy[i]&SLAB else Vector3.ZERO
		if occupancy[i]&CLOSED:
			depth_ready[i] = BOUNCES
			for layer in propagation:
				layer[i] = Vector3.ZERO
			continue
		# A slab closes the link to the floor above, but its underside
		# still reflects incident light back into the lower room.
		if i+AREA<CELLS and occupancy[i+AREA]&SLAB:
			bounce[i]+=surface[i+AREA]*.18
		for d in STEPS:
			var j:=neighbour(i,d)
			if j>=0 and occupancy[j]&CLOSED:
				bounce[i]+=surface[j]*.18
		if depth_ready[i]==BOUNCES:
			frontier.append(i)
		depth_ready[i] = 0
	refresh=false
	moved=false
	if not changed.is_empty():
		remaining=BOUNCES if not frontier.is_empty() else 0
	# Sealing a passage is synchronous: no subsequent frame may read
	# energy that crossed the old opening. Only outstanding cells run.
	if seal:
		while remaining:
			advance_wave()
	upload_residual()
	upload()


# Changing slot ownership only alters the first leg. Indirect energy and
# visibility through the intervening apertures stay exactly the same.
func redistribute(shares: Dictionary) -> void:
	var changed := false
	for p: Vector3 in shares:
		var fraction: float = shares[p]-direct_shares.get(p,1.)
		if fraction==0. or not paths.has(p):
			continue
		var cells: PackedInt32Array = paths[p][0]
		var values: PackedVector3Array = paths[p][1]
		for j in cells.size():
			var i := cells[j]
			direct[i] += fraction*values[j]
			for k in 3:
				first_leg[4*i+k] = maxf(0.,injected[i][k]-direct[i][k])/255.
		direct_shares[p] = shares[p]
		changed = true
	if changed:
		upload_residual()


func upload_residual() -> void:
	var weak := Image.create_from_data(SIDE,SIDE*LEVELS,false,Image.FORMAT_RGBAF,first_leg.to_byte_array())
	if residual:
		residual.update(weak)
	else:
		residual = ImageTexture.create_from_image(weak)


func step() -> void:
	if not remaining:
		return
	if advance_wave():
		upload()


func advance_wave() -> bool:
	var pending := PackedInt32Array()
	var published := false
	remaining = 0
	for i in frontier:
		var depth := int(depth_ready[i])
		if depth==BOUNCES:
			continue
		var ready := true
		for side in 6:
			var j:=neighbour(i,STEPS[side])
			if j>=0 and depth_ready[j]<depth and connected(i,side):
				ready = false
				break
		if not ready:
			pending.append(i)
			remaining = maxi(remaining,BOUNCES-depth)
			continue
		var energy := propagation[depth]
		var output := propagation[depth+1]
		depth_ready[i] = depth+1
		var final_pass := depth+1==BOUNCES
		var incoming := Vector3.ZERO
		var moment := Vector3.ZERO
		for side in 6:
			var d: int = STEPS[side]
			var j:=neighbour(i,d)
			if j>=0 and connected(i,side):
				var axis:=0 if absi(d)==1 else (2 if absi(d)==SIDE else 1)
				var light := energy[j]*(openings[i][axis]*openings[j][axis])
				incoming += light
				if final_pass:
					moment += DIRECTIONS[side]*light.dot(Vector3(.21,.72,.07))
		if final_pass:
			var weight := maxf(.001,incoming.dot(Vector3(.21,.72,.07)))
			for k in 3:
				transport[4*i+1+k] = clampi(roundi(128.0+127.0*moment[k]/weight),1,255)
		# Six equal solid angles. Missing faces absorb flux. Even perfectly
		# reflecting walls leave a row sum below one, so loops cannot amplify it.
		var albedo := Vector3(.66,.66,.66)+bounce[i].min(Vector3.ONE*.29)
		var transfer := albedo*((.48 if occupancy[i]&LEAVES else 1.)/6.)
		var sky := propagation[0][i]-injected[i]
		var ground := surface[i]*.26 if occupancy[i]&SLAB else Vector3.ZERO
		# The slab and ceiling terminate vertical links. Return the first
		# reflection in this cell, without re-injecting the previous bounce.
		var reflected := injected[i]*bounce[i].min(Vector3.ONE)*.48
		var value := sky*(Vector3.ONE-transfer*6.+ground)+incoming*transfer+injected[i]+reflected
		output[i]=value
		if not final_pass:
			remaining=maxi(remaining,BOUNCES-depth-1)
			pending.append(i)
			continue
		published = true
		for k in 3:
			# Direct lamps still illuminate neighbouring surfaces and
			# participate in the next bounce. The rasterizer already paid
			# for their first leg at this receiver.
			hdr[4*i+k]=maxf(0.,value[k]-injected[i][k])/255.
			field[4*i+k]=mini(255,roundi(value[k]))
	frontier = pending
	return published


func upload() -> void:
	var data := Image.create_from_data(SIDE,SIDE*LEVELS,false,Image.FORMAT_RGBA8,transport)
	if not links:
		links = ImageTexture.create_from_image(data)
	else:
		links.update(data)
	var image := Image.create_from_data(SIDE, SIDE*LEVELS,false,Image.FORMAT_RGBAF,hdr.to_byte_array())
	if not texture:
		texture=ImageTexture.create_from_image(image)
	else:
		texture.update(image)
	for material:ShaderMaterial in materials:
		material.set_shader_parameter("use_probes",true)
		material.set_shader_parameter("probes",texture)
		material.set_shader_parameter("probe_links",links)
		material.set_shader_parameter("probe_surfaces",surfaces)
		material.set_shader_parameter("probe_openings",aperture_map)
		material.set_shader_parameter("filtered_probes",filtered)
		material.set_shader_parameter("probe_origin",Vector3(origin))


# Intersect six room axes with paired transmission links. Opposite walls
# can be different distances from the capture, especially by a doorway.
func capture_faces(anchor: Vector3) -> PackedVector3Array:
	var cell := Vector3i(anchor.floor())
	var local := local_index(cell)
	var lower := Vector3(cell)
	var upper := lower+Vector3.ONE
	if local<0 or transport.is_empty():
		return PackedVector3Array([lower,upper])
	for side in 6:
		var axis: int = [0,0,2,2,1,1][side]
		var i := local
		for distance in 12:
			if not transport[i*4]&(1<<side):
				break
			var j := neighbour(i,STEPS[side])
			if j<0 or not transport[j*4]&(1<<(side^1)):
				break
			if side&1:
				lower[axis] -= 1.
			else:
				upper[axis] += 1.
			i = j
	return PackedVector3Array([lower,upper])
