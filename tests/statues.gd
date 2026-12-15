extends SceneTree

# Exercises the real F/I/B decoder and mesh dispatch without a save or terrain cache.
const Objects = preload("res://scripts/objects.gd")
const Descriptions = preload("res://scripts/descriptions.gd")
const SITE := Vector3i(4,7,2)
var objects := Objects.new()
var failures := 0


func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)


func reference(id: int, sub: int, quality := 2) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(12)
	bytes.encode_s32(0,id)
	bytes.encode_s32(4,6)
	bytes.encode_s16(8,sub)
	bytes[10] = quality
	bytes[11] = 2
	bytes.append_array(PackedByteArray([0x8e,115]))
	return bytes


func image(sub: int, race: int, verb := -1) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(37 if verb<0 else 51)
	bytes.encode_s32(0,6)
	bytes.encode_s16(4,sub)
	bytes[6] = 1
	bytes.encode_s32(7,-1)
	bytes.encode_s32(11,1)
	bytes.encode_s32(19,1)
	bytes.encode_s32(23,race)
	bytes.encode_s16(27,1)
	bytes.encode_s32(29,123)
	if verb>=0:
		bytes.encode_s32(33,1)
		bytes.encode_s32(37,1)
		bytes.encode_s16(49,verb)
	return bytes


func object_row(id: int, x: int, loose := false) -> PackedByteArray:
	var kind := ("item_statue" if loose else "building_statue").to_ascii_buffer()
	var bytes := PackedByteArray()
	bytes.resize(21)
	bytes.encode_s32(0,id)
	var fields := [x,SITE.y,SITE.z,x,SITE.y,0,1,-1]
	for i in fields.size():
		bytes.encode_s16(4+2*i,fields[i])
	bytes[20] = kind.size()
	bytes.append_array(kind)
	bytes.append_array(PackedByteArray([0,0]))
	return bytes


func meshes() -> Array[Mesh]:
	var result: Array[Mesh] = []
	for child in objects.stationary[SITE.z].get_children():
		var mm: MultiMesh = child.multimesh
		var buffer := mm.buffer
		for i in mm.instance_count:
			var top := buffer[i*16+7]-SITE.z+buffer[i*16+5]*mm.mesh.get_aabb().end.y
			var limit := Objects.MAX_HEIGHT if objects.building_count>0 else .76
			check(top<=limit+.0001,"Statue crosses storey boundary")
			result.append(mm.mesh)
	return result


func snapshots() -> void:
	var catalog = objects.catalog
	catalog.species = PackedStringArray(["DWARF","CAT"])
	var row := object_row(7,SITE.x)
	var refs := reference(7,1)+reference(~7,2)
	check(catalog.receive_statues(refs),"F packet")
	check(not catalog.receive_statues(refs.slice(0,-1)) and catalog.statues.size()==2,
		"Partial references overwrote a valid snapshot")
	objects.receive_objects(row,true)
	var base := meshes()[0]
	check(base.get_aabb().end.y<.2,"Unresolved subject invented a portrait")
	check(catalog.receive(image(1,0)) and catalog.receive(image(2,1)),"I packet")
	objects.receive_objects(row,true)
	var portrait := meshes()[0]
	var level: Node = objects.stationary[SITE.z]
	check(portrait!=base and portrait.get_aabb().end.y>.6,"Late art ignored")
	check("Äs · 矮人" in Descriptions.art_subject(objects.statues[SITE]),"Name or species missing")
	objects.receive_objects(row,true)
	check(objects.stationary[SITE.z]==level and meshes()[0]==portrait,"Unchanged statue regenerated")
	check(catalog.receive(image(1,0,47)),"Changed action")
	objects.receive_objects(row,true)
	var raised := meshes()[0]
	check(raised!=portrait and raised.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]!=
		portrait.surface_get_arrays(0)[Mesh.ARRAY_VERTEX],"Pose ignored")
	check("凯旋" in Descriptions.art_subject(objects.statues[SITE]),"Action missing")
	catalog.receive_statues(refs+reference(8,1))
	objects.receive_objects(row+object_row(8,SITE.x+1)+object_row(7,SITE.x+2,true),true)
	var models := meshes()
	check(models.size()==3 and models.count(raised)==2,"Duplicate designs should be instanced")
	check(objects.statues[SITE+Vector3i.RIGHT*2].image.elements[0].token=="CAT",
		"Item and building identifiers collided")
	catalog.receive_statues(reference(7,2))
	objects.receive_objects(row,true)
	check(meshes()[0]!=raised and objects.statue_meshes.size()==1,"Reference-only change ignored")
	check(not objects.brushes.meshes.has(raised.resource_name),"Stale mesh retained")
	var pile := PackedByteArray()
	for i in 10:
		pile += object_row(i,SITE.x,true)
	var loose := PackedByteArray()
	for i in 10:
		loose += reference(~i,2 if i<8 else 1)
	catalog.receive_statues(loose)
	objects.receive_objects(pile,true)
	check(meshes().size()==8 and objects.item_counts[SITE]==10,"Loose statue stack")
	check(objects.statue_meshes.size()==1,"Hidden pile slots generated unused meshes")
	catalog.receive_statues(PackedByteArray())
	objects.receive_objects(row,true)
	check(meshes()[0].resource_name=="building_statue","Empty snapshot kept a subject")
	objects.clear()
	check(objects.statues.is_empty() and objects.brushes.meshes.is_empty() and
		objects.catalog.images.is_empty(),"World change leaked designs")


func creature(token: String, amount := 1) -> Dictionary:
	return {"kind":0,"token":token,"count":amount,"caste":0,"histfig":72,"id":0}


func sculpture(elements: Array, links := []) -> void:
	var image_data := {"elements":elements,"relations":links}
	var key := objects.fixtures.mesh_key("statue",objects.brushes.meshes,{"image":image_data,"quality":5})
	var mesh: Mesh = objects.brushes.meshes[key]
	var bounds := mesh.get_aabb()
	check(bounds.is_finite() and bounds.position.y>=-.001 and bounds.end.y>.2 and bounds.end.y<=.76,
		"Elevation "+str(elements))
	check(bounds.position.x>=-.5 and bounds.position.z>=-.5 and bounds.end.x<=.5 and bounds.end.z<=.5,
		"Footprint "+str(elements))
	check(mesh.surface_get_material(0)==objects.fixtures.material,"Lost building material")
	var arrays := mesh.surface_get_arrays(0)
	check(arrays[Mesh.ARRAY_CUSTOM0].size()==arrays[Mesh.ARRAY_VERTEX].size()*4,"Finish attributes")
	for normal: Vector3 in arrays[Mesh.ARRAY_NORMAL]:
		if not normal.is_finite() or not normal.is_normalized():
			check(false,"Invalid normal "+str(elements))
			break


func _initialize() -> void:
	objects.brushes = {"sizes":{},"meshes":{}}
	snapshots()
	for token in ["HUMAN","CYCLOPS","MINOTAUR","CRETACEOUS_AMMONITE_MAN","MUSSEL","MULE"]:
		sculpture([creature(token)])
	sculpture([creature("DWARF"),creature("DWARF",-1)],[Vector3i(0,1,1)])
	sculpture([creature("DWARF"),creature("FISH_TROUT_RAINBOW")],[Vector3i(0,1,8)])
	sculpture([creature("DWARF"),{"kind":4,"id":40,"count":-1,"token":""}],[Vector3i(0,1,17)])
	for kind in [1,2,3,4]:
		sculpture([{"kind":kind,"token":["","ROSE","PINE","STAR",""][kind],"count":1,"id":12}])
	objects.root.free()
	print("Statue checks failed: ",failures)
	quit(int(failures>0))
