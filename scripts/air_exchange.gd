extends RefCounted

# One equal-volume control cell per ventilated DF tile. The six open
# faces determine the exchange, independent of the selected view.
const TILE := 3.2
const BASE := .001
const STEP := .08
const SIZE := Vector3i(32,7,32)
const SIDE := [Vector3i.RIGHT, Vector3i.DOWN, Vector3i.BACK]
var origin := Vector3i.ZERO
var texture: ImageTexture
var volume := FogVolume.new()
var material := ShaderMaterial.new()
var cells := {}
var task := -1
var state := Simulation.new()
var pending: Simulation
var discard := false
var flows := {}
var elapsed := 0.0


func initialize(parent: Node3D) -> void:
	state.field.resize(4*SIZE.x*SIZE.y*SIZE.z)
	upload()
	volume.size = Vector3(SIZE)
	material.shader = preload("res://shaders/air_exchange.gdshader")
	material.set_shader_parameter("air",texture)
	volume.material = material
	parent.add_child(volume)


func clear() -> void:
	cells.clear()
	flows.clear()
	discard = true
	state.field.fill(0.)
	upload()
	volume.visible = false
	elapsed = 0.


func upload() -> void:
	var image := Image.create_from_data(SIZE.x,SIZE.y*SIZE.z,false,Image.FORMAT_RGBAF,state.field.to_byte_array())
	if texture:
		texture.update(image)
	else:
		texture = ImageTexture.create_from_image(image)


func rebuild(viewer) -> void:
	var map = viewer.terrain
	var rooms = map.rooms
	var center: Vector3i = rooms.center
	origin = Vector3i(center.x,center.z,center.y)-SIZE/2
	volume.position = Vector3(origin)+Vector3(SIZE)*.5
	var old := cells
	var previous := state.level
	var warmth := state.heat
	cells = {}
	discard = true
	state = Simulation.new()
	state.field.resize(4*SIZE.x*SIZE.y*SIZE.z)
	var fires := {}
	for p: Vector3 in viewer.fire_sources:
		fires[Vector3i(floori(p.x),floori(p.z),floori(p.y))] = true
	for at: Vector3i in rooms.ventilated:
		var flags: int = rooms.ventilated[at]
		if flags&(rooms.SHUT|rooms.GLASS):
			continue
		var q := Vector3i(at.x,at.z,at.y)-origin
		var index := 4*(q.x+SIZE.x*(q.z+SIZE.z*q.y))
		var word: int = map.get_cell(at.x,at.y,at.z)
		var wet := float((word>>16)&7)/7.
		var hot := wet>0. and bool(word&(1<<19))
		var fixture: String = viewer.entities.objects.get(at,"")
		var dug := bool(map.material_word(at.x,at.y,at.z)&32768)
		var density := .0049 if dug else .0028
		if flags&rooms.SKY:
			density = .0011+.001*viewer.lighting.climate.z
		elif fixture in ["building_workshop","building_furnace"]:
			density += .0008
		density += .0012*wet
		var temperature := 1. if hot or fires.has(at) else 0.
		var old_i: int = old.get(at,-1)
		var value := previous[old_i] if old_i>=0 else density
		var temp := warmth[old_i] if old_i>=0 else temperature
		cells[at] = state.level.size()
		state.rest.append(density)
		state.level.append(value)
		state.source.append(temperature)
		state.heat.append(temp)
		state.offsets.append(index)
		state.field[index] = value*TILE
		state.field[index+1] = value*TILE
		state.field[index+2] = temp
	for at: Vector3i in cells:
		var a: int = rooms.ventilated[at]
		for axis in 3:
			var other: Vector3i = at+SIDE[axis]
			if not cells.has(other):
				continue
			var b: int = rooms.ventilated[other]
			if axis==2 and not b&rooms.SHAFT:
				continue
			var opening := .45 if (a|b)&rooms.GRILLE else (.68 if (a|b)&rooms.LEAF else 1.)
			state.edges.append(cells[at])
			state.edges.append(cells[other])
			state.edges.append(axis)
			state.area.append(opening)
			state.wind.append(0.)
	volume.visible = not cells.is_empty()


# The worker owns the atmospheric RGB values only. Reapply DF's absolute
# density after every swap so a late task cannot resurrect a withdrawn flow.
func set_flows(values: Dictionary) -> void:
	flows.clear()
	for at: Vector3i in values:
		var q := Vector3i(at.x,at.z,at.y)-origin
		if q[q.min_axis_index()]>=0 and q.x<SIZE.x and q.y<SIZE.y and q.z<SIZE.z:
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

	func integrate(climate: Vector3, count: int) -> void:
		for i in count:
			step(climate)

	func step(climate: Vector3) -> void:
		var mass := PackedFloat32Array()
		var energy := PackedFloat32Array()
		mass.resize(level.size())
		energy.resize(level.size())
		for k in area.size():
			var i := edges[3*k]
			var j := edges[3*k+1]
			var axis := edges[3*k+2]
			var draft := .014*(climate.z+.25) if axis!=2 else heat[i]*.13
			wind[k] = lerpf(wind[k],draft+(heat[i]-heat[j])*.056,.17)
			# Limit advection to a fraction of a brick voxel per substep.
			var velocity := clampf(wind[k],-.2,.2)
			var amount := STEP*area[k]
			var flux := amount*(.11*(level[i]-level[j])+velocity*level[i if velocity>0 else j])
			var warmth := amount*(.18*(heat[i]-heat[j])+velocity*heat[i if velocity>0 else j])
			mass[i] -= flux
			mass[j] += flux
			energy[i] -= warmth
			energy[j] += warmth
		for i in level.size():
			var offset := offsets[i]
			level[i] = lerpf(level[i]+mass[i],rest[i],.023)
			heat[i] = lerpf(heat[i]+energy[i],source[i],.052)
			field[offset] = field[offset+1]
			field[offset+1] = level[i]*TILE
			field[offset+2] = heat[i]


func tick(dt: float, climate: Vector3) -> void:
	elapsed += dt
	if task>=0 and WorkerThreadPool.is_task_completed(task):
		close()
		if not discard:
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
		discard = false
		elapsed -= STEP*count
		task = WorkerThreadPool.add_task(pending.integrate.bind(climate,count),false,"Room ventilation")
	material.set_shader_parameter("phase",1. if task>=0 else minf(1.,elapsed/STEP))


func close() -> void:
	if task>=0:
		WorkerThreadPool.wait_for_task_completion(task)
		task = -1
