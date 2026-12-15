extends "res://scripts/buildings/mesh.gd"

# A wall mount faces +Z, with its backplate centred on the exposed face.
# Paint alpha .9 marks the luminous parts in building.gdshader.
func draw(kind: String) -> bool:
	match kind:
		"auto_lamp_oil":
			mount()
			beam(Vector3(0,36,3), Vector3(0,43,16.6), 2.4, 2.4, IRON)
			var bowl := Vector3(0,45.3,16.6)
			oval(bowl, Vector3(8.2,4.3,8.2), BRASS)
			rim(bowl + Y*1.8, Y, 8.7, 1.1, 1.4, BRASS, 16)
			rod(bowl + Y*2.3, bowl + Y*4.9, 2.1, IRON)
			for side in BOTH:
				rod(bowl + X*6.5*side + Y*2, bowl + X*4.6*side + Y*14.7, .5, BRASS, 6)
			oval(bowl + Y*15, Vector3(6.8,1.8,6.8), BRASS)
			rod(bowl + Y*15.8, bowl + Y*18, 2.5, IRON)
			rim(bowl+Y*3.8,Y,3.1,.64,.8,BRASS)
			rim(bowl+Y*13.6,Y,6.6,.72,.9,IRON)
			for i in 6:
				var radial := Z.rotated(Y,TAU*i/6)
				rod(bowl+Y*13.7+radial*5.9,bowl+Y*16.6+radial*2.3,.42,BRASS,7)
			var elbow := Vector3(0,32,3)
			for i in 8:
				var a := (i+1)*PI/16
				var tip := Vector3(0,32+9*(1-cos(a)),3+11*sin(a))
				rod(elbow,tip,1.25,IRON,9)
				elbow = tip
		"wick_oil":
			oval(Vector3.ZERO,Vector3(2.95,4.6,2.95),Color(1,.71,.22,.9),16)
			oval(Vector3(.35,1.5,.75),Vector3(2.5,4.2,2.45),Color(1,.91,.61,.9),12,Basis(Z,.11))
		"auto_lamp_torch":
			mount()
			rod(Vector3(0,25,6.3), Vector3(0,48.5,16.5), 1.8, OAK)
			rod(Vector3(0,37,3), Vector3(0,37,12), 2, IRON)
			rod(Vector3(0,44.7,14.8), Vector3(0,51.2,17.7), 3.5, DARK, 10, 4)
			for i in 3:
				rim(Vector3(0,45+i*2.1,15.1+i*.9), Vector3(0,1,.43).normalized(), 4.2, .7, .8, IRON, 10)
		"wick_torch":
			oval(Vector3.ZERO, Vector3(4.4,7.7,4), Color(1,.56,.14,.9), 10, Basis(X,.18))
			oval(Vector3(1.3,6.3,0), Vector3(2.2,5.2,2.1), Color(1,.37,.06,.9), 8, Basis(Z,-.29))
		"auto_lamp_mushroom":
			for i in (2 if distant else 4):
				var h := 29.8 if i == 0 else 11.5 + 3.6*i
				var dir := X.rotated(Y, i*2.4)
				var foot := Vector3.ZERO if i == 0 else dir*13.5
				var top := foot + Y*h + dir*3.2
				rod(foot - Y*2, top, h*.088, Color(.69,.86,.77,.8), 9, h*.062)
				oval(top, Vector3(.425,.19,.425)*h, Color(.23,.82,1,.9))
				oval(top - Y*h*.068, Vector3(.455,.07,.455)*h, Color(.57,.98,.92,.9))
		"auto_lamp_carpet":
			for i in (5 if distant else 9):
				var rot := Basis(Y, i*2.4)
				var p := rot.x * (9.3*sqrt(float(i)))
				var r := 17.5 - .95*i
				oval(p, Vector3(r,2,r*.68), Color(.1,.4+.05*(i%4),.31,.9), 10, rot)
				if not distant:
					oval(p+Y*2, Vector3(1.5,.8,1.5), Color(.24,.88,.62,.9), 6)
		_:
			return false
	return true


func mount() -> void:
	# Recessed plate, raised lip and separate cast fasteners.
	var p := Vector3(0,41.4,1.2)
	# Sink the back of the plate into the deepest pick cuts, keeping
	# the outside lip and wick on their original mounting plane.
	box(p-Z*1.65,Vector3(11.5,13.6,6.7),IRON,.86)
	box(p+Z*1.75,Vector3(9.4,11.8,1.1),BRASS,.46)
	box(p+Z*2.4,Vector3(8.4,10.6,.84),IRON,.35)
	for side in BOTH:
		for across_plate in BOTH:
			stud(p+Vector3(3.4*across_plate,4.4*side,2.75),.66)
		rim(p+Vector3(0,side*5.9,2.25),Z,1.47,.56,1.2,BRASS,12)
