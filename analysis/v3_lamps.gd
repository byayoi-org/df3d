extends SceneTree

# Measure probe values after convergence, without connecting to a DF process.
var viewer := preload("res://scripts/main.gd").new()


func _initialize() -> void:
	run.call_deferred()


func sample(positions: Array) -> Dictionary:
	viewer.entities.emitters = positions
	viewer.update_lamps()
	var probes = viewer.probes
	while probes.remaining:
		probes.step()
	var at: int = 4 * probes.local_index(Vector3i(40, 1, 40))
	return {"candidates": positions.size(), "accepted": viewer.pool.size(),
		"rgba": Array(probes.field.slice(at, at + 4))}


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	if not viewer.ready_assets:
		push_error(viewer.offline)
		quit(1)
		return
	viewer.dims = Vector3i(96, 96, 3)
	viewer.immersion = true
	viewer.set_level(1)
	viewer.frame_point(Vector3(40.5, 1.45, 40.5), 12)
	var tile := 0
	for i in viewer.brushes.tiles.size():
		if viewer.brushes.tiles[i][0] == "FLOOR":
			tile = i
			break
	if tile == 0:
		quit(1)
		return
	var slab := PackedInt32Array()
	slab.resize(256)
	slab.fill(tile)
	viewer.terrain.blocks[Vector3i(2, 2, 2)] = slab
	viewer.probes.dirty = true
	var west := Vector3(38.5, 1.45, 40.5)
	var east := Vector3(42.5, 1.45, 40.5)
	var cases := {}
	cases.off = sample([])
	cases.west = sample([west])
	cases.east = sample([east])
	cases.both = sample([west, east])
	var probes=viewer.probes
	for x in [48.5,40.5]:
		probes.prepare(viewer.terrain,viewer.entities,Vector3(x,1.45,40.5),1,true)
		probes.illuminate([west,east])
		var pos:int=4*probes.local_index(Vector3i(40,1,40))
		if Array(probes.field.slice(pos,pos+4))!=cases.both.rgba:
			push_error("Camera pan reset converged light")
			quit(1)
			return
		while probes.remaining:
			probes.step()
	cases.pan = sample([east,west])
	cases.close_pair = sample([west, west + Vector3.RIGHT])
	cases.stacked = sample([west,west,west])
	var at:int=4*probes.local_index(Vector3i(west.floor()))
	cases.stacked.hdr_red=probes.hdr[at]
	cases.stacked.direct=viewer.pool[west].light_energy
	if cases.stacked.accepted!=1 or cases.stacked.hdr_red<=1. or not is_equal_approx(cases.stacked.direct,4.05):
		push_error("Co-located source energy lost")
		quit(1)
		return
	cases.off_again = sample([])
	print(JSON.stringify(cases))
	quit(int(cases.pan!=cases.both or cases.both.accepted != 2 or cases.off != cases.off_again or cases.close_pair.accepted != 2 or cases.both.rgba[0] <= maxi(cases.west.rgba[0],cases.east.rgba[0])))
