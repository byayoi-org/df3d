extends RefCounted

# A patch covers the same 8 x 8 cells as its surface. The low pass travels
# with the mesh. Only visible patches need a separately addressable mip chain.
const SIDE := 64
const SLOTS := 64
const BYTES := int((SIDE*SIDE*4-1)/3.)*4
var texture: Texture2DArray
var owners := {}
var waiting := {}
var free := []
var last := Vector3.INF
var retry := 0
var dirty := false


# Integrate the ornamental mesh projected onto its support, before any
# LOD reduction. The stamp stores linear premultiplied albedo and coverage.
static func footprint(plant) -> Vector4:
	var area := 0.
	var pigment := Vector3.ZERO
	var faces: PackedInt32Array = plant.near
	var points: PackedVector3Array = plant.points
	var color: PackedByteArray = plant.colors
	for i in range(0,faces.size(),3):
		var a := points[faces[i]]
		var b := points[faces[i+1]]
		var c := points[faces[i+2]]
		var weight := .5*absf((b-a).cross(c-a).y)
		var start := faces[i+1]*4
		if absf(float(color[start+3])/255.-.33)<.02:
			weight *= .76
		pigment += Vector3(color[start],color[start+1],color[start+2])*(weight/255.)
		area += weight
	pigment /= maxf(.000001,area)
	return Vector4(pigment.x,pigment.y,pigment.z,area)


static func bake(buffers: Dictionary, profiles: Dictionary, origin: Vector2) -> Image:
	if buffers.is_empty():
		return null
	var image := Image.create_empty(SIDE,SIDE,false,Image.FORMAT_RGBA8)
	image.fill(Color(0,0,0,0))
	for kind in buffers:
		if not profiles.has(kind):
			continue
		var shape: Vector4 = profiles[kind]
		var stream: PackedFloat32Array = buffers[kind]
		for i in range(0,stream.size(),16):
			var p := (Vector2(stream[i+3],stream[i+11])-origin)*(SIDE/8.)
			var area := absf(stream[i]*stream[i+10]-stream[i+2]*stream[i+8])*shape.w*SIDE*SIDE/64.
			var warm := stream[i+13]*.01
			var c := Vector3(shape.x*(.86+.28*warm),shape.y,shape.z*(1.12-.29*warm))
			c = c.lerp(Vector3(1.21,1.02,.65)*c.y,stream[i+12]*.01)*stream[i+14]
			var paint := Color(c.x,c.y,c.z).srgb_to_linear()
			var radius := clampf(sqrt(area*.9),1.,4.)
			var strength := area/(radius*radius*PI*.5)
			for y in range(maxi(0,floori(p.y-radius)),mini(SIDE,ceili(p.y+radius))):
				for x in range(maxi(0,floori(p.x-radius)),mini(SIDE,ceili(p.x+radius))):
					var w := 1.-Vector2(x+.5,y+.5).distance_squared_to(p)/(radius*radius)
					if w<=0.:
						continue
					var alpha := 1.-exp(-strength*w)
					image.set_pixel(x,y,image.get_pixel(x,y)*(1.-alpha)+paint*alpha)
	image.generate_mipmaps()
	return image


static func mean(image: Image, vertices: PackedVector3Array) -> PackedByteArray:
	var pixels := image.get_data()
	var start := image.get_mipmap_offset(3)
	var colors := PackedByteArray()
	colors.resize(vertices.size()*4)
	for i in vertices.size():
		var p := vertices[i]
		var x := clampi(floori(p.x),0,7)
		var y := clampi(floori(p.z),0,7)
		colors.encode_u32(i*4,pixels.decode_u32(start+(x+8*y)*4))
	return colors


static func bind(detail: Node3D, slot: int) -> void:
	# The low bit tells the surface if live clumps are already on screen.
	var live := detail.get_parent().has_node("Dressing")
	var mode := 2+int(live) if slot<0 else 4+2*slot+int(live)
	for draw in detail.get_children():
		draw.set_instance_shader_parameter(&"ground_mode",mode)


func retain(detail: Node3D, image: Image) -> void:
	if image==null:
		return
	waiting[detail] = image
	bind(detail,-1)
	detail.tree_exiting.connect(release.bind(detail),CONNECT_ONE_SHOT)
	detail.visibility_changed.connect(mark)
	dirty = true


func mark() -> void:
	dirty = true


func release(detail: Node3D) -> void:
	waiting.erase(detail)
	if owners.has(detail):
		free.append(owners[detail])
		owners.erase(detail)
	dirty = true


func refresh(part: Node3D) -> void:
	var detail := part.get_node_or_null("Detail") as Node3D
	if detail and waiting.has(detail):
		bind(detail,owners.get(detail,-1))


func clear(material: ShaderMaterial) -> void:
	if texture:
		material.set_shader_parameter("ground_patches",null)
	texture = null
	free.clear()
	owners.clear()
	waiting.clear()
	last = Vector3.INF


func update(terrain, camera: Camera3D, focus: Vector3) -> void:
	var budget = terrain.budget
	var material: ShaderMaterial = terrain.surface.material
	var eye := camera.global_position
	var lens: float = absf(camera.get_camera_projection().y.y)*budget.reference_height*.5
	var view := Vector4(eye.x,eye.y,eye.z,-lens if camera.projection==Camera3D.PROJECTION_ORTHOGONAL else lens)
	terrain.vegetation.material.set_shader_parameter("ground_view",view)
	material.set_shader_parameter("ground_view",view)
	if budget.pressure or waiting.is_empty():
		if texture:
			for detail in owners:
				bind(detail,-1)
			texture = null
			owners.clear()
			free.clear()
			material.set_shader_parameter("ground_patches",null)
			dirty = true
		return
	var point := focus if view.w<0. else eye
	var now := Time.get_ticks_msec()
	if now<retry or (not dirty and last.distance_squared_to(point)<4.):
		return
	retry = now+100
	last = point
	dirty = false
	var candidates := []
	for detail: Node3D in waiting:
		if detail.get_meta(&"merged",false) or not detail.is_visible_in_tree():
			continue
		var distance := (detail.position+Vector3(4,0,4)).distance_to(point)
		if distance>54. or (view.w<0. and lens<5.):
			continue
		candidates.append([distance,detail])
	candidates.sort_custom(func(a,b): return a[0]<b[0])
	var keep := {}
	for i in mini(SLOTS,candidates.size()):
		keep[candidates[i][1]] = true
	for detail in owners.keys():
		if keep.has(detail):
			continue
		bind(detail,-1)
		free.append(owners[detail])
		owners.erase(detail)
	if keep.is_empty():
		return
	if not texture:
		if not budget.reserve(BYTES*SLOTS,BYTES*SLOTS,2):
			dirty = true
			return
		var blank := Image.create_empty(SIDE,SIDE,true,Image.FORMAT_RGBA8)
		var layers: Array[Image] = []
		layers.resize(SLOTS)
		layers.fill(blank)
		texture = Texture2DArray.new()
		if texture.create_from_images(layers)!=OK:
			texture = null
			dirty = true
			return
		free = range(SLOTS)
		material.set_shader_parameter("ground_patches",texture)
	var count := 0
	for detail in keep:
		if owners.has(detail):
			continue
		if count==8 or not budget.reserve(BYTES,0,2):
			dirty = true
			break
		var slot: int = free.pop_back()
		owners[detail] = slot
		texture.update_layer(waiting[detail],slot)
		bind(detail,slot)
		count += 1
