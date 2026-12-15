extends RefCounted

# Geometry in millimetres, in the resident rig's model space.
const HEAD := 12
const CHEST := 11
const HIP := 1
# Vertex RGB is sRGB paint. Alpha indexes the finishes in resident_trim.gdshader.
const HAIR := Color(1,1,1,0)
const CLOTH := Color(1,1,1,.1)
const SKIN := Color(1,1,1,.2)
const FACE := Color(1,1,1,.3)
const SEAM := Color(1,1,1,.4)
const SOLE := Color(1,1,1,.5)
const LINING := Color(1,1,1,.6)

var tool := SurfaceTool.new()
var count := 0
var joint := HEAD
var second := -1
var blend := 0.0
var fit := 0


static func shoulder(side: int) -> int:
	return 13 if side<0 else 31


static func digit(side: int, finger: int, segment: int) -> Vector3:
	var length: float = [62,75,83,76,61][finger]
	var t: float = [0.,.45,.78,1.][segment]
	if finger==0:
		return Vector3(side*(529.+t*18.),1004.-t*50.,-43.+t*31.)
	return Vector3(side*(567.+t*length*.53),980.-t*length*.84,-76.+(2.5-finger)*23.+t*5.)


func begin(bone: int) -> void:
	count = 0
	joint = bone
	second = -1
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)


# Preserve the dominant bones and the face/cloth/hair partition in each
# reduction. All index ranges address the same skinned vertices and UVs.
func simplify(arrays: Array, step: float) -> PackedInt32Array:
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var joints: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
	var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
	var paint: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
	var source: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var slots := {}
	var keys: Array[Vector4i] = []
	var errors := {}
	for i in vertices.size():
		var region := roundi(paint[i].a*10.)
		var scale := step*(.62 if region==3 else 1.)
		var bin := (vertices[i]/scale).round()
		var pair := joints[4*i]+64*joints[4*i+1]+4096*region+65536*roundi(weights[4*i+1]*4.)
		var cell := Vector4i(bin.x,bin.y,bin.z,pair)
		var err := vertices[i].distance_squared_to(bin*scale)
		if err<errors.get(cell,INF):
			slots[cell] = i
			errors[cell] = err
		keys.append(cell)
	var faces := PackedInt32Array()
	for i in range(0,source.size(),3):
		var a: int = slots[keys[source[i]]]
		var b: int = slots[keys[source[i+1]]]
		var c: int = slots[keys[source[i+2]]]
		if a!=b and a!=c and b!=c:
			faces.append(a)
			faces.append(b)
			faces.append(c)
	return faces


func finish(key: String, material: ShaderMaterial) -> ArrayMesh:
	tool.generate_normals()
	var arrays := tool.commit_to_arrays()
	var mesh := ArrayMesh.new()
	var lods := {}
	var previous: int = arrays[Mesh.ARRAY_INDEX].size()
	if previous>600:
		for step: float in [.014,.039]:
			var reduced := simplify(arrays,step)
			if reduced.size()>=36 and reduced.size()<previous*.92:
				lods[step*(.7 if key=="face" else 1.)] = reduced
				previous = reduced.size()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays,[],lods)
	mesh.surface_set_material(0,material)
	mesh.resource_name = key
	if key=="face" or "|" in key:
		# Keep only the inputs needed to deform the same garment for a ray.
		mesh.set_meta(&"ray_skin",{"id":mesh.get_instance_id(),"points":arrays[Mesh.ARRAY_VERTEX],
			"bones":arrays[Mesh.ARRAY_BONES],"weights":arrays[Mesh.ARRAY_WEIGHTS],"faces":arrays[Mesh.ARRAY_INDEX]})
	return mesh


func vertex(p: Vector3, paint: Color, u: float, v: float, stride: int) -> void:
	tool.set_color(paint)
	tool.set_uv(Vector2(u,v))
	# Face coordinates stay attached to the sculpt under skinning.
	tool.set_uv2(Vector2(p.x,p.y-1680) * .01)
	var weight := blend if second >= 0 else 0.0
	tool.set_bones(PackedInt32Array([joint,maxi(second,0),0,0]))
	tool.set_weights(PackedFloat32Array([1.0-weight,weight,0,0]))
	tool.add_vertex(p * .001)
	if stride > 0 and u > 0 and v > 0:
		for i in [count-stride-1, count-1, count, count-stride-1, count, count-stride]:
			tool.add_index(i)
	count += 1


# Finish a section at a single pole, with the winding of the adjacent strip.
func close_ring(first: int, sides: int, tip: Vector3, paint: Color, top: bool) -> void:
	var pole := count
	vertex(tip,paint,.5,float(top),0)
	for i in sides:
		tool.add_index(pole)
		tool.add_index(first+i+int(top))
		tool.add_index(first+i+int(not top))


# Horizontal sections, bottom to top. Each carries height, X and Z radii, Z centre,
# optional X centre and optional drop at the front.
func loft(rows: Array, paint: Color, arc := PI, sides := 32, folds := 0.0) -> void:
	for j in rows.size():
		var row: Array = rows[j]
		var v := float(j) / (rows.size()-1)
		for i in sides+1:
			var u := float(i) / sides
			var a := lerpf(-arc, arc, u)
			var r := 1.0 + folds*(.78*cos(a*12.0+.42*v)+.18*cos(a*24.-.18*v)+.21*sin(a*7.+.8*v))
			var x: float = sin(a)*row[1]*r + (row[4] if row.size() > 4 else 0)
			var y: float = row[0] - (row[5]*pow(maxf(0,cos(a)),3) if row.size() > 5 else 0)
			vertex(Vector3(x, y, row[3]+cos(a)*row[2]*r), paint, u, v, sides+1)


# Transport a local frame along a curved sweep. Flattened sweeps give locks
# a broad highlight and a sharp taper when viewed in profile.
func cord(path: Array, paint: Color, sides := 8, depth := 1.0) -> void:
	var axis := Vector3.BACK
	for j in path.size():
		var p: Vector4 = path[j]
		var d: Vector4 = path[mini(j+1,path.size()-1)] - path[maxi(0,j-1)]
		var along := Vector3(d.x,d.y,d.z).normalized()
		if absf(along.dot(axis)) > .98:
			axis = Vector3.RIGHT
		var across := along.cross(axis).normalized()
		axis = across.cross(along)
		var v := float(j)/(path.size()-1)
		if second >= 0:
			blend = smoothstep(.35,.7,v)
		if p.w == 0.0 and j == path.size()-1:
			close_ring(count-sides-1,sides,Vector3(p.x,p.y,p.z),paint,true)
			return
		for i in sides+1:
			var u := float(i)/sides
			var offset := axis*cos(TAU*u)*depth + across*sin(TAU*u)
			vertex(Vector3(p.x,p.y,p.z) + p.w*offset, paint, u, v, sides+1)


func bead(p: Vector3, size: Vector3, paint: Color, sides := 10) -> void:
	var rows := []
	for a in [-1.56,-.94,-.44,0,.44,.94,1.56]:
		rows.append([p.y+sin(a)*size.y,cos(a)*size.x,cos(a)*size.z,p.z,p.x])
	loft(rows,paint,PI,sides)


func plait(start: Vector3, end: Vector3, radius: float) -> void:
	for n in 3:
		var path := []
		for i in 25:
			var t := i/24.0
			var a := TAU*(t*2.0+n/3.0)
			var p := start.lerp(end,t)
			var size := radius*(1.0-.3*t)
			p.x += size*.59*sin(a)
			p.z += size*.32*sin(2*a)
			path.append(Vector4(p.x,p.y,p.z,size*.59))
		cord(path, HAIR, 6)
	var x := end.x
	var y := end.y
	var z := end.z
	var r := radius*.94
	loft([[y-r*2.4,1,1,z+5,x],[y-r,r*.94,r*.84,z+5,x],[y,r*.62,r*.6,z,x]],HAIR,PI,12)
