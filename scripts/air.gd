extends Node3D

const SMOKE := 5
const DUST := 3
const NAMES := {2:"薄雾",3:"材料粉尘",5:"烟",9:"气体",10:"蒸气"}
const COEFFICIENT := {2:.053,3:.068,5:.35,9:.075,10:.046}
const COLORS := {2:Color(.82,.89,.96),3:Color(.87,.8,.68),5:Color(.33,.29,.24),
	9:Color(.63,.67,.51),10:Color(.89,.92,.97)}
var blocks := {}
var scattering: ImageTexture
var coarse := {}
var published := {}
const LAYERS := [2,3,5,9,10]
var dirty := true
var water_dirty := false
var liquids := {}
var paused_blocks := {}
var generation := -1
var motes := MultiMeshInstance3D.new()
var particles := ShaderMaterial.new()
var sim := 0.0
var last_tick := -1
var total := 0.0
var enabled := true
var exposure := .93
var exchange := preload("res://scripts/air_exchange.gd").new()
var last_climate := Vector3.INF
var population := 0
const MAX_BRICKS := 512
const EVENT_ROWS := 224*6
const SCATTERING_ROWS := EVENT_ROWS+(MAX_BRICKS>>5)
var brick_count := 0
var heat_changed := false


func _ready() -> void:
	exchange.initialize()
	scattering = ImageTexture.create_from_image(Image.create_empty(32,SCATTERING_ROWS,false,Image.FORMAT_RGBAF))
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
	scattering.update(Image.create_empty(32,SCATTERING_ROWS,false,Image.FORMAT_RGBAF))
	population = 0
	brick_count = 0
	coarse.clear()
	liquids.clear()
	published.clear()
	blocks.clear()
	paused_blocks.clear()
	motes.multimesh.visible_instance_count = 0
	last_tick = -1
	sim = 0
	generation = -1
	dirty = true


func withdraw(key: Vector3i) -> void:
	paused_blocks.erase(key)
	coarse.erase(key)
	if blocks.erase(key):
		dirty = true


func prune(map, key: Vector3i) -> void:
	# A liquid can be seen through a sealed window. Its optical extent
	# remains independent of the ventilated component around the eye.
	var levels := {}
	if map.blocks.has(key):
		var cells: PackedInt32Array = map.blocks[key]
		for i in cells.size():
			var code := cells[i]
			var amount := (code>>16)&7
			if not amount or code&(1<<19):
				continue
			var at := Vector3i(key.x*16+(i&15),key.y*16+(i>>4),key.z)
			if map.known(at):
				var low: bool = amount==1 and map.tile_info(at.x,at.y,at.z)[0] in map.water.PUDDLE_FLOORS
				levels[at] = map.water.PUDDLE_HEIGHT if low else amount*map.water.DEPTH_STEP
	if levels.is_empty():
		liquids.erase(key)
	else:
		liquids[key] = levels
	var delta := Vector3i(key.x*16+8,key.z,key.y*16+8)-exchange.origin
	if absi(delta.x-16)<24 and absi(delta.z-16)<24 and delta.y>=0 and delta.y<7:
		water_dirty = true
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
		accumulate(key,retained)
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
	accumulate(key,rows)
	dirty = true


# Absolute event mass belongs to the source page even while off screen.
func accumulate(key: Vector3i, rows: Array) -> void:
	var cells := {}
	for row in rows:
		var at: Vector3i = row[0]
		cells[at] = cells.get(at,0.)+COEFFICIENT[row[1].x]*row[2]
	coarse[key] = cells


func publish_changes(viewer, next: Dictionary) -> void:
	var changes := {}
	for at: Vector3i in published:
		if not next.has(at):
			changes[at] = true
	for at: Vector3i in next:
		if next[at]!=published.get(at):
			changes[at] = true
	published = next
	var bounds := {}
	for at: Vector3i in changes:
		var page := Vector3i(at.x>>3,at.y>>3,at.z)
		var box := AABB(Vector3(at.x,at.z,at.y),Vector3.ONE)
		bounds[page] = box.merge(bounds[page]) if bounds.has(page) else box
	for page in bounds:
		viewer.terrain.affect(page,viewer.terrain.Effect.MEDIUM)
		viewer.lighting.region_changed(bounds[page])


func rebuild(viewer) -> void:
	var map = viewer.terrain
	var extinction := {}
	var signatures := {}
	var rooms = map.rooms
	var dust := {}
	if generation!=rooms.generation or last_climate.distance_squared_to(viewer.lighting.climate)>.01:
		exchange.rebuild(viewer)
	elif heat_changed or water_dirty:
		exchange.update_sources(viewer)
	heat_changed = false
	var image := Image.create_empty(32,SCATTERING_ROWS,false,Image.FORMAT_RGBAF)
	for block: Vector3i in blocks:
		if absi(block.z-rooms.center.z)>3 or absi(block.x-(rooms.center.x>>4))>1 or absi(block.y-(rooms.center.y>>4))>1:
			continue
		for row in blocks[block]:
			var at: Vector3i = row[0]
			var q := Vector3i(at.x,at.z,at.y)-exchange.origin
			if q.x<0 or q.y<0 or q.z<0 or q.x>=32 or q.y>=7 or q.z>=32 or not map.known(at):
				continue
			var kind: int = row[1].x
			var tint: Color = COLORS[kind]
			if kind in [SMOKE,DUST] and map.materials.entries.has(row[3]):
				tint *= Color.WHITE.lerp(map.materials.entries[row[3]].color.srgb_to_linear(),.45)
			var y := q.z+32*q.y
			var index := y+224*LAYERS.find(kind)
			var value: float = COEFFICIENT[kind]*row[2]
			image.set_pixel(q.x,index,image.get_pixel(q.x,index)+Color(tint.r,tint.g,tint.b,1.)*value)
			var freeze: float = paused_blocks.get(block,-1.)
			signatures[at] = hash([signatures.get(at,0),kind,value,tint,freeze])
			image.set_pixel(q.x,y+1120,Color(freeze,0.,0.,1.))
			extinction[at] = coarse[block][at]
			if kind==DUST and rooms.ventilated.has(at):
				dust[at] = minf(1.,dust.get(at,0.)+row[2])
	# Index only the fine subset. Every cell keeps all five coarse channels.
	var active := extinction.keys().filter(func(at): return extinction[at]>=.025)
	if active.size()>MAX_BRICKS:
		var center: Vector3i = rooms.center
		active.sort_custom(func(a: Vector3i,b: Vector3i):
			return extinction[a]*(4+b.distance_squared_to(center))>extinction[b]*(4+a.distance_squared_to(center)))
	brick_count = mini(active.size(),MAX_BRICKS)
	for slot in brick_count:
		var at: Vector3i = active[slot]
		var q := Vector3i(at.x,at.z,at.y)-exchange.origin
		var y := q.z+32*q.y
		var meta := image.get_pixel(q.x,y+1120)
		meta.b = slot+1
		# Bound all five positive distributions, including slope and wind.
		meta.a = extinction[at]*1.64
		image.set_pixel(q.x,y+1120,meta)
		image.set_pixel(slot%32,EVENT_ROWS+(slot>>5),Color(q.x,y,0.,1.))
	var origin: Vector3i = exchange.origin
	for z in range(origin.y,origin.y+7):
		for y in range(origin.z>>4,((origin.z+31)>>4)+1):
			for x in range(origin.x>>4,((origin.x+31)>>4)+1):
				var levels: Dictionary = liquids.get(Vector3i(x,y,z),{})
				for at: Vector3i in levels:
					var q := Vector3i(at.x,at.z,at.y)-origin
					if q.x<0 or q.x>=32 or q.z<0 or q.z>=32:
						continue
					var row := q.z+32*q.y+1120
					var meta := image.get_pixel(q.x,row)
					meta.g = levels[at]
					image.set_pixel(q.x,row,meta)
					signatures[at] = hash([signatures.get(at,0),meta.g])
	publish_changes(viewer,signatures)
	scattering.update(image)
	exchange.set_flows(extinction)
	particles.set_shader_parameter("air_origin",Vector3(exchange.origin))
	last_climate = viewer.lighting.climate
	spawn(rooms,dust)
	generation = rooms.generation
	dirty = false
	water_dirty = false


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
	visible = enabled and viewer.lighting.high
	var inside: bool = viewer.tour != null and not rooms.outdoors and not rooms.reached.is_empty()
	if viewer.lighting.automatic and viewer.lighting.history:
		var exposure_scale: float = viewer.lighting.history.target(1.,inside)
		var stops := log(exposure*exposure_scale/maxf(.0001,env.tonemap_exposure))/log(2.)
		var change := maxf(0.,absf(stops)-.075)*signf(stops)
		var response := 1.-exp(-dt/(.30 if change<0. else 1.5))
		env.tonemap_exposure *= pow(2.,clampf(change*response,-6.*dt,1.6*dt))
	else:
		env.tonemap_exposure = exposure
	var elapsed := sim
	var now: int = viewer.stream.tick
	if last_tick >= 0 and not viewer.paused:
		sim += maxf(0, now-last_tick)/50.0
	last_tick = now
	if dirty or water_dirty or heat_changed or generation != rooms.generation or last_climate.distance_squared_to(viewer.lighting.climate)>.01:
		rebuild(viewer)
	exchange.tick(clampf(sim-elapsed,0.,.24),viewer.lighting.climate)
	if not visible:
		return
	total += dt
	if total >= .08:
		total = fmod(total,.08)
		var pixels := get_viewport().get_visible_rect().size*get_viewport().scaling_3d_scale
		particles.set_shader_parameter("pixel_height",pixels.y)
		motes.multimesh.visible_instance_count = mini(population,floori(pixels.x*pixels.y*.008/(2.9*2.9)))
		particles.set_shader_parameter("simulation",sim)
