extends RefCounted

# Every layer has its own gutter and complete mip tail. Allocate storage on
# the render thread and expose it to materials only after the last update.
const SIDE := 512
const INTERIOR := 480
const LAYER := int((SIDE*SIDE*4-1)/3.)
# Texture2DArrayRD requires at least two physical layers, even for a single page.
const MIN_LAYERS := 2
var texture := Texture2DArrayRD.new()
var source: Array[PackedByteArray] = []
var next := 0
var queued := false
var complete := false
var disposed := false
var rid: RID
var task := -1
var columns := 0
var directory := false
var allocated := false
var fail_until := 0
var reserved := 0
var limits
var submitted := 0
var memory := 0


func claim(budget, bytes: int) -> bool:
	if not budget.queue_read(bytes):
		return false
	reserved = bytes
	limits = budget
	return true


func finish_read() -> void:
	if reserved:
		limits.finish_read(reserved)
		reserved = 0


func split(image: Image) -> void:
	var count := ceili(float(image.get_width())/INTERIOR)
	columns = count
	for row in count:
		for col in count:
			var page := Image.create_empty(SIDE,SIDE,false,Image.FORMAT_R8)
			var origin := Vector2i(col,row)*INTERIOR-Vector2i(16,16)
			var bounds := Rect2i(origin,Vector2i(SIDE,SIDE)).intersection(Rect2i(Vector2i.ZERO,image.get_size()))
			page.blit_rect(image,bounds,bounds.position-origin)
			page.generate_mipmaps()
			source.append(page.get_data())


func from_file(offset: int, count: int, path: String) -> void:
	var file := FileAccess.open(path,FileAccess.READ)
	file.seek(offset)
	columns = count
	for i in count*count:
		source.append(file.get_buffer(LAYER))


func load_family(record: Dictionary, path: String) -> void:
	task = preload("res://scripts/scene_work.gd").add(from_file.bind(int(record.offset),int(record.columns),path),false,"Craft surface")


func upload(first: int, last: int, layers: int) -> void:
	var rd := RenderingServer.get_rendering_device()
	if not rid.is_valid():
		var format := RDTextureFormat.new()
		format.texture_type = RenderingDevice.TEXTURE_TYPE_2D_ARRAY
		format.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM if directory else RenderingDevice.DATA_FORMAT_R8_UNORM
		format.width = SIDE
		format.height = SIDE
		format.array_layers = maxi(MIN_LAYERS,layers)
		format.mipmaps = 1 if directory else 10
		format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT|RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		rid = rd.texture_create(format,RDTextureView.new())
	if not rid.is_valid():
		ack.call_deferred(first,false,false)
		return
	for i in range(first,last):
		if rd.texture_update(rid,i,source[i])!=OK:
			ack.call_deferred(i,true,false)
			return
	if last==layers:
		texture.texture_rd_rid = rid
	ack.call_deferred(last,true,true)


func ack(index: int, resident: bool, ok: bool) -> void:
	queued = false
	limits.complete_transfer(submitted)
	submitted = 0
	allocated = resident
	next = index
	if not ok:
		fail_until = Time.get_ticks_msec()+250
	if disposed or next==source.size():
		complete = not disposed and ok
		source.clear()
		finish_read()


func pump(budget) -> void:
	if task!=-1:
		if not WorkerThreadPool.is_task_completed(task):
			return
		WorkerThreadPool.wait_for_task_completion(task)
		task = -1
		if source.is_empty():
			finish_read()
	if disposed or complete or queued or next>=source.size() or Time.get_ticks_msec()<fail_until:
		return
	var first := next
	var bytes := SIDE*SIDE*4 if directory else LAYER
	var storage := bytes*maxi(MIN_LAYERS,source.size())
	while next<mini(first+4,source.size()) and budget.reserve(bytes,storage if not allocated and not next else 0,2):
		next += 1
	if first!=next:
		queued = true
		limits = budget
		submitted = (next-first)*bytes
		memory = storage
		budget.submit_transfer(submitted)
		RenderingServer.call_on_render_thread(upload.bind(first,next,source.size()))


func retire() -> void:
	texture.texture_rd_rid = RID()
	if rid.is_valid():
		RenderingServer.get_rendering_device().free_rid(rid)
		rid = RID()


func release() -> void:
	disposed = true
	if task<0 and not queued:
		finish_read()
	if memory:
		limits.retire(memory)
		memory = 0
	if next or allocated or queued:
		RenderingServer.call_on_render_thread(retire)
