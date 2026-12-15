extends SceneTree

var viewer = preload("res://scripts/main.gd").new()
var failures := 0


func _initialize() -> void:
	run.call_deferred()


func check(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error(message)


func mask(block: Vector3i, solid := false) -> PackedByteArray:
	var packet := PackedByteArray()
	packet.resize(38)
	if solid:
		packet.fill(255)
	packet.encode_u16(0, block.x)
	packet.encode_u16(2, block.y)
	packet.encode_u16(4, block.z)
	return packet


func run() -> void:
	root.add_child(viewer)
	viewer.set_process(false)
	if not viewer.ready_assets:
		push_error("Missing terrain assets")
		quit(1)
		return
	viewer.dims = Vector3i(32, 32, 10)
	viewer.yaw = 0
	viewer.pitch = PI / 2
	viewer.frame_point(Vector3(15.5, 1, 5.5), 6)
	viewer.set_level(3)
	viewer.update_camera()
	var terrain = viewer.terrain
	var rock = terrain.unexplored
	var left := Vector3i(0, 0, 3)
	var right := Vector3i(1, 0, 3)
	var solid := mask(left, true)
	viewer.packet(88, solid + mask(right, true))
	check(rock.nodes[3].multimesh.instance_count == 2, "Solid blocks were not merged")
	check(terrain.blocks.is_empty() and terrain.counts.is_empty(), "Hidden cells counted as discoveries")
	check(rock.contains(15, 5, 3) and rock.contains(16, 5, 3), "Unsealed block boundary")
	check(rock.occludes(Vector3(15.5, 3.4, 5.5), Vector3(15.5, 1, 5.5)), "Camera could see out of rock")

	var cells := PackedInt32Array()
	cells.resize(256)
	var tile := 0
	for i in viewer.brushes.tiles.size():
		if viewer.brushes.tiles[i][0] == "FLOOR":
			tile = i
			break
	cells[5 * 16 + 15] = tile
	terrain.blocks[Vector3i(0, 0, 1)] = cells
	var center := root.get_visible_rect().get_center()
	viewer.select_at(center)
	check(viewer.selected == null, "Selected a lower floor through rock")
	viewer.update_lamps()
	var probes = viewer.probes
	check(probes.blocked(Vector3i(15, 3, 5)), "Rock transmitted light")
	viewer.hud.update_map()
	check(viewer.hud.layer_info.contains("0 个地格"), "False tile count")
	if DisplayServer.get_name() != "headless":
		check(viewer.hud.minimap.get_image().get_pixel(15, 5) == viewer.hud.MAP_ROCK, "Lower room leaked into minimap")

	# Revealing dry air changes only the X packet. Preserve all 511 other cells.
	var open := solid.duplicate()
	open.encode_u16(6 + 2 * 5, 0x7fff)
	viewer.packet(88, open)
	var volume := 0
	for box: AABB in rock.bounds[3]:
		volume += int(box.get_volume())
	check(volume == 511 and not rock.contains(15, 5, 3) and rock.contains(5, 15, 3), "Hole lost or transposed")
	viewer.select_at(center)
	check(viewer.selected == Vector3i(15, 5, 1), "Revealed shaft remained sealed")
	viewer.update_lamps()
	check(not probes.blocked(Vector3i(15, 3, 5)), "Stale light blocker")
	if DisplayServer.get_name() != "headless":
		viewer.hud.update_map()
		check(viewer.hud.minimap.get_image().get_pixel(15, 5) != viewer.hud.MAP_ROCK, "Shaft absent on minimap")

	viewer.packet(88, mask(Vector3i(0, 0, 7), true))
	viewer.update_lamps()
	var index: int = probes.local_index(Vector3i(15, 3, 5))
	check(probes.base[index * 4 + 3] == 0, "High rock did not block skylight")
	check(not rock.nodes[7].visible and rock.nodes[3].visible, "Section cut exposed the wrong layers")
	viewer.mode = 1
	viewer.set_level(7)
	check(rock.nodes[7].visible and not rock.nodes[3].visible, "Single layer retained lower rock")
	viewer.packet(88, mask(left) + mask(right))
	check(not rock.nodes.has(3) and not rock.layers.has(3), "Empty mask retained its layer")
	viewer.clear_map()
	check(rock.nodes.is_empty() and rock.layers.is_empty() and rock.bounds.is_empty(), "Reset retained rock")
	print("Unexplored checks failed: ", failures)
	quit(int(failures > 0))
