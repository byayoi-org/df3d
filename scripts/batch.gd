extends RefCounted

# Each brush uses a single GPU instancing buffer per block. Holds no scene nodes.
var buffers := {}
var bevels := {}
var bevel_bounds := {}
var offset := Vector3.ZERO
var factor := 1.0
var finish_id := 0
var dye := -1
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
	# Reserve five low bits per channel for the original texture IDs.
	# Even on half-float MultiMesh backends both integers fit exactly.
	if finish_id:
		mat += (finish_id & 63) << 5
		side += (finish_id >> 6) << 5
	if dye>=0 and not brushes.sizes.has(key):
		# Negative W carries three 7-bit dye channels and the hinge bit.
		var rgb := ((dye>>17)<<14) | (((dye>>9)&127)<<7) | ((dye>>1)&127)
		style = -1-(rgb<<1)-(style&1)
	if not buffers.has(key):
		buffers[key] = PackedFloat32Array()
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
				light * factor,
				style
			]
		)
	)


func make(group: Node3D = null, handles: Variant = null) -> Node3D:
	if not group:
		group = Node3D.new()
	for key in buffers:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = brushes.meshes[key]
		mm.instance_count = buffers[key].size() / 16
		mm.buffer = buffers[key]
		preload("res://scripts/ray_scene.gd").batch(mm,key,buffers[key])
		if handles != null and (key in ["door","hatch"] or key.begins_with("inlay_")):
			handles[key] = mm
		var node := MultiMeshInstance3D.new()
		node.multimesh = mm
		if key == "door":
			node.extra_cull_margin = .86
		if key.begins_with("wick_") or key in ["auto_lamp_mushroom","auto_lamp_carpet","glazing"]:
			# The bracket, oil cup, shade and cage remain shadow casters.
			node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		group.add_child(node)
		if bevels.has(key):
			var parts := {}
			var data: PackedFloat32Array = buffers[key]
			for i in mm.instance_count:
				var variant: Array = bevels[key].get(i, [0,Vector3.ZERO])
				if not parts.has(variant):
					parts[variant] = PackedFloat32Array()
				parts[variant].append_array(data.slice(16*i, 16*i+16))
			brushes.bevels.register(node, key, parts, bevel_bounds[key], brushes)
	return group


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
