extends RefCounted

const Compiler = preload("res://scripts/scene_compiler.gd")
var visible := {}
var submitted := {}
var changed: Array[Vector3i] = []
var all_changed := false
const STEPS := [Vector3i.RIGHT,Vector3i.LEFT,Vector3i.UP,Vector3i.DOWN,Vector3i.FORWARD,Vector3i.BACK]
var revision := 0
var last := PackedByteArray()
var indoor := false


func update(camera: Camera3D, enclosed: bool) -> void:
	if not enclosed:
		if indoor:
			indoor = false
			visible = {}
			submitted = {}
			last.clear()
			all_changed = true
			revision += 1
		return
	var request := Compiler.matrix(camera)
	if request==last:
		return
	last = request
	var result := Compiler.submit(&"view",request).to_int32_array()
	var pages := {}
	for i in range(0,result.size(),3):
		pages[Vector3i(result[i],result[i+1],result[i+2])] = true
	if pages!=visible or not indoor:
		indoor = true
		visible = pages
		var prior := submitted
		submitted = {}
		for p: Vector3i in visible:
			submitted[p] = true
			for d: Vector3i in STEPS:
				submitted[p+d] = true
		# An empty set admits everything. Only crossing that boundary
		# requires updating the entire resident scene.
		all_changed = prior.is_empty()!=submitted.is_empty()
		changed.clear()
		if not all_changed:
			for p: Vector3i in prior:
				if not submitted.has(p):
					changed.append(p)
			for p: Vector3i in submitted:
				if not prior.has(p):
					changed.append(p)
		revision += 1


func admits(page: Vector3i) -> bool:
	return submitted.is_empty() or submitted.has(page)


func terrain_range(key: Vector3i, quadrant: int) -> bool:
	return admits(Vector3i(key.x*2+(quadrant&1),key.y*2+(quadrant>>1),key.z))
