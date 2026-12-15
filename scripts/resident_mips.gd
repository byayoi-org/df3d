extends RefCounted

const PATH := "res://.local/fortress.bin"
const BASES := 23
const LAYERS := BASES+6
const NAMES := ["pigment_map","orientation_map","finish_map"]
const FORMATS := [Image.FORMAT_BPTC_RGBA,Image.FORMAT_RGTC_RG,Image.FORMAT_RGTC_RG]
var diffuse := {}
var surfaces := PackedVector4Array()
var memory := 0


func initialize(data: Dictionary, shader: ShaderMaterial, furniture: ShaderMaterial) -> bool:
	var file := FileAccess.open(PATH,FileAccess.READ)
	if not file or file.get_length()!=data.bytes or data.recipes.size()!=LAYERS:
		return false
	var relief := PackedVector4Array()
	var groups := {1024:[],2048:[]}
	# Keep each source at native resolution. A negative slot selects the
	# 2048 array. The ray and raster passes share this exact address table.
	for row: Dictionary in data.recipes:
		var side := int(row.side)
		var layers: Array = groups[side]
		var slot := layers.size() if side==1024 else -1-layers.size()
		layers.append(int(row.offset))
		diffuse[surfaces.size()] = Vector3(row.color[0],row.color[1],row.color[2])*(1.-row.metal)
		surfaces.append(Vector4(slot,row.frequency,row.metal,row.spec))
		if row.has("relief"):
			for field: Array in row.relief:
				relief.append(Vector4(field[0],field[1],field[2],field[3]))
	shader.set_shader_parameter("surfaces",surfaces)
	shader.set_shader_parameter("relief",relief)
	furniture.set_shader_parameter("first_finish",surfaces[BASES].x)
	for side: int in groups:
		# BC7 and BC5 use a full 16-byte block even at 2x2 and 1x1.
		var chain := (side*side*4-16)/3+32
		for channel in 3:
			var images: Array[Image] = []
			for offset: int in groups[side]:
				file.seek(offset+channel*chain)
				var bytes := file.get_buffer(chain)
				if bytes.size()!=chain:
					return false
				images.append(Image.create_from_data(side,side,true,FORMATS[channel],bytes))
			var atlas := Texture2DArray.new()
			if atlas.create_from_images(images)!=OK:
				return false
			memory += images.size()*chain
			shader.set_shader_parameter(("large_" if side==2048 else "")+NAMES[channel],atlas)
			if side==1024:
				furniture.set_shader_parameter(NAMES[channel],atlas)
	file.seek(int(data.fields.offset))
	var patches: Array[Image] = []
	for i in int(data.fields.count):
		patches.append(Image.create_from_data(66,66,false,Image.FORMAT_R8,file.get_buffer(66*66)))
	var heights := Texture2DArray.new()
	if heights.create_from_images(patches)!=OK:
		return false
	memory += patches.size()*66*66
	shader.set_shader_parameter("height_fields",heights)
	for name in data.fields.maps:
		var row: Dictionary = data.fields.maps[name]
		var side := int(row.side)
		var format: Image.Format = preload("res://scripts/assets.gd").FORMATS[int(row.format)]
		var images: Array[Image] = []
		file.seek(int(row.offset))
		for i in int(row.count):
			var bytes := file.get_buffer(int(row.size))
			images.append(Image.create_from_data(side,side,true,format,bytes))
			memory += bytes.size()
		if images.size()==1:
			shader.set_shader_parameter(name,ImageTexture.create_from_image(images[0]))
		else:
			var atlas := Texture2DArray.new()
			if atlas.create_from_images(images)!=OK:
				return false
			shader.set_shader_parameter(name,atlas)
	return true
