extends "res://scripts/accessory.gd"

# Project individual threads onto the item's triangles in bind space. The
# raised relief follows the same joint as the decorated part of the garment.
const THREAD := Color(1,1,1,.8)
const CELL := 18.
var grid := {}
var origin := Vector2.ZERO
var span := 1.
var aspect := Vector2.ONE
var direction := 1.
var ink := POLISHED
var center := Vector2.ZERO
var scale := 1.
var angle := 0.
var mirror := 1.


func index_surface(mesh: ArrayMesh) -> void:
	var arrays := mesh.surface_get_arrays(0)
	var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	for i in range(0,indices.size(),3):
		var a := points[indices[i]]*1000.
		var b := points[indices[i+1]]*1000.
		var c := points[indices[i+2]]*1000.
		var lo := a.min(b).min(c)
		var hi := a.max(b).max(c)
		if hi.x<origin.x-span or lo.x>origin.x+span or hi.y<origin.y-span or lo.y>origin.y+span:
			continue
		var normal := (b-a).cross(c-a)
		if absf(normal.z)<.0001:
			continue
		var tri := [Vector2(a.x,a.y),Vector2(b.x,b.y),Vector2(c.x,c.y),normal/normal.z,normal.dot(a)/normal.z]
		for x in range(floori(lo.x/CELL),floori(hi.x/CELL)+1):
			for y in range(floori(lo.y/CELL),floori(hi.y/CELL)+1):
				var cell := Vector2i(x,y)
				if not grid.has(cell):
					grid[cell]=[]
				grid[cell].append(tri)


func project(p: Vector2) -> Vector3:
	var q := origin+span*aspect*p
	var height := -INF
	for tri in grid.get(Vector2i((q/CELL).floor()),[]):
		if Geometry2D.point_is_inside_triangle(q,tri[0],tri[1],tri[2]):
			height = maxf(height,direction*(tri[4]-tri[3].x*q.x-tri[3].y*q.y))
	return Vector3(q.x,q.y,direction*(height+.85))


func strand(points: Array, thickness := .045) -> void:
	var path := []
	var last := Vector2.ZERO
	var radius := maxf(.34,span*scale*thickness)
	var phase := 0.
	for i in points.size():
		var q: Vector2 = center+scale*(points[i]*Vector2(mirror,1)).rotated(angle)
		if i>0:
			var delta := q-last
			var steps := maxi(1,ceili(delta.length()*span/(minf(3.,radius*.8) if ink==THREAD else 5.)))
			var crosswise := delta.orthogonal().normalized()*radius*.76/span
			for k in range(0 if i==1 else 1,steps+1):
				var point := last.lerp(q,float(k)/steps)
				var pos := project(point)
				if pos.is_finite():
					if ink==THREAD:
						# A satin stitch crosses the stroke and buries both ends
						# in the cloth. Use a fine ground thread under the loops.
						var a := project(point-crosswise)
						var b := project(point+crosswise)
						if a.is_finite() and b.is_finite():
							var r := radius*.45
							var arch := direction*radius*(.64+.12*cos(phase))
							cord([Vector4(a.x,a.y,a.z-direction*.48,r),Vector4(pos.x,pos.y,pos.z+arch,r),
								Vector4(b.x,b.y,b.z-direction*.48,r)],THREAD,5)
							phase += 1.37
					path.append(Vector4(pos.x,pos.y,pos.z,radius*(.72 if ink==THREAD else 1.)))
				else:
					if path.size()>1:
						cord(path,ink,6)
					path.clear()
		last=q
	if path.size()>1:
		cord(path,ink,6)


func ellipse(x: float,y: float,w: float,h: float,t := .04) -> void:
	var path := []
	for i in 25:
		path.append(Vector2(x+w*cos(i*TAU/24.),y+h*sin(i*TAU/24.)))
	strand(path,t)


func poly(points: Array, thickness := .047) -> void:
	var path := []
	for i in range(0,points.size(),2):
		path.append(Vector2(points[i],points[i+1]))
	strand(path,thickness)


func moose() -> void:
	# Frontal head with palmate antlers, bell, long muzzle and ears.
	for s in [-1,1]:
		poly([.08*s,-.83,.24*s,-.74,.19*s,-.41,.32*s,-.01,.26*s,.22,
			.21*s,.29,0,.26],.054)
		poly([.28*s,.09,.55*s,.14,.64*s,.02,.43*s,-.03,.32*s,.03],.042)
		poly([.22*s,.18,.53*s,.33,.78*s,.5,.91*s,.83],.055)
		for i in 4:
			var x := .41+.128*i
			var y := .31+.109*i
			poly([s*x,y,s*(x-.084),y+.16,s*(x-.062),y+.34],.042)
		ellipse(.174*s,-.112,.052,.043)
		ellipse(.106*s,-.626,.026,.036,.029)
		poly([.11*s,-.28,.068*s,-.53],.028)
	poly([-.145,-.805,0,-.9,.147,-.805],.057)
	poly([-.16,-.724,0,-.76,.16,-.724],.025)


func figure(token: String, verb: int) -> void:
	if token=="MOOSE":
		moose()
		return
	if token not in ["DWARF","HUMAN","ELF","GOBLIN","KOBOLD"]:
		# Quadruped silhouette at the scale of a stitch.
		ellipse(-.12,.04,.58,.32,.077)
		ellipse(.548,.35,.238,.193,.08)
		poly([-.58,.21,-.79,.41,-.91,.21],.076)
		for x in [-.52,-.25,.15,.34]:
			poly([x,-.12,x+.077,-.46,x,-.722,x+.12,-.722],.065)
		if "BIRD" in token or "EAGLE" in token:
			poly([-.3,.18,-.68,.88,-.08,.64,.32,.2])
		return
	var h := .48 if token=="DWARF" else .63
	ellipse(0,h,.235,.25,.071)
	var width := .35 if token=="DWARF" else .27
	poly([-width,h-.35,0,h-.28,width,h-.35,.18,-.34,-.18,-.34,-width,h-.35],.069)
	for s in [-1,1]:
		var hand := Vector2(.59,-.34)
		var elbow := Vector2(.41,-.03)
		match verb:
			5,7,17:
				if s>0: hand.y=.62
			8: hand=Vector2(.74,.22)
			12,15,31,47:
				hand=Vector2(.62,.78)
				elbow=Vector2(.51,.34)
			14,19,22,37:
				hand=Vector2(.18,.36)
				elbow=Vector2(.43,.04)
			6,29:
				hand=Vector2(-.23,.24)
			23,36,40:
				hand=Vector2(0,.21)
		poly([width*s,h-.35,elbow.x*s,elbow.y,hand.x*s,hand.y],.064)
		if verb in [23,36,40]:
			poly([.125*s,-.29,.33*s,-.51,.12*s,-.64],.074)
		else:
			var step := .57 if verb==11 else .28
			poly([.125*s,-.29,step*s,-.78,(step+.13)*s,-.78],.073)


func leaf(x: float,y: float,s: int) -> void:
	poly([x,y,x+s*.15,y+.26,x+s*.48,y+.32,x+s*.29,y+.04,x,y],.035)
	poly([x,y,x+s*.37,y+.258],.02)


func plant(tree: bool, _token := "") -> void:
	poly([0,-.89,0,.51],.067 if tree else .044)
	if tree:
		for i in 3:
			var y := -.39+i*.322
			var w := .77-.17*i
			poly([-w,y,0,y+.65,w,y,-w,y],.046)
		poly([-.23,-.88,0,-.78,.23,-.88])
	else:
		leaf(0,-.66,1)
		leaf(0,-.39,-1)
		for i in 6:
			var unit := Vector2.from_angle(i*TAU/6.)
			var q := Vector2(0,.39)
			strand([q+unit*.08,q+unit.rotated(-.38)*.34,q+unit*.54,
				q+unit.rotated(.38)*.34,q+unit*.08],.039)
		ellipse(0,.39,.095,.095)


func gem(token: String) -> void:
	var square := "SQUARE" in token or "TABLE" in token or "RECTANGULAR" in token or "BAGUETTE" in token
	var edge := []
	var inner := []
	if square:
		var w := .46 if "BAGUETTE" in token else (.63 if "RECTANGULAR" in token else .82)
		var top := w*.65 if "TAPERED" in token else w
		edge = [Vector2(-w,-.82),Vector2(w,-.82),Vector2(top,.82),Vector2(-top,.82)]
	elif "EMERALD" in token or "RADIANT" in token:
		var w := .56 if "EMERALD" in token else .76
		for s in [-1,1]:
			edge.append_array([Vector2(w,.58)*s,Vector2(w-.21,.81)*s,Vector2(.21-w,.81)*s,Vector2(-w,.58)*s])
	else:
		var n := 12 if "BRILLIANT" in token or "ROSE" in token else 8
		if "TRILLION" in token or "TETRAHEDRON" in token:
			n = 3
		elif "POINT" in token or "OCTAHEDRON" in token:
			n = 4
		elif "CUBE" in token or "ICOSAHEDRON" in token:
			n = 6
		elif "DODECAHEDRON" in token:
			n = 10
		elif "OVAL" in token or "MARQUISE" in token or "PEAR" in token or "CUSHION" in token or "BRIOLETTE" in token:
			n = 16
		for i in n:
			var q := Vector2.DOWN.rotated(i*TAU/n)*.89
			if "PEAR" in token or "BRIOLETTE" in token:
				q.x *= .71-.29*q.y
			elif "OVAL" in token:
				q.x *= .68
			elif "MARQUISE" in token:
				q.x *= .58*(1.-absf(q.y)*.66)
			elif "CUSHION" in token:
				q = Vector2(signf(q.x)*sqrt(absf(q.x)),signf(q.y)*sqrt(absf(q.y)))*.85
			edge.append(q)
	edge.append(edge.front())
	strand(edge,.055)
	if "CABOCHON" in token:
		strand([Vector2(-.36,.13),Vector2(-.28,.43),Vector2(-.13,.55)],.035)
		return
	var pointed := "POINT" in token or "ROSE" in token or token in ["PLATONIC_TETRAHEDRON","PLATONIC_OCTAHEDRON"]
	var step_cut := "EMERALD" in token or "TABLE" in token or "BAGUETTE" in token
	var split := "BRILLIANT" in token or "RADIANT" in token or "BRIOLETTE" in token
	for i in edge.size():
		var q: Vector2 = edge[i]
		inner.append(q*.58)
		if i==edge.size()-1:
			break
		var next: Vector2 = edge[i+1]
		if pointed:
			strand([q,Vector2.ZERO],.033)
		elif split:
			strand([q,q.lerp(next,.5)*.58,next],.032)
		else:
			strand([q,q*.58],.037)
		if step_cut:
			strand([q*.79,next*.79],.025)
	if not pointed:
		strand(inner,.041)


func die(token: String) -> void:
	var n := int(token.get_slice("_",2))
	poly([-.54,.65,0,.92,.54,.65,.54,-.65,0,-.92,-.54,-.65,-.54,.65])
	for j in n/2-1:
		var x := -.54*cos(TAU*(j+1)/n)
		var y := .65+.27*(1.-absf(x)/.54)
		poly([x,-y,x,y],.036)
	poly([-.54,.65,0,.42,.54,.65],.036)


func symbol(token: String) -> void:
	if "LONG_DIE" in token:
		die(token)
		return
	if "CUT_GEM" in token or "PLATONIC" in token or "CABOCHON" in token:
		gem(token)
		return
	match token:
		"SQUARE": poly([-.77,-.77,.77,-.77,.77,.77,-.77,.77,-.77,-.77])
		"CROSS":
			poly([-.86,0,.86,0],.105)
			poly([0,-.86,0,.86],.105)
		"DIAMOND": poly([0,.99,.76,0,0,-.99,-.76,0,0,.99])
		"MOUNTAIN": poly([-.93,-.63,0,.85,.93,-.63,-.93,-.63])
		"CLOUD": poly([-.8,-.18,-.91,.24,-.51,.42,-.19,.68,.14,.57,.32,.29,.61,.32,.92,0,.72,-.23,-.8,-.18])
		"CIRCLE": ellipse(0,0,.85,.85)
		"MOON":
			ellipse(0,0,.86,.86)
			ellipse(.29,.41,.15,.14,.023)
			ellipse(-.33,-.22,.21,.17,.024)
			ellipse(.11,-.56,.075,.073,.026)
		"SMOOTH_PEBBLE": ellipse(0,0,.89,.54)
		"GIZZARD_STONE": poly([-.85,-.26,-.58,.49,.18,.68,.81,.38,.83,-.18,.25,-.66,-.61,-.56,-.85,-.26])
		"CRESCENT":
			var arc := []
			for i in 19:
				arc.append(Vector2(.26,0)+Vector2.from_angle(PI*.46+i*PI*1.08/18.)*.87)
			for i in 19:
				arc.append(Vector2(.91,0)+Vector2.from_angle(PI*1.33-i*PI*.66/18.)*1.04)
			strand(arc,.07)
		"WAVE":
			for i in range(-1,2):
				var line := []
				for j in 25:
					line.append(Vector2((j-12)*.075,.15*sin(TAU*j/24.)+i*.36))
				strand(line)
		"STAR":
			var star := []
			for i in 11:
				star.append(Vector2.DOWN.rotated(i*TAU/10.)*(.39 if i%2 else .95))
			strand(star)
		"SUN":
			ellipse(0,0,.5,.5)
			for i in 12:
				var v := Vector2.from_angle(i*TAU/12.)
				strand([v*.63,v*.97])
		_:
			ellipse(0,0,.84,.67 if "OVAL" in token else .84)


# item_type in the 53.17 art record. Keep unsupported objects in the
# design metadata without replacing them with an unrelated ornament.
func object_motif(id: int) -> void:
	match id:
		1,44: gem("ROUND_BRILLIANT_CUT_GEM")
		3,4,76: symbol("GIZZARD_STONE")
		6,7,15,16,35,78,79,87,90:
			poly([-.57,-.84,-.57,.84,.57,.84,.57,-.84,-.57,-.84])
			if id in [15,35]: poly([0,.84,0,-.84])
			if id==6: ellipse(.37,0,.07,.07)
			if id in [16,79]:
				for i in range(-2,3): poly([i*.19,-.84,i*.19,.84],.031)
			if id in [15,79]: poly([-.57,0,.57,0])
		10:
			for y in [-.51,0.,.51]: ellipse(0,y,.23,.32)
		11,31:
			poly([-.23,.81,.23,.81,.14,.44,.59,.06,.57,-.63,.27,-.79,-.34,-.79,
				-.57,-.58,-.59,.06,-.14,.44,-.23,.81])
			poly([-.22,.45,.22,.45])
		12:
			poly([-.56,.8,.56,.8,.43,.17,0,-.09,-.43,.17,-.56,.8])
			poly([0,-.09,0,-.68,-.34,-.77,.34,-.77,0,-.68])
		17,18:
			var w := .73 if id==17 else .56
			poly([-.55,.69,.55,.69,w,0,.47,-.72,-.47,-.72,-w,0,-.55,.69])
			for y in [-.45,.42]: poly([-.56,y,.56,y])
		20:
			poly([-.88,.25,.88,.25,.88,.09,-.88,.09,-.88,.25])
			for x in [-.66,.66]: poly([x,.09,x,-.74],.075)
		25,58:
			poly([-.29,.72,0,.51,.29,.72,.79,.46,.68,.05,.47,.19,.55,-.79,-.55,-.79,-.47,.19,-.68,.05,-.79,.46,-.29,.72])
		26:
			poly([-.63,.74,-.07,.74,.03,-.21,.62,-.32,.76,-.64,-.66,-.64,-.63,.74])
			poly([-.65,-.49,.68,-.49])
		27:
			poly([0,.84,.64,.58,.58,-.35,0,-.89,-.58,-.35,-.64,.58,0,.84])
		28:
			poly([-.76,-.1,-.64,.45,-.27,.78,.27,.78,.64,.45,.76,-.1,-.76,-.1])
			poly([-.7,-.1,-.65,-.58,-.36,-.66,-.42,-.1])
		29:
			poly([-.48,-.75,-.58,.47,-.33,.59,-.26,.78,.15,.78,.36,.57,.38,.06,.68,.31,.73,.05,.38,-.48,.38,-.75,-.48,-.75])
		37,42:
			poly([-.72,.76,0,-.04,.72,.76])
			ellipse(0,-.38,.31,.37)
		40:
			poly([-.62,-.51,-.87,.58,-.38,.13,0,.79,.38,.13,.87,.58,.62,-.51,-.62,-.51])
			poly([-.65,-.33,.65,-.33])
		41,43,74,80,81:
			ellipse(0,0,.8,.8)
			ellipse(0,0,.25 if id in [80,81] else .57,.25 if id in [80,81] else .57)
		54,56,91: plant(false)
		60:
			poly([-.61,.81,.61,.81,.67,-.79,.16,-.79,0,.02,-.16,-.79,-.67,-.79,-.61,.81])
		30,32,61:
			poly([-.69,.48,-.53,.74,.53,.74,.69,.48,.69,-.73,-.69,-.73,-.69,.48])
			poly([-.69,.23,0,.04,.69,.23])
		89:
			for s in [-1,1]:
				poly([0,-.69,.34*s,-.53,.84*s,-.53,.84*s,.68,.34*s,.68,0,.51,0,-.69])


func picture(data: Dictionary, bounds: Vector2, size: float) -> void:
	var count_groups: int = data.elements.size()
	if count_groups==0:
		return
	var positions := []
	var radii := []
	var verbs := []
	var columns := ceili(sqrt(count_groups))
	var rows := ceili(float(count_groups)/columns)
	for i in count_groups:
		positions.append(Vector2((i%columns)*2.+1.-columns,rows-1.-2.*floorf(float(i)/columns))/columns)
		radii.append(.96/columns)
		verbs.append(-1)
	for link: Vector3i in data.relations:
		if link.x<0 or link.x>=count_groups:
			continue
		verbs[link.x]=link.z
		if link.z==1 and link.y>=0 and link.y<count_groups:
			positions[link.x]=Vector2.ZERO
			radii[link.x]=.46
			positions[link.y]=Vector2.ZERO
			radii[link.y]=-.77
	for i in count_groups:
		var element: Dictionary = data.elements[i]
		var copies := clampi(element.count,1,64)
		var around: bool = radii[i]<0
		var width := ceili(sqrt(copies))
		var height := ceili(float(copies)/width)
		for j in copies:
			var offset := Vector2((j%width)*2.+1.-width,height-1.-2.*floorf(float(j)/width))/width
			if around:
				offset = Vector2.UP.rotated(j*TAU/copies)
			center = bounds+size*(positions[i]+offset*absf(radii[i]))
			scale = size*(minf(.21,1.96/copies) if around else radii[i]/width)
			angle = PI*.5 if verbs[i] in [26,27,40] else 0.
			mirror = -1. if positions[i].x>0 else 1.
			match element.kind:
				0: figure(element.token,verbs[i])
				1,2: plant(element.kind==2,element.token)
				3: symbol(element.token)
				4: object_motif(element.id)


func anchor(item: Dictionary, host: ArrayMesh) -> void:
	var side := 1 if item.part.begins_with("L") else -1
	if item.type.begins_with("item_") and item.type!="item_backpack":
		var box := host.get_aabb()
		var mid := box.get_center()*1000.
		joint=host.surface_get_arrays(0)[Mesh.ARRAY_BONES][0]
		origin=Vector2(mid.x,mid.y)
		span=minf(box.size.x,box.size.y)*330.
		match item.type:
			"item_crown":
				origin.y=box.position.y*1000.+16.
				span=14.
			"item_amulet":
				origin.y=box.position.y*1000.+33.
				span=21.
			"item_earring":
				origin.y=box.position.y*1000.+11.
				span=5.
			"item_ring": span=3.
			"item_bracelet": span=6.
	elif item.type.begins_with("ITEM_HELM_"):
		joint=HEAD
		origin=Vector2(0,1834)
		span=66.
	elif item.type.begins_with("ITEM_SHOES_"):
		var boots: bool = item.upper>0
		joint=(3 if side<0 else 7)+(0 if boots else 1)
		origin=Vector2(side*152,198 if boots else 62)
		span=53. if boots else 34.
	elif item.type.begins_with("ITEM_GLOVES_"):
		joint=42 if side<0 else 72
		origin=Vector2(side*496,1076)
		span=25.
	elif item.type.begins_with("ITEM_PANTS_"):
		joint=HIP if "SKIRT" in item.type else 2
		origin=Vector2(0,859) if joint==HIP else Vector2(-129,715)
		span=95. if joint==HIP else 71.
	elif item.type in ["ITEM_ARMOR_CLOAK","ITEM_ARMOR_CAPE","item_backpack"]:
		direction=-1.
		origin=Vector2(0,1217)
		span=167. if item.type!="item_backpack" else 113.
	else:
		origin=Vector2(0,1292)
		span=144.+item.layer*4.


func build_relief(item: Dictionary, decoration: Dictionary, host: ArrayMesh, index: int, total: int,
		material: ShaderMaterial, skeleton: Skeleton3D, skin: Skin) -> ArrayMesh:
	begin(CHEST)
	anchor(item,host)
	# A square cut must stay square after the rig's nonuniform body and head scales.
	var pose := skeleton.transform*skeleton.get_bone_global_pose(joint)*skin.get_bind_pose(joint)
	var axes := Vector2(pose.basis.x.length(),pose.basis.y.length())
	aspect = Vector2.ONE*minf(axes.x,axes.y)/axes
	index_surface(host)
	var k: int = decoration.kind
	var columns := ceili(sqrt(total))
	var size := 1./columns
	var slot := Vector2((index%columns)*2.*size+size-1.,1.-size-2.*size*floorf(index*size))
	if k==4:
		var stud := project(Vector2(.4 if index%2==0 else -.4,.33-.8*floorf(index*.5)))
		if not stud.is_finite():
			return null
		var radius := minf(16.,span*.27)
		bead(stud,Vector3.ONE*radius*.43,POLISHED)
		loop_at(stud+Vector3(0,-radius,direction*5.),Vector3.BACK,radius,radius*.22)
	else:
		if k==0 or k==1:
			if decoration.image.is_empty():
				return null
			ink = THREAD if k==1 else POLISHED
			picture(decoration.image,slot,size)
		elif k==5:
			var top := project(Vector2.ZERO)
			if top.is_finite():
				cord([Vector4(top.x,top.y,top.z,span*.21),Vector4(top.x,top.y,top.z+span*.48,.1)],POLISHED)
		elif not decoration.shape.is_empty():
			symbol(decoration.shape)
	if count==0:
		return null
	return finish("detail",material)
