extends RefCounted

# An art_image contains subjects, counts and relations, without any raster or
# stitch coordinates. The live reader and the lazy chunk decoder share a prefix.
const ELEMENT_BYTES := [18,12,12,14,24]
const EXTENDED := "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■ "
var shapes := PackedStringArray()
var plants := PackedStringArray()
var species := PackedStringArray()
var images := {}
var statues := {}
var revision := 0


func receive_statues(data: PackedByteArray) -> bool:
	# F is a complete visible snapshot, including loose items under ~item_id.
	# DF's names use the DOS character set, e.g. byte 0x8e in Äs.
	var next := {}
	var pos := 0
	while pos < data.size():
		if pos+12 > data.size() or pos+12+data[pos+11] > data.size():
			return false
		var id := data.decode_s32(pos)
		var ref := Vector2i(data.decode_s32(pos+4),data.decode_s16(pos+8))
		var title := ""
		var end := pos+12+data[pos+11]
		for i in range(pos+12,end):
			var c := data[i]
			if c >= 32:
				title += EXTENDED[c-128] if c >= 128 else String.chr(c)
		next[id] = {"ref":ref, "quality":clampi(data[pos+10],0,5), "title":title}
		pos = end
	statues = next
	return true


func statue(id: int) -> Dictionary:
	var design: Dictionary = statues.get(id,{}).duplicate()
	if design:
		design.image = images.get(design.ref,{})
	return design


func names(data: PackedByteArray) -> void:
	var pos := 0
	var tables := []
	for i in 2:
		if pos+4 > data.size():
			return
		var count := data.decode_u32(pos)
		pos += 4
		var names_list := PackedStringArray()
		for j in count:
			if pos >= data.size() or pos+1+data[pos] > data.size():
				return
			var size := data[pos]
			pos += 1
			names_list.append(data.slice(pos,pos+size).get_string_from_ascii())
			pos += size
		tables.append(names_list)
	shapes = tables[0]
	plants = tables[1]


func label(category: int, index: int) -> String:
	var table: PackedStringArray
	match category:
		0: table = species
		1,2: table = plants
		3: table = shapes
		_: return ""
	return table[index] if index >= 0 and index < table.size() else ""


func read_image(data: PackedByteArray, start: int) -> Dictionary:
	if start+9 > data.size() or data[start] != 1:
		return {}
	var count := data.decode_u32(start+5)
	if count > 1024:
		return {}
	var pos := start+9
	var elements := []
	for i in count:
		if pos+12 > data.size():
			return {}
		var kind := data.decode_u32(pos)
		if kind >= ELEMENT_BYTES.size() or pos+ELEMENT_BYTES[kind] > data.size():
			return {}
		var id := data.decode_s16(pos+8) if kind == 4 else data.decode_s32(pos+8)
		var element := {"kind":kind,"id":id,"token":label(kind,id),"count":data.decode_s32(pos+4)}
		match kind:
			0:
				element.caste = data.decode_s16(pos+12)
				element.histfig = data.decode_s32(pos+14)
			3:
				element.adjective = data.decode_s16(pos+12)
			4:
				element.subtype = data.decode_s16(pos+10)
				element.mat_type = data.decode_s16(pos+12)
				element.mat_index = data.decode_s16(pos+14)
				element.flags = data.decode_u32(pos+16)
				element.item_id = data.decode_s32(pos+20)
		elements.append(element)
		pos += ELEMENT_BYTES[kind]
	if pos+4 > data.size():
		return {}
	var relations := []
	var total := data.decode_u32(pos)
	pos += 4
	if total > 1024:
		return {}
	for i in total:
		if pos+8 > data.size():
			return {}
		var kind := data.decode_u32(pos)
		var flags := data.decode_u32(pos+4)
		pos += 8+flags
		if kind > 1 or pos+(10 if kind==0 else 6) > data.size():
			return {}
		var actor := data.decode_s32(pos)
		pos += 4
		var target := -1
		if kind==0:
			target = data.decode_s32(pos)
			pos += 4
		relations.append(Vector3i(actor,target,data.decode_s16(pos)))
		pos += 2
	return {"elements":elements,"relations":relations,"event":data.decode_s32(start+1),"end":pos}


func unpack_file(file: PackedByteArray) -> PackedByteArray:
	if file.size()<12 or file.decode_u32(0)!=0xe12:
		return PackedByteArray()
	if file.decode_u32(4)==0:
		return file.slice(8)
	var pos := 8
	var raw := PackedByteArray()
	while pos<file.size():
		if pos+4>file.size() or raw.size()>4194304:
			return PackedByteArray()
		var n := file.decode_u32(pos)
		pos += 4
		if n==0 or pos+n>file.size():
			return PackedByteArray()
		var block := file.slice(pos,pos+n).decompress_dynamic(20000,FileAccess.COMPRESSION_DEFLATE)
		if block.is_empty():
			return PackedByteArray()
		raw.append_array(block)
		pos += n
	return raw


func receive(data: PackedByteArray) -> bool:
	if data.size()<6:
		return false
	var chunk := data.decode_s32(0)
	var sub := data.decode_s16(4)
	if chunk<0 or sub < -1 or sub>=500:
		return false
	if sub>=0:
		var image := read_image(data,6)
		if image.is_empty() or image.end!=data.size():
			return false
		images[Vector2i(chunk,sub)] = image
		revision += 1
		return true
	var raw := unpack_file(data.slice(6))
	if raw.size()<4 or raw.decode_s32(0)!=chunk:
		return false
	var pos := 4
	var decoded := {}
	for index in 500:
		if pos>=raw.size():
			return false
		if raw[pos]==0:
			pos += 1
			continue
		var image := read_image(raw,pos)
		if image.is_empty() or image.end>=raw.size():
			return false
		pos = image.end
		var named := raw[pos]
		pos += 1
		if named:
			for j in 2:
				if pos+2 > raw.size():
					return false
				pos += 2+raw.decode_u16(pos)
			pos += 48
		# 53.17 stores a variable-size general_ref and the redundant (id,subid)
		# at the end. Validate both values before accepting a record boundary.
		if pos+35>raw.size():
			return false
		var matched := false
		for length in ([35] if raw[pos+20]==0 else [47,51,43,39,55]):
			var end: int = pos+length
			if end<=raw.size() and raw.decode_s32(end-6)==chunk and raw.decode_s16(end-2)==index:
				matched = true
				pos = end
				break
		if not matched:
			return false
		decoded[Vector2i(chunk,index)] = image
	if pos!=raw.size():
		return false
	images.merge(decoded,false)
	revision += 1
	return true
