extends SceneTree

# Real physics ticks, without a reader, asset cache or visible window.
class Viewer extends "res://scripts/main.gd":
	func _ready() -> void:
		hud = Control.new()
		for child in [hud, terrain.root, entities.root, lights, marker, sun, background]:
			add_child(child)
		create_camera()
		pid = 1
		dims = Vector3i(32, 32, 158)
		brushes.tiles = [
			["", ""], ["FLOOR", "SOIL"], ["WALL", "CONSTRUCTION"], ["RAMP", "SOIL"],
			["STAIR_UP", "STONE"], ["STAIR_DOWN", "STONE"], ["STAIR_UPDOWN", "STONE"],
			["WALL", "TREE", ""], ["RAMP_TOP", ""]
		]
		terrain.brushes = brushes
		entities.terrain = terrain
		entities.brushes = brushes
		brushes.meshes.door = BoxMesh.new()
		var leaf := ShaderMaterial.new()
		leaf.shader = preload("res://shaders/static_prop.gdshader")
		leaf.set_shader_parameter("is_leaf", true)
		brushes.meshes.door.material = leaf
		brushes.meshes.post = BoxMesh.new()
		brushes.meshes.beam = BoxMesh.new()
		brushes.meshes.hatch = BoxMesh.new()
		var panel := ShaderMaterial.new()
		panel.shader = leaf.shader
		brushes.meshes.hatch.material = panel
		need_home = false

	func cell(x: int, y: int, z: int, code: int) -> void:
		var key := Vector3i(x >> 4, y >> 4, z)
		if not terrain.blocks.has(key):
			var cells := PackedInt32Array()
			cells.resize(256)
			terrain.blocks[key] = cells
		terrain.blocks[key][(y & 15) * 16 + (x & 15)] = code
		if tour:
			tour.dirty = true

	func key(code: Key, pressed := true) -> void:
		var event := InputEventKey.new()
		event.keycode = code
		event.pressed = pressed
		Input.parse_input_event(event)
		Input.flush_buffered_events()

	func tap(code: Key) -> void:
		key(code)
		key(code, false)

	func place(p: Vector3) -> void:
		tour.position = p
		tour.velocity = Vector3.ZERO
		yaw = 0

	func door(at: Vector3i, closed: bool, type := "door") -> void:
		var data := PackedByteArray()
		data.resize(21)
		var fields := [at.x, at.y, at.z, at.x, at.y, 0, 1, 16 if closed else 0]
		for i in fields.size():
			data.encode_s16(4 + 2 * i, fields[i])
		var kind := ("building_" + type).to_ascii_buffer()
		data[20] = kind.size()
		data.append_array(kind)
		packet(79, data)


const Z := 141
var v := Viewer.new()
var faults := 0


func check(ok: bool, message: String) -> void:
	if not ok:
		push_error(message + (" at " + str(v.tour.position) if v.tour else ""))
		faults += 1


func ticks(n: int, code: Key = KEY_NONE) -> void:
	if code:
		v.key(code)
	for i in n:
		await physics_frame
	if code:
		v.key(code, false)


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	root.add_child(v)
	v.set_level(157)
	v.tap(KEY_V)
	check(not v.tour and not v.looking, "Cannot spawn on an empty map")
	for x in range(9, 20):
		for y in range(10, 19):
			v.cell(x, y, Z, 1)
	v.mode = 1
	v.follow = true
	v.perspective = false
	v.update_projection()
	v.yaw = 0
	v.center_on_level(Vector3(15.5, 157, 15.5))
	v.update_camera()
	var original := v.camera.global_transform
	v.tap(KEY_V)
	if not v.tour:
		check(false, "Enter from above")
		v.free()
		quit(1)
		return
	await ticks(20)
	check(v.tour.is_on_floor() and v.level == Z and v.terrain.upper == 157, "Find ground under empty levels")
	check(v.perspective and not v.follow and v.looking and v.low == 0, "Enter first person")
	check(absf(v.camera.global_position.y - Z - v.EYE_HEIGHT) < .01, "Eye height")
	var leaf: ShaderMaterial = v.brushes.meshes.door.material
	check(leaf.get_shader_parameter("ghost_passage") == true, "Fade door leaves near the eye")
	var panel: ShaderMaterial = v.brushes.meshes.hatch.material
	check(panel.get_shader_parameter("ghost_passage") == true, "Fade hatch panels near the eye")
	var motion := InputEventMouseMotion.new()
	motion.screen_relative = Vector2(80, -120)
	v._unhandled_input(motion)
	check(v.yaw < 0 and v.pitch < 0, "Turn without buttons")
	v.yaw = 0
	for code in [KEY_H, KEY_F, KEY_P, KEY_TAB, KEY_C, KEY_PAGEUP, KEY_R, KEY_MINUS]:
		v.tap(code)
	check(v.tour and v.yaw == 0 and v.size == v.target_size and v.level == Z and v.perspective and not v.follow,
		"Free-camera shortcuts are isolated")
	var start: Vector3 = v.tour.position
	v.key(KEY_SHIFT)
	v.key(KEY_D)
	await ticks(20, KEY_W)
	v.key(KEY_D, false)
	v.key(KEY_SHIFT, false)
	check(absf(v.tour.position.distance_to(start) - v.tour.RUN / 3.0) < .04, "No diagonal speed boost")
	v.place(start)
	await ticks(5, KEY_CTRL)
	check(start.distance_to(v.tour.position) < .01, "Ctrl cannot fly through the floor")
	v.key(KEY_SPACE)
	await ticks(18)
	check(not v.tour.is_on_floor() and v.tour.position.y > Z + .18, "Jump")
	await ticks(50)
	v.key(KEY_SPACE, false)
	check(v.tour.is_on_floor() and absf(v.tour.position.y - Z) < .01, "Gravity and no automatic re-jump")
	v.cell(15, 14, Z, 2)
	await ticks(45, KEY_W)
	check(absf(v.tour.position.z - 15 - v.tour.RADIUS) < .02, "Stop outside a wall")
	await ticks(40, KEY_D)
	check(v.tour.position.x > 16.25, "Slide past wall and across block seam")
	v.cell(16, 14, Z, 7)
	await ticks(40, KEY_W)
	check(v.tour.position.z > 14.7, "Trunk")
	v.place(Vector3(16.5, Z, 16.5))
	var door := Vector3i(16, 15, Z)
	v.door(door, true)
	await ticks(64, KEY_W)
	check(v.tour.position.z < 15.3 and v.entities.details[door][2] == 16, "Cross a closed door without opening it")
	v.door(door, false)
	await ticks(64, KEY_S)
	check(v.tour.position.z > 16.4, "Return through open door")
	v.door(door, true)
	v.place(Vector3(16.1, Z, 16.5))
	await ticks(55, KEY_W)
	check(v.tour.position.z > 15.65, "Doorposts remain solid")
	v.cell(12, 11, Z, 2)
	v.cell(12, 13, Z, 2)
	v.door(Vector3i(12, 12, Z), true)
	v.place(Vector3(13.5, Z, 12.5))
	await ticks(65, KEY_A)
	check(v.tour.position.x < 12.3, "Cross a closed east-west door")
	v.cell(12, 11, Z, 1)
	v.cell(12, 13, Z, 1)
	v.place(Vector3(10.5, Z, 14.5))
	v.cell(10, 14, Z - 1, 1)
	v.cell(10, 14, Z, 0)
	await ticks(65)
	check(v.level == Z - 1 and v.tour.is_on_floor(), "Drop through a missing floor and update level")
	v.cell(10, 14, Z, 1)
	v.cell(10, 14, Z + 1, 1)
	v.place(Vector3(10.5, Z, 14.5))
	await ticks(3)
	# A normal jump already fits under this roof. Force a larger impulse.
	v.tour.position.y += .10
	await ticks(1)
	v.tour.velocity.y = 3
	await ticks(9)
	check(v.tour.position.y > Z + .2 and v.tour.position.y + v.tour.HEIGHT < Z + .76
		and v.tour.velocity.y <= 0, "Ceiling")
	var hatch := Vector3i(13, 14, Z)
	v.cell(13, 14, Z - 1, 1)
	v.cell(13, 14, Z, 0)
	for closed in [true, false]:
		v.door(hatch, closed, "hatch")
		v.place(Vector3(13.5, Z + .2, 14.5))
		await ticks(65)
		check(v.tour.is_on_floor() and v.level == Z - 1, "Fall through hatch, closed=%s" % closed)
		check(v.entities.details[hatch][2] == (16 if closed else 0), "Preserve hatch state")
	v.cell(13, 14, Z, 1)
	v.place(Vector3(13.5, Z + .2, 14.5))
	await ticks(40)
	check(v.tour.is_on_floor() and v.level == Z, "A hatch cannot remove a solid floor")
	var hidden := PackedByteArray()
	hidden.resize(38)
	hidden.encode_u16(4, Z)
	hidden.encode_u16(6 + 2 * 11, 1 << 11)
	v.packet(88, hidden)
	v.place(Vector3(10.5, Z, 11.5))
	await ticks(45, KEY_D)
	check(absf(v.tour.position.x - 11 + v.tour.RADIUS) < .02, "Unexplored rock")
	v.cell(11, 13, Z, 3)
	v.cell(11, 12, Z, 2)
	v.cell(11, 12, Z + 1, 1)
	v.place(Vector3(11.5, Z, 14.5))
	await ticks(115, KEY_W)
	check(v.level == Z + 1 and v.tour.position.z < 13 and v.tour.is_on_floor(), "Climb ramp")
	await ticks(110, KEY_S)
	check(v.level == Z and v.tour.position.z > 14 and v.tour.is_on_floor(), "Descend ramp")
	v.cell(12, 16, Z, 4)
	v.cell(12, 16, Z + 1, 5)
	v.cell(13, 16, Z + 1, 1)
	v.door(Vector3i(12, 16, Z + 1), true, "hatch")
	v.place(Vector3(11.5, Z, 16.5))
	await ticks(110, KEY_D)
	check(v.level == Z + 1 and v.tour.position.x > 13 and v.tour.is_on_floor(), "Straight flight")
	await ticks(110, KEY_A)
	check(v.level == Z and v.tour.position.x < 12 and v.tour.is_on_floor(), "Descend through closed hatch")
	# The lower passage enters from the south, but the only exit above
	# the closed hatch is west. Walk both ways without jumping.
	v.cell(6, 7, Z, 1)
	v.cell(6, 6, Z, 4)
	v.cell(5, 6, Z, 2)
	v.cell(6, 6, Z + 1, 5)
	v.cell(5, 6, Z + 1, 1)
	v.cell(6, 5, Z + 1, 2)
	v.cell(6, 7, Z + 1, 2)
	v.cell(7, 6, Z + 1, 2)
	v.door(Vector3i(6, 6, Z + 1), true, "hatch")
	v.place(Vector3(6.9, Z, 7.5))
	await ticks(45, KEY_W)
	await ticks(80, KEY_A)
	check(v.level == Z + 1 and v.tour.position.x < 6 and v.tour.is_on_floor(), "Side entry under hatch")
	await ticks(80, KEY_D)
	await ticks(45, KEY_S)
	check(v.level == Z and v.tour.position.z > 7 and v.tour.is_on_floor(), "Return from hatch to side passage")
	# A corner of the outer wall. Approach from the north and step onto
	# the south parapet, then walk down the very same collision surface.
	v.cell(15, 16, Z, 4)
	v.cell(15, 16, Z + 1, 5)
	v.cell(15, 17, Z, 2)
	v.cell(14, 16, Z, 2)
	v.cell(15, 17, Z + 1, 1)
	v.cell(14, 16, Z + 1, 1)
	v.place(Vector3(15.5, Z, 15.5))
	await ticks(110, KEY_S)
	check(v.level == Z + 1 and v.tour.position.z > 17 and v.tour.is_on_floor(), "Climb south onto wall")
	await ticks(110, KEY_W)
	check(v.level == Z and v.tour.position.z < 16 and v.tour.is_on_floor(), "Descend north off wall")
	# Moving the only upper opening to the entrance side requires a U-turn.
	v.cell(15, 17, Z + 1, 2)
	v.cell(14, 16, Z + 1, 0)
	v.cell(15, 15, Z + 1, 1)
	v.place(Vector3(15.75, Z, 15.75))
	await ticks(65, KEY_S)
	check(absf(v.tour.position.y - Z - .5) < .03, "Rotated half landing")
	await ticks(23, KEY_A)
	await ticks(75, KEY_W)
	check(v.level == Z + 1 and v.tour.position.z < 16 and v.tour.is_on_floor(), "Return to north landing")
	v.cell(17, 12, Z, 4)
	v.cell(17, 12, Z + 1, 6)
	v.cell(17, 12, Z + 2, 5)
	v.cell(16, 12, Z, 2)
	v.cell(18, 12, Z + 1, 2)
	v.place(Vector3(18.25, Z, 12.75))
	await ticks(65, KEY_A)
	check(absf(v.tour.position.y - Z - .5) < .03, "Half flight")
	await ticks(23, KEY_W)
	await ticks(51, KEY_D)
	check(absf(v.tour.position.y - Z - 1) < .03, "Switchback landing")
	v.notification(Node.NOTIFICATION_WM_WINDOW_FOCUS_OUT)
	var pause := v.tour.position
	await ticks(10, KEY_W)
	check(not v.looking and pause.distance_to(v.tour.position) < .02, "Release mouse on focus loss")
	v.tap(KEY_ESCAPE)
	check(not v.tour and not v.looking and v.mode == 1 and v.follow and not v.perspective and v.level == 157
		and v.camera.global_transform.is_equal_approx(original), "Restore viewer on exit")
	check(leaf.get_shader_parameter("ghost_passage") == false, "Restore door materials")
	check(panel.get_shader_parameter("ghost_passage") == false, "Restore hatch materials")
	v.selected = Vector3i(12, 11, Z)
	v.action("tour")
	await ticks(12)
	check(v.tour and v.tour.position.distance_to(Vector3(12.5, Z, 11.5)) < .01, "Start at selection")
	v.disconnect_game("offline")
	check(not v.tour and not v.looking, "Disconnect releases controls")
	v.free()
	print("Tour checks failed: ", faults)
	quit(int(faults > 0))
