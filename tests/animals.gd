extends SceneTree

# No local world cache or live process required.
const Animals = preload("res://scripts/animals.gd")
const Objects = preload("res://scripts/objects.gd")
const EXAMPLES := {
	"UNICORN":"unicorn", "HORSE":"horse", "REINDEER":"reindeer", "BIRD_RAVEN":"raven",
	"BIRD_TURKEY":"turkey", "BIRD_DUCK":"duck", "DOG":"dog", "CAT":"cat",
	"CENOZOIC_PLATYBELODON":"platybelodon", "GIANT_HARE":"rabbit",
	"GIANT_SNOWY_OWL":"eagle", "BIRD_OSTRICH_GIANT":"ostrich", "SPIDER_CAVE_GIANT":"spider",
	"GIANT_SPONGE":"sponge", "LEOPARD_SEAL":"seal", "FISH_CARP":"fish",
	"BEAR_GRIZZLY":"bear", "CROCODILE_SALTWATER":"crocodile", "FORGOTTEN_BEAST_363":"beast",
	"JURASSIC_DIPLODOCUS":"sauropod", "CRETACEOUS_VELOCIRAPTOR":"raptor",
	"MODDED_BIRD_SCARLET":"songbird", "MODDED_UNKNOWN":"beast", "":"beast"
}
var faults := 0


func check(ok: bool, message: String) -> void:
	if not ok:
		push_error(message)
		faults += 1


func check_models() -> void:
	var models := {}
	for key in Animals.SPECIES.values() + Animals.FAMILIES.keys():
		models[key] = true
	for key in models:
		var mesh := load("res://models/animals/" + key + ".res") as ArrayMesh
		check(mesh != null and mesh.get_surface_count() == 1, key + " mesh missing")
		if not mesh:
			continue
		var bounds := mesh.get_aabb()
		check(bounds.is_finite() and bounds.has_volume() and absf(bounds.position.y) < .0001, key + " ground")
		check(mesh.surface_get_primitive_type(0) == Mesh.PRIMITIVE_TRIANGLES, key + " topology")
		var a := mesh.surface_get_arrays(0)
		var vertices: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		check(vertices.size() > 500 and a[Mesh.ARRAY_COLOR].size() == vertices.size(), key + " albedo")
		for v in vertices:
			if not v.is_finite():
				check(false, key + " non-finite vertex")
				break
		for n: Vector3 in a[Mesh.ARRAY_NORMAL]:
			if not n.is_normalized():
				check(false, key + " invalid normal")
				break
	for token in EXAMPLES:
		check(Animals.model_for(token) == EXAMPLES[token], token + " species mapping")
	print("Checked ", models.size(), " animal meshes and ", EXAMPLES.size(), " species cases")


func packet(id: int, race: int, x: int, profession := 0) -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(16)
	data.encode_s32(0, id)
	data.encode_u16(4, x)
	data.encode_u16(6, 7)
	data.encode_u16(8, 42)
	data.encode_u16(10, 2)
	data.encode_s16(12, profession)
	data.encode_u16(14, race)
	return data


func check_units() -> void:
	var entities := Objects.new()
	entities.species = PackedStringArray(["CAT", "GIANT_CAT", "BIRD_GOOSE"])
	entities.visibility(42, 42)
	entities.receive_units(packet(8,0,3) + packet(9,1,4))
	var cat: Node3D = entities.actors[8].node
	var body: MeshInstance3D = cat.get_child(0)
	var giant: MeshInstance3D = entities.actors[9].node.get_child(0)
	check(body.mesh.resource_name == "cat" and body.mesh == giant.mesh, "Species mesh reuse")
	check(body.material_override == entities.animals.material, "Coat shader binding")
	check(giant.scale.x > body.scale.x and cat.visible, "Giant scaling")
	entities.receive_units(packet(8,0,4))
	entities.move(.08)
	check(entities.actors.size() == 1 and entities.actors[8].node == cat, "Unexpected replacement")
	check(cat.position.x > 3.5 and is_equal_approx(cat.rotation.y, PI/2), "Motion or heading")
	entities.visibility(43,43)
	check(not cat.visible, "Cutaway")
	entities.receive_units(packet(8,0,4,104))
	var baby: MeshInstance3D = entities.actors[8].node.get_child(0)
	check(baby.scale.x < body.scale.x and baby.mesh == body.mesh, "Young animal")
	entities.receive_units(packet(8,2,4))
	var goose: MeshInstance3D = entities.actors[8].node.get_child(0)
	check(goose.mesh.resource_name == "goose" and goose.scale == Vector3.ONE, "Species change")
	entities.clear()
	check(entities.actors.is_empty(), "Animals survived reset")
	entities.root.free()


func _initialize() -> void:
	check_models()
	check_units()
	print("Animal checks failed: ", faults)
	quit(int(faults > 0))
