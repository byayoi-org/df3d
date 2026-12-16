extends RefCounted

const EXTENSION := "res://.local/bin/heap.gdextension"
const M = preload("res://scripts/brushes.gd").Mat
const OPEN := ["","EMPTY","RAMP_TOP","ENDLESS_PIT","STAIR_DOWN","STAIR_UPDOWN"]
const SMOOTH := 1
const COVER := 2
const MUD := 4
const WOODY := 8
const SCATTER := 16
const PROCESS := 32
const FITTINGS := 64
const SOLID := 128
static var quad_indices := PackedInt32Array()
static var reported_packets := {}


static func submit(method: StringName, data := PackedByteArray()) -> PackedByteArray:
	return ClassDB.class_call_static(&"FortressScene",method,data)


# Both consumers report on the main thread, once per affected stream.
static func reject_packet(kind: String, key: Vector3i, size: int) -> void:
	if reported_packets.has(kind):
		return
	reported_packets[kind] = true
	push_error("%s数据格式异常，已丢弃区块 %s 的数据（%d 字节）。请重新构建场景扩展并重启查看器。" % [kind,key,size])


static func matrix(camera: Camera3D) -> PackedByteArray:
	var projection := camera.get_camera_projection()*Projection(camera.get_camera_transform().affine_inverse())
	var values := PackedFloat32Array()
	for column: Vector4 in [projection.x,projection.y,projection.z,projection.w]:
		values.append_array(PackedFloat32Array([column.x,column.y,column.z,column.w]))
	return values.to_byte_array()


# Both the published terrain and the unexplored boundary use world-space
# quads. Only their vertices change. Share the index pattern across uploads.
static func set_occluder(parent: Node3D, vertices: PackedVector3Array) -> void:
	var node := parent.get_node_or_null("Occluder") as OccluderInstance3D
	if vertices.is_empty():
		if node:
			node.free()
		return
	var count := (vertices.size()>>2)*6
	while quad_indices.size()<count:
		var i := 0 if quad_indices.is_empty() else quad_indices[-1]+1
		quad_indices.append_array(PackedInt32Array([i,i+1,i+2,i,i+2,i+3]))
	if not node:
		node = OccluderInstance3D.new()
		node.name = "Occluder"
		node.occluder = ArrayOccluder3D.new()
		parent.add_child(node)
	var resource := node.occluder as ArrayOccluder3D
	resource.set_arrays(vertices,quad_indices.slice(0,count))


# The catalog is shared by the wire decoder, spatial index and mesh jobs.
# Per-position tree attachments are sparse and retain the DF plant identity.
static func configure(tiles: Array, source: PackedByteArray) -> int:
	reported_packets.clear()
	if not GDExtensionManager.is_extension_loaded(EXTENSION):
		GDExtensionManager.load_extension(EXTENSION)
	if not ClassDB.class_exists(&"FortressScene"):
		return 0
	for i in tiles.size():
		var info: Array = tiles[i] if i else ["","",""]
		var shape: String = info[0]
		var material: String = info[1]
		var special: String = info[2]
		var form := 1
		var cap := M.ROCK
		var side := M.CAVE
		var tint := 0
		var recipe := 0
		var access := 1
		match shape:
			"WALL":
				form = 2
				access = 0
			"RAMP": form = 3
			"BOULDER": form = 10
			"PEBBLES": form = 11
			"FORTIFICATION":
				access |= 64
				form = 0
			"SAPLING","SHRUB": recipe |= SCATTER
		if shape in OPEN:
			form = 0
			access |= 2
		if shape in ["WALL","FLOOR","RAMP"]:
			recipe |= PROCESS
		match material:
			"CONSTRUCTION": form = 15 if shape in ["WALL","FLOOR","STAIR_UP","RAMP"] else 0
			"TREE","ROOT","MUSHROOM":
				form = 0
				recipe |= WOODY
			"SOIL","POOL","RIVER","BROOK":
				cap = M.DIRT
				side = M.DIRT
				if material=="SOIL":
					recipe |= MUD
			"PLANT":
				cap = M.DIRT if special.contains("DEAD") else M.GRASS
				side = M.DIRT
				recipe |= MUD if special.contains("DEAD") else COVER
			"GRASS_LIGHT","GRASS_DARK","GRASS_DRY","GRASS_DEAD","DRIFTWOOD":
				cap = M.GRASS if material=="GRASS_LIGHT" else (M.LEAF if material=="GRASS_DARK" else M.DRY)
				side = M.DIRT
				if material!="DRIFTWOOD":
					recipe |= COVER | SCATTER
			"FROZEN_LIQUID":
				cap = M.ICE
				side = cap
			"MINERAL","FEATURE":
				cap = M.CAVE
				side = M.ROCK
				tint = 6
			"FIRE","MAGMA","CAMPFIRE":
				cap = M.RED
				tint = 2
			"LAVA_STONE","ASHES","HFS": cap = M.CAVE
			_: tint = 6
		if special=="SMOOTH" and material!="CONSTRUCTION":
			cap = M.PAVING
			side = M.BRICK
			recipe |= SMOOTH
		if material=="CONSTRUCTION" or shape in ["SAPLING","SHRUB","FORTIFICATION"] or shape.begins_with("STAIR") or special=="TRACK":
			recipe |= FITTINGS
		if shape in ["FLOOR","WALL","SHRUB","SAPLING","BOULDER","PEBBLES"] and not recipe&WOODY:
			recipe |= SOLID
		source.append_array(PackedByteArray([form,cap,side,tint,recipe,access]))
	var result := submit(&"setup",source)
	return result[0] if result.size()==1 and result[0]!=255 else 0
