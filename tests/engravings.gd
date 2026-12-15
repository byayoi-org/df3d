extends SceneTree

const Descriptions = preload("res://scripts/descriptions.gd")
const SITE := Vector3i(106, 86, 139)
const VEIN := Vector3i(106, 86, 135)
const REF := Vector2i(9, 266)
var viewer = preload("res://scripts/main.gd").new()
var failures := 0


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)


func entry(p: Vector3i, ref: Vector2i, tile: int, quality := 1) -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(14)
	for i in 3:
		data.encode_u16(i * 2, p[i])
	data.encode_s32(6, ref.x)
	data.encode_s16(10, ref.y)
	data[12] = tile
	data[13] = quality
	return data


func art(ref: Vector2i, item: int) -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(43)
	data.encode_s32(0, ref.x)
	data.encode_s16(4, ref.y)
	data[6] = 1
	data.encode_s32(7, -1)
	data.encode_u32(11, 1)
	data.encode_u32(15, 4)
	data.encode_s32(19, 1)
	data.encode_s16(23, item)
	return data


func block(p: Vector3i, size: int) -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(size)
	data.encode_u16(0, p.x >> 4)
	data.encode_u16(2, p.y >> 4)
	data.encode_u16(4, p.z)
	return data


func floor_block(p: Vector3i, id: int) -> PackedByteArray:
	var data := block(p, 1542)
	data.encode_u32(6 + 4 * ((p.y & 15) * 16 + (p.x & 15)), id)
	return data


func refresh() -> void:
	viewer.terrain.engravings.refresh(viewer.terrain, viewer.entities.catalog, viewer.dims)


func encoded(p: Vector3i) -> int:
	var texture: ImageTexture = viewer.terrain.engravings.lookup
	if not texture:
		return 0
	var data := texture.get_image().get_data()
	var index := (p.x >> 4) + 12 * ((p.y >> 4) + 12 * p.z)
	var page := data.decode_u32(index * 4)
	return data.decode_u32((page + (p.y & 15) * 16 + (p.x & 15)) * 4) if page else 0


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	if not viewer.ready_assets:
		quit(1)
		return
	viewer.dims = Vector3i(192, 192, 158)
	var t = viewer.terrain
	var e = t.engravings
	var top := entry(SITE, REF, 88)
	var bottom := entry(VEIN, Vector2i(4, 460), 232, 4)
	viewer.packet(69, top + bottom)
	refresh()
	check(not e.atlas, "An absent floor got a pattern")
	viewer.packet(68, floor_block(SITE, 489) + floor_block(VEIN, 43))
	refresh()
	var fallback := encoded(SITE) & 0xffffff
	check(fallback > 0 and encoded(VEIN) >> 24 == 4, "Missing glyph fallback or quality")
	check(encoded(SITE + Vector3i.RIGHT) == 0, "Leaked onto adjacent plain floor")
	var revision: int = t.revision
	viewer.packet(73, art(REF, 7))
	viewer.packet(73, art(Vector2i(4, 460), 84))
	refresh()
	var gate := encoded(SITE) & 0xffffff
	var bench := encoded(VEIN) & 0xffffff
	check(gate > 0 and gate != fallback and gate != bench, "Wrong floor, level or late image")
	check(Descriptions.describe(viewer, SITE).contains("地面雕刻 · 水闸"), "Missing floor subject")
	check(Descriptions.describe(viewer, VEIN).contains("牵引床"), "Mineral floor lost its subject")
	check(t.revision == revision, "Updated art triggered a terrain remesh")
	for material in [viewer.brushes.shader, t.surface.material]:
		check(material.get_shader_parameter("engraving_atlas") == e.atlas, "Unbound atlas")
		check(material.get_shader_parameter("engraving_lookup") == e.lookup, "Unbound page table")
	for p in [SITE, VEIN]:
		var key := Vector3i(p.x >> 4, p.y >> 4, p.z)
		var base: Node3D = t.distant_section(key)
		var group: Node3D = base if p == SITE else base.get_node("Proxy")
		var slab: MultiMesh = group.get_child(0).multimesh
		check((int(slab.buffer[15]) & t.FLOOR_TOP) != 0, "Floor brush missing engraving flag")
		base.free()
	var mask: Image = e.masks[gate - 1]
	check(mask.get_pixel(mask.get_width()/2, mask.get_height()/2).r > .8, "Missing floodgate bars")
	check(mask.get_pixel(0, 0).r == 0, "Mask bleeds at tile seam")
	var old: ImageTexture = e.lookup
	viewer.packet(69, top + bottom)
	viewer.packet(69, top.slice(0, -1))
	refresh()
	check(old == e.lookup, "Repeated or truncated E packet replaced the snapshot")
	viewer.packet(69, entry(SITE, REF, 88, 5) + bottom)
	refresh()
	check(encoded(SITE) == (gate | (5 << 24)), "Quality-only change lost the design")
	viewer.packet(73, art(REF, 84))
	refresh()
	check((encoded(SITE) & 0xffffff) == bench, "Same image ID failed to refresh or deduplicate")
	var hidden := block(SITE, 38)
	hidden.encode_u16(6 + (SITE.y & 15) * 2, 1 << (SITE.x & 15))
	viewer.packet(88, hidden)
	refresh()
	check(encoded(SITE) == 0 and not Descriptions.describe(viewer, SITE).contains("雕刻"), "Hidden art leaked")
	viewer.packet(88, block(SITE, 38))
	refresh()
	check(encoded(SITE) != 0, "Revealed engraving did not return")
	viewer.packet(68, floor_block(SITE, 0))
	refresh()
	check(encoded(SITE) == 0, "Removed slab kept an engraving")
	viewer.packet(69, PackedByteArray())
	refresh()
	check(e.records.is_empty() and not e.lookup and not e.atlas, "Last engraving was not removed")
	viewer.packet(69, bottom)
	refresh()
	viewer.clear_map()
	check(e.records.is_empty() and e.masks.is_empty() and e.designs.is_empty(), "Engravings leaked into new map")
	check(viewer.brushes.shader.get_shader_parameter("engraving_columns") == 0, "Stale engraving shader")
	print("Floor engraving checks failed: ", failures)
	quit(int(failures > 0))
