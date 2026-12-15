extends RefCounted

# The only IPC channel is the reader child's stdout. Drain it independently of
# render FPS; a full first sweep can exceed the kernel's pipe capacity many times.
var child: Dictionary
var next_attempt := 0
var worker := Thread.new()
var lock := Mutex.new()
var stopping := false
var incoming: Array[PackedByteArray] = []
var queued := 0
signal message(kind: int, payload: PackedByteArray)
signal offline(reason: String)


func drain(pipe: FileAccess) -> void:
	var pending := PackedByteArray()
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
		while pending.size() - cursor >= 4:
			var n := pending.decode_u32(cursor)
			if n < 1 or n > 128 * 1024 * 1024:
				return
			if pending.size() - cursor < 4 + n:
				break
			var packet := pending.slice(cursor + 4, cursor + 4 + n)
			lock.lock()
			incoming.append(packet)
			queued += n
			lock.unlock()
			cursor += 4 + n
		if cursor:
			pending = pending.slice(cursor)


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
	lock.lock()
	var frames := incoming
	incoming = []
	queued = 0
	lock.unlock()
	for data in frames:
		message.emit(data[0], data.slice(1))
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
	queued = 0
	incoming.clear()
