extends RefCounted

# The same Texture resource is referenced by props, the voxel material
# and its continuous copy. Replace a complete mip chain in that resource
# only after all of its layers have arrived.
const MIB := 1024*1024
const TARGET := 2048*MIB
var groups := []
var total := 0
var task := -1
var current: Dictionary
var incoming: Array[Image] = []
var coarse := false
var last_change := 0
var next_poll := 0
var credit := 0


func register(texture: Texture, refs: Array, metadata: Dictionary, formats: Dictionary) -> void:
	var full := []
	var reduced := []
	var size := 0
	var low := 0
	for ref in refs:
		var info: Dictionary = metadata[ref]
		var width := int(info.width)
		var height := int(info.height)
		var block := 8 if int(info.format) in [131,132,139] else 16
		var format: int = formats[int(info.format)]
		var start := int(info.offset)
		var length := int(info.size)
		full.append([width,height,format,start,length])
		size += length
		while maxi(width,height)>512:
			var skip := ((width+3)/4)*((height+3)/4)*block
			start += skip
			length -= skip
			width = maxi(1,width/2)
			height = maxi(1,height/2)
		reduced.append([width,height,format,start,length])
		low += length
	total += size
	if low<size:
		groups.append({"texture":texture,"full":full,"low":reduced,"size":size,"minimum":low,"reduced":false,"failed":false})


func read_layers(layers: Array) -> void:
	var file := FileAccess.open("res://.local/assets.bin",FileAccess.READ)
	if not file:
		return
	for layer in layers:
		file.seek(layer[3])
		var data := file.get_buffer(layer[4])
		if data.size()!=layer[4]:
			return
		var image := Image.create_from_data(layer[0],layer[1],true,layer[2],data)
		if not image or image.is_empty():
			return
		incoming.append(image)


func close() -> void:
	if task>=0:
		WorkerThreadPool.wait_for_task_completion(task)
		task = -1


func tick(budget) -> void:
	credit = mini(credit+2*MIB,128*MIB)
	var now := Time.get_ticks_msec()
	if task>=0:
		if not WorkerThreadPool.is_task_completed(task):
			return
		close()
		if incoming.size()!=current.full.size():
			current.failed = true
		elif coarse or (not budget.pressure and budget.headroom>=current.size+128*MIB):
			if current.texture is Texture2DArray:
				current.failed = current.texture.create_from_images(incoming)!=OK
			else:
				current.texture.set_image(incoming[0])
			if not current.failed:
				total += (current.minimum-current.size)*(1 if coarse else -1)
				current.reduced = coarse
				last_change = now
		incoming = []
		current = {}
		return
	if now<next_poll or not budget.sample_id:
		return
	next_poll = now+125
	coarse = budget.pressure or total>TARGET
	if not coarse and (now-last_change<1000 or budget.headroom<512*MIB or budget.mean>14.):
		return
	var best := 0
	for entry in groups:
		if entry.reduced==coarse or entry.failed:
			continue
		var change: int = entry.size-entry.minimum
		var required: int = entry.minimum if coarse else entry.size
		if required>credit:
			continue
		if coarse:
			if budget.limit-budget.usage<required+8*MIB and required>2*MIB:
				continue
		elif total+change>TARGET or budget.headroom<required+128*MIB:
			continue
		# Evict high mips from individual model textures first. Keep the
		# shared terrain layers until smaller resources no longer suffice.
		var priority := change
		if (entry.texture is Texture2DArray)!=coarse:
			priority += TARGET
		if priority>best:
			current = entry
			best = priority
	if best:
		credit -= current.minimum if coarse else current.size
		task = WorkerThreadPool.add_task(read_layers.bind(current.low if coarse else current.full),false,"Resident textures")
