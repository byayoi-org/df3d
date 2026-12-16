extends "res://scripts/plant_mesh.gd"

const SKIN := .15
const BROAD := .59
const FAN := .77 # Polar leaf coordinates in vegetation.gdshader.
const FAN_SECTORS := 24
const SHOOT_STEPS := 8
# A ring profile in (radius,height), running from the underside to the top.
# The third component is relative brightness. Keep the rolled lip and the
# dark interior of an open tube at every level of detail.
const CAP := [
	Vector3(.01,-.21,.57), Vector3(.58,-.14,.94), Vector3(.96,-.04,1.12),
	Vector3(1,.04,1.18), Vector3(.91,.14,1), Vector3(.56,.39,.89), Vector3(.01,.5,.76)
]
const CUP := [
	Vector3(.16,-.14,.66), Vector3(.42,.34,.88), Vector3(.64,.77,1),
	Vector3(1,.98,1.1), Vector3(.89,1.07,1.26), Vector3(.58,.89,.67), Vector3(.02,.39,.26)
]
const POD := [
	Vector3(.01,-1,.58), Vector3(.76,-.6,.72), Vector3(1,.12,.86),
	Vector3(.86,.65,1.14), Vector3(.5,.87,1.25), Vector3(.01,.68,.44)
]


func loft(origin: Vector3, scale: Vector3, profile: Array, pigment: Color, lean := Vector3.ZERO) -> void:
	var start := points.size()
	var phase := rng.randf() * TAU
	var sides := 96 if profile==CAP else 16
	var tilt := Basis(radial(phase), rng.randf_range(-.25, .25)) if profile == CAP else Basis.IDENTITY
	for row in profile.size():
		var v: Vector3 = profile[row]
		var tangent: Vector3 = profile[mini(row+1,profile.size()-1)] - profile[maxi(0,row-1)]
		for j in sides:
			var a := TAU*j/sides
			var wave := sin(3*a+phase) + .4*cos(5*a-phase)
			var dir := radial(a)
			var local := dir * v.x * (1.0 + .057*wave) + UP * (v.y + .063*wave*v.x)
			var n := (dir*tangent.y - UP*tangent.x) / scale
			var color := pigment * v.z
			if profile == CAP and row <= 3:
				color = color.lerp(Color("ffe6ad"), .59 if row < 3 else .36)
				var amplitude := sin(PI*v.x)*.077
				var spoke := 24.*a+phase*.32
				local.y -= amplitude*(.5+.5*cos(spoke))
				n += dir.cross(UP)*12.*amplitude*sin(spoke)/maxf(.01,v.x)*scale.y/(scale.x*scale.z)
			vertex(origin + tilt*(local*scale + lean*v.y), tilt*n, color, SKIN, cos(a)*v.x, sin(a)*v.x)
	for lod in 3:
		var indices := PackedInt32Array()
		var step := (1 if lod==0 else (6 if lod==1 else 12)) if profile==CAP else 1<<lod
		for row in profile.size()-1:
			for j in range(0,sides,step):
				var i := start + row*sides + j
				var k := start + row*sides + (j+step)%sides
				indices.append_array([i,k,i+sides,k,k+sides,i+sides])
		match lod:
			0: near.append_array(indices)
			1: middle.append_array(indices)
			2: far.append_array(indices)


func grow_bud(key: String, stipe: Color, cap: Color) -> void:
	if key == "tubes":
		loft(UP*.025, Vector3(.24,.48,.24), CUP, stipe, Vector3(.096,0,.03))
		return
	var tip := Vector3(.04,.34,0)
	stem(-UP*.025, tip, .081, .042, stipe)
	if key == "spores":
		loft(tip, Vector3(.13,.2,.13), POD, cap)
	else:
		loft(tip, Vector3(.22,.34,.21), CAP, cap)


func shrink_to_sapling(key: String) -> void:
	for i in points.size():
		points[i] = points[i] * .54 + UP*.51
	stem(-UP*.03, UP*.63, .024, .008, Color("842236" if key == "thorns" else "76553a"))


# Sample the woody shoot once. Leaves grow at its actual nodes and keep
# those same attachment points when the cross section is simplified.
func sprig(base: Vector3, tip: Vector3, bark: Color, radius := .012, end_radius := .0026) -> PackedVector3Array:
	var path := PackedVector3Array()
	var axis := (tip - base).normalized()
	var side := axis.cross(UP if absf(axis.y) < .95 else Vector3.RIGHT).normalized()
	var rise := side.cross(axis)
	var bow := side * rng.randf_range(-.081, .081) - rise * rng.randf_range(.024, .075)
	var drift := side * rng.randf_range(-.024, .024) + rise * rng.randf_range(-.021, .021)
	for j in SHOOT_STEPS + 1:
		var t := float(j) / SHOOT_STEPS
		path.append(base.lerp(tip, t) + bow * sin(PI*t) + drift * sin(TAU*t))
	wood_tube(path, side, bark, radius, end_radius)
	return path


# Close both ends, including the short central stem visible from below.
func wood_tube(path: PackedVector3Array, side: Vector3, bark: Color, radius: float, end_radius: float) -> void:
	var start := points.size()
	var last := path.size() - 1
	for j in path.size():
		var tangent := (path[mini(j+1, last)] - path[maxi(0,j-1)]).normalized()
		var t := float(j) / last
		var r := lerpf(radius, end_radius, t) * (1.05 if j % 3 == 0 else .97)
		var cross_section := (side - tangent * side.dot(tangent)).normalized()
		for k in 8:
			var n := cross_section.rotated(tangent, k * TAU / 8.0)
			vertex(path[j] + n*r, n, bark * (.8 + .26*t), WOOD, k*.125, t)
	var bottom := (path[0] - path[1]).normalized()
	var top := (path[last] - path[last-1]).normalized()
	vertex(path[0] + bottom*radius*.45, bottom, bark*.8, WOOD, .5, 0)
	vertex(path[last] + top*end_radius*.45, top, bark, WOOD, .5, 1)
	tube_indices(near, start, last, [0,1,2,3,4,5,6,7])
	tube_indices(middle, start, last, [0,2,4,6])
	if radius > .02:
		tube_indices(far, start, last, [0,3,5])
	else:
		# The two-sided fine twigs can become a strip, but retain every
		# node so even the simplified blades meet their supporting wood.
		for j in last:
			var a := start + j*8
			far.append_array([a,a+8,a+4, a+4,a+8,a+12])


func tube_indices(indices: PackedInt32Array, start: int, last: int, ring: Array) -> void:
	var base := start + (last+1)*8
	for k in ring.size():
		var a: int = start + ring[k]
		var b: int = start + ring[(k+1)%ring.size()]
		indices.append_array([base,a,b])
		for j in last:
			indices.append_array([a,a+8,b, b,a+8,b+8])
			a += 8
			b += 8
		indices.append_array([base+1,b,a])


# Ginkgo has a long petiole and a pleated, often bilobed blade. Sample
# along rays so both the geometry and the forked veins radiate from it.
func fan(bud: Vector3, dir: Vector3, size: float, pigment: Color) -> void:
	var side := dir.cross(UP).normalized().rotated(dir, rng.randf_range(-.83, .83))
	var normal := side.cross(dir)
	var base := bud + (dir + UP*.23) * size * rng.randf_range(.42, .72)
	stem(bud, base, .0026, .0017, pigment.lerp(Color("91804c"), .51))
	var spread := rng.randf_range(.94, 1.31)
	var split := rng.randf_range(.17, .39)
	var twist := rng.randf_range(-.24, .24)
	var curl := rng.randf_range(.09, .33)
	var phase := rng.randf() * TAU
	var distant_root := points.size()
	vertex(bud, normal, pigment * .68, FAN, 0, 0)
	var start := points.size()
	vertex(base, normal, pigment * .75, FAN, 0, 0)
	var stride := FAN_SECTORS + 1
	for j in stride:
		var u := 2.0 * j / FAN_SECTORS - 1.0
		var ray := dir * cos(u*spread) + side * sin(u*spread)
		var notch := split * exp(-absf(u)*13.0)
		var lobes := 1.0 - notch - .19*pow(absf(u), 5.0)
		lobes += .043*sin(9*u + phase) + .021*sin(25*u - phase) + rng.randf_range(-.023, .023)
		var pleat := .022*sin(18*u + phase) + .012*sin(31*u - phase)
		for row in 3:
			var t := (row+1)/3.0
			var length := t * lerpf(1.0, lobes, t*t)
			var lift := length * (pleat + .12*u*u + t * (twist*u - curl))
			var p := base + size * (ray * length + normal * lift)
			var n := normal - ray * (lift/length - curl*t) - side * (.19*u + twist*t)
			vertex(p, n, pigment * (.79 + .25*t + pleat), FAN, u*t, t)
		if not j:
			continue
		var a := start + 1 + (j-1)*3
		near.append_array([start,a,a+3, a,a+1,a+3, a+3,a+1,a+4, a+1,a+2,a+4, a+4,a+2,a+5])
		var rim := start + (j+1)*3
		if j % 3 == 0:
			middle.append_array([start, rim-9, rim])
		if j % 6 == 0:
			far.append_array([distant_root, rim-18, rim])


func fan_spray(path: PackedVector3Array, dir: Vector3) -> void:
	var phase := rng.randf() * TAU
	var pigment := Color("365e2f").lerp(Color("78943f"), rng.randf())
	for j in [3, 6, 8]:
		var bud: Vector3 = path[j]
		var out := (dir*.48 + radial(phase + j*GOLDEN_ANGLE) + UP*.25).normalized()
		if j != SHOOT_STEPS:
			var spur := bud + out * rng.randf_range(.052, .1)
			stem(bud, spur, .0053, .0031, Color("67543c"))
			bud = spur
		var count := 4 if j == SHOOT_STEPS else 3
		for k in count:
			var angle := phase + k * TAU/count + rng.randf_range(-.3,.3)
			var ray := radial(angle) + out * .45 + UP * rng.randf_range(-.46, .98)
			var paint := pigment.lerp(Color("8fa94e"), rng.randf_range(.0, .41))
			fan(bud, ray.normalized(), rng.randf_range(.076, .123), paint)


# The widest part of a hazel leaf is near the petiole. Citrus and fruit
# trees have narrower blades. Roll each half smoothly along the midrib.
func broad_leaf(bud: Vector3, dir: Vector3, key: String, paint: Color) -> void:
	var side := dir.cross(UP).normalized().rotated(dir, rng.randf_range(-.85, .85))
	var normal := side.cross(dir)
	var length := rng.randf_range(.135, .215)
	var round_leaf := key == "roundleaf"
	var width := length * (.44 if round_leaf else (.21 if key == "citrus" else .31))
	var base := bud + (dir + UP*.26) * rng.randf_range(.025, .061)
	stem(bud, base, .0024, .0014, Color("65733b"))
	var distant_root := points.size()
	vertex(bud, normal, paint*.65, BROAD, 0, 0)
	var start := points.size()
	vertex(base, normal, paint*.73, BROAD, 0, 0)
	var roll := rng.randf_range(-.48, .48)
	var bend := rng.randf_range(.09,.26)
	var tilt := rng.randf_range(-.17,.17)
	var phase := rng.randf_range(0,TAU)
	for j in range(1,12):
		var t := j/12.0
		var center := base + length * (dir*t + (normal*bend + side*tilt)*sin(t*PI))
		var across := side.rotated(dir, roll*t)
		var n := across.cross(dir + (normal*bend + side*tilt)*PI*cos(PI*t)).normalized()
		var profile := pow(sin(PI*pow(t, .81 if round_leaf else .95)), .69 if round_leaf else .92)
		var radius := width * profile * (1.13 - .31*t)
		for k in range(-2,3):
			var s := k * .5
			var wave := sin(17*t + s*2.0 + phase) * .054
			var scallop := .04 * (1 if j % 2 else -1) if round_leaf else .0
			var offset := across*s*(1.0 + scallop + wave) - n*s*s*(.24+wave)
			vertex(center + offset*radius, n + across*s*.45, paint*(.79 + .17*t + .08*absf(s)),
					BROAD, s*profile, t)
	var end := points.size()
	vertex(base+dir*length, (side.rotated(dir,roll)).cross(dir - normal*bend*PI), paint*1.06, BROAD, 0, 1)
	for k in 4:
		near.append_array([start,start+1+k,start+2+k, end,end-1-k,end-2-k])
	for j in 10:
		for k in 4:
			var a := start+1+j*5+k
			near.append_array([a,a+5,a+1, a+1,a+5,a+6])
	var mid := start+1+5*5
	middle.append_array([start,mid-15,mid-11, mid+15,end,mid+19])
	for a in [mid-15, mid]:
		middle.append_array([a,a+15,a+4, a+4,a+15,a+19])
	far.append_array([distant_root,mid,mid+4, mid,end,mid+4])


func grow(key: String) -> void:
	match key:
		"shelves":
			stem(-UP*.11, UP*.14, .059, .043, Color("e2b760"))
			for j in 5:
				var dir := radial(j*GOLDEN_ANGLE)
				var size := (.365 - .033*j) * rng.randf_range(.84, 1.06)
				var p := dir*(.21+.015*j) + UP*(.139*j-.25)
				var gold := Color("bd6e21").lerp(Color("f3be45"), rng.randf())
				stem(UP*p.y*.44, p, .054, .03, Color("efcf84"))
				loft(p, Vector3(size,size*.57,size*.85), CAP, gold, dir*.05)
		"spores":
			for j in 7:
				var p := radial(j*GOLDEN_ANGLE)*(.24+.054*(j%3)) + UP*(.28-.094*j)
				stem(Vector3.ZERO, p, .037, .022, Color("74aaa2"))
				loft(p, Vector3(.123,.183,.123), POD, Color("60c8c1"))
		"tubes":
			loft(Vector3.ZERO, Vector3(.35,.54,.35), CUP, Color("b574bb"), Vector3(.12,0,.03))
		"thorns":
			for j in 12:
				var dir := radial(j*GOLDEN_ANGLE)
				var tip := dir*rng.randf_range(.32,.57) + UP*(.38-.06*j)
				stem(Vector3.ZERO, tip*.63, .058, .036, Color("691b30"))
				stem(tip*.63, tip, .039, .001, Color("cf4b47"))
				stem(tip*.47, tip*.62+UP*.14, .028, .001, Color("ab3440"))
				stem(tip*.72, tip*.79-UP*.074, .006, .001, Color("e69576"))
		_:
			var bark := Color("736450") if key == "fans" else Color("70563d")
			var stem_nodes := PackedVector3Array()
			for j in 6:
				stem_nodes.append(UP*(.046*j-.105))
			wood_tube(stem_nodes, Vector3.RIGHT, bark, .019, .013)
			for j in stem_nodes.size():
				var dir := radial(j*GOLDEN_ANGLE + rng.randf_range(-.24,.24))
				var side := dir.cross(UP)
				var tip := dir * rng.randf_range(.39,.54) + UP*(.137*j-.31 + rng.randf_range(-.06,.06))
				var path := sprig(stem_nodes[j], tip, bark)
				if key == "catkins":
					var end := tip - UP*.46 + dir*.055
					stem(tip, end, .007, .002, Color("817637"))
					for k in 10:
						var paint := Color("95b34c").darkened(rng.randf()*.29)
						leaf(tip.lerp(end,.1*k), side*(.1 if k%2 else -.1)-UP*.19, .025, paint)
				elif key == "fans":
					fan_spray(path, dir)
				elif key in ["roundleaf", "citrus", "orchard"]:
					var paint := Color("375e39") if key == "citrus" else Color("42652e")
					for k in range(1, SHOOT_STEPS + 1):
						var out := dir*rng.randf_range(.28,1.12) + side*(.86 if k%2 else -.86)
						out.y = rng.randf_range(-.59, .82)
						var pigment := paint.lerp(Color("839d45"), rng.randf_range(.0,.81))
						broad_leaf(path[k], out.normalized(), key, pigment)
						if k in [4, 8]:
							broad_leaf(path[k], (out - side*.96 + UP*.46).normalized(), key, pigment*.92)
				else:
					var needles := key == "needles"
					var base := Color("397455") if needles else Color("d9dcb8" if key == "plumes" else "689947")
					for k in (16 if needles else 10):
						var along := .16 + k*(.051 if needles else .081)
						var spread := (.11 if needles else .19) * (1.12-along*.48)
						var delta := side*(spread if k%2 else -spread) + dir*.147
						delta.y = rng.randf_range(.012,.1) if needles else -.059
						var node := floori(along * SHOOT_STEPS)
						leaf(path[node].lerp(path[node+1], along*SHOOT_STEPS-node), delta, .017 if needles else .048,
								base.darkened(rng.randf()*.34))
