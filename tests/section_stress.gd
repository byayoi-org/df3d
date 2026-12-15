extends "res://tests/sections.gd"

# Exceed MAX_RESIDENT with inexpensive floor sections, then bring the whole
# map into view. Visible sections must take priority over the cache limit.
const SIDE := 22
const LEVELS := 16


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	if not viewer.ready_assets:
		push_error(viewer.offline)
		quit(1)
		return
	var terrain = viewer.terrain
	terrain.update_visibility(0, LEVELS - 1)
	var cells := PackedInt32Array()
	cells.resize(256)
	cells[15] = tile_id("FLOOR")
	for x in SIDE:
		for y in SIDE:
			for z in LEVELS:
				var key := Vector3i(x, y, z)
				terrain.blocks[key] = cells
				terrain.invalidate(key)
	check(terrain.blocks.size() > terrain.MAX_RESIDENT, "Map too small to exercise eviction")

	var center := SIDE * 8.0
	viewer.size = 2.0
	viewer.pitch = 0.0
	for step in [0, 1, 2, 3, 2, 1, 0]:
		viewer.camera_pivot.position = Vector3(center - 16 + step * 32, LEVELS * .5, center - 16)
		viewer.yaw = step * PI / 2.0
		await settle_view()
		check(terrain.nodes.size() <= terrain.MAX_RESIDENT, "Unbounded section cache")
		check(terrain.view.recent.size() <= terrain.MAX_RESIDENT, "Unbounded recent list")
		check(terrain.detailed.size() == terrain.MAX_SECTIONS, "Lost active detail")

	viewer.perspective = false
	viewer.size = 500.0
	viewer.pitch = PI / 2.0
	viewer.camera_pivot.position = Vector3(center, 410, center)
	viewer.update_projection()
	await settle_view()
	check(terrain.view.wanted.size() == terrain.blocks.size(), "Overview omitted visible sections")
	check(terrain.nodes.size() == terrain.blocks.size(), "Overview coverage incomplete")
	print("Overview sections: ", terrain.nodes.size())
	terrain.clear()
	check(terrain.retired.is_empty() and terrain.view.recent.is_empty(), "Reset retained old sections")
	print("Section stress checks failed: ", faults)
	quit(int(faults > 0))
