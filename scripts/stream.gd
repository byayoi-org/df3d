extends RefCounted

# Packed structures shared with native/stream.hpp. Only complete batches reach the scene.
const MAGIC := 0x44334644
const HEADER := 34
const AREA := 21
const PATCH := 0
const ERASE := 2
const UNAVAILABLE := 3
var child: Dictionary
var next_attempt := 0
var worker := Thread.new()
var lock := Mutex.new()
var stopping := false
var incoming: Array = []
var queued := 0
var epoch := 0
var generation := 0
var next_focus := 0
var tick := 0
var sent := {}
var latencies: Array[int] = []
var lead := .45
var last_center := Vector3.INF
var last_request := 0
var exit_cursor := 0
signal message(kind: int, mode: int, payload: PackedByteArray)
signal committed
signal offline(reason: String)


func drain(pipe: FileAccess) -> void:
	var pending := PackedByteArray()
	var records: Array = []
	var sequence := 0
	var session := 0
	var size := 0
	while true:
		lock.lock()
		var done := stopping
		var full := queued > 8388608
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
		pending.append_array(part)
		var cursor := 0
		while pending.size() - cursor >= HEADER:
			var n := pending.decode_u32(cursor + 30)
			if pending.decode_u32(cursor) != MAGIC or n > 128 * 1024 * 1024:
				return
			if pending.size() - cursor < HEADER + n:
				break
			var kind := pending[cursor + 4]
			var mode := pending[cursor + 5]
			var batch_epoch := pending.decode_u64(cursor + 6)
			var batch_sequence := pending.decode_u64(cursor + 14)
			if not records.is_empty() and (session != batch_epoch or sequence != batch_sequence):
				return
			session = batch_epoch
			sequence = batch_sequence
			cursor += HEADER
			var payload := pending.slice(cursor, cursor + n)
			cursor += n
			size += HEADER + n
			if kind != 33: # !
				records.append([kind, mode, payload])
				continue
			if n != 24 + AREA or payload.decode_u32(0) != records.size():
				return
			lock.lock()
			incoming.append([session, records, payload.decode_u32(8), payload.decode_u64(16 + AREA), size])
			queued += size
			lock.unlock()
			records = []
			size = 0
		if cursor:
			pending = pending.slice(cursor)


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


func focus(center: Vector3, radius: int, target: Variant, rooms) -> void:
	var now := Time.get_ticks_msec()
	if child.is_empty() or not epoch or now < next_focus:
		return
	next_focus = now + 100
	generation += 1
	var data := PackedByteArray()
	data.resize(21 + 4 * AREA)
	data.encode_u32(0, MAGIC)
	data.encode_u64(4, epoch)
	data.encode_u64(12, generation)
	request(data, center, clampi(radius, 16, 512), 5, 6, 0)
	if last_center.is_finite():
		var velocity := (center-last_center) * (1000.0 / maxi(now-last_request, 1))
		if velocity.length_squared() > .01 and velocity.length_squared() < 4096:
			var path := velocity.normalized()*clampf(velocity.length()*lead+1.25,1.25,7.5)
			var destination: Vector3 = rooms.predict(center,path)
			if destination.distance_squared_to(center)>.01:
				request(data,destination,8,3,3,1)
	if target != null:
		request(data, Vector3(target.x,target.z,target.y), 5, 2, 2, 2)
	if rooms.exits.size():
		request(data, rooms.exits[exit_cursor % rooms.exits.size()], 6, 3, 3, 3)
		exit_cursor += 1
	last_center = center
	last_request = now
	sent[generation] = now
	sent.erase(generation - 64)
	child.stdio.store_buffer(data)


func acknowledge(id: int) -> void:
	if not sent.has(id):
		return
	latencies.append(Time.get_ticks_msec() - int(sent[id]))
	sent.erase(id)
	if latencies.size() > 32:
		latencies.pop_front()
	var ordered := latencies.duplicate()
	ordered.sort()
	lead = clampf(ordered[floori(.9 * ordered.size())] * .001 + .25, .35, 2.0)


func poll() -> void:
	if child.is_empty():
		if Time.get_ticks_msec() < next_attempt:
			return
		next_attempt = Time.get_ticks_msec() + 2000
		var windows := OS.get_name() == "Windows"
		var path := "res://.local/reader.exe" if windows else "res://.local/reader"
		var launcher := "run.cmd" if windows else "run.sh"
		if not FileAccess.file_exists(path):
			offline.emit("缺少采集器，请运行 " + launcher)
			return
		child = OS.execute_with_pipe(ProjectSettings.globalize_path(path), [], false)
		if child.is_empty():
			offline.emit("无法启动采集器，请运行 " + launcher)
			return
		stopping = false
		worker.start(drain.bind(child.stdio))
	var deadline := Time.get_ticks_usec() + 1500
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
		epoch = batch[0]
		tick = batch[2]
		acknowledge(batch[3])
		for row in batch[1]:
			if row[1] != UNAVAILABLE or row[0] in [65, 83]:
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
	if not child.is_empty():
		child.stdio.close()
		child.stderr.close()
		if OS.is_process_running(child.pid):
			OS.kill(child.pid)
		child.clear()
	epoch = 0
	queued = 0
	incoming.clear()
