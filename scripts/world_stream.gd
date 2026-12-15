extends RefCounted

const MAX_BYTES := 192*1024*1024
const MAX_PAGES := 96
var root := Node3D.new()
var directory: String
var levels: Array
var active := -1
var target := -1
var task := -1
var ticket := 0
var staging := {}
var resident := {}
var queue := []
var job := {}
var result := []
var failed := false
var uploads := []
var latencies := []
var peak := 0
var swaps := 0
var replacements := 0
var variants := {}
var desired := {}
var near_count := 0
var far_count := 0
var retiring := []
var blending := []
const FADE_FRAMES := 6
var transitions := 0
var fallback_frames := 0
var regional := true
var cut := []
var pending_cut := []
var kept := {}
var repartition := false
var parent_count := 0
var partitions := 0
var inherited := 0
var donor: RefCounted
var donor_signatures := {}
var collision := false
var terrain: ShaderMaterial
var walls: ShaderMaterial
var show_terrain := true
var show_walls := true
signal swapped(box:AABB)


func start(path:String, data:Array, surface:ShaderMaterial) -> void:
	directory=path
	levels=data
	terrain=surface
	walls=surface.duplicate(false)
	walls.set_shader_parameter("building",true)


func close() -> void:
	if task>=0:
		WorkerThreadPool.wait_for_task_completion(task)
		task=-1


func read_page(page:Dictionary) -> void:
	result=[]
	var file := FileAccess.open(directory+page.path,FileAccess.READ)
	if not file or file.get_length()!=int(page.bytes):
		return
	var meshes := []
	for kind in 2:
		var n := file.get_32()
		var length := file.get_32()
		var arrays := []
		meshes.append(arrays)
		if n==0 and length==0:
			continue
		if not n or not length or length%3 or file.get_position()+n*(28 if kind else 60)+length*4>file.get_length():
			return
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX]=file.get_buffer(n*12).to_vector3_array()
		arrays[Mesh.ARRAY_NORMAL]=file.get_buffer(n*12).to_vector3_array()
		arrays[Mesh.ARRAY_CUSTOM0]=file.get_buffer(n*4)
		if kind==0:
			for i in range(1,4):
				arrays[Mesh.ARRAY_CUSTOM0+i]=file.get_buffer(n*4)
			var weights := file.get_buffer(n*4)
			var color := PackedColorArray()
			color.resize(n)
			for i in n:
				color[i]=Color8(weights[4*i],weights[4*i+1],weights[4*i+2],weights[4*i+3])
			arrays[Mesh.ARRAY_COLOR]=color
			arrays[Mesh.ARRAY_TEX_UV]=file.get_buffer(n*8).to_vector2_array()
			arrays[Mesh.ARRAY_TEX_UV2]=file.get_buffer(n*8).to_vector2_array()
		var index := file.get_buffer(length*4).to_int32_array()
		for id in index:
			if id<0 or id>=n:
				return
		arrays[Mesh.ARRAY_INDEX]=index
	if file.get_position()==file.get_length():
		result=meshes


func fade_group(group:Node3D, entering:bool) -> void:
	var pair := [terrain.duplicate(false),walls.duplicate(false)]
	for node in group.get_children():
		node.material_override=pair[int(node.name=="Building")]
	for mat:ShaderMaterial in pair:
		mat.set_shader_parameter("transition_out",not entering)
		mat.set_shader_parameter("transition",0.0)
	blending.append({"group":group,"pair":pair,"age":0,"entering":entering})
	if not entering:
		retiring.append(group)
		transitions+=1


func fade_tick() -> void:
	for i in range(blending.size()-1,-1,-1):
		var change:Dictionary=blending[i]
		change.age+=1
		if change.age>=FADE_FRAMES:
			if change.entering:
				for child in change.group.get_children():
					child.material_override=walls if child.name=="Building" else terrain
			else:
				retiring.erase(change.group)
				change.group.visible=false
				change.group.queue_free()
			blending.remove_at(i)
		else:
			for mat:ShaderMaterial in change.pair:
				mat.set_shader_parameter("transition",float(change.age)/FADE_FRAMES)


func bounds_of(group:Node3D) -> AABB:
	var result:=AABB()
	var first:=true
	for node in group.get_children():
		var b:AABB=node.get_aabb()
		result=b if first else result.merge(b)
		first=false
	return result.grow(.25)


func upload(page:Dictionary) -> void:
	var begin := Time.get_ticks_usec()
	var group := Node3D.new()
	for kind in 2:
		if result[kind].is_empty():
			continue
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,result[kind])
		mesh.surface_set_material(0,walls if kind else terrain)
		var node := MeshInstance3D.new()
		node.name = "Building" if kind else "Terrain"
		node.mesh=mesh
		node.gi_mode=GeometryInstance3D.GI_MODE_STATIC
		node.extra_cull_margin=.25
		if collision:
			var body:=StaticBody3D.new()
			body.collision_layer=0
			var shape:=CollisionShape3D.new()
			shape.shape=mesh.create_trimesh_shape()
			body.add_child(shape)
			node.add_child(body)
		group.add_child(node)
		node.visible=show_walls if kind else show_terrain
	group.visible=false
	root.add_child(group)
	if active==target and not repartition:
		if desired.get(page.base)!=page.path:
			group.queue_free()
			return
		var old:Node3D=resident[page.base]
		fade_group(old,false)
		fade_group(group,true)
		resident[page.base]=group
		variants[page.base]=page.path
		group.visible=true
		if collision:
			physics(old,false)
			physics(group,true)
		replacements+=1
		swapped.emit(bounds_of(group).merge(bounds_of(old)))
	else:
		staging[page.path]=group
	uploads.append((Time.get_ticks_usec()-begin)*.001)
	peak=maxi(peak,staging.size()+resident.size()+retiring.size())


func physics(group:Node3D,enabled:bool) -> void:
	for model in group.get_children():
		for body in model.get_children():
			body.collision_layer=1 if enabled else 0


func filter(a:bool,b:bool) -> void:
	show_terrain=a
	show_walls=b
	for group in root.get_children():
		for node in group.get_children():
			node.visible=b if node.name=="Building" else a


func prioritize_detail(eye:Vector3, pixels:float) -> void:
	queue.clear()
	desired.clear()
	var budget := MAX_BYTES
	var candidates := []
	far_count=0
	for page in cut:
		budget-=int(page.bytes)
		desired[page.path]=page.path
		if not page.has("near") and not page.has("far"):
			continue
		var p := Vector3(page.center[0],page.center[1],page.center[2])
		var distance := maxf(.1,eye.distance_to(p)-float(page.radius))
		var error:float=pixels*levels[active].spacing/distance
		page.priority=distance
		if regional and page.has("far") and pixels>0 and error<(2.8 if variants.get(page.path)==page.far.path else 2.1):
			desired[page.path]=page.far.path
			budget+=int(page.bytes)-int(page.far.bytes)
			far_count+=1
		elif page.has("near") and error>(5.0 if variants.get(page.path)==page.near.path else 7.0):
			candidates.append({"error":error,"page":page})
	candidates.sort_custom(func(a,b):return a.error>b.error)
	near_count=0
	for item in candidates:
		var page:Dictionary=item.page
		var cost:=int(page.near.bytes)-int(page.bytes)
		if cost>budget or near_count>=12:
			continue
		desired[page.path]=page.near.path
		budget-=cost
		near_count+=1
	for page in cut:
		var variant:String=desired[page.path]
		if variants.get(page.path)==variant or (task>=0 and job.page.path==variant):
			continue
		var entry:Dictionary=page
		if variant!=page.path:
			entry=page.near if page.has("near") and variant==page.near.path else page.far
		queue.append({"path":variant,"base":page.path,"bytes":entry.bytes,"priority":page.priority})
	queue.sort_custom(func(a,b):return a.priority>b.priority)


func inherit_from(other) -> void:
	donor=other
	if other.active>=0:
		for page in other.cut:
			if page.has("signature"):
				donor_signatures[page.path]=page.signature


func select_cut(lod:int,eye:Vector3,pixels:float) -> Array:
	var level:Dictionary=levels[lod]
	if lod!=0 or not regional or not level.has("parents") or pixels<=0:
		return level.pages
	var lookup:={}
	for page in level.pages:
		lookup[page.path]=page
	var parents:Array=level.parents.duplicate()
	var slots:=MAX_PAGES-parents.size()
	var available:=MAX_BYTES
	for group in parents:
		available-=int(group.bytes)
		var c:=Vector3(group.center[0],group.center[1],group.center[2])
		group.error=pixels*level.spacing/maxf(.1,eye.distance_to(c)-float(group.radius))
	parents.sort_custom(func(a,b):return a.error>b.error)
	var chosen:=[]
	for group in parents:
		var cost:=-int(group.bytes)
		for path in group.children:
			cost+=int(lookup[path].bytes)
		var threshold:=1.9 if resident.has(group.path) else 1.45
		if group.error>threshold and slots>=group.children.size()-1 and cost<=available:
			slots-=group.children.size()-1
			available-=cost
			for path in group.children:
				chosen.append(lookup[path])
		else:
			chosen.append(group)
	return chosen


func request(lod:int, eye:Vector3, pixels:=0.0) -> void:
	if levels.is_empty():
		return
	lod=clampi(lod,0,levels.size()-1)
	if target==lod and (active!=lod or repartition):
		return
	var chosen:=select_cut(lod,eye,pixels)
	while lod<levels.size()-1:
		var bytes := 0
		for page in chosen:
			bytes+=int(page.bytes)
		if chosen.size()<=MAX_PAGES and bytes<=MAX_BYTES:
			break
		lod+=1
		chosen=select_cut(lod,eye,pixels)
	if target==lod and (active!=lod or repartition):
		return
	if active==lod and target==lod:
		if lod!=0:
			return
		if chosen.size()==resident.size() and chosen.all(func(p):return resident.has(p.path)):
			if blending.is_empty():
				prioritize_detail(eye,pixels)
			return
		if not blending.is_empty():
			return
	ticket+=1
	near_count=0
	far_count=0
	target=lod
	repartition=active==target
	pending_cut=chosen
	kept.clear()
	for node in staging.values():
		node.queue_free()
	staging.clear()
	queue.clear()
	for page in chosen:
		if repartition and resident.has(page.path):
			kept[page.path]=resident[page.path]
			continue
		if donor and donor.active==lod and donor.resident.has(page.path) and page.has("signature") and donor_signatures.get(page.path)==page.signature and donor.variants.get(page.path)==page.path:
			var group:Node3D=donor.resident[page.path].duplicate(0)
			for child in group.get_children():
				child.material_override=walls if child.name=="Building" else terrain
			group.visible=false
			if collision:
				physics(group,false)
			root.add_child(group)
			staging[page.path]=group
			inherited+=1
			continue
		var center := Vector3(page.center[0],page.center[1],page.center[2])
		page.priority=eye.distance_squared_to(center)
		queue.append(page)
	donor=null
	queue.sort_custom(func(a,b): return a.priority>b.priority)


func tick() -> void:
	if failed:
		return
	fade_tick()
	if active>=0 and (active!=target or repartition):
		fallback_frames+=1
	if task>=0:
		if not WorkerThreadPool.is_task_completed(task):
			return
		close()
		if job.version==ticket:
			if result.size()!=2:
				push_error("Invalid world page "+job.page.path)
				failed=true
				return
			latencies.append((Time.get_ticks_usec()-int(job.start))*.001)
			upload(job.page)
		result=[]
	if not queue.is_empty():
		var page: Dictionary = queue.pop_back()
		job={"page":page,"version":ticket,"start":Time.get_ticks_usec()}
		task=WorkerThreadPool.add_task(read_page.bind(page))
	elif (active!=target or repartition) and blending.is_empty():
		var blend:=active>=0
		var changed:=AABB()
		for key in resident:
			if kept.has(key):
				continue
			var node:Node3D=resident[key]
			var box:=bounds_of(node)
			changed=changed.merge(box) if changed.has_volume() else box
			fade_group(node,false)
			if collision:
				physics(node,false)
			variants.erase(key)
		for key in staging:
			variants[key]=key
		swaps+=1
		partitions+=int(repartition)
		repartition=false
		resident=staging
		staging={}
		resident.merge(kept)
		active=target
		cut=pending_cut
		parent_count=0
		for page in cut:
			parent_count+=int(page.has("children"))
		walls.set_shader_parameter("spacing",levels[active].spacing)
		for key in resident:
			if kept.has(key):
				continue
			var node:Node3D=resident[key]
			node.visible=true
			if collision and root.visible:
				physics(node,true)
			if blend:
				fade_group(node,true)
		kept.clear()
		swapped.emit(changed)
