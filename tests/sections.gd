extends SceneTree

var viewer = preload("res://scripts/main.gd").new()
var faults := 0


func _initialize() -> void:
	run.call_deferred()


func check(condition:bool, message:String) -> void:
	if not condition:
		faults+=1
		push_error(message)


func block(key:Vector3i, position:int, value:int, neighbors := {}) -> void:
	var packet:=PackedByteArray()
	packet.resize(1030)
	packet.encode_u16(0,key.x)
	packet.encode_u16(2,key.y)
	packet.encode_u16(4,key.z)
	packet.encode_u32(6+4*position,value)
	for index in neighbors:
		packet.encode_u32(6+4*index,neighbors[index])
	viewer.terrain.receive(packet)


func drain() -> void:
	for n in 160:
		viewer.terrain.rebuild(Vector3(14,0,2),0,0,28)
		if viewer.terrain.surface.task<0 and viewer.terrain.dirty.is_empty():
			return
		await process_frame
	check(false,"queue did not drain")


func tile_id(shape: String, material := "CONSTRUCTION") -> int:
	for i in viewer.brushes.tiles.size():
		var t: Array = viewer.brushes.tiles[i]
		if t[0] == shape and t[1] == material:
			return i
	check(false, "Missing tile " + material + " " + shape)
	return 0


func check_construction() -> void:
	var terrain = viewer.terrain
	var bottom := Vector3i(5, 5, 132)
	var top := bottom + Vector3i(0, 0, 1)
	terrain.update_visibility(bottom.z, top.z)
	block(bottom, 0, tile_id("WALL"))
	var mesh_height: float = viewer.brushes.meshes.wall.get_aabb().size.y
	for shape in ["WALL", "FLOOR", "STAIR_UP"]:
		block(top, 0, tile_id(shape))
		var parts: Dictionary = terrain.snapshot(bottom).batch.buffers
		check(parts.size() == 1 and parts.wall.size() == 16, "Overlapping wall trim")
		# Batch stores the Y scale and translation in the second transform row.
		var wall: PackedFloat32Array = parts.wall
		var above: PackedFloat32Array = terrain.snapshot(top).batch.buffers["wall" if shape == "WALL" else "floor"]
		check(is_equal_approx(wall[7] + wall[5] * mesh_height, above[7]), "Wall seam under " + shape)
	terrain.update_visibility(bottom.z, bottom.z)
	var exposed: PackedFloat32Array = terrain.snapshot(bottom).batch.buffers.wall
	check(is_equal_approx(exposed[5] * mesh_height, 1.23), "Cut wall lost its top")

	terrain.clear()


func check_stairs() -> void:
	var terrain = viewer.terrain
	var bottom := Vector3i(6, 6, 132)
	var top := bottom + Vector3i(0, 0, 1)
	var at := Vector3i(97, 98, top.z)
	var pos := Vector3(97.5, bottom.z, 98.5)
	var tile := 2 * 16 + 1
	terrain.update_visibility(bottom.z, top.z)
	block(top, tile, tile_id("STAIR_DOWN"))
	for material in ["STONE", "CONSTRUCTION"]:
		for shape in ["STAIR_UP", "STAIR_UPDOWN"]:
			var code := tile_id(shape, material)
			block(bottom, tile, code)
			var job: Dictionary = terrain.snapshot(bottom)
			var parts: Dictionary = job.batch.buffers
			var solid: bool = shape == "STAIR_UP"
			check(parts.has("steps") and parts.has("block") == solid, "Missing or obstructed flight " + shape)
			check(parts.has("floor") == (solid and material == "CONSTRUCTION"), "Incorrect stair slab")
			check(bool(job.ground[324 + 3 * 18 + 2] & 15) == (solid and material == "STONE"), "Incorrect carved floor")
			var far = terrain.Batch.new(viewer.brushes)
			terrain.tile(far, at.x, at.y, bottom.z, code, true)
			check(far.buffers == parts, "Stair changed with distance")
			var landing: Dictionary = terrain.snapshot(top).batch.buffers
			check(not landing.has("floor"), "Sealed landing")
			if solid:
				check(not landing.has("steps"), "Duplicate straight flight")
			else:
				# A switchback shares the span between the two tile batches.
				var height: float = viewer.brushes.sizes.steps.y
				check(landing.has("steps") and landing.steps.size() == 16 and parts.steps.size() == 32
					and is_equal_approx(landing.steps[7] + landing.steps[5] * height, top.z)
					and is_equal_approx(parts.steps[23] + parts.steps[21] * height, landing.steps[7]),
					"Disconnected or duplicate upper half-flight")
			viewer.probes.prepare(terrain, viewer.entities, pos, bottom.z, true)
			check(viewer.probes.clear_line(pos + Vector3.DOWN * .4, pos + Vector3.UP * .4) != solid,
				"Stair light leak or blocked shaft")
	block(bottom, tile, tile_id("STAIR_UP"))
	block(top, tile, tile_id("STAIR_UPDOWN"))
	var lower: Dictionary = terrain.snapshot(bottom).batch.buffers
	var upper: Dictionary = terrain.snapshot(top).batch.buffers
	check(lower.steps[0] * upper.steps[0] < 0, "Successive flights miss each other")
	check(is_equal_approx(lower.floor[7] + lower.floor[5] * viewer.brushes.sizes.floor.y, lower.steps[7]),
		"Floating stair base")
	block(top, tile, tile_id("STAIR_DOWN"))
	var straight: Dictionary = terrain.snapshot(bottom).batch.buffers
	terrain.update_building_tiles({at: [1, 1, 16]}, {at: "building_hatch"})
	var frame: Dictionary = terrain.snapshot(top).batch.buffers
	check(frame.has("post") and frame.post.size() == 32, "Unsupported freestanding hatch")
	var closed = terrain.Batch.new(viewer.brushes)
	var opened = terrain.Batch.new(viewer.brushes)
	viewer.entities.building(closed, "hatch", Vector2.ONE, 0, 16, at)
	viewer.entities.building(opened, "hatch", Vector2.ONE, 0, 0, at)
	check(closed.buffers.beam == opened.buffers.beam, "Hatch frame moved with the leaf")
	check(closed.buffers.hatch[5] > .1 and absf(opened.buffers.hatch[5]) < .001, "Hatch ignored door state")
	check(is_equal_approx(frame.post[7] + frame.post[5] * viewer.brushes.sizes.post.y, top.z + closed.buffers.beam[7]),
		"Gap between posts and hatch frame")
	terrain.update_building_tiles({at: [2, 1, 0]}, {at: "building_grate_floor"})
	check(not terrain.snapshot(top).batch.buffers.has("post"), "Hatch supports survived replacement")
	terrain.update_building_tiles({at: [1, 1, 16]}, {at: "building_hatch"})
	terrain.update_visibility(top.z, top.z)
	var cut: Dictionary = terrain.snapshot(top).batch.buffers
	check(cut.has("steps") and not cut.has("post"), "Incorrect cut through stairs")
	check(is_equal_approx(cut.steps[0], straight.steps[0]), "Cut reversed the flight")
	var base := Vector3i(at.x,at.y,bottom.z)
	terrain.update_visibility(bottom.z,top.z)
	terrain.update_building_tiles({base: [3,1,0]}, {base: "building_gear_assembly"})
	var rise: float = viewer.brushes.sizes.steps.y
	check(is_equal_approx(terrain.snapshot(bottom).batch.buffers.steps[5]*rise,1.0),
		"Gear cut a connected stair flight")
	block(top,tile,0)
	var plinth: Dictionary = terrain.snapshot(bottom).batch.buffers
	check(plinth.steps[5]*rise <= .101, "Unpaired up-stair crosses the gear")
	terrain.update_building_tiles({})
	check(is_equal_approx(terrain.snapshot(bottom).batch.buffers.steps[5]*rise,1.0),
		"Removing a gear left a shortened stair")
	terrain.clear()


func check_stair_direction() -> void:
	var terrain = viewer.terrain
	var bottom := Vector3i(5, 7, 141)
	var top := bottom + Vector3i.BACK
	var tile := 5 * 16 + 10
	var wall := tile_id("WALL")
	var ground := tile_id("FLOOR")
	var up := tile_id("STAIR_UP")
	var down := tile_id("STAIR_DOWN")
	terrain.update_visibility(bottom.z, top.z)
	# X90 Y117 has two possible approaches, with walkways to the south and west.
	block(bottom, tile, up, {tile - 16: ground, tile + 1: ground, tile + 16: wall, tile - 1: wall})
	block(top, tile, down, {tile + 16: ground, tile - 1: ground})
	var corner: Dictionary = terrain.snapshot(bottom).batch.buffers
	check(corner.steps[8] < 0 and corner.block[8] < 0 and corner.block[11] < 117.5,
		"Wall stair or its masonry faces away from the approach")
	# Move just the upper walkway, leaving the same two entrances and Z.
	block(top, tile, down, {tile - 1: ground})
	check(terrain.snapshot(bottom).batch.buffers.steps[0] > 0, "Ignored west landing")
	for delta in [-16, 1, 16, -1]:
		block(bottom, tile, up, {tile - delta: ground, tile + delta: wall})
		block(top, tile, down, {tile + delta: ground})
		var parts: Dictionary = terrain.snapshot(bottom).batch.buffers
		var axis := 8 if absi(delta) == 16 else 0
		check(parts.steps[axis] * delta < 0 and parts.block[axis] * delta < 0,
			"Incorrect straight stair direction " + str(delta))
		terrain.update_visibility(top.z, top.z)
		var cut: Dictionary = terrain.snapshot(top).batch.buffers
		check(is_equal_approx(cut.steps[axis], parts.steps[axis]), "Cut reversed the upper treads")
		terrain.update_visibility(bottom.z, top.z)
	# A side entrance needs clear floor at the foot while the top remains
	# flush with the west walkway, including a cut through the upper level.
	block(bottom, tile, up, {tile + 16: ground, tile + 1: wall, tile - 1: wall})
	block(top, tile, down, {tile - 1: ground})
	var side: PackedFloat32Array = terrain.snapshot(bottom).batch.buffers.steps
	var half_run: float = side[0] * viewer.brushes.sizes.steps.x * .5
	check(is_equal_approx(side[3] - half_run, 90.0) and side[3] + half_run < 90.9,
		"Side entry lacks turning room or misses the exit")
	terrain.update_visibility(top.z, top.z)
	var upper: PackedFloat32Array = terrain.snapshot(top).batch.buffers.steps
	check(is_equal_approx(upper[3], side[3]) and is_equal_approx(upper[0], side[0]), "Side entry shifted in cut")
	terrain.clear()


func check_stair_stack() -> void:
	# X90 Y89 in the tower has a two-way stair both above and below Z144.
	var terrain = viewer.terrain
	var key := Vector3i(5, 5, 144)
	terrain.update_visibility(143, 145)
	for z in range(143, 146):
		block(Vector3i(5, 5, z), 9 * 16 + 10, tile_id("STAIR_UPDOWN"))
	var middle: Dictionary = terrain.snapshot(key).batch.buffers
	var steps: PackedFloat32Array = middle.steps
	var size: Vector3 = viewer.brushes.sizes.steps
	check(steps.size() == 32, "Missing direction on a two-way stair")
	if steps.size() == 32:
		check(is_equal_approx(steps[7], key.z - .5) and is_equal_approx(steps[7] + steps[5] * size.y, key.z)
			and is_equal_approx(steps[23], key.z) and is_equal_approx(steps[23] + steps[21] * size.y, key.z + .5),
			"Stair flights do not meet at floor height")
		var widths := (absf(steps[10]) + absf(steps[26])) * size.z
		check(steps[0] * steps[16] < 0 and absf(steps[11] - steps[27]) >= widths * .5,
			"Stair flights must turn in separate lanes")
	terrain.update_visibility(key.z, key.z)
	check(terrain.snapshot(key).batch.buffers == middle, "Cut changed the two-way stair")
	terrain.clear()

	# Edit the approach across a block boundary two levels below a resident cap.
	var base := Vector3i(5, 5, 143)
	var cap := Vector3i(5, 5, 145)
	terrain.update_visibility(base.z, cap.z)
	block(base, 10, tile_id("STAIR_UP"))
	block(key, 10, tile_id("STAIR_UPDOWN"))
	block(cap, 10, tile_id("STAIR_DOWN"))
	terrain.publish(cap, terrain.distant_section(cap), false)
	block(Vector3i(5, 4, base.z), 15 * 16 + 10, tile_id("FLOOR"))
	check(terrain.dirty.has(cap), "Changed approach left the top of the shaft cached")
	var low: Dictionary = terrain.snapshot(base).batch.buffers
	var mid: Dictionary = terrain.snapshot(key).batch.buffers
	var high: Dictionary = terrain.snapshot(cap).batch.buffers
	check(low.steps[8] < 0 and mid.steps[8] > 0 and mid.steps[24] < 0 and high.steps[8] > 0,
		"Switchback turned only part of the shaft")
	check(low.beam[11] > 80.5 and high.beam[11] < 80.5 and low.steps[3] > high.steps[3],
		"Rotated landings or lanes missed the flights")
	terrain.clear()


func settle_view() -> void:
	var terrain = viewer.terrain
	viewer.update_camera()
	for frame in 1600:
		terrain.rebuild_view(viewer.camera, viewer.detail_center())
		check(terrain.detailed.size() <= terrain.MAX_SECTIONS, "Detail budget exceeded")
		check(terrain.retired.size() <= terrain.MAX_RETIRED, "Hidden detail cache exceeded")
		if terrain.surface.task < 0 and terrain.view.coverage.is_empty() and terrain.view.detail.is_empty():
			for key in terrain.view.wanted:
				check(terrain.nodes.has(key) and terrain.nodes[key].visible, "Missing visible section " + str(key))
				check(not terrain.dirty.has(key), "Stale section " + str(key))
				check(terrain.nodes[key].get_node("Proxy").visible != terrain.detailed.has(key), "Incorrect proxy visibility")
			return
		await process_frame
	check(false, "Camera queue did not drain")


func check_motion() -> void:
	var terrain = viewer.terrain
	var original: Dictionary = terrain.nodes.duplicate()
	var overlays: Dictionary = terrain.detailed.duplicate()
	var uploads: int = viewer.lighting.region_updates
	var start: Vector3 = viewer.camera_pivot.position
	for i in 64:
		viewer.yaw = TAU * i / 64
		viewer.camera_pivot.position.x = start.x + sin(viewer.yaw) * .5
		viewer.update_camera()
		terrain.rebuild_view(viewer.camera, viewer.detail_center())
		check(terrain.surface.task < 0 and terrain.view.coverage.is_empty(), "Turn started a rebuild")
	viewer.yaw = 0
	viewer.camera_pivot.position = start
	await settle_view()
	check(terrain.nodes == original and terrain.detailed == overlays, "Camera motion replaced resident geometry")
	check(viewer.lighting.region_updates == uploads, "Camera motion uploaded new meshes")


func check_view() -> void:
	var terrain = viewer.terrain
	# A small zoom span does not shorten the line of sight. The platform
	# and its supporting wall are over twenty tiles ahead and fifteen up.
	var top := Vector3i(5, 5, 147)
	var behind := Vector3i(5, 9, 132)
	var floor_id := tile_id("FLOOR")
	var wall_id := tile_id("WALL")
	terrain.update_visibility(0, 147)
	for z in range(132, 148):
		block(Vector3i(5, 5, z), 140, floor_id if z == 147 else wall_id)
	block(behind, 140, wall_id)
	viewer.size = 1.0
	viewer.camera_pivot.position = Vector3(85.65, 132.64, 111.45)
	viewer.pitch = -.307
	viewer.yaw = .012
	await settle_view()
	check(terrain.detailed.size() == 16 and terrain.nodes.has(top), "Lost the upper platform at close zoom")
	check(not terrain.view.wanted.has(behind), "Behind-camera section took a visible slot")
	viewer.yaw = PI
	viewer.pitch = 0
	await settle_view()
	check(terrain.detailed.has(behind), "Turning did not refresh the frustum")
	terrain.clear()

	# Fill an orthographic view beyond the full-detail cache, then reverse
	# which end of the map is nearest without hiding any of the sections.
	viewer.perspective = false
	viewer.update_projection()
	viewer.size = 48.0
	viewer.yaw = 0
	viewer.camera_pivot.position = Vector3(24, 8, 162)
	terrain.update_visibility(0, 15)
	for x in 3:
		for y in 10:
			for z in 16:
				block(Vector3i(x, y, z), 136, floor_id)
	await settle_view()
	var far_key := Vector3i(1, 0, 8)
	var near_key := Vector3i(1, 9, 8)
	check(terrain.nodes.size() == 480 and terrain.detailed.size() == terrain.MAX_SECTIONS, "Distant coverage incomplete")
	check(not terrain.detailed.has(far_key), "Expected distant geometry")
	await check_motion()
	block(far_key, 136, wall_id)
	await settle_view()
	check(terrain.nodes[far_key].get_child(0).multimesh.mesh == viewer.brushes.meshes.wall, "Stale distant geometry")
	var far_wall: Node3D = terrain.nodes[far_key].get_child(0)
	var near_floor: Node3D = terrain.nodes[near_key].get_child(0)
	var original: Node3D = terrain.detailed[near_key]
	var revision: int = terrain.revision
	block(far_key, 136, wall_id)
	check(terrain.revision == revision, "Duplicate data invalidated cached geometry")
	viewer.camera_pivot.position.z = -2
	viewer.yaw = PI
	await settle_view()
	check(terrain.detailed.has(far_key) and not terrain.detailed.has(near_key), "No detail exchange after turn")
	check(terrain.nodes[near_key].get_child(0).multimesh.mesh == viewer.brushes.meshes.floor, "Eviction left a hole")
	check(terrain.nodes[near_key].get_child(0) == near_floor and terrain.nodes[far_key].get_child(0) == far_wall,
			"Changing terrain detail replaced the construction batches")
	check(terrain.retired.get(near_key) == original and not original.visible, "Detail was not retained")
	var uploads: int = viewer.lighting.region_updates
	viewer.camera_pivot.position.z = 162
	viewer.yaw = 0
	await settle_view()
	check(terrain.detailed.get(near_key) == original and original.visible, "Backtracking rebuilt cached detail")
	check(viewer.lighting.region_updates == uploads, "Backtracking re-uploaded the previous view")
	check(terrain.retired.has(far_key), "Missing retired section before edit")
	block(far_key, 136, floor_id)
	await settle_view()
	check(not terrain.retired.has(far_key), "Stale overlay survived a map edit")
	terrain.update_visibility(8, 8)
	await settle_view()
	check(terrain.view.wanted.size() == 30 and not terrain.nodes[far_key].is_queued_for_deletion(), "Single level coverage")
	check(terrain.nodes[far_key].get_child(0).multimesh.mesh == viewer.brushes.meshes.floor, "Old wall returned")
	block(far_key, 136, 0)
	await settle_view()
	check(not terrain.nodes.has(far_key), "Deleted section reappeared")
	terrain.clear()


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	var terrain=viewer.terrain
	var first:=Vector3i.ZERO
	var second:=Vector3i(1,0,0)
	var floor_tile := tile_id("FLOOR", "STONE")
	block(first,31,floor_tile)
	terrain.rebuild(Vector3.ZERO,0,0,28)
	var old:int=terrain.pending.version
	block(first,31,floor_tile|(3<<16))
	block(second,16,floor_tile|(7<<16))
	check(terrain.dirty[first]!=old,"request version did not change")
	await drain()
	check(terrain.nodes.size()==2,"both blocks should be resident")
	for key in [first,second]:
		var water:MeshInstance3D=terrain.nodes[key].get_child(-1)
		check(water.material_override==terrain.water.water,"stale mesh published")
		var geometry:Array=water.mesh.surface_get_arrays(0)
		var points: PackedVector3Array = geometry[Mesh.ARRAY_VERTEX]
		var normals: PackedVector3Array = geometry[Mesh.ARRAY_NORMAL]
		var flow: PackedVector2Array = geometry[Mesh.ARRAY_TEX_UV2]
		var shared:=0
		for i in points.size():
			var p := points[i]
			if p.y <= 0:
				continue
			# Both sections slope from depth 7 to 3. Dry neighbours add no flow.
			var expected := Vector2(-.26, 0) if p.x == 16 else Vector2.ZERO
			check(flow[i].is_equal_approx(expected), "incorrect shoreline flow")
			if p.x == 16:
				check(is_equal_approx(p.y, .65), "inconsistent water depth")
			if normals[i].y > .5:
				var up := Vector3(expected.x, 1, expected.y).normalized()
				check(normals[i].distance_to(up) < .001, "skirt tilted the water surface")
				shared += int(p.x == 16)
		check(shared==2,"missing shoreline endpoints")
	viewer.perspective=false
	viewer.update_projection()
	viewer.frame_point(Vector3(16,0,1),5.0)
	viewer.update_camera()
	if viewer.lighting.high:
		check(not viewer.get_viewport().use_taa,"projection retained stale history")
	for i in 4:
		viewer.update_camera()
		await process_frame
	if viewer.lighting.high:
		check(viewer.get_viewport().use_taa,"temporal filter did not recover")
	viewer.perspective=true
	viewer.update_projection()
	block(second,16,0)
	await drain()
	check(terrain.nodes.size()==1,"empty block retained")
	terrain.rebuild(Vector3(160,0,160),0,0,10)
	check(terrain.nodes.is_empty(),"distance eviction failed")
	await drain()
	check(terrain.nodes.has(first),"could not reload a page")
	block(first,31,floor_tile|(15<<16))
	terrain.rebuild(Vector3.ZERO,0,0,28)
	terrain.clear()
	await drain()
	check(terrain.nodes.is_empty(),"late result survived reset")
	check_construction()
	check_stairs()
	check_stair_direction()
	check_stair_stack()
	await check_view()
	print("Section checks failed: ",faults)
	quit(int(faults>0))
