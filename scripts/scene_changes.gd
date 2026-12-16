extends RefCounted

const Materials = preload("res://scripts/materials.gd")
const Products = preload("res://scripts/products.gd")
const Buildings = preload("res://scripts/buildings.gd")
var rows := {}
var pages := {}
var structures := {}
var epoch := -1


static func page_for(data: PackedByteArray) -> Vector3i:
	return Vector3i(data.decode_s16(4)>>3,data.decode_s16(6)>>3,data.decode_s16(8))


var luminous := {}


func terrain(data: PackedByteArray) -> Dictionary:
	var key := Vector3i(data.decode_u16(0),data.decode_u16(2),data.decode_u16(4))
	var wood := {}
	var cells := PackedInt32Array()
	var ids := PackedByteArray()
	if data[11]:
		cells = data.slice(53,1077).to_int32_array()
	else:
		cells.resize(256)
	if data[11]&2:
		ids = data.slice(1077,1589)
		for cursor in range(1589,data.size(),5):
			wood[data[cursor]] = data.decode_u32(cursor+1)
	var lights := {}
	if data[11]&2:
		for i in 256:
			var code := cells[i]
			if ((code>>16)&15)<=8 and not luminous.has(code&65535):
				continue
			var id := Vector4i(key.x*16+(i&15),key.y*16+(i>>4),key.z,1)
			var pos := Vector3(id.x+.5,key.z+maxf(.3,(code>>16&7)*.13+.04),id.y+.5)
			lights[pos] = [preload("res://scripts/terrain_lights.gd").FIRE,true,id]
	return {"key":key,"lights":lights,"wood":wood,"cells":cells,"ids":ids,"header":data.slice(0,53)}


func structure_index() -> Dictionary:
	var domains := {}
	var references := {}
	var drives := {}
	var scores := {}
	var anchors := {}
	var cells := {}
	for id in structures:
		var data: PackedByteArray = rows[id]
		var kind: String = structures[id]
		if kind in ["building_civzone","building_stockpile"]:
			continue
		var at := Vector3i(data.decode_s16(4),data.decode_s16(6),data.decode_s16(8))
		var span := Vector2i(data.decode_s16(10)-at.x+1,data.decode_s16(12)-at.y+1)
		var owner := page_for(data)
		for py in range(owner.y,((at.y+span.y-1)>>3)+1):
			for px in range(owner.x,((at.x+span.x-1)>>3)+1):
				var page := Vector3i(px,py,owner.z)
				if page!=owner:
					domains.get_or_add(owner,{})[page] = true
					references.get_or_add(page,{})[owner] = true
		Buildings.index_drive(drives,kind,at,span)
		var weight := 3 if kind in ["building_workshop","building_table"] else 1
		var position := Vector3(at.x+span.x*.5,at.z,at.y+span.y*.5)
		anchors[at.z] = anchors.get(at.z,Vector3.ZERO)+position*weight
		scores[at.z] = scores.get(at.z,0)+weight
		var info := [id,data.decode_s16(16),0 if kind=="building_bridge" else data.decode_s16(18),data.decode_u16(data.size()-2)]
		for y in span.y:
			for x in span.x:
				cells[at+Vector3i(x,y,0)] = info
	var home := Vector3.ZERO
	var best := 0
	for floor_id in scores:
		if scores[floor_id]>best:
			home = anchors[floor_id]/scores[floor_id]
			best = scores[floor_id]
	return {"domains":domains,"references":references,"drives":drives,"home":home,"cells":cells}


# Keep old snapshots valid until the consumer has exchanged them. Only
# touched memberships are copied. Deletions survive a later re-insertion.
func hosts(data: PackedByteArray, erase: bool, replace: bool) -> Dictionary:
	var next := {} if replace else rows.duplicate()
	var groups := {} if replace else pages.duplicate()
	var buildings := {} if replace else structures.duplicate()
	var touched := {}
	var retired := {}
	var removed := []
	var altered := []
	var rebuild := replace
	if replace:
		for page in pages:
			retired[page] = true
	var offset := 0
	while offset+(15 if erase else 23)<=data.size():
		var length := 15 if erase else 23+data[offset+20]
		if offset+length>data.size():
			break
		var record := data.slice(offset,offset+length)
		offset += length
		var kind := "" if erase else record.slice(21,length-2).get_string_from_ascii()
		var id := record.decode_s32(1 if erase else 0)
		if (erase and record[0]) or kind.begins_with("item_"):
			id = ~id
		if not erase and next.get(id)==record:
			continue
		altered.append(id)
		if next.has(id):
			var before: PackedByteArray = next[id]
			var old := page_for(before)
			if not touched.has(old):
				groups[old] = groups[old].duplicate()
				touched[old] = true
			groups[old].erase(id)
			if erase or record.slice(0,14)!=before.slice(0,14) or record.slice(16,length-2)!=before.slice(16,before.size()-2):
				retired[old] = true
			next.erase(id)
		if id>=0:
			rebuild = true
			if erase:
				removed.append(id)
				buildings.erase(id)
			else:
				buildings[id] = kind
		if erase:
			continue
		var page := page_for(record)
		if not touched.has(page):
			groups[page] = groups.get(page,{}).duplicate()
			touched[page] = true
		groups[page][id] = true
		next[id] = record
	for page in touched:
		if groups[page].is_empty():
			groups.erase(page)
	rows = next
	pages = groups
	structures = buildings
	return {"rows":rows,"pages":pages,"structures":structures,"retired":retired,"touched":touched,
		"removed":removed,"altered":altered,"replace":replace,"index":structure_index() if rebuild else {}}


func prepare(session: int, kind: int, mode: int, data: PackedByteArray) -> Variant:
	if session!=epoch:
		rows = {}
		pages = {}
		structures = {}
		epoch = session
	match kind:
		68: return terrain(data)
		66,98: return hosts(data,kind==98,mode!=0 and kind==66)
		77: return Materials.decode(data)
		80: return Products.decode(data,mode)
		89: return Products.decode_uses(data)
	return data
