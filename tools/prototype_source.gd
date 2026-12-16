extends SceneTree

# Offline construction stage. One stream in modelling coordinates per
# source and tessellation. Part identity survives all segment reductions.
const Objects = preload("res://scripts/objects.gd")
const Batch = preload("res://scripts/batch.gd")
const Joinery = preload("res://scripts/buildings/joinery.gd")
const Workstations = preload("res://scripts/buildings/workstations.gd")
const Furniture = preload("res://scripts/buildings/furniture.gd")
const Structure = preload("res://scripts/buildings/structures.gd")
const Masonry = preload("res://scripts/buildings/masonry.gd")
const Lamps = preload("res://scripts/buildings/lamps.gd")
const FURNITURE := ["nest_box","box","cabinet","bookcase","coffin","display_furniture","offering_place",
	"slab","cage","armorstand","weaponrack","archerytarget","traction_bench"]
const STRUCTURES := ["trap","gear_assembly","gear_teeth","gear_teeth_long","gear_pinion","gear_upper","gear_lower",
	"axle_horizontal","axle_vertical","windmill","water_wheel","rollers","screw_pump","grate_floor","grate_wall",
	"bars_floor","bars_vertical","floodgate","support","bridge","farmplot","wagon","tradedepot","construction"]
var output: FileAccess
var building := false
var failed := false


func generate(source: GDScript, kind: String, prefix: String, family := 0) -> void:
	if building or not source.can_instantiate():
		failed = true
		return
	building = true
	var name := prefix+kind+("@%d"%family if family else "")
	var tag := name.to_utf8_buffer()
	for level in range(-1,6):
		var model = source.new()
		model.family = family/Batch.FITTINGS
		model.fitting = family%Batch.FITTINGS
		model.level = level
		model.distant = level>=3
		if not model.draw(kind):
			push_error("未完成原型 "+kind)
			quit(1)
			return
		var arrays: Array = model.tool.commit_to_arrays()
		if not arrays[Mesh.ARRAY_VERTEX]:
			continue
		if kind.trim_suffix("_carved")=="table":
			var xyz: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			for i in xyz.size():
				xyz[i] = xyz[i]*(Objects.TABLE_TOP*2.)-Vector3.UP*Objects.FOOT_INSET*maxf(0.,1.-xyz[i].y*2.)
			arrays[Mesh.ARRAY_VERTEX] = xyz
		output.store_32(tag.size())
		output.store_buffer(tag)
		output.store_32(level)
		output.store_32(arrays[Mesh.ARRAY_VERTEX].size())
		output.store_32(arrays[Mesh.ARRAY_INDEX].size())
		for channel in [Mesh.ARRAY_VERTEX,Mesh.ARRAY_NORMAL,Mesh.ARRAY_TEX_UV,Mesh.ARRAY_TEX_UV2]:
			output.store_buffer(arrays[channel].to_byte_array())
		output.store_buffer(arrays[Mesh.ARRAY_CUSTOM0])
		output.store_buffer(model.parts.to_byte_array())
		output.store_buffer(arrays[Mesh.ARRAY_INDEX].to_byte_array())
	building = false


func _initialize() -> void:
	output = FileAccess.open(OS.get_cmdline_user_args()[0],FileAccess.WRITE)
	var variations := Batch.FITTINGS*Batch.SILHOUETTES
	for key in Joinery.GOODS+["table_carved","chair_carved","bed_carved"]:
		var base: String = key.trim_suffix("_carved")
		for family in (variations if base in Batch.FAMILIES else 1):
			generate(Joinery,key,"",family)
			if base=="bed":
				generate(Joinery,key,"resting_",family)
	for key in Workstations.SHOPS+Workstations.FIRES+["ledge"]:
		if key!="" and key not in Workstations.STOCK:
			generate(Workstations,key,"station_")
	var furniture := FURNITURE+preload("res://scripts/fixture_catalog.gd").ADDITIONS
	for key: String in Objects.GOODS.values():
		if key.begins_with("loose_") and key not in furniture:
			furniture.append(key)
	for key: String in furniture:
		for family in (variations if "building_"+key in Batch.FAMILIES else 1):
			generate(Furniture,key,"building_",family)
	for key in STRUCTURES:
		generate(Structure,key,"building_")
	for key in Masonry.pieces():
		generate(Masonry,key,"stone_")
	for key in ["auto_lamp_mushroom","auto_lamp_carpet","auto_lamp_torch","auto_lamp_oil","wick_oil","wick_torch"]:
		generate(Lamps,key,"")
	output.close()
	quit(1 if building or failed else 0)
