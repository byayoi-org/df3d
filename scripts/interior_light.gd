extends SpotLight3D

# Broad, shadowed fill for the cutaway viewer. Keep layer 1 for the camera,
# sun and actual emitters. Storeys sharing a bit are outside this light's range.
const SLOTS := 16
const OFFSET := Vector3(-3.2, 7.2, 1.65)


static func storey_mask(z: int) -> int:
	return 2 << posmod(z, SLOTS)


static func assign_storey(group: Node3D, z: int) -> void:
	var mask := 1 | storey_mask(z)
	for part: GeometryInstance3D in group.find_children("*", "GeometryInstance3D", true, false):
		part.layers = mask


func configure(high: bool, shadows: bool) -> void:
	visible = false
	basis = Basis.looking_at(-OFFSET)
	spot_range = 15.0
	spot_angle = 57.0
	spot_angle_attenuation = 2.0
	spot_attenuation = .06
	light_color = Color("#deebff")
	light_energy = .63 if high else .26
	light_specular = .12
	light_size = .15 if high else 0.0
	light_volumetric_fog_energy = 0.0
	shadow_enabled = shadows
	# The wide GL shadow filter otherwise stripes even flat floor slabs.
	shadow_reverse_cull_face = not high
	shadow_bias = .022 if high else .145
	shadow_normal_bias = .48 if high else 1.75
	if shadows and RenderingServer.get_current_rendering_method() == "gl_compatibility":
		var contact := MeshInstance3D.new()
		var quad := QuadMesh.new()
		quad.size = Vector2(2, 2)
		var material := ShaderMaterial.new()
		material.shader = preload("res://shaders/floor_contact.gdshader")
		contact.mesh = quad
		contact.material_override = material
		contact.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		contact.extra_cull_margin = spot_range
		add_child(contact)


func track(eye: Vector3, probes, upper: int, explicit := false) -> void:
	var cell := Vector3i(eye.floor())
	visible = probes.under_visible_roof(cell, upper)
	if explicit:
		var i: int = probes.local_index(cell)
		visible = i >= 0 and not probes.blocked(cell) and probes.base[4*i+3] == 0
	if visible:
		position = Vector3(eye.x, cell.y, eye.z) + OFFSET
		var mask := storey_mask(cell.y)
		if light_cull_mask != mask:
			light_cull_mask = mask
			shadow_caster_mask = mask
