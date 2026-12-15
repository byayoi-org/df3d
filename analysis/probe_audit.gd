extends SceneTree

# Exercise the viewer's actual light selection and probe upload without polling DF.
# Counts CPU decisions and byte diagnostics only, even on a headless renderer.
var viewer := preload("res://scripts/main.gd").new()


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	if not viewer.ready_assets:
		push_error(viewer.offline)
		quit(1)
		return
	viewer.dims = Vector3i(96,96,3)
	viewer.immersion = true
	viewer.set_level(1)
	viewer.frame_point(Vector3(40.5,1.45,40.5), 12)
	for z in [34,40,46]:
		for x in [34,40,46]:
			viewer.entities.emitters.append(Vector3(x+.5,1.45,z+.5))
	var results = []
	var failures := 0
	for high in [false,true]:
		# Only simulate the budget branch. This does not start a Vulkan renderer.
		viewer.lighting.high = high
		viewer.update_lamps()
		var probes = viewer.probes
		while probes.remaining:
			probes.step()
		var hidden := 0
		var hidden_injected := 0
		for pos:Vector3 in viewer.pool:
			if not viewer.pool[pos].visible:
				hidden += 1
				var idx:int = probes.local_index(Vector3i(pos.floor()))
				if idx >= 0 and probes.sources[4*idx] == 144:
					hidden_injected += 1
		var visible := viewer.pool.size()-hidden
		var seeds:=0
		for i in probes.CELLS:
			seeds+=int(probes.sources[i*4]==144)
		viewer.set_level(1)
		var after := 0
		for lamp in viewer.pool.values():
			after += int(lamp.visible)
		if hidden_injected or visible!=(8 if high else 4) or visible!=after or seeds!=viewer.entities.emitters.size():
			failures+=1
		results.append({"high_budget":high,"seeds":seeds,"chosen":viewer.pool.size(),"visible":visible,
			"hidden_with_probe_seed":hidden_injected,"visible_after_set_level":after})

	# One emitter directly under the open sky, compare its neighbour with a roof over both.
	var tile := 0
	for i in viewer.brushes.tiles.size():
		if viewer.brushes.tiles[i][0] == "FLOOR":
			tile = i
			break
	if tile == 0:
		quit(1)
		return
	viewer.entities.emitters = [Vector3(40.5,1.45,40.5)]
	var ceiling := PackedInt32Array()
	ceiling.resize(256)
	ceiling.fill(tile)
	var neighbour = {}
	for covered in [false,true]:
		if covered:
			viewer.terrain.blocks[Vector3i(2,2,2)] = ceiling
		viewer.probes.dirty = true
		viewer.update_lamps()
		var probes = viewer.probes
		var idx:int = probes.local_index(Vector3i(41,1,40))
		var before:int = probes.sources[4*idx]
		while probes.remaining:
			probes.step()
		neighbour["covered" if covered else "open"] = [before,probes.field[4*idx]]
		if probes.field[4*idx]<=before:
			failures+=1
		viewer.entities.emitters=[]
		viewer.update_lamps()
		while probes.remaining:
			probes.step()
		neighbour["covered" if covered else "open"].append(probes.field[4*idx])
		var off:int=probes.field[4*idx]
		probes.clear()
		viewer.update_lamps()
		while probes.remaining:
			probes.step()
		if off>18 or probes.field[4*idx]!=off:
			failures+=1
		viewer.entities.emitters=[Vector3(40.5,1.45,40.5)]
	var field=viewer.probes
	var top:=Vector3(40.5,2.4,40.5)
	var below:=Vector3(40.5,1.4,40.5)
	if field.clear_line(top,below) or field.clear_line(below,top):
		failures+=1
	var idx:int=field.local_index(Vector3i(40,1,40))
	if field.field[4*idx+3]!=0:
		failures+=1
	viewer.immersion=false
	viewer.update_lamps()
	if field.clear_line(top,below) or field.roof.visible or field.field[4*idx+3]!=0:
		failures+=1
	viewer.terrain.blocks.erase(Vector3i(2,2,2))
	viewer.terrain.blocks[Vector3i(2,2,4)]=ceiling
	viewer.immersion=true
	field.dirty=true
	viewer.update_lamps()
	var window:int=field.local_index(Vector3i(41,1,40))
	field.occupancy[window]=field.WINDOW
	if not field.clear_line(Vector3(41.5,1.4,39),Vector3(41.5,1.4,42)):
		failures+=1
	if field.clear_line(Vector3(41.1,1.4,39),Vector3(41.1,1.4,42)):
		failures+=1
	field.occupancy[window]=field.RAMP
	if not field.clear_line(Vector3(40,1.8,40.2),Vector3(43,1.8,40.2)):
		failures+=1
	if field.clear_line(Vector3(40,1.2,40.8),Vector3(43,1.2,40.8)):
		failures+=1
	var aperture:Vector3=field.aperture(field.WINDOW)
	if aperture.z<=0 or aperture.z>=1 or aperture.z<=aperture.x:
		failures+=1
	field.occupancy[window]=field.CLOSED
	viewer.entities.emitters=[Vector3(41.5,1.4,40.5),Vector3(7.5,1.4,40.5),Vector3(40.5,1.4,40.5)]
	viewer.update_lamps()
	if viewer.pool.size()!=1 or not viewer.pool.has(Vector3(40.5,1.4,40.5)):
		failures+=1
	var actual_y:float=field.roof_min_y
	if not is_equal_approx(actual_y,3.88) or not field.clear_line(top,below):
		failures+=1
	print(JSON.stringify({"budget":results,"adjacent_red_before_after":neighbour,"slab_y":actual_y,"window_xyz":str(aperture),"failures":failures}))
	quit(int(failures>0))
