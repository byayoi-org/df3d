extends RefCounted

const Compiler = preload("res://scripts/scene_compiler.gd")
var visible := {}
var submitted := {}
const STEPS := [Vector3i.RIGHT,Vector3i.LEFT,Vector3i.UP,Vector3i.DOWN,Vector3i.FORWARD,Vector3i.BACK]
var revision := 0
var last := PackedByteArray()
var indoor := false


func update(camera: Camera3D, walking: bool, enclosed: bool, upper: int) -> void:
	var prior := indoor
	indoor = walking and enclosed
	var request := Compiler.matrix(camera)
	request.append_array(PackedInt32Array([-1 if walking else upper]).to_byte_array())
	if request==last and prior==indoor:
		return
	last = request
	var result := Compiler.submit(&"view",request).to_int32_array()
	var pages := {}
	for i in range(0,result.size(),3):
		pages[Vector3i(result[i],result[i+1],result[i+2])] = true
	if pages!=visible or prior!=indoor:
		visible = pages
		submitted = {}
		if indoor:
			for p: Vector3i in visible:
				submitted[p] = true
				for d: Vector3i in STEPS:
					submitted[p+d] = true
		revision += 1


func admits(page: Vector3i) -> bool:
	return submitted.is_empty() or submitted.has(page)


func terrain_range(key: Vector3i, quadrant: int) -> bool:
	return admits(Vector3i(key.x*2+(quadrant&1),key.y*2+(quadrant>>1),key.z))
