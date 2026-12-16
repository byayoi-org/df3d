extends RefCounted

# Each brush uses a single GPU instancing buffer per block. Holds no scene nodes.
const RANGE_SIZE := 64
const FAMILIES := ["table","bed","chair","barrel","crate","door","building_box","building_cabinet"]
const SILHOUETTES := 3
const FITTINGS := 2
var buffers := {}
var plan := {}
var ranges_due := []
var uploaded := {}
var target: Node3D
var cost := Vector2i.ZERO
var variant_key := ""
var bearings := {}
var suite: Variant
var occupied := false
var motif := 0
var host_key: Variant = null
var hosts := {}
var selection := {}
var craft_jobs := []
var bevels := {}
var bevel_bounds := {}
var offset := Vector3.ZERO
var factor := 1.0
var craftsmanship := 0
var finish_id := 0
var dye := -1
var textile := 0
var textile_craft := 0
var textile_dye := -1
var layers := Vector2i(-1, -1)
var brushes
# Optional world-space bounds for solid fixtures, using the exact fitted instance.
var obstacles: Variant = null
var fitted := Transform3D.IDENTITY


func _init(library) -> void:
	brushes = library


func use_material(row: Dictionary, replace_layers := true) -> void:
	finish_id = row.get("id", 0)
	dye = -1
	textile = 0
	textile_craft = 0
	textile_dye = -1
	craftsmanship = 0
	layers = row.built if finish_id and replace_layers else Vector2i(-1, -1)


func put(
	key: String,
	p: Vector3,
	size: Vector3,
	mat: int,
	side: int = -1,
	light: float = 1.0,
	style: int = 0,
	turn: float = 0.0,
	bevel := 0
) -> void:
	if bevel:
		if not bevels.has(key):
			bevels[key] = {}
		var index := int(buffers[key].size()/16) if buffers.has(key) else 0
		bevels[key][index] = [bevel, size]
	if brushes.sizes.has(key):
		size /= brushes.sizes[key]
	var transform := Basis(Vector3.UP, turn * PI / 2.0).scaled_local(size)
	if bevel:
		# Compute from source transforms. Reading a newly submitted GPU
		# MultiMesh back here can stall, or return an empty AABB headless.
		var box: AABB = Transform3D(transform,p+offset) * brushes.prototypes.bounds(key)
		bevel_bounds[key] = bevel_bounds[key].merge(box) if bevel_bounds.has(key) else box
	put_basis(key, p, transform, mat, side, light, style)


func put_basis(key: String, p: Vector3, transform: Basis, mat: int, side := -1, light := 1.0, style := 0) -> void:
	if host_key!=null and int(host_key)>=0 and brushes.prototypes.directory.has(key):
		var record: Dictionary = brushes.prototypes.directory[key]
		if key.begins_with("resting_bed"):
			bearings[host_key] = [[],Transform3D(transform,p),key]
		elif record.anchors.has("faces"):
			bearings[host_key] = [record.anchors.faces,Transform3D(transform,p),key]
	p += offset
	if obstacles != null:
		var bounds: AABB = Transform3D(transform, p) * brushes.prototypes.bounds(key)
		if bounds.end.y > offset.y + .12 and bounds.has_volume():
			var model: Dictionary = brushes.prototypes.directory.get(key,{})
			if model.has("contacts"):
				var boxes: PackedVector3Array = model.contacts
				for j in range(0,boxes.size(),2):
					var shape := Transform3D(transform,p)*AABB(boxes[j]/3.2,(boxes[j+1]-boxes[j])/3.2)
					if shape.end.y>offset.y+.12 and shape.has_volume():
						obstacles.append(shape)
			else:
				obstacles.append(bounds)
	if layers.x >= 0 and brushes.sizes.has(key):
		mat = layers.x
		side = layers.y
	if side < 0:
		side = mat
	# X/Y bits 5..10 contain the host palette index. Forward+ stores
	# full floats, so the upper bits can carry a separate textile finish.
	mat += (finish_id & 63) << 5
	side += (finish_id >> 6) << 5
	var strength := light*factor
	if not brushes.sizes.has(key) and key!="glazing":
		var material: Material = brushes.meshes[key].surface_get_material(0)
		if material is ShaderMaterial and material.shader==preload("res://shaders/building.gdshader"):
			mat |= textile << 11
			side |= textile_craft << 11
			strength += 4.*craftsmanship
			# W carries 7 bits per dye channel plus the hinge bit. Dye
			# belongs to cloth/hide, or to the independently submitted inlay.
			var color := textile_dye if textile_dye>=0 else dye
			if color>=0:
				var rgb := ((color>>17)<<14) | (((color>>9)&127)<<7) | ((color>>1)&127)
				style = -1-(rgb<<1)-(style&1)
			if key.begins_with("inlay_"):
				side |= 1<<16
			elif key.begins_with("auto_lamp_"):
				side |= 1<<18
			elif key.begins_with("wick_"):
				side |= 1<<17
			elif key=="anvil":
				side |= 1
	if host_key!=null:
		var shape: AABB = Transform3D(transform,p)*brushes.prototypes.bounds(key)
		selection.get_or_add(host_key,[]).append(shape)
		hosts.get_or_add(key,PackedInt32Array()).append(host_key)
	append_instance(buffers,key,p,transform,mat,side,strength,style)


# The same instance layout is used by off-thread ground cover and scene batches.
static func append_instance(instances: Dictionary, key: String, p: Vector3, transform: Basis,
		mat: int, side: int, strength: float, style: int) -> void:
	if not instances.has(key):
		instances[key] = PackedFloat32Array()
	instances[key].append_array(
		PackedFloat32Array(
			[
				transform.x.x,
				transform.y.x,
				transform.z.x,
				p.x,
				transform.x.y,
				transform.y.y,
				transform.z.y,
				p.y,
				transform.x.z,
				transform.y.z,
				transform.z.z,
				p.z,
				mat,
				side,
				strength,
				style
			]
		)
	)


# Host rows retain their local instance indices. Only the containing
# template range changes when adjacent furniture is added or removed.
func append_host(host, id: int) -> void:
	selection[id] = host.selection.get(id,[])
	for key in host.buffers:
		if not buffers.has(key):
			buffers[key] = PackedFloat32Array()
		if host.bevels.has(key):
			var start: int = buffers[key].size()/16
			var edges: Dictionary = bevels.get_or_add(key,{})
			for i in host.bevels[key]:
				edges[start+i] = host.bevels[key][i]
			var bounds: AABB = host.bevel_bounds[key]
			bevel_bounds[key] = bounds.merge(bevel_bounds[key]) if bevel_bounds.has(key) else bounds
		var labels := PackedInt32Array()
		labels.resize(host.buffers[key].size()/16)
		labels.fill(id)
		hosts.get_or_add(key,PackedInt32Array()).append_array(labels)
		buffers[key].append_array(host.buffers[key])


static func release_ranges(owner_id: int) -> void:
	preload("res://scripts/scene_compiler.gd").submit(&"ranges",PackedInt64Array([owner_id]).to_byte_array())


static func articulated(key: String) -> bool:
	return key.get_slice("@",0) in ["door","hatch"] or key.begins_with("inlay_")


# A host ID and a template-local ordinal identify each static piece. The
# compiler returns only ranges whose slots or instance values changed.
func instance_ranges(group: Node3D) -> Dictionary:
	var ranges := {}
	var keys := []
	var registered := group.has_meta(&"instance_owner")
	var owner_id := group.get_instance_id()
	var request := PackedInt64Array([owner_id]).to_byte_array()
	request.append_array(PackedInt32Array([RANGE_SIZE]).to_byte_array())
	for key: String in buffers:
		# Forward+ sorts transparent draws back to front, never individual
		# instances inside a MultiMesh. Give each pane its own depth key.
		if key=="glazing":
			var panes: PackedFloat32Array = buffers[key]
			for i in range(0,panes.size(),16):
				ranges[[key,i>>4]] = [key,panes.slice(i,i+16)]
			continue
		if not hosts.has(key) or bevels.has(key) or articulated(key):
			ranges[key] = [key,buffers[key]]
			continue
		var ids: PackedInt32Array = hosts[key]
		var name := key.to_utf8_buffer()
		request.append_array(PackedInt32Array([name.size()]).to_byte_array())
		request.append_array(name)
		request.append_array(PackedInt64Array([brushes.prototypes.identity(key)]).to_byte_array())
		request.append_array(PackedInt32Array([ids.size()]).to_byte_array())
		request.append_array(ids.to_byte_array())
		request.append_array(buffers[key].to_byte_array())
		keys.append(key)
		for i in ceili(ids.size()/float(RANGE_SIZE)):
			ranges[[key,i]] = [key,PackedFloat32Array()]
	if keys.is_empty() and not registered:
		return ranges
	if not registered:
		group.set_meta(&"instance_owner",owner_id)
		group.tree_exiting.connect(release_ranges.bind(owner_id),CONNECT_ONE_SHOT)
	var delta := preload("res://scripts/scene_compiler.gd").submit(&"ranges",request)
	var cursor := 0
	while cursor+12<=delta.size():
		var slot := [keys[delta.decode_s32(cursor)],delta.decode_s32(cursor+4)]
		var instance_count := delta.decode_s32(cursor+8)
		var bytes := 64*instance_count
		cursor += 12
		ranges[slot][1] = delta.slice(cursor,cursor+bytes).to_float32_array()
		cursor += bytes
		var identities := PackedInt64Array()
		var channels := PackedByteArray()
		for j in instance_count:
			identities.append(delta.decode_s64(cursor))
			channels.append(delta[cursor+8])
			cursor += 9
		ranges[slot].append(identities)
		ranges[slot].append(channels)
	return ranges


func plan_upload(group: Node3D, moving: bool) -> Vector2i:
	target = group if group else Node3D.new()
	plan = instance_ranges(target)
	var templates: Dictionary = target.get_meta(&"templates",{})
	for slot in plan:
		var entry: Array = plan[slot]
		var key: String = entry[0]
		var count: int = entry[1].size()/16
		if count==0:
			continue
		var draw: MultiMeshInstance3D = templates.get(slot)
		var reuse: bool = draw and draw.multimesh.mesh==brushes.meshes[key] and not bevels.has(key) and not draw.has_meta(&"edge_set")
		var before := draw.multimesh.instance_count if reuse else 0
		var paint: bool = reuse and entry.size()>3 and draw.multimesh.get_meta(&"host_slots",PackedInt64Array())==entry[2]
		var changed := 0
		if paint:
			for channel in entry[3]:
				if channel&~2:
					paint = false
					break
				changed += int(channel!=0)
		if paint:
			cost.x += changed*16
			continue
		var padded := key!="glazing" and (slot is Array or moving)
		var n := maxi(before,ceili(count/8.)*8 if padded else count)
		var bytes := Vector2i(n*64,(n-before)*64)
		cost += bytes
		if slot is Array and key!="glazing" and not bevels.has(key):
			ranges_due.append([slot,bytes])
	return cost


# Oversized groups retain their last complete layout until the replacement
# pools are ready. The eventual draw merely adopts the prefilled buffers.
func stage_ranges(budget, category: int, primary: bool, deadline: int) -> bool:
	while not ranges_due.is_empty():
		var pending: Array = ranges_due.back()
		var bytes: Vector2i = pending[1]
		if not budget.reserve(bytes.x,bytes.x,category,primary):
			return false
		var slot: Array = pending[0]
		var entry: Array = plan[slot]
		var pool := MultiMesh.new()
		pool.transform_format = MultiMesh.TRANSFORM_3D
		pool.use_custom_data = true
		pool.mesh = brushes.meshes[entry[0]]
		var packed: PackedFloat32Array = entry[1].duplicate()
		var n := packed.size()>>4
		pool.instance_count = bytes.x>>6
		packed.resize(pool.instance_count*16)
		pool.buffer = packed
		pool.visible_instance_count = n
		uploaded[slot] = pool
		cost -= bytes
		ranges_due.pop_back()
		if Time.get_ticks_usec()>=deadline:
			return false
	return true


func abort_upload() -> void:
	if not target:
		return
	if target.has_meta(&"instance_owner"):
		release_ranges(target.get_instance_id())
	if not target.is_inside_tree():
		target.free()
	target = null


func make(group: Node3D = null, handles: Variant = null) -> Node3D:
	if target:
		group = target
	if not group:
		group = Node3D.new()
	var templates: Dictionary = group.get_meta(&"templates",{})
	var entries := {}
	var rays := []
	var ranges := plan if target else instance_ranges(group)
	for slot in ranges:
		var key: String = ranges[slot][0]
		var rows: PackedFloat32Array = ranges[slot][1]
		var draw: MultiMeshInstance3D = templates.get(slot)
		var reuse: bool = draw!=null and draw.multimesh.mesh==brushes.meshes[key] and not bevels.has(key) and not draw.has_meta(&"edge_set")
		if not reuse:
			draw = MultiMeshInstance3D.new()
			var pool := MultiMesh.new()
			pool.transform_format = MultiMesh.TRANSFORM_3D
			pool.use_custom_data = true
			pool.mesh = brushes.meshes[key]
			draw.multimesh = pool
			group.add_child(draw)
		else:
			templates.erase(slot)
		entries[slot] = draw
		if uploaded.has(slot):
			draw.multimesh = uploaded[slot]
		var mm := draw.multimesh
		var count := rows.size()>>4
		var movable := articulated(key)
		var paint : bool = reuse and ranges[slot].size()>3 and mm.has_meta(&"host_slots") and mm.get_meta(&"host_slots")==ranges[slot][2]
		if paint:
			for channel in ranges[slot][3]:
				if channel&~2:
					paint = false
					break
		if paint:
			brushes.prototypes.repaint(draw,rows,ranges[slot][3])
		elif count and not uploaded.has(slot):
			if count>mm.instance_count:
				# Padding a single pane with zero transforms pulls its AABB
				# centre towards the world origin and breaks depth sorting.
				var padded := key!="glazing" and (slot is Array or handles!=null)
				mm.instance_count = ceili(count/8.)*8 if padded else count
			var packed := rows.duplicate() if mm.instance_count!=count else rows
			packed.resize(mm.instance_count*16)
			mm.buffer = packed
			mm.visible_instance_count = count
		if count:
			if ranges[slot].size()>2:
				mm.set_meta(&"host_slots",ranges[slot][2])
				mm.set_meta(&"changes",ranges[slot][3])
			preload("res://scripts/ray_scene.gd").batch(mm,key,rows)
			if not paint:
				brushes.assets.track(draw,key,rows)
		if mm.has_meta(&"ray_batch"):
			rays.append(mm)
		if handles!=null and movable:
			handles[key] = mm
		if key.get_slice("@",0) in ["door","hatch"]:
			draw.extra_cull_margin = .86
		if key=="glazing":
			draw.sorting_use_aabb_center = true
		if key.begins_with("wick_") or key in ["auto_lamp_mushroom","auto_lamp_carpet","glazing"]:
			draw.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if count and not paint:
			brushes.prototypes.attach(draw,key,rows)
		if bevels.has(key):
			var parts := {}
			for i in count:
				var edge_key: Array = bevels[key].get(i,[0,Vector3.ZERO])
				if not parts.has(edge_key):
					parts[edge_key] = PackedFloat32Array()
				parts[edge_key].append_array(rows.slice(16*i,16*i+16))
			brushes.bevels.register(draw,key,parts,bevel_bounds[key],brushes)
	for draw: MultiMeshInstance3D in templates.values():
		retire(draw.get_meta(&"edge_set",null) if draw.has_meta(&"edge_set") else null)
		retire(draw)
	group.set_meta(&"templates",entries)
	group.set_meta(&"ray_batches",rays)
	return group


static func retire(node: Node3D) -> void:
	if node:
		node.visible = false
		node.queue_free()


func variant(key: String) -> String:
	var suite_key: Variant = suite if suite!=null else Vector3i(floori(offset.x*.125),floori(offset.z*.125),floori(offset.y))
	var body := posmod(hash([brushes.world_seed,suite_key]),SILHOUETTES)
	if key.trim_suffix("_carved")=="chair" and (craftsmanship&7)>=4:
		body = (body+1)%SILHOUETTES
	var joint := posmod(hash([brushes.world_seed,host_key,key.trim_suffix("_carved"),finish_id,craftsmanship,motif]),FITTINGS)
	var index := body*FITTINGS+joint
	return key+"@%d"%index if index else key


# Fit only the instance. Door frames need to fill the opening even under a low ceiling.
func prop(key:String,center:Vector3,limit:Vector3,turn:=0,state:=0,keep_width:=false) -> void:
	if key.trim_suffix("_carved") in FAMILIES:
		var resting := occupied and key.trim_suffix("_carved")=="bed"
		key = variant(key)
		if resting:
			key = "resting_"+key
	variant_key = key
	var bounds: AABB = brushes.prototypes.bounds(key)
	fitted = fit_prop(bounds,center,limit,turn,keep_width)
	put_basis(key, fitted.origin, fitted.basis, 0, 0, 1, state)


static func fit_prop(bounds:AABB,center:Vector3,limit:Vector3,turn:int,keep_width:=false) -> Transform3D:
	var fit := limit / bounds.size
	var width := minf(fit.x,fit.z)
	var height := minf(width,fit.y)
	if not keep_width:
		width = height
	var anchor := bounds.get_center()
	anchor.y = bounds.position.y
	# The AABB already includes the source voxel dimensions. Applying the
	# nominal brush size again would shrink a loose stone below its slot.
	var basis := Basis(Vector3.UP, turn * PI / 2).scaled(Vector3(width, height, width))
	return Transform3D(basis,center-basis*anchor)
