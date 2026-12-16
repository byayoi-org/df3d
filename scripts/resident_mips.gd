extends RefCounted

var path: String
const BASES := 23
const LAYERS := BASES+6
const NAMES := ["pigment_map","orientation_map","finish_map"]
const FORMATS := [RenderingDevice.DATA_FORMAT_BC7_SRGB_BLOCK,RenderingDevice.DATA_FORMAT_BC5_UNORM_BLOCK,RenderingDevice.DATA_FORMAT_BC5_UNORM_BLOCK]
var transfer := preload("res://scripts/material_upload.gd").new()
var diffuse := {}
var surfaces := PackedVector4Array()
var memory := 0
var elevation := PackedByteArray()


const Detail = preload("res://scripts/surface_pages.gd")
const SLOTS := {1024:10,2048:6,512:16}
const MASK_SIZE := 349525
var trims := {}
var tracked := {}
var resident := {}
var stale := []
var finishing: ShaderMaterial
var portrait: ShaderMaterial
var terrain_materials := []
var exposure := {}
var next_scan := 0
var recipes := []
var directory := {}
var pools := {}
var slots := {}
var leases := {}
var demand := {}
var pending := {}
var reads := []
var revision := 0
var sculpt_slots := PackedInt32Array()
var dirty := false


func header(data: Dictionary, file: FileAccess) -> void:
	trims = data.trims
	recipes = data.recipes
	directory = data.prototypes
	var relief := PackedVector4Array()
	for row: Dictionary in recipes:
		diffuse[surfaces.size()] = Vector3(row.color[0],row.color[1],row.color[2])*(1.-row.metal)
		# Zero always selects the tail. Signed one-based slots select the
		# fully initialized 1024 or 2048 chain, shared with ray hits.
		surfaces.append(Vector4(0,row.frequency,row.metal,row.spec))
		if row.has("relief"):
			for field: Array in row.relief:
				relief.append(Vector4(field[0],field[1],field[2],field[3]))
	for i in BASES:
		elevation.append_array(PackedFloat32Array([surfaces[i].y]).to_byte_array())
	for field: Vector4 in relief:
		elevation.append_array(PackedFloat32Array([field.x,field.y,field.z,field.w]).to_byte_array())
	file.seek(int(data.fields.offset))
	elevation.append_array(PackedInt32Array([int(data.fields.count)]).to_byte_array())
	elevation.append_array(file.get_buffer(int(data.fields.count)*66*66))


func initialize(data: Dictionary, shader: ShaderMaterial, furniture: ShaderMaterial, skin: ShaderMaterial) -> bool:
	finishing = furniture
	portrait = skin
	terrain_materials = [shader,furniture,skin]
	var file := FileAccess.open(path,FileAccess.READ)
	if not file or file.get_length()!=data.bytes or recipes.size()!=LAYERS:
		return false
	sculpt_slots.resize(512)
	for channel in 3:
		var offsets := []
		var chain := int(recipes[0].tail_bytes)
		for row: Dictionary in recipes:
			offsets.append(int(row.tail)+chain*channel)
		var atlas := await transfer.load_bank(file,256,FORMATS[channel],offsets,chain)
		if not atlas:
			return false
		memory += chain*LAYERS
		for target in terrain_materials:
			target.set_shader_parameter("tail_"+NAMES[channel],atlas)
	for side: int in SLOTS:
		var count: int = SLOTS[side]
		var banks := []
		if side==512:
			banks.append(transfer.bank(side,10,count,RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM))
			banks.append(transfer.bank(side,10,count,RenderingDevice.DATA_FORMAT_R8_UNORM))
			for target in [finishing,portrait]:
				target.set_shader_parameter("baked_relief",banks[0].texture)
				target.set_shader_parameter("baked_occlusion",banks[1].texture)
			memory += count*MASK_SIZE*5
		else:
			for channel in 3:
				var bank := transfer.bank(side,2 if side==1024 else 3,count,FORMATS[channel])
				banks.append(bank)
				for target in terrain_materials:
					target.set_shader_parameter(("large_" if side==2048 else "")+NAMES[channel],bank.texture)
			memory += count*(side*side-65536)*4
		pools[side] = banks
		slots[side] = []
		slots[side].resize(count)
	for name in data.fields.maps:
		var row: Dictionary = data.fields.maps[name]
		var side := int(row.side)
		var format := RenderingDevice.DATA_FORMAT_BC4_UNORM_BLOCK if int(row.format)==139 else RenderingDevice.DATA_FORMAT_BC1_RGB_SRGB_BLOCK
		var offsets := []
		for index in int(row.count):
			offsets.append(int(row.offset)+index*int(row.size))
		var layer := await transfer.load_bank(file,side,format,offsets,int(row.size),offsets.size()>1)
		if not layer:
			return false
		memory += int(row.size)*offsets.size()
		shader.set_shader_parameter(name,layer)
	dirty = true
	publish()
	return await transfer.finish()


func publish() -> void:
	if not dirty:
		return
	dirty = false
	revision += 1
	for target: ShaderMaterial in terrain_materials:
		target.set_shader_parameter("surfaces",surfaces)
	finishing.set_shader_parameter("sculpt_slots",sculpt_slots)
	portrait.set_shader_parameter("portrait_slots",Vector3i(sculpt_slots[directory.face_cage.page],
		sculpt_slots[directory.hand_cage.page],sculpt_slots[directory.mantle_cage.page]))


class Read:
	var task := -1
	var key: Variant
	var side: int
	var slot: int
	var size: int
	var at: int
	var data := PackedByteArray()
	var channel := 0
	var mip := 0
	var row := 0
	var cursor := 0
	var ticket := 0
	var cancelled := false

	func load_page(path: String) -> void:
		var file := FileAccess.open(path,FileAccess.READ)
		if file:
			file.seek(at)
			data = file.get_buffer(size)

	func pump(banks: Array, uploads) -> bool:
		if task!=-1:
			if not WorkerThreadPool.is_task_completed(task):
				return false
			WorkerThreadPool.wait_for_task_completion(task)
			task = -1
			cancelled = cancelled or data.size()!=size
		if cancelled or channel==banks.size():
			return uploads.completed>=ticket
		var bank = banks[channel]
		var width := side>>mip
		var height := mini(width,1048576/width)
		var bytes := (MASK_SIZE*(4 if channel==0 else 1)) if side==512 else width*height
		if not uploads.budget.reserve(bytes,0,2):
			return false
		ticket = uploads.submit(bank,slot,data.slice(cursor,cursor+bytes),-1 if side==512 else mip,row,height)
		cursor += bytes
		row += height
		if row==width:
			row = 0
			mip += 1
			if side==512 or mip==bank.levels:
				channel += 1
				mip = 0
		return false


func track(draw: MultiMeshInstance3D, key: String, data: PackedFloat32Array) -> void:
	if not directory.has(key) and not draw.multimesh.mesh.surface_get_material(0) in terrain_materials:
		return
	if not draw.is_inside_tree():
		draw.tree_entered.connect(track.bind(draw,key,data),CONNECT_ONE_SHOT)
		return
	var id := draw.get_instance_id()
	if not tracked.has(id):
		draw.tree_exiting.connect(forget.bind(id),CONNECT_ONE_SHOT)
	var points := PackedVector3Array()
	var radius := 0.
	var box: AABB = draw.multimesh.mesh.get_aabb()
	var mask := 0
	for i in range(0,data.size(),16):
		var pose := Transform3D(Vector3(data[i],data[i+4],data[i+8]),Vector3(data[i+1],data[i+5],data[i+9]),
			Vector3(data[i+2],data[i+6],data[i+10]),Vector3(data[i+3],data[i+7],data[i+11]))
		points.append(pose*box.get_center())
		radius = maxf(radius,(pose*box).size.length()*.5)
		if not directory.has(key) or key.begins_with("stone_"):
			mask |= (1<<(int(data[i+12])&31))|(1<<(int(data[i+13])&31))
	if directory.has(key) and directory[key].has("detail"):
		for code in directory[key].materials:
			match int(code):
				204: mask |= 1<<26|1<<27
				153: mask |= 1<<28
				_: mask |= 1<<23|1<<24|1<<25
	tracked[id] = [draw,key,points,radius,mask]


func forget(id: int) -> void:
	tracked.erase(id)


func prioritize(key: Variant, score: float) -> void:
	demand[key] = maxf(demand.get(key,0.),score)


func layers(mask: int, pixels: float) -> void:
	while mask:
		var i := roundi(log(float(mask&-mask))/log(2.))
		mask &= mask-1
		if i<LAYERS and pixels>96.*surfaces[i].y:
			prioritize(i,pixels/surfaces[i].y)


func scan(viewer, now: int) -> void:
	var camera: Camera3D = viewer.camera
	var eye := camera.get_camera_transform().origin
	var perspective := camera.projection!=Camera3D.PROJECTION_ORTHOGONAL
	var focal: float = viewer.frame_budget.reference_height/(2.*tan(deg_to_rad(camera.fov)*.5) if perspective else camera.size)
	demand.clear()
	for group: Array in tracked.values():
		if not group[0].is_visible_in_tree():
			continue
		var best := 0.
		for p: Vector3 in group[2]:
			var depth := maxf(.1,eye.distance_to(p)-group[3]) if perspective else 1.
			if focal/depth<=best or (depth>group[3] and not camera.is_position_in_frustum(p)):
				continue
			best = focal/depth
		layers(group[4],best)
		var key: String = group[1]
		if best*group[3]>45. and directory.get(key,{}).has("detail"):
			prioritize(key,best*group[3])
			var trim: int = directory[key].trim
			if trim and best*group[3]>120.:
				exposure["portal" if trim==1 else "chalice"] = now+850
	var map = viewer.terrain
	var focus: Vector3 = viewer.detail_center()
	for z in range(maxi(map.lower,int(focus.y)-3),mini(map.upper+1,int(focus.y)+4)):
		for y in range(int(focus.z/16)-2,int(focus.z/16)+3):
			for x in range(int(focus.x/16)-2,int(focus.x/16)+3):
				var block := Vector3i(x,y,z)
				for q: int in map.ranges.get(block,{}):
					var center := Vector3(x*16+(q&1)*8+4,z+.5,y*16+(q>>1)*8+4)
					var distance := maxf(.15,eye.distance_to(eye.clamp(center-Vector3(4,.5,4),center+Vector3(4,.5,4))))
					var pixels := focal/(distance if perspective else 1.)
					if distance>8. and not camera.is_position_in_frustum(center):
						continue
					layers(map.ranges[block][q].get_meta(&"layer_mask",0),pixels)
	for actor in viewer.entities.actors.values():
		if not actor.node.is_visible_in_tree() or (not actor.dwarf and actor.race not in viewer.entities.HUMANOIDS):
			continue
		var distance := eye.distance_to(actor.node.global_position)
		if distance<4. and camera.is_position_in_frustum(actor.node.global_position):
			var span := focal/(maxf(.1,distance) if perspective else 1.)
			prioritize("face_cage",span*.12)
			prioritize("hand_cage",span*.065)
			var mask := 0
			for item in actor.look.get("worn",[]):
				if item.type in ["ITEM_ARMOR_CLOAK","ITEM_ARMOR_CAPE"]:
					prioritize("mantle_cage",span*.32)
				var finish: int = viewer.brushes.resident.finish_for(item)
				mask |= 1<<(28 if finish==5 else (27 if finish==4 else 26))
			layers(mask,span)


func address(key: Variant, slot: int) -> void:
	if key is int:
		surfaces[key].x = float(slot+1)*(-1. if recipes[key].side==2048 else 1.)
	else:
		sculpt_slots[directory[key].page] = slot+1
	dirty = true


func schedule(now: int, budget) -> void:
	var order := demand.keys()
	order.sort_custom(func(a,b): return demand[a]*(1.18 if leases.has(a) else 1.)>demand[b]*(1.18 if leases.has(b) else 1.))
	var keep := {}
	var counts := {1024:0,2048:0,512:0}
	for key in order:
		var side := int(recipes[key].side) if key is int else 512
		if counts[side]>=SLOTS[side] or budget.pressure:
			continue
		counts[side] += 1
		keep[key] = side
		if leases.has(key):
			leases[key].until = now+850
	for key in leases.keys():
		var lease: Dictionary = leases[key]
		if not keep.has(key) and (budget.pressure or now>=lease.until):
			address(key,-1)
			slots[lease.side][lease.slot] = budget.frame+3
			leases.erase(key)
	budget.detail_need = 0.
	for key in keep:
		if not leases.has(key):
			budget.detail_need = maxf(budget.detail_need,demand[key])
	for job: Read in reads:
		job.cancelled = job.cancelled or not keep.has(job.key)
	for key in keep:
		if reads.size()>=budget.detail_reads or budget.upload<256*1024:
			break
		if leases.has(key) or pending.has(key):
			continue
		var side: int = keep[key]
		var slot := -1
		for i in SLOTS[side]:
			var entry: Variant = slots[side][i]
			if entry==null or (entry is int and entry<=budget.frame):
				slot = i
				break
		if slot<0:
			continue
		var job := Read.new()
		job.key = key
		job.side = side
		job.slot = slot
		job.at = int(recipes[key].detail if key is int else directory[key].detail.offset)
		job.size = int(recipes[key].detail_bytes)*3 if key is int else MASK_SIZE*5
		if not budget.queue_read(job.size):
			continue
		slots[side][slot] = true
		pending[key] = true
		job.task = preload("res://scripts/scene_work.gd").add(job.load_page.bind(path),false,"Material detail")
		reads.append(job)


func discard(name: String) -> void:
	var pages: Detail = resident[name]
	finishing.set_shader_parameter(name+"_active",false)
	finishing.set_shader_parameter(name+"_trim",null)
	resident.erase(name)
	pages.release()
	if pages.task!=-1:
		stale.append(pages)


func trim_detail(viewer, budget) -> void:
	var now := Time.get_ticks_msec()
	for i in range(stale.size()-1,-1,-1):
		if WorkerThreadPool.is_task_completed(stale[i].task):
			WorkerThreadPool.wait_for_task_completion(stale[i].task)
			stale[i].finish_read()
			stale.remove_at(i)
	if now>=next_scan:
		next_scan = now+180
		scan(viewer,now)
		schedule(now,budget)
	for job: Read in reads.duplicate():
		if not job.pump(pools[job.side],transfer):
			continue
		reads.erase(job)
		pending.erase(job.key)
		budget.finish_read(job.size)
		if job.cancelled or transfer.failed:
			slots[job.side][job.slot] = budget.frame+3
		else:
			leases[job.key] = {"side":job.side,"slot":job.slot,"until":now+850}
			address(job.key,job.slot)
	publish()
	for name: String in trims:
		if budget.pressure or now>exposure.get(name,0):
			if resident.has(name):
				discard(name)
			continue
		if not resident.has(name):
			var pages := Detail.new()
			var columns := int(trims[name].columns)
			if not pages.claim(budget,columns*columns*Detail.LAYER):
				continue
			pages.load_family(trims[name],path)
			resident[name] = pages
		var family: Detail = resident[name]
		if not family.complete:
			family.pump(budget)
		elif finishing.get_shader_parameter(name+"_trim")!=family.texture:
			finishing.set_shader_parameter(name+"_trim",family.texture)
			finishing.set_shader_parameter(name+"_active",true)


func clear_scene() -> void:
	tracked.clear()
	demand.clear()
	transfer.budget.detail_need = 0.
	for job: Read in reads:
		job.cancelled = true
	exposure.clear()
	next_scan = 0
	for name in resident.keys():
		discard(name)


func close() -> void:
	for job: Read in reads:
		if job.task!=-1:
			WorkerThreadPool.wait_for_task_completion(job.task)
		transfer.budget.finish_read(job.size)
	reads.clear()
	transfer.close()
	clear_scene()
	for page: Detail in stale:
		WorkerThreadPool.wait_for_task_completion(page.task)
		page.finish_read()
	stale.clear()
