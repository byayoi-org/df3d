extends RefCounted

# One control cell with variable free volume per ventilated DF tile. The six open
# faces determine the exchange, independent of the selected view.
const BASE := .001
const STEP := .08
const SIZE := Vector3i(32,7,32)
const VECTORS := 4*SIZE.x*SIZE.y*SIZE.z
const SIDE := [Vector3i.RIGHT, Vector3i.DOWN, Vector3i.BACK]
var origin := Vector3i.ZERO
var texture: ImageTexture
var cells := {}
var task := -1
var state := Simulation.new()
var pending: Simulation
var discard := false
var flows := {}
var elapsed := 0.0


func initialize() -> void:
	state.field.resize(VECTORS*2)
	upload()


func clear() -> void:
	cells.clear()
	flows.clear()
	discard = true
	state = Simulation.new()
	state.field.resize(VECTORS*2)
	upload()
	elapsed = 0.


func upload() -> void:
	var image := Image.create_from_data(SIZE.x,2*SIZE.y*SIZE.z,false,Image.FORMAT_RGBAF,state.field.to_byte_array())
	if texture:
		texture.update(image)
	else:
		texture = ImageTexture.create_from_image(image)


func rebuild(viewer) -> void:
	var map = viewer.terrain
	var rooms = map.rooms
	var center: Vector3i = rooms.center
	origin = Vector3i(center.x,center.z,center.y)-Vector3i(Vector3(SIZE)*.5)
	var old := cells
	var previous := state.level
	var warmth := state.heat
	var humidity := state.humidity
	cells = {}
	discard = true
	state = Simulation.new()
	state.field.resize(VECTORS*2)
	for at: Vector3i in rooms.ventilated:
		var flags: int = rooms.ventilated[at]
		if flags&(rooms.SHUT|rooms.GLASS):
			continue
		var q := Vector3i(at.x,at.z,at.y)-origin
		if q.x<0 or q.y<0 or q.z<0 or q.x>=SIZE.x or q.y>=SIZE.y or q.z>=SIZE.z:
			continue
		var index := 4*(q.x+SIZE.x*(q.z+SIZE.z*q.y))
		var dug := bool(map.material_word(at.x,at.y,at.z)&32768)
		var density := .0030 if dug else .0021
		if flags&rooms.SKY:
			density = .0011+.001*viewer.lighting.climate.z
		var old_i: int = old.get(at,-1)
		var value := previous[old_i] if old_i>=0 else density
		var temp := warmth[old_i] if old_i>=0 else 0.
		cells[at] = state.level.size()
		state.rest.append(density)
		state.level.append(value)
		state.heat.append(temp)
		state.humidity.append(humidity[old_i] if old_i>=0 else 0.)
		state.field[VECTORS+index+3] = state.humidity[-1]
		state.offsets.append(index)
		state.field[index] = (value+.0087*state.humidity[-1])
		state.field[index+1] = state.field[index]
		state.field[index+2] = temp
	update_sources(viewer,old)
	for at: Vector3i in cells:
		var a: int = rooms.ventilated[at]
		for axis in 3:
			var other: Vector3i = at+SIDE[axis]
			if not cells.has(other):
				continue
			var b: int = rooms.ventilated[other]
			if axis==2 and not b&rooms.SHAFT:
				continue
			var opening := .68 if (a|b)&rooms.LEAF else 1.
			if (a|b)&rooms.GRILLE:
				for cell: Vector3i in [at,other]:
					var panel: String = viewer.entities.objects.get(cell,"stone_embrasure")
					if panel.ends_with("_floor") and (axis!=2 or cell!=other):
						continue
					if rooms.ventilated[cell]&rooms.GRILLE:
						opening = minf(opening,viewer.brushes.open_area.get(panel,viewer.brushes.open_area.stone_embrasure))
			state.edges.append(cells[at])
			state.edges.append(cells[other])
			state.edges.append(axis)
			state.area.append(opening)
			state.wind.append(0.)


# Wet floors and moving heat sources do not change the opening graph.
# Replace the input arrays without touching an in-flight integration.
func update_sources(viewer, previous: Variant = null) -> void:
	var map = viewer.terrain
	var rooms = map.rooms
	var fires := {}
	for p: Vector3 in viewer.fire_sources:
		fires[Vector3i(floori(p.x),floori(p.z),floori(p.y))] = true
	var water := PackedFloat32Array()
	var source := PackedFloat32Array()
	var volume := PackedFloat32Array()
	volume.resize(cells.size())
	water.resize(cells.size())
	source.resize(cells.size())
	for at: Vector3i in cells:
		var flags: int = rooms.ventilated[at]
		var word: int = map.get_cell(at.x,at.y,at.z)
		var wet := float((word>>16)&7)/7.
		var hot := wet>0. and bool(word&(1<<19))
		var moisture := 0. if hot else maxf(wet,viewer.lighting.climate.x if flags&rooms.SKY else 0.)
		var temperature := 1. if hot or fires.has(at) else 0.
		var i: int = cells[at]
		water[i] = moisture
		volume[i] = 1.-wet
		source[i] = temperature
		if previous!=null and not previous.has(at):
			state.heat[i] = temperature
			state.humidity[i] = moisture
			var offset := state.offsets[i]
			state.field[offset+2] = temperature
			state.field[offset] = (state.level[i]+.0087*moisture)
			state.field[offset+1] = state.field[offset]
			state.field[VECTORS+offset+3] = moisture
	state.volume = volume
	state.water = water
	state.source = source


# The worker owns the atmospheric RGB values only. Reapply DF's absolute
# density after every swap so a late task cannot resurrect a withdrawn flow.
func set_flows(values: Dictionary) -> void:
	flows.clear()
	for at: Vector3i in values:
		var q := Vector3i(at.x,at.z,at.y)-origin
		if q.x<0 or q.y<0 or q.z<0 or q.x>=SIZE.x or q.y>=SIZE.y or q.z>=SIZE.z:
			continue
		flows[4*(q.x+SIZE.x*(q.z+SIZE.z*q.y))+3] = values[at]
	merge_flows()


func merge_flows() -> void:
	for index in state.events:
		state.field[index] = 0.
	state.events = flows.keys()
	for index in state.events:
		state.field[index] = flows[index]
	upload()


# A published snapshot remains immutable until the render-side upload is
# complete. Only the worker touches the next velocities and concentrations.
class Simulation:
	var field := PackedFloat32Array()
	var events := []
	var offsets := PackedInt32Array()
	var edges := PackedInt32Array()
	var area := PackedFloat32Array()
	var wind := PackedFloat32Array()
	var level := PackedFloat32Array()
	var rest := PackedFloat32Array()
	var heat := PackedFloat32Array()
	var source := PackedFloat32Array()
	var humidity := PackedFloat32Array()
	var water := PackedFloat32Array()
	var volume := PackedFloat32Array()

	func integrate(climate: Vector3, count: int) -> void:
		for i in count:
			step(climate)

	func step(climate: Vector3) -> void:
		var mass := PackedFloat32Array()
		var energy := PackedFloat32Array()
		var moisture := PackedFloat32Array()
		moisture.resize(level.size())
		mass.resize(level.size())
		for offset in offsets:
			for axis in 3:
				field[VECTORS+offset+axis] = 0.
		energy.resize(level.size())
		for k in area.size():
			var i := edges[3*k]
			var j := edges[3*k+1]
			var axis := edges[3*k+2]
			var draft := .014*(climate.z+.25) if axis!=2 else heat[i]*.13
			wind[k] = lerpf(wind[k],draft+(heat[i]-heat[j])*.056,.17)
			# Limit advection to a fraction of a brick voxel per substep.
			var velocity := clampf(wind[k],-.2,.2)
			var gap := area[k]*minf(volume[i],volume[j])
			var amount := STEP*gap
			var flux := amount*(.11*(level[i]-level[j])+velocity*level[i if velocity>0 else j])
			var warmth := amount*(.18*(heat[i]-heat[j])+velocity*heat[i if velocity>0 else j])
			var vapour := amount*(.14*(humidity[i]-humidity[j])+velocity*humidity[i if velocity>0 else j])
			moisture[i] -= vapour
			moisture[j] += vapour
			var coordinate := 0 if axis==0 else (2 if axis==1 else 1)
			var flow := velocity*gap*(.5 if axis!=1 else -.5)
			field[VECTORS+offsets[i]+coordinate] += flow
			field[VECTORS+offsets[j]+coordinate] += flow
			mass[i] -= flux
			mass[j] += flux
			energy[i] -= warmth
			energy[j] += warmth
		for i in level.size():
			var offset := offsets[i]
			var inv := 1./maxf(1./7.,volume[i])
			level[i] = lerpf(level[i]+mass[i]*inv,rest[i],.023)
			heat[i] = lerpf(heat[i]+energy[i]*inv,source[i],.052)
			field[offset] = field[offset+1]
			humidity[i] = clampf(lerpf(humidity[i]+moisture[i]*inv,water[i],.04),0.,1.)
			field[VECTORS+offset+3] = humidity[i]
			field[offset+1] = (level[i]+.0087*humidity[i])
			field[offset+2] = heat[i]


func tick(dt: float, climate: Vector3) -> void:
	elapsed += dt
	if task>=0 and WorkerThreadPool.is_task_completed(task):
		close()
		if not discard:
			pending.volume = state.volume
			pending.water = state.water
			pending.source = state.source
			state = pending
			merge_flows()
		pending = null
	var count := mini(3,floori(elapsed/STEP))
	if task<0 and count and not cells.is_empty():
		pending = Simulation.new()
		pending.field = state.field.duplicate()
		pending.events = state.events
		pending.level = state.level.duplicate()
		pending.heat = state.heat.duplicate()
		pending.wind = state.wind.duplicate()
		pending.edges = state.edges
		pending.offsets = state.offsets
		pending.area = state.area
		pending.rest = state.rest
		pending.source = state.source
		pending.volume = state.volume
		pending.water = state.water
		pending.humidity = state.humidity.duplicate()
		discard = false
		elapsed -= STEP*count
		task = preload("res://scripts/scene_work.gd").add(pending.integrate.bind(climate,count),false,"Room ventilation")


func close() -> void:
	if task>=0:
		WorkerThreadPool.wait_for_task_completion(task)
		task = -1
