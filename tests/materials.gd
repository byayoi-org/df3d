extends SceneTree

const Materials = preload("res://scripts/materials.gd")
const Batch = preload("res://scripts/batch.gd")
const Descriptions = preload("res://scripts/descriptions.gd")
const M = preload("res://scripts/brushes.gd").Mat
const KEY := Vector3i.ZERO
const SITE := Vector3i(5, 6, 0)
const CELL := 5 + 16 * 6
const HIGH_ID := 3842 # Exercise high bits, with the same low nibble as fire.
var viewer = preload("res://scripts/main.gd").new()
var failures := 0


func _initialize() -> void:
	run.call_deferred()


func check(valid: bool, message: String) -> void:
	if not valid:
		push_error(message)
		failures += 1


func raw(id: int, source: String, family: int, token := "", rgb := 0x808080) -> PackedByteArray:
	var packet := PackedByteArray()
	packet.resize(14)
	packet.encode_u16(0, id)
	packet.encode_s16(2, 420 if family == Materials.Family.WOOD else 0)
	packet.encode_s32(4, id + 100)
	packet.encode_s32(8, rgb)
	packet[12] = family
	packet[13] = token.length()
	packet.append_array(token.to_ascii_buffer())
	packet.append(source.length())
	packet.append_array(source.to_ascii_buffer())
	return packet


func tile_id(shape: String, group: String) -> int:
	for i in viewer.brushes.tiles.size():
		var info: Array = viewer.brushes.tiles[i]
		if info[0] == shape and info[1] == group and (info[2] in ["", "NORMAL"] or (group == "CONSTRUCTION" and info[2] == "SMOOTH")):
			return i
	check(false, "Missing tile " + shape + " " + group)
	return 0


func patch(shape: String, group: String, id: int) -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(1542)
	data.encode_u32(6 + CELL * 4, tile_id(shape, group))
	data.encode_u16(1030 + CELL * 2, id)
	return data


func object_packet(kind: String, id: int, number := 57) -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(21)
	data.encode_s32(0, number)
	for i in 5:
		data.encode_s16(4 + 2*i, SITE[i % 3])
	data.encode_s16(14, viewer.terrain.materials.entries[id].type)
	data.encode_s16(16, 1)
	data[20] = kind.length()
	data.append_array(kind.to_ascii_buffer())
	data.append(id & 255)
	data.append(id >> 8)
	return data


func instance_id(data: PackedFloat32Array, index := 0) -> int:
	return (int(data[16*index + 12]) >> 5) | ((int(data[16*index + 13]) >> 5) << 6)


func terrain_checks() -> void:
	var t = viewer.terrain
	for shape in ["FLOOR","WALL","RAMP","FORTIFICATION"]:
		for id in [1, 2, 3, HIGH_ID]:
			var data := patch(shape, "CONSTRUCTION", id)
			viewer.packet(68, data)
			var version: int = t.revision
			viewer.packet(68, data)
			check(t.revision == version, "Unchanged terrain dirtied the mesh")
			var batch := Batch.new(viewer.brushes)
			t.tile(batch, SITE.x, SITE.y, SITE.z, t.blocks[KEY][CELL])
			var buf: PackedFloat32Array = batch.buffers.values()[0]
			var row: Dictionary = t.materials.entries[id]
			check(instance_id(buf) == id and (int(buf[13]) & 31) == row.built.y, shape + " lost material")
			check(Descriptions.describe(viewer,SITE).contains(row.label), shape + " lost label")
			check(not batch.finish_id, "Material inherited by next tile")
	var version: int = t.revision
	t.receive(patch("FORTIFICATION", "CONSTRUCTION", 1), true)
	check(t.revision > version, "Material-only terrain edit was ignored")
	for id in [4,5,6]:
		t.receive(patch("FLOOR","SOIL",id), true)
		var entry: int = t.tile(null, SITE.x, SITE.y, 0, t.blocks[KEY][CELL])
		check(((entry >> 8) & 31) == [M.DIRT,M.CLAY,M.SAND][id-4], "Soil texture")
	for shape in ["BOULDER","PEBBLES","WALL","FLOOR"]:
		t.receive(patch(shape,"STONE",HIGH_ID), true)
		var job: Dictionary = t.snapshot(KEY)
		var entry: int = job.ground[324 + 6 + 7 * 18]
		check(t.finish_from_entry(entry) == HIGH_ID and job.emitters.is_empty(), "Palette became a light")
		var far: Node3D = t.distant_section(KEY)
		for node in far.get_node("Proxy").get_children():
			check(instance_id(node.multimesh.buffer) == HIGH_ID, "Distant terrain lost pigment")
		far.free()
		t.surface.generate(job.ground)
		var styles: PackedFloat32Array = t.surface.response[Mesh.ARRAY_CUSTOM0]
		var got_detail := false
		var ok := true
		for index in range(0, styles.size(), 4):
			var key := int(styles[index])
			var slot := ((key >> 10) & 255) | (((key >> 19) & 15) << 8)
			ok = ok and key & (1 << 23) and slot == HIGH_ID
			got_detail = got_detail or bool(key & (1 << 18))
		check(not styles.is_empty() and ok, "Lost ID in native surface")
		check(got_detail == (shape in ["BOULDER","PEBBLES"]), "Lost stone detail flag")
	t.receive(patch("WALL","STONE",1).slice(0,1030))
	check(t.material_at(5,6,0).is_empty(), "Legacy update reused material")


func object_checks() -> void:
	var entities = viewer.entities
	for kind in ["building_table","building_cabinet","building_chair","item_boulder","item_wood","item_barrel","item_bar"]:
		var previous: Node
		for id in [1, HIGH_ID, 2, 3]:
			var packet := object_packet(kind,id)
			entities.receive_objects(packet,true)
			var level: Node = entities.stationary[0]
			check(level != previous, "Material-only change failed to refresh " + kind)
			previous = level
			entities.receive_objects(packet,true)
			check(level == entities.stationary[0], "Unexpected rebuild")
			check(instance_id(level.get_child(0).multimesh.buffer) == id, "Instance ID " + kind)
			check(Descriptions.describe(viewer,SITE).contains(viewer.terrain.materials.entries[id].label), "Inspection " + kind)
	var pile := object_packet("item_boulder", 1) + object_packet("item_boulder", HIGH_ID, 58)
	entities.receive_objects(pile,true)
	var buf: PackedFloat32Array = entities.stationary[0].get_child(0).multimesh.buffer
	check(instance_id(buf) == 1 and instance_id(buf,1) == HIGH_ID, "Mixed stack reused first material")
	check(entities.item_materials[SITE].size() == 2, "Mixed pile labels")


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	if not viewer.ready_assets:
		quit(1)
		return
	viewer.packet(77,raw(1,"LIMESTONE",9)+raw(2,"STEEL",2)+raw(3,"PINE",1,"WOOD"))
	viewer.packet(77,raw(4,"LOAM",7)+raw(5,"CLAY",7)+raw(6,"SAND_RED",6)+raw(HIGH_ID,"OBSIDIAN",9))
	var entries: Dictionary = viewer.terrain.materials.entries
	check(entries[1].color != entries[HIGH_ID].color, "Same raw grey collapsed different minerals")
	check(entries[3].token == "WOOD" and entries[3].source == "PINE", "Source missing")
	check(entries[2].built.x == M.IRON and entries[3].built.y == M.PLANK, "Built material layers")
	terrain_checks()
	object_checks()
	viewer.clear_map()
	check(entries.is_empty() and viewer.terrain.material_blocks.is_empty(), "Map reset leaked raw IDs")
	check(viewer.entities.item_materials.is_empty() and viewer.entities.building_materials.is_empty(), "Stale labels")
	print("Material checks failed: ", failures)
	quit(int(failures > 0))
