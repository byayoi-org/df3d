extends "res://scripts/character_mesh.gd"

const Portrait = preload("res://scripts/resident_head.gd")


func tailor(key: String, cut: int) -> Dictionary:
	fit = cut
	if not "|" in key:
		return Portrait.new().portrait(key,fit)
	var fields := key.split("|")
	var kind := fields[0]
	var layer := int(fields[1])
	var upper := int(fields[2])
	var lower := int(fields[3])
	var side := int(fields[4])
	begin(CHEST)
	if kind.begins_with("ITEM_HELM_"):
		joint = HEAD
		headwear(kind.trim_prefix("ITEM_HELM_"),layer)
	elif kind.begins_with("ITEM_SHOES_") or kind == "foot":
		foot(kind.trim_prefix("ITEM_SHOES_"),side,upper)
	elif kind=="hand":
		hand(side)
	elif kind == "arms" or kind.begins_with("ITEM_GLOVES_"):
		for s in [-1,1]:
			if side == 0 or side == s:
				arm(s,kind,upper,layer)
	elif kind.begins_with("ITEM_PANTS_") or kind == "legs":
		joint = HIP
		if "SKIRT" in kind:
			skirt(lower,layer,true)
		else:
			trousers(kind,lower,layer)
	elif kind in ["ITEM_ARMOR_CLOAK","ITEM_ARMOR_CAPE"]:
		cloak(kind.ends_with("CAPE"))
	else:
		torso(kind,lower,layer)
		if upper > 0:
			for s in [-1,1]:
				arm(s,kind,upper,layer)
	return prepare()


func torso(kind: String, lower: int, layer: int) -> void:
	var pad := layer * 12
	var plate := kind.ends_with("BREASTPLATE")
	var waist := (180 if plate else 159)+pad+fit*17
	var chest := 188+pad+fit*14
	var depth := 155+pad
	var shoulder_width := 208+pad+fit*18
	loft([[989,waist+30,150+pad,-12],[1050,waist+5,125+pad,-16],
		[1084,waist+4,124+pad,-16],[1120,waist+2,121+pad,-17],
		[1167,waist-2,119+pad,-17],[1214,waist,125+pad,-21],
		[1276,chest-14,139+pad,-20],[1340,chest,depth,-21],
		[1384,chest+8,depth-1,-27],[1435,shoulder_width,146+pad,-34],
		[1474,shoulder_width+1,132+pad,-40],[1495,shoulder_width-14,121+pad,-42],
		[1514,150+pad,101+pad,-43],[1527,72+pad,74+pad,-44]],CLOTH,PI,64,.016)
	# The shaped neckline is sewn from the same fabric as the body.
	loft([[1509,151+pad,137+pad,-34,0,54],[1517,144+pad,138+pad,-34,0,53],
		[1527,125+pad,127+pad,-34,0,46],[1538,99+pad,112+pad,-34,0,36],
		[1557,73+pad,83+pad,-36,0,19],[1543,45+fit*7,42,-36]],SEAM,PI,56)
	if lower > 0:
		joint = HIP
		skirt(lower,layer,false)
	else:
		loft([[982,waist+36,159+pad,-12],[992,waist+38,160+pad,-12],
			[1013,waist+32,154+pad,-12]],SEAM)
	if plate:
		loft([[1255,waist+12,136+pad,-24,0,72],[1349,191+pad,161+pad,-29,0,60],
			[1430,212+pad,148+pad,-36],[1489,180+pad,115+pad,-45]],CLOTH)


func hand(s: int) -> void:
	joint = shoulder(s)+2
	var surface: Array = Cages.parts.hand_cage[0]
	chart(surface,2)
	var points: PackedVector3Array = surface[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = surface[Mesh.ARRAY_TEX_UV]
	var start := count
	var axis := Vector3(-.56*s,.828,0).normalized()
	var palm := Vector3(536*s,1015,-78)
	for i in points.size():
		var q := points[i]*3200.
		var p := palm+axis*q.y+Vector3.BACK*q.x+Vector3.BACK.cross(axis)*q.z
		second = shoulder(s)+1
		blend = smoothstep(1028.,1068.,p.y)*.4
		vertex(p,CLOTH,uv[i].x,uv[i].y,0)
	for index in surface[Mesh.ARRAY_INDEX]:
		tool.add_index(start+index)
	second = -1
	blend = 0.
	for finger in 5:
		for j in 3:
			joint = shoulder(s)+3+3*finger+j
			var a := digit(s,finger,j)
			var b := digit(s,finger,j+1)
			var r := (15. if finger==0 else 12.)-j*1.25
			cord([Vector4(a.x,a.y,a.z,r),Vector4(b.x,b.y,b.z,r-1.)],CLOTH,9)
			bead(b,Vector3.ONE*(r-.6),CLOTH,8)


func arm(s: int, kind: String, upper: int, layer: int) -> void:
	joint = shoulder(s)
	if kind.begins_with("ITEM_GLOVES_"):
		joint += 1
		var start := 394 if upper > 0 else 487
		var y := 1182 if upper > 0 else 1080
		var z := -111 if upper > 0 else -87
		var width := 95 if upper > 0 else 47
		cord([Vector4(start*s,y,z,width),Vector4(471*s,1101,-88,80) if upper>0 else Vector4(494*s,1073,-85,52),
			Vector4(510*s,1056,-81,76 if upper>0 else 57),
			Vector4(533*s,1030,-78,71 if upper>0 else 47),
			Vector4(540*s,1021,-76,47)],CLOTH,28)
		cord([Vector4(start*s,y,z,width+2),Vector4((start+9)*s,y-10,z,width+3)],SEAM,18)
		return
	var bare := kind == "arms"
	var pad := (-13 if bare else layer*10)+fit*6
	var short_sleeve := not bare and upper == 1
	var points := [Vector4(112*s,1457,-60,44),Vector4(161*s,1440,-71,75+pad),
		Vector4(193*s,1429,-73,81+pad),Vector4(221*s,1404,-78,81+pad),
		Vector4(260*s,1363,-91,75+pad),Vector4(306*s,1298,-104,66+pad),
		Vector4(347*s,1244,-113,61+pad)]
	if short_sleeve:
		cord(points,CLOTH,22)
		cord([Vector4(333*s,1262,-110,69+pad),Vector4(348*s,1241,-114,69+pad)],SEAM,22)
		return
	second = joint+1
	points.append_array([Vector4(366*s,1210,-112,59+pad),Vector4(389*s,1185,-110,66+pad),
		Vector4(432*s,1140,-99,62+pad),Vector4(468*s,1103,-89,60+pad),Vector4(482*s,1081,-85,57+pad),
		Vector4(510*s,1055,-82,48+pad),
		Vector4(523*s,1041,-78,39)])
	cord(points,SKIN if bare else CLOTH,22)
	second = -1
	if not bare:
		joint += 1
		cord([Vector4(473*s,1099,-87,69),Vector4(482*s,1089,-85,72),
			Vector4(508*s,1059,-82,70),Vector4(524*s,1040,-79,69),
			Vector4(527*s,1036,-78,50)],SEAM,28)


func skirt(lower: int, layer: int, separate: bool) -> void:
	# Layer the same section curve at fixed body heights. At equal layer,
	# a separate skirt sits above the shirt tails, even with a shorter hem.
	var pad := 15*layer+(13 if separate else 0)
	var waist := 171+fit*17+pad
	var first := 0 if lower>1 else (3 if lower==1 else 5)
	var sections := [
		[245,308-fit*24+pad,231+pad,-27],[281,304-fit*24+pad,227+pad,-27],
		[411,301-fit*20+pad,216+pad,-26],[601,294-fit*14+pad,204+pad,-24],
		[674,290-fit*13+pad,199+pad,-23],[782,284-fit*9+pad,193+pad,-21],
		[850,272-fit*6+pad,190+pad,-19],[919,253+pad,181+pad,-15],
		[963,227+pad,166+pad,-13],[1017,waist+17,137+pad,-14],[1060,waist-9,122+pad,-16]]
	var start: Array = sections[first]
	# The skirt and its rolled hem share pleats, drift and side seams.
	for j in range(first,sections.size()):
		var row: Array = sections[j]
		skirt_section(row,row[0],0,CLOTH,(j-first)/float(sections.size()-1-first))
	for j in 5:
		skirt_section(start,start[0]+[-1,-4,0,24,30][j],[-7,3,6,5,1][j],SEAM,j/4.)
	loft([[998,waist+51,166+pad,-14],[1021,waist+28,154+pad,-14],
		[1052,waist+16,142+pad,-16],[1084,waist+8,135+pad,-16],
		[1087,waist-12,118+pad,-16]],SEAM,PI,64)


func skirt_section(row: Array, y: float, rim: float, paint: Color, v: float) -> void:
	var depth := 1.-smoothstep(800.,1060.,y)
	for i in 97:
		var a := TAU*(i/96.-.5)
		var b := a+.00012*y+.021*sin(a*5.+.002*y)
		var tuck := .72*cos(b*12.)-.31*cos(b*24.)+.16*sin(a*7.+.001*y)
		var r := 1.+(.017+.049*depth)*tuck
		var edge := depth*(3.8*sin(a*6.+.58)+2.*cos(b*12.))
		vertex(Vector3((row[1]+rim)*sin(a)*r,y+edge,(row[2]+rim)*cos(a)*r+row[3]),paint,i/96.,v,97)


func trousers(kind: String, lower: int, layer: int) -> void:
	var bare := kind == "legs"
	var pad := -14 if bare else 6*(layer-1)
	var short_legs := lower == 1
	loft([[846,195+pad,119+pad,-13],[948,179+pad,131+pad,-19],
		[1026,158+pad,113+pad,-19]],LINING if bare else CLOTH)
	if not bare and lower == 0:
		return
	for s in [-1,1]:
		joint = 2 if s < 0 else 6
		var x: int = s*152
		loft([[507,74+pad,80+pad,-16,x],[584,87+pad,88+pad,-13,x],
			[694,99+pad,115+pad,-13,132*s],[836,109+pad,121+pad,-18,112*s],
			[946,101+pad,121+pad,-18,97*s]],LINING if bare else CLOTH,PI,20)
		if short_legs:
			continue
		joint += 1
		loft([[136,56+pad,59+pad,-68,x],[289,66+pad,72+pad,-61,x],
			[413,71+pad,78+pad,-42,x],[514,72+pad,77+pad,-18,x],
			[558,76+pad,82+pad,-14,x]],SKIN if bare else CLOTH,PI,20)
		if not bare:
			loft([[132,60+pad,65+pad,-68,x],[154,61+pad,67+pad,-67,x]],SEAM,PI,20)


func foot(kind: String, s: int, upper: int) -> void:
	var x := s*152
	joint = 3 if s < 0 else 7
	var sock := kind in ["SOCKS","CHAUSSE"]
	var bare := kind == "foot"
	var tall := upper > 0
	var top := 503 if upper > 1 else (412 if tall else (224 if sock or kind == "BOOTS_LOW" else 146))
	if not bare and kind != "SANDAL":
		var w := (69 if sock else 88) if tall else (62 if sock else 72)
		var z := -41 if tall else -66
		var ankle := 59 if sock else 67
		loft([[90,ankle,ankle+4,-60,x],[138,ankle,ankle+5,-69,x],[top,w,w+4,z,x]],CLOTH,PI,20)
		loft([[top-20,w+3,w+7,z-1,x],[top,w+5,w+9,z,x],[top,w-8,w-4,z,x]],SEAM,PI,20)
	joint += 1
	var pad := -9 if sock or bare else 0
	if kind == "SANDAL":
		loft([[-8,82,169,9,x],[17,83,171,9,x]],SOLE,PI,22)
		for z in [37,103]:
			var rise := 111 if z==37 else 88
			var width := 77 if z==37 else 65
			var strap := []
			for i in 17:
				var a := PI*i/16.
				strap.append(Vector4(x+width*cos(a),13+rise*pow(sin(a),.71),z,14))
			cord(strap,CLOTH,12,1.28)
		return
	if not bare and not sock:
		loft([[-8,83,170,8,x],[15,86,175,9,x],[26,83,169,8,x]],SOLE,PI,32)
	loft([[-6 if pad else 19,84+pad,170+pad,8,x],[63,80+pad,162+pad,6,x],
		[87,77+pad,139+pad,-8,x],[122,71+pad,89+pad,-49,x],
		[157,64+pad,69+pad,-68,x]],SKIN if bare else CLOTH,PI,32)
	if not bare and not sock:
		loft([[23,84,171,8,x],[29,85,171,8,x],[34,83,169,8,x]],SEAM,PI,32)


func cloak(short_cape: bool) -> void:
	var shell: Array = Cages.parts.mantle_cage[0]
	var points: PackedVector3Array = shell[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = shell[Mesh.ARRAY_TEX_UV]
	chart(shell,3)
	var start := count
	second = HIP
	for i in points.size():
		var p := points[i]*3200.
		if short_cape:
			p.y += 377.*clampf((1371.-p.y)/792.,0.,1.)
		blend = .81*(1.-smoothstep(878.,1410.,p.y))
		vertex(p,CLOTH,uv[i].x,uv[i].y,0)
	for index in shell[Mesh.ARRAY_INDEX]:
		tool.add_index(start+index)
	second = -1
	blend = 0.
	loft([[1432,288,211,-52,0,86],[1492,265,198,-52,0,63],
		[1547,188,159,-54,0,47],[1558,77,85,-42,0,21]],CLOTH)
	loft([[1430,292,215,-52,0,86],[1447,288,214,-52,0,82]],SEAM)


func headwear(kind: String, layer: int) -> void:
	var pad := 10*(layer-1)
	match kind:
		"VEIL_FACE","MASK":
			loft([[1580,139,158,-6],[1637,140,163,-7],[1662,132,150,-7]],CLOTH,1.94)
		"HELM":
			loft([[1745,169,189,-10],[1817,165,183,-10],[1879,129,147,-14],
				[1911,88,107,-15],[1939,2,2,-18]],CLOTH)
			loft([[1742,165,183,-10],[1749,175,193,-10],[1781,174,191,-10]],SEAM)
		"HOOD","VEIL_HEAD":
			var rows := [[1496,198,176,-60,.71],[1659,192,212,-26,.84],
				[1750,187,204,-8,.67],[1812,176,198,-8,0.0],
				[1900,123,149,-9,0.0],[1952,1,1,-7,0.0]]
			for j in rows.size():
				var row: Array = rows[j]
				for i in 49:
					var u := float(i)/48
					var a := lerpf(row[4],TAU-row[4],u)
					vertex(Vector3(sin(a)*row[1],row[0],row[3]+cos(a)*row[2]),CLOTH,u,j/5.0,49)
		"TURBAN","SCARF_HEAD":
			loft([[1753,155,172,-9],[1801,173,194,-11],[1862,148,165,-14],
				[1911,95,107,-13],[1931,1,1,-14]],CLOTH)
			for y in [1763,1794,1825]:
				loft([[y,171,192,-11,0,11],[y+19,180,199,-11,0,15],
					[y+41,164,181,-11,0,18]],CLOTH)
		_:
			loft([[1791,164+pad,185+pad,-9],[1831,170+pad,192+pad,-10,-5],
				[1880,142+pad,161+pad,-17,-12],[1917,91+pad,104+pad,-24,-16],
				[1932,1,1,-22,-13]],CLOTH,PI,48,.012)
			loft([[1766,130+pad,150+pad,-9],[1767,171+pad,194+pad,-9],
				[1799,175+pad,197+pad,-9],[1803,160+pad,182+pad,-9]],SEAM,PI,48)
