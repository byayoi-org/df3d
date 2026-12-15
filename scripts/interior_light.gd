extends RefCounted

# This is a display setting, consumed only after saving the clean HDR scene.
var visible := false
var position := Vector3.ZERO


func track(eye: Vector3, probes, upper: int, explicit := false) -> void:
	var cell := Vector3i(eye.floor())
	visible = probes.under_visible_roof(cell, upper)
	if explicit:
		var i: int = probes.local_index(cell)
		visible = i >= 0 and not probes.blocked(cell) and probes.base[4*i+3] == 0
	if visible:
		position = Vector3(eye.x,cell.y,eye.z)
