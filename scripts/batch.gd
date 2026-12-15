extends RefCounted

# Each brush uses a single GPU instancing buffer per block. Holds no scene nodes.
const RANGE_SIZE := 64
var buffers := {}
var host_key: Variant = null
var hosts := {}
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
		var box: AABB = Transform3D(transform,p+offset) * brushes.meshes[key].get_aabb()
		bevel_bounds[key] = bevel_bounds[key].merge(box) if bevel_bounds.has(key) else box
	put_basis(key, p, transform, mat, side, light, style)


func put_basis(key: String, p: Vector3, transform: Basis, mat: int, side := -1, light := 1.0, style := 0) -> void:
	p += offset
	if obstacles != null:
		var bounds: AABB = Transform3D(transform, p) * brushes.meshes[key].get_aabb()
		if bounds.end.y > offset.y + .12 and bounds.has_volume():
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
			elif key.begins_with("wick_"):
				side |= 1<<17
			elif key=="anvil":
				side |= 1
	if not buffers.has(key):
		buffers[key] = PackedFloat32Array()
	if host_key!=null:
		hosts.get_or_add(key,PackedInt32Array()).append(host_key)
	buffers[key].append_array(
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
	return key in ["door","hatch"] or key.begins_with("inlay_")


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
		if not hosts.has(key) or bevels.has(key) or articulated(key):
			ranges[key] = [key,buffers[key]]
			continue
		var ids: PackedInt32Array = hosts[key]
		var name := key.to_utf8_buffer()
		request.append_array(PackedInt32Array([name.size()]).to_byte_array())
		request.append_array(name)
		request.append_array(PackedInt64Array([brushes.meshes[key].get_instance_id()]).to_byte_array())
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
		var bytes := 64*delta.decode_s32(cursor+8)
		cursor += 12
		ranges[slot][1] = delta.slice(cursor,cursor+bytes).to_float32_array()
		cursor += bytes
	return ranges


func make(group: Node3D = null, handles: Variant = null) -> Node3D:
	if not group:
		group = Node3D.new()
	var templates: Dictionary = group.get_meta(&"templates",{})
	var entries := {}
	var rays := []
	var ranges := instance_ranges(group)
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
		var mm := draw.multimesh
		var count := rows.size()/16
		var movable := articulated(key)
		if count:
			if count>mm.instance_count:
				mm.instance_count = ceili(count/8.)*8 if slot is Array or handles!=null else count
			var packed := rows
			packed.resize(mm.instance_count*16)
			mm.buffer = packed
			mm.visible_instance_count = count
			preload("res://scripts/ray_scene.gd").batch(mm,key,rows)
		if mm.has_meta(&"ray_batch"):
			rays.append(mm)
		if handles!=null and movable:
			handles[key] = mm
		if key=="door" or key=="hatch":
			draw.extra_cull_margin = .86
		if key.begins_with("wick_") or key in ["auto_lamp_mushroom","auto_lamp_carpet","glazing"]:
			draw.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if bevels.has(key):
			var parts := {}
			for i in count:
				var variant: Array = bevels[key].get(i,[0,Vector3.ZERO])
				if not parts.has(variant):
					parts[variant] = PackedFloat32Array()
				parts[variant].append_array(rows.slice(16*i,16*i+16))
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


# Fit only the instance. Door frames need to fill the opening even under a low ceiling.
func prop(key:String,center:Vector3,limit:Vector3,turn:=0,state:=0,keep_width:=false) -> void:
	var bounds: AABB = brushes.meshes[key].get_aabb()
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
	fitted = Transform3D(basis,center-basis*anchor)
	put_basis(key, fitted.origin, basis, 0, 0, 1, state)
