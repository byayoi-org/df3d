extends SceneTree

# No asset cache or game process needed. Exercise the same building names,
# footprint decoding, batch format and custom vertex data as the live viewer.
const Objects = preload("res://scripts/objects.gd")
const Batch = preload("res://scripts/batch.gd")
const Descriptions = preload("res://scripts/descriptions.gd")
const KINDS := [
	"box", "cabinet", "nest_box", "coffin", "bookcase", "display_furniture", "offering_place",
	"slab", "statue", "armorstand", "weaponrack", "archerytarget", "cage", "traction_bench",
	"trap", "axle_vertical", "axle_horizontal", "gear_assembly", "rollers", "screw_pump",
	"windmill", "water_wheel", "grate_floor", "grate_wall", "bars_vertical", "bars_floor",
	"bridge", "floodgate", "support", "construction", "farmplot", "wagon", "tradedepot"
]
const SIZES := {
	"windmill": Vector2(3,3), "wagon": Vector2(3,3), "tradedepot": Vector2(5,5),
	"axle_horizontal": Vector2(1,7), "water_wheel": Vector2(1,3), "screw_pump": Vector2(1,2),
	"farmplot": Vector2(6,4), "bridge": Vector2(3,7), "rollers": Vector2(1,4)
}
var entities := Objects.new()
var errors := 0


func check(value: bool, message: String) -> void:
	if not value:
		errors += 1
		push_error(message)


func read_pose(buf: PackedFloat32Array, off: int) -> Transform3D:
	# The headless renderer only stores the uploaded instance buffer.
	var pose := Transform3D()
	for i in 3:
		for j in 3:
			pose.basis[j][i] = buf[off+4*i+j]
		pose.origin[i] = buf[off+4*i+3]
	return pose


func check_clearance(b, kind: String) -> void:
	check(not b.buffers.is_empty(), "Missing model for "+kind)
	for key in b.buffers:
		var buf: PackedFloat32Array = b.buffers[key]
		for off in range(0, buf.size(), 16):
			var bounds: AABB = read_pose(buf,off) * b.brushes.meshes[key].get_aabb()
			var top: float = bounds.end.y - b.offset.y
			check(top <= Objects.MAX_HEIGHT + .0001, "%s/%s reaches %.4f" % [kind,key,top])
			if kind in ["wagon", "tradedepot"] and key in ["barrel", "crate"]:
				var deck := .37 if kind=="wagon" else .08
				var base := read_pose(b.buffers["building_"+kind],0) * (Vector3.UP*deck)
				check(is_equal_approx(bounds.position.y,base.y), kind+" floating cargo")


func check_batch(kind: String, span: Vector2) -> void:
	var b := Batch.new(entities.brushes)
	entities.building(b, kind, span, 0, -1, Vector3i.ZERO)
	check_clearance(b,kind)
	var key := "building_"+kind
	check(b.buffers.has(key) and not b.buffers.has("window"), kind+" model dispatch")
	if not b.buffers.has(key):
		return
	var buf: PackedFloat32Array = b.buffers[key]
	var expected := int(span.x*span.y) if kind in entities.fixtures.TILED else 1
	check(buf.size() == 16*expected, kind+" instance count")
	for off in range(0, buf.size(), 16):
		var pose := read_pose(buf,off)
		var bounds: AABB = pose * entities.brushes.meshes[key].get_aabb()
		var extent := bounds.get_center().abs() + bounds.size*.5
		check(bounds.is_finite() and bounds.has_volume(), kind+" invalid transform")
		check(extent.x <= span.x*.5+.001 and extent.z <= span.y*.5+.001, kind+" footprint "+str(bounds))
		check(bounds.position.y >= -.001 and bounds.position.y <= .02,
			kind+" elevation "+str(bounds))


func check_props() -> void:
	# Tall, centre-origin stand-ins exercise the imported meshes without the cache.
	var tall := BoxMesh.new()
	tall.size = Vector3(1,3,.4)
	var meshes: Dictionary = entities.brushes.meshes
	for key in ["table","chair","bed","well","door","kiln","forge","anvil","bench","crate","barrel"]:
		meshes[key] = tall
	var panel := BoxMesh.new()
	panel.size = Vector3(2,.15,2)
	meshes.hatch = panel
	var brush := ArrayMesh.new()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(-.5,0,-.5),Vector3(.5,1,.5)])
	brush.add_surface_from_arrays(Mesh.PRIMITIVE_POINTS, arrays)
	for key in ["window","post","floor","beam"]:
		meshes[key] = brush
	for kind in ["table","chair","bed","well","door","hatch","window_glass","window_gemstone",
			"road_dirt","road_paved","furnace","workshop"]:
		for sub in ([0,16] if kind in ["door","hatch"] else [5]):
			var b := Batch.new(entities.brushes)
			b.offset = Vector3(103.5,139,81.5)
			var span := Vector2(3,3) if kind in ["workshop","furnace"] else Vector2.ONE
			entities.building(b,kind,span,0,sub,Vector3i(103,81,139))
			check_clearance(b,kind)
			if kind=="door":
				var frame: AABB = read_pose(b.buffers.door,0) * tall.get_aabb()
				check(frame.size.x > .72, "Door frame no longer meets the posts")
			if kind=="hatch" and sub==16:
				var leaf: AABB = read_pose(b.buffers.hatch,0) * panel.get_aabb()
				check(leaf.size.z > .8, "Closed hatch no longer spans its frame")


func check_mesh(kind: String) -> void:
	var key := "building_"+kind
	var mesh: ArrayMesh = entities.brushes.meshes[key]
	check(mesh.resource_name == key and mesh.get_surface_count()==1, key+" shared surface")
	check(mesh.surface_get_material(0) == entities.fixtures.material, key+" lighting material")
	var data := mesh.surface_get_arrays(0)
	var points: PackedVector3Array = data[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = data[Mesh.ARRAY_NORMAL]
	var paint: PackedByteArray = data[Mesh.ARRAY_CUSTOM0]
	check(points.size()>100 and paint.size()==points.size()*4 and paint[0]!=0, key+" finish attributes")
	var indices: PackedInt32Array = data[Mesh.ARRAY_INDEX]
	for i in range(0, indices.size(), 3):
		var a := indices[i]
		var u := points[indices[i+1]]-points[a]
		var v := points[indices[i+2]]-points[a]
		if not normals[a].is_normalized() or not v.cross(u).dot(normals[a])>0:
			check(false, key+" face orientation "+str(i))
			break
	if kind == "nest_box":
		var size := mesh.get_aabb().size
		check(size.y < .4 and size.x > .5 and size.z > .4, "Nest should have a low, broad silhouette")
		check(Descriptions.OBJECTS[key] == "巢箱", "Nest inspector name")


func packet(id: int, at: Vector3i, kind: String, span := Vector2i.ONE, stage := 1) -> PackedByteArray:
	var name_bytes := ("building_"+kind).to_ascii_buffer()
	var data := PackedByteArray()
	data.resize(21)
	data.encode_s32(0,id)
	var values := [at.x,at.y,at.z,at.x+span.x-1,at.y+span.y-1,420,stage,-1]
	for i in values.size():
		data.encode_s16(4+i*2,values[i])
	data[20] = name_bytes.size()
	data.append_array(name_bytes)
	return data


func check_packets() -> void:
	var data := packet(191,Vector3i(100,112,132),"nest_box")
	data += packet(192,Vector3i(102,112,132),"nest_box",Vector2i.ONE,0)
	entities.receive_objects(data)
	var level: Node3D = entities.stationary[132]
	var mm: MultiMesh = level.get_child(0).multimesh
	check(entities.building_count == 2 and mm.instance_count == 2, "Nest instances not grouped")
	check(mm.mesh == entities.brushes.meshes.building_nest_box, "Regenerated mesh")
	check(entities.details[Vector3i(100,112,132)] == [191,1,-1], "Lost inspection metadata")
	check(mm.buffer[3]==100.5 and mm.buffer[7]==132 and mm.buffer[11]==112.5, "Nest anchor")
	check(mm.buffer[14]==1 and is_equal_approx(mm.buffer[30],.59), "Build stage tint")
	entities.receive_objects(data)
	check(entities.stationary[132] == level, "Unchanged packet caused a rebuild")
	entities.visibility(131,131)
	check(not level.visible, "Cut level still rendered")
	# Installed artwork has its own mesh key and bypasses ordinary model placement.
	var ref := Vector2i(3,4)
	entities.catalog.statues[193] = {"ref":ref,"quality":3}
	entities.catalog.images[ref] = {"elements":[{"kind":0,"token":"DWARF","caste":1,"histfig":1,"count":1}]}
	entities.receive_objects(packet(193,Vector3i(101,112,132),"statue"))
	var statue: MultiMesh = entities.stationary[132].get_child(0).multimesh
	var bounds := read_pose(statue.buffer,0) * statue.mesh.get_aabb()
	check(bounds.size.y > .5 and bounds.end.y <= 132+Objects.MAX_HEIGHT+.0001, "Statue height")
	entities.receive_objects(PackedByteArray())
	check(entities.stationary.is_empty() and entities.details.is_empty(), "Stale buildings")


func instances(level: int, kind: String) -> Array[Transform3D]:
	var result: Array[Transform3D] = []
	for child in entities.stationary[level].get_children():
		var mm: MultiMesh = child.multimesh
		if mm.mesh.resource_name == "building_"+kind:
			for i in mm.instance_count:
				result.append(read_pose(mm.buffer,i*16))
	return result


func tooth_profiles(pose: Transform3D) -> Array:
	# Project the actual teeth onto the gear plane, including the bevels.
	var mesh: ArrayMesh = entities.brushes.meshes.building_gear_teeth_long
	var teeth := {}
	for p: Vector3 in mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]:
		var index := roundi(atan2(p.x,p.z)*16/TAU)
		if not teeth.has(index):
			teeth[index] = PackedVector2Array()
		var q := pose*p
		teeth[index].append(Vector2(q.x,q.z))
	var profiles := []
	for tooth in teeth.values():
		profiles.append(Geometry2D.convex_hull(tooth))
	return profiles


func check_vertical_joint(level: int, kind: String) -> void:
	var shafts := instances(level,kind)
	var joints := instances(level+1,"gear_lower")
	check(shafts.size()==1 and joints.size()==1, "Missing joint above "+kind)
	if shafts.size()!=1 or joints.size()!=1:
		return
	var shaft: AABB = entities.brushes.meshes["building_"+kind].get_aabb()
	var joint: AABB = entities.brushes.meshes.building_gear_lower.get_aabb()
	var top := shafts[0] * (Vector3.UP*shaft.end.y)
	var foot := joints[0] * (Vector3.UP*joint.position.y)
	check(is_equal_approx(top.y-level,Objects.MAX_HEIGHT), kind+" exceeds or misses the ceiling")
	check(top.is_equal_approx(foot), "Disconnected shaft above "+kind)


func check_transmission() -> void:
	var at := Vector3i(12,12,6)
	var gear := packet(1,at,"gear_assembly")
	for d: Vector3i in [Vector3i.RIGHT, Vector3i.UP]:
		var axis := Vector3(d.x,0,d.y)
		var span := Vector2i(1+d.x,1+d.y)
		entities.receive_objects(gear + packet(2,at+d,"gear_assembly"))
		var pair := instances(at.z,"gear_teeth_long")
		check(pair.size()==2 and instances(at.z,"gear_teeth").size()==6, "Wrong gear contact sides")
		if pair.size() != 2:
			continue
		var first := tooth_profiles(pair[0])
		var second := tooth_profiles(pair[1])
		check(first.size()==4 and second.size()==4, "Missing teeth")
		var line := Vector2(d.x,d.y)
		var seam := line.dot(Vector2(at.x,at.y)) + 1
		var reach := Vector2(-INF,INF)
		for a in first:
			for p: Vector2 in a:
				reach.x = maxf(reach.x,p.dot(line))
			for b in second:
				check(Geometry2D.intersect_polygons(a,b).is_empty(), "Gear teeth intersect")
		for b in second:
			for p: Vector2 in b:
				reach.y = minf(reach.y,p.dot(line))
		check(reach.x > seam+.02 and reach.y < seam-.02, "Gear teeth do not interleave")

		# A single tile, a separate two-tile run and two end gears, out of order.
		var run := packet(3,at+d,"axle_horizontal") + packet(4,at+d*2,"axle_horizontal",span)
		entities.receive_objects(run + packet(5,at+d*4,"gear_assembly") + gear)
		var shafts := instances(at.z,"axle_horizontal")
		var ends := instances(at.z,"gear_pinion")
		check(shafts.size()==3 and ends.size()==2, "Missing axle or coupling")
		if shafts.size()!=3 or ends.size()!=2:
			continue
		var axle: AABB = entities.brushes.meshes.building_axle_horizontal.get_aabb()
		var pinion: AABB = entities.brushes.meshes.building_gear_pinion.get_aabb()
		var joint := ends[1]*Vector3(0,.30,pinion.end.z)
		for pose in shafts:
			check(pose.basis.z.is_equal_approx(axis), "Misaligned axle")
			check(joint.is_equal_approx(pose*Vector3(0,.30,axle.position.z)), "Axle seam")
			joint = pose*Vector3(0,.30,axle.end.z)
		check(joint.is_equal_approx(ends[0]*Vector3(0,.30,pinion.end.z)), "Disconnected axle end")
		entities.receive_objects(gear + packet(6,at+d,"axle_horizontal",Vector2i(span.y,span.x)))
		check(instances(at.z,"gear_pinion").is_empty(), "Coupled to a perpendicular shaft")

	var below := packet(7,at+Vector3i.FORWARD,"gear_assembly")
	var above := packet(8,at+Vector3i.BACK,"axle_vertical")
	above += packet(9,at+Vector3i.BACK*2,"axle_vertical")
	entities.receive_objects(gear+below+above)
	check(instances(6,"gear_lower").size()==1 and instances(6,"gear_upper").size()==1
		and instances(5,"gear_upper").size()==1, "Missing cross-level spindle")
	check_vertical_joint(5,"gear_upper")
	check_vertical_joint(6,"gear_upper")
	check_vertical_joint(7,"axle_vertical")
	entities.receive_objects(above)
	check(instances(7,"gear_lower").is_empty(), "Stale joint below vertical axle")
	entities.receive_objects(gear+below+above)
	entities.receive_objects(gear)
	check(instances(6,"gear_lower").is_empty() and instances(6,"gear_upper").is_empty(),
		"Stale spindle after removing adjacent levels")
	var mill := packet(10,at+Vector3i(-1,-1,1),"windmill",Vector2i(3,3))
	entities.receive_objects(gear+packet(11,at+Vector3i.RIGHT,"gear_assembly")+mill)
	var shafts := instances(6,"gear_upper")
	check(shafts.size()==1 and shafts[0].origin==Vector3(12.5,6,12.5), "Only the mill hub accepts a spindle")
	check_vertical_joint(6,"gear_upper")
	for part in ["gear_teeth","gear_teeth_long","gear_pinion","gear_upper","gear_lower"]:
		check_mesh(part)


func _initialize() -> void:
	entities.brushes = {"sizes":{}, "meshes":{}}
	check(Objects.MAX_HEIGHT <= .75-.069, "No clearance for the displaced floor above")
	check_props()
	for kind in KINDS:
		var span: Vector2 = SIZES.get(kind, Vector2.ONE)
		check_batch(kind,span)
		if span.x!=span.y:
			check_batch(kind,Vector2(span.y,span.x))
		check(Descriptions.OBJECTS.has("building_"+kind),kind+" missing inspector name")
		check_mesh(kind)
	check(entities.fixtures.missing.is_empty(),"Unclassified building")
	check_packets()
	check_transmission()
	entities.root.free()
	print("Building models: ", KINDS.size(), "  Failures: ",errors)
	quit(int(errors>0))
