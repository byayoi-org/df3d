extends RefCounted

# Bind the sculpt's actual ground contacts. Axes match the game export,
# +Z from tail to muzzle and +Y from sole to crown.
const BIRDS := ["owl","vulture","parrot","kakapo","hornbill","puffin","loon","albatross","stork","kiwi","peafowl","guineafowl","elk_bird","beak_dog","dodo","goose","duck","swan","chicken","turkey","raven","songbird","ostrich","eagle"]
const HOOF := ["centaur","llama","horse","donkey","mule","unicorn","reindeer","deer","cow","sheep","goat","yak","pig","buffalo","boar","alpaca"]
const SIX := ["beetle","butterfly","moth","bee","bumblebee","fly","mosquito","dragonfly","damselfly","ant","termite","firefly","roach","mantis","grasshopper"]
const WINGS := ["bat","moth","bee","bumblebee","butterfly","dragonfly","damselfly","fly","mosquito"]
const LOW := ["axolotl","olm","arthropleura","platypus","cave_dragon","crocodile","turtle","frog","lizard","crab","spider"]+SIX
const PAIRS := {"fishfolk":1,"arthropleura":18,"hallucigenia":7,"wiwaxia":0,"aye_aye":1,
	"tully":0,"haikouichthys":0,"sea_serpent":0,"whale":0,"dolphin":0,"walrus":0,"crab":4,"spider":4,"snake":0,"fish":0,"octopus":0,"sponge":0,"bat":0,"seal":0,
	"raptor":1,"monkey":1,"kangaroo":1,"mushroom":1,"crundle":1}
var pivots := PackedVector3Array()
var parents := PackedInt32Array()


func add(parent: int, point: Vector3) -> int:
	var index := pivots.size()
	pivots.append(point)
	parents.append(parent)
	return index


func bind(name: String, arrays: Array) -> Dictionary:
	var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var box := AABB(points[0],Vector3.ZERO)
	for p in points:
		box = box.expand(p)
	var size := box.size
	var bird := name in BIRDS
	var pairs := 1 if bird else (3 if name in SIX else int(PAIRS.get(name,2)))
	var ungulate := name in HOOF
	var low := name in LOW
	var lift := size.y*(.36 if bird else (.47 if ungulate else (.34 if low else .405)))
	lift = size.y*float({"centaur":.395,"kiwi":.27,"cave_dragon":.38,"platypus":.39,"arthropleura":.46,
		"hallucigenia":.43,"elk_bird":.345,"beak_dog":.417}.get(name,lift/size.y))
	var mid := box.get_center()
	var root := add(-1,Vector3(0,lift,mid.z))
	var head := add(root,Vector3(0,lift,size.z*.245))
	var tail := add(root,Vector3(0,mid.y,-size.z*.25))
	var feet := PackedVector3Array()
	for i in pairs:
		for side in [-1,1]:
			var z := 0. if pairs==1 else lerpf(-.325,.325,float(i)/(pairs-1))
			feet.append(Vector3(side*size.x*.27,0,size.z*z))
	for step in (5 if pairs else 0):
		var groups := PackedVector3Array()
		var counts := PackedInt32Array()
		groups.resize(feet.size())
		counts.resize(feet.size())
		for p in points:
			if p.y>size.y*.095:
				continue
			var closest := 0
			var distance := INF
			for i in feet.size():
				var d := p.distance_squared_to(feet[i])
				if d<distance:
					distance = d
					closest = i
			groups[closest] += p
			counts[closest] += 1
		for i in feet.size():
			if counts[i]:
				feet[i] = groups[i]/counts[i]
				feet[i].y = size.y*.035
	for foot in feet:
		var hip := add(root,Vector3(foot.x*(.53 if low else .93),lift,foot.z))
		var knee := add(hip,pivots[hip].lerp(foot,.48))
		add(knee,foot)
	var wing := -1
	if name in WINGS:
		wing = pivots.size()
		for s in [-1,1]:
			add(root,Vector3(size.x*.068*s,size.y*.56,size.z*.065))
	var links := PackedInt32Array()
	var weights := PackedFloat32Array()
	links.resize(points.size()*4)
	weights.resize(points.size()*4)
	for i in points.size():
		var p := points[i]
		var segment := root
		var parent := root
		var influence := 1.
		if wing>=0 and absf(p.x)>size.x*.08 and p.y>size.y*(.29 if name=="bat" else .49):
			segment = wing+int(p.x>0.)
			influence = smoothstep(.08,.20,absf(p.x)/size.x)
		elif pairs and p.y<lift*1.13:
			var nearest := 0
			var distance := INF
			for k in feet.size():
				var d := p.distance_squared_to(feet[k])
				if d<distance:
					distance = d
					nearest = k
			var h := p.y/lift
			segment = 3+nearest*3
			parent = root
			influence = 1.-smoothstep(.53,1.13,h)
			if h<.57:
				parent = segment
				segment += 1
				influence = 1.-smoothstep(.38,.57,h)
			if h<.2:
				parent = segment
				segment += 1
				influence = 1.-smoothstep(.07,.2,h)
		elif p.z>size.z*.12:
			segment = head
			influence = smoothstep(.12,.36,p.z/size.z)
		elif p.z< -size.z*.15:
			segment = tail
			influence = smoothstep(.15,.35,-p.z/size.z)
		links[4*i] = segment
		links[4*i+1] = parent
		weights[4*i] = influence
		weights[4*i+1] = 1.-influence
	arrays[Mesh.ARRAY_BONES] = links
	arrays[Mesh.ARRAY_WEIGHTS] = weights
	return {"parents":parents,"origins":pivots,"pairs":pairs,"height":lift,"hoof":ungulate,
		"bird":bird,"low":low,"bat":name=="bat","wing":wing,"vertical_tail":name in ["whale","dolphin"],"stride":maxf(.04,lift*(1.5 if ungulate else (1.28 if bird else 1.08)))}
