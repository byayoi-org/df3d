extends SceneTree

# Run with --headless --path . --script tests/residents.gd and the schema 5 cache.
const Brushes = preload("res://scripts/brushes.gd")
const Objects = preload("res://scripts/objects.gd")
var brushes := Brushes.new()
var entities := Objects.new()
var faults := 0


func check(ok: bool, message: String) -> void:
	if not ok:
		faults += 1
		push_error(message)


func unit(id: int, job: int, race := 0) -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(16)
	data.encode_s32(0, id)
	data.encode_u16(8, 2)
	data.encode_u16(10, 1)
	data.encode_s16(12, job)
	data.encode_u16(14, race)
	return data


func clothing(kind: String, part: String, material: String, base: int, dye := -1, quality := 0, wear := 0) -> PackedByteArray:
	var item := PackedByteArray()
	item.resize(36)
	item.encode_s32(0,120)
	item.encode_s16(4,24)
	item.encode_s32(6,186)
	item.encode_s16(10,8)
	item[12] = 1 if kind.begins_with("ITEM_SHOES") else 0
	item[13] = 127 if kind == "ITEM_ARMOR_DRESS" else 0
	item[14] = item[13]
	item[15] = quality
	item[16] = wear
	item[17] = 3
	item[18] = 1
	item[19] = 0
	item.encode_s32(20,base)
	item.encode_s32(24,dye)
	item.encode_s32(28,-1)
	item.encode_s32(32,-1)
	for token in [kind,part,material,"SHEEP"]:
		item.append(token.length())
		item.append_array(token.to_ascii_buffer())
	return item


func profile(id: int, garments: PackedByteArray, growth := 100, haircut := 2) -> PackedByteArray:
	var row := PackedByteArray()
	row.resize(53)
	row.fill(100)
	row[0] = 1
	row[1] = 125
	row[2] = 108
	row[3] = growth
	row[5] = 112
	row[10] = 75
	row[11] = 130
	row.encode_s32(15,0x36454f)
	row.encode_s32(19,0xffdab9)
	row.encode_s32(23,0x0047ab)
	for i in 4:
		row[27+i*3] = haircut if i == 0 else 4
		row.encode_u16(28+i*3,183)
	row.append_array(garments)
	var header := PackedByteArray()
	header.resize(8)
	header.encode_s32(0,id)
	header.encode_u32(4,row.size())
	return header + row


func body(id: int) -> Skeleton3D:
	return entities.actors[id].node.get_child(0)


func face_top(s: Skeleton3D) -> float:
	var head: Transform3D = s.transform * s.get_bone_global_pose(17) * brushes.resident.skin.get_bind_pose(17)
	return (head * s.get_node("face").mesh.get_aabb()).end.y


func art_packet() -> PackedByteArray:
	# Two subjects, a moose surrounded by ten stars. The predicate carries
	# a one-byte bit array to exercise variable-length relation decoding.
	var d := PackedByteArray()
	d.resize(70)
	d.encode_s32(0,1)
	d[6] = 1
	d.encode_s32(7,-1)
	d.encode_u32(11,2)
	d.encode_s32(19,1)
	d.encode_s16(27,-1)
	d.encode_s32(29,-1)
	d.encode_s32(33,3)
	d.encode_s32(37,10)
	d.encode_s16(45,-1)
	d.encode_s32(47,1)
	d.encode_s32(55,1)
	d.encode_s32(64,1)
	d.encode_s16(68,1)
	return d


func art_file(image: PackedByteArray) -> PackedByteArray:
	# First member populated, empty name, no general_ref and 499 empty slots.
	var chunk := PackedByteArray([1,0,0,0])+image.slice(6)
	var end := chunk.size()+36
	chunk.resize(end+499)
	chunk.encode_s32(end-6,1)
	var compressed := chunk.compress(FileAccess.COMPRESSION_DEFLATE)
	var d := PackedByteArray([1,0,0,0,255,255,18,14,0,0,1,0,0,0,0,0,0,0])
	d.encode_u32(14,compressed.size())
	return d+compressed


func finery(dress: PackedByteArray) -> void:
	var stitch := PackedByteArray()
	stitch.resize(28)
	stitch[0] = 1
	stitch[1] = 5
	stitch.encode_s16(2,24)
	stitch.encode_s32(8,0xffffff)
	stitch.encode_s32(12,0xffbb33)
	stitch.encode_s32(16,1)
	stitch[22] = 3
	stitch[23] = 4
	stitch.encode_s32(24,-1)
	stitch.append_array(PackedByteArray([4,83,73,76,75,0]))
	var ear := clothing("item_earring","R_EAR","BONE",0xfff9e1)
	ear.encode_s32(0,121)
	ear.append_array(PackedByteArray([3,2,72,68,0,0]))
	var ring := clothing("item_ring","FINGER1","TOOTH",0xfff9e1)
	ring.encode_s32(0,122)
	ring.append_array(PackedByteArray([2,2,76,72,0,0]))
	var outfit := dress+PackedByteArray([2,0,1,0])+stitch+ear+ring
	var female := profile(10,outfit)
	female[8] = 0
	var male := profile(11,dress+PackedByteArray([2,0,0,0]))
	var units := unit(10,0)+unit(11,0)
	var catalog = entities.catalog
	catalog.species = PackedStringArray(["MOOSE"])
	catalog.names(PackedByteArray([1,0,0,0,4,83,84,65,82,0,0,0,0]))
	entities.receive_profiles(female+male,true)
	entities.receive_units(units)
	var unchanged := body(11)
	check(body(10).scale.x < unchanged.scale.x, "adult silhouettes")
	check(body(10).get_node("face").mesh != unchanged.get_node("face").mesh,"jaw mesh")
	check(body(10).get_node("face").get_instance_shader_parameter("shape").z == -1,"female face")
	check(unchanged.get_node("face").get_instance_shader_parameter("shape").z == 1,"male face")
	check(body(10).get_node("ITEM_ARMOR_DRESS_UB").get_meta("item_id")==120,"same garment")
	check(not body(10).has_node("detail_120_0"),"fabricated unresolved image")
	var image := art_packet()
	check(not catalog.receive(image.slice(0,-1)) and catalog.images.is_empty(),"partial art record")
	var file := art_file(image)
	check(not catalog.receive(file.slice(0,-1)) and catalog.images.is_empty(),"partial art file")
	check(catalog.receive(file) and catalog.images.size()==1,"compressed art chunk")
	entities.receive_profiles(female+male,true)
	entities.receive_units(units)
	check(body(11)==unchanged,"unrelated art rebuilt another figure")
	var ornament := body(10).get_node("item_earring_R_EAR")
	check(ornament.get_meta("item_id")==121 and ornament.mesh.get_aabb().end.x<0,"right earring")
	var band := body(10).get_node("item_ring_FINGER1")
	check(band.get_meta("item_id")==122 and band.mesh.surface_get_arrays(0)[Mesh.ARRAY_BONES][0]==76,"left thumb ring")
	var detail := body(10).get_node_or_null("detail_120_0")
	check(detail!=null,"missing embroidery")
	if detail:
		var design: Dictionary = detail.get_meta("design")
		check(design.image.elements[0].token=="MOOSE" and design.image.elements[1].token=="STAR","art tokens")
		check(design.image.elements[1].count==10 and design.image.relations==[Vector3i(0,1,1)],"art composition")
		check(detail.mesh.surface_get_array_len(0)>1000 and detail.mesh.get_aabb().size.z>.01,"raised stitches")
		check(detail.get_instance_shader_parameter("dye").is_equal_approx(brushes.resident.tint(0xffbb33,3)),"thread dye")
		check(detail.get_instance_shader_parameter("craft")==Vector4(5,2,3,4),"stitch qualities")
	entities.receive_profiles(profile(10,outfit.slice(0,-1)),true)
	check(entities.looks.size()==2 and entities.looks[10].worn.size()==3,"partial W snapshot")
	image.encode_s32(37,5)
	check(catalog.receive(image) and catalog.receive(file),"live image refresh")
	entities.receive_profiles(female+male,true)
	entities.receive_units(units)
	check(entities.looks[10].worn[0].decorations[0].image.elements[1].count==5,"older file replaced live art")
	var plain := profile(10,dress+PackedByteArray([2,0,0,0]))
	plain[8]=0
	entities.receive_profiles(plain+male,true)
	entities.receive_units(units)
	check(not body(10).has_node("item_earring_R_EAR") and not body(10).has_node("item_ring_FINGER1"),"removed jewelry still visible")
	check(not body(10).has_node("detail_120_0") and body(10).has_node("ITEM_ARMOR_DRESS_UB"),"removed embroidery still visible")
	entities.receive_profiles(male,true)
	entities.receive_units(unit(11,0))
	check(not entities.actors.has(10) and body(11)==unchanged,"independent accessory removal")


func signature(s: Skeleton3D) -> Array:
	var result := [s.scale]
	for child in s.get_children():
		result.append([child.name,child.mesh,child.get_instance_shader_parameter("dye"),child.get_instance_shader_parameter("craft")])
	return result


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	if not brushes.load_local():
		push_error("Missing resident rig or local assets")
		quit(1)
		return
	root.add_child(entities.root)
	entities.brushes = brushes
	entities.species = PackedStringArray(["DWARF","HUMAN"])
	entities.visibility(2,2)
	var units := unit(10,0) + unit(11,16) + unit(12,103) + unit(13,104) + unit(14,0,1)
	units.encode_u16(10, 2)
	entities.receive_units(units)
	var fallback := signature(body(10))
	check(fallback == signature(body(11)), "no outfit from id or profession on old streams")
	check(not body(10).has_node("hair") and not body(10).has_node("beard"), "invented hairstyle")
	var dress := clothing("ITEM_ARMOR_DRESS","UB","SILK",0xffffff,0x3d8bcc,4,2)
	var cap := clothing("ITEM_HELM_CAP","HD","HAIR",0x808080)
	var shoes := clothing("ITEM_SHOES_SHOES","LF","LEATHER",0x964b00) + clothing("ITEM_SHOES_SHOES","RF","THREAD",0x808080)
	var gloves := clothing("ITEM_GLOVES_GLOVES","RH","LEATHER",0x964b00,0x123456)
	var clothes := dress + cap + shoes + gloves
	var others := profile(11,clothes) + profile(12,dress,58) + profile(13,dress,7,4) + profile(14,dress)
	var looks := profile(10,clothes) + others
	entities.receive_profiles(looks)
	entities.receive_units(units)
	var original := body(10)
	var second := body(11)
	check(signature(original) == signature(second), "same data must give the same figure")
	check(not entities.actors[10].dwarf, "visitor counted as native")
	check(original.has_node("hair") and not original.has_node("beard"), "shaved facial hair")
	check(not body(13).has_node("hair"), "shaved head")
	check(body(13).scale.y < body(12).scale.y and body(12).scale.y < original.scale.y, "growth")
	check(body(14).has_node("ITEM_ARMOR_DRESS_UB"), "human profile")
	check(face_top(body(14))>1.2*face_top(original) and face_top(body(14))<.76,"human/dwarf standing height")
	var face := original.get_node("face")
	var nose: Vector4 = face.get_instance_shader_parameter("nose")
	var eyes: Vector4 = face.get_instance_shader_parameter("eyes")
	check(nose.y > .29 and nose.x < -.24 and eyes.x > .11, "facial modifiers")
	check(face.get_instance_shader_parameter("iris").is_equal_approx(brushes.resident.tint(0x0047ab)), "iris colour")
	var garment := original.get_node("ITEM_ARMOR_DRESS_UB")
	check(garment.get_instance_shader_parameter("dye").is_equal_approx(brushes.resident.tint(0x3d8bcc,3)), "dyed silk")
	check(garment.get_instance_shader_parameter("craft") == Vector4(4,2,3,1), "quality and wear")
	var hat := original.get_node("ITEM_HELM_CAP_HD")
	check(hat.get_instance_shader_parameter("dye").is_equal_approx(brushes.resident.tint(0x808080,2)), "undyed wool")
	check(original.get_node("ITEM_SHOES_SHOES_LF").get_instance_shader_parameter("dye").w == 4, "left leather shoe")
	check(original.get_node("ITEM_SHOES_SHOES_RF").get_instance_shader_parameter("dye").w == 1, "right cloth shoe")
	check(original.get_node("hand_1").get_instance_shader_parameter("dye").w == -1, "left hand bare")
	check(original.get_node("hand_-1").get_instance_shader_parameter("dye").w == 4, "right glove")
	var head: Transform3D = original.transform * original.get_bone_global_pose(17) * brushes.resident.skin.get_bind_pose(17)
	check((head * hat.mesh.get_aabb()).end.y < .76, "cap intersects ceiling")
	entities.receive_profiles(looks.slice(0,11))
	entities.receive_profiles(looks.slice(0,-1))
	entities.receive_profiles(profile(10,dress.slice(0,-1)))
	entities.receive_units(units.slice(0,15))
	check(entities.actors.size() == 5 and entities.looks.size() == 5, "truncated packets")
	entities.receive_profiles(looks)
	entities.receive_units(units)
	check(body(10) == original, "unchanged profile rebuilt")
	entities.visibility(3,4)
	check(not original.is_visible_in_tree(), "section cut")
	entities.visibility(1,2)
	check(original.is_visible_in_tree(), "section restore")
	entities.actors[10].node.rotation.y = .72
	units.encode_s16(12,104)
	entities.receive_units(units)
	check(body(10) == original, "profession-only change rebuilt figure")
	var changed := clothes.duplicate()
	changed[15] = 5
	entities.receive_profiles(profile(10,changed)+others)
	entities.receive_units(units)
	check(body(10) != original and body(10).get_node("ITEM_ARMOR_DRESS_UB").get_instance_shader_parameter("craft").x == 5, "quality refresh")
	entities.receive_profiles(profile(10,dress)+others)
	entities.receive_units(units)
	check(not body(10).has_node("ITEM_HELM_CAP_HD"), "removed cap still visible")
	check(is_equal_approx(entities.actors[10].node.rotation.y, .72), "lost facing")
	check(body(11) == second, "unrelated actor changed")
	finery(dress)
	entities.receive_units(PackedByteArray())
	check(entities.actors.is_empty(), "departed units")
	entities.clear()
	check(entities.looks.is_empty(), "appearance leaked into another fortress")
	check(entities.catalog.images.is_empty(), "designs leaked into another fortress")
	entities.species = PackedStringArray(["DWARF"])
	entities.receive_units(unit(10,0))
	check(signature(body(10)) == fallback, "legacy appearance changed after reset")
	entities.receive_looks(PackedByteArray([10,0,0,0,1,125,108,5,7,75,130,112]))
	entities.receive_units(unit(10,0))
	check(body(10).get_node("face").get_instance_shader_parameter("nose").x < -.24, "legacy A facial traits")
	print("Resident checks failed: ", faults)
	quit(int(faults != 0))
