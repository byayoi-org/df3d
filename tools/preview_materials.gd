extends "res://tests/materials.gd"

# A fixed arrangement for comparing materials across renderers and revisions.
const OUTPUT := "res://.local/preview/"
const Family = Materials.Family
const BUILT := [
	["GINKGO", Family.WOOD], ["WILLOW", Family.WOOD], ["LIMESTONE", Family.STONE],
	["GRANITE", Family.STONE], ["OBSIDIAN", Family.STONE], ["STEEL", Family.METAL], ["COPPER", Family.METAL],
]
const NATURAL := [
	["SAND_YELLOW", Family.SAND], ["LOAM", Family.SOIL], ["CLAY", Family.SOIL],
	["DOLOMITE", Family.STONE], ["GABBRO", Family.STONE], ["MALACHITE", Family.ORE], ["HEMATITE", Family.ORE],
]
var overlay := CanvasLayer.new()
var font := SystemFont.new()
var serial := 0


func label(text: String, x: int, y: int, title := false) -> void:
	var caption := Label.new()
	caption.add_theme_font_override("font", font)
	caption.add_theme_font_size_override("font_size", 26 if title else 22)
	caption.add_theme_color_override("font_color", Color("#f1be75" if title else "#f3ede3"))
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.position = Vector2(x - 150, y)
	caption.size = Vector2(300, 42)
	caption.text = text
	overlay.add_child(caption)


func object_at(kind: String, x: int, y: int, id: int) -> PackedByteArray:
	serial += 1
	var row := object_packet(kind, id, serial)
	for offset in [4, 10]:
		row.encode_s16(offset, x)
		row.encode_s16(offset + 2, y)
	return row


func samples() -> void:
	var tiles := PackedByteArray()
	var objects := PackedByteArray()
	tiles.resize(1542)
	label("墙壁、地板与家具", 900, 14, true)
	label("土壤、岩石与石料", 900, 437, true)
	for col in BUILT.size():
		var upper := col + 1
		var lower := upper + BUILT.size()
		var token := "WOOD" if BUILT[col][1] == Family.WOOD else ""
		viewer.packet(77, raw(upper, BUILT[col][0], BUILT[col][1], token))
		viewer.packet(77, raw(lower, NATURAL[col][0], NATURAL[col][1]))
		var x := 2 * col + 1
		var center := roundi(viewer.camera.unproject_position(Vector3(x + 1, 0, 6)).x)
		label(viewer.terrain.materials.entries[upper].label, center, 386)
		label(viewer.terrain.materials.entries[lower].label, center, 796)
		var soil: bool = NATURAL[col][1] in [Family.SAND, Family.SOIL]
		var group := "SOIL" if soil else ("MINERAL" if NATURAL[col][1] == Family.ORE else "STONE")
		for y in [3, 4, 5, 9, 10, 11]:
			for i in 2:
				var index: int = y * 16 + x + i
				var shape := "WALL" if y in [3, 9] else "FLOOR"
				if not soil and y == 10 and i == 0:
					shape = "BOULDER"
				tiles.encode_u32(6 + 4 * index, tile_id(shape, "CONSTRUCTION" if y < 9 else group))
				tiles.encode_u16(1030 + 2 * index, upper if y < 9 else lower)
		objects.append_array(object_at("building_cabinet", x, 4, upper))
		objects.append_array(object_at("building_box", x + 1, 5, upper))
		if not soil:
			for j in 6:
				objects.append_array(object_at("item_boulder", x + 1, 11, lower))
	viewer.packet(68, tiles)
	viewer.entities.receive_objects(objects, true)
	viewer.entities.visibility(0, 0)
	viewer.terrain.publish(KEY, viewer.terrain.make_section(KEY), true)


func run() -> void:
	root.mode = Window.MODE_WINDOWED
	root.size = Vector2i(1800, 900)
	root.content_scale_size = root.size
	root.add_child(viewer)
	viewer.set_process(false)
	root.add_child(overlay)
	if not viewer.ready_assets or DisplayServer.get_name() == "headless":
		push_error("Material preview requires a graphical renderer, local assets and the voxel worker")
		quit(1)
		return
	font.font_names = ["Microsoft YaHei", "Noto Sans CJK SC", "WenQuanYi Micro Hei"]
	viewer.hud.visible = false
	viewer.mode = 1
	viewer.dims = Vector3i(16, 16, 1)
	viewer.set_level(0)
	viewer.perspective = false
	viewer.update_projection()
	viewer.background.visible = false
	viewer.env.background_mode = Environment.BG_COLOR
	viewer.env.background_color = Color("#14212b")
	viewer.pitch = .64
	viewer.yaw = 0
	viewer.frame_point(Vector3(8, .38, 7.85), 7.9)
	viewer.update_camera()
	viewer.sun.directional_shadow_max_distance = 23.0
	samples()
	viewer.update_lamps()
	while viewer.probes.remaining:
		viewer.probes.step()
	for frame in 18:
		await RenderingServer.frame_post_draw
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUTPUT))
	var path := OUTPUT + "materials-" + RenderingServer.get_current_rendering_method() + ".png"
	print("Preview: ", path)
	quit(int(failures > 0 or root.get_texture().get_image().save_png(path) != OK))
