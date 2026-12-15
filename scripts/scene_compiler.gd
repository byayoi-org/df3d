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


static func submit(method: StringName, data := PackedByteArray()) -> PackedByteArray:
	return ClassDB.class_call_static(&"FortressScene",method,data)


static func matrix(camera: Camera3D) -> PackedByteArray:
	var projection := camera.get_camera_projection()*Projection(camera.get_camera_transform().affine_inverse())
	var values := PackedFloat32Array()
	for column: Vector4 in [projection.x,projection.y,projection.z,projection.w]:
		values.append_array(PackedFloat32Array([column.x,column.y,column.z,column.w]))
	return values.to_byte_array()


# The catalog is shared by the wire decoder, spatial index and mesh jobs.
# Per-position tree attachments are sparse and retain the DF plant identity.
static func configure(tiles: Array, source: PackedByteArray) -> bool:
	if not GDExtensionManager.is_extension_loaded(EXTENSION):
		GDExtensionManager.load_extension(EXTENSION)
	if not ClassDB.class_exists(&"FortressScene"):
		return false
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
		var outline := 0 if shape in OPEN else 1
		if shape=="WALL":
			outline = 2
		elif shape=="FORTIFICATION":
			outline = 3
		elif shape.begins_with("STAIR") or shape=="RAMP":
			outline = 4
		if recipe&WOODY:
			# The sparse plant list supplies the actual species and joints.
			outline = 0
		source.append_array(PackedByteArray([form,cap,side,tint,recipe,access,outline]))
	return submit(&"setup",source)==PackedByteArray([1])
