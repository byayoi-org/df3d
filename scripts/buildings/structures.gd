extends "res://scripts/buildings/mesh.gd"

# A natural floor occupies two of eight voxel rows (built slabs use .24).
# Its underside can protrude another .069 tile with visual displacement.
const MAX_HEIGHT := 1.0 - 2.0 / 8.0 - .07
const AXLE_HEIGHT := 30.0
const GEAR_HEIGHT := 43.0
const TOOTH_PITCH := TAU / 16


func draw(kind: String) -> bool:
	match kind:
		"trap": plate()
		"gear_assembly": gear()
		"gear_teeth", "gear_teeth_long": gear_teeth(kind == "gear_teeth_long")
		"gear_pinion": pinion()
		"gear_upper", "gear_lower": spindle(kind == "gear_upper")
		"axle_horizontal", "axle_vertical": axle(kind == "axle_vertical")
		"windmill": mill()
		"water_wheel": wheel()
		"rollers": rollers()
		"screw_pump": pump()
		"grate_floor", "grate_wall", "bars_floor", "bars_vertical": grille(kind)
		"floodgate": floodgate()
		"support": pillar()
		"bridge": deck()
		"farmplot": furrows()
		"wagon": cart()
		"tradedepot": market()
		"construction": scaffold()
		_: return false
	return true


func plate() -> void:
	# Only a generic building class is available in the packet.
	box(Y*2, Vector3(73, 4, 73), SLATE, 1.7)
	rod(Y*4, Y*6, 32, IRON, 16)
	rim(Y*6, Y, 31, 4, 2, BRASS, 16)
	rod(Y*6, Y*7.5, 25, BODY, 8)
	box(Y*7.5, Vector3(21, 1.7, 21), IRON, .6, Basis(Y, PI*.25))
	rod(Y*8, Y*9, 7, BRASS, 8)
	for i in BOTH:
		for j in BOTH:
			var p := Vector3(30*i, 4, 30*j)
			rod(p, p+Y*2, 3, STEEL, 6)


func gear() -> void:
	for s in BOTH:
		box(Vector3(s*28, 5, 0), Vector3(10, 10, 71), DARK)
		for z in [-23, 23]:
			box(Vector3(s*28, 13, z), Vector3(13, 7, 13), IRON)
	box(Y*14, Vector3(69, 7, 16), BODY)
	var p := Y*GEAR_HEIGHT
	rod(Y*16, p+Y*15, 8, IRON)
	rim(p, Y, 44, 8, 10, BRASS, 32)
	rim(p+Y*5, Y, 42.5, 5, 2, IRON, 32)
	for i in 8:
		var rot := Basis(Y, TAU*i/8)
		box(p+rot.z*23, Vector3(7, 6, 30), STEEL, .65, rot)
		var q := p+Y*6+rot.z*40
		rod(q, q+Y*1.5, 1.6, BRASS, 6)
	rod(p-Y*7, p+Y*9, 12, BRASS, 10)
	rod(p+Y*13, p+Y*18, 7, STEEL, 8, 6)


func gear_teeth(meshing: bool) -> void:
	# One quadrant. Only teeth facing another wheel cross the tile boundary.
	# At the 50-unit pitch radius, a half-pitch offset fits a 9-wide tooth
	# between its neighbours even without the close-up bevels.
	var tip := 53.9 if meshing else 49.5
	const ROOT := 41.5
	for i in range(-2, 2):
		var rot := Basis(Y, TOOTH_PITCH*i)
		box(Y*GEAR_HEIGHT+rot.z*((ROOT+tip)*.5), Vector3(9, 9.6, tip-ROOT), BRASS, .6, rot)


func pinion() -> void:
	# The horizontal shaft drives the underside of the rim, clear of the spokes.
	var p := Y*AXLE_HEIGHT
	rod(p+Z*36, p+Z*50, 7, IRON, 10)
	rod(p+Z*37, p+Z*46, 7.4, BRASS, 16)
	for i in 10:
		var rot := Basis(Z, TAU*i/10)
		box(p+Z*41.5+rot.y*7.25, Vector3(3, 1.5, 9), STEEL, .25, rot)
	rod(p+Z*46, p+Z*49, 8, IRON)


func spindle(upper: bool) -> void:
	if upper:
		rod(Y*(GEAR_HEIGHT+13), Y*(100*MAX_HEIGHT), 7, STEEL, 10)
		rod(Y*(GEAR_HEIGHT+14), Y*(GEAR_HEIGHT+21), 9, BRASS)
	else:
		# The upper storey owns the coupling through its floor opening.
		rod(Y*(100*(MAX_HEIGHT-1)), Y*18, 7, STEEL, 10, 6)
		rod(-Y*9, -Y*3, 9, BRASS)


func axle(vertical: bool) -> void:
	var axis := Y if vertical else Z
	var p := Y * (50.0 if vertical else AXLE_HEIGHT)
	rod(p-axis*50, p+axis*50, 7, BODY, 10)
	for s in BOTH:
		if vertical and s < 0:
			continue # The foot already surrounds this end.
		# Half-sleeves join flush at the common face of successive tiles.
		var q: Vector3 = p + axis*47*s
		rim(q, axis, 9.5, 3.5, 6, IRON, 12)
		rim(q, axis, 10, 1.5, 1.6, BRASS, 12)
	if vertical:
		rim(Y*7, Y, 18, 10, 14, DARK, 8)
		rim(Y*13, Y, 19, 4, 3, IRON, 8)
	else:
		box(Y*3, Vector3(49, 6, 22), DARK)
		for s in BOTH:
			beam(Vector3(19*s, 6, 0), Vector3(10*s, AXLE_HEIGHT, 0), 7, 8, BODY)
		rim(p, Z, 14, 6.8, 13, BRASS, 12)


func mill() -> void:
	# Four sails spread over a 3 x 3 footprint in a single storey.
	for i in 4:
		var rot := Basis(Y, i*PI*.5)
		beam(rot*Vector3(34, 4, 34), rot*Vector3(12, 57, 12), 10, 10, DARK)
		beam(rot*Vector3(34, 6, 34), rot*Vector3(-14, 45, 14), 6, 6, BODY)
		box(rot*Vector3(0, 6, 33), Vector3(79, 12, 13), BODY, 1.2, rot)
	rod(Vector3.ZERO, Y*68, 10, OAK)
	rod(Y*51, Y*61, 27, BODY, 8)
	rod(Y*59, Y*64, 21, IRON)
	for i in 4:
		var rot := Basis(Y, i*PI*.5+.28)
		beam(rot*Vector3(0, 72, 0), rot*Vector3(0, 72, 136), 5, 5, OAK)
		# Each canvas panel is pitched across its spar.
		var pitch := rot * Basis(Z, .29)
		for j in 6:
			var p := rot * Vector3(0, 72, 49 + j*15)
			box(p + pitch.x*17, Vector3(31, 1.4, 14.95), RED if j==5 else IVORY, .32, pitch)
			box(p + pitch.x*16 - rot.z*7, Vector3(36, 2.2, 1.9), OAK, .36, pitch)
		beam(rot*Vector3(31, 81, 42), rot*Vector3(31, 81, 132), 3, 3, OAK)
	rod(Y*65, Y*80, 14, DARK)
	rod(Y*78, Y*83, 13, BRASS, 12, 9)
	rod(Y*83, Y*86, 6, IRON, 8)


func wheel() -> void:
	for x in [-40, 40]:
		box(Vector3(x, 4, 0), Vector3(9, 8, 294), DARK)
		for s in BOTH:
			beam(Vector3(x, 6, s*49), Vector3(x, 46, 0), 8, 8, BODY)
		rim(Vector3(x, 46, 0), X, 12, 5, 10, IRON, 12)
	var p := Y*46
	for x in [-28, 28]:
		rim(p+X*x, X, 43, 5, 6, BODY, 32)
		rim(p+X*x, X, 44, 2, 7, IRON, 32)
		for i in 4:
			var d := Basis(X, PI*i/4)*Y*40
			beam(p+X*x-d, p+X*x+d, 3, 4, BODY)
	rod(p-X*48, p+X*48, 7, BRASS)
	for i in 16:
		var rot := Basis(X, TAU*i/16)
		box(p+rot.y*42, Vector3(55, 8, 4), OAK, .6, rot)


func rollers() -> void:
	for s in BOTH:
		box(Vector3(39*s, 7, 0), Vector3(8, 14, 99), DARK)
	for i in range(-2, 3):
		var p := Vector3(0, 10, 20*i)
		rod(p-X*35, p+X*35, 8.5, STEEL, 12)
		for s in BOTH:
			rod(p+X*32*s, p+X*36*s, 9, IRON)
			rod(p+X*43*s, p+X*45*s, 4, BRASS, 8)


func pump() -> void:
	for s in BOTH:
		box(Vector3(s*27, 5, 0), Vector3(11, 10, 182), DARK)
		box(Vector3(0, 10, s*76), Vector3(63, 9, 16), BODY)
		box(Vector3(s*26, 28, -65), Vector3(8, 38, 10), BODY)
	var a := Vector3(0, 30, 77)
	var b := Vector3(0, 51, -74)
	var axis := a.direction_to(b)
	var basis := frame(axis)
	rod(a, b, 9, IRON, 14)
	# Sweep one continuous brass spiral along the inclined cylinder.
	var previous := PackedVector3Array()
	var segments := 60 if distant else 160
	surface(BRASS, axis)
	for i in segments+1:
		var t := float(i)/segments
		var p := a.lerp(b, t)
		var rot := basis * Basis(Z, t*TAU*5)
		var inner := p + rot.y*8
		var outer := p + rot.y*18
		var d := axis*1.45
		var section := PackedVector3Array([inner+d, outer+d, outer-d, inner-d])
		if i == 0:
			cap(section, rot.x, false)
		else:
			sides(previous, section)
		if i == segments:
			cap(section, -rot.x, true)
		previous = section
	for t in [.04, .92]:
		rim(a.lerp(b, t), axis, 23, 4, 15, IRON)
	box(Vector3(0, 49, -79), Vector3(53, 25, 22), BODY, 2)
	rod(Vector3(-40, 54, -79), Vector3(40, 54, -79), 5, BRASS)
	rim(Vector3(35, 54, -79), X, 19, 3, 5, IRON)
	for i in 3:
		var d := Basis(X, i*PI/3)*Z*17
		var q := Vector3(35, 54, -79)
		beam(q-d, q+d, 3, 3, STEEL)


func grille(kind: String) -> void:
	var floor_panel := kind.ends_with("_floor")
	var rot := Basis(X, -PI*.5) if floor_panel else Basis.IDENTITY
	var c := Y*(4 if floor_panel else 50)
	for s in BOTH:
		box(c+rot.x*46*s, Vector3(7, 99, 8), IRON, .65, rot)
		box(c+rot.y*46*s, Vector3(86, 7, 8), IRON, .65, rot)
		for t in BOTH:
			var p: Vector3 = c+rot*Vector3(46*s, 46*t, 4)
			rod(p, p+rot.z*1.5, 2, BRASS, 6)
	for i in range(-3, 4):
		box(c+rot.x*12*i, Vector3(4, 86, 4), STEEL, .55, rot)
		if kind.begins_with("grate"):
			box(c+rot.y*12*i-rot.z, Vector3(86, 4, 4), STEEL, .55, rot)


func floodgate() -> void:
	for i in range(-3, 4):
		box(Vector3(i*12, 45, 0), Vector3(11.9, 90, 11), BODY)
	for s in BOTH:
		box(Vector3(45*s, 49, 0), Vector3(10, 98, 20), DARK, 1)
		for y in [13, 70]:
			box(Vector3(0, y, 6*s), Vector3(84, 6, 3), IRON)
			for x in [-34, -12, 12, 34]:
				rod(Vector3(x, y, 7*s), Vector3(x, y, 9*s), 1.6, BRASS, 8)
	box(Y*94, Vector3(100, 10, 22), TRIM, 1.2)
	rim(Y*41+Z*6, Z, 14, 3, 4, BRASS)


func pillar() -> void:
	for y in [0, 85]:
		box(Y*(y+7.5), Vector3(50, 15, 50), DARK, 2)
		rod(Y*(y+5), Y*(y+11), 28, TRIM, 8)
	rod(Y*15, Y*85, 18, BODY, 12)
	for i in 12:
		var p := Basis(Y, i*TAU/12).z*17
		rod(p+Y*16, p+Y*84, 2, TRIM, 6)
	for y in [15, 78]:
		rod(Y*y, Y*(y+7), 22, TRIM, 12)


func deck() -> void:
	for s in BOTH:
		box(Vector3(34*s, 3, 0), Vector3(12, 6, 100), DARK)
	for i in 5:
		var z := 20*i-40
		box(Vector3(0, 9, z), Vector3(100, 7, 19.9), BODY)
		for s in BOTH:
			var p := Vector3(s*34, 12.5, z)
			rod(p, p+Y*1.25, 2.4, IRON, 6)


func soil_height(x: float, z: float) -> float:
	# Both coordinates are periodic so adjacent modules meet without a step.
	var u := x*TAU*.01
	var v := z*TAU*.01
	var ridge := cos(5*u + .23*sin(v*2+u) + .15*cos(v*3-u))
	return 4.6 + 2.6*ridge + .48*sin(u*9-v*5) + .35*cos(v*7+u*4)


func furrows() -> void:
	# The packet has a plot extent but no crop or growth information.
	const EARTH := Color(.34,.205,.123,1)
	var nx := 20 if distant else 40
	var nz := 4 if distant else 16
	surface(EARTH, Z)
	for j in nz+1:
		for i in nx+1:
			var x := 100.0*i/nx-50
			var z := 100.0*j/nz-50
			var h := soil_height(x,z)
			var normal := Vector3(soil_height(x-1,z)-soil_height(x+1,z), 2, soil_height(x,z-1)-soil_height(x,z+1))
			tool.set_normal(normal.normalized())
			if i and j:
				for k in [-nx-2, -nx-1, 0, -nx-2, 0, -1]:
					tool.add_index(count+k)
			vertex(Vector3(x,h,z))
	for s: int in BOTH:
		for i in nx:
			var x := s*(100.0*i/nx-50)
			var a := Vector3(x,0,50*s)
			var b := a+X*(s*100.0/nx)
			quad(a+Y*soil_height(a.x,a.z), b+Y*soil_height(b.x,b.z), b, a)
		for j in nz:
			var z := s*(50-100.0*j/nz)
			var a := Vector3(50*s,0,z)
			var b := a-Z*(s*100.0/nz)
			quad(a+Y*soil_height(a.x,a.z), b+Y*soil_height(b.x,b.z), b, a)
	if distant:
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("farmplot")
	for i in 40:
		var x := rng.randf_range(-46,46)
		var z := rng.randf_range(-46,46)
		var p := Vector3(x,soil_height(x,z),z)
		oval(p, Vector3(2.1,1.5,2.6)*rng.randf_range(.4,1.25), EARTH, 5)


func cart() -> void:
	for z in [-57, 57]:
		rod(Vector3(-73, 25, z), Vector3(73, 25, z), 4, IRON)
		for x in [-63, 63]:
			var p := Vector3(x, 25, z)
			rim(p, X, 24, 5, 6, BODY)
			rim(p, X, 25, 1.6, 7, IRON)
			for i in 5:
				var d := Basis(X, i*PI/5)*Y*21
				beam(p-d, p+d, 3, 3, TRIM)
			rod(p-X*6, p+X*6, 6, BRASS)
	box(Y*32, Vector3(110, 10, 166), DARK)
	for s in BOTH:
		for i in 3:
			box(Vector3(52*s, 42+i*10, 0), Vector3(6, 9.6, 164), BODY)
			box(Vector3(0, 42+i*10, 79*s), Vector3(98, 9.6, 6), BODY)
		for z in [-74, 0, 74]:
			box(Vector3(56*s, 51, z), Vector3(4, 42, 6), IRON)


func market() -> void:
	# Two awnings flank a clear aisle so the trade floor stays visible.
	box(Y*4, Vector3(488, 8, 486), BODY, 2)
	for s in BOTH:
		for z in [-176, 176]:
			for x in [84, 210]:
				box(Vector3(s*x, 43, z), Vector3(8, 70, 8), OAK)
				box(Vector3(s*x, 14, z), Vector3(16, 12, 16), SLATE)
			beam(Vector3(s*75, 70, z), Vector3(s*147, 89, z), 5, 6, OAK)
			beam(Vector3(s*147, 89, z), Vector3(s*219, 70, z), 5, 6, OAK)
		for j in range(-5, 6):
			var paint := IVORY if j%2 else RED
			for d in BOTH:
				var rot := Basis(Z, -d*.26)
				box(Vector3(147*s+d*37, 81, 36*j), Vector3(77, 3, 36), paint, .7, rot)
				box(Vector3(147*s+d*74, 66, 36*j), Vector3(3, 12, 35), paint)
		box(Vector3(147*s, 91, 0), Vector3(6, 5, 405), OAK)
		box(Vector3(142*s, 24, 0), Vector3(54, 32, 258), DARK)
		box(Vector3(142*s, 42, 0), Vector3(61, 5, 266), TRIM)


func scaffold() -> void:
	for s in BOTH:
		for t in BOTH:
			box(Vector3(39*s, 31, 39*t), Vector3(5, 62, 5), OAK)
		beam(Vector3(39*s, 7, -39), Vector3(39*s, 53, 39), 3, 5, OAK)
		box(Vector3(0, 48, 39*s), Vector3(90, 5, 15), BODY)


func mark_corners() -> void:
	for s in BOTH:
		for t in BOTH:
			box(Vector3(34*s, 1, 41*t), Vector3(17, 2, 3), BRASS)
			box(Vector3(41*s, 1, 32*t), Vector3(3, 2, 15), BRASS)
