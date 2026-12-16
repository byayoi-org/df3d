extends RefCounted

# Storage images which are never exposed to materials and never read as
# history. Reuse is ordered by command submission on the rendering thread.
const LIMIT := 32*1024*1024
var slots := {}
var live := {}
var idle := 0
var rd: RenderingDevice


func acquire(desc: RDTextureFormat, bytes: int) -> RID:
	var key := Vector4i(desc.width,desc.height,desc.format,desc.usage_bits)
	var available: Array = slots.get(key,[])
	if not available.is_empty():
		var entry: Array = available.pop_back()
		idle -= bytes
		live[entry[0]] = [key,bytes]
		return entry[0]
	var rid := rd.texture_create(desc,RDTextureView.new())
	if rid.is_valid():
		live[rid] = [key,bytes]
	return rid


func release(rid: RID, cache: bool) -> void:
	if not rid.is_valid():
		return
	if not live.has(rid):
		rd.free_rid(rid)
		return
	var entry: Array = live[rid]
	live.erase(rid)
	if not cache or idle+int(entry[1])>LIMIT:
		rd.free_rid(rid)
		return
	idle += entry[1]
	slots.get_or_add(entry[0],[]).append([rid,entry[1],Time.get_ticks_msec()+1250])


func trim(all: bool) -> void:
	if not idle:
		return
	var now := Time.get_ticks_msec()
	for key in slots.keys():
		var entries: Array = slots[key]
		while not entries.is_empty() and (all or entries.front()[2]<=now):
			var entry: Array = entries.pop_front()
			rd.free_rid(entry[0])
			idle -= entry[1]
		if entries.is_empty():
			slots.erase(key)
