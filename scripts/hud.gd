extends Control

const Descriptions = preload("res://scripts/descriptions.gd")
const PAPER = Color("#f3eddb")
const GOLD = Color("#e9bb75")
const TEAL = Color("#75ddbe")
const MUTE = Color("#a4b4be")
const PANEL = Color("#0d1b24f5")
const HAIR = Color("#354752")
const MAP_ROCK = Color("#14202b")
const MAP_STAIRS = Color("#c8afff")
var viewer
var font := SystemFont.new()
var bold := SystemFont.new()
var mono := SystemFont.new()
var buttons := {}
var minimap: Texture2D
var map_rect := Rect2()
var map_bounds := Rect2()
var layer_info := ""


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	font.font_names = ["Source Han Sans SC", "Noto Sans CJK SC", "Microsoft YaHei"]
	bold.font_names = font.font_names
	bold.font_weight = 700
	mono.font_names = ["JetBrains Mono", "DejaVu Sans Mono", "monospace"]


func box(rect: Rect2, col: Color = PANEL, radius: int = 9, edge: Color = HAIR) -> void:
	var style := StyleBoxFlat.new()
	style.bg_color = col
	style.border_color = edge
	style.set_border_width_all(1)
	style.set_corner_radius_all(radius)
	draw_style_box(style, rect)


func label(x: float, y: float, s: String, px: int = 16, color: Color = PAPER, weight: int = 0) -> void:
	var f: Font = mono if weight == 2 else (bold if weight else font)
	draw_string(f, Vector2(x, y), s, HORIZONTAL_ALIGNMENT_LEFT, -1, px, color)


func button(x: float, y: float, w: float, key: String, title: String, active: bool = false) -> void:
	var r := Rect2(x, y, w, 34)
	buttons[key] = r
	var hot := r.has_point(get_local_mouse_position())
	box(
		r,
		Color("#304741") if active else (Color("#2d4049") if hot else Color("#192933")),
		5,
		TEAL if active else (GOLD if hot else HAIR)
	)
	var width := font.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x
	label(x + (w - width) / 2, y + 23, title, 15, TEAL if active else PAPER)


func logo(p: Vector2) -> void:
	var a := Vector2(16, 8)
	var b := Vector2(-16, 8)
	var h := Vector2(0, 14)
	draw_colored_polygon([p, p + a, p + a + b, p + b], GOLD)
	draw_colored_polygon([p + a, p + a + b, p + a + b + h, p + a + h], Color("#937749"))
	draw_colored_polygon([p + b, p + a + b, p + a + b + h, p + b + h], Color("#c18b4a"))
	for i in 2:
		var q := p + h + Vector2(0, 5 + i * 5)
		draw_polyline([q + b, q + a + b, q + a], TEAL if not i else Color("#357875"), 2, true)


func update_map() -> void:
	var v = viewer
	var w: int = v.dims.x
	var h: int = v.dims.y
	if not w or not h:
		return
	var image := Image.create_empty(w, h, false, Image.FORMAT_RGB8)
	image.fill(Color("#07131c"))
	var colors := []
	for tile in v.brushes.tiles:
		var color := Color("#8a8876")
		match tile[1]:
			"GRASS_DARK", "GRASS_LIGHT", "PLANT":
				color = Color("#707e49")
			"TREE", "ROOT", "MUSHROOM":
				color = Color("#396456")
			"SOIL":
				color = Color("#a07052")
			"CONSTRUCTION":
				color = Color("#cea877")
			"FROZEN_LIQUID":
				color = Color("#96d7e7")
		if tile[0] == "WALL":
			color = color.darkened(.44)
		elif v.tour and tile[0].begins_with("STAIR"):
			color = MAP_STAIRS
		colors.append(color)
	var map_z: int = v.level
	var total := 0
	var min_x := w
	var min_y := h
	var max_x := 0
	var max_y := 0
	var sections := {}
	var bottom_z: int = map_z if v.tour else v.low
	for key in v.terrain.blocks:
		if key.z <= map_z and key.z >= bottom_z:
			sections.get_or_add(key.z, []).append(key)
	for z in range(bottom_z, map_z + 1):
		for key in sections.get(z, []):
			var cells: PackedInt32Array = v.terrain.blocks[key]
			for i in 256:
				if cells[i] == 0:
					continue
				var x: int = key.x * 16 + i % 16
				var y: int = key.y * 16 + (i >> 4)
				min_x = mini(x, min_x)
				min_y = mini(y, min_y)
				max_x = maxi(x, max_x)
				max_y = maxi(y, max_y)
				total += int(z == map_z)
				var id := cells[i] & 65535
				if id >= colors.size():
					continue
				var col: Color = colors[id]
				if (cells[i] >> 16) & 7:
					col = Color("#dc6c35") if cells[i] & (1 << 19) else Color("#478ba3")
				image.set_pixel(x, y, col.darkened(minf(.65, (map_z - z) * .08)))
		# An unexplored layer can cover lower rooms even when it has no terrain.
		for rock: AABB in v.terrain.unexplored.bounds.get(z, []):
			image.fill_rect(Rect2i(Rect2(rock.position.x, rock.position.z, rock.size.x, rock.size.z)), MAP_ROCK)
	# The footprint index already excludes loose items and stockpiles.
	for p: Vector3i in v.entities.details:
		if p.z == map_z and not v.terrain.unexplored.contains(p.x, p.y, p.z):
			image.set_pixel(p.x, p.y, GOLD)
	if v.tour:
		# Pan the texture region as the visitor walks, without rebuilding it.
		minimap = ImageTexture.create_from_image(image)
		return
	var side := mini(mini(w, h), maxi(54, maxi(max_x - min_x, max_y - min_y) + 12))
	if sections.is_empty():
		side = maxi(w, h)
	var rx := mini(w, side)
	var ry := mini(h, side)
	var left := clampi((min_x + max_x - rx) >> 1, 0, w - rx)
	var top := clampi((min_y + max_y - ry) >> 1, 0, h - ry)
	if w != h and (max_x - min_x >= side or max_y - min_y >= side):
		left = 0
		top = 0
		rx = w
		ry = h
	map_bounds = Rect2(left, top, rx, ry)
	minimap = ImageTexture.create_from_image(image.get_region(Rect2i(left, top, rx, ry)))
	layer_info = "Z %d    ·    %d 个地格" % [map_z, total]


func clicked(pos: Vector2) -> bool:
	if viewer.tour:
		return false
	for key in buttons:
		if buttons[key].has_point(pos):
			viewer.action(key)
			return true
	if map_rect.has_point(pos):
		var target := map_bounds.position + (pos - map_rect.position) / map_rect.size * map_bounds.size
		var center: Vector3 = viewer.view_center()
		viewer.place_pivot(viewer.camera_pivot.position + Vector3(target.x - center.x, 0, target.y - center.z))
		return true
	return false


func map_point(p: Vector2) -> Vector2:
	return map_rect.position + (p - map_bounds.position) / map_bounds.size * map_rect.size


func _draw() -> void:
	if viewer == null:
		return
	var v = viewer
	var x := size.x - 266
	var bottom := size.y - 22
	buttons.clear()
	var boot = v.startup
	if not boot.presented:
		draw_rect(Rect2(Vector2.ZERO,size),Color("#091620"))
		var mid := size*.5
		var left := mid.x-304.
		box(Rect2(left-35,mid.y-164,678,328))
		logo(Vector2(left+18,mid.y-125))
		label(left+55,mid.y-110,"df3d   /   要塞透视",26,PAPER,1)
		var preparing: String = "正在预编译着色器" if not boot.warmed else "着色器已就绪"
		label(left,mid.y-57,preparing,19,GOLD)
		var state: String = "正在创建设备资源" if boot.tasks.is_empty() else "自有管线 %d / %d     Forward+ 组合 %d / %d"%[boot.completed,boot.tasks.size(),boot.instances.size(),boot.layouts.size()]
		label(left,mid.y-26,state,16,PAPER)
		label(left,mid.y+1,boot.counters(),14,MUTE)
		draw_line(Vector2(left,mid.y+20),Vector2(left+608,mid.y+20),HAIR)
		label(left,mid.y+52,"载入要塞     首屏页 %d / %d"%[boot.shown,boot.known],19,TEAL)
		var line: String = v.offline if v.pid==0 else boot.reason
		if not boot.failure.is_empty():
			line = boot.failure
		label(left,mid.y+87,line,16,GOLD)
		var hint: String = v.startup_hint
		if v.acquiring and boot.failure.is_empty():
			hint = "只读采集已启动  ·  "+boot.ray
			if not v.ready_assets:
				hint = "准备基材尾链和轮廓  ·  在途 %.1f MiB"%((v.frame_budget.in_flight+v.frame_budget.queued_bytes)/1048576.)
		label(left,mid.y+124,hint,15,MUTE)
		return
	if Time.get_ticks_msec()<boot.summary_until:
		label(28,121,boot.summary,14,TEAL)
	box(Rect2(22, 22, 389, 72))
	logo(Vector2(59, 36))
	label(97, 53, "要塞透视", 22, PAPER, 1)
	label(98, 77, "d f 3 d", 13, GOLD, 2)
	draw_line(Vector2(211, 37), Vector2(211, 79), HAIR, 1)
	draw_circle(Vector2(235, 45), 4, TEAL)
	label(249, 51, "已断开" if v.frozen else "实时连接", 16, GOLD if v.frozen else TEAL, 1)
	label(335, 51, "暂停" if v.paused else "运行", 15, GOLD)
	label(230, 77, "%s / %d×%d" % [v.region, v.dims.x, v.dims.y], 15, MUTE, 2)
	box(Rect2(x, 22, 244, 318 if v.tour else 513))
	if v.tour:
		label(x + 17, 56, "观光模式", 18, TEAL, 1)
		label(x + 151, 58, "Z %d" % v.level, 23, PAPER, 2)
	else:
		label(x + 17, 55, "楼层", 16, GOLD, 1)
		label(x + 70, 59, "Z %d" % v.level, 25, PAPER, 2)
		button(x + 151, 31, 34, "lower", "−")
		button(x + 193, 31, 34, "higher", "+")
	draw_line(Vector2(x + 15, 78), Vector2(x + 229, 78), HAIR)
	map_rect = Rect2(x + 17, 92, 210, 210)
	var eye: Vector3 = v.camera_pivot.position
	if minimap:
		if v.tour:
			var width := minf(35, minf(minimap.get_width(), minimap.get_height()))
			map_bounds.size = Vector2.ONE * width
			var start := Vector2(eye.x, eye.z) - map_bounds.size * .5
			map_bounds.position = start.clamp(Vector2.ZERO, minimap.get_size() - map_bounds.size)
			draw_texture_rect_region(minimap, map_rect, map_bounds)
		else:
			draw_texture_rect(minimap, map_rect, false)
		for a in v.entities.actors.values():
			if a.target.y == v.level:
				var dot := map_point(Vector2(a.target.x, a.target.z))
				if map_rect.has_point(dot):
					draw_circle(dot, 2.25, TEAL)
		var camera_point := map_point(Vector2(eye.x, eye.z))
		if v.tour and map_rect.has_point(camera_point):
			var ahead := Vector2.UP.rotated(-v.yaw)
			var side := ahead.orthogonal()
			draw_circle(camera_point, 11, PANEL, true, -1, true)
			draw_colored_polygon([camera_point + ahead * 9, camera_point - ahead * 6 + side * 6,
				camera_point - ahead * 3, camera_point - ahead * 6 - side * 6], TEAL)
		elif map_rect.has_point(camera_point):
			draw_arc(camera_point, 7, 0, TAU, 20, Color.WHITE, 1.5, true)
			draw_circle(camera_point, 1.8, Color.WHITE)
	if minimap and not v.tour:
		var focus: Vector3 = v.view_center()
		var center := map_point(Vector2(focus.x, focus.z))
		var half_scale := .5 * map_rect.size.y / map_bounds.size.y
		var dx := Vector2(v.size * half_scale * size.aspect(), 0).rotated(-v.yaw)
		var dy := Vector2(0, v.view_depth() * half_scale).rotated(-v.yaw)
		var outline: PackedVector2Array = [
			center - dx - dy, center + dx - dy, center + dx + dy, center - dx + dy, center - dx - dy
		]
		for line in Geometry2D.intersect_polyline_with_polygon(
			outline,
			[
				map_rect.position,
				Vector2(map_rect.end.x, map_rect.position.y),
				map_rect.end,
				Vector2(map_rect.position.x, map_rect.end.y)
			]
		):
			draw_polyline(line, Color("#d4ead1bd"), 1.3, true)
	draw_rect(map_rect, HAIR, false)
	if v.tour:
		draw_rect(Rect2(x + 24, 316, 8, 8), MAP_STAIRS)
		label(x + 39, 326, "楼梯", 14, MUTE)
		draw_rect(Rect2(x + 98, 316, 8, 8), GOLD)
		label(x + 113, 326, "建筑", 14, MUTE)
		draw_circle(Vector2(x + 176, 320), 4, TEAL)
		label(x + 187, 326, "单位", 14, MUTE)
	else:
		label(x + 18, 326, layer_info, 14, MUTE)
		button(x + 16, 343, 102, "immersion" if v.immersion else "single", "沉浸  I" if v.immersion else ("单层  C" if v.mode else "剖面  C"), v.mode == 1)
		button(x + 126, 343, 102, "follow", "跟随  F", v.follow)
		button(x + 16, 389, 102, "home", "要塞  H")
		button(x + 126, 389, 102, "map", "全图  Tab")
		button(x + 16, 435, 212, "projection", "透视投影  P" if v.perspective else "正交投影  P", v.perspective)
		button(x + 16, 481, 212, "tour", "观光模式  V")
	var pop := 0
	for a in v.entities.actors.values():
		if a.dwarf:
			pop += 1
	box(Rect2(22, 106, 389, 44))
	label(
		39,
		134,
		"本族 %d    建筑 %d    地面物品 %d" % [pop, v.entities.building_count, v.entities.item_count],
		15,
		PAPER
	)
	label(333, 134, "只读", 14, TEAL)
	var ray_info: String = v.lighting.rays.summary() if v.lighting.rays else "硬件射线查询不可用"
	var ry := 352 if v.tour else 547
	var lines := ray_info.split("\n")
	if ry+lines.size()*20+24<bottom-54:
		box(Rect2(x,ry,244,lines.size()*20+22))
		for i in lines.size():
			label(x+16,ry+24+i*20,lines[i],14,TEAL if i==0 else MUTE)
	if v.tour or v.immersion or v.inspect_room or v.interior.visible:
		box(Rect2(22,162,295,40))
		var mode := "场景光" if v.immersion else "剖面辅助光"
		var lamp := "查看灯已开" if v.interior.visible else ("查看灯待命" if v.inspect_room else "查看灯已关")
		label(39,188,mode + "  I      " + lamp + "  L",15,GOLD if v.interior.visible else TEAL)
	if v.frozen:
		box(Rect2(22,214,490,40))
		label(39,240,"画面已冻结 · "+v.offline,15,GOLD)
	elif Time.get_ticks_msec() < v.render_until:
		box(Rect2(22,214,295,40))
		label(39,240,v.render_notice,15,PAPER)
	elif v.frame_budget.pressure:
		box(Rect2(22,214,295,40))
		label(39,240,v.frame_budget.notice(),15,GOLD)
	var eye_z := floori(eye.y + v.terrain.SLAB_DEPTH)
	if v.tour:
		if v.looking:
			draw_circle(size * .5, 4, Color("#07131ca0"), true, -1, true)
			draw_circle(size * .5, 2.3, PAPER, true, -1, true)
		else:
			box(Rect2(size.x / 2 - 129, 24, 258, 41))
			label(size.x / 2 - 104, 51, "单击继续观光    Esc  退出", 16, TEAL)
	elif v.entering:
		box(Rect2(size.x / 2 - 168,24,336,41))
		label(size.x / 2 - 142,51,"正在读取落点附近的地形和物件    Esc  取消",15,TEAL)
	elif Time.get_ticks_msec() < v.tour_notice_until:
		box(Rect2(size.x / 2 - 184, 24, 368, 41))
		label(size.x / 2 - 163, 51, "附近没有安全落脚点，请选中已揭示的地面", 16, GOLD)
	elif eye_z >= v.low and eye_z <= v.level and v.terrain.unexplored.contains(floori(eye.x), floori(eye.z), eye_z):
		box(Rect2(size.x / 2 - 168, 24, 336, 41))
		label(size.x / 2 - 142, 51, "镜头位于未探索岩层内    H  返回要塞", 16, GOLD)
	elif v.terrain.counts.get(v.level, 0) == 0 and not v.need_home:
		box(Rect2(size.x / 2 - 168, 24, 336, 41))
		label(size.x / 2 - 142, 51, "本层没有已揭示地形     H  返回要塞", 16, GOLD)
	if v.selected != null:
		var p: Vector3i = v.selected
		var description := Descriptions.describe(v, p)
		var width := clampf(font.get_string_size(description, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x + 36, 485, size.x - 44)
		var height := font.get_multiline_string_size(description, HORIZONTAL_ALIGNMENT_LEFT, width - 34, 16).y
		var top := bottom - 122 - height
		box(Rect2(22, top, width, bottom - 68 - top))
		label(39, top + 30, "X %d   Y %d   Z %d" % [p.x, p.y, p.z], 18, GOLD, 2)
		draw_multiline_string(font, Vector2(39, top + 59), description, HORIZONTAL_ALIGNMENT_LEFT, width - 34, 16, -1, PAPER)
	if v.tour:
		box(Rect2(22, bottom - 50, 693, 50))
		label(40, bottom - 19, "WASD 行走    Shift 快走    空格 跳跃    鼠标 转头    左键 查看    F1 隐藏界面", 15)
		label(593, bottom - 19, "V / Esc  退出", 15, TEAL, 1)
	else:
		box(Rect2(22, bottom - 50, 795, 50))
		label(40, bottom - 19, "WASD 移动    空格 / Ctrl 升降    右拖 转头    滚轮 缩放    Shift + 滚轮 换层    左键 查看", 15, PAPER)
		button(703, bottom - 42, 100, "trees", "树冠  T", v.terrain.canopy)
	box(Rect2(x, bottom - 50, 244, 50))
	label(x + 17, bottom - 18, "X %03d   Y %03d" % [eye.x, eye.z], 16, MUTE, 2)
	var north := Vector2(0, -13).rotated(v.yaw)
	var point := Vector2(x + 202, bottom - 25)
	draw_circle(point, 18, HAIR, false, 1, true)
	draw_colored_polygon(
		[
			point + north,
			point + north.orthogonal() * .37 - north * .6,
			point,
			point - north.orthogonal() * .37 - north * .6
		],
		GOLD
	)
