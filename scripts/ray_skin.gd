extends RefCounted

# The main thread captures pose and material parameters. Only packed vertex
# data and copies of the bone transforms go to the skinning worker.
var task := -1
var result := {}
var reduced := {}


func capture(skeleton: Skeleton3D, near: bool, pose: int, epoch: int) -> void:
	var parts := []
	var matrices := {}
	for child in skeleton.get_children():
		if not child is MeshInstance3D or not child.visible or not child.mesh or not child.mesh.has_meta(&"ray_skin"):
			continue
		var part: Dictionary = child.mesh.get_meta(&"ray_skin")
		var dye: Variant = child.get_instance_shader_parameter("dye")
		if dye==null:
			dye = child.get_instance_shader_parameter("skin_tone")
		var color := Color(.38,.25,.16)
		if dye is Vector4:
			color = Color(dye.x,dye.y,dye.z)
		parts.append([part,color.srgb_to_linear().to_abgr32()])
		if matrices.is_empty():
			var skin: Skin = child.skin
			for index in skin.get_bind_count():
				matrices[index] = skeleton.get_bone_global_pose(skin.get_bind_bone(index))*skin.get_bind_pose(index)
	if parts.is_empty():
		return
	var id := skeleton.get_instance_id()
	task = WorkerThreadPool.add_task(deform.bind(parts,matrices,id,near,pose,epoch),false,"Resident skin")


# Collapse vertices within one model-space cell and one bone pair. Keep
# the original face winding and both weights across elbows and knees.
func reduce_part(part: Dictionary, near: bool) -> Dictionary:
	var key: int = part.id*2+int(near)
	if reduced.has(key):
		return reduced[key]
	var bins := {}
	var points := PackedVector3Array()
	var bones := PackedInt32Array()
	var weights := PackedFloat32Array()
	var counts := PackedInt32Array()
	var remap := PackedInt32Array()
	var faces := PackedInt32Array()
	var step := .049 if near else .119
	for i in part.points.size():
		var p: Vector3 = part.points[i]
		var a: int = part.bones[4*i]
		var b: int = part.bones[4*i+1]
		var c := Vector3i((p/step).round())
		var cell := Vector4i(c.x,c.y,c.z,a|(b<<16))
		var j: int = bins.get(cell,points.size())
		if j==points.size():
			bins[cell] = j
			points.append(Vector3.ZERO)
			bones.append(a)
			bones.append(b)
			weights.append(0.)
			counts.append(0)
		points[j] += p
		weights[j] += part.weights[4*i+1]
		counts[j] += 1
		remap.append(j)
	for j in points.size():
		points[j] /= counts[j]
		weights[j] /= counts[j]
	for i in range(0,part.faces.size(),3):
		var a := remap[part.faces[i]]
		var b := remap[part.faces[i+1]]
		var c := remap[part.faces[i+2]]
		if a!=b and b!=c and c!=a:
			faces.append(a)
			faces.append(b)
			faces.append(c)
	if reduced.size()>=256:
		reduced.erase(reduced.keys()[0])
	reduced[key] = {"points":points,"bones":bones,"weights":weights,"faces":faces}
	return reduced[key]


func deform(parts: Array, matrices: Dictionary, id: int, near: bool, pose: int, epoch: int) -> void:
	var vertices := PackedVector3Array()
	var indices := PackedInt32Array()
	var colors := PackedInt32Array()
	var bounds := AABB()
	for row in parts:
		var part := reduce_part(row[0],near)
		if indices.size()+part.faces.size()>16384*3:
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
		for i in part.faces.size()/3:
			colors.append(row[1])
	result = {"id":id,"pose":pose,"epoch":epoch,"vertices":vertices,"indices":indices,"colors":colors,"bounds":bounds}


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
