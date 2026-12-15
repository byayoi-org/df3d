extends RefCounted

# Each W (or legacy V) snapshot contains only visible humanoids. Validate spans before
# replacing the previous snapshot, including optional per-garment RAW tokens.
const HEADER := 53
const ITEM := 36
const TOKENS := ["type","part","material","source"]


static func snapshot(data: PackedByteArray, previous: Dictionary, catalog = null) -> Dictionary:
	var result := {}
	var offset := 0
	while offset < data.size():
		if offset+8 > data.size():
			return previous
		var id := data.decode_s32(offset)
		var length := data.decode_u32(offset+4)
		offset += 8
		if length < HEADER or offset+length > data.size() or result.has(id):
			return previous
		var row := data.slice(offset,offset+length)
		offset += length
		var revision: int = catalog.revision if catalog else -1
		if previous.has(id) and previous[id].raw == row and previous[id].get("revision",-1)==revision:
			result[id] = previous[id]
			continue
		var look := decode(row,catalog)
		if look.is_empty():
			return previous
		# A new art chunk need not rebuild every unrelated skeleton.
		if previous.has(id) and previous[id].raw == row and previous[id].get("worn") == look.worn:
			look = previous[id]
		result[id] = look
	if catalog:
		for look in result.values():
			look.revision = catalog.revision
	return result


static func decode(row: PackedByteArray, catalog = null) -> Dictionary:
	if row.size() < HEADER:
		return {}
	var look := {
		"raw":row, "sex":row.decode_s8(0), "height":row[1], "breadth":row[2],
		"growth":row[3], "bulk":row[4], "face":row.slice(5,15),
		"hair_color":row.decode_s32(15), "skin":row.decode_s32(19), "iris":row.decode_s32(23),
		"contour":row.slice(39,HEADER),
		"worn":[], "revision":catalog.revision if catalog else -1
	}
	var pos := 27
	for key in ["hair","beard","moustache","sideburns"]:
		look[key] = Vector2i(row.decode_s8(pos),row.decode_u16(pos+1))
		pos += 3
	pos = HEADER
	while pos < row.size():
		if pos+ITEM > row.size():
			return {}
		var garment := {
			"id":row.decode_s32(pos), "mat_type":row.decode_s16(pos+4), "mat_index":row.decode_s32(pos+6),
			"body_part":row.decode_s16(pos+10), "layer":row.decode_s8(pos+12),
			"upper":row.decode_s8(pos+13), "lower":row.decode_s8(pos+14),
			"quality":row.decode_s8(pos+15), "wear":row.decode_s8(pos+16),
			"cloth_quality":row.decode_s8(pos+17), "thread_quality":row.decode_s8(pos+18),
			"dye_quality":row.decode_s8(pos+19), "base":row.decode_s32(pos+20),
			"dye":row.decode_s32(pos+24), "bands":row.decode_s32(pos+28), "cover":row.decode_s32(pos+32)
		}
		pos += ITEM
		for key in TOKENS:
			if pos >= row.size() or pos+1+row[pos] > row.size():
				return {}
			var size := row[pos]
			pos += 1
			garment[key] = row.slice(pos,pos+size).get_string_from_ascii()
			pos += size
		garment.decorations = []
		if catalog:
			if pos+4 > row.size() or pos+4+row[pos+1]>row.size():
				return {}
			garment.mode = row[pos]
			var parent_size := row[pos+1]
			pos += 2
			garment.parent = row.slice(pos,pos+parent_size).get_string_from_ascii()
			pos += parent_size
			var count := row.decode_u16(pos)
			pos += 2
			for i in count:
				if pos+28>row.size():
					return {}
				var ref := Vector2i(row.decode_s32(pos+16),row.decode_s16(pos+20))
				var design := {"kind":row[pos],"quality":row.decode_s8(pos+1),
					"mat_type":row.decode_s16(pos+2),"mat_index":row.decode_s32(pos+4),
					"base":row.decode_s32(pos+8),"dye":row.decode_s32(pos+12),
					"ref":ref,"cloth_quality":row.decode_s8(pos+22),"dye_quality":row.decode_s8(pos+23),
					"shape":catalog.label(3,row.decode_s32(pos+24)),"image":catalog.images.get(ref,{})}
				pos += 28
				for key in ["material","source"]:
					if pos>=row.size() or pos+1+row[pos]>row.size():
						return {}
					var size := row[pos]
					pos += 1
					design[key] = row.slice(pos,pos+size).get_string_from_ascii()
					pos += size
				garment.decorations.append(design)
		look.worn.append(garment)
	return look

