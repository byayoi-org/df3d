extends RefCounted

# The main thread captures pose and material parameters. Only packed vertex
# data and copies of the bone transforms go to the skinning worker.
var task := -1
var result := {}
var reduced := {}
var guard := Mutex.new()
var retired := false


func discard() -> void:
	guard.lock()
	retired = true
	result = {}
	reduced = {}
	guard.unlock()


func capture(skeleton: Skeleton3D, near: bool, pose: int, epoch: int) -> void:
	var parts := []
	var matrices := {}
	for child in skeleton.get_children():
		if not child is MeshInstance3D or not child.visible or not child.mesh or not child.mesh.has_meta(&"ray_skin"):
			continue
		var part: Dictionary = child.mesh.get_meta(&"ray_skin")
		var pigment := {}
		if part.has("coat"):
			pigment.coat = child.get_instance_shader_parameter("coat_tint")
		else:
			for name in ["dye","skin_tone","iris","hair","craft"]:
				var value: Variant = child.get_instance_shader_parameter(name)
				if value is Vector4:
					pigment[name] = value
		parts.append([part,pigment])
		if matrices.is_empty():
			var skin: Skin = child.skin
			for index in skin.get_bind_count():
				matrices[index] = skeleton.get_bone_global_pose(skin.get_bind_bone(index))*skin.get_bind_pose(index)
	if parts.is_empty():
		return
	var id := skeleton.get_instance_id()
	retired = false
	task = preload("res://scripts/scene_work.gd").add(deform.bind(parts,matrices,id,near,pose,epoch,reduced),false,"Resident skin")


# Collapse vertices within one model-space cell and one bone pair. Keep
# the original face winding and both weights across elbows and knees.
func reduce_part(part: Dictionary, near: bool, reduction: int, cache: Dictionary) -> Dictionary:
	var key := Vector3i(part.id&0xffffffff,part.id>>32,reduction*2+int(near))
	if cache.has(key):
		return cache[key]
	var bins := {}
	var points := PackedVector3Array()
	var bones := PackedInt32Array()
	var weights := PackedFloat32Array()
	var counts := PackedInt32Array()
	var vertex_map := PackedInt32Array()
	var faces := PackedInt32Array()
	var step := .027 if near else .105
	if part.bones.size() and part.points.size()>8000:
		step = .016 if near else .042
	if part.has("length"):
		step = minf(step,part.length*(.024 if near else .063))
	var paint := PackedColorArray()
	var tags := PackedInt32Array()
	step *= pow(1.45,float(reduction))
	for i in part.points.size():
		var p: Vector3 = part.points[i]
		var a: int = part.bones[4*i]
		var b: int = part.bones[4*i+1]
		var c := Vector3i((p/step).round())
		var kind := roundi(part.tags[i].a*10.) if part.has("tags") else 0
		var cell := Vector4i(c.x,c.y,c.z,a|(b<<12)|(kind<<24))
		var j: int = bins.get(cell,points.size())
		if j==points.size():
			bins[cell] = j
			points.append(Vector3.ZERO)
			bones.append(a)
			bones.append(b)
			weights.append(0.)
			counts.append(0)
			paint.append(Color(0.,0.,0.,0.))
			tags.append(kind)
		if part.has("coat"):
			paint[j] += part.coat[i]
		points[j] += p
		weights[j] += part.weights[4*i+1]
		counts[j] += 1
		vertex_map.append(j)
	for j in points.size():
		paint[j] /= float(counts[j])
		points[j] /= counts[j]
		weights[j] /= counts[j]
	for i in range(0,part.faces.size(),3):
		var a := vertex_map[part.faces[i]]
		var b := vertex_map[part.faces[i+1]]
		var c := vertex_map[part.faces[i+2]]
		if a!=b and b!=c and c!=a:
			faces.append(a)
			faces.append(b)
			faces.append(c)
	if cache.size()>=256:
		cache.erase(cache.keys()[0])
	cache[key] = {"points":points,"bones":bones,"weights":weights,"faces":faces,"paint":paint,"tags":tags}
	return cache[key]


func surface_word(part: Dictionary, i: int, pigment: Dictionary) -> int:
	var first: int = part.faces[i]
	var metal := false
	var tint: Color
	var rough := .84
	if pigment.has("coat"):
		tint = (part.paint[first]+part.paint[part.faces[i+1]]+part.paint[part.faces[i+2]])/3.
		rough = tint.a
		var coat: Vector3 = pigment.coat
		tint *= Color.WHITE.lerp(Color(coat.x,coat.y,coat.z),smoothstep(.64,.83,rough))
	else:
		var shade: Vector4 = pigment.get("dye",Vector4(.46,.46,.46,0.))
		var craft: Vector4 = pigment.get("craft",Vector4.ZERO)
		match part.tags[first]:
			0:
				shade = pigment.get("hair",Vector4.ONE*.5)
				rough = .48
			2,3:
				shade = pigment.get("skin_tone",Vector4.ONE*.5)
				rough = .61
			9:
				shade = pigment.get("iris",Vector4.ONE*.5)
				rough = .18
			_:
				metal = shade.w==5.
				rough = float({-1:.61,2:.93,3:.43,4:.56,5:.31}.get(int(shade.w),.84))
				rough += .04*craft.y-.012*craft.x
		tint = Color(shade.x,shade.y,shade.z)
	tint = tint.srgb_to_linear()
	tint.a = (roundi(clampf(rough,.1,.99)*127.)+(128 if metal else 0))/255.
	return tint.to_abgr32()


func deform(parts: Array, matrices: Dictionary, id: int, near: bool, pose: int, epoch: int, cache: Dictionary) -> void:
	var vertices := PackedVector3Array()
	var indices := PackedInt32Array()
	var colors := PackedInt32Array()
	var bounds := AABB()
	# Reduce the densest surface first. All parts participate, even when a
	# single outer garment by itself exceeds the build limit.
	var selected := []
	var total := 0
	for row in parts:
		var shape := reduce_part(row[0],near,0,cache)
		selected.append([shape,row[1],row[0],0])
		total += shape.faces.size()
	var limit := (8192 if near else 1600)*3
	while total>limit:
		var largest := -1
		var size := 0
		for j in selected.size():
			if selected[j][3]<12 and selected[j][0].faces.size()>size:
				size = selected[j][0].faces.size()
				largest = j
		if largest<0:
			break
		var target: Array = selected[largest]
		target[3] += 1
		var smaller := reduce_part(target[2],near,target[3],cache)
		if not smaller.faces.is_empty() and smaller.faces.size()<size:
			total += smaller.faces.size()-size
			target[0] = smaller
	for row in selected:
		var part: Dictionary = row[0]
		if part.faces.is_empty():
			continue
		var offset := vertices.size()
		for i in part.points.size():
			var p: Vector3 = part.points[i]
			var v: Vector3 = matrices[part.bones[2*i]]*p
			if part.weights[i]>0.:
				v = v.lerp(matrices[part.bones[2*i+1]]*p,part.weights[i])
			bounds = AABB(v,Vector3.ZERO) if vertices.is_empty() else bounds.expand(v)
			vertices.append(v)
		for index in part.faces:
			indices.append(index+offset)
		for i in range(0,part.faces.size(),3):
			colors.append(surface_word(part,i,row[1]))
	var pieces := []
	for first in range(0,colors.size(),8192):
		var stream := indices.slice(first*3,(first+8192)*3)
		var lookup := {}
		var points := PackedVector3Array()
		for i in stream.size():
			var original := stream[i]
			if not lookup.has(original):
				lookup[original] = points.size()
				points.append(vertices[original])
			stream[i] = lookup[original]
		pieces.append({"pose":pose,"vertices":points,"indices":stream,"colors":colors.slice(first,first+8192),"bounds":bounds})
	guard.lock()
	if not retired:
		result = {"id":id,"pose":pose,"epoch":epoch,"pieces":pieces}
	guard.unlock()


func take() -> Dictionary:
	if task<0 or not WorkerThreadPool.is_task_completed(task):
		return {}
	close()
	var done := result
	result = {}
	return done


func close() -> void:
	if task>=0:
		WorkerThreadPool.wait_for_task_completion(task)
		task = -1
