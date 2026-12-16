extends "res://scripts/buildings/mesh.gd"

# All local frames are rotations and uniform scales. A figure in its own
# frame is about 100 units tall, from the soles to the top of the hair.
var pose := Transform3D.IDENTITY
const RECESS := Color(.16,.13,.10,0)


func surface(paint: Color, axis: Vector3, center := Vector3.ZERO) -> void:
	super.surface(paint,pose.basis*axis,pose*center)


func vertex(p: Vector3) -> void:
	super.vertex(pose*p)


func set_normal(direction: Vector3) -> void:
	super.set_normal((pose.basis*direction).normalized())


# Connect closed sections, averaging along the surface but keeping rims sharp.
func join_rings(rings: Array, paint: Color) -> void:
	var n: int = rings[0].size()
	surface(paint,Y)
	for j in rings.size():
		var ring: PackedVector3Array = rings[j]
		var lo: PackedVector3Array = rings[maxi(0,j-1)]
		var hi: PackedVector3Array = rings[mini(rings.size()-1,j+1)]
		var start := count
		for i in n:
			var next := (i+1)%n
			set_normal((ring[next]-ring[i-1]).cross(hi[i]-lo[i]).normalized())
			if j:
				for index in [i-n,i,next,next,next-n,i-n]:
					tool.add_index(start+index)
			vertex(ring[i])


# Cross sections of a draped garment or a face, from the hem/chin upward.
# Each row is (height, half width, half depth, forward displacement).
func sculpt(rows: Array, paint: Color, folds := 0.0, segments := 24) -> void:
	var rings := []
	if distant:
		segments = 10
	for j in rows.size():
		var row: Array = rows[j]
		var ring := PackedVector3Array()
		for i in segments:
			var a := TAU*i/segments
			var r := 1.+folds*cos(10*a+j*.21)*(1.-.6*j/rows.size()) if not distant else 1.
			ring.append(Vector3(row[1]*sin(a)*r,row[0],row[3]+row[2]*cos(a)*r))
		rings.append(ring)
	join_rings(rings,paint)
	cap(rings.front(),-Y,false)
	cap(rings.back(),Y,true)


# A swept taper for locks, piping and fingers. Carry the previous cross
# section along the curve to avoid twisting at vertical tangents.
func sweep(path: Array, radii: Array, paint: Color, segments := 9) -> void:
	if distant and radii[0]<1.3:
		return
	var n := 5 if distant else segments
	var rings := []
	var u := Z
	for j in path.size():
		var axis: Vector3 = (path[mini(path.size()-1,j+1)]-path[maxi(0,j-1)]).normalized()
		if absf(u.dot(axis))>.98:
			u = X if absf(axis.x)<.9 else Y
		var v := axis.cross(u).normalized()
		u = v.cross(axis)
		rings.append(circle(path[j],Basis(u,v,axis),radii[mini(j,radii.size()-1)],n))
	join_rings(rings,paint)
	var start: Vector3 = path[0]-path[1]
	var end: Vector3 = path[-1]-path[-2]
	cap(rings.front(),start.normalized(),false)
	cap(rings.back(),end.normalized(),true)


func person(e: Dictionary, verb: int, copy: int) -> void:
	var dwarf: bool = e.token in ["DWARF","GOBLIN","KOBOLD"]
	var giant: bool = e.token in ["CYCLOPS","GIANT","TROLL","OGRE","MINOTAUR"]
	var female: bool = e.caste == 0
	# The same historical subject keeps the same features in different works.
	# Unnamed groups have no individual IDs, so vary the secondary figures.
	var identity: int = e.histfig if e.histfig >= 0 else 11+copy*7
	var style := posmod(identity,6)
	var cut := posmod(floori(identity/6.),6)
	var kneel := verb in [23,36,40]
	var breadth := (1.27 if dwarf else (1.38 if giant else 1.))*(.93 if female else 1.)
	breadth *= .94 + cut*.024
	var shoulder := 14.*breadth
	var standing := pose
	var drop := 17. if kneel else 0.
	for s in BOTH:
		var foot := Vector3(s*7*breadth,0,(-14 if kneel else s*3))
		var knee := Vector3(s*7*breadth,5 if kneel else 18,9 if kneel else 2+s*2)
		var hip := Vector3(s*6*breadth,36-drop,0)
		oval(foot+Vector3(0,3,2),Vector3(4.9,3.1,8.5),DARK,14)
		rod(foot+Y*3,knee,4.2,BODY,12,5.2)
		oval(knee,Vector3(5.4,5.2,5.4),BODY)
		rod(knee,hip,5.2,BODY,14,6.5)
		if not kneel:
			rod(foot+Y*11,foot+Y*14,5.4,TRIM,12,5.7)
	pose = standing.translated_local(-Y*drop)
	var hem := 21. if dwarf or giant or kneel else (6. if female or cut%2==0 else 16.)
	var w := breadth
	# Flared robe, inset belt, overfold and a gathered mantle at the back.
	sculpt([[hem,16*w,12,0],[hem+4,15*w,11,0],[33,14*w,10,0],
		[42,11*w,8,0],[47,12*w,8.5,0],[58,15*w,10,0],[64,16*w,9,0],
		[69,12*w,7,-1],[71,6,5,-1]],BODY,.075,40)
	sculpt([[hem,16.4*w,12.4,0],[hem+1.7,16*w,12.2,0]],TRIM,.07,40)
	sculpt([[39,12.6*w,9.5,0],[41,12.5*w,9.3,0],[44,12*w,9,0]],DARK)
	box(Vector3(0,41.7,9.5),Vector3(5,5,1.7),TRIM,.6,Basis(Z,PI*.25))
	var cloak_end := maxf(hem-4,drop+2)
	var cages: Array = preload("res://scripts/cages.gd").parts.figure_cloak
	var cloak: Array = cages[mini(level,cages.size()-1)]
	var points: PackedVector3Array = cloak[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = cloak[Mesh.ARRAY_NORMAL]
	var uv: PackedVector2Array = cloak[Mesh.ARRAY_TEX_UV]
	var start := count
	surface(DARK,Y)
	var cloth_scale := Vector3(18*w/.31,(72.-cloak_end)/1.12,6.5/.22)
	for i in points.size():
		var q := points[i]*3.2
		var t := clampf(q.y/1.12+.5,0.,1.)
		set_normal((normals[i]/cloth_scale).normalized())
		curved_uv = uv[i]
		vertex(q*cloth_scale+Vector3(0.,(cloak_end+72.)*.5,lerpf(-13.,-4.,t*t)))
	curved_uv = Vector2.INF
	for index in cloak[Mesh.ARRAY_INDEX]:
		tool.add_index(start+index)
	rod(Y*66,Y*79,6.7,BODY,14,5.8)
	for s in BOTH:
		sweep([Vector3(10*s*w,69,1),Vector3(9*s*w,66,6),Vector3(5*s*w,62,9),
			Vector3(0,58,10)],[2.4,2.1,1.65,1.3],TRIM)
		arm(s,shoulder,style,verb)
	# Diagonal drape attached with a carved clasp.
	for i in 3:
		sweep([Vector3(14*w,66-i,4),Vector3(9*w,63-2*i,8),Vector3(2,57-2*i,10),
			Vector3(-7*w,51-2*i,8),Vector3(-12*w,48-i,3)],[2,1.6,1.35,1.5,1.7],BODY)
	var pin := Vector3(12*w,64,9)
	stud(pin,3.8,TRIM)
	stud(pin+Z*2,2,DARK)
	if verb==4:
		oval(Vector3(0,46,18),Vector3(13,10,9),DARK,10)
	var angle := [-.34,.21,-.12,.38,-.25,.08]
	var tilt := .36 if kneel else (-.19 if verb==47 else (.16 if verb==4 else .02))
	var turn := Basis(Y,.38 if verb==17 else angle[style])*Basis(X,tilt)
	var scale := 1.14 if dwarf or giant else 1.
	pose = pose*Transform3D(turn.scaled(Vector3.ONE*scale),Vector3(0,81,2 if kneel else 0))
	if "AMMONITE_MAN" in e.token:
		pose = pose.rotated_local(Y,.78)
		ammonite()
	elif e.token=="MINOTAUR":
		minotaur()
	else:
		portrait(e.token,cut,female,dwarf)
	pose = standing


func carve_cage(name: String, center: Vector3, orientation: Basis, scale: Vector3, jaw := 1.) -> void:
	var chain: Array = preload("res://scripts/cages.gd").parts[name]
	var mesh: Array = chain[mini(level,chain.size()-1)]
	var coords: PackedVector3Array = mesh[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = mesh[Mesh.ARRAY_NORMAL]
	var uv: PackedVector2Array = mesh[Mesh.ARRAY_TEX_UV]
	var base := count
	surface(BODY,orientation.y,center)
	for i in coords.size():
		var p := coords[i]*3.2
		var shape := scale
		if name=="face_cage":
			shape.x *= lerpf(jaw,1.,smoothstep(-.133,-.041,p.y))
		set_normal((orientation*(normals[i]/shape)).normalized())
		curved_uv = uv[i]
		vertex(center+orientation*(shape*p))
	curved_uv = Vector2.INF
	for index in mesh[Mesh.ARRAY_INDEX]:
		tool.add_index(base+index)


func arm(s: int, shoulder: float, style: int, verb: int) -> void:
	var root := Vector3(s*shoulder,63,0)
	var elbow := Vector3(s*(shoulder+5),49,2)
	var fist := Vector3(s*(shoulder+3),34,6)
	match verb:
		4:
			elbow += Z*5
			fist = Vector3(s*10,43,22)
		12,15,31,47:
			elbow = Vector3(s*(shoulder+12),71,5)
			fist = Vector3(s*(shoulder+19),86,8)
		23,36,40:
			fist = Vector3(s*2.2,55,15)
		8:
			elbow += Z*6
			fist = Vector3(s*10,46,20)
		5,7,17:
			if s>0:
				elbow += Vector3(s*6,8,6)
				fist = elbow+Vector3(s*4,13,9)
		_:
			match style:
				0,3:
					if s==1:
						fist = Vector3(-3,58,14)
					else:
						fist = Vector3(-12,42,10)
				1,4:
					fist = Vector3(s*3,44,14)
					if style==4 and s<0:
						fist = Vector3(-26,47,19)
				2,5:
					if s==-1 or style==5:
						elbow += Vector3(s*4,4,2)
						fist = Vector3(s*(shoulder+11),58,18)
	var aim := elbow.direction_to(fist)
	var cuff := fist-aim*5
	oval(root,Vector3(6.8,6.8,7.4),BODY,14)
	rod(root,elbow,6.7,BODY,16,5.5)
	oval(elbow,Vector3.ONE*5.65,BODY,12)
	rod(elbow,cuff,5.6,BODY,16,4.3)
	rod(cuff-aim*2,cuff,4.8,TRIM,16)
	rod(cuff,fist,3.3,BODY,12,2.7)
	var palm := frame(aim)
	carve_cage("hand_cage",fist-aim*.9,Basis(palm.x*s,aim,-palm.y*s),Vector3(76,67,89))
	if not distant:
		for i in 4:
			var joint := fist+palm.x*(i-1.5)*1.32
			sweep([joint, joint+aim*3+palm.y*1.2, joint+aim*4-palm.y],
				[.91,.83,.48],TRIM,6)
		oval(fist-palm.x*s*2.5+palm.y,Vector3(1.6,1.8,2.8),BODY,8,palm)


func portrait(token: String, style: int, female: bool, dwarf: bool) -> void:
	var single := token=="CYCLOPS"
	var jaw := (.84 if female else .96)+style*.021
	carve_cage("face_cage",Y*.95,Basis.IDENTITY,Vector3(78.,82.,70. if dwarf else 72.),jaw)
	for s in BOTH:
		oval(Vector3(s*9.1,-.8,0),Vector3(1.7,3.2,2.2),BODY,12)
		if token in ["ELF","GOBLIN","KOBOLD"]:
			rod(Vector3(s*9,0,0),Vector3(s*14,6,-2),2.2,TRIM,10,.2)
		if not single:
			eye(Vector3(s*3.85,.3,8.8),s,1.)
	if single:
		eye(Vector3(0,1.8,9.5),0,1.86)
	# Bridge, wings of the nose, lips and the cut between them.
	var bridge := Vector3(0,1 if not single else -1,9.2)
	if single:
		rod(Vector3(0,-3.8,10.7),bridge,2.3,BODY,12,.98)
	for side in BOTH:
		oval(Vector3(side*1.32,-3.4,10.3),Vector3(.87,.59,.75),BODY,10)
	oval(Vector3(0,-6.45,9.1),Vector3(3.24,.55,.78),RECESS,12)
	oval(Vector3(0,-7,9.25),Vector3(2.6,.62,.81),TRIM,12)
	for s in BOTH:
		sweep([Vector3(0,-6,9.3),Vector3(s,-5.8,9.55),Vector3(s*3.3,-6.4,9)],
			[.48,.56,.16],BODY,7)
	hair(style,female)
	if not female and (dwarf or style in [0,1,4]):
		beard(style,dwarf)


func eye(p: Vector3, side: int, scale: float) -> void:
	var rest := pose
	pose = pose*Transform3D(Basis(Y,side*.37).scaled(Vector3.ONE*scale),p)
	oval(Vector3.ZERO,Vector3(2.73,1.35,.86),RECESS,14)
	oval(Z*.31,Vector3(2.16,.92,.87),TRIM,14)
	if not distant:
		oval(Z*1.1,Vector3(.71,.77,.24),DARK,10)
		oval(Z*1.3,Vector3(.35,.43,.17),RECESS,8)
		sweep([Vector3(-2.65,0,.36),Vector3(-1.25,1,.8),Vector3(0,1.17,.94),
			Vector3(1.25,1,.8),Vector3(2.65,0,.36)],[.21,.42,.46,.42,.21],BODY,7)
	oval(Y*2.2+Z*.45,Vector3(3.65,.98,1.04),DARK,12,Basis(Z,side*.12))
	pose = rest


func hair(style: int, female: bool) -> void:
	var long_hair := female or style in [0,5]
	var bun := female and style in [1,3]
	var end := -22 if long_hair and not bun else -8
	oval(Vector3(0,6,-2),Vector3(10.9,8.2,11.3),DARK,20)
	oval(Vector3(0,0,-6),Vector3(10,12,6.7),DARK,18)
	if style==4:
		# Draped hood, with a rolled edge framing the face.
		sculpt([[-15,15,8,-5],[-4,12,9,-4],[6,12,10,-2],[12,10,10,-2],
			[16,4,5,-3]],DARK,.06)
		for s in BOTH:
			sweep([Vector3(0,13,7),Vector3(8*s,9,8),Vector3(11*s,3,5),
				Vector3(12*s,-6,4),Vector3(15*s,-16,5)],[2,2.4,2.5,2.6,3.1],TRIM)
		return
	if bun:
		oval(Vector3(0,9,-10),Vector3(6.7,6.9,6.6),BODY,16)
		rim(Vector3(0,8,-9),Y,6.8,1,1.3,TRIM,16)
	for i in range(-4,5):
		var a := i*.33
		var x := sin(a)
		var z := -cos(a)
		sweep([Vector3(4*x,13,4*z),Vector3(9*x,8,9*z-1),Vector3(9*x,0,11*z-2),
			Vector3(10*x,end*.7,10*z-2),Vector3(12*x,end+cos(i*4.),11*z-1)],
			[1.25,2.35,2.3,2.4,.3],BODY)
	for s in BOTH:
		# Side part, followed by swept temple locks or segmented braids.
		for j in 3:
			var part := (style%3-1)*3
			sweep([Vector3(part,12+j,4-j),Vector3(s*4+part*.4,10+j,8-j),
				Vector3(s*8,7+j,7-j),Vector3(s*10,4,4-j),Vector3(s*10,0,3-j)],
				[1.1,1.7,1.7,1.5,.4],BODY)
		if long_hair and not bun:
			var start := Vector3(s*8,1,4)
			var tip := Vector3(s*9,-23,10)
			sweep([start,Vector3(s*10,-8,5),Vector3(s*10,-15,8),tip],[2.2,2.6,2.1,.5],DARK)
			if not distant and style%2==0:
				for i in 9:
					var point: Vector3 = start.lerp(tip,i*.106)+X*s*1.1+Z*.9
					oval(point,Vector3(2.3,2.35,1.8),BODY,9,Basis(Z,.62 if i%2 else -.62))
				rod(tip+Y*2,tip+Y*4,2,TRIM)


func beard(style: int, dwarf: bool) -> void:
	var end := -21-style%3*4 if dwarf else -14
	for i in range(-4,5):
		var f := i*.25
		var tip := end+absf(f)*6
		sweep([Vector3(f*8.6,-6+absf(f)*4,9-f*f*6),Vector3(f*8,-9,10-f*f*4),
			Vector3(f*7,tip*.75,12-f*f*3),Vector3(f*5,tip,11)],
			[1.6,2.45,1.94,.24],DARK if i%2 else BODY)
	for s in BOTH:
		sweep([Vector3(0,-5,10.6),Vector3(s*3,-5.7,11),Vector3(s*6,-8,10),Vector3(s*8,-10,9)],
			[.9,1.8,1.7,.27],TRIM)
	if dwarf and style%2:
		rod(Y*(end+3)+Z*11,Y*(end+5)+Z*11,5,TRIM,14,5.6)


func minotaur() -> void:
	sculpt([[-11,5,6,6],[-7,8,10,4],[0,10,11,0],[8,11,10,0],[12,8,8,-1],[14,5,5,-2]],BODY)
	oval(Vector3(0,-6,13),Vector3(8,5,6),DARK,20)
	for s in BOTH:
		sweep([Vector3(7*s,7,-1),Vector3(13*s,8,0),Vector3(17*s,12,1),
			Vector3(18*s,17,3),Vector3(17*s,20,5)],[4.2,3.6,2.5,1.3,.14],TRIM,14)
		oval(Vector3(12*s,3,-1),Vector3(6,2.8,2.7),DARK,14,Basis(Z,-.42*s))
		eye(Vector3(s*6.6,1.8,8.2),s,1.1)
		oval(Vector3(s*3.6,-5,18),Vector3(1.58,1.24,.9),RECESS)
	rim(Vector3(0,-9,19),Z,3,1,1,TRIM)


func ammonite() -> void:
	# A chambered spiral on either side and a fan of curled tentacles.
	oval(Y*2,Vector3(10,15,15),BODY,20)
	for s in BOTH:
		var spiral := []
		for i in 53:
			var a := i*.235
			var r := 1.+i*.245
			spiral.append(Vector3(s*(10.-.024*r*r),2+r*sin(a),r*cos(a)))
		sweep(spiral,[1.42],TRIM,7)
		oval(Vector3(s*5.2,-3,11),Vector3(2.1,2.1,2.1),RECESS)
		for j in 4:
			sweep([Vector3(2*s,-4,9),Vector3((3+j)*s,-6,15),
				Vector3((4+j*2)*s,-16+j,19),Vector3((6+3*j)*s,-18+2*j,18),
				Vector3((7+3*j)*s,-15+2*j,16)],[2,1.8,1.3,.89,.24],BODY)
