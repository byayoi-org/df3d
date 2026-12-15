extends "res://scripts/character_mesh.gd"


func build(key: String, material: ShaderMaterial, cut := 0) -> ArrayMesh:
	fit = cut
	begin(HEAD)
	var pieces := key.split("-")
	if key == "face":
		sculpt()
	else:
		var style := int(pieces[1])
		var length := float(pieces[2])
		match pieces[0]:
			"hair":
				hair(style,length)
			"beard":
				beard(style,length)
			"moustache":
				moustache(length)
			"sideburns":
				sideburns(style,length)
	return finish(key,material)


func sculpt() -> void:
	# One surface from inside the collar to the crown. Sections give side
	# height, X/Z radii, Z centre, then front/back heights and chest weight.
	var profile := [
		[1484,78+fit*6,73,-42,1484,1484,1.0],
		[1523,64+fit*7,63,-38,1523,1523,1.0],
		[1545,56+fit*7,56,-36,1543,1547,.97],
		[1559,50+fit*6,52,-34,1556,1563,.76],
		[1574,46+fit*5,49,-31,1570,1582,.48],
		[1586,45+fit*4,50,-29,1581,1598,.16],
		[1592,49+fit*4,55,-24,1584,1606,0.0],
		# The chin projects and dips below the throat as the nape rises.
		[1596,58,67,-17,1579,1613],[1602,69,82,-10,1576,1620],
		[1608,78,98,-6,1579,1625],[1616,88,108,-3,1589,1629],
		[1625,96,115,-3,1604,1634],[1635,103,120,-2,1620,1639],
		[1646,109,125,-3,1635,1648],[1653,112,128,-5,1646,1653],
		[1660,115,132,-7],[1671,119,135,-8],
		[1685,122,137,-9],[1702,124,140,-9],[1723,125,143,-10],
		[1752,124,144,-11],[1785,118,139,-13],[1815,103,123,-15],
		[1840,81,95,-14],[1858,49,62,-13],[1865,25,32,-13]
	]
	for j in profile.size():
		var ring: Array = profile[j]
		var neck := ring.size() > 6
		second = CHEST if neck else -1
		blend = ring[6] if neck else 0.0
		var v := float(j)/profile.size()
		for i in 65:
			var u := float(i)/64
			var a := (u-.5)*TAU
			var front := cos(a)
			var y: float = ring[0]
			if ring.size() > 4:
				y = lerpf(y,ring[4 if front > 0 else 5],front*front)
			var x: float = sin(a)*ring[1]
			var z: float = ring[3]+front*ring[2]
			if neck:
				vertex(Vector3(x,y,z),SKIN,u,v,65)
				continue
			var chin := (1.-smoothstep(1582.,1654.,y))*smoothstep(-.75,.55,front)
			x *= 1.+fit*chin*.15
			if fit>0:
				y -= 10.*chin
				z += chin*8.*front
			if front > 0:
				z += 12.0*sin(2*a)*sin(2*a)*smoothstep(1580,1640,y)*(1.0-smoothstep(1740,1820,y))
				z += (7.+fit*3.)*exp(-pow(x/12.0,2)-pow((y-1652)/11.0,2))
				z += maxf(fit,0)*4.*exp(-pow((y-1706.)/13.,2))
			vertex(Vector3(x,y,z),FACE,u,v,65)
	close_ring(count-65,64,Vector3(0,1868,-13),FACE,true)
	for s in [-1,1]:
		# Tilt the helix out from the cheek, with the lobe tucked below.
		bead(Vector3(s*119,1662,-2),Vector3(18,30,15),SKIN,22)
		cord([Vector4(s*113,1680,8,2),Vector4(s*122,1688,8,4),
			Vector4(s*132,1684,6,4),Vector4(s*137,1672,4,4),
			Vector4(s*134,1656,6,4),Vector4(s*128,1645,8,4),
			Vector4(s*122,1642,8,2)],SKIN,10)
		cord([Vector4(s*128,1677,10,2),Vector4(s*126,1665,13,3),
			Vector4(s*121,1658,14,1)],SKIN,8)
		bead(Vector3(s*124,1643,3),Vector3(10,12,10),SKIN,14)


# Interpolate cross sections instead of stretching a sphere into a strand.
func lock(points: Array, flat := .55) -> void:
	var path := []
	for j in points.size()-1:
		var a: Vector4 = points[maxi(j-1,0)]
		var b: Vector4 = points[j]
		var c: Vector4 = points[j+1]
		var d: Vector4 = points[mini(j+2,points.size()-1)]
		path.append(b)
		path.append((b+c)*.5625 - (a+d)*.0625)
	path.append(points.back())
	cord(path, HAIR, 10, flat)


func fringe(long_hair: bool, parted: bool) -> void:
	if fit>0:
		for i in range(-4,5):
			var t := i*.25
			var z := 145.-73.*t*t
			lock([Vector4(34*t,1889,18,11),Vector4(78*t,1852,91-39*t*t,29),
				Vector4(112*t-8,1801,z-16,25),Vector4(116*t-17,1765,z-6,16),
				Vector4(113*t-25,1741-18*t*t+9*sin(i*4.),z-3,1)],.54)
		for s in [-1,1]:
			lock([Vector4(88*s,1837,49,14),Vector4(117*s,1764,51,23),
				Vector4(125*s,1710,44,18),Vector4(118*s,1662,53,.6)])
		return
	# Centre part, overlapping tapered fringe and cheek-length temple pieces.
	var shift := 19 if parted else 0
	for i in range(-3,4):
		var u := i/3.0
		lock([Vector4(3,1896,11,4),Vector4(u*38,1860,98,21),
			Vector4(u*74+7,1797,143-31*u*u,19),Vector4(u*87+4,1756,151-36*u*u,18),
			Vector4(u*91+11,1706+8*cos(i*3.5),145-39*u*u,.6)],.43)
	lock([Vector4(-20,1896,5,8),Vector4(-23,1872,79,28),Vector4(-23,1821,135,35),
		Vector4(-15+shift,1761,147,27),Vector4(-18+shift,1714,146,16),Vector4(-7+shift,1700,144,.6)])
	lock([Vector4(-17,1897,7,5),Vector4(10,1868,89,21),Vector4(25,1811,139,29),
		Vector4(31+shift,1750,142,21),Vector4(45+shift,1726,132,10),Vector4(57+shift,1719,119,.6)])
	for s: int in [-1,1]:
		var end := 1564 if long_hair else 1635
		var delta := 10 if s == 1 else -7
		lock([Vector4(-15,1896,6,4),Vector4(39*s,1868,75,21),Vector4(64*s,1815,113,32),
			Vector4(78*s,1765,116,24),Vector4((96+delta)*s,1726,89,14),
			Vector4((93+delta)*s,1686,96,.8)])
		lock([Vector4(71*s,1843,68,17),Vector4(100*s,1786,77,26),Vector4(111*s,1712,69,24),
			Vector4(112*s,1641,67,14),Vector4(88*s,end,71,.4)],.67)
		lock([Vector4(89*s,1834,42,14),Vector4(122*s,1767,34,26),Vector4(128*s,1702,38,20),
			Vector4(130*s,1655,40,12),Vector4(116*s,end+19,49,.8)])
		if not long_hair:
			lock([Vector4(72*s,1853,-39,11),Vector4(116*s,1797,-52,28),
				Vector4(125*s,1729,-63,24),Vector4(154*s,1689,-65,.7)])
	if parted:
		lock([Vector4(26,1867,73,6),Vector4(-6,1832,123,21),Vector4(-39,1778,144,19),
			Vector4(-76,1740,116,11),Vector4(-96,1718,96,.7)])


func hair(style: int, length: float) -> void:
	# The open edge follows the hairline, descending behind the ears.
	var cropped := length < 25
	var full := length >= 75
	for j in 13:
		var v := j/12.0
		for i in 49:
			var u := i/48.0
			var a := (u-.5)*TAU
			var edge := 1.95-.76*cos(a)+.03*sin(8*a)
			var phi := lerpf(edge,.003,v)
			var r := sin(phi)*(1.0+.012*sin(a*15+phi))
			var extra := 8 if cropped else 15
			vertex(Vector3((125+extra)*r*sin(a),1720+(161+extra)*cos(phi),-10+(146+extra)*r*cos(a)),HAIR,u,v,49)
	if cropped:
		return
	var drop := minf(870,length*1.72)
	var loose := style == 0 or style == 5
	for i in 9:
		var a := (i-4)*.308
		var x := sin(a)
		var z := -cos(a)
		var tip := 1610-minf(66,drop*.39) + 12*cos(5*a)
		var path := [Vector4(59*x,1857,71*z,20),Vector4(109*x,1799,140*z-6,34),
			Vector4(126*x,1703,160*z-3,33),Vector4(124*x,1636,143*z,27)]
		if full and loose:
			path.append(Vector4(153*x,1540,136*z-94,32))
			path.append(Vector4(162*x,1535-drop*.49,111*z-146,39))
			path.append(Vector4(169*x,1540-drop*.76,95*z-154,32))
			path.append(Vector4(175*x,1580-drop+29*cos(7*a),87*z-155,1))
		else:
			path.append(Vector4(128*x,tip,123*z,.6))
		lock(path,.72)
	fringe(full,not full or style == 0)
	if style == 1:
		plait(Vector3(0,1664,-163),Vector3(0,1618-drop,-236),41)
	elif style == 2:
		for s in [-1,1]:
			lock([Vector4(119*s,1771,-12,20),Vector4(131*s,1676,3,30),
				Vector4(123*s,1611,68,27),Vector4(109*s,1562,111,21)])
			plait(Vector3(111*s,1577,110),Vector3(118*s,1561-drop,151),24)
	elif style == 3:
		for i in range(-2,3):
			lock([Vector4(9*i,1772,-141,22),Vector4(19*i,1750,-221,33),
				Vector4(24*i,1644-drop*.4,-265,36),Vector4(31*i,1650-drop,-234,1)])


func beard(style: int, length: float) -> void:
	var drop := minf(570,length*1.24)
	var braided := style in [1,2]
	var fall := minf(drop,63.) if braided else drop
	var full := smoothstep(0.,75.,fall)
	var sweep := smoothstep(38.,245.,fall)
	var width := 76.+fit*8.
	var bottom := lerpf(1566. if fit>0 else 1576.,1594.,full)-fall
	var tip_z := 94.+54.*full+45.*sweep
	# Close the undercoat above the free tips. Long beards curve out over
	# the chest, while short ones follow the underside of the chin.
	var base := count
	loft([[lerpf(bottom,1586.,.39),width*.48,19.+7.*full,tip_z-17.],
		[lerpf(bottom,1586.,.68),width*.83,30.+9.*full,71.+31.*full+42.*sweep],
		[1586,width,51.+9.*full,65],[1602,width-5.,47,69],[1614,51,26,75]],HAIR,PI,32)
	close_ring(base,32,Vector3(0,lerpf(bottom,1586.,.24),tip_z-9.),HAIR,false)
	for i in range(-4,5):
		var a := i/4.0
		var side := a*a
		var x := a*width
		var root := 1586.+18.*side
		var wave := sin(i*2.4)
		var y := lerpf(bottom,root,.38*side+.11*absf(wave))
		var z := tip_z-19.*side+7.*wave
		var r := 13.+8.*full
		lock([Vector4(x*1.1,1612.+24.*side,111.-56.*side,6.),
			Vector4(x,root,120.+12.*full-51.*side,r),
			Vector4(x*.94,lerpf(root,y,.17),115.+26.*full+13.*sweep-43.*side,r),
			Vector4(x*.78+5.*wave,lerpf(root,y,.49),108.+47.*full+32.*sweep-30.*side,r*.91),
			Vector4(x*.53,lerpf(root,y,.81),z+8.,r*.56),
			Vector4(x*.41+6.*wave,y,z,0.)],.74)
	if not braided:
		return
	var tie := lerpf(1586.,bottom,.49)
	var braid_z := lerpf(107.,137.,full)
	var size := minf(1.,drop/63.)
	if style == 2:
		for s in [-1,1]:
			plait(Vector3(s*38,tie,braid_z),Vector3(s*52,tie-drop,braid_z+18.*size),29.*size)
	else:
		plait(Vector3(0,tie,braid_z),Vector3(0,tie-drop,braid_z+35.*size),44.*size)


func moustache(length: float) -> void:
	var half_width := clampf(length*.46,23,94)
	for s in [-1,1]:
		var w: float = s*half_width
		lock([Vector4(s*2,1633,123,5),Vector4(w*.33,1630,123,10),
			Vector4(w*.66,1620,116,13),Vector4(w*.86,1611,107,9),
			Vector4(w,1616,95,.5)])


func sideburns(style: int, length: float) -> void:
	var bottom := 1655-minf(220,length*.9)
	for s in [-1,1]:
		lock([Vector4(s*109,1701,48,11),Vector4(s*112,1654,45,15),
			Vector4(s*100,1627,57,16),Vector4(s*91,maxf(bottom,1597),65,.5)])
		if style == 1:
			plait(Vector3(s*103,1636,53),Vector3(s*102,bottom,93),15)
		elif bottom < 1597:
			lock([Vector4(s*100,1627,58,14),Vector4(s*102,1588,67,17),
				Vector4(s*95,bottom,88,1)])
