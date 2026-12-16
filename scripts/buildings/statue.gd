extends "res://scripts/buildings/statue_figure.gd"

const Animals = preload("res://scripts/animals.gd")
const PEOPLE := ["DWARF","HUMAN","ELF","GOBLIN","KOBOLD","GIANT","CYCLOPS","TROLL","OGRE","MINOTAUR"]
const MAX_SUBJECTS := 6
var art: Dictionary
var quality: int
var subjects_geometry := {}


func _init(design: Dictionary) -> void:
	super()
	art = design.get("image",{})
	quality = design.get("quality",0)
	for e: Dictionary in art.get("elements",[]):
		if e.kind==0 and not is_person(e) and e.token and e.token not in ["MUSSEL","OYSTER"]:
			var model := Animals.model_for(e.token)
			if model.is_empty():
				continue
			var resource: ArrayMesh = load("res://models/animals/"+model+".res")
			subjects_geometry[e.token] = [resource.surface_get_arrays(0),resource.get_aabb()]


func carve() -> Dictionary:
	var streams := []
	var shapes := PackedByteArray()
	var bytes := 0
	var prior := 2147483647
	for step in [0,1,2,3,5]:
		tool = SurfaceTool.new()
		tool.begin(Mesh.PRIMITIVE_TRIANGLES)
		tool.set_custom_format(0,SurfaceTool.CUSTOM_RGBA8_UNORM)
		count = 0
		level = step
		distant = step>=3
		pose = Transform3D.IDENTITY
		draw("statue")
		var data := tool.commit_to_arrays()
		var faces: int = data[Mesh.ARRAY_INDEX].size()
		if step and faces>prior*.70:
			continue
		prior = faces
		bytes += data[Mesh.ARRAY_VERTEX].size()*44+faces*4
		streams.append(data)
		shapes.append_array(PackedInt32Array([data[Mesh.ARRAY_VERTEX].size(),faces]).to_byte_array())
		shapes.append_array(data[Mesh.ARRAY_VERTEX].to_byte_array())
		shapes.append_array(data[Mesh.ARRAY_INDEX].to_byte_array())
	var distances: PackedByteArray = ClassDB.class_call_static(&"FortressScene",&"sculpture_error",shapes)
	return {"bytes":bytes,"streams":streams,"errors":distances.to_float32_array()}


func plinth(width: float, depth: float) -> void:
	box(Y*1.7,Vector3(width+4,3.4,depth+4),DARK,1.15)
	box(Y*3.7,Vector3(width+1,1.5,depth+1),TRIM,.48)
	box(Y*7,Vector3(width-4,6,depth-4),BODY,1.1)
	box(Y*10.4,Vector3(width,1.8,depth),DARK,.55)
	box(Y*12,Vector3(width+2,2.4,depth+2),TRIM,.75)
	if distant:
		return
	for side in 4:
		pose = Transform3D(Basis(Y,side*PI*.5),Vector3.ZERO)
		var edge := ((depth if side%2==0 else width)-4)*.5
		var run := ((width if side%2==0 else depth)-10)*.5
		var p := Vector3(0,7,edge)
		box(p,Vector3(run*2,3.7,.5),DARK,.16)
		var n := 2+quality
		for i in range(-n,n+1):
			var point := p + X*i*(run-2)/n
			box(point+Z*.32,Vector3(2.6,2.6,.65),TRIM,.14,Basis(Z,PI*.25))
			if quality >= 3:
				stud(point+Z*.6,.76,BODY)
	pose = Transform3D.IDENTITY


func draw(_kind: String) -> bool:
	var subjects := []
	var focus := -1
	var actions := {}
	var elements: Array = art.get("elements",[])
	for link: Vector3i in art.get("relations",[]):
		if link.x < 0 or link.x >= elements.size() or link.y >= elements.size():
			continue
		actions[link.x] = link.z
		if link.z == 1 and link.y >= 0: # SurroundedBy
			focus = link.x
		if elements.size()==2 and link.y>=0 and link.y!=link.x and is_person(elements[link.x]):
			if pair(elements[link.x],elements[link.y],link.z):
				pose = Transform3D.IDENTITY
				return true
	for i in mini(elements.size(),MAX_SUBJECTS):
		var e: Dictionary = elements[i]
		# A negative count is an unspecified plural. Reserve room for other
		# subjects before filling in repetitions of the same element.
		var reserved := mini(elements.size(),MAX_SUBJECTS)-i-1
		var slots := MAX_SUBJECTS-subjects.size()-reserved
		var copies := (4 if focus >= 0 and i != focus else 2) if e.count < 0 else int(e.count)
		for j in clampi(copies,1,slots):
			var part := [e,actions.get(i,-1),j]
			if i == focus and j == 0:
				subjects.push_front(part)
			else:
				subjects.append(part)
	var n := subjects.size()
	var broad := n>1 or (n==1 and not is_person(subjects[0][0]))
	plinth(68 if broad else 49,60 if broad else 41)
	for i in n:
		var part: Array = subjects[i]
		var offset := Vector3.ZERO
		var turn := 0.0
		var size := .58
		if focus >= 0 and n>1:
			if i==0:
				size = .54
			else:
				var a := TAU*(i-1)/(n-1)+PI*.25
				offset = Vector3(24*sin(a),0,20*cos(a))
				turn = atan2(-offset.x,-offset.z)
				size = .28
		elif n>1:
			var cols := mini(n,3)
			var row := floori(float(i)/cols)
			var row_size := mini(cols,n-row*cols)
			offset.x = (i%cols-(row_size-1)*.5)*61./cols
			offset.z = (row-.5)*27 if n>3 else (-3. if i%2 else 3.)
			size = minf(.54,1.02/cols)
			if n>3:
				size *= .78 if row else .9
			turn = -.025*offset.x
		var e: Dictionary = part[0]
		if n==1 and e.kind==0 and not is_person(e):
			turn = .68
		elif n>1 and e.kind!=0:
			size *= .67
		pose = Transform3D(Basis(Y,turn).scaled(Vector3.ONE*size),offset+Y*13.1)
		subject(part[0],part[1],part[2])
	pose = Transform3D.IDENTITY
	return true


func is_person(e: Dictionary) -> bool:
	return e.kind==0 and (e.token in PEOPLE or "AMMONITE_MAN" in e.token)


func pair(actor: Dictionary, target: Dictionary, verb: int) -> bool:
	if verb==8 and target.kind==0 and target.count==1 and Animals.model_for(target.token)=="fish":
		plinth(52,43)
		pose = Transform3D(Basis.IDENTITY.scaled(Vector3.ONE*.58),Y*13.1)
		person(actor,verb,0)
		pose = pose*Transform3D(Basis(Y,PI*.5).scaled(Vector3.ONE*.47),Vector3(0,44,17))
		animal(target.token)
		return true
	if verb==17 and target.kind==4 and target.id==40: # Admiring crowns
		plinth(68,51)
		pose = Transform3D(Basis(Y,.68).scaled(Vector3.ONE*.56),Vector3(-13,13.1,-3))
		person(actor,verb,0)
		for i in clampi(2 if target.count<0 else int(target.count),1,3):
			pose = Transform3D(Basis.IDENTITY.scaled(Vector3.ONE*.41),Vector3(15,13.1,14*i-9))
			crown(67-i*17)
		return true
	return false


func crown(height: float) -> void:
	rod(Vector3.ZERO,Y*height,13,DARK,12,9)
	rod(Y*(height-5),Y*height,10,TRIM,12,16)
	rim(Y*(height+5),Y,15,3,10,BODY)
	for i in 8:
		var rot := Basis(Y,i*TAU/8)
		var p := Y*(height+10)+rot.z*13.5
		box(p,Vector3(9,9,3),TRIM,.6,rot*Basis(Z,PI*.25))
		oval(p+Y*6,Vector3.ONE*1.8,TRIM,8)


func subject(e: Dictionary, verb: int, copy: int) -> void:
	match e.kind:
		0:
			if is_person(e):
				person(e,verb,copy)
			elif e.token in ["MUSSEL","OYSTER"]:
				shell()
			elif subjects_geometry.has(e.token):
				animal(e.token)
		1,2:
			plant(e.token,e.kind==2)
		3,4:
			if e.kind==4 and e.id==40:
				crown(53)
			else:
				medallion(e)


func animal(token: String) -> void:
	# Bake the project's animal geometry into the same surface as the plinth.
	# Keep the sculpt's normals, without carrying across fur colours or shaders.
	var arrays: Array = subjects_geometry[token][0]
	var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var rect: AABB = subjects_geometry[token][1]
	var anchor := rect.get_center()
	anchor.y = rect.position.y
	# Fit broad or long species within a group, including the rotation of
	# the individual. Keep the feet on the plinth and preserve proportions.
	var bounds: AABB = pose*AABB(rect.position-anchor,rect.size)
	var width := 65. if absf(pose.origin.x)<1 else (30. if absf(pose.origin.x)<18 else 20.)
	var scale := minf(94./rect.size[rect.size.max_axis_index()],width/bounds.size.x)
	scale = minf(scale,(60-2*absf(pose.origin.z))/bounds.size.z)
	surface(BODY,Y)
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	for i in indices.size():
		tool.add_index(indices[i]+count)
	for i in points.size():
		set_normal(normals[i])
		vertex((points[i]-anchor)*scale)


func shell() -> void:
	# Raised, concentric growth lines around the hinge of two valves.
	oval(Y*9,Vector3(28,10,23),DARK,20)
	for sign_x in BOTH:
		var center := Vector3(sign_x*8,42,0)
		var rot := Basis(Z,-sign_x*.26)*Basis(Y,sign_x*.45)
		oval(center,Vector3(12,38,21),BODY,32,rot)
		if distant:
			continue
		for i in 10:
			var h := i*.13-.45
			var r := sqrt(1.-h*h)
			var arc := []
			for j in 13:
				var a := j*PI/12
				arc.append(center+rot*Vector3(12*r*cos(a),h*38,21*r*sin(a)))
			sweep(arc,[.55],TRIM,5)


func plant(token: String, tree: bool) -> void:
	var mushroom := "HELMET" in token or "CAP" in token or "MUSHROOM" in token
	rod(Vector3.ZERO,Y*64,8 if tree else 5,DARK,14,3)
	if mushroom:
		oval(Y*65,Vector3(40,21,40),BODY,24)
		return
	for i in (9 if tree else 4):
		var a := Basis(Y,i*2.4)
		var stem := Y*(14+i*(5 if tree else 10))
		var tip := stem+a.z*(25-i if tree else 16)+Y*15
		rod(stem,tip,3,BODY,10,1.6)
		if tree:
			oval(tip,Vector3(16,15,18),TRIM if i%3 else BODY,14)
		else:
			oval(tip,Vector3(8,3,16),BODY,14,a*Basis(X,-.58))
	if tree:
		oval(Y*76,Vector3(21,19,21),BODY,16)
	else:
		for i in 8:
			var rot := Basis(Z,TAU*i/8)
			oval(Y*67+rot.y*14,Vector3(7,14,4),TRIM,14,rot)
		oval(Y*67+Z*4,Vector3(9,9,5),DARK,18)


# Reuse the outline vocabulary of clothing art, carved in relief on a disc.
class Relief extends "res://scripts/embroidery.gd":
	var strokes := []

	func strand(points: Array, thickness := .045) -> void:
		strokes.append([points,thickness])


func medallion(e: Dictionary) -> void:
	rod(Vector3.ZERO,Y*13,23,BODY,16,15)
	rod(Y*50-Z*5,Y*50+Z*5,41,DARK,40)
	rim(Y*50,Z,43,3.5,13,TRIM,40)
	var relief := Relief.new()
	if e.kind == 3:
		relief.symbol(e.token)
	else:
		relief.object_motif(e.id)
	for stroke in relief.strokes:
		var last := Vector3.ZERO
		for point: Vector2 in stroke[0]:
			var p := Vector3(point.x*36,50+point.y*36,5)
			if last != Vector3.ZERO and not last.is_equal_approx(p):
				rod(last,p,maxf(1.6,36*stroke[1]),TRIM,8)
			last = p
