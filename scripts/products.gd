extends RefCounted

# P keys use bit 32 to separate items from buildings. The scene uses ~item_id.
const LABELS := ["嵌图","刺绣","饰带","覆面","悬环","凸饰","染色","线","织物","插画","书页","文字"]
var parts := {}
var uses := {}
var mounted := {}
var images := {}
var installed_on := {}


func host(data: PackedByteArray, pos: int) -> int:
	var id := data.decode_s32(pos)
	return ~id if data.decode_u32(pos+4) else id


func remove_host(id: int) -> void:
	for part in parts.get(id,[]):
		if installed_on.get(~part.item)==id:
			installed_on.erase(~part.item)
		for trim in part.trim:
			if images.has(trim.ref):
				images[trim.ref].erase(id)
				if images[trim.ref].is_empty():
					images.erase(trim.ref)
	parts.erase(id)


func receive(data: PackedByteArray, mode: int) -> Array:
	var changed := []
	if mode == 2:
		for pos in range(0,data.size(),8):
			var id := host(data,pos)
			remove_host(id)
			changed.append(id)
		return changed
	var pos := 0
	while pos+18 <= data.size():
		var end := pos+4+data.decode_u32(pos)
		if end > data.size() or end < pos+18:
			break
		var id := host(data,pos+4)
		pos += 18
		var installed := []
		while pos+25 <= end:
			var limit := pos+4+data.decode_u32(pos)
			if limit > end or limit < pos+25:
				return changed
			pos += 4
			var row := {"item":data.decode_s32(pos),"author":data.decode_s32(pos+4),
				"quality":data.decode_s16(pos+12),"wear":data.decode_s16(pos+14),
				"material":data.decode_u16(pos+16),"slot":data[pos+20],"trim":[]}
			var count := data.decode_u16(pos+18)
			pos += 21
			for i in count:
				if pos+31 > limit:
					return changed
				var length := data.decode_u16(pos)
				var off := pos+2
				if length<29 or off+length>limit:
					return changed
				var ref := Vector2i(data.decode_s32(off+7),data.decode_s16(off+5))
				var trim := {"type":data[off],"material":data.decode_u16(off+1),
					"quality":data.decode_s16(off+3),"ref":ref,"shape":data.decode_s32(off+11),
					"dye":data.decode_s32(off+15),"flags":data.decode_u32(off+19),
					"page":data.decode_s32(off+23),"contents":data.slice(off+29,off+length).to_int32_array()}
				row.trim.append(trim)
				pos = off+length
			installed.append(row)
			pos = limit
		pos = end
		remove_host(id)
		parts[id] = installed
		for part in installed:
			if id>=0:
				installed_on[~part.item] = id
			for trim in part.trim:
				if trim.ref.x>=0 and trim.ref.y>=0:
					images.get_or_add(trim.ref,{})[id] = true
		changed.append(id)
	return changed


func receive_uses(data: PackedByteArray) -> Array:
	var next := {}
	var mounts := {}
	var pos := 0
	while pos+4<=data.size():
		var id := data.decode_s32(pos)
		if id == -1:
			pos += 4
			break
		if pos+22>data.size():
			return []
		var rect := Rect2i(data.decode_s16(pos+12),data.decode_s16(pos+14),data.decode_s16(pos+16),data.decode_s16(pos+18))
		var end := pos+20+rect.get_area()
		if end+2>data.size():
			return []
		var count := data.decode_u16(end)
		next[id] = {"jobs":data.decode_s16(pos+10),"area":rect,"mask":data.slice(pos+20,end),
			"users":data.slice(end+2,end+2+4*count).to_int32_array()}
		pos = end+2+4*count
	while pos+8<=data.size():
		mounts[~data.decode_s32(pos)] = data.decode_s32(pos+4)
		pos += 8
	var changed := []
	for id in mounts:
		if mounts[id] != mounted.get(id):
			changed.append(id)
	for id in mounted:
		if not mounts.has(id):
			changed.append(id)
	mounted = mounts
	uses = next
	return changed


func describe(id: int) -> String:
	var marks := PackedStringArray()
	for part in parts.get(id,[]):
		var label := "成品 #%d" % part.item
		if part.quality>=0:
			label += "  品质 %d" % part.quality
		if part.wear>0:
			label += "  磨损 %d" % part.wear
		if part.author>=0:
			label += "  作者 #%d" % part.author
		marks.append(label)
		for trim in part.trim:
			if trim.type<LABELS.size():
				var text: String = LABELS[trim.type]
				if trim.ref.x>=0:
					text += " #%d/%d" % [trim.ref.x,trim.ref.y]
				if trim.contents.size():
					text += " %d 条" % trim.contents.size()
				marks.append(text)
	if uses.has(id) and uses[id].jobs>0:
		marks.append("任务 %d" % uses[id].jobs)
	return " · ".join(marks)
