extends RefCounted


static func limit(operation: int) -> void:
	ClassDB.class_call_static(&"FortressScene",&"permits",PackedInt32Array([operation]).to_byte_array())


static func consume(job: Callable) -> void:
	limit(0)
	job.call()
	limit(-1)


static func add(job: Callable, priority: bool, label: String) -> int:
	return WorkerThreadPool.add_task(consume.bind(job),priority,label)
