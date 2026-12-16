extends RefCounted

# All dimensions in tiles. Each prototype is a single opaque, two-sided surface.
# Store paint in CUSTOM0. In GL, MultiMesh can modulate COLOR with instance
# data. Alpha selects the surface detail in vegetation.gdshader.
const WOOD := 0.0
const BLADE := .33
const LEAF := .67
const BLOOM := 1.0
const GOLDEN_ANGLE := 2.399963
const UP := Vector3.UP
var rng := RandomNumberGenerator.new()
var points := PackedVector3Array()
var normals := PackedVector3Array()
var colors := PackedByteArray()
var uv := PackedVector2Array()
var near := PackedInt32Array()
var middle := PackedInt32Array()
var far := PackedInt32Array()


func _init(key: String) -> void:
	rng.seed = hash(key)


func build(key: String, material: ShaderMaterial, ray_flags := -1) -> ArrayMesh:
	var merged := PackedInt32Array()
	if ray_flags>0 and far.size()>240:
		merged = cluster_leaves()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = points
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_CUSTOM0] = colors
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_INDEX] = near
	var mesh := ArrayMesh.new()
	mesh.resource_name = key
	var format := Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	# Switch when the blade's bend and then its width fall below pixel scale.
	# Stem-only and leaf-only clusters can repeat a level unchanged.
	var lods := {}
	var index_count := near.size()
	if not middle.is_empty() and middle.size() <= index_count*.7:
		lods[.005] = middle
		index_count = middle.size()
	if not far.is_empty() and far.size() <= index_count*.7:
		lods[.017] = far
		index_count = far.size()
	if not merged.is_empty() and merged.size()<=index_count*.7:
		lods[.046] = merged
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], lods, format)
	mesh.surface_set_material(0, material)
	if not lods.is_empty():
		var buckets: Array[Mesh] = []
		for stream in [near]+lods.values():
			arrays[Mesh.ARRAY_INDEX] = stream
			var fixed := ArrayMesh.new()
			fixed.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays,[],{},format)
			fixed.surface_set_material(0,material)
			buckets.append(fixed)
		mesh.set_meta(&"fixed_lods",buckets)
	if ray_flags >= 0:
		arrays[Mesh.ARRAY_INDEX] = far if not far.is_empty() else near
		preload("res://scripts/ray_scene.gd").retain(mesh,arrays,ray_flags)
	return mesh


func radial(angle: float) -> Vector3:
	return Vector3(cos(angle), 0, sin(angle))


func vertex(p: Vector3, n: Vector3, color: Color, kind: float, u: float, v: float) -> void:
	points.append(p)
	normals.append(n.normalized())
	colors.append_array([color.r8, color.g8, color.b8, roundi(kind*255)])
	uv.append(Vector2(u, v))


# A tapered shoot. Keep a longitudinal strip for the thinner stems at a distance.
func stem(a: Vector3, b: Vector3, r: float, tip: float, color: Color) -> void:
	var axis := (b - a).normalized()
	var side := axis.cross(Vector3.RIGHT if absf(axis.x) < .9 else UP).normalized()
	var start := points.size()
	var sides := 6 if r > .009 else 4
	# Overlap the rings at a bend to close the outside of the joint.
	a -= axis*r*.48
	b += axis*tip*.48
	for j in sides:
		var n := side.rotated(axis, TAU * j / sides)
		vertex(a + n * r, n, color * .87, WOOD, j, 0)
		vertex(b + n * tip, n, color, WOOD, j, 1)
	for j in sides:
		var i := start + j * 2
		var k := start + ((j + 1) % sides) * 2
		near.append_array([i, i+1, k, k, i+1, k+1])
		if r > .006:
			middle.append_array([i, i+1, k, k, i+1, k+1])
	if r <= .006:
		middle.append_array([start, start+1, start+4, start+4, start+1, start+5])
	if r >= .003:
		far.append_array([start, start+1, start+sides, start+sides, start+1, start+sides+1])


# Leaf halves fold at the midrib. The UVs follow the blade so the veins stay
# attached to the surface as it arches and twists.
func leaf(base: Vector3, delta: Vector3, width: float, paint: Color, kind := LEAF) -> void:
	var side := delta.cross(UP).normalized().rotated(delta.normalized(), rng.randf_range(-.55, .55))
	var n := side.cross(delta).normalized()
	var bend := n * delta.length() * rng.randf_range(.07, .24)
	var start := points.size()
	var rows := 5 if width > .018 else 3
	vertex(base, n, paint * .67, kind, 0, 0)
	for row in rows:
		var t := (row+1.0)/(rows+1)
		var center := base + delta * t + bend * (4.0 * t * (1.0-t))
		var normal := side.cross(delta + bend * (4.0-8.0*t)).normalized()
		var radius := width * pow(sin(t * PI), .85) * (1.17-.34*t)
		for s in [-1.0, 0.0, 1.0]:
			var edge: Vector3 = side * s - normal * (rng.randf_range(.18,.41) * absf(s))
			vertex(center + edge * radius, normal + side * s * .46, paint * (.84 + .22*t), kind, s, t)
	var end := points.size()
	vertex(base + delta, side.cross(delta - 4.0*bend), paint * 1.09, kind, 0, 1)
	near.append_array([start, start+1, start+2, start, start+2, start+3])
	for row in rows-1:
		for j in 2:
			var i := start + 1 + row*3 + j
			near.append_array([i, i+3, i+1, i+1, i+3, i+4])
	near.append_array([end, end-1, end-2, end, end-2, end-3])
	var mid := start + 1 + (rows >> 1)*3
	middle.append_array([start, mid, mid+2, mid, end, mid+2])
	if kind == LEAF:
		far.append_array([start, mid, mid+2, mid, end, mid+2])


func blade(root: Vector3, length: float, width: float, color: Color) -> void:
	var dir := radial(rng.randf() * TAU)
	var shoulder := dir * rng.randf_range(.03, .31) + UP
	var lean := rng.randf_range(.12, 1.08)
	var tip := dir*lean + UP*(1.18 - .86*lean*lean + rng.randf_range(-.21,.11))
	var start := points.size()
	var twist := rng.randf_range(-1.0, 1.0)
	for j in 5:
		var t := j * .2
		var p := root + (shoulder * (2*t*(1-t)) + tip * t*t) * length
		var tangent := shoulder.lerp(tip-shoulder, t).normalized()
		var side := dir.cross(UP).rotated(tangent, twist*t)
		var normal := side.cross(tangent) + UP * .58
		var half_width := width * (1.0 - .82*t*t)
		var paint := color * (.49 + .76*t)
		vertex(p - side*half_width, normal-side*.32, paint, BLADE, -1, t)
		vertex(p + side*half_width, normal+side*.32, paint, BLADE, 1, t)
	var end := points.size()
	vertex(root+tip*length, dir.cross(UP).cross(tip-shoulder)+UP*.58, color*1.21, BLADE, 0, 1)
	for i in range(start, end-2, 2):
		near.append_array([i, i+2, i+1, i+1, i+2, i+3])
	near.append_array([end-2, end, end-1])
	middle.append_array([start, start+6, start+1, start+1, start+6, start+7, start+6, end, start+7])
	# At subpixel widths only the outer contour contributes.
	far.append_array([start, end, start+1])


func tuft(tall: bool, fine: bool) -> void:
	for i in 6:
		var root := radial(i*GOLDEN_ANGLE) * (.087*sqrt(i)) - UP*.024
		var size := rng.randf_range(.155, .237) * (1.19 if tall else .93)
		for j in (15 if fine else 12):
			var c := Color("374e24").lerp(Color("83974a"), rng.randf())
			if rng.randf() < .08:
				c = Color("958751")
			var foot := root + radial(rng.randf()*TAU)*rng.randf()*.056
			var width := rng.randf_range(.0045,.0095) * (.62 if fine else 1.0)
			blade(foot, size*rng.randf_range(.65, 1.13), width, c)
		if tall and i % 2 == 0:
			var stalk := radial(i*GOLDEN_ANGLE)*.056 + UP*size*1.43
			stem(root, root+stalk, .002, .001, Color("879040"))
			for k in 8:
				var spike := radial(k*GOLDEN_ANGLE)*.014 + UP*.03
				leaf(root+stalk*(.8+.028*k), spike, .003, Color("af9859"), BLOOM)


func rosette(flowers: bool) -> void:
	for i in 4:
		var root := radial(i*GOLDEN_ANGLE)*.078*sqrt(i) - UP*.02
		for j in 11:
			var reach := radial(j*GOLDEN_ANGLE+i)*rng.randf_range(.066, .15)
			var c := Color("385226").lerp(Color("82a04d"), rng.randf())
			leaf(root, reach + UP*rng.randf_range(.055, .14), rng.randf_range(.014, .027), c)
		if flowers:
			var bud := root + UP*rng.randf_range(.15, .22) + radial(i*3.6)*.035
			stem(root, bud, .002, .0015, Color("789037"))
			for j in 10:
				leaf(bud, radial(j*TAU/10)*.029 + UP*rng.randf_range(-.01, .01), .006, Color("fff2dc"), BLOOM)
			for j in 5:
				leaf(bud, radial(j*TAU/5)*.009 + UP*.008, .005, Color("eca719"), BLOOM)


func fern() -> void:
	for i in 10:
		var dir := radial(i*GOLDEN_ANGLE)
		var spread := .14 + .027*i
		var height := .43 - .034*i
		var prev := -UP*.033
		var paint := Color("326139").lerp(Color("7d9c3e"), rng.randf())
		for j in range(1, 11):
			var t := j*.1
			var p := dir*spread*t + UP*(height*t + .46*t*(1-t))
			stem(prev, p, .005-.003*t, .0047-.003*t, Color("6a8039"))
			if j >= 2:
				for s in [-1, 1]:
					var length := .09 * sin(PI*(t-.1))
					var out: Vector3 = dir.cross(UP) * s * length + dir*.055 + UP*(.051-t*.075)
					leaf(p, out, .008 + length*.081, paint * (.75 + .42*t))
			prev = p


func spray(a: Vector3, b: Vector3, color: Color, narrow: bool) -> void:
	stem(a, b, .003, .001, Color("745b34"))
	var dir := (b-a).normalized()
	var start := rng.randf()*TAU
	for j in 8:
		var t := .14 + j*.12
		var spread := radial(start + j*GOLDEN_ANGLE)
		var delta := spread * .83 + dir*.47 + UP*rng.randf_range(-.66, .28)
		var size := rng.randf_range(.065, .112)
		var paint := color.lerp(Color("9cac5b"), t*t*.32) * rng.randf_range(.79, 1.16)
		leaf(a.lerp(b,t), delta.normalized()*size, size*(.16 if narrow else .31), paint)


func berry(center: Vector3) -> void:
	var radius := rng.randf_range(.009, .014)
	var start := points.size()
	var paint := Color("902728").lerp(Color("d84729"), rng.randf())
	vertex(center-UP*radius, -UP, paint*.67, BLOOM, 0, 0)
	vertex(center+UP*radius, UP, paint, BLOOM, 0, 1)
	for j in 6:
		var n := radial(j*TAU/6)
		vertex(center + n*radius, n, paint, BLOOM, 1, .5)
		var a := start+2+j
		var b := start+2+(j+1)%6
		near.append_array([start, b, a, start+1, a, b])


func bush(narrow: bool, dead: bool, fruiting: bool) -> void:
	var bark := Color("846341") if dead else Color("645035")
	var count := 6 if dead else 9
	for i in count:
		var dir := radial(GOLDEN_ANGLE*i)
		var reach := rng.randf_range(.08, .29)
		var foot := dir*.027 - UP*.034
		var elbow := dir*reach*.6 + UP*rng.randf_range(.09, .19)
		var tip := dir*reach + UP*(.54 - reach + rng.randf_range(-.07, .08))
		if narrow:
			tip.y += .09
		elif fruiting:
			tip = tip * Vector3(1.32, .63, 1.32)
			elbow.y *= .72
		stem(foot, elbow, .009, .005, bark)
		stem(elbow, tip, .005, .002, bark)
		var paint := Color("396044") if narrow else Color("3f5b22")
		for j in 3:
			var base := elbow.lerp(tip, j*.5)
			var out := (dir + radial(i*2.1+j*2.8)).normalized()
			var end := base + out*.083 + UP*rng.randf_range(.025, .128)
			if dead:
				stem(base, end, .003, .001, bark)
				if rng.randf() < .52:
					leaf(end, out*.052 - UP*.038, .013, Color("ac7135"))
			elif fruiting:
				spray(base, end, Color("35522a")*(.78 + .12*j), false)
				if j == 2 and rng.randf() < .81:
					for k in 4:
						berry(end + radial(k*PI*.5)*.013 - UP*.006*k)
			else:
				spray(base, end, paint * (.79 + .15*j), narrow)


func sapling(lean: float, dead: bool) -> void:
	var bark := Color("8d7151") if dead else Color("635036")
	var prev := -UP*.04
	for i in range(1, 7):
		var p := UP*i*.119 + Vector3(lean*i*i*.003, 0, rng.randf_range(-.023, .023))
		if dead and lean > 0.0:
			p.x += (.023 if i % 2 else -.018)
			p.y -= .022*i
		stem(prev, p, .022-.003*i, .019-.003*i, bark)
		prev = p
		if i < 2:
			continue
		for j in (1 if dead else 2):
			var dir := radial(i*GOLDEN_ANGLE+j*PI)
			var fork := p + dir*(.19-.022*i) + UP*rng.randf_range(.05, .104)
			stem(p, fork, .007, .003, bark)
			for s in [-1, 1]:
				var end := fork + dir.rotated(UP, s*.85)*.074 + UP*rng.randf_range(.013, .093)
				if dead:
					stem(fork, end, .003, .0008, bark)
					if (i + s) % 3 == 0:
						var joint := fork.lerp(end,.53)
						stem(joint, joint + dir*.043 + UP*.057, .0018, .0005, bark)
				else:
					spray(fork, end, Color("324b23").lerp(Color("668444"), i*.13), lean < 0)


func rock_cluster(key: String) -> void:
	for i in 9:
		var d := radial(i*GOLDEN_ANGLE)
		var foot := d*sqrt(i)*.021
		var span := rng.randf_range(.08,.235)
		match key:
			"rock_moss":
				var base := Vector3(d.x*.1,d.z*.025,-.025)
				var tip := Vector3(d.x*.041,d.z*.035+.028,.071)
				leaf(base,tip,.022,Color("54622e").lerp(Color("829051"),rng.randf()))
				leaf(base,tip*.65+UP*.019,.013,Color("66773b"))
			"bank_reeds":
				blade(foot,span*1.47,.006,Color("839149"))
				if i%3==0:
					var top := foot+UP*(span+.12)+d*.024
					stem(foot,top,.004,.002,Color("697b38"))
					stem(top,top+UP*.048,.009,.006,Color("8d592a"))
			"hanging_root":
				var bend := foot-UP*span*.34+d*.03
				stem(foot,bend,.011,.006,Color("604a30"))
				stem(bend,bend-UP*span*.66-d*.015,.006,.0007,Color("907856"))
				stem(bend,bend-UP*span*.33+d*.019,.004,.0004,Color("755230"))
			"dripstone":
				var shoulder := foot-UP*span*.28
				stem(foot,shoulder,span*.18,span*.12,Color("82735f"))
				stem(shoulder,foot-UP*span+d*.008,span*.12,.0006,Color("cab99d"))


# Reduce subpixel foliage in the local frame of each shoot. Weight normals
# and colours by actual two-sided leaf area and preserve total coverage.
func cluster_leaves() -> PackedInt32Array:
	var groups := {}
	var result := PackedInt32Array()
	for i in range(0,far.size(),3):
		var a := far[i]
		var b := far[i+1]
		var c := far[i+2]
		if colors[4*a+3]<120:
			result.append_array([a,b,c])
			continue
		var center := (points[a]+points[b]+points[c])/3.
		var area := (points[b]-points[a]).cross(points[c]-points[a]).length()*.5
		if area<=.0000001:
			continue
		var id := Vector3i((center*4.).round())
		var group: Array = groups.get_or_add(id,[0.,Vector3.ZERO,Vector3.ZERO,Color(0,0,0,0)])
		group[0] += area
		group[1] += center*area
		var n := normals[a]
		group[2] += (n if n.y>=0. else -n)*area
		group[3] += Color8(colors[b*4],colors[b*4+1],colors[b*4+2])*area
	if groups.is_empty():
		return PackedInt32Array()
	for group in groups.values():
		var center: Vector3 = group[1]/group[0]
		var n: Vector3 = group[2].normalized()
		var u := n.cross(Vector3.UP if absf(n.y)<.92 else Vector3.RIGHT).normalized()
		var v := n.cross(u)
		var paint: Color = group[3]/group[0]
		var radius := sqrt(group[0]*.5)
		var start := points.size()
		for j in 4:
			var d := Vector2.from_angle(j*PI*.5)
			vertex(center+radius*(u*d.x+v*d.y),n,paint,LEAF,d.x,.5+.5*d.y)
		result.append_array([start,start+1,start+2,start,start+2,start+3])
	return result
