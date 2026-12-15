extends "res://scripts/world.gd"

var stage:=0
var first:=""
var initial_revision:=""
var frames:=0
var started:=false


func _process(dt:float) -> bool:
	if not ready:
		return false
	super._process(dt)
	frames+=1
	if frames>4000 or edit_failed or stream.failed:
		push_error("Edit timeout or failure")
		quit(1)
		return false
	if edit_job.is_started() or edit_pending!="" or not pending.is_empty() or stream.active!=0 or settled<6:
		return false
	var cell:=Vector3i(10176,1558,10122)
	var ok:=false
	match stage:
		0:
			first=current_manifest.digest
			initial_revision=revision
			ok=edit_cell(cell,0)
		1:
			if current_manifest.digest==first or not scene.liquid:
				push_error("Missing edit or water response")
				quit(1)
				return false
			initial_revision=revision
			ok=edit_cell(cell,0)
		2:
			if initial_revision!=revision:
				push_error("No-op created revision")
				quit(1)
				return false
			if absf(scene.liquid.initial-total_mass())>.0001:
				push_error("Lost liquid during live edit")
				quit(1)
				return false
			ok=edit_cell(cell,0,true)
		3:
			var same:bool=first==current_manifest.digest and not scene.liquid
			print(JSON.stringify({"restored":same,"pages":stream.resident.size(),"frames":frames,"inherited":stream.inherited}))
			quit(int(not same))
			return false
	if not ok:
		push_error("Unable to start edit")
		quit(1)
	stage+=1
	return false


func total_mass() -> float:
	var total:=0.
	for q in scene.liquid.wet:
		total+=scene.liquid.wet[q]
	return total

