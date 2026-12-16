extends "res://scripts/buildings/joinery.gd"

# The order is the DF workshop/furnace subtype order. A custom station only
# supplies an occupied base and a mounting surface until its form is known.
const SHOPS := ["saw","press","dressing_bed","turning_bench","lapidary","forge","magma_forge",
	"long_bench","wheel_stand","trestles","butcher_block","stretch_frame","tannery","cutting_table",
	"drain_table","distillery","loom","mill","kennels","oven","ashery","dyeworks","millstone","","tool_bench"]
const FIRES := ["charcoal","smelter","glass_oven","kiln","magma_smelter","magma_glass","magma_kiln",""]
const STOCK := ["saw","forge","distillery","loom","mill","oven","kiln"]
const LEDGE := .305


static func model(sub: int, furnace: bool) -> String:
	var names := FIRES if furnace else SHOPS
	if sub<0 or sub>=names.size() or names[sub]=="":
		return ""
	return names[sub] if names[sub] in STOCK else "station_"+names[sub]


static func ledge(span: Vector2) -> Rect2:
	var width := minf(1.42,span.x*.84)
	var depth := minf(.52,span.y*.24)
	return Rect2(-width*.5,span.y*.33-depth*.5,width,depth)


func draw(key: String) -> bool:
	match key:
		"ledge":
			# Nominal size 100 x 100 x 100. The top and feet are the datum
			# planes used by the host and by the inventory support allocator.
			for side in BOTH:
				box(Vector3(42*side,44,0),Vector3(10,88,80),DARK,1.)
				box(Vector3(42*side,6,0),Vector3(15,12,94),TRIM)
				beam(Vector3(42*side,47,0),Vector3(18*side,88,0),9,10,BODY)
			box(Y*29,Vector3(90,8,12),BODY)
			box(Y*94,Vector3(100,12,100),BODY,1.)
		"press":
			frame_press()
		"dressing_bed","butcher_block","drain_table","cutting_table","tool_bench","long_bench":
			worktop(key)
		"turning_bench","lapidary","wheel_stand","millstone":
			wheels(key)
		"trestles","stretch_frame","kennels":
			staging(key)
		"tannery","ashery","dyeworks":
			tubs(key)
		"charcoal","smelter","glass_oven","magma_smelter","magma_glass","magma_kiln","magma_forge":
			hearth(key)
		_:
			return false
	return true


func frame_press() -> void:
	for s in BOTH:
		box(Vector3(s*42,5,0),Vector3(19,10,73),DARK)
		box(Vector3(s*42,58,0),Vector3(11,112,13),BODY)
		for t in BOTH:
			beam(Vector3(42*s,6,28*t),Vector3(42*s,44,4*t),6,6,TRIM)
		box(Vector3(45*s,97,0),Vector3(9,15,22),IRON)
	for h in [14,97]:
		box(Y*h,Vector3(111,13,20),TRIM)
	rod(Y*18,Y*23,35,OAK,24)
	rim(Y*35,Y,32,4,26,BODY)
	for h in [26,44]:
		rim(Y*h,Y,33,2,4,IRON)
	rod(Y*41,Y*53,27,OAK,24)
	rod(Y*53,Y*120,7,IRON,12)
	for i in range(8 if distant else 16):
		rim(Y*(54+i*(8 if distant else 4)),Y,8.5,2.,2.,STEEL,12)
	rod(Vector3(-39,118,0),Vector3(39,118,0),3,OAK)


func worktop(key: String) -> void:
	var wide := 87. if key=="long_bench" else (40. if key=="butcher_block" else 65.)
	var stone := key in ["dressing_bed","drain_table"]
	for s in BOTH:
		var x: float = (wide-11)*s
		for t in BOTH:
			box(Vector3(x,18,24*t),Vector3(13,36,13),SLATE if stone else BODY,1.1)
		box(Vector3(x,32,0),Vector3(15,9,70),DARK)
		box(Vector3(0,13,22*s),Vector3(wide*2-19,6,6),TRIM)
	if key=="butcher_block":
		for i in 5:
			box(Vector3(i*16-32,46,0),Vector3(15.9,21,69),OAK,.48)
		for side in BOTH:
			box(Vector3(40*side,47,0),Vector3(2,8,71),IRON)
			box(Vector3(0,47,35*side),Vector3(82,8,2),IRON)
	elif key=="drain_table":
		box(Y*39,Vector3(130,7,66),SLATE)
		for s in BOTH:
			box(Vector3(s*61,45,0),Vector3(8,11,68),SLATE)
		for i in range(-5,6):
			box(Vector3(10*i,46,0),Vector3(8.2,6.5,63),OAK,.35,Basis(X,.055))
		box(Vector3(0,44,-35),Vector3(130,14,5),SLATE)
	elif key=="dressing_bed":
		box(Y*42,Vector3(130,13,71),SLATE,1.25)
		for i in range(-2,3):
			box(Vector3(23*i,52,0),Vector3(12,7,65),DARK,.86)
			box(Vector3(23*i,53,-28),Vector3(7,18,6),IRON)
	else:
		for i in 6:
			box(Vector3(0,40,i*11-27.5),Vector3(2*wide,8,10.95),BODY,.38)
		if key=="cutting_table":
			for s in BOTH:
				box(Vector3(56*s,55,-29),Vector3(5,40,6),DARK)
			rod(Vector3(-61,68,-29),Vector3(61,68,-29),4,OAK)
			for i in range(-10,11):
				box(Vector3(i*5,44.,31),Vector3(.5,.18,3 if i%5 else 6),BRASS,.05)
		else:
			for s in BOTH:
				var p := Vector3((wide-19)*s,43,0)
				box(p,Vector3(8,18,13),IRON)
				rod(p+Z*3,p+Z*38,2.2,STEEL)
				rod(p+Z*37-Y*9,p+Z*37+Y*9,1.6,OAK)
			if key=="tool_bench":
				box(Vector3(0,63,-30),Vector3(121,43,6),TRIM)
				for i in range(-6,7):
					rod(Vector3(i*8,74,-28),Vector3(i*8,75,-17),1.35,IRON,8)


func wheels(key: String) -> void:
	if key=="millstone":
		for side in BOTH:
			box(Vector3(54*side,52,0),Vector3(12,104,14),BODY)
			box(Vector3(54*side,5,0),Vector3(16,10,91),TRIM)
		for h in [13,38]:
			rod(Y*(h-10),Y*(h+10),46,SLATE,36)
			rim(Y*h,Y,47,1.8,4,IRON)
		box(Y*97,Vector3(132,10,17),BODY)
		rod(Y*45,Y*114,7,IRON)
		for side in BOTH:
			box(Vector3(side*18,70,0),Vector3(5,35,38),OAK,.5,Basis(Z,-side*.51))
			box(Vector3(0,70,side*18),Vector3(51,31,5),TRIM)
		return
	furniture("bench")
	if key=="turning_bench":
		for s in BOTH:
			box(Vector3(s*37,64,-5),Vector3(8,36,27),DARK)
		rod(Vector3(-54,74,-5),Vector3(49,74,-5),3.1,IRON)
		for x in [-47,-27,27]:
			rod(Vector3(x-3,74,-5),Vector3(x+3,74,-5),14 if x==-47 else 7,BRASS)
		box(Vector3(0,58,13),Vector3(73,6,5),OAK)
	elif key=="lapidary":
		rod(Y*50,Y*61,23,IRON,24,16)
		rod(Y*61,Y*66,25,SLATE,32)
		rim(Y*63,Y,27,2.5,5,BRASS)
		rod(X*34+Y*49,X*34+Y*83,2.5,BRASS)
		rod(X*34+Y*80,X*8+Y*77,1.7,BRASS)
	else:
		for s in BOTH:
			box(Vector3(s*34,66,0),Vector3(7,37,11),IRON)
		rod(Vector3(-43,77,0),Vector3(43,77,0),4,STEEL)
		for j in 2:
			var center := Vector3(j*32-16,77,0)
			var radius := 23.-5.*j
			rim(center,X,radius,4,6,BRASS if j else IRON)
			for i in 8:
				var v := Z.rotated(X,i*PI*.25)
				rod(center,center+v*(radius-1),1.7,IRON,8)
			for i in 20:
				var basis := Basis(X,i*TAU/20.)
				box(center+basis.z*radius,Vector3(7,3,5),STEEL,.47,basis)


func staging(key: String) -> void:
	if key=="trestles":
		for s in BOTH:
			for t in BOTH:
				beam(Vector3(60*s,0,38*t),Vector3(60*s,54,-7*t),9,9,BODY)
			box(Vector3(60*s,55,0),Vector3(14,10,88),TRIM)
			rod(Vector3(53*s,41,0),Vector3(67*s,41,0),3.7,IRON)
		box(Y*25,Vector3(142,9,8),DARK)
		return
	for s in BOTH:
		box(Vector3(s*51,54,0),Vector3(7,108,9),BODY)
		box(Vector3(s*51,4,0),Vector3(12,8,72),TRIM)
		for t in BOTH:
			beam(Vector3(51*s,5,31*t),Vector3(51*s,31,0),5,5,DARK)
	if key=="stretch_frame":
		for h in [17,98]:
			box(Y*h,Vector3(117,7,8),OAK)
		for i in range(-5,6):
			for h in [17,98]:
				rod(Vector3(i*8,h,0),Vector3(i*8,h,9),1.4,IRON,7)
	else:
		for s in BOTH:
			for i in range(-5,6):
				box(Vector3(9*i,43,s*29),Vector3(4,80,6),BODY)
			for h in [6,80]:
				box(Vector3(0,h,s*29),Vector3(114,7,7),DARK)
				box(Vector3(s*51,h,0),Vector3(8,7,62),TRIM)
			box(Vector3(0,94,s*18),Vector3(125,6,46),OAK,.6,Basis(X,s*.55))


func tubs(key: String) -> void:
	var stone := key=="ashery"
	for side in BOTH:
		var p: Vector3 = X*side*38
		var h := 39. if key=="tannery" else (68. if stone else 53.)
		rod(p,p+Y*6,34,SLATE if stone else DARK,24)
		rim(p+Y*(h*.5+3.),Y,32.,5.,h-6.,SLATE if stone else BODY,24)
		for y in [11.,h-6.]:
			rim(p+Y*y,Y,33.5,2.,4.5,IRON)
		for i in (8 if distant else 16):
			var basis := Basis(Y,TAU*i/(8 if distant else 16))
			box(p+basis.z*32.+Y*(h*.5),Vector3(1.5,h,1.4),TRIM,.18,basis)
		if key=="dyeworks":
			box(p+Y*47-Z*29,Vector3(6,94,8),DARK)
		elif stone:
			rod(p+Y*16+Z*29,p+Y*13+Z*51,4,IRON)
	if key=="dyeworks":
		for y in [77,91]:
			rod(Vector3(-55,y,-29),Vector3(55,y,-29),3,OAK)
	if key=="tannery":
		for i in range(-2,3):
			rod(Vector3(i*12,0,-45),Vector3(i*12,91,-45),2.5,OAK)
		for h in [8,88]:
			box(Vector3(0,h,-45),Vector3(63,7,7),BODY)


# The heat source is separate from the firebox. Nothing in the masonry
# emits light, including the open ports of the magma-fed models.
func hearth(key: String) -> void:
	var magma := key.begins_with("magma_")
	var glass := key in ["glass_oven","magma_glass"]
	var short_stack := key in ["charcoal","magma_forge"]
	var layers := 6 if short_stack else 9
	var blocks := 16
	var outer := 47.
	if magma:
		for s in BOTH:
			box(Vector3(0,4,42*s),Vector3(95,8,16),SLATE)
			box(Vector3(42*s,4,0),Vector3(16,8,73),SLATE)
	else:
		rod(Vector3.ZERO,Y*8,53,SLATE,24)
	for j in layers:
		if j>=4:
			outer -= 4.3 if glass or short_stack else 2.65
		for i in blocks:
			var a := TAU*(i+.5*float(j%2))/blocks
			var port := (cos(a)>.81 or (glass and absf(sin(a))>.91)) and j in [1,2,3]
			if port:
				continue
			var basis := Basis(Y,a)
			box(basis.z*outer+Y*(12.5+j*9),Vector3(outer*.388,8.88,12),SLATE,.65,basis)
	for y in [14,43]:
		rim(Y*y,Y,54,2,4,IRON if not glass else TRIM)
	if key=="magma_forge":
		box(Y*64,Vector3(96,7,86),IRON,1.3)
		box(Vector3(0,78,-35),Vector3(85,31,10),SLATE)
	elif key=="charcoal":
		rod(Y*62,Y*83,42,SLATE,24,14)
		rim(Y*86,Y,14,5,9,IRON)
		box(Vector3(0,29,49),Vector3(53,29,7),IRON,.7)
		for s in BOTH:
			box(Vector3(17*s,29,53),Vector3(3,31,3),STEEL)
	else:
		var stack := 18. if not glass else 12.
		rim(Y*94,Y,outer+4,outer+4-stack,10,SLATE)
		rim(Y*107,Y,stack+4,5,20,SLATE)
		rim(Y*116,Y,stack+6,6,4,IRON)
		if glass:
			for s in BOTH:
				box(Vector3(s*54,16,0),Vector3(21,7,38),SLATE)
		elif key=="magma_kiln":
			box(Vector3(0,12,55),Vector3(83,8,33),SLATE)
		else:
			for s in BOTH:
				beam(Vector3(12*s,14,48),Vector3(12*s,6,78),4,9,IRON)
			beam(Vector3(0,12,47),Vector3(0,4,78),22,5,SLATE)
