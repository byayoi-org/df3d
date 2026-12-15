extends "res://analysis/fort_stream.gd"

# Replay locally recorded viewer packets without polling the live reader.
# Without an argument, use the verified capture from analysis/capture_fort.py.
const OUTPUT := "res://.local/preview/"


func read_recording(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	if not file:
		return false
	while file.get_position() < file.get_length():
		if file.get_length() - file.get_position() < 5:
			return false
		var size := file.get_32()
		if size < 1 or size > 128 * 1024 * 1024 or size > file.get_length() - file.get_position():
			return false
		var kind := file.get_8()
		if kind == 72 and size < 37: # H: nine 32-bit fields followed by the region name
			return false
		if not viewer.pid and kind != 72:
			return false
		viewer.packet(kind, file.get_buffer(size - 1))
	return viewer.pid != 0 and viewer.block_updates > 0


func inspect_terrain() -> void:
	var t = viewer.terrain
	var missing := {}
	var species := {}
	var wood := {}
	var shoots := 0
	var detached := 0
	var samples := []
	t.update_visibility(0, viewer.dims.z - 1)
	for key: Vector3i in t.blocks:
		var cells: PackedInt32Array = t.blocks[key]
		var ids: PackedByteArray = t.material_blocks.get(key, PackedByteArray())
		for i in cells.size():
			var tile := cells[i] & 65535
			if not tile or tile >= viewer.brushes.tiles.size():
				continue
			if not ids.is_empty():
				# High bits carry trunk flags in newer D packets.
				var id: int = ids.decode_u16(2 * i) & t.MATERIAL_ID
				if id and not t.materials.entries.has(id):
					missing[id] = missing.get(id, 0) + 1
			var info: Array = viewer.brushes.tiles[tile]
			if info[1] != "TREE" or info[2].contains("DEAD"):
				continue
			var token: String = t.trees.species(cells[i])
			if token.is_empty():
				token = "unknown"
			species[token] = species.get(token, 0) + 1
			if info[0] not in ["TWIG", "BRANCH"]:
				continue
			var at := Vector3i(key.x * 16 + (i & 15), key.y * 16 + (i >> 4), key.z)
			var style: Dictionary = t.trees.profile(cells[i], false)
			if style.fungus or not style.crown or t.wood_entry(at, wood, cells[i]):
				continue
			shoots += 1
			if t.crown_parent(at, cells[i], wood, t.Link.SHOOT) == at:
				detached += 1
				if samples.size() < 5:
					samples.append([at, token])
	print("Material definitions: ", t.materials.entries.size(), "  Unresolved IDs: ", missing)
	print("Live tree cells by species: ", species)
	# A partial recording can legitimately omit a neighbouring support.
	print("Canopy shoots: ", shoots, "  Unsupported: ", detached, "  Examples: ", samples)


func inspect_objects() -> void:
	var entities = viewer.entities
	var models := {}
	for actor in entities.actors.values():
		if actor.dwarf or actor.race in entities.HUMANOIDS or actor.race == "EQUIPMENT_WAGON":
			continue
		var key: String = entities.animals.model_for(actor.race)
		var body := actor.node.get_child(0) as MeshInstance3D
		check(body and body.mesh and body.mesh.resource_name == key, "Wrong animal model: " + actor.race)
		models[key] = models.get(key, 0) + 1
	print("Animal instances by model: ", models)
	var highest := 0.0
	for level in entities.obstacles:
		for box: AABB in entities.obstacles[level]:
			var height: float = box.end.y - level
			highest = maxf(highest, height)
			check(height <= entities.MAX_HEIGHT + .0001, "Overheight fixture on level %d: %s" % [level, box])
	print("Buildings: ", entities.building_count, "  Maximum obstacle height: ", highest)


func inspect_engravings(label: String) -> void:
	var engravings = viewer.terrain.engravings
	engravings.refresh(viewer.terrain, viewer.entities.catalog, viewer.dims)
	var fallback := 0
	for key in engravings.slots:
		fallback += int(key is int)
	print("Floor engravings: ", engravings.records.size(), "  Unique masks: ", engravings.masks.size(),
			"  Glyph fallbacks: ", fallback)
	if engravings.masks.is_empty():
		return
	var atlas: Image = engravings.atlas.get_image()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUTPUT))
	var path := OUTPUT + label + "-engravings.png"
	check(atlas != null and atlas.save_png(path) == OK, "Could not save " + path)
	if atlas:
		print("Engraving atlas: ", path)


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	var args := OS.get_cmdline_user_args()
	if not viewer.ready_assets:
		push_error(viewer.offline)
		quit(1)
		return
	if args.size() > 1 or (args.size() == 1 and args[0].get_extension() != "bin"):
		push_error("Expected at most one .bin recording after --")
		quit(1)
		return
	var loaded := load_snapshot() if args.is_empty() else read_recording(args[0])
	if not loaded:
		push_error("Missing or invalid recording. Supply a local .bin or run analysis/capture_fort.py.")
		quit(1)
		return
	inspect_terrain()
	inspect_objects()
	inspect_engravings("snapshot" if args.is_empty() else args[0].get_file().get_basename())
	quit(int(failed))
