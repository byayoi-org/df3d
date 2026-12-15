extends RefCounted

const Assets=preload("res://scripts/assets.gd")
var root:=Node3D.new()
var details:=Node3D.new()
var nature:=Node3D.new()
var water:=Node3D.new()
var submerged:MeshInstance3D
var liquid
var columns:={}
var lamps:=Node3D.new()
var fixtures:=Node3D.new()
var materials: Array[ShaderMaterial] = []
var meshes := {}
var reused_meshes := 0


func build(folder:String,manifest:Dictionary,info:Dictionary,lighting,previous=null) -> bool:
	root.add_child(details)
	root.add_child(nature)
	root.add_child(water)
	root.add_child(lamps)
	root.add_child(fixtures)
	if not manifest.has("instances"):
		return true
	var scene=JSON.parse_string(FileAccess.get_file_as_string("res://.local/scene.json"))
	if not scene is Dictionary or scene.source!=info.worlds:
		return false
	var poses:=FileAccess.open(folder+"instances.bin",FileAccess.READ)
	if not poses:
		return false
	var models:=Assets.new()
	var trim:=Assets.new()
	models.info=info
	trim.info=scene
	models.file=FileAccess.open("res://.local/assets.bin",FileAccess.READ)
	trim.file=FileAccess.open("res://.local/scene.bin",FileAccess.READ)
	if not models.file or not trim.file or trim.file.get_length()!=int(scene.bytes):
		return false
	var stride:=int(manifest.get("pose_floats",4))
	if stride not in [4,6,7]:
		return false
	for key:String in manifest.instances:
		var deco:=key.length()==32
		var assets:=trim if deco else models
		var count:=int(manifest.instances[key])
		if count<1 or poses.get_position()+4*stride*count>poses.get_length() or not assets.info.props.has(key):
			return false
		var points:=poses.get_buffer(4*stride*count).to_float32_array()
		var mesh:ArrayMesh=previous.meshes.get(key) if previous else null
		var reuse:=mesh!=null
		if reuse:
			reused_meshes+=1
			for i in mesh.get_surface_count():
				var material:ShaderMaterial=mesh.surface_get_material(i)
				if material not in materials:
					materials.append(material)
		else:
			mesh=ArrayMesh.new()
		var builder:=ImporterMesh.new()
		for s in ([] if reuse else assets.info.props[key].surfaces):
			if not assets.props.has(s.material):
				var mat:=assets.make_material(assets.info.surfaces[s.material])
				if not mat:
					return false
				lighting.bind(mat)
				assets.props[s.material]=mat
				materials.append(mat)
			var arrays:=assets.read_surface(s)
			if arrays.is_empty():
				return false
			Assets.round_directions(arrays)
			builder.add_surface(Mesh.PRIMITIVE_TRIANGLES,arrays,[],{},assets.props[s.material])
		if not reuse:
			builder.generate_lods(25.,60.,[])
			mesh=builder.get_mesh()
			if not mesh:
				return false
		meshes[key]=mesh
		# Split instances spatially for camera and shadow-frustum culling.
		var batches:={}
		var span:=mesh.get_aabb().size.length()
		var cell_size:=14. if deco and span<1.6 else 24.
		for i in count:
			var p:=Vector3(points[i*stride],points[i*stride+1],points[i*stride+2])
			var cell:=Vector3i((p/cell_size).floor())
			if not batches.has(cell):
				batches[cell]=[]
			batches[cell].append(i)
		for cell:Vector3i in batches:
			var list:Array=batches[cell]
			var mm:=MultiMesh.new()
			mm.transform_format=MultiMesh.TRANSFORM_3D
			mm.use_custom_data=true
			mm.mesh=mesh
			mm.instance_count=list.size()
			for j in list.size():
				var off:int=list[j]*stride
				var point:=Vector3(points[off],points[off+1],points[off+2])
				var rotation:=Basis.from_euler(Vector3(points[off+3],points[off+4],points[off+5])) if stride>=6 else Basis(Vector3.UP,points[off+3])
				if stride==7:
					rotation=rotation.scaled(Vector3.ONE*points[off+6])
				mm.set_instance_transform(j,Transform3D(rotation,point))
				mm.set_instance_custom_data(j,Color(0,0,1,0))
			var node:=MultiMeshInstance3D.new()
			node.multimesh=mm
			node.lod_bias=.4 if deco else .75
			node.gi_mode=GeometryInstance3D.GI_MODE_STATIC
			node.visibility_range_end=380 if key in ["broadleaf","pine"] else (clampf(70.*span,34.,112.) if deco else 72.)
			node.visibility_range_end_margin=10
			if lighting.high:
				node.visibility_range_fade_mode=GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
			(details if deco else nature).add_child(node)
	if poses.get_position()!=poses.get_length():
		return false
	if FileAccess.file_exists(folder+"fixtures.json"):
		var records=JSON.parse_string(FileAccess.get_file_as_string(folder+"fixtures.json"))
		if not records is Dictionary:
			return false
		build_fixtures(records,lighting)
	for p in manifest.lights:
		var lamp:=OmniLight3D.new()
		lamp.position=Vector3(p[0],p[1],p[2])
		lamp.light_color=Color("#ffad58")
		lamp.light_energy=3.2
		lamp.omni_range=8.0
		lamp.shadow_enabled=false
		lamp.visible=false
		lamp.distance_fade_enabled=true
		lamp.distance_fade_begin=30
		lamp.distance_fade_length=10
		lamp.distance_fade_shadow=24
		lamps.add_child(lamp)
		lighting.local_lights.append(lamp.position)
	if manifest.water:
		var raw:=FileAccess.get_file_as_bytes(folder+manifest.water.path)
		if raw.size()!=int(manifest.water.quads)*112:
			return false
		var vertices:=raw.to_float32_array()
		for i in range(0,vertices.size(),28):
			var xz:=Vector2i(roundi(vertices[i]*2.),roundi(vertices[i+2]*2.))
			var height:=(vertices[i+1]+vertices[i+8]+vertices[i+15]+vertices[i+22])*.25
			if not columns.has(xz):
				columns[xz]=[]
			columns[xz].append(Vector2(height-vertices[i+3],height))
		var st:=SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		for i in int(manifest.water.quads)*4:
			var p:=i*7
			st.set_uv(Vector2(vertices[p+3],vertices[p+4]))
			st.set_uv2(Vector2(vertices[p+5],vertices[p+6]))
			st.set_normal(Vector3.UP)
			st.add_vertex(Vector3(vertices[p],vertices[p+1],vertices[p+2]))
		for i in int(manifest.water.quads):
			for j in [0,1,2,0,2,3]:
				st.add_index(i*4+j)
		var node:=MeshInstance3D.new()
		if not vertices.is_empty():
			node.mesh=st.commit()
		var shader:=ShaderMaterial.new()
		shader.shader=preload("res://shaders/water.gdshader")
		lighting.bind(shader)
		node.material_override=shader
		node.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		water.add_child(node)
		submerged=MeshInstance3D.new()
		var quad:=QuadMesh.new()
		quad.size=Vector2(2,2)
		submerged.mesh=quad
		var volume:=ShaderMaterial.new()
		volume.shader=preload("res://shaders/submerged.gdshader")
		volume.render_priority=30
		submerged.material_override=volume
		submerged.extra_cull_margin=16384.
		submerged.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		submerged.visible=false
		water.add_child(submerged)
		if manifest.water.has("patch"):
			var patch=preload("res://scripts/liquid_patch.gd").new()
			liquid=patch
			patch.configure(manifest.water.patch,shader)
			patch.changed.connect(lighting.region_changed)
			water.add_child(patch)
	return true


func build_fixtures(records:Dictionary,lighting) -> void:
	for kind:String in records:
		var rows:Array=records[kind]
		var mm:=MultiMesh.new()
		mm.transform_format=MultiMesh.TRANSFORM_3D
		mm.instance_count=rows.size()
		if kind in ["rim","bowl"]:
			var bowl:=CylinderMesh.new()
			bowl.radial_segments=16
			bowl.height=1.
			bowl.bottom_radius=.26 if kind=="bowl" else .5
			mm.mesh=bowl
		elif kind=="ember":
			mm.mesh=SphereMesh.new()
		else:
			mm.mesh=BoxMesh.new()
		for i in rows.size():
			var p:Array=rows[i]
			var axes:=Basis.from_euler(Vector3(p[3],p[4],p[5]))*Basis.from_scale(Vector3(p[6],p[7],p[8]))
			mm.set_instance_transform(i,Transform3D(axes,Vector3(p[0],p[1],p[2])))
		var mat:=ShaderMaterial.new()
		mat.shader=preload("res://shaders/fixture.gdshader")
		mat.set_shader_parameter("flame",kind=="ember")
		mat.set_shader_parameter("finish",Color("#825333") if kind=="wood" else (Color("#968b7a") if kind=="stone" else Color("#6e5a44")))
		mat.set_shader_parameter("metal",0. if kind in ["stone","wood"] else .64)
		lighting.bind(mat)
		materials.append(mat)
		var node:=MultiMeshInstance3D.new()
		node.multimesh=mm
		node.material_override=mat
		if kind=="ember":
			node.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		fixtures.add_child(node)


func waterline(eye:Vector3) -> float:
	if liquid:
		var cell:=Vector3i(((eye-liquid.origin)/liquid.scale_m).floor())
		if liquid.wet.has(cell):
			while liquid.wet.has(cell+Vector3i.UP):
				cell+=Vector3i.UP
			return liquid.origin.y+(cell.y+liquid.wet[cell])*liquid.scale_m
	for level:Vector2 in columns.get(Vector2i(floori(eye.x*2),floori(eye.z*2)),[]):
		if eye.y>=level.x and eye.y<=level.y:
			return level.y
	return -INF


func refresh_lights(eye:Vector3,lighting) -> void:
	if submerged:
		var level:=waterline(eye)
		submerged.visible=level>eye.y
		if submerged.visible:
			var source=lighting.nearby_lighting if lighting.nearby_lighting else lighting
			var scatter:float=lighting.env.ambient_light_energy+lighting.sun.light_energy*.33
			if source.sheltered_at(eye):
				scatter=lighting.inspection.light_energy*.42 if lighting.inspection and lighting.inspection.visible else 0.
			for p:Vector3 in source.local_lights:
				scatter+=pow(maxf(0.,1.-eye.distance_to(p)*.125),2.)
			submerged.material_override.set_shader_parameter("scattering",scatter)
			submerged.material_override.set_shader_parameter("surface_y",level)
			submerged.material_override.set_shader_parameter("immersion",smoothstep(0.,.18,level-eye.y))
	if not lamps.visible or not lamps.get_child_count():
		return
	# Shadowed lights use hysteresis. Admit at most two new shadow maps per frame.
	var ranked:=lamps.get_children()
	for lamp:OmniLight3D in ranked:
		lamp.set_meta("rank",eye.distance_squared_to(lamp.position)*(.75 if lamp.shadow_enabled else 1.))
	ranked.sort_custom(func(a,b):return a.get_meta("rank")<b.get_meta("rank"))
	var left:=2
	for j in ranked.size():
		var lamp:OmniLight3D=ranked[j]
		var enabled:=j<(12 if lighting.high else 6) and eye.distance_squared_to(lamp.position)<1600.
		if enabled and lighting.shadows and not lamp.shadow_enabled:
			enabled=left>0
			left-=int(enabled)
		lamp.shadow_enabled=enabled and lighting.shadows
		lamp.visible=enabled


func display(mode:int,terrain:bool,walls:bool,decorations:bool) -> void:
	details.visible=walls and decorations and mode in [0,1,4,8,9]
	nature.visible=terrain and decorations and mode==1
	water.visible=terrain and mode==1
	lamps.visible=mode==1
	fixtures.visible=walls and decorations and mode in [0,1,4,8,9]
	for mat in materials:
		mat.set_shader_parameter("display",mode)
