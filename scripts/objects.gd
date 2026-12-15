extends RefCounted

const Batch = preload("res://scripts/batch.gd")
const InteriorLight = preload("res://scripts/interior_light.gd")
const Buildings = preload("res://scripts/buildings.gd")
const MAX_HEIGHT := Buildings.MAX_HEIGHT
const Stairs = preload("res://scripts/stairs.gd")
const Appearance = preload("res://scripts/appearance.gd")
const ArtCatalog = preload("res://scripts/art_catalog.gd")
var catalog := ArtCatalog.new()
const HUMANOIDS := ["DWARF", "HUMAN", "ELF", "GOBLIN", "KOBOLD"]
const M = preload("res://scripts/brushes.gd").Mat
# Leave room for the .24-thick floor above: at most 4 rows of 2 or 2 layers of 4.
const MAX_VISIBLE_ITEMS_PER_TILE := 8
var brushes
var root := Node3D.new()
var stationary := {}
var actors := {}
var animals := preload("res://scripts/animals.gd").new()
var fixtures := Buildings.new()
var looks := {}
var terrain
var species := PackedStringArray()
var objects := {}
var details := {}
var obstacles := {} # level -> fitted furniture bounds, excluding loose items and units
var item_counts := {}
var building_materials := {}
var statues := {}
var statue_meshes := {}
var item_materials := {}
var emitters := []
var building_count := 0
var item_count := 0
var home := Vector3.ZERO
var low := 0
var high := 0


func clear() -> void:
	for n in root.get_children():
		n.queue_free()
	actors.clear()
	looks.clear()
	catalog = ArtCatalog.new()
	species.clear()
	stationary.clear()
	objects.clear()
	details.clear()
	obstacles.clear()
	item_counts.clear()
	building_materials.clear()
	statues.clear()
	discard_unused_statues({})
	item_materials.clear()
	emitters.clear()
	home = Vector3.ZERO
	building_count = 0
	item_count = 0


func visibility(lo: int, hi: int) -> void:
	low = lo
	high = hi
	for z in stationary:
		stationary[z].visible = z >= lo and z <= hi
	for actor in actors.values():
		actor.node.visible = actor.target.y >= lo and actor.target.y <= hi


func receive_profiles(data: PackedByteArray, decorated := false) -> void:
	looks = Appearance.snapshot(data,looks,catalog if decorated else null)


func receive_looks(data: PackedByteArray) -> void:
	# Legacy A rows have no clothing, style or resolved RGB data.
	if data.size() % 12:
		return
	looks.clear()
	for off in range(0, data.size(), 12):
		var row := data.slice(off+4,off+12)
		looks[data.decode_s32(off)] = {"raw":row, "sex":row[0], "height":row[1], "breadth":row[2],
			"face":PackedByteArray([row[7],100,100,100,100,row[5],row[6],100,100,100])}


func receive_units(data: PackedByteArray) -> void:
	if data.size() % 16:
		return
	var keep := {}
	for off in range(0, data.size(), 16):
		var id := data.decode_s32(off)
		var pos := Vector3(
			data.decode_u16(off + 4) + .5, data.decode_u16(off + 8), data.decode_u16(off + 6) + .5
		)
		# This flag counts the fortress race in the HUD. Species selects the model.
		var native_race := data.decode_u16(off + 10) == 1
		var profession := data.decode_s16(off + 12)
		var race := data.decode_u16(off + 14)
		var token := species[race] if race < species.size() else ""
		var look: Dictionary = looks.get(id, {})
		keep[id] = true
		var a: Dictionary = actors.get(id, {})
		var animal := not native_race and token not in HUMANOIDS
		if a.is_empty() or a.race != token or a.dwarf != native_race or (animal and a.profession != profession) or a.look != look:
			var figure := make_figure(native_race, id, token, profession, look)
			if a.is_empty():
				figure.position = pos
			else:
				figure.transform = a.node.transform
				a.node.visible = false
				a.node.queue_free()
			root.add_child(figure)
			a = {"node": figure, "dwarf": native_race, "race": token, "profession": profession, "look": look}
			actors[id] = a
		a.profession = profession
		if not a.has("target") or a.target.y != pos.y:
			InteriorLight.assign_storey(a.node, int(pos.y))
		a.target = pos
		a.node.visible = pos.y >= low and pos.y <= high
	for id in actors.keys():
		if not keep.has(id):
			actors[id].node.queue_free()
			actors.erase(id)


func move(dt: float, visitor := Vector3.INF) -> void:
	for actor in actors.values():
		var node: Node3D = actor.node
		var delta: Vector3 = actor.target - node.position
		if delta.length_squared() > .00001:
			if delta.length_squared() > 9:
				node.position = actor.target
			else:
				node.position = node.position.lerp(actor.target, 1.0 - exp(-18.0 * dt))
			if absf(delta.x) + absf(delta.z) > .06:
				node.rotation.y = atan2(delta.x, delta.z)
		# Residents pass through the visitor. Hide just the figure enclosing
		# the lens until it moves clear. visibility() restores the section cut.
		if visitor.is_finite():
			node.visible = node.position.distance_squared_to(visitor) > .22 * .22


func make_figure(native_race: bool, id: int, token: String, profession := -1, look := {}) -> Node3D:
	var dwarf := token == "DWARF" or (token.is_empty() and native_race)
	if native_race or token in HUMANOIDS:
		return brushes.resident.make(dwarf or token in ["GOBLIN", "KOBOLD"], look)
	if token == "EQUIPMENT_WAGON":
		var wagon := Batch.new(brushes)
		building(wagon, "wagon", Vector2(2.5, 2.0), 1, 0, Vector3i.ZERO)
		return wagon.make()
	return animals.make(token, id, profession)


func discard_unused_statues(used: Dictionary) -> void:
	for key in statue_meshes:
		if not used.has(key):
			brushes.meshes.erase(key)
	statue_meshes = used


func receive_objects(data: PackedByteArray, with_materials := false) -> void:
	var off := 0
	var batches := {}
	var anchors := {}
	var scores := {}
	var levels := {}
	var buildings := []
	var drives := {}
	var used_statues := {}
	objects.clear()
	details.clear()
	obstacles.clear()
	item_counts.clear()
	building_materials.clear()
	statues.clear()
	item_materials.clear()
	emitters.clear()
	building_count = 0
	item_count = 0
	while off + 21 <= data.size():
		var id := data.decode_s32(off)
		var x := data.decode_s16(off + 4)
		var y := data.decode_s16(off + 6)
		var z := data.decode_s16(off + 8)
		var dx := data.decode_s16(off + 10) - x + 1
		var dy := data.decode_s16(off + 12) - y + 1
		var mat := data.decode_s16(off + 14)
		var stage := data.decode_s16(off + 16)
		var sub := data.decode_s16(off + 18)
		var n := data[off + 20]
		if off + 21 + n + (2 if with_materials else 0) > data.size():
			break
		var kind := data.slice(off + 21, off + 21 + n).get_string_from_ascii()
		off += 21 + n
		var finish := data.decode_u16(off) if with_materials else 0
		if with_materials:
			off += 2
		var raw: Dictionary = terrain.materials.entries.get(finish, {}) if finish and terrain else {}
		if not batches.has(z):
			batches[z] = Batch.new(brushes)
			levels[z] = []
		var b = batches[z]
		var pos := Vector3(x + dx * .5, z, y + dy * .5)
		var at := Vector3i(x, y, z)
		b.offset = pos
		levels[z].append([id, x, y, dx, dy, kind, stage, mat, sub, finish])
		var sculpture := ""
		if kind == "building_statue" or (kind == "item_statue" and item_counts.get(at,0)<MAX_VISIBLE_ITEMS_PER_TILE):
			var installed := kind == "building_statue"
			var design := catalog.statue(id if installed else ~id)
			if installed or not statues.has(at):
				statues[at] = design
			sculpture = fixtures.mesh_key("statue",brushes.meshes,design)
			used_statues[sculpture] = true
			levels[z].append(sculpture)
		if kind.begins_with("building_"):
			building_count += 1
			fixtures.index_drive(drives, kind, at, Vector2i(dx,dy))
			var weight := 3 if kind in ["building_workshop", "building_table"] else 1
			anchors[z] = anchors.get(z, Vector3.ZERO) + pos * weight
			scores[z] = scores.get(z, 0) + weight
			for i in dx:
				for j in dy:
					objects[at + Vector3i(i, j, 0)] = kind
					details[at + Vector3i(i, j, 0)] = [id, stage, sub]
					if raw:
						building_materials[at + Vector3i(i, j, 0)] = raw.label
			buildings.append([at,pos,kind.trim_prefix("building_"),Vector2(dx,dy),mat,sub,stage,raw,sculpture])
		else:
			item_count += 1
			var count: int = item_counts.get(at, 0)
			item_counts[at] = count + 1
			if not objects.has(at):
				objects[at] = kind
			if raw:
				if not item_materials.has(at):
					item_materials[at] = []
				if raw.label not in item_materials[at]:
					item_materials[at].append(raw.label)
			b.factor = 1.0
			b.use_material(raw)
			if raw and kind in ["item_boulder", "item_rock"]:
				b.layers = raw.natural
			item(b, kind.trim_prefix("item_"), count, id, sculpture)
	discard_unused_statues(used_statues)
	# Resolve neighbours after collecting every footprint, regardless of DF build order.
	for record in buildings:
		var at: Vector3i = record[0]
		var b = batches[at.z]
		b.offset = record[1]
		b.use_material(record[7])
		b.factor = .59 if record[6] <= 0 else 1.0
		# The visitor passes through hatch panels. Decks use the tile surface.
		# A single box around an open-sided building would seal its interior.
		b.obstacles = null
		if record[6] > 0 and record[2] not in ["hatch", "bridge", "grate_floor", "bars_floor", "tradedepot", "windmill"]:
			b.obstacles = obstacles.get_or_add(at.z, [])
		if record[6]>0 and (record[2]=="furnace" or (record[2]=="workshop" and record[5] in [5,6,19])):
			emitters.append(record[1]+Vector3(0,.45,-.30 if record[2]=="workshop" else 0))
		if record[2] in ["gear_assembly", "axle_vertical", "windmill"]:
			var hub := fixtures.mill_hub(at, Vector2i(record[3])) if record[2] == "windmill" else at
			fixtures.vertical_fittings(b, hub, drives, levels[at.z])
		if record[8]:
			var scale := fixtures.model_scale(brushes.meshes[record[8]])
			b.put(record[8],Vector3.ZERO,scale,1,0,1,0,facing(at,0))
		else:
			building(b, record[2], record[3], record[4], record[5], at, drives)
	home = Vector3.ZERO
	var score := 0
	for z in scores:
		if scores[z] > score:
			score = scores[z]
			home = anchors[z] / score
	for z in stationary.keys():
		if not batches.has(z):
			stationary[z].queue_free()
			stationary.erase(z)
	for z in batches:
		var digest := hash(levels[z])
		if stationary.has(z):
			if stationary[z].get_meta("digest") == digest:
				continue
			stationary[z].queue_free()
		var node: Node3D = batches[z].make()
		InteriorLight.assign_storey(node, z)
		root.add_child(node)
		node.set_meta("digest", digest)
		node.visible = z >= low and z <= high
		stationary[z] = node


func item(b, kind: String, count: int, id: int, sculpture := "") -> void:
	# All item types on a DF tile share the same display slots, including mixed piles.
	if count >= MAX_VISIBLE_ITEMS_PER_TILE:
		return
	var layer := floori(count / 2.0)
	var pos := Vector3((count%2-.5)*.46,layer*.19,0)
	match kind:
		"statue":
			if sculpture.is_empty():
				sculpture = fixtures.mesh_key("statue",b.brushes.meshes)
			b.put(sculpture, pos, Vector3.ONE*.25, 1, 0, 1, 0, id%4)
		"wood":
			b.prop("wood",pos,Vector3(.46,.19,.9))
		"boulder","rock","rough":
			var loc := Vector3((count%2-.5)*.46, floori(count/4.0)*.33, (floori(count/2.0)%2-.5)*.46)
			var key := "pebbles" if kind=="rough" else "stone"
			b.prop(key,loc,Vector3(.46,.33,.46),id%4,6 if key=="stone" and not b.finish_id else 0)
		"barrel","bin","box","bag","goblet","seeds","cloth","anvil":
			var key := "crate" if kind in ["bin","box"] else kind
			var small := kind in ["goblet","seeds"]
			var side := .21 if small else .41
			pos.z = (floori(count/2.0)%2-.5)*.43
			pos.y = floori(count/4.0)*.32
			b.prop(key,pos,Vector3(side,.22 if small else .42,side),id%4)
		_:
			b.put("block",pos,Vector3(.22,.18,.31),M.ROCK)


func prop(b,key:String,limit:Vector3,turn:=0,center:=Vector3.ZERO,state:=0) -> void:
	# The platform or wagon bed already uses part of the storey's clearance.
	limit.y = minf(limit.y, MAX_HEIGHT - center.y)
	var keep_width := key in ["door","table","chair"]
	b.prop(key,center,limit,turn,6 if key == "stone" and not b.finish_id else state,keep_width)


func workshop(b,sub:int,span:Vector2) -> void:
	b.put("floor",Vector3.ZERO,Vector3(span.x-.04,.06,span.y-.04),M.PAVING,M.BRICK)
	var station: String = {
		0:"saw", 5:"forge", 6:"forge", 12:"rack", 15:"distillery",
		16:"loom", 17:"mill", 19:"oven", 22:"mill"
	}.get(sub,"bench")
	if minf(span.x,span.y) < 2:
		prop(b,station,Vector3(span.x-.08,MAX_HEIGHT,span.y-.08),0,Vector3(0,.06,0))
		return
	prop(b,station,Vector3(span.x-.38,MAX_HEIGHT,span.y-.9),0,Vector3(0,.06,-.36))
	b.use_material({}) # Stock is illustrative, separate from the workshop's structure.
	var stock: String = {
		0:"timber", 1:"bag", 2:"stone", 5:"anvil", 6:"anvil", 12:"cloth",
		13:"cloth", 15:"barrel", 16:"cloth", 17:"bag", 19:"bag", 22:"bag"
	}.get(sub,"crate")
	for side in [-1,1]:
		prop(b,stock,Vector3(.71,.62,.72),0,Vector3(.30*side*span.x,.06,.31*span.y))


func wall_at(x: int, y: int, z: int) -> bool:
	if not terrain:
		return false
	var id: int = terrain.get_cell(x, y, z) & 65535
	return id < brushes.tiles.size() and brushes.tiles[id][0] == "WALL"


func facing(at: Vector3i, preferred: int) -> int:
	# Door fronts should face into the room. The stream carries no furniture yaw.
	var best := preferred
	var score := -10
	for i in 4:
		var turn := (preferred+i)%4
		var d: Vector3i = [Vector3i(0,1,0), Vector3i(1,0,0), Vector3i(0,-1,0), Vector3i(-1,0,0)][turn]
		var front := at+d
		var back := at-d
		var value := int(wall_at(back.x,back.y,back.z))*2 - int(wall_at(front.x,front.y,front.z))*4
		value -= int(details.has(front))
		if value > score:
			score = value
			best = turn
	return best


func building(b, kind: String, span: Vector2, mat: int, sub: int, at: Vector3i, drives := {}) -> void:
	match kind:
		"gear_assembly","axle_horizontal":
			fixtures.place(b,kind,span,mat,0,at,drives)
		"bed":
			prop(b,"bed",Vector3(.97,MAX_HEIGHT,.97),1)
		"door","floodgate","grate_wall","bars_vertical":
			var turn := int(wall_at(at.x, at.y - 1, at.z) and wall_at(at.x, at.y + 1, at.z))
			if kind=="door":
				# The fitted frame is narrower than the DF doorway. Return the jamb into the rock.
				for side in [-1,1]:
					var offset := Vector3(.445*side,0,0).rotated(Vector3.UP,turn*PI/2)
					b.put("post",offset,Vector3(.17,MAX_HEIGHT,.28),M.MASONRY,M.MASONRY,1,0,turn,0xc0 if side > 0 else 0x30)
				# The ghost collides with the jambs but can cross even a closed leaf.
				b.obstacles = null
				prop(b,"door",Vector3(.85,MAX_HEIGHT,.48),turn,Vector3.ZERO,int((sub&16)==0))
			else:
				fixtures.place(b,kind,span,mat,turn)
		"hatch":
			Stairs.hatch(b, (sub & 16) != 0, MAX_HEIGHT)
		"table":
			prop(b,"table",Vector3(.63,.30,.47))
		"chair":
			var turn := 0
			var center := Vector3.ZERO
			for i in 4:
				var dir := Vector3(0,0,1).rotated(Vector3.UP,i*PI/2).round()
				if objects.get(at+Vector3i(int(dir.x),int(dir.z),0))=="building_table":
					turn=i
					center=dir*.39
					break
			prop(b,"chair",Vector3(.22,.42,.22),turn,center)
		"well":
			prop(b,"well",Vector3(.97,MAX_HEIGHT,.97))
		"workshop":
			workshop(b,sub,span)
		"furnace":
			prop(b,"kiln",Vector3(span.x,MAX_HEIGHT,span.y))
		"tradedepot":
			var scale := fixtures.place(b,kind,span,mat)
			b.use_material({})
			for s in [-1,1]:
				prop(b,"barrel",Vector3(.5,.61,.5),0,scale*Vector3(s*.68,.08,-1.53))
				prop(b,"crate",Vector3(.67,.52,.64),0,scale*Vector3(s*.67,.08,1.67))
		"wagon":
			var scale := fixtures.place(b,kind,span,mat)
			b.use_material({})
			var turn := int(span.x > span.y)
			for s in [-1,1]:
				var p := (scale*Vector3(0,.37,s*.36)).rotated(Vector3.UP,turn*PI/2)
				prop(b,"barrel" if s<0 else "crate",Vector3(.64,.58,.64),turn,p)
		"road_paved","road_dirt":
			b.put("floor",Vector3.ZERO,Vector3(span.x,.05,span.y),M.PAVING if kind=="road_paved" else M.DIRT)
		"window_glass","window_gemstone":
			var turn := int(wall_at(at.x, at.y-1, at.z) and wall_at(at.x, at.y+1, at.z))
			b.put("window",Vector3.ZERO,Vector3(1,MAX_HEIGHT,.3),M.CASTLE,M.MASONRY,1,0,turn)
		"box","cabinet","bookcase","nest_box","slab","statue","archerytarget","weaponrack":
			fixtures.place(b,kind,span,mat,facing(at,2 if kind=="nest_box" else 0))
		_:
			fixtures.place(b,kind,span,mat)
