extends RefCounted

# Packed structures shared with native/stream.hpp. Only complete batches reach the scene.
const MAGIC := 0x44334644
const Compiler = preload("res://scripts/scene_compiler.gd")
const AREA := 21
const TOUR_RADIUS := 64
const PATCH := 0
const ERASE := 2
const UNAVAILABLE := 3
var reader_path := "res://.local/reader.exe" if OS.get_name() == "Windows" else "res://.local/reader"
var child: Dictionary
var next_attempt := 0
var worker := Thread.new()
var lock := Mutex.new()
var stopping := false
var incoming: Array = []
var queued := 0
var epoch := 0
var corridor := Vector3.INF
var generation := 0
var next_focus := 0
var tick := 0
var sent := {}
var waiting := {}
var focus_blocks := {}
var latencies: Array[int] = []
var lead := .45
var last_center := Vector3.INF
var last_request := 0
var exit_cursor := 0
signal message(kind: int, mode: int, payload: Variant)
signal committed
signal offline(reason: String)


const Work = preload("res://scripts/scene_work.gd")


var luminous := {}


func drain(pipe: FileAccess) -> void:
	var changes := preload("res://scripts/scene_changes.gd").new()
	changes.luminous = luminous
	while true:
		lock.lock()
		var done := stopping
		var full := queued > 8388608 or incoming.size()>=3
		lock.unlock()
		if done:
			return
		if full:
			OS.delay_msec(10)
			continue
		var part := pipe.get_buffer(65536)
		if part.is_empty():
			OS.delay_msec(3)
			continue
		Work.limit(0)
		var packet := Compiler.submit(&"feed",part)
		if packet.size()==1:
			Work.limit(-1)
			return
		var cursor := 0
		while cursor<packet.size():
			var start := cursor
			var token := packet.slice(cursor,cursor+16)
			var session := packet.decode_u64(cursor)
			var frame := packet.decode_u32(cursor+16)
			var request_id := packet.decode_u64(cursor+20)
			var count := packet.decode_u32(cursor+28)
			cursor += 32
			var rows := []
			for i in count:
				var n := packet.decode_u32(cursor+2)
				var kind := packet[cursor]
				var mode := packet[cursor+1]
				if mode!=UNAVAILABLE or kind in [65,83]:
					rows.append([kind,mode,changes.prepare(session,kind,mode,packet.slice(cursor+6,cursor+6+n))])
				cursor += 6+n
			lock.lock()
			incoming.append([session,rows,frame,request_id,cursor-start,token])
			queued += cursor-start
			lock.unlock()
		Work.limit(-1)


func request(data: PackedByteArray, center: Vector3, radius: int, below: int, above: int, category: int) -> void:
	var start := 21 + data[20] * AREA
	data.encode_s32(start, floori(center.x))
	data.encode_s32(start+4, floori(center.z))
	data.encode_s32(start+8, floori(center.y))
	data.encode_u16(start+12, radius)
	data.encode_u16(start+14, below)
	data.encode_u16(start+16, above)
	data.encode_u16(start+18, 650)
	data[start+20] = category
	data[20] += 1


func focus(center: Vector3, radius: int, target: Variant, rooms, tour_height: int) -> void:
	var now := Time.get_ticks_msec()
	if child.is_empty() or not epoch or now < next_focus:
		return
	next_focus = now + 100
	corridor = Vector3.INF
	generation += 1
	var data := PackedByteArray()
	data.resize(21 + 4 * AREA)
	data.encode_u32(0, MAGIC)
	data.encode_u64(4, epoch)
	data.encode_u64(12, generation)
	if tour_height>0:
		var level := clampi(floori(center.y),0,tour_height-1)
		request(data,center,TOUR_RADIUS,level,tour_height-1-level,0)
	else:
		request(data,center,clampi(radius,16,512),5,6,0)
	if last_center.is_finite():
		var velocity := (center-last_center) * (1000.0 / maxi(now-last_request, 1))
		if velocity.length_squared() > .01 and velocity.length_squared() < 4096:
			var path := velocity.normalized()*clampf(velocity.length()*lead+2.,2.,32.)
			var destination: Vector3 = rooms.predict(center,path)
			if destination.distance_squared_to(center)>.01:
				corridor = destination
				request(data,destination,16,3,4,1)
	if target != null:
		request(data, Vector3(target.x,target.z,target.y), 16, 3, 4, 2)
	if rooms.exits.size():
		request(data, rooms.exits[exit_cursor % rooms.exits.size()], 6, 3, 3, 3)
		exit_cursor += 1
	last_center = center
	last_request = now
	sent[generation] = now
	focus_blocks[generation] = Vector3i(floori(center.x/8.),floori(center.z/8.),floori(center.y))
	sent.erase(generation-64)
	waiting.erase(generation-64)
	focus_blocks.erase(generation-64)
	child.stdio.store_buffer(data)


func coverage(terrain) -> void:
	for id in waiting.keys():
		var page: Vector3i = focus_blocks[id]
		var key := Vector3i(page.x>>1,page.y>>1,page.z)
		var q := (page.x&1)+2*(page.y&1)
		if not terrain.observed.has(key):
			continue
		if terrain.blocks.has(key):
			if not terrain.ranges.get(key,{}).has(q) or terrain.dirty.get(key,0)&(1<<q):
				continue
		waiting.erase(id)
		focus_blocks.erase(id)
		acknowledge(id)


func acknowledge(id: int) -> void:
	if not sent.has(id):
		return
	latencies.append(Time.get_ticks_msec() - int(sent[id]))
	sent.erase(id)
	if latencies.size() > 32:
		latencies.pop_front()
	var ordered := latencies.duplicate()
	ordered.sort()
	lead = clampf(ordered[ceili(.9 * ordered.size())-1] * .001, .1, 3.0)


func poll(publish := true) -> void:
	if child.is_empty():
		if Time.get_ticks_msec() < next_attempt:
			return
		next_attempt = Time.get_ticks_msec() + 2000
		var launcher := "run.cmd" if OS.get_name() == "Windows" else "./run.sh"
		if not FileAccess.file_exists(reader_path):
			offline.emit("缺少采集器，请运行 " + launcher)
			return
		child = OS.execute_with_pipe(ProjectSettings.globalize_path(reader_path), [], false)
		if child.is_empty():
			offline.emit("无法启动采集器，请运行 " + launcher)
			return
		stopping = false
		worker.start(drain.bind(child.stdio))
	if not publish:
		return
	var deadline := Time.get_ticks_usec() + 800
	while true:
		lock.lock()
		if incoming.is_empty():
			lock.unlock()
			break
		var batch: Array = incoming.pop_front()
		queued -= batch[4]
		lock.unlock()
		if epoch != batch[0]:
			last_center = Vector3.INF
			sent.clear()
			waiting.clear()
			focus_blocks.clear()
			latencies.clear()
		if Compiler.submit(&"commit",batch[5])!=PackedByteArray([1]):
			close()
			offline.emit("场景批次中断，正在重连")
			return
		epoch = batch[0]
		tick = batch[2]
		if sent.has(batch[3]):
			waiting[batch[3]] = true
		for row in batch[1]:
			message.emit(row[0], row[1], row[2])
		committed.emit()
		if Time.get_ticks_usec() >= deadline:
			break
	if not child.is_empty() and (not worker.is_alive() or not OS.is_process_running(child.pid)):
		close()
		offline.emit("采集器已退出，正在重连")


func close() -> void:
	lock.lock()
	stopping = true
	lock.unlock()
	if worker.is_started():
		worker.wait_to_finish()
		Compiler.submit(&"disconnect_stream")
	if not child.is_empty():
		child.stdio.close()
		child.stderr.close()
		if OS.is_process_running(child.pid):
			OS.kill(child.pid)
		child.clear()
	epoch = 0
	corridor = Vector3.INF
	queued = 0
	incoming.clear()
