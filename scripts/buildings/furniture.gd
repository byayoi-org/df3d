extends "res://scripts/buildings/mesh.gd"


const SERVINGS := ["loose_meal","loose_cheese","loose_egg","loose_meat","loose_fish","loose_fillet","loose_plate"]
const PERSONAL := ["loose_sheet","loose_block","loose_branch","loose_bracelet","loose_earring","loose_gem","loose_rough",
	"loose_jug","loose_flask","loose_backpack","loose_powder","loose_gloves","loose_pants","loose_hide"]


func draw(kind: String) -> bool:
	if kind in SERVINGS:
		serving(kind)
		return true
	if kind in PERSONAL:
		accessories(kind)
		return true
	match kind:
		"instrument": instrument()
		"chain": restraint()
		"weapon","siegeengine": mounted_fixture(kind=="siegeengine")
		"nest_box": nest()
		"box": coffer()
		"cabinet", "bookcase": cabinet(kind == "bookcase")
		"coffin": sarcophagus()
		"display_furniture", "offering_place": pedestal(kind == "offering_place")
		"slab": memorial()
		"cage": cage()
		"armorstand", "weaponrack": stand(kind == "armorstand")
		"archerytarget": target()
		"traction_bench": bench()
		"loose_book": bound_book()
		"loose_bottle", "loose_jar": vessel(kind == "loose_bottle")
		"loose_bucket": pail()
		"loose_ingot":
			box(Y * 4, Vector3(29, 8, 12), BODY, 1.3)
			box(Y * 8, Vector3(24, 2, 9), TRIM, .8)
		"loose_coin":
			rod(Vector3.ZERO, Y * 4, 8, BODY, 14)
			rim(Y * 4, Y, 7.5, 1, .65, TRIM, 14)
			rod(Y * 4, Y * 4.7, 4, TRIM, 6)
		"loose_ring": rim(Y * 2, Y, 7, 1.8, 3, BODY, 16)
		"loose_thread":
			rod(-X * 9 + Y * 7, X * 9 + Y * 7, 6.4, BODY)
			for side in BOTH:
				rod(X * 9 * side + Y * 7, X * 11 * side + Y * 7, 7, OAK)
			if not distant:
				for i in range(-7, 9, 2):
					rim(X * i + Y * 7, X, 6.6, .6, .9, TRIM, 12)
		_: return false
	return true


func feet(x: float, z: float, height := 6.0) -> void:
	for i in BOTH:
		for j in BOTH:
			var p := Vector3(i*x, 0, j*z)
			rod(p, p+Y*height, 3.6, DARK, 8, 2.9)
			rod(p+Y, p+Y*2, 3.7, BRASS, 8)


func nest() -> void:
	# Open front with a low lip, raised on runners. The straw only indicates
	# bedding. The stream doesn't tell us whether the nest contains eggs.
	for x in [-21, 21]:
		box(Vector3(x, 2.5, 0), Vector3(7, 5, 48), DARK)
	box(Vector3(0, 6, 0), Vector3(60, 3, 49), BODY)
	for i in 4:
		box(Vector3(0, 10.6 + i*6.4, -23), Vector3(60, 6.25, 3), BODY)
	for i in 2:
		box(Vector3(0, 10.3 + i*5.6, 23), Vector3(60, 5.5, 3), BODY if not i else TRIM)
	for s in BOTH:
		for z in [-20, 20]:
			var h := 28 if z < 0 else 16
			box(Vector3(s*26, 7+h*.5, z), Vector3(5, h, 5), DARK)
		for i in 2:
			box(Vector3(s*28, 10.75+i*6.5, 0), Vector3(3.8, 6.35, 43), BODY)
		beam(Vector3(28*s, 26.4, -22), Vector3(28*s, 22, 21), 4, 8, BODY)
		beam(Vector3(28*s, 31.3, -23), Vector3(28*s, 26.9, 22), 5, 2, TRIM)
		for y in [10.5, 16]:
			stud(Vector3(s*26, y, 24.5), 1, IRON)
	box(Vector3(0, 33.7, -23), Vector3(62, 2, 5), TRIM)
	# A packed, concave bed under the individual straw stems.
	var lower := PackedVector3Array()
	var upper := PackedVector3Array()
	var inner := PackedVector3Array()
	surface(Color(.63,.42,.15,.2), X)
	for i in 24:
		var t := TAU*i/24
		var p := Vector3(23*cos(t), 0, -19*sin(t))
		lower.append(p*.94 + Y*7)
		upper.append(p + Y*(18.5+sin(t*7)*.7))
		inner.append(p*.46 + Y*15.2)
	sides(lower, upper)
	sides(upper, inner)
	cap(inner, Y, true)
	if distant:
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("nest_box")
	for i in 235:
		var a := rng.randf()*TAU
		var r := sqrt(rng.randf())
		var v := Vector3(cos(a), 0, sin(a))
		var p := v * Vector3(22, 0, 18) * r + Y * (15.1 + r*r*4 + rng.randf()*1.5)
		var d := v.cross(Y) * rng.randf_range(4, 11) + v * rng.randf_range(-3, 3)
		var paint := STRAW.lerp(Color(.55,.34,.105,.2), rng.randf()*.86)
		rod(p-d-Y*1.4, p+d+Y*rng.randf_range(-1, 3), rng.randf_range(.3,.62), paint, 4, .15)


func coffer() -> void:
	feet(24, 13, 4)
	box(Vector3(0, 5, 0), Vector3(62, 4, 38), DARK)
	for i in 3:
		box(Vector3(0, 10+i*6, 0), Vector3(60, 5.92, 36), BODY)
	# Segmented vaulted lid with two continuous iron bindings.
	var c := Y*14
	if family==1:
		box(Y*27,Vector3(65,7,41),BODY,1.3)
		for side in BOTH:
			box(Y*31+X*side*21,Vector3(5,2,42),IRON)
	elif family==2:
		for i in 4:
			box(Y*(25+i*3),Vector3(63-i*3,3,39-i*5),TRIM if i==0 else BODY)
	for i in range(-4,5) if family==0 else []:
		var rot := Basis(X, i*.25)
		box(c+rot.y*21, Vector3(61, 3, 5.45), BODY, .35, rot)
		for s in BOTH:
			box(c+rot.y*22.9+X*s*21, Vector3(5, 1.25, 5.95), IRON, .18, rot)
	if family==0:
		box(Y*28, Vector3(60, 6, 29), DARK)
		box(Y*32, Vector3(60, 4, 15), BODY)
	for s in BOTH:
		for side in BOTH:
			box(Vector3(s*21, 16, 18.45*side), Vector3(5, 23, 1.4), IRON, .23)
		for y in [8, 20, 27]:
			stud(Vector3(s*21, y, 19.2), .94)
		var grip := Vector3(s*31, 16, 0)
		rod(grip-X*2, grip+X*2, 3, BRASS)
		rim(grip-Y*4, X, 5, 1.35, 1.5, IRON, 14)
	box(Vector3(0, 23, 19.5), Vector3(8, 12, 2), BRASS)
	if fitting:
		rim(Vector3(0,23,21),Z,4,1.2,1.4,IRON)
	else:
		stud(Vector3(0, 23, 20.5), 1.75, IRON)
	box(Vector3(0, 21, 20.6), Vector3(1.6, 4, .6), IRON, .12)


func cabinet(books: bool) -> void:
	feet(26, 12)
	box(Vector3(0, 36, -14), Vector3(57, 60, 3), DARK)
	for s in BOTH:
		box(Vector3(28*s, 37, 0), Vector3(5, 61, 32), BODY)
		box(Vector3(28*s, 38, 16), Vector3(4, 59, 3), TRIM)
	for y in [7, 67]:
		box(Y*y, Vector3(63, 5, 35), DARK)
		box(Y*(y+2), Vector3(65, 2, 37), TRIM)
	box(Y*71, Vector3(68, 3, 39), BODY)
	if books:
		for row in 3:
			var y := 10 + row*18
			box(Y*y, Vector3(54, 2, 32), BODY, .32)
			for end in BOTH:
				box(Vector3(24*end,y+2.5,0),Vector3(2,4,28),TRIM,.4)
				stud(Vector3(26*end,y,16.7),.75,BRASS)
			box(Vector3(0,y-.4,16),Vector3(50,2.5,1.5),TRIM,.33)
		return
	if family==1:
		for i in 5:
			box(Vector3(0,15+i*11,0),Vector3(52,10.6,32),BODY,.86)
			for side in BOTH:
				var knob := Vector3(side*12,15+i*11,16.4)
				if fitting:
					rim(knob,Z,3,1,2,IRON)
				else:
					stud(knob,2.)
		return
	if family==2:
		for side in BOTH:
			beam(Vector3(32*side,73,0),Vector3(0,87,0),6,36,TRIM)
			box(Vector3(20*side,38,17),Vector3(4,54,4),TRIM)
			rim(Vector3(5*side,37,19),Z,3,1,2,BRASS if fitting else IRON)
			box(Vector3(13*side,37,0),Vector3(25.9,55,32),BODY)
		for k in 5:
			box(Y*(73+k*2.4),Vector3(54.-k*10,3,32),BODY)
		return
	box(Y*37, Vector3(53, 55, 27), DARK)
	box(Vector3(0, 16, 15), Vector3(50, 10, 4), BODY)
	for s in BOTH:
		stud(Vector3(12*s, 16, 17), 2)
		var p := Vector3(s*12.8, 43, 15)
		box(p, Vector3(24.8, 41, 3), BODY)
		for u in BOTH:
			box(p+Vector3(10*u, 0, 2), Vector3(3, 41, 2), TRIM, .45)
			box(p+Vector3(0, 18*u, 2), Vector3(18, 4, 2), TRIM, .45)
			box(p+Vector3(10*s, 13*u, 3.5), Vector3(9, 2.8, 1), IRON, .25)
			stud(p+Vector3(7*s, 13*u, 4), .8)
		box(p+Z*1.4, Vector3(13, 27, 2), DARK, .9)
		box(p+Z*2.5, Vector3(8, 8, 1.3), TRIM, .4, Basis(Z, PI*.25))
		var pull := p + Vector3(-8*s, 0, 4)
		stud(pull-Z*2, 1.4)
		if fitting:
			rod(pull-Y*4,pull+Y*4,1.,IRON)
		else:
			rim(pull-Y*2, Z, 2.4, .8, 1, BRASS, 12)


func sarcophagus() -> void:
	for row in [[3, 6, 46, 91], [7, 3, 43, 88], [16, 16, 40, 85], [25, 4, 47, 92], [29, 4, 43, 88]]:
		box(Y*row[0], Vector3(row[2], row[1], row[3]), DARK if row[0]==7 else BODY, 1.6)
	for s in BOTH:
		for i in [-28, 0, 28]:
			box(Vector3(20*s, 16, i), Vector3(2, 14, 6), TRIM)
			rim(Vector3(22*s, 15, i), X, 4, 1, 1.3, BRASS, 12)
	box(Y*31, Vector3(30, 2, 74), DARK)
	for i in [-20, 0, 20]:
		box(Vector3(0, 32, i), Vector3(14, 1.5, 14), TRIM, .48, Basis(Y, PI*.25))
		rod(Vector3(0, 32, i), Vector3(0, 34, i), 4.2, BRASS, 8)


func pedestal(altar: bool) -> void:
	var width := 73 if altar else 42
	box(Y*3, Vector3(width, 6, 42), DARK, 1.5)
	box(Y*7, Vector3(width-5, 3, 37), TRIM)
	for x: int in ([-22, 22] if altar else [0]):
		var p := X*x
		rod(p+Y*8, p+Y*13, 15, BODY, 8, 11)
		rod(p+Y*13, p+Y*36, 11, BODY, 8, 10)
		rod(p+Y*34, p+Y*40, 11, TRIM, 8, 16)
		for y in [14, 33]:
			rod(p+Y*y, p+Y*(y+2), 12, BRASS, 8)
	box(Y*41, Vector3(width, 5, 42), BODY, 1.5)
	box(Y*44, Vector3(width-5, 2, 37), RED if altar else TEAL)
	if altar:
		rod(Y*45, Y*50, 6, BRASS, 20, 13)
		rim(Y*51, Y, 13, 1.5, 3, BRASS)
		for s: int in BOTH:
			var p := X*26*s + Y*45
			rod(p, p+Y*10, 3, IVORY)
			rod(p+Y*10, p+Y*11.3, .52, IRON, 6)
	else:
		box(Vector3(0, 39, 21.5), Vector3(15, 5, 1), BRASS, .25)


func memorial() -> void:
	box(Y*3, Vector3(52, 6, 29), DARK, 1.45)
	box(Y*8, Vector3(46, 5, 23), TRIM)
	box(Y*29, Vector3(39, 39, 11), BODY, 2)
	rod(Vector3(0, 46, -5.25), Vector3(0, 46, 5.25), 19, BODY, 24)
	for s in BOTH:
		box(Vector3(s*17, 28, 5), Vector3(3, 38, 3), TRIM)
	rim(Vector3(0, 48, 6), Z, 12, 1.7, 2, TRIM, 24)
	box(Vector3(0, 48, 6), Vector3(10, 10, 2), DARK, .5, Basis(Z, PI*.25))
	for i in 5:
		box(Vector3(0, 17+3*i, 5.6), Vector3(14 + (i*7)%10, 1, .65), DARK, .2)


func cage() -> void:
	for y in [3, 53]:
		box(Y*y, Vector3(55, 6, 54), DARK)
		box(Y*(y+2), Vector3(56, 1, 55), IRON, .22)
	for s in BOTH:
		for i in range(-3, 4):
			rod(Vector3(25*s, 5, i*6), Vector3(25*s, 50, i*6), 1.1, STEEL, 8)
			rod(Vector3(i*6, 5, 25*s), Vector3(i*6, 50, 25*s), 1.1, STEEL, 8)
		for t in BOTH:
			box(Vector3(s*24, 28, t*24), Vector3(5, 46, 5), BODY)
		box(Vector3(s*18, 28, 25), Vector3(3, 46, 3), IRON)
	box(Vector3(18, 28, 27), Vector3(7, 7, 2), BRASS)
	rim(Y*61, Z, 7, 2, 2, IRON)


func stand(mannequin: bool) -> void:
	if mannequin:
		rod(Vector3.ZERO, Y*5, 21, DARK, 12, 18)
		rod(Y*5, Y*58, 3, BODY)
		rod(Y*32, Y*48, 9, BODY, 10, 13)
		oval(Y*49, Vector3(19, 6, 11), BODY)
		rod(Y*54, Y*57, 6, BRASS)
		oval(Y*62, Vector3(7, 8, 7), TRIM)
	else:
		for s in BOTH:
			box(Vector3(s*29, 3, 0), Vector3(9, 6, 38), DARK)
			box(Vector3(s*29, 31, -3), Vector3(5, 57, 6), BODY)
			beam(Vector3(s*29, 6, 15), Vector3(s*29, 27, -3), 4, 4, TRIM)
		box(Vector3(0, 8, 6), Vector3(60, 5, 15), BODY)
		box(Vector3(0, 50, 0), Vector3(64, 7, 5), DARK)
		for i in range(-3, 4):
			box(Vector3(i*8, 50, 6), Vector3(3, 6, 11), TRIM)
			stud(Vector3(i*8, 50, 11.5))


func target() -> void:
	for s in BOTH:
		beam(Vector3(18*s, 1, 5), Vector3(7*s, 51, -6), 4, 4, DARK)
	beam(Vector3(0, 1, -23), Vector3(0, 50, -6), 5, 5, BODY)
	rod(Y*43-Z*8, Y*43+Z*3, 25, STRAW, 28)
	rim(Y*43-Z*2, Z, 26, 1.4, 12, DARK, 28)
	for i in 5:
		rim(Y*43+Z*(3.1+i*.12), Z, 24-i*4.5, 4.49, .25, IVORY if i%2 else RED, 28)
	stud(Y*43+Z*3.5, 2, RED)


func bench() -> void:
	feet(16, 34, 22)
	box(Y*23, Vector3(41, 5, 91), BODY)
	box(Y*27, Vector3(35, 4, 71), IVORY, 1.6)
	for s in BOTH:
		box(Vector3(0, 29, 22*s), Vector3(38, 2, 5), OAK)
		box(Vector3(s*18, 33, -41), Vector3(4, 21, 5), DARK)
	rod(Vector3(-23, 39, -41), Vector3(23, 39, -41), 3.5, BRASS)


func bound_book() -> void:
	box(Y * 3, Vector3(24, 4, 17), IVORY, .25)
	for h in [.55, 5.45]:
		box(Y * h, Vector3(26, 1.1, 19), BODY, .33)
	rod(Vector3(-13, 3, 8.4), Vector3(13, 3, 8.4), 2.9, DARK, 10)
	for x in [-9, 9]:
		rim(Vector3(x, 3, 8.4), X, 3.1, .45, 1.2, BRASS, 10)


func vessel(narrow: bool) -> void:
	var neck := 3.2 if narrow else 6.1
	turned([Vector2(6.3,0),Vector2(7.4,.5),Vector2(8.7,3),Vector2(9.2,10),
		Vector2(8.6,13),Vector2(neck+.7,15),Vector2(neck,16.5),Vector2(neck,19),
		Vector2(neck+.9,19.5),Vector2(neck+.7,20),Vector2(neck-.68,20),
		Vector2(neck-.68,16),Vector2(7.6,12),Vector2(7.9,4),Vector2(6.2,1.4)],BODY,22)
	if not narrow:
		rim(Vector3(8.7, 12.5, 0), Z, 4.7, 1.7, 2.3, BODY, 14)


func pail() -> void:
	turned([Vector2(8.3,0),Vector2(10.5,14),Vector2(9.4,14),Vector2(7.2,1.5)],BODY,14)
	for h in [3, 12]:
		rim(Y * h, Y, 9.4 + h * .15, .95, 1.6, IRON, 12)
	for side in BOTH:
		rod(Vector3(side * 10, 12, 0), Vector3(side * 7, 19, 0), .85, IRON, 6)
	rod(Vector3(-7, 19, 0), Vector3(7, 19, 0), 1.22, DARK, 8)


func jewel(rough: bool) -> void:
	var ring := PackedVector3Array()
	var facets := 7 if rough else 12
	surface(BODY,Y)
	for steps: Vector3 in [Vector3(0,2,0),Vector3(5,11,.13),Vector3(6,11,.13),Vector3(10,6,0)]:
		var next := PackedVector3Array()
		for j in facets:
			var angle := TAU*j/facets+steps.z
			var r := steps.y*(1.+.22*sin(7.4*j) if rough else 1.)
			var p := Vector3(r*cos(angle),steps.x,-r*sin(angle))
			if rough:
				p += Vector3(steps.x*.24,.13*steps.x*cos(j*4.),r*.17)
			next.append(p)
		if not ring.is_empty():
			sides(ring,next)
		else:
			cap(next,-Y,false)
		ring = next
	cap(ring,Y,true)


func accessories(kind: String) -> void:
	match kind:
		"loose_bracelet":
			for i in 3:
				rim(Y*(1.+i*2.),Y,13.,1.8,2.,BODY,28)
			for i in 8:
				var a := TAU*i/8
				box(Vector3(13*sin(a),3.,13*cos(a)),Vector3(3.,5.,2.),TRIM,.45,Basis(Y,a))
		"loose_earring":
			rim(Vector3(0,1.,-7.),Y,5.,1.,1.3,BODY)
			rim(Vector3(0,1.,-.5),X,2.,.76,.84,TRIM)
			oval(Vector3(0,2.6,6.),Vector3(3.5,2.6,5.),BODY,11)
			rod(Vector3(0,2.,.5),Vector3(0,2.,3.),1.,TRIM)
		"loose_gem","loose_rough":
			jewel(kind=="loose_rough")
		"loose_sheet":
			for i in 3:
				box(Y*(.4+i*.62),Vector3(29,.56,42),BODY,.13,Basis(Y,.036*i))
		"loose_block":
			box(Y*7.,Vector3(27,14,18),BODY,1.05)
		"loose_branch":
			var p := Vector3(0,3,-23)
			for i in 5:
				var q := p+Vector3(2*sin(i*2.2),.35,10.)
				rod(p,q,3.-.47*i,BODY,10,2.56-.47*i)
				if i in [2,3]:
					rod(p,p+Vector3(-9 if i==2 else 13,2.5,11),1.74,DARK,9,.48)
				p = q
		"loose_jug":
			turned([Vector2(6,0),Vector2(7,1),Vector2(10,5),Vector2(11,11),Vector2(10,15),
				Vector2(5,20),Vector2(4,24),Vector2(5.3,25),Vector2(5.2,26),Vector2(3.6,26),
				Vector2(3.2,22),Vector2(8,15),Vector2(9.5,10),Vector2(8,5),Vector2(5,2)],BODY)
			var p := Vector3(4,22,0)
			for i in 10:
				var a := (i+1.)*PI/11.
				var next := Vector3(4+7*a/PI+8*sin(a),17+5*cos(a),0)
				rod(p,next,1.13,TRIM)
				p = next
		"loose_flask":
			oval(Y*11,Vector3(10,11,5.5),BODY,17)
			rod(Y*20,Y*24,3.3,TRIM,12,2.8)
			rim(Y*24,Y,3.2,1.,1.,BODY)
			rod(Y*24,Y*26,2.3,DARK)
		"loose_backpack":
			for s in BOTH:
				var p := Vector3(s*10,36,-8)
				for j in 12:
					var a := PI*(j+1)/12.
					var q := Vector3(s*(10+2*sin(a)),22+14*cos(a),-8-9*sin(a))
					beam(p,q,3.6,1.26,DARK,.23)
					p = q
				box(Vector3(s*10,18,12),Vector3(3,24,2),DARK)
				box(Vector3(s*10,20,13.3),Vector3(4.,3.3,1.2),BRASS)
		"loose_powder":
			rim(Y*29,Y,8,1.5,2,DARK)
			for j in 24:
				oval(Vector3(6*cos(2.4*j),31+j%2,6*sin(2.4*j)),Vector3(1.35,1.22,1.32),BODY,6)
		"loose_pants":
			for s in BOTH:
				box(Vector3(8*s,3.3,-19),Vector3(13,5,2),TRIM)
			box(Vector3(0,4,15.5),Vector3(32,6.7,3),DARK)
		"loose_gloves":
			for s in BOTH:
				for i in 5:
					var p := Vector3(s*(6.5+1.88*i),2,1)
					var t := p+Vector3(s*(i-3)*.67,0,11.-absf(i-2.)*1.46)
					rod(p,t,1.26,BODY,9,.85)
					oval(t,Vector3.ONE*.86,BODY,8)
				box(Vector3(s*10,2,-10),Vector3(11,4,3),TRIM)
		"loose_hide":
			rod(Vector3(-21,6,-9),Vector3(21,6,-9),6,BODY,22)
			for s in BOTH:
				rim(Vector3(21*s,6,-9),X,4,.76,1,TRIM)


func restraint() -> void:
	# Bolted eye, alternating interlocked links and a broad hinged cuff.
	box(Y*1.2,Vector3(16,2.4,16),DARK,.55)
	for x in BOTH:
		for z in BOTH:
			rod(Vector3(x*6,2,z*6),Vector3(x*6,3,z*6),.94,STEEL,6)
	rim(Y*4,X,3.8,1.1,1.4,BODY,16)
	for i in 9:
		var t := (i+1.)/10.
		var p := Vector3(35.*t,3.55+sin(t*PI)*.92,5.*sin(PI*t))
		rim(p,Y if i%2 else Z,2.82,.72,.78,BODY,14)
	rim(Vector3(40,3,0),Y,5.6,.86,5.,BODY)
	for h in [1.,5.]:
		rim(Vector3(40,h,0),Y,5.9,.83,.62,TRIM)
	box(Vector3(45,3,0),Vector3(2,4,3),IRON,.22)


func instrument() -> void:
	# A bank of flue pipes with a stepped chest and a separate key bed.
	for s in BOTH:
		box(Vector3(s*22,4,0),Vector3(9,8,24),DARK)
		box(Vector3(s*22,20,0),Vector3(5,32,19),BODY)
		beam(Vector3(s*22,14,8),Vector3(s*22,27,16),3,3,TRIM)
	box(Y*17,Vector3(42,24,16),BODY)
	for y in [7,24,30]:
		box(Y*y,Vector3(51,3,20),TRIM)
	box(Vector3(0,26,12),Vector3(48,2,11),DARK)
	for i in 15:
		var x := (i-7)*2.92
		var top := 44.+absf(x)*.86
		rod(Vector3(x,31,-2),Vector3(x,top,-2),1.32,BODY,12)
		rim(Vector3(x,top,-2),Y,1.48,.37,1.,BRASS,12)
		box(Vector3(x,27.5,12),Vector3(2.8,1.4,10),IVORY,.15)
		if not distant:
			box(Vector3(x,35,-.72),Vector3(1.45,.65,.2),DARK,.05)
			if i%7 not in [2,6]:
				box(Vector3(x+1.46,28.45,10),Vector3(1.42,1.1,5.8),DARK,.12)


func mounted_fixture(siege: bool) -> void:
	if siege:
		for s in BOTH:
			box(Vector3(52*s,12,0),Vector3(18,17,174),BODY,1.25)
			box(Vector3(52*s,40,-19),Vector3(16,64,20),TRIM)
			for t in BOTH:
				beam(Vector3(52*s,19,60*t),Vector3(52*s,58,-19),11,11,DARK)
				rim(Vector3(64*s,18,59*t),X,18,5,8,IRON)
				for i in 4:
					box(Vector3(64*s,18,59*t),Vector3(6,31,3),BODY,.45,Basis(X,i*PI*.25))
				if s>0:
					box(Vector3(0,14,69*t),Vector3(92,12,14),BODY)
			rim(Vector3(61*s,61,-19),X,10,3,4,BRASS)
		rod(Vector3(-65,61,-19),Vector3(65,61,-19),6,IRON)
		beam(Vector3(0,34,69),Vector3(0,90,-103),12,13,BODY)
		oval(Vector3(0,92,-101),Vector3(16,6,20),DARK)
		rim(Vector3(0,94,-101),Y,15,2,6,IRON)
	else:
		rod(Vector3.ZERO,Y*3,13,BODY,8,12)
		rim(Y*2,Y,13.2,1.3,2,IRON,8)
		rod(Y*3,Y*27,3.8,DARK,10,2.1)
		for s in BOTH:
			beam(Y*24,Y*29+X*s*9,3,3,TRIM)
			beam(Y*29+X*s*9,Y*42+X*s*6,3,2,STEEL)
		oval(Y*34,Vector3(3,14,1.8),BODY)
		lozenge_face()


func lozenge_face() -> void:
	box(Vector3(0,30,3),Vector3(5,5,2),BRASS,.45,Basis(Z,PI*.25))

# A prepared serving has a shallow turned trencher. Nothing is placed on
# a table unless the reader supplies the corresponding item and its host.
func serving(kind: String) -> void:
	const CRUST := Color(.52,.23,.064,.34)
	const CURD := Color(.84,.59,.204,.34)
	const PITH := Color(.96,.83,.587,.34)
	const SKIN := Color(.209,.334,.331,.34)
	const SILVER := Color(.532,.633,.58,.34)
	const ROSE := Color(.68,.23,.151,.34)
	match kind:
		"loose_plate","loose_meal":
			var plate := kind=="loose_plate"
			turned([Vector2(8,0),Vector2(8.5,.25),Vector2(8.5,.69),Vector2(11.,1.),
				Vector2(13.6,2.17),Vector2(14.,2.9),Vector2(13.7,3.13),Vector2(12.86,3.15),
				Vector2(12.34,2.7),Vector2(10.5,1.87),Vector2(8.,1.6)],BODY if plate else OAK,36)
			rim(Y*3.14,Y,13.52,.26,.13,TRIM if plate else CRUST,36)
			if plate:
				return
			oval(Y*2.86,Vector3(9.65,2.,9.43),CRUST,28)
			var rng := RandomNumberGenerator.new()
			rng.seed = hash(kind)
			for i in (6 if distant else 28):
				var a := i*2.39996
				var r := sqrt(float(i)/28.)*8.38
				var pos := Vector3(cos(a)*r,4.6-.023*r*r,sin(a)*r)
				var paint: Color = [BODY,CRUST,CURD,ROSE][rng.randi_range(0,3)]
				oval(pos,Vector3(2.4,1.48,1.68)*rng.randf_range(.72,1.21),paint,10,Basis(Y,a)*Basis(X,.24*cos(a)))
		"loose_egg":
			oval(Y*4.,Vector3(4,4,5.39),PITH,28)
			oval(Vector3(0,4,1.4),Vector3(3.64,3.64,4.52),PITH,24)
		"loose_cheese":
			turned([Vector2(9.,0),Vector2(10.,.5),Vector2(10.4,1.4),Vector2(10.6,5.2),
				Vector2(10.2,7.5),Vector2(9.4,8.),Vector2(8.2,8.1)],CURD,32)
			for h in [.66,6.94]:
				rim(Y*h,Y,10.36,.54,.41,CRUST,32)
			if not distant:
				for j in 13:
					var a := j*TAU/13.
					oval(Vector3(6.6*cos(a),8.04,6.6*sin(a)),Vector3(.29,.18,.59),BODY,9,Basis(Y,-a))
		"loose_fish":
			oval(Vector3(1.7,4.4,0),Vector3(17,4.4,6.8),SILVER,28)
			oval(Vector3(.6,4.12,-2.4),Vector3(14.1,3.98,4.94),SKIN,24)
			for side in BOTH:
				oval(Vector3(-15.8,4.,2.04*side),Vector3(6.6,1.,2.4),SKIN,18,Basis(Y,side*.44))
				oval(Vector3(5.,7.02,side*3.4),Vector3(5.,.49,2.1),SKIN,14,Basis(Y,side*.27))
			oval(Vector3(13.7,7.22,-.75),Vector3(1.1,.58,1.14),PITH)
			oval(Vector3(13.82,7.64,-.75),Vector3(.67,.37,.68),Color(.038,.052,.04,.34))
			if not distant:
				for j in range(-8,8):
					var x := j*1.43
					var h := 4.29*sqrt(1.-pow((x-1.7)/17.,2.))
					oval(Vector3(x,4.49+h,.31),Vector3(1.18,.21,1.08),SILVER,9,Basis(Y,.52))
		"loose_fillet","loose_meat":
			var cut := kind=="loose_fillet"
			var width := 5.4 if cut else 9.8
			oval(Vector3(0,2.48,0),Vector3(12.,2.48,width),ROSE,24)
			oval(Vector3(5.43,2.3,1.2),Vector3(9.1,2.23,width*.75),BODY,22)
			if not distant:
				for j in range(-4,5):
					var x := j*2.
					var y := 2.5+2.42*sqrt(1.-pow(x/12.,2.))
					oval(Vector3(x,y,0),Vector3(.19,.16,width*.43),PITH,9,Basis(Y,.37*sin(j)))
