extends RefCounted

const STRIP := 1048576
var tree: SceneTree
var budget
var banks := []
var failed := false
var staging := {}
var sequence := 0
var completed := 0
var ready := 0


class Bank:
	var texture: Texture
	var rid := RID()
	var side: int
	var levels: int
	var layers: int
	var format: RenderingDevice.DataFormat
	var layered := true

	func descriptor(width: int, height: int, mips: int, array: bool) -> RDTextureFormat:
		var desc := RDTextureFormat.new()
		desc.texture_type = RenderingDevice.TEXTURE_TYPE_2D_ARRAY if array else RenderingDevice.TEXTURE_TYPE_2D
		desc.width = width
		desc.height = height
		desc.array_layers = layers if array else 1
		desc.format = format
		desc.mipmaps = mips
		desc.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT|RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT|RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT|RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
		return desc


func begin(root: SceneTree, limits) -> void:
	tree = root
	budget = limits
	budget.begin()


func admit(size: int) -> void:
	while Time.get_ticks_usec()-budget.start>=(4800 if budget.loading else 1500) or not budget.reserve(size,0,0,true):
		await tree.process_frame
		budget.begin()


func bank(side: int, levels: int, count: int, format: RenderingDevice.DataFormat, array := true) -> Bank:
	var target := Bank.new()
	target.format = format
	target.layers = count
	target.layered = array
	target.side = side
	target.levels = levels
	target.texture = Texture2DArrayRD.new() if array else Texture2DRD.new()
	banks.append(target)
	RenderingServer.call_on_render_thread(allocate.bind(target))
	return target


func allocate(target: Bank) -> void:
	var rd := RenderingServer.get_rendering_device()
	target.rid = rd.texture_create(target.descriptor(target.side,target.side,target.levels,target.layered),RDTextureView.new())
	if target.rid.is_valid():
		target.texture.texture_rd_rid = target.rid
	allocated.call_deferred(target.rid.is_valid())


func allocated(ok: bool) -> void:
	ready += 1
	failed = failed or not ok


func submit(target: Bank, layer: int, bytes: PackedByteArray, mip := -1, row := 0, height := 0) -> int:
	sequence += 1
	budget.submit_transfer(bytes.size())
	RenderingServer.call_on_render_thread(upload.bind(target,layer,bytes,mip,row,height,budget.frame%3,sequence))
	return sequence


func upload(target: Bank, layer: int, bytes: PackedByteArray, mip: int, row: int, height: int, ring: int, ticket: int) -> void:
	var rd := RenderingServer.get_rendering_device()
	var ok := target.rid.is_valid()
	var allocation := 0
	if ok and mip<0:
		ok = rd.texture_update(target.rid,layer,bytes)==OK
	elif ok:
		var width := target.side>>mip
		var key := Vector4i(width,height,target.format,ring)
		if not staging.has(key):
			var rid := rd.texture_create(target.descriptor(width,height,1,false),RDTextureView.new())
			if rid.is_valid():
				staging[key] = rid
				allocation = bytes.size()
		ok = staging.has(key) and rd.texture_update(staging[key],0,bytes)==OK
		if ok:
			ok = rd.texture_copy(staging[key],target.rid,Vector3.ZERO,Vector3(0,row,0),Vector3(width,height,1),0,mip,0,layer)==OK
	done.call_deferred(ticket,bytes.size(),ok,allocation)


func done(ticket: int, bytes: int, ok: bool, allocation: int) -> void:
	budget.complete_transfer(bytes)
	if allocation:
		budget.reserve_materials(allocation)
	completed = ticket
	failed = failed or not ok


func load_bank(file: FileAccess, side: int, format: RenderingDevice.DataFormat, offsets: Array, chain: int, layered := true) -> Texture:
	var target := bank(side,roundi(log(side)/log(2.))+1,offsets.size(),format,layered)
	for i in offsets.size():
		file.seek(int(offsets[i]))
		if chain<=STRIP*2:
			await admit(chain)
			var bytes := file.get_buffer(chain)
			if bytes.size()!=chain or failed:
				return null
			submit(target,i,bytes)
			continue
		for mip in target.levels:
			var width := side>>mip
			var pitch := maxi(width,4)>>1
			var rows := maxi(4,STRIP/pitch)
			for row in range(0,width,rows):
				var height := mini(rows,width-row)
				var size := maxi(height,4)*pitch
				await admit(size)
				submit(target,i,file.get_buffer(size),mip,row,height)
	return target.texture


func finish() -> bool:
	while (ready<banks.size() or completed<sequence) and not failed:
		await tree.process_frame
		budget.begin()
	return not failed


func dispose() -> void:
	var rd := RenderingServer.get_rendering_device()
	for target: Bank in banks:
		target.texture.texture_rd_rid = RID()
		if target.rid.is_valid():
			rd.free_rid(target.rid)
	for rid: RID in staging.values():
		rd.free_rid(rid)
	banks.clear()
	staging.clear()


func close() -> void:
	RenderingServer.call_on_render_thread(dispose)
