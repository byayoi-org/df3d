extends RefCounted

# Exact pet and livestock IDs take precedence over word matches for wild and modded species.
const SPECIES := {
	"DOG":"dog", "CAT":"cat", "CAVY":"cavy", "RABBIT":"rabbit", "OPOSSUM":"opossum",
	"HORSE":"horse", "DONKEY":"donkey", "MULE":"mule", "UNICORN":"unicorn",
	"REINDEER":"reindeer", "DEER":"deer", "COW":"cow", "SHEEP":"sheep", "GOAT":"goat",
	"YAK":"yak", "PIG":"pig", "WATER_BUFFALO":"buffalo", "ALPACA":"alpaca", "LLAMA":"llama",
	"BIRD_GOOSE":"goose", "BIRD_CHICKEN":"chicken", "BIRD_DUCK":"duck", "BIRD_TURKEY":"turkey",
	"BIRD_GUINEAFOWL":"guineafowl", "BIRD_PEAFOWL_BLUE":"peafowl", "BIRD_RAVEN":"raven",
	"CENOZOIC_PLATYBELODON":"platybelodon",
	"CRUNDLE":"crundle", "PLUMP_HELMET_MAN":"mushroom",
	"ELK_BIRD":"elk_bird", "BEAK_DOG":"beak_dog", "SPARROW":"songbird",
	"SEA_SERPENT":"sea_serpent", "BIRD_KIWI":"kiwi",
	"PLATYPUS":"platypus", "CAVE_DRAGON":"cave_dragon", "CENTAUR":"centaur",
	"BLIND_CAVE_BEAR":"cave_bear", "CAVE_FISH_MAN":"fishfolk", "AYE_AYE":"aye_aye",
	"CENOZOIC_DODO":"dodo", "CARBONIFEROUS_TULLIMONSTRUM":"tully",
	"CAMBRIAN_HAIKOUICHTHYS":"haikouichthys", "CAMBRIAN_WIWAXIA":"wiwaxia",
	"CAMBRIAN_HALLUCIGENIA":"hallucigenia", "CARBONIFEROUS_ARTHROPLEURA":"arthropleura",
}
# First matching family wins, with exact species handled before token families.
const FAMILIES := {
	"spider":"SPIDER",
	"crab":"CRAB",
	"beetle":"BEETLE", "ant":"ANT", "bee":"BEE", "bumblebee":"BUMBLEBEE", "moth":"MOTH",
	"butterfly":"BUTTERFLY", "dragonfly":"DRAGONFLY MEGANEURA", "damselfly":"DAMSELFLY",
	"fly":"FLY", "firefly":"FIREFLY", "mantis":"MANTIS", "termite":"TERMITE", "roach":"ROACH COCKROACH",
	"grasshopper":"GRASSHOPPER", "mosquito":"MOSQUITO GNAT", "axolotl":"AXOLOTL", "olm":"OLM",
	"snake":"SNAKE SERPENT ADDER VIPER COBRA PYTHON KINGSNAKE RATTLESNAKE ANACONDA MAMBA BUSHMASTER TITANOBOA OESTOCEPHALUS",
	"crocodile":"CROCODILE ALLIGATOR",
	"turtle":"TURTLE TORTOISE ARCHELON",
	"lizard":"LIZARD IGUANA GECKO SKINK CHAMELEON ANOLE GILA MEGALANIA TIKTAALIK",
	"frog":"FROG TOAD MOGHOPPER GERROTHORAX ERYOPS DIPLOCAULUS", "bat":"BAT BUGBAT NIGHTWING",
	"octopus":"OCTOPUS",
	"sponge":"SPONGE",
	"fish":"FISH", "whale":"WHALE","dolphin":"DOLPHIN ORCA",
	"seal":"SEAL","walrus":"WALRUS",
	"opossum":"OPOSSUM POSSUM",
	"monkey":"MACAQUE MANDRILL LANGUR CAPUCHIN", "chimp":"CHIMPANZEE BONOBO",
	"gorilla":"GORILLA","orangutan":"ORANGUTAN","gibbon":"GIBBON",
	"kangaroo":"KANGAROO",
	"raven":"CROW RAVEN GRACKLE MAGPIE BLACKBIRD",
	"eagle":"EAGLE OSPREY KESTREL ROC HAWK FALCON BUZZARD",
	"swan":"SWAN", "stork":"STORK", "goose":"GOOSE", "duck":"DUCK", "loon":"LOON",
	"puffin":"PUFFIN", "owl":"OWL", "vulture":"VULTURE", "albatross":"ALBATROSS",
	"parrot":"PARROT KEA PARAKEET LORIKEET COCKATIEL LOVEBIRD", "kakapo":"KAKAPO", "hornbill":"HORNBILL",
	"ostrich":"OSTRICH EMU CASSOWARY JABBERER KELENKEN MOA",
	"songbird":"SPARROW SWALLOW BLUEJAY CARDINAL WREN ORIOLE BUSHTIT",
	"boar":"BOAR WARTHOG ENTELODON", "pig":"PIG", "buffalo":"BUFFALO BISON",
	"yak":"YAK MUSKOX", "cow":"COW BULL OX", "goat":"GOAT IBEX",
	"horse":"HORSE ZEBRA MIOHIPPUS", "alpaca":"ALPACA",
	"reindeer":"REINDEER MOOSE ELK", "deer":"DEER GAZELLE ANTELOPE IMPALA",
	"elephant":"ELEPHANT MAMMOTH MASTODON DEINOTHERIUM", "bear":"BEAR PANDA",
	"wolf":"WOLF COYOTE DINGO JACKAL HYENA THYLACINE ANDREWSARCHUS", "fox":"FOX", "dog":"DOG",
	"panther":"LION LEOPARD JAGUAR CHEETAH COUGAR", "tiger":"TIGER",
	"cat":"CAT BOBCAT LYNX OCELOT SMILODON", "rabbit":"RABBIT HARE HOPPER",
	"cavy":"CAVY HAMSTER",
	"rat":"RAT MOUSE SQUIRREL FOXSQUIRREL CHIPMUNK MOLE",
	"sauropod":"DIPLODOCUS BRACHIOSAURUS BRONTOSAURUS EUROPASAURUS AMARGASAURUS",
	"raptor":"RAPTOR VELOCIRAPTOR DEINONYCHUS",
}
const TINTS := [Vector3.ONE, Vector3(.81,.76,.71), Vector3(.78,.81,.85), Vector3(.96,.88,.78)]
const Resident = preload("res://scripts/resident.gd")
static var family_index := _family_index()
var material := ShaderMaterial.new()
var meshes := {}
var skins := {}


func _init() -> void:
	material.shader = preload("res://shaders/animal.gdshader")


static func _family_index() -> Dictionary:
	var index := {}
	var priority := 0
	for model in FAMILIES:
		for word in FAMILIES[model].split(" "):
			index[word] = [priority, model]
		priority += 1
	return index


static func model_for(token: String) -> String:
	var base := token.trim_prefix("GIANT_").trim_prefix("GIGANTIC_")
	base = base.trim_suffix("_GIANT").trim_suffix("_GIGANTIC").trim_suffix("_")
	if SPECIES.has(base):
		return SPECIES[base]
	if SPECIES.has("BIRD_" + base):
		return SPECIES["BIRD_" + base]
	if base.ends_with("_MAN") or base.ends_with("_PERSON"):
		return ""
	var best := [FAMILIES.size(), ""]
	for word in base.split("_", false):
		if family_index.has(word) and family_index[word][0] < best[0]:
			best = family_index[word]
	return best[1]


func make(token: String, id: int, profession: int) -> Node3D:
	var key := model_for(token)
	if not key:
		var identity := Node3D.new()
		identity.set_meta(&"species",token)
		return identity
	if not meshes.has(key):
		meshes[key] = load("res://models/animals/" + key + ".res")
	var mesh: ArrayMesh = meshes[key]
	var rig: Dictionary = mesh.get_meta(&"skeleton")
	var pivots: PackedVector3Array = rig.origins
	if not skins.has(key):
		var skin := Skin.new()
		for i in pivots.size():
			skin.add_bind(i,Transform3D(Basis.IDENTITY,-pivots[i]))
		skins[key] = skin
		var arrays := mesh.surface_get_arrays(0)
		mesh.set_meta(&"ray_skin",{"id":mesh.get_instance_id(),"points":arrays[Mesh.ARRAY_VERTEX],"coat":arrays[Mesh.ARRAY_COLOR],"length":mesh.get_aabb().size.z,
			"bones":arrays[Mesh.ARRAY_BONES],"weights":arrays[Mesh.ARRAY_WEIGHTS],"faces":arrays[Mesh.ARRAY_INDEX]})
	var figure := Node3D.new()
	var skeleton := Skeleton3D.new()
	figure.add_child(skeleton)
	for i in pivots.size():
		var parent: int = rig.parents[i]
		skeleton.add_bone("joint_%d"%i)
		skeleton.set_bone_parent(i,parent)
		var offset := pivots[i]-pivots[parent] if parent>=0 else pivots[i]
		skeleton.set_bone_rest(i,Transform3D(Basis.IDENTITY,offset))
	skeleton.reset_bone_poses()
	skeleton.set_meta(&"gait",rig)
	var body := MeshInstance3D.new()
	body.mesh = mesh
	body.material_override = material
	body.skin = skins[key]
	body.skeleton = NodePath("..")
	var scale := 1.0
	var words := token.split("_")
	if "GIANT" in words or "GIGANTIC" in words:
		scale = clampf(1.1/mesh.get_aabb().size.z,1.14,4.0)
	if profession in [Resident.CHILD,Resident.BABY]:
		scale *= .65 if profession==Resident.CHILD else .44
	skeleton.scale = Vector3.ONE*scale
	body.set_instance_shader_parameter("coat_tint",TINTS[hash(id)%TINTS.size()])
	skeleton.add_child(body)
	return figure


func stride(actor: Dictionary, distance: float, dt: float, soles: Vector2) -> void:
	var skeleton: Skeleton3D = actor.node.get_child(0) as Skeleton3D
	if not skeleton:
		return
	var rig: Dictionary = skeleton.get_meta(&"gait")
	var weight: float = actor.get("stride_weight",0.)
	if distance<.0001 and weight==0. and actor.get("stance",Vector2.ZERO)==soles:
		return
	actor.stance = soles
	var length: float = rig.stride*skeleton.scale.y
	var speed := distance/maxf(.0001,dt*length)
	var cycle: float = actor.get("stride_phase",0.)
	cycle = fmod(cycle+TAU*distance/length,TAU)
	weight = move_toward(weight,minf(1.,speed),dt*7.)
	actor.stride_phase = cycle
	actor.stride_weight = weight
	var lift: float = rig.height
	var pairs: int = rig.pairs
	var airborne := .5-.5*cos(cycle*2.)
	var bob := -lift*.06*weight*airborne
	skeleton.set_bone_pose_rotation(1,Quaternion(Vector3.RIGHT,sin(cycle*2.)*weight*(.15 if rig.bird else .045)))
	skeleton.set_bone_pose_rotation(2,Quaternion(Vector3.RIGHT if rig.get("vertical_tail",false) else Vector3.UP,sin(cycle)*weight*(.42 if not pairs else .17)))
	if rig.wing>=0:
		var flutter := sin(cycle*2.)*weight*(.49 if rig.bat else .61)
		for i in 2:
			skeleton.set_bone_pose_rotation(rig.wing+i,Quaternion(Vector3.BACK,flutter*(2*i-1)))
	if pairs==0:
		skeleton.set_bone_pose_rotation(0,Quaternion(Vector3.UP,cos(cycle)*weight*.09))
		return
	skeleton.position.y = bob*skeleton.scale.y
	for i in 2*pairs:
		var hip := 3+i*3
		var side := i&1
		var period := cycle+side*PI+(i>>1)*(PI if pairs==3 or speed>1.6 else PI*.56)
		var t := fposmod(period/TAU,1.)
		var travel: float = .5*rig.stride*(.5-2.*t if t<.5 else smoothstep(.5,1.,t)-.5)*weight
		var lift_height := lift*weight*(.25 if rig.bird else (.13 if rig.hoof else .18))*maxf(0.,-sin(TAU*t))
		var ground: float = actor.gait.contacts[i] if i<actor.gait.contacts.size() else soles[side]
		var reach := maxf(.005,lift*.965+bob-lift_height-minf(ground,lift*.36))
		var bend := acos(clampf(sqrt(reach*reach+travel*travel)/maxf(.005,lift*.965),0.,1.))
		if rig.bird or (i>=pairs and not rig.low):
			bend = -bend
		var upper := atan2(-travel,reach)-bend
		skeleton.set_bone_pose_rotation(hip,Quaternion(Vector3.RIGHT,upper))
		skeleton.set_bone_pose_rotation(hip+1,Quaternion(Vector3.RIGHT,2.*bend))
		skeleton.set_bone_pose_rotation(hip+2,Quaternion(Vector3.RIGHT,-upper-2.*bend))
