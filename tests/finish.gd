extends SceneTree

const Materials = preload("res://scripts/materials.gd")
const Bevels = preload("res://scripts/bevels.gd")
const Stairs = preload("res://scripts/stairs.gd")
const Batch = preload("res://scripts/batch.gd")
var viewer = preload("res://scripts/main.gd").new()
var failures := 0
var checks := 0


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		push_error(label)
		failures += 1


func tile(shape: String) -> int:
	for i in viewer.brushes.tiles.size():
		var data: Array = viewer.brushes.tiles[i]
		if data[0] == shape and data[1] == "CONSTRUCTION":
			return i
	return 0


func set_tiles(key: Vector3i, cells: Dictionary) -> void:
	var packet := PackedByteArray()
	packet.resize(1542)
	for i in 3:
		packet.encode_u16(i*2,key[i])
	for i in cells:
		packet.encode_u32(6+i*4,tile(cells[i]))
		packet.encode_u16(1030+i*2,3)
	viewer.packet(68,packet)


func pigment() -> void:
	var table = viewer.terrain.materials
	var clay := "CLAYSTONE".to_ascii_buffer()
	var packet := PackedByteArray()
	packet.resize(15)
	packet.encode_u16(0,3)
	packet.encode_u32(8,0xd26a1e)
	packet[12] = Materials.Family.STONE
	packet[14] = clay.size()
	viewer.packet(77,packet + clay)
	var row: Dictionary = table.entries[3]
	check(row.color == Color("#998273") and row.label == "黏土岩", "Claystone swatch")
	check(table.image.get_pixel(3,0).r8 == 153, "Pigment texture")
	for token in ["GRANITE","LIMESTONE","COPPER","BLOOD_THORN","MALACHITE"]:
		var sample := Materials.resolve(1,9,0xffffff,token,"")
		check(sample.color == Color(Materials.SWATCHES[token][1]),token+" lost its swatch")
	for family in [9,10,11,13,14]:
		check(Materials.resolve(2,family,0xff3200,"","MOD_ROCK").color.s <= .321,"Fallback saturation")
	for family in [1,2,3,8]:
		check(Materials.resolve(2,family,0xff3200,"","MOD_RAW").color ==
			Materials.resolve(2,family,0xff3200,"","MOD_RAW",false).color,"Non-rock raw changed")
	set_tiles(Vector3i.ZERO,{15:"WALL"})
	viewer.set_level(0)
	viewer.camera_pivot.position = Vector3(14.5,.4,.5)
	viewer.frame_offset = Vector3.ZERO
	viewer.update_lamps()
	var p = viewer.probes
	var idx: int = p.local_index(Vector3i(15,0,0))
	var reference: Vector3 = p.surface[idx]
	var linear := Color("#998273").srgb_to_linear()
	check(reference.is_equal_approx(Vector3(linear.r,linear.g,linear.b)*.72),"CPU and GPU pigment disagree")
	viewer.toggle_rendering(0)
	viewer.update_lamps()
	check(p.surface[idx] != reference and table.image.get_pixel(3,0).r8 != 153, "Stale bounce after palette switch")
	viewer.toggle_rendering(0)
	viewer.update_lamps()
	check(reference == p.surface[idx] and row.color == Color("#998273"),"Non-reversible swatch")


func shell(size: Vector3, mask: int) -> void:
	var faces := Bevels.solid(size*.5, mask, Bevels.LIP)
	var edges := {}
	for face in faces:
		var a: Vector3 = face[0]
		var b: Vector3 = face[1]
		var c: Vector3 = face[2]
		var n := (c-a).cross(b-a).normalized()
		check(n.dot(a) > 0.0, "Inverted or empty bevel polygon")
		if absf(n.y) < .999 and absf(n.y) > .001:
			var horizontal := Vector3(n.x,0,n.z).normalized().abs()
			check(is_equal_approx((size*.5-a.abs()).dot(horizontal+Vector3.UP),Bevels.LIP),"Wrong radius")
		for i in face.size():
			var x := Vector3i((face[i]*100000).round())
			var y := Vector3i((face[(i+1)%face.size()]*100000).round())
			var edge := [x,y] if x < y else [y,x]
			edges[edge] = edges.get(edge,0)+1
	for count in edges.values():
		check(count == 2,"Open bevel seam in mask %d" % mask)


func geometry() -> void:
	var t = viewer.terrain
	var b = viewer.brushes
	for mask in 16:
		shell(Vector3(1,.24,1),mask | Bevels.corners(mask))
		shell(Vector3(1,1.23,1),Bevels.corners(mask))
	for size: Vector3 in [Vector3.ONE,Stairs.HALF_FLIGHT,Vector3(.84,1,1),Vector3(1,.48,1),Vector3(1,.1,1)]:
		var mesh: Mesh = b.bevels.mesh_for("steps",2,size,b)
		check(mesh == b.bevels.mesh_for("steps",2,size,b),"Missing cache hit")
		check(mesh.get_aabb().is_equal_approx(b.meshes.steps.get_aabb()),"Changed flight envelope")
		var data := mesh.surface_get_arrays(0)
		var custom: PackedFloat32Array = data[Mesh.ARRAY_CUSTOM0]
		var pts: PackedVector3Array = data[Mesh.ARRAY_VERTEX]
		var r := minf(.014,size.y/b.sizes.steps.x*.425)
		var rise: float = size.y/b.sizes.steps.x
		var seen := {}
		for i in pts.size():
			var original := Vector3(custom[4*i],custom[4*i+1],custom[4*i+2])
			var diff: Vector3 = (original-pts[i])*size/b.sizes.steps
			if diff.x > .00001:
				check(is_equal_approx(diff.x,r) and is_zero_approx(diff.z),"Nose radius drift")
				seen[roundi(pts[i].y)] = true
			check(diff.y < rise, "Tread collapsed below riser")
		check(seen.size()==int(b.sizes.steps.x),"Bevel missing on a step")
	t.update_visibility(0,1)
	set_tiles(Vector3i(1,0,0),{0:"WALL"})
	set_tiles(Vector3i(0,0,1),{15:"FLOOR"})
	set_tiles(Vector3i(1,0,1),{0:"FLOOR"})
	var wall = t.snapshot(Vector3i.ZERO).batch
	var floor_a = t.snapshot(Vector3i(0,0,1)).batch
	var floor_b = t.snapshot(Vector3i(1,0,1)).batch
	check(wall.buffers.wall[14] == 1.0 and floor_a.buffers.floor[14] == 1.0,"Unequal gain")
	check(not (wall.bevels.wall[0][0]&15),"Buried lip")
	check(not (floor_a.bevels.floor[0][0]&2) and not (floor_b.bevels.floor[0][0]&8),"Cross-block crease")
	check((floor_a.bevels.floor[0][0]&13)==13,"Uncovered slab did not own its lip")
	t.update_visibility(0,0)
	var cut = t.snapshot(Vector3i.ZERO).batch
	check((int(cut.buffers.wall[15])&t.SECTION_CAP)!=0 and not (cut.bevels.wall[0][0]&15),"Unmarked section")
	var section: Node3D = cut.make()
	t.publish(Vector3i.ZERO,section,false)
	var base: MultiMeshInstance3D = section.get_child(0)
	viewer.camera_pivot.position = Vector3(15.2,.5,.5)
	viewer.update_camera()
	b.bevels.last = Vector3.INF
	viewer.update_camera()
	check(b.bevels.active[base].box.has_point(Vector3(15.5,.5,.5)),"Instance bounds")
	check(not base.visible,"No detail at visitor distance")
	viewer.camera_pivot.position = Vector3(15.5,.5,2.5)
	viewer.yaw = 0
	viewer.pitch = 0
	viewer.update_camera()
	for enabled in [true,false]:
		if not enabled:
			viewer.toggle_rendering(1)
		viewer.select_at(root.get_visible_rect().get_center())
		check(viewer.selected == Vector3i(15,0,0),"Picking changed with bevel selection")
	check(base.visible,"Geometry switch")
	viewer.toggle_rendering(1)
	viewer.camera_pivot.position.x += 1000
	viewer.update_camera()
	check(base.visible,"Subpixel geometry still active")
	set_tiles(Vector3i(1,0,0),{16:"WALL"})
	check(not (t.upright_corners(15,0,0,15,true) & 16),"Slit between diagonal walls")
	t.clear()
	var batch := Batch.new(b)
	Stairs.switchback(batch,Vector3.ZERO,"STAIR_UPDOWN",Stairs.Layout.new(0,true,true))
	for key in ["steps","beam"]:
		var buf: PackedFloat32Array = batch.buffers[key]
		for i in range(14,buf.size(),16):
			check(buf[i]==1.0,"Folded stair or landing gain")
	check(batch.bevels.steps.size()==2 and batch.bevels.beam.size()==2, "Folded flights and landings")
	var legacy := PackedByteArray()
	legacy.resize(1030)
	legacy.encode_u32(6,tile("STAIR_DOWN"))
	viewer.packet(84,legacy)
	var short_flight = t.snapshot(Vector3i.ZERO).batch
	check(short_flight.buffers.steps[14]==1.0 and int(short_flight.buffers.steps[12])<32,"Legacy stair")
	t.clear()


func transport() -> void:
	var t = viewer.terrain
	var p = viewer.probes
	var e = viewer.entities
	viewer.camera_pivot.position = Vector3(8.5,.4,8.5)
	viewer.frame_offset = Vector3.ZERO
	viewer.immersion = true
	viewer.set_level(1)
	set_tiles(Vector3i.ZERO,{135:"FLOOR",136:"FLOOR",137:"FLOOR",152:"WALL"})
	set_tiles(Vector3i(0,0,1),{136:"FLOOR"})
	var door := Vector3i(9,8,0)
	e.details[door] = [1,1,16]
	e.objects[door] = "building_door"
	viewer.update_lamps()
	var i: int = p.local_index(Vector3i(8,0,8))
	check(not p.connected(i,0) and not p.connected(i,2) and not p.connected(i,4),"Wall, door or slab leak")
	viewer.immersion = false
	viewer.update_lamps()
	check(viewer.interior.visible,"Free view lost inspection")
	viewer.action("view_light")
	check(not viewer.interior.visible, "Cannot disable automatic lamp")
	viewer.selected = Vector3i(8,8,0)
	viewer.enter_tour()
	check(viewer.tour != null and viewer.immersion and p.transition_fill == 1.0, "Tour did not fade towards scene light")
	check(not viewer.interior.visible and viewer.pool.is_empty(), "Tour invented an emitter")
	viewer.action("view_light")
	check(viewer.interior.visible, "Cannot inspect an unlit tour room")
	viewer.leave_tour()
	check(not viewer.immersion and not viewer.inspect_room and not viewer.interior.visible, "Tour lost previous lighting state")
	viewer.action("immersion")
	check(p.connected(i,1) and not viewer.interior.visible,"Open aisle or tour light")
	check(p.door_shadows.visible and p.door_shadows.multimesh.instance_count==1,"Fading door lost its shadow")
	viewer.action("view_light")
	check(viewer.interior.visible and viewer.immersion,"Independent viewing light")
	viewer.action("view_light")
	e.details[door] = [1,1,0]
	viewer.update_lamps()
	check(p.connected(i,0) and not p.door_shadows.visible,"Reopened door kept stale mask")
	set_tiles(Vector3i(0,0,1),{})
	viewer.update_lamps()
	check(p.connected(i,4) and p.base[i*4+3]==255,"Roof removal")
	e.objects[Vector3i(8,8,1)] = "building_hatch"
	e.details[Vector3i(8,8,1)] = [2,1,16]
	viewer.update_lamps()
	check(not p.connected(i,4),"Closed hatch")
	e.details[Vector3i(8,8,1)] = [2,1,0]
	viewer.update_lamps()
	check(p.connected(i,4),"Open hatch")
	set_tiles(Vector3i(0,0,1),{136:"FLOOR"})
	viewer.update_lamps()
	check(not p.connected(i,4), "Hatch removed the real slab")
	set_tiles(Vector3i(0,0,1),{})
	viewer.update_lamps()
	check(p.passage(p.CLOSED)==0 and (p.passage(p.SLAB)&32)==0,"Wrong half-ray layout")
	var slope: int = p.passage(p.RAMP | p.SLAB)
	check(slope != p.passage(p.SLAB) and slope != 0, "Ramp has no directional filtering")
	var window: Vector3 = p.aperture(p.WINDOW)
	var rotated: Vector3 = p.aperture(p.WINDOW|32)
	check(window.z>window.x and rotated.x>rotated.z,"Window aperture rotation")
	while p.remaining:
		p.step()
	check(p.transport[4*i+1] != 128 or p.transport[4*i+3] != 128,"Pillar did not affect incoming direction")
	viewer.toggle_rendering(2)
	viewer.update_lamps()
	check(not p.filtered and not viewer.brushes.shader.get_shader_parameter("filtered_probes"),"Probe toggle")
	viewer.toggle_rendering(3)
	check(not t.surface.material.get_shader_parameter("multiscale"),"Terrain scale switch")
	viewer.toggle_rendering(4)
	check(viewer.brushes.resident.trim_material.shader == preload("res://shaders/resident_toon.gdshader"),"Toon option")


func switches() -> void:
	viewer.set_rendering(true,true,true,true,false)
	var expected := [true,true,true,true,true]
	for key in [KEY_F2,KEY_F3,KEY_F4,KEY_F5,KEY_F6,KEY_F6,KEY_F5,KEY_F4,KEY_F3,KEY_F2]:
		var press := InputEventKey.new()
		press.pressed = true
		press.keycode = key
		viewer._unhandled_input(press)
		expected[key-KEY_F2] = not expected[key-KEY_F2]
		var actual := [viewer.terrain.materials.calibrated, viewer.brushes.bevels.enabled,
			viewer.probes.filtered, viewer.multiscale, not viewer.toon]
		check(actual == expected, "Non-independent renderer toggle "+OS.get_keycode_string(key))
		check(viewer.brushes.calibrated == actual[0] and
			viewer.brushes.shader.get_shader_parameter("calibrated_stone") == actual[0] and
			viewer.terrain.surface.material.get_shader_parameter("multiscale") == actual[3], "Stale material state")
		check(viewer.render_notice != "" and viewer.render_until > Time.get_ticks_msec(), "Missing HUD feedback")


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	if not viewer.ready_assets:
		quit(1)
		return
	viewer.dims = Vector3i(32,16,4)
	viewer.pid = 1
	pigment()
	geometry()
	transport()
	switches()
	viewer.free()
	print("Finish checks: ",checks," failures: ",failures)
	quit(int(failures>0))
