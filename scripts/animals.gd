extends RefCounted

# Exact pet and livestock IDs take precedence over word matches for wild and modded species.
const SPECIES := {
	"DOG":"dog", "CAT":"cat", "CAVY":"cavy", "RABBIT":"rabbit", "OPOSSUM":"opossum",
	"HORSE":"horse", "DONKEY":"donkey", "MULE":"mule", "UNICORN":"unicorn",
	"REINDEER":"reindeer", "DEER":"deer", "COW":"cow", "SHEEP":"sheep", "GOAT":"goat",
	"YAK":"yak", "PIG":"pig", "WATER_BUFFALO":"buffalo", "ALPACA":"alpaca", "LLAMA":"alpaca",
	"BIRD_GOOSE":"goose", "BIRD_CHICKEN":"chicken", "BIRD_DUCK":"duck", "BIRD_TURKEY":"turkey",
	"BIRD_GUINEAFOWL":"chicken", "BIRD_PEAFOWL_BLUE":"turkey", "BIRD_RAVEN":"raven",
	"CENOZOIC_PLATYBELODON":"platybelodon",
	"CRUNDLE":"crundle", "PLUMP_HELMET_MAN":"mushroom",
	"ELK_BIRD":"ostrich", "BEAK_DOG":"ostrich", "SPARROW":"songbird",
	"SEA_SERPENT":"snake", "BIRD_KIWI":"chicken",
	"PLATYPUS":"opossum", "CAVE_DRAGON":"crocodile", "CENTAUR":"horse",
	"BLIND_CAVE_BEAR":"bear", "CAVE_FISH_MAN":"fish", "AYE_AYE":"monkey",
	"CENOZOIC_DODO":"chicken", "CARBONIFEROUS_TULLIMONSTRUM":"fish",
	"CAMBRIAN_HAIKOUICHTHYS":"fish", "CAMBRIAN_WIWAXIA":"turtle",
	"CAMBRIAN_HALLUCIGENIA":"insect", "CARBONIFEROUS_ARTHROPLEURA":"insect",
}
# First matching family wins, so BIRD_RAVEN and BIRD_EAGLE precede BIRD.
const FAMILIES := {
	"spider":"SPIDER SCORPION TICK",
	"crab":"CRAB LOBSTER CAMBRIAN SILURIAN ORDOVICIAN OSTENOCARIS HIBBERTOPTERUS DREPANOPTERUS MIMETASTER",
	"insect":"BEETLE ANT BEE BUMBLEBEE MOTH BUTTERFLY DRAGONFLY DAMSELFLY FLY FIREFLY CENTIPEDE MANTIS TERMITE LOUSE THRIPS ROACH GRASSHOPPER MOSQUITO GNAT MEGANEURA CRAWLER",
	"snake":"SNAKE SERPENT ADDER VIPER COBRA PYTHON KINGSNAKE RATTLESNAKE WORM EARTHWORM LEECH SLUG MAGGOT ANACONDA MAMBA BUSHMASTER TITANOBOA OESTOCEPHALUS",
	"crocodile":"CROCODILE ALLIGATOR",
	"turtle":"TURTLE TORTOISE ARMADILLO SNAIL PANGOLIN GLYPTODON ARCHELON PSEPHODERMA",
	"lizard":"LIZARD AXOLOTL IGUANA GECKO SKINK OLM CHAMELEON ANOLE GILA MEGALANIA TIKTAALIK",
	"frog":"FROG TOAD MOGHOPPER GERROTHORAX ERYOPS DIPLOCAULUS", "bat":"BAT BUGBAT NIGHTWING",
	"octopus":"OCTOPUS SQUID CUTTLEFISH NAUTILUS JELLYFISH AMMONITE GRABBER",
	"sponge":"SPONGE OYSTER MUSSEL",
	"fish":"FISH SHARK WHALE ORCA DOLPHIN NARWHAL MOSASAURUS MEGALODON DUNKLEOSTEUS ICHTHYOSAURUS PLESIOSAURUS HELICOPRION",
	"seal":"SEAL WALRUS",
	"opossum":"OPOSSUM POSSUM RACCOON BADGER SKUNK OTTER MINK WEASEL STOAT MONGOOSE COATI WOLVERINE AARDVARK",
	"monkey":"MACAQUE MANDRILL CHIMPANZEE BONOBO GORILLA ORANGUTAN GIBBON LANGUR CAPUCHIN SLOTH",
	"kangaroo":"KANGAROO",
	"raven":"CROW RAVEN GRACKLE MAGPIE BLACKBIRD",
	"eagle":"EAGLE OSPREY KESTREL ROC HAWK FALCON BUZZARD VULTURE OWL GRIFFON ARCHAEOPTERYX PTERODACTYLUS QUETZALCOATLUS RHAMPHORHYNCHUS SINOPTERUS JEHOLOPTERUS",
	"swan":"SWAN STORK", "goose":"GOOSE", "duck":"DUCK LOON PUFFIN",
	"ostrich":"OSTRICH EMU CASSOWARY JABBERER KELENKEN MOA",
	"songbird":"BIRD SPARROW SWALLOW PARROT BLUEJAY KEA CARDINAL WREN PARAKEET ORIOLE PENGUIN KIWI KAKAPO LORIKEET COCKATIEL LOVEBIRD HORNBILL BUSHTIT ALBATROSS",
	"boar":"BOAR WARTHOG ENTELODON", "pig":"PIG HIPPO TAPIR", "buffalo":"BUFFALO BISON",
	"yak":"YAK MUSKOX", "cow":"COW BULL OX RHINOCEROS PARACERATHERIUM MEGACEROPS DRALTHA RUTHERER", "goat":"GOAT IBEX",
	"horse":"HORSE ZEBRA MIOHIPPUS", "alpaca":"LLAMA ALPACA CAMEL GIRAFFE",
	"reindeer":"REINDEER MOOSE ELK", "deer":"DEER GAZELLE ANTELOPE IMPALA",
	"elephant":"ELEPHANT MAMMOTH MASTODON DEINOTHERIUM", "bear":"BEAR PANDA KOALA MEGATHERIUM",
	"wolf":"WOLF COYOTE DINGO JACKAL HYENA THYLACINE ANDREWSARCHUS", "fox":"FOX", "dog":"DOG",
	"panther":"LION LEOPARD JAGUAR CHEETAH COUGAR", "tiger":"TIGER",
	"cat":"CAT BOBCAT LYNX OCELOT SMILODON", "rabbit":"RABBIT HARE HOPPER",
	"cavy":"CAVY HAMSTER CAPYBARA MARMOT GROUNDHOG BEAVER HEDGEHOG WOMBAT CHINCHILLA ECHIDNA PORCUPINE",
	"rat":"RAT MOUSE SQUIRREL FOXSQUIRREL CHIPMUNK MOLE",
	"sauropod":"DIPLODOCUS BRACHIOSAURUS BRONTOSAURUS EUROPASAURUS AMARGASAURUS",
	"raptor":"JURASSIC CRETACEOUS TRIASSIC PERMIAN",
	"beast":"BEAST DRAGON HYDRA DEMON TITAN MONSTER FIEND CHIMERA",
}
const TINTS := [Vector3.ONE, Vector3(.81,.76,.71), Vector3(.78,.81,.85), Vector3(.96,.88,.78)]
const Resident = preload("res://scripts/resident.gd")
static var family_index := _family_index()
var material := ShaderMaterial.new()
var meshes := {}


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
	var best := [FAMILIES.size(), "beast"]
	for word in base.split("_", false):
		if family_index.has(word) and family_index[word][0] < best[0]:
			best = family_index[word]
	return best[1]


func make(token: String, id: int, profession: int) -> Node3D:
	var key := model_for(token)
	if not meshes.has(key):
		meshes[key] = load("res://models/animals/" + key + ".res")
	# Keep scale on the child. Unit updates copy the parent transform when a creature grows.
	var figure := Node3D.new()
	var body := MeshInstance3D.new()
	body.mesh = meshes[key]
	body.material_override = material
	var size := 1.0
	var words := token.split("_")
	if "GIANT" in words or "GIGANTIC" in words:
		size = clampf(1.1 / body.mesh.get_aabb().size.z, 1.14, 4.0)
	if profession in [Resident.CHILD, Resident.BABY]:
		size *= .65 if profession == Resident.CHILD else .44
	body.scale = Vector3.ONE * size
	body.set_instance_shader_parameter("coat_tint", TINTS[hash(id) % TINTS.size()])
	figure.add_child(body)
	return figure
