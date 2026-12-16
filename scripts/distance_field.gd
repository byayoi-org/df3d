extends RefCounted

const Compiler = preload("res://scripts/scene_compiler.gd")
const TABLE_BYTES := 6144*16
const BRICK_BYTES := 1000*4
const PLANES := [16,128,8192]
const BASE := [TABLE_BYTES,TABLE_BYTES+2048*16,TABLE_BYTES+2048*144]
const ARENA := TABLE_BYTES+2048*(144+8192)
var pages := PackedByteArray()
var free := PackedInt32Array()
var slots := {}
var updates := {}
var capacity := 0
var allocated := 0
var table := RID()
var storage := RID()
var rd: RenderingDevice
var modified := {}


func initialize(device: RenderingDevice) -> void:
	rd = device
	pages.resize(TABLE_BYTES)
	table = rd.storage_buffer_create(ARENA)
	rd.buffer_clear(table,0,TABLE_BYTES)
	storage = rd.storage_buffer_create(16)


func reset() -> void:
	free.clear()
	slots.clear()
	updates.clear()
	modified.clear()
	allocated = 0
	if capacity:
		rd.free_rid(storage)
		storage = rd.storage_buffer_create(16)
		capacity = 0
	pages.fill(0)
	rd.buffer_clear(table,0,TABLE_BYTES)


func close() -> void:
	for rid: RID in [table,storage]:
		if rid.is_valid():
			rd.free_rid(rid)


func request(eye: Vector3, budget) -> PackedByteArray:
	var p := Vector3i(eye.floor())
	var limit: int = 8 if budget.pressure or budget.cpu_busy else budget.field_batch
	return Compiler.submit(&"distances",PackedInt32Array([p.x,p.y,p.z,limit*(BRICK_BYTES+20)]).to_byte_array())


func put(index: int, record: PackedByteArray, state: int) -> void:
	var base := index*16
	for axis in 3:
		pages.encode_s32(base+4*axis,record.decode_s32(4*axis))
	pages.encode_u32(base+12,state)
	modified[base>>10] = true


func publish(batch: Array, budget) -> bool:
	for packet: PackedByteArray in batch:
		var i := 0
		while i+20<=packet.size():
			var index := packet.decode_u32(i)
			var state := packet.decode_u32(i+16)
			i += 4
			if slots.has(index):
				free.append(slots[index])
				slots.erase(index)
			updates.erase(index)
			# Revocations precede reuse, including while new allocations wait.
			put(index,packet.slice(i,i+16),0 if state==4 else state)
			if state==4:
				var count: int = BRICK_BYTES+PLANES[index>>11]
				updates[index] = packet.slice(i,i+16+count)
				i += count
			i += 16
	var required := maxi(0,allocated+updates.size()-free.size())
	if required>capacity:
		var target := mini(6144,maxi(128,maxi(capacity*2,required)))
		var growth := (target-capacity)*BRICK_BYTES
		if budget.reserve(0,growth,1):
			var next := rd.storage_buffer_create(target*BRICK_BYTES)
			if next.is_valid():
				if capacity:
					rd.buffer_copy(storage,next,0,0,capacity*BRICK_BYTES)
				rd.free_rid(storage)
				storage = next
				capacity = target
	for index in updates.keys():
		if free.is_empty() and allocated>=capacity:
			break
		var planes: int = PLANES[index>>11]
		if not budget.reserve(BRICK_BYTES+planes,0,1):
			break
		var slot := allocated
		if free.is_empty():
			allocated += 1
		else:
			slot = free[-1]
			free.resize(free.size()-1)
		var packet: PackedByteArray = updates[index]
		var offset: int = BASE[index>>11]+(index%2048)*planes
		if rd.buffer_update(storage,slot*BRICK_BYTES,BRICK_BYTES,packet.slice(16,16+BRICK_BYTES))!=OK or rd.buffer_update(table,offset,planes,packet.slice(16+BRICK_BYTES))!=OK:
			free.append(slot)
			break
		put(index,packet,4+slot)
		slots[index] = slot
		updates.erase(index)
	if modified.is_empty():
		return false
	for block: int in modified:
		var start := block*1024
		rd.buffer_update(table,start,1024,pages.slice(start,start+1024))
	modified.clear()
	return true
