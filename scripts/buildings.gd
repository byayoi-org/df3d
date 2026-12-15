extends RefCounted

const Furniture = preload("res://scripts/buildings/furniture.gd")
const Statue = preload("res://scripts/buildings/statue.gd")
const Structures = preload("res://scripts/buildings/structures.gd")
const MAX_HEIGHT := Structures.MAX_HEIGHT
const TILED := ["bridge", "farmplot", "axle_horizontal", "rollers"]
# DF coordinates, in quarter turns from the model's +Z. The first two
# enum values are also the turns of a horizontal shaft.
const SIDES := [Vector3i.UP, Vector3i.RIGHT, Vector3i.DOWN, Vector3i.LEFT]
enum Drive { NS, EW, SINGLE, GEAR, VERTICAL, MILL }
var material := ShaderMaterial.new()
var missing := {}


func _init() -> void:
	material.shader = preload("res://shaders/building.gdshader")


func prepare_grain() -> void:
	var noise := FastNoiseLite.new()
	noise.seed = 4087
	noise.frequency = .045
	noise.fractal_octaves = 5
	var image := noise.get_seamless_image(256, 256)
	image.generate_mipmaps()
	material.set_shader_parameter("grain_map", ImageTexture.create_from_image(image))


func mesh_key(kind: String, meshes: Dictionary, design := {}) -> String:
	var key := "building_" + kind
	if kind == "statue" and design:
		var art: Dictionary = design.image
		key += "_%d_%d" % [hash([art.get("elements",[]),art.get("relations",[])]),design.quality]
	if meshes.has(key):
		return key
	if not material.get_shader_parameter("grain_map"):
		prepare_grain()
	var model: RefCounted = Statue.new(design) if kind == "statue" else Furniture.new()
	if not model.draw(kind):
		model = Structures.new()
		if not model.draw(kind):
			if not missing.has(kind):
				push_warning("未映射的建筑类型：" + kind)
				missing[kind] = true
			# Keep the footprint selectable without inventing walls or contents.
			key = "building_unclassified"
			if meshes.has(key):
				return key
			model.mark_corners()
	meshes[key] = model.finish(key, material)
	return key


func mill_hub(at: Vector3i, span: Vector2i) -> Vector3i:
	return at + Vector3i(span.x/2, span.y/2, 0)


func index_drive(drives: Dictionary, kind: String, at: Vector3i, span: Vector2i) -> void:
	match kind:
		"building_gear_assembly":
			drives[at] = Drive.GEAR
		"building_axle_vertical":
			drives[at] = Drive.VERTICAL
		"building_windmill":
			drives[mill_hub(at, span)] = Drive.MILL
		"building_axle_horizontal":
			if span == Vector2i.ONE:
				drives[at] = Drive.SINGLE
				return
			var turn := int(span.x > span.y)
			for i in maxi(span.x, span.y):
				drives[at+SIDES[turn]*i] = turn


func axle_turn(drives: Dictionary, at: Vector3i) -> int:
	var turn: int = drives.get(at, Drive.NS)
	if turn != Drive.SINGLE:
		return turn
	# A one-tile footprint has no direction in the packet. Prefer aligned
	# shaft ends and gears over other unorientated single-tile shafts.
	var score := [0, 0]
	for side in 4:
		var axis := side % 2
		var next: int = drives.get(at+SIDES[side], -1)
		if next == axis or next == Drive.GEAR:
			score[axis] += 3
		elif next == Drive.SINGLE:
			score[axis] += 1
	return int(score[Drive.EW] > score[Drive.NS])


func gear_fittings(batch, at: Vector3i, drives: Dictionary) -> void:
	var meshes: Dictionary = batch.brushes.meshes
	# Adjacent gears alternate by half a tooth. Only rotate the teeth,
	# keeping the supports square to the floor and the pinions on axis.
	var phase := ((at.x+at.y)&1) * Structures.TOOTH_PITCH / PI
	for side in 4:
		var neighbour: Vector3i = at+SIDES[side]
		var drive: int = drives.get(neighbour, -1)
		var teeth := "gear_teeth_long" if drive == Drive.GEAR else "gear_teeth"
		batch.put(mesh_key(teeth, meshes), Vector3.ZERO, Vector3.ONE, 0, 0, 1, 0, side+phase)
		if drive in [Drive.NS, Drive.EW, Drive.SINGLE] and axle_turn(drives, neighbour) == side%2:
			batch.put(mesh_key("gear_pinion", meshes), Vector3.ZERO, Vector3.ONE, 0, 0, 1, 0, side)


func vertical_fittings(batch, hub: Vector3i, drives: Dictionary, level: Array) -> void:
	# The adjoining storeys can change without any changes to this building.
	var above: bool = drives[hub] == Drive.GEAR and drives.get(hub+Vector3i.BACK) in [Drive.GEAR, Drive.VERTICAL, Drive.MILL]
	var below: bool = drives.get(hub+Vector3i.FORWARD) in [Drive.GEAR, Drive.VERTICAL]
	level.append([above, below])
	if above:
		batch.put(mesh_key("gear_upper", batch.brushes.meshes), Vector3.ZERO, Vector3.ONE, 0)
	if below:
		batch.put(mesh_key("gear_lower", batch.brushes.meshes), Vector3.ZERO, Vector3.ONE, 0)


func model_scale(mesh: Mesh) -> Vector3:
	# Generated models are anchored at floor level. Include trim and both LODs.
	var top := mesh.get_aabb().end.y
	if top <= MAX_HEIGHT:
		return Vector3.ONE
	var fit := MAX_HEIGHT / top
	match mesh.resource_name:
		"building_grate_wall", "building_bars_vertical", "building_floodgate", "building_support", \
		"building_axle_vertical", "building_windmill", "building_tradedepot":
			# These structures must still span their opening or meet neighbouring parts.
			return Vector3(1, fit, 1)
	return Vector3.ONE * fit


func place(batch, kind: String, span: Vector2, mat: int, turn := 0, at := Vector3i.ZERO, drives := {}) -> Vector3:
	var key := mesh_key(kind, batch.brushes.meshes)
	var scale := model_scale(batch.brushes.meshes[key])
	var stone := int(mat == 0)
	if kind in TILED:
		# Repeat modules along long runs, keeping the cross-section and spacing.
		turn = axle_turn(drives, at) if kind == "axle_horizontal" and span == Vector2.ONE else int(span.x > span.y)
		for x in int(span.x):
			for z in int(span.y):
				var p := Vector3(x+.5-span.x*.5, 0, z+.5-span.y*.5)
				batch.put(key, p, scale, stone, 0, 1, 0, turn)
		return scale
	match kind:
		"gear_assembly":
			gear_fittings(batch, at, drives)
		"screw_pump", "water_wheel":
			turn = int(span.x > span.y)
			scale.z *= maxf(span.x, span.y) / (2.0 if kind=="screw_pump" else 3.0)
		"construction", "windmill", "tradedepot":
			var width := 3.0 if kind=="windmill" else (5.0 if kind=="tradedepot" else 1.0)
			scale *= Vector3(span.x/width, 1, span.y/width)
		"wagon":
			turn = int(span.x > span.y)
	if key == "building_unclassified":
		scale *= Vector3(span.x, 1, span.y)
	# Grilles have no separate frame material. Their bars are the main body.
	var grille := kind in ["grate_floor", "grate_wall", "bars_floor", "bars_vertical"]
	batch.put(key, Vector3.ZERO, scale, stone, int(grille), 1, 0, turn)
	return scale
