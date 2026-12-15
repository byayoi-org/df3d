extends RefCounted

const Assets = preload("res://scripts/assets.gd")
const NAMES = {146:"base_maps",141:"normal_maps",139:"scalar_maps",132:"emission_maps"}
var groups := {}
var refs := {}
var info: Dictionary
var table := Image.create_empty(8, 2048, false, Image.FORMAT_RGBAF)
var cursor := 384
var memory := 0


func slot(channels: Dictionary, key:String) -> float:
	if not channels.has(key):
		return -1.0
	var ref: String = channels[key]
	if not refs.has(ref):
		var format := int(info.textures[ref].format)
		if not groups.has(format):
			groups[format] = []
		refs[ref] = groups[format].size()
		groups[format].append(ref)
	return refs[ref]


func register_layer(id: int, entry: Dictionary, building: bool) -> void:
	if building:
		table.set_pixel(0,id,Color(cursor,entry.bevel,float(entry.roof),entry.curve))
		table.set_pixel(1,id,Color(entry.height,entry.noise_height,entry.noise[0],entry.noise[1]))
		table.set_pixel(2,id,Color(entry.side_only,0,0,0))
		for i in 3:
			var gi: Dictionary = entry.gi[i]
			table.set_pixel(i+3,id,Color(gi.color[0],gi.color[1],gi.color[2],gi.gain))
	else:
		table.set_pixel(0,id,Color(cursor,entry.rows.size(),entry.overlays,entry.height))
		table.set_pixel(1,id,Color(entry.detail[0],entry.detail[1],entry.detail[2],entry.detail[3]))
		table.set_pixel(2,id,Color(entry.front[0],entry.front[1],entry.blend[0],entry.blend[1]))
		table.set_pixel(3,id,Color(int(entry.flags)&2047,entry.mask,0,0))
	for row in entry.rows:
		var c: Dictionary = row.channels
		table.set_pixel(0,cursor,Color(slot(c,"albedo"),slot(c,"normal"),slot(c,"roughness"),slot(c,"ao")))
		table.set_pixel(1,cursor,Color(slot(c,"height"),slot(c,"metallic"),slot(c,"reflectance"),slot(c,"emissive")))
		table.set_pixel(2,cursor,Color(row.frequency,row.amplitude,row.add,row.intensity))
		table.set_pixel(3,cursor,Color(row.gi,row.exposure,0,0))
		cursor += 1


# Read the native BC mip tail directly. Small constant maps repeat their own blocks.
func read_mips(file:FileAccess, ref:String, width:int) -> Image:
	var meta: Dictionary = info.textures[ref]
	var format := int(meta.format)
	var block := 16 if format in [146,141] else 8
	var dim := int(meta.width)
	var offset := int(meta.offset)
	while dim > width:
		offset += (dim/4)*(dim/4)*block
		dim >>= 1
	file.seek(offset)
	var data := file.get_buffer(int(meta.offset)+int(meta.size)-offset)
	if data.is_empty():
		return null
	var n := dim
	while n < width:
		var blocks := maxi(dim/4,1)
		var line := data.slice(0,blocks*blocks*block)
		var expanded := PackedByteArray()
		for row in blocks:
			var strip := line.slice(row*blocks*block,(row+1)*blocks*block)
			while strip.size() < (n/2)*block:
				strip.append_array(strip.duplicate())
			expanded.append_array(strip)
		while expanded.size() < (n/2)*(n/2)*block:
			expanded.append_array(expanded.duplicate())
		expanded.append_array(data)
		data = expanded
		dim = n*2
		n = dim
	memory += data.size()
	return Image.create_from_data(width,width,true,Assets.FORMATS[format],data)


func load_into(surface:ShaderMaterial, manifest:Dictionary, library:Dictionary,max_width:=2048) -> bool:
	info = library
	for key in manifest.layers:
		register_layer(int(key),manifest.layers[key],false)
	for key in manifest.buildings:
		register_layer(256+int(key),manifest.buildings[key],true)
	var file := FileAccess.open("res://.local/assets.bin",FileAccess.READ)
	if not file or file.get_length()!=int(info.bytes):
		return false
	var high:=RenderingServer.get_current_rendering_method()=="forward_plus"
	var width := mini(max_width,2048 if high else 1024)
	var budget := 1024 if high else 256
	var bytes_per_pixel := 0.0
	for format in groups:
		bytes_per_pixel+=groups[format].size()*(1.0 if format in [146,141] else .5)
	while width>128 and bytes_per_pixel*width*width*1.34>budget*1024*1024:
		width >>= 1
	for format in groups:
		var images: Array[Image] = []
		for ref in groups[format]:
			var image := read_mips(file,ref,width)
			if not image or image.is_empty():
				return false
			images.append(image)
		var maps := Texture2DArray.new()
		if maps.create_from_images(images)!=OK:
			return false
		surface.set_shader_parameter(NAMES[format],maps)
	surface.set_shader_parameter("records",ImageTexture.create_from_image(table))
	surface.set_shader_parameter("visual_displacement",not manifest.selection.collision)
	print("Material arrays: ",refs.size()," native mip tails, ",memory," bytes")
	return true
