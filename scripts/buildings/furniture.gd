extends "res://scripts/buildings/mesh.gd"


func draw(kind: String) -> bool:
	match kind:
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
	for i in range(-4, 5):
		var rot := Basis(X, i*.25)
		box(c+rot.y*21, Vector3(61, 3, 5.45), BODY, .35, rot)
		for s in BOTH:
			box(c+rot.y*22.9+X*s*21, Vector3(5, 1.25, 5.95), IRON, .18, rot)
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
	rod(Vector3.ZERO, Y * 3, 6.3, DARK, 14, 8.7)
	rod(Y * 3, Y * 12, 8.7, BODY, 14, 9.2)
	rod(Y * 12, Y * 16, 9.2, BODY, 14, neck)
	rod(Y * 16, Y * 19, neck, TRIM, 14)
	rim(Y * 19.4, Y, neck + 1.1, 1.6, 1.4, TRIM, 14)
	if not narrow:
		rim(Vector3(8.7, 12.5, 0), Z, 4.7, 1.7, 2.3, BODY, 14)


func pail() -> void:
	rod(Vector3.ZERO, Y * 14, 8.3, BODY, 12, 10.5)
	for h in [3, 12]:
		rim(Y * h, Y, 9.4 + h * .15, .95, 1.6, IRON, 12)
	for side in BOTH:
		rod(Vector3(side * 10, 12, 0), Vector3(side * 7, 19, 0), .85, IRON, 6)
	rod(Vector3(-7, 19, 0), Vector3(7, 19, 0), 1.22, DARK, 8)
