extends RefCounted

# One address covers both pigment/height and tangent normal/roughness/AO.
const PATH := "res://.local/fortress.bin"
const PAGES := 84
const CHANNEL := 136*136
const TAIL := 21872 # Includes complete blocks for the 2x2 and 1x1 levels.
const STRIDE := (PAGES*CHANNEL+TAIL)*3
const CAPACITY := 384
const NAMES := ["pigment","orientation","finish"]
const FORMATS := [Image.FORMAT_BPTC_RGBA,Image.FORMAT_RGTC_RG,Image.FORMAT_RGTC_RG]
var diffuse := {}
var reflectance := PackedVector4Array()
var maps: Array[Texture2DArray] = []
var page_table := Image.create_empty(PAGES,23,false,Image.FORMAT_RGF)
var table: ImageTexture
var resident := {}
var wanted := {}
var task := -1
var ready: Array = []
var next_request := 0
var slots := 0
var fading := {}


func initialize(data: Dictionary, shader: ShaderMaterial) -> bool:
	var file := FileAccess.open(PATH,FileAccess.READ)
	if not file or file.get_length()!=int(data.bytes) or data.recipes.size()!=23:
		return false
	var relief := PackedFloat32Array()
	for row: Array in data.recipes:
		var linear := Vector3(row[0],row[1],row[2])
		diffuse[reflectance.size()] = linear*(1.-row[4]/255.)
		reflectance.append(Vector4(linear.x,linear.y,linear.z,row[4]*256+row[3]))
		relief.append(row[5]/3.2)
	shader.set_shader_parameter("relief",relief)
	for channel in 3:
		var images: Array[Image] = []
		for layer in 23:
			file.seek(layer*STRIDE+3*PAGES*CHANNEL+channel*TAIL)
			images.append(Image.create_from_data(128,128,true,FORMATS[channel],file.get_buffer(TAIL)))
		var tail := Texture2DArray.new()
		if tail.create_from_images(images)!=OK:
			return false
		shader.set_shader_parameter(NAMES[channel]+"_tail",tail)
		images.resize(CAPACITY)
		var vacant := PackedByteArray()
		vacant.resize(CHANNEL)
		images.fill(Image.create_from_data(136,136,false,FORMATS[channel],vacant))
		var pool := Texture2DArray.new()
		if pool.create_from_images(images)!=OK:
			return false
		maps.append(pool)
		shader.set_shader_parameter(NAMES[channel]+"_pages",pool)
	table = ImageTexture.create_from_image(page_table)
	shader.set_shader_parameter("material_pages",table)
	return true


func request(terrain, center: Vector3, pixel: float, pressure: bool) -> void:
	wanted.clear()
	if pixel>.018:
		return
	var importance := {}
	var point := Vector3i(center.floor())
	var projection = terrain.brushes.bevels
	var f: float = maxf(1.,projection.focal)
	var pressure_limit := CAPACITY/2 if pressure else CAPACITY
	var predicted := terrain.view.preheat as Dictionary
	var seen := {}
	for z in range(point.y-1,point.y+2):
		for i in 25:
			var x := (point.x>>3)+i%5-2
			var y := (point.z>>3)+i/5-2
			var key := Vector3i(x>>1,y>>1,z)
			var group: Node3D = terrain.ranges.get(key,{}).get((x&1)+2*(y&1))
			if not group or not group.is_visible_in_tree():
				continue
			var center_q := Vector3(x*8+4,z+.5,y*8+4)
			var gap: Vector3 = ((center_q-projection.eye).abs()-Vector3(4,.5,4)).max(Vector3.ZERO)
			var distance := maxf(.3,gap.length())
			var footprint := (1. if projection.ortho else distance)/f
			var weight := minf(1.,16./(distance*distance))*(.35 if predicted.has(key) else 1.)
			var mask := int(group.get_meta(&"layers",0))
			while mask:
				var bit := mask & -mask
				var layer := roundi(log(float(bit))/log(2.))
				mask &= ~bit
				if layer>=23:
					continue
				var need := footprint*(1.6 if layer>=11 else .92)*1024.
				seen[layer] = minf(seen.get(layer,INF),need)
				importance[layer] = float(importance.get(layer,0.))+weight
	# Keep the complete parent chain before admitting a finer footprint.
	# Rank resident siblings together so a turn cannot churn one whole layer.
	var order := importance.keys()
	order.sort_custom(func(a,b):return importance[a]>importance[b])
	for level: int in [2,1,0]:
		if pressure and level==0:
			continue
		var width := 8>>level
		var count := width*width
		for layer: int in order:
			var offset: int = layer*PAGES+[0,64,80][level]
			if seen[layer]>float(2<<level)*(1.18 if resident.has(offset) else 1.):
				continue
			if wanted.size()+count>pressure_limit:
				return
			for j in count:
				wanted[offset+j] = true


func read_pages(keys: Array) -> void:
	var file := FileAccess.open(PATH,FileAccess.READ)
	for key: int in keys:
		file.seek((key/PAGES)*STRIDE+(key%PAGES)*3*CHANNEL)
		var pair := [key]
		for channel in 3:
			pair.append(Image.create_from_data(136,136,false,FORMATS[channel],file.get_buffer(CHANNEL)))
		ready.append(pair)


func tick(budget, terrain, center: Vector3, pixel: float) -> void:
	if budget.frame>=next_request:
		next_request = budget.frame+12
		request(terrain,center,pixel,budget.pressure)
	var changed := false
	for key: int in fading.keys():
		var mix_value := minf(1.,(budget.frame-int(fading[key]))*.125)
		page_table.set_pixel(key%PAGES,key/PAGES,Color(resident[key]+1,mix_value,0))
		changed = true
		if mix_value>=1.:
			fading.erase(key)
	if task>=0:
		if not WorkerThreadPool.is_task_completed(task):
			if changed:
				table.update(page_table)
			return
		WorkerThreadPool.wait_for_task_completion(task)
		task = -1
	while not ready.is_empty():
		var pair: Array = ready.front()
		var key: int = pair[0]
		if not wanted.has(key):
			ready.pop_front()
			continue
		if not budget.reserve(CHANNEL*3,0,2):
			break
		var slot := slots
		if slots==CAPACITY:
			for old: int in resident:
				if not wanted.has(old):
					slot = resident[old]
					page_table.set_pixel(old%PAGES,old/PAGES,Color.BLACK)
					resident.erase(old)
					fading.erase(old)
					break
		else:
			slots += 1
		for channel in 3:
			maps[channel].update_layer(pair[1+channel],slot)
		resident[key] = slot
		fading[key] = budget.frame
		page_table.set_pixel(key%PAGES,key/PAGES,Color(slot+1,0,0))
		changed = true
		ready.pop_front()
	if changed:
		table.update(page_table)
	if ready.is_empty() and wanted.size()>0:
		var keys := []
		for key in wanted:
			if not resident.has(key):
				keys.append(key)
				if keys.size()>=8:
					break
		if not keys.is_empty():
			task = WorkerThreadPool.add_task(read_pages.bind(keys))


func close() -> void:
	if task>=0:
		WorkerThreadPool.wait_for_task_completion(task)
		task = -1
