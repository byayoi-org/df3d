extends "res://scripts/buildings/mesh.gd"

const GOODS := ["window","gem_frame","stone_embrasure","table","chair","bed","door","hatch","wood","pebbles","barrel","crate","bag",
	"goblet","seeds","cloth","bench","saw","rack","distillery","mill","loom","forge","anvil","kiln","oven","well"]
var carved := false


func draw(key: String) -> bool:
	carved = key.ends_with("_carved")
	key = key.trim_suffix("_carved")
	match key:
		"window","gem_frame","stone_embrasure":
			fenestration(key)
		"door","hatch":
			panel(key=="hatch")
		"table":
			dining_table()
		"chair":
			dining_chair()
		"bed","bench":
			furniture(key)
		"wood":
			for i in 3:
				var p := Vector3(10 if i==1 else -10,10,0) if i<2 else Y*27
				rod(p-Z*52,p+Z*52,10,BODY,11,8.5)
				rod(p+Z*52,p+Z*52.4,7.3,TRIM,10)
		"pebbles","seeds":
			for i in 11:
				var a := i*2.4
				var r := sqrt(float(i))*5.
				var shape := Vector3(4,3,7) if key=="seeds" else Vector3(8,6,8)
				oval(Vector3(cos(a)*r,shape.y+maxi(0,6-i),sin(a)*r),shape,BODY,7,Basis(Y,a))
		"barrel":
			cask(Vector3.ZERO)
		"bag":
			rim(Y*42,Y,7,1.5,2,DARK)
		"cloth":
			# Turned selvage along the exposed binding of the folded stack.
			rod(Vector3(-20,15,14),Vector3(20,15,14),1.05,IVORY,10)
		"crate":
			for i in 5:
				box(Y*(4+i*8),Vector3(52,7.8,45),BODY,.5)
			if family==1:
				for j in 9:
					var arc := Basis(X,(j-4)*.23)
					box(Y*27+arc.y*27,Vector3(53,3,6.4),BODY,.45,arc)
			elif family==2:
				for j in 5:
					box(Vector3(10*j-20,41,0),Vector3(9.95,3,45),TRIM)
				for t in BOTH:
					box(Vector3(0,44,t*15),Vector3(55,4,6),DARK)
			if fitting:
				for s in BOTH:
					rim(Vector3(s*27,26,0),X,5,1.5,2,IRON)
			for s in BOTH:
				for t in BOTH:
					box(Vector3(s*25,20,t*22),Vector3(4,41,4),TRIM)
				beam(Vector3(-23,3,s*24),Vector3(23,37,s*24),2,5,TRIM)
		"goblet":
			turned([Vector2(5,0),Vector2(5.1,.55),Vector2(4.5,1.),Vector2(1.75,1.8),
				Vector2(1.18,3.),Vector2(1.12,7.),Vector2(2.7,8.),Vector2(4.6,10.),
				Vector2(5.65,14.),Vector2(6.4,18.),Vector2(6.2,18.35),Vector2(5.72,18.2),
				Vector2(5.,14.),Vector2(4.,10.6),Vector2(2.15,9.)],BODY)
			rim(Y*17.75,Y,6.55,.55,.7,BRASS)
			rim(Y*6.85,Y,1.65,.72,.9,TRIM,16)
		"anvil":
			box(Y*3,Vector3(36,6,21),IRON)
			box(Y*12,Vector3(20,14,14),IRON,2)
			box(Y*20,Vector3(41,7,16),STEEL)
			rod(X*20+Y*20,X*42+Y*21,4,STEEL,10,.75)
		"kiln","oven","forge","well":
			masonry(key)
		"rack","saw","mill","distillery","loom":
			station(key)
		_:
			return false
	return true


func panel(horizontal: bool) -> void:
	var basis := Basis(X,PI*.5) if horizontal else Basis.IDENTITY
	var p := Y*4 if horizontal else Y*50
	var boards := 6 if not family else (4 if family==1 else 8)
	for i in boards:
		var stride := 84./boards
		box(p+basis*Vector3((i-.5*(boards-1))*stride,0,0),Vector3(stride-.2,98,5),BODY,.42,basis)
	if not horizontal:
		# A sprung shoulder and recessed fields around the two leaves' faces.
		for side in BOTH:
			for s in BOTH:
				var z: float = side*3.18
				box(Vector3(s*39,50,z),Vector3(4,94,2.2),TRIM,.36)
				for y in [29,71]:
					beam(Vector3(s*38,y-14,z),Vector3(s*38,y+14,z),2.2,3,DARK,.19)
					box(Vector3(0,y+s*14,z),Vector3(74,2.6,2.9),TRIM,.26)
			for y in [12,88]:
				var at := Vector3(-46,y,side*4)
				for i in range(-1,2):
					rod(at+Y*(i*4-1.9),at+Y*(i*4+1.9),1.82,IRON,12)
				if not distant:
					for x in [3,8,13]:
						rod(at+X*x,at+X*x+Z*side*1.3,.85,STEEL,8)
		for side in BOTH:
			if family==1:
				for k in range(-4,5):
					var a := .27*k
					box(Vector3(33*sin(a),53+33*cos(a),side*3.6),Vector3(9.1,5,3),TRIM,.64,Basis(Z,-a))
				for x in BOTH:
					box(Vector3(x*32,41,side*3.6),Vector3(5,49,3),TRIM)
			elif family==2:
				for h in [27,73]:
					lozenge(Vector3(0,h,side*3.6),26.,3.)
				for x in BOTH:
					box(Vector3(x*34,50,side*3.6),Vector3(4,84,3),IRON)
			if fitting:
				var plate := Vector3(32,50,side*4.3)
				box(plate,Vector3(8,19,2.),IRON,.43)
				rod(plate,plate+Z*side*4,1.7,BRASS)
				rod(plate+Z*side*4,plate+Z*side*4-X*11,1.6,BRASS)
	for s in BOTH:
		box(p+basis*Vector3(s*46,0,0),Vector3(8,100,7),DARK,.65,basis)
		for t in BOTH:
			box(p+basis*Vector3(0,s*38,t*3.1),Vector3(98,7,2),IRON,.3,basis)
			if not distant:
				for i in 7:
					oval(p+basis*Vector3(i*14-42,s*38,t*4.1),Vector3.ONE*1.25,BRASS,7)
		rod(p+basis*Vector3(-48,s*38-6,0),p+basis*Vector3(-48,s*38+6,0),2,IRON)
		if not fitting:
			rim(p+basis*Vector3(32,0,s*5),basis.z,4.7,1.,1.,BRASS,16)
	if not horizontal and family==0:
		beam(Vector3(-41,16,-4),Vector3(41,84,-4),2,6,DARK)
		for s in BOTH:
			box(Vector3(0,50+s*24,3),Vector3(59,2,2),TRIM)
			box(Vector3(s*29,50,3),Vector3(2,48,2),TRIM)


# Each section is (height, half width, half depth). A single closed mesh
# follows the stepped profile, including the undercuts below the capital.
func moulding(at: Vector3, sections: Array[Vector3], cut: float, paint: Color) -> void:
	surface(paint,Y,at)
	var previous := PackedVector3Array()
	for section in sections:
		var radius := Vector3(section.y,section.x,section.z)
		var bevel := minf(cut,.72*minf(radius.x,radius.z))
		var ring := corners(at,radius,bevel,Basis.IDENTITY)
		if previous.is_empty():
			cap(ring,-Y,false)
		else:
			sides(previous,ring)
		previous = ring
	cap(previous,Y,true)


# Bevelled lozenge in relief, set into both faces of the rail.
func lozenge(center: Vector3, span: float, depth: float) -> void:
	var turn := Basis(Z,PI*.25)
	box(center,Vector3(span,span,depth),DARK,.52,turn)
	box(center,Vector3(span*.73,span*.73,depth+1.2),TRIM,.58,turn)
	if not distant:
		box(center,Vector3(span*.38,span*.38,depth+2.1),BODY,.48,turn)


func dining_table() -> void:
	# A clear, level top at 50 for food, exhibits and DF inlays.
	if carved:
		moulding(Vector3.ZERO,[Vector3(41,44,30),Vector3(43,47,33),
			Vector3(44,47,33),Vector3(45,50,36),Vector3(49,50,36),
			Vector3(50,49,35)],3.2,BODY)
		for s in BOTH:
			box(Vector3(0,44,33*s),Vector3(87,1.5,1.6),TRIM,.28)
			box(Vector3(47*s,44,0),Vector3(1.6,1.5,59),TRIM,.28)
	else:
		for i in 6:
			box(Vector3(0,47.5,(i-2.5)*12),Vector3(85,5,11.93),BODY,.42)
		for s in BOTH:
			box(Vector3(46.25*s,47.5,0),Vector3(7.5,5,72),TRIM,.52)
			for t in BOTH:
				rod(Vector3(46*s,49,24*t),Vector3(46*s,50,24*t),.94,DARK,8)
	if family==1:
		moulding(Vector3.ZERO,[Vector3(0,34,24),Vector3(4,34,24),Vector3(8,29,20),Vector3(12,14,12),
			Vector3(32,11,10),Vector3(39,26,24),Vector3(45,32,28)],5.,BODY)
		for s in BOTH:
			lozenge(Vector3(0,22,11*s),10,4)
			rim(Y*(8 if s<0 else 35),Y,17,2,3,IRON if fitting else TRIM)
		return
	if family==2:
		for s in BOTH:
			for t in BOTH:
				var prev := Vector3(40*s,14,25*t)
				for j in 5:
					var alpha := (j+1)*PI*.1
					var end := Vector3(s*(38.-22.*(1.-cos(alpha))),14.+27.*sin(alpha),25*t)
					beam(prev,end,4.,4.,TRIM,.34)
					prev = end
				var foot := Vector3(s*40,0,t*25)
				beam(foot,foot+Y*45-X*s*4,8,8,BODY,1.2)
				box(foot+Y*3,Vector3(10,6,10),IRON if fitting else DARK)
			box(Vector3(0,38,s*25),Vector3(78,11,5),TRIM)
			beam(Vector3(40*s,15,-25),Vector3(40*s,15,25),5,6,BODY)
		return
	for s in BOTH:
		var foot: Vector3 = X*(32*s)
		if carved:
			moulding(foot,[Vector3(0,10,29),Vector3(3,10,29),Vector3(5,9,27),
				Vector3(6,9,27),Vector3(9,6,20),Vector3(13,5,16),
				Vector3(29,5,13),Vector3(32,6,15),Vector3(34,7,20),
				Vector3(36,7,20),Vector3(40,9,29),Vector3(42,9,29)],2.4,BODY)
			for t in BOTH:
				lozenge(foot+Vector3(0,22,12*t),6,8)
				box(foot+Vector3(0,33.7,17*t),Vector3(14.6,1.8,6),TRIM,.34)
		else:
			box(foot+Y*4,Vector3(12,8,62),DARK,1.25)
			box(foot+Y*42,Vector3(12,7,65),TRIM,.76)
			for t in BOTH:
				beam(foot+Vector3(0,6,t*21),foot+Vector3(0,41,t*14),8,8,BODY,.82)
				beam(foot+Vector3(0,22,t*17),foot+Vector3(0,41,t*29),5,5,TRIM,.48)
				rod(foot+Vector3(4*s,41,22*t),foot+Vector3(6.6*s,41,22*t),1.28,DARK,8)
			box(foot+Y*14,Vector3(8,7,43),BODY,.7)
		# Through tenon and retaining key at either end of the stretcher.
		box(Vector3(40*s,14,0),Vector3(5,10,10),TRIM,.82)
		box(Vector3(41*s,14,0),Vector3(2.2,15,4),IRON if fitting else DARK,.42,Basis(Z,-.11*s))
		var apron := Vector3(0,38,28*s)
		box(apron,Vector3(66,8,4),BODY,.66)
		box(apron-Y*3.5,Vector3(66,1.8,5),TRIM,.35)
		for t in BOTH:
			beam(apron+X*(t*5),apron+X*(t*13)+Y*3,4.6,2.1,TRIM,.34)
		lozenge(apron,5.5,5)
	box(Y*14,Vector3(84,7,7),BODY,.62)


func dining_chair() -> void:
	# The seat, rear stiles and crest form one load path. The open back
	# remains legible from either side, including across a dining hall.
	for s in BOTH:
		for t in BOTH:
			var p := Vector3(22*s,0,21*t)
			if carved:
				moulding(p,[Vector3(0,5.4,5.4),Vector3(3,5.4,5.4),
					Vector3(5,4.7,4.7),Vector3(8,3.4,3.4),Vector3(29,4.2,4.2),
					Vector3(32,5.1,5.1),Vector3(38,5.1,5.1)],1.3,BODY)
			else:
				rod(p,p+Y*6,3.2,DARK,10,3.8)
				rod(p+Y*6,p+Y*32,2.6,BODY,10,3.6)
				rod(p+Y*32,p+Y*39,4.1,BODY,10)
				for h in [7,30]:
					rim(p+Y*h,Y,3.92,1.6,2,TRIM,10)
		box(Vector3(22*s,34,0),Vector3(5,8,42),DARK,.7)
		box(Vector3(0,34,21*s),Vector3(44,8,5),BODY,.7)
		box(Vector3(22*s,12,0),Vector3(4,4,42),BODY,.45)
		var post := Vector3(22*s,0,-21)
		moulding(post,[Vector3(42,4.6,4.6),Vector3(51,4.6,4.6),
			Vector3(54,3.4,3.4),Vector3(84,3.8,3.8),Vector3(88,5,5),
			Vector3(94,5,5),Vector3(96,3.6,3.6),Vector3(99,1.2,1.2)],1.3,BODY)
		box(post+Y*88,Vector3(10.6,2.4,10.6),TRIM,.51)
		if not distant:
			rod(post+Vector3(0,91,-5.6),post+Vector3(0,91,5.6),1.55,DARK,8)
	box(Y*13,Vector3(45,4,4),TRIM,.55)
	if carved:
		moulding(Vector3.ZERO,[Vector3(37,25,24),Vector3(40,28,27),
			Vector3(44,28,27),Vector3(45,27,26)],2.3,BODY)
	else:
		for i in 4:
			box(Vector3(0,41,(i-1.5)*13.5),Vector3(56,8,13.38),BODY,.81)
	var back := -Z*21
	box(back+Y*53,Vector3(44,5,6),TRIM,.59)
	box(back+Y*90,Vector3(44,8,7),BODY,.68)
	if fitting:
		for side in BOTH:
			rim(Vector3(22*side,84,-21),Y,5.6,1.7,3,BRASS)
	if family==1:
		for i in range(-2,3):
			rod(back+Vector3(i*7,54,0),back+Vector3(i*8,88,0),1.9,BODY)
		for s in BOTH:
			rod(Vector3(s*22,44,17),Vector3(s*22,67,17),2.8,BODY)
			beam(Vector3(s*22,66,22),Vector3(s*22,66,-21),6,6,TRIM)
		return
	if family==2:
		for s in BOTH:
			beam(back+Vector3(s*19,55,0),back+Vector3(-s*19,88,0),4,5,BODY)
			beam(back+Vector3(s*22,95,0),back+Vector3(0,106,0),6,6,TRIM)
		lozenge(back+Y*71,12,6)
		return
	for s in BOTH:
		beam(back+Vector3(22*s,92,0),back+Vector3(0,100,0),7,6,TRIM,.62)
		if carved:
			beam(back+Vector3(0,54,0),back+Vector3(13*s,71,0),6,5,BODY,.63)
			beam(back+Vector3(13*s,71,0),back+Vector3(0,88,0),6,5,BODY,.63)
		else:
			rod(back+Vector3(12*s,54,0),back+Vector3(12*s,88,0),2.1,BODY,10,1.8)
			for h in [59,82]:
				rim(back+Vector3(12*s,h,0),Y,3.1,1.55,2.6,TRIM,10)
	box(back+Y*71,Vector3(6,36,4.2),BODY,.5)
	lozenge(back+Y*71,10,5.1)
	lozenge(back+Y*94,9.5,8)


func furniture(key: String) -> void:
	var bed := key=="bed"
	var w := 50.
	var d := 94. if bed else 35.
	var h := 24. if bed else 48.
	for s in BOTH:
		for t in BOTH:
			var p := Vector3(s*(w-6),0,t*(d-6))
			var height := 62. if bed and t<0 else h
			if carved:
				box(p+Y*height*.5,Vector3(14,height,13),BODY,1.25)
				box(p+Y*4,Vector3(18,8,17),DARK)
				box(p+Y*(h-9),Vector3(18,7,16),TRIM)
			else:
				rod(p,p+Y*height,3.25,BODY,8,4.75)
				rim(p+Y*(h-11),Y,5.1,1.1,2.,TRIM,10)
			if height>h:
				oval(p+Y*height,Vector3(5,5,5),TRIM)
		box(Vector3(0,h-7,s*(d-6)),Vector3(2*w-10,10,4),DARK)
		box(Vector3(s*(w-6),h-7,0),Vector3(4,10,2*d-10),BODY)
		if not bed:
			box(Vector3(s*(w-6),14,0),Vector3(4,5,2*d-12),TRIM)
	if bed:
		for i in (14 if family==1 else 7):
			var z := (i+.5)*(2*d-24)/(14. if family==1 else 7.)-d+12
			if family==1:
				rod(Vector3(-44,18,z),Vector3(44,18,z),1.3,STRAW)
			else:
				box(Vector3(0,17,z),Vector3(89,3,21),OAK)
		if family==1:
			for i in range(-3,4):
				rod(Vector3(12*i,18,-82),Vector3(12*i,18,82),1.3,STRAW)
				rod(Vector3(12*i,24,-88),Vector3(12*i,51,-88),2.,BODY)
			box(Vector3(0,52,-88),Vector3(90,5,8),TRIM)
		else:
			for i in 7:
				var top := 55.+(14.-absf(i-3)*4.)*float(family==2)
				box(Vector3((i-3)*11,(top+24)*.5,-d+6),Vector3(10,top-24,4),BODY)
			box(Vector3(0,54,-d+6),Vector3(2*w-12,6,8),TRIM)
		if fitting:
			for s in BOTH:
				box(Vector3(44*s,16,-88),Vector3(13,16,15),IRON)
				stud(Vector3(44*s,16,-80),2.)
		return
	for i in 5:
		box(Vector3(0,h,(i-2)*d*.4),Vector3(w*2,5,d*.4-.28),BODY,.42)
	if key=="bench":
		box(Y*15,Vector3(90,4,58),DARK)
		rod(Vector3(32,42,29),Vector3(32,42,48),3,IRON)
		box(Vector3(32,45,41),Vector3(22,14,5),TRIM)
		rod(Vector3(32,42,46),Vector3(32,42,51),4,IRON)
		rod(Vector3(32,29,49),Vector3(32,55,49),1.5,BODY)
		for s in BOTH:
			box(Vector3(0,39,s*28),Vector3(90,10,5),DARK)
			for t in BOTH:
				beam(Vector3(t*44,17,s*28),Vector3(t*24,40,s*28),6,6,TRIM)
				box(Vector3(t*44,40,s*30),Vector3(8,7,5),IRON,.29)


func cask(p: Vector3) -> void:
	var n := resolution(20,8)
	var basis := frame(Y)
	surface(BODY,Y,p+Y*27)
	var base := circle(p,basis,21,n)
	var belly := circle(p+Y*27,basis,[25.,21.5,29.][family],n)
	var lid := circle(p+Y*54,basis,21,n)
	mantle(base,belly,23,0.,27.)
	mantle(belly,lid,23,27.,54.)
	cap(base,-Y,false)
	cap(lid,Y,true)
	if not distant:
		for i in n:
			var a := base[i]
			var b := belly[i]
			var end := lid[i]
			beam(a,b,.52,.66,DARK,.08)
			beam(b,end,.52,.66,DARK,.08)
	for h in [4,14,40,50]:
		var r: float = 22+minf(h,54-h)*[.15,.02,.296][family]
		rim(p+Y*h,Y,r,1.5,3,IRON if not fitting else TRIM)
		box(p+Y*h+Z*r,Vector3(6,3.2,1.),IRON)
		stud(p+Y*h+Z*(r+.6),.7)
	if family==1:
		for side in BOTH:
			rim(p+X*side*22+Y*34,X,5,1.5,2,IRON)
	if not distant:
		for k in 6:
			var x := -16.+k*6.4
			box(p+Y*54.25+X*x,Vector3(6.26,.75,2.*sqrt(410.-x*x)),BODY,.16)
	rim(p+Y*54,Y,21.5,2,3,TRIM)


func masonry(key: String) -> void:
	var well := key=="well"
	var rows := 4 if well else (5 if key=="forge" else 9)
	for i in rows:
		var radius := 47.-maxi(0,i-5)*4
		for j in 16:
			var angle := TAU*(j+.5*(i%2))/16
			if not well and cos(angle)>.78 and i in [1,2,3]:
				continue
			var basis := Basis(Y,angle)
			box(basis.z*radius+Y*(i*9+4.5),Vector3(radius*.39,8.9,12),SLATE,.8,basis)
	if not well:
		# Refractory lining and a stepped sill behind the outer opening.
		rod(Y*6,Y*9,42,DARK,24)
		for row in 4:
			for j in 18:
				var turn := Basis(Y,TAU*(j+.5*(row&1))/18.)
				if turn.z.z>.76:
					continue
				box(turn.z*38.+Y*(13.+row*8),Vector3(13.,7.88,6.),DARK,.45,turn)
		for s in BOTH:
			box(Vector3(28*s,22,34),Vector3(7,27,21),SLATE,.62,Basis(Y,.52*s))
		box(Vector3(0,8,39),Vector3(58,4,20),SLATE,.52)
	if well:
		for s in BOTH:
			box(Vector3(s*44,67,0),Vector3(8,80,8),OAK)
		rod(Vector3(-53,85,0),Vector3(53,85,0),6,OAK)
		rod(Y*85,Y*13,1.2,STRAW)
		rod(Vector3(53,85,0),Vector3(53,69,0),2,IRON)
		rod(Vector3(53,69,0),Vector3(64,69,0),2,OAK)
	else:
		rod(Y*(rows*9-2),Y*(rows*9+2),46 if rows==5 else 36,SLATE,20)
		if rows>5:
			rod(Y*83,Y*104,29,SLATE,16,15)
			rim(Y*103,Y,17,4,4,IRON)
		if key=="oven":
			box(Vector3(0,7,54),Vector3(78,7,29),SLATE)
		elif key=="forge":
			box(Vector3(0,29,-38),Vector3(52,58,21),IRON)
			rod(Vector3(0,50,-37),Vector3(0,90,-37),13,IRON)


func station(key: String) -> void:
	if key in ["mill","saw","distillery"]:
		furniture("bench")
	if key in ["loom","rack"]:
		for s in BOTH:
			box(Vector3(50*s,54,0),Vector3(6,108,9),BODY)
			box(Vector3(50*s,4,0),Vector3(10,8,57),DARK)
			beam(Vector3(50*s,4,22),Vector3(50*s,42,0),5,4,TRIM)
		for i in 4:
			var p := Y*(13+i*29)
			if key=="rack":
				box(p,Vector3(98,4,36),BODY)
			else:
				rod(p-X*56,p+X*56,4,OAK)
		if key=="loom":
			for i in 32:
				var a := X*(i*2.4-37)
				rod(a+Y*13+Z*4,a+Y*100+Z*4,.52,IVORY,5)
			box(Y*31+Z*5,Vector3(76,40,1),TEAL)
	elif key=="distillery":
		oval(Vector3(-16,75,0),Vector3(26,26,26),BRASS,18)
		rod(Vector3(-16,93,0),Vector3(-16,116,0),8,BRASS)
		rod(Vector3(-16,116,0),Vector3(34,100,0),3,BRASS)
		rod(Vector3(34,100,0),Vector3(34,62,0),3,BRASS)
		for i in 6:
			rim(Vector3(34,64+i*5,0),Y,12,3,3,BRASS)
	elif key=="mill":
		rod(Y*50,Y*68,33,SLATE,24)
		rod(Y*69,Y*84,34,SLATE,24)
		rod(Y*80,Y*96,4,IRON)
		rod(Y*96,Y*96+X*29,3,OAK)
		rod(Y*96+X*29,Y*111+X*29,3,OAK)
	else:
		for s in BOTH:
			box(Vector3(42*s,73,0),Vector3(6,45,7),BODY)
		box(Y*96,Vector3(92,7,7),DARK)
		box(Y*67,Vector3(76,4,1),STEEL)
		rim(Vector3(51,72,0),X,18,4,6,IRON)

func fenestration(kind: String) -> void:
	if kind=="stone_embrasure":
		for s in BOTH:
			box(Vector3(0,50+44*s,0),Vector3(100,12,100),BODY,.72)
		for i in 5:
			box(Vector3((i-2)*23,50,0),Vector3(8,76,100),BODY,.66)
		return
	if kind=="gem_frame":
		for s in BOTH:
			box(Vector3(s*46,50,0),Vector3(8,100,100),BODY,.83)
			box(Vector3(0,50+s*46,0),Vector3(84,8,100),BODY,.86)
			for t in BOTH:
				box(Vector3(s*42,50,t*42),Vector3(4,86,14),TRIM,.47)
				box(Vector3(0,50+s*42,t*42),Vector3(80,4,14),TRIM,.47)
			for i in range(-2,3):
				var p := Vector3(-42+maxi(0,i*28),50+s*(-42+maxi(0,-i*28)),0)
				var q := Vector3(42+mini(0,i*28),50+s*(42+mini(0,-i*28)),0)
				beam(p,q,1.8,9,BRASS,.24)
		for x in range(-2,3):
			for y in range(-2,3):
				if (x+y)%2==0:
					lozenge(Vector3(x*14,50+y*14,0),4.8,11)
		return
	for s in BOTH:
		box(Vector3(46*s,50,0),Vector3(8,100,100),BODY,1.)
		box(Vector3(0,50+s*46,0),Vector3(84,8,100),BODY,1.)
		box(Vector3(s*14,50,0),Vector3(2.3,84,22),IRON,.32)
		box(Vector3(0,50+s*14,0),Vector3(84,2.3,22),IRON,.32)
		for t in BOTH:
			box(Vector3(42*s,50,t*43),Vector3(5,91,12),TRIM,.7)
			box(Vector3(0,50+s*42,t*43),Vector3(81,5,12),TRIM,.7)
			lozenge(Vector3(s*14,50+t*14,0),5,24)
	for i in range(-1,2):
		for side in BOTH:
			beam(Vector3(i*28,90,0),Vector3(i*28+side*13,76,0),1.35,11,IRON,.18)
