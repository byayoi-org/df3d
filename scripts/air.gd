extends Node3D

const TILE := 3.2
const SMOKE := 5
const DUST := 3
const NAMES := {2:"薄雾",3:"材料粉尘",5:"烟",9:"气体",10:"蒸气"}
const COEFFICIENT := {2:.053,3:.068,5:.21,9:.075,10:.046}
const HEIGHT := {2:-1.1,3:-.74,5:1.1,9:0.0,10:.91}
const COLORS := {2:Color(.82,.89,.96),3:Color(.87,.8,.68),5:Color(.33,.29,.24),
	9:Color(.63,.67,.51),10:Color(.89,.92,.97)}
var blocks := {}
var volumes := {}
var dirty := true
var paused_blocks := {}
var generation := -1
var motes := MultiMeshInstance3D.new()
var particles := ShaderMaterial.new()
var sim := 0.0
var last_tick := -1
var total := 0.0
var enabled := true
var air_density := .0032
var exposure := .93
var exchange := preload("res://scripts/air_exchange.gd").new()
var last_climate := Vector3.INF
var population := 0
var heat_changed := false


func _ready() -> void:
	exchange.initialize(self)
	var quad := QuadMesh.new()
	quad.size = Vector2(2,2)
	particles.shader = preload("res://shaders/motes.gdshader")
	particles.set_shader_parameter("air",exchange.texture)
	quad.material = particles
	var mesh := MultiMesh.new()
	mesh.transform_format = MultiMesh.TRANSFORM_3D
	mesh.use_custom_data = true
	mesh.mesh = quad
	mesh.instance_count = 2048
	mesh.visible_instance_count = 0
	motes.multimesh = mesh
	motes.extra_cull_margin = .12
	motes.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(motes)


func _exit_tree() -> void:
	exchange.close()


func clear() -> void:
	exchange.clear()
	population = 0
	for node in volumes.values():
		node.visible = false
		node.queue_free()
	volumes.clear()
	blocks.clear()
	paused_blocks.clear()
	motes.multimesh.visible_instance_count = 0
	last_tick = -1
	sim = 0
	generation = -1
	dirty = true


func withdraw(key: Vector3i) -> void:
	paused_blocks.erase(key)
	if blocks.erase(key):
		dirty = true


func prune(map, key: Vector3i) -> void:
	if not blocks.has(key):
		return
	var retained := []
	for row in blocks[key]:
		if map.known(row[0]):
			retained.append(row)
	if retained.is_empty():
		withdraw(key)
	else:
		blocks[key] = retained
		dirty = true


func describe(map, at: Vector3i) -> PackedStringArray:
	var result := PackedStringArray()
	var block := Vector3i(at.x>>4,at.y>>4,at.z)
	for row in blocks.get(block,[]):
		if row[0]!=at:
			continue
		var raw: Dictionary = map.materials.entries.get(row[3],{})
		var label: String = NAMES[row[1].x]
		if not raw.is_empty():
			label += "（%s）" % raw.label
		result.append("%s · 强度 %d/100%s" % [label,roundi(row[2]*100)," · 暂缺读数" if paused_blocks.has(block) else ""])
	return result


func receive(data: PackedByteArray, mode: int) -> void:
	if data.size()<10 or (data.size()-10)%18:
		return
	var key := Vector3i(data.decode_u16(0),data.decode_u16(2),data.decode_u16(4))
	if mode == 3:
		if not paused_blocks.has(key):
			paused_blocks[key] = sim
			dirty = true
		return
	withdraw(key)
	if mode == 2 or data.size() == 10:
		return
	var rows := []
	for off in range(10,data.size(),18):
		var kind := data.decode_s16(off)
		var at := Vector3i(data.decode_s16(off+10),data.decode_s16(off+12),data.decode_s16(off+14))
		if not COEFFICIENT.has(kind):
			continue
		var identity := Vector4i(kind,data.decode_s16(off+2),data.decode_s32(off+4),0)
		rows.append([at,identity,clampf(data.decode_s16(off+8)*.01,0,1),data.decode_u16(off+16)])
	blocks[key] = rows
	dirty = true


func rebuild(viewer) -> void:
	var map = viewer.terrain
	var extinction := {}
	var rooms = map.rooms
	var used := {}
	var dust := {}
	var nearby := []
	for block: Vector3i in blocks:
		if absi(block.z-rooms.center.z)>3 or absi(block.x-(rooms.center.x>>4))>1 or absi(block.y-(rooms.center.y>>4))>1:
			continue
		for row in blocks[block]:
			var at: Vector3i = row[0]
			if not rooms.reached.has(at) or not map.known(at):
				continue
			nearby.append([at.distance_squared_to(rooms.center),block,row])
	if nearby.size()>256:
		nearby.sort_custom(func(a,b):return a[0]<b[0])
		nearby.resize(256)
	for candidate in nearby:
		var block: Vector3i = candidate[1]
		var row: Array = candidate[2]
		var at: Vector3i = row[0]
		var id: Vector4i = row[1]
		var kind := id.x
		extinction[at] = extinction.get(at,0.)+COEFFICIENT[kind]*row[2]*TILE
		var key := [at,id]
		used[key] = true
		if kind == DUST and rooms.ventilated.has(at):
			dust[at] = minf(1.,dust.get(at,0.)+row[2])
		if not volumes.has(key):
			var volume := FogVolume.new()
			volume.size = Vector3(1,.98,1)
			volume.position = Vector3(at.x+.5,at.z+.49,at.y+.5)
			var shader := ShaderMaterial.new()
			shader.shader = preload("res://shaders/flow.gdshader")
			volume.material = shader
			volume.set_meta("block",block)
			shader.set_shader_parameter("height_bias",HEIGHT[kind])
			shader.set_shader_parameter("seed",float(hash(key)&65535)*.013)
			volumes[key] = volume
			add_child(volume)
		var material: ShaderMaterial = volumes[key].material
		var tint: Color = COLORS[kind]
		if kind in [SMOKE,DUST] and map.materials.entries.has(row[3]):
			tint *= Color.WHITE.lerp(map.materials.entries[row[3]].color.srgb_to_linear(),.45)
		material.set_shader_parameter("scattering",Vector3(tint.r,tint.g,tint.b))
		material.set_shader_parameter("extinction",COEFFICIENT[kind]*row[2]*TILE)
		var drift := Vector3.ZERO
		if rooms.ventilated.has(at):
			for d: Vector3i in rooms.STEPS:
				var q := at+d
				if rooms.ventilated.has(q):
					drift += Vector3(d.x,d.z,d.y)
		material.set_shader_parameter("drift",drift.normalized()*.18)
		material.set_shader_parameter("clock",paused_blocks.get(block,sim))
	for key in volumes.keys():
		if not used.has(key):
			volumes[key].visible = false
			volumes[key].queue_free()
			volumes.erase(key)
	if heat_changed or generation!=rooms.generation or last_climate.distance_squared_to(viewer.lighting.climate)>.01:
		exchange.rebuild(viewer)
		heat_changed = false
	exchange.set_flows(extinction)
	particles.set_shader_parameter("air_origin",Vector3(exchange.origin))
	last_climate = viewer.lighting.climate
	spawn(rooms,dust)
	generation = rooms.generation
	dirty = false


func spawn(rooms, dust: Dictionary) -> void:
	var mesh := motes.multimesh
	var count := 0
	var rng := RandomNumberGenerator.new()
	for at: Vector3i in rooms.near_cells:
		var cell: int = exchange.cells.get(at,-1)
		var warmth := exchange.state.heat[cell] if cell>=0 else 0.
		var base := Vector3(at.x,at.z,at.y)
		var paused_at: float = paused_blocks.get(Vector3i(at.x>>4,at.y>>4,at.z),-1.)
		var lo := Vector3i((base*1.6).floor())
		var hi := Vector3i(((base+Vector3.ONE)*1.6).ceil())
		for y in range(lo.y,hi.y):
			for z in range(lo.z,hi.z):
				for x in range(lo.x,hi.x):
					rng.seed = hash(Vector3i(x,y,z))
					for i in (7 if dust.has(at) else 3):
						var p := (Vector3(x,y,z)+Vector3(rng.randf(),rng.randf(),rng.randf()))*.625
						var seed_value := Color(rng.randf(),rng.randf(),.72 if i<3 else dust.get(at,0.0),float(i>=3)+warmth*.4)
						if i>=3 and paused_at>=0.:
							seed_value.a = -1.-paused_at
						var offset := p-base
						if offset[offset.min_axis_index()]<.04 or offset[offset.max_axis_index()]>.96 or offset.y>.72:
							continue
						mesh.set_instance_transform(count,Transform3D(Basis.IDENTITY,p))
						mesh.set_instance_custom_data(count,seed_value)
						count += 1
						if count == mesh.instance_count:
							population = count
							return
	population = count


func advance(viewer, dt: float) -> void:
	var rooms = viewer.terrain.rooms
	var env: Environment = viewer.env
	visible = enabled and viewer.lighting.high and viewer.perspective
	var inside: bool = viewer.tour != null and not rooms.outdoors and not rooms.reached.is_empty()
	var scale := 1.42 if inside else 1.
	if viewer.lighting.history and viewer.perspective:
		scale = viewer.lighting.history.target(scale,inside)
	var target := exposure*scale
	if not viewer.lighting.automatic:
		env.tonemap_exposure = lerpf(env.tonemap_exposure,target,1.0-exp(-dt/(1.9 if target>env.tonemap_exposure else .42)))
	if not visible:
		return
	var now: int = viewer.stream.tick
	if last_tick >= 0 and not viewer.paused:
		sim += maxf(0, now-last_tick)/50.0
	last_tick = now
	if dirty or heat_changed or generation != rooms.generation or last_climate.distance_squared_to(viewer.lighting.climate)>.01:
		rebuild(viewer)
	exchange.tick(dt,viewer.lighting.climate)
	var density: float = exchange.BASE if not exchange.cells.is_empty() else .0011+.001*viewer.lighting.climate.z
	air_density = lerpf(air_density,density*TILE,1.0-exp(-dt*1.8))
	env.volumetric_fog_density = air_density
	env.volumetric_fog_length = lerpf(env.volumetric_fog_length,18.0 if inside else 30.0,1.0-exp(-dt*1.8))
	env.fog_density = 0 if inside else .00045
	total += dt
	if total >= .08:
		total = fmod(total,.08)
		var pixels := get_viewport().get_visible_rect().size*get_viewport().scaling_3d_scale
		particles.set_shader_parameter("pixel_height",pixels.y)
		motes.multimesh.visible_instance_count = mini(population,floori(pixels.x*pixels.y*.008/(2.9*2.9)))
		particles.set_shader_parameter("simulation",sim)
		for node in volumes.values():
			node.material.set_shader_parameter("clock",paused_blocks.get(node.get_meta("block"),sim))
