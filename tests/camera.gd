extends SceneTree

# Exercise the viewer without loading assets or starting the game reader.
class Viewer extends "res://scripts/main.gd":
	func _ready() -> void:
		hud = Control.new()
		for child in [hud, terrain.root, entities.root, lights, marker, sun, background]:
			add_child(child)
		create_camera()
		pid = 1
		dims = Vector3i(32, 32, 8)
		center_on_level(Vector3(8.5, 2, 8.5))
		brushes.tiles = [["EMPTY"], ["WALL"], ["FLOOR"]]

	func right_button(pressed: bool) -> void:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_RIGHT
		event.pressed = pressed
		_unhandled_input(event)

	func drag(delta: Vector2, mask := MOUSE_BUTTON_MASK_RIGHT) -> void:
		var event := InputEventMouseMotion.new()
		event.button_mask = mask
		event.relative = delta
		_unhandled_input(event)
		update_camera()

	func set_key(code: Key, pressed: bool) -> void:
		var event := InputEventKey.new()
		event.keycode = code
		event.pressed = pressed
		Input.parse_input_event(event)
		Input.flush_buffered_events()

	func step(dt: float) -> void:
		# Run the viewer frame without starting a reader or refreshing the real minimap.
		last_tick = Time.get_ticks_msec()
		stream.next_attempt = last_tick + 10000
		reload_map = false
		ready_assets = true
		_process(dt)
		ready_assets = false


var faults := 0


func check(ok: bool, message: String) -> void:
	if not ok:
		push_error(message)
		faults += 1


func _initialize() -> void:
	run.call_deferred()


func check_pan(v: Viewer) -> void:
	var start := v.camera_pivot.position
	var level := v.level
	var delta := Vector2(0, 90)
	var distance := delta.y * v.size / root.get_visible_rect().size.y
	v.yaw = .7
	for angle in [0.0, -.05, .05, -.35, .35, -.9, .9]:
		v.pitch = angle
		v.update_camera()
		var before := v.camera.global_position
		var point := v.view_center()
		v.drag(delta, MOUSE_BUTTON_MASK_MIDDLE)
		var travel := v.camera.global_position - before
		var projected := travel.dot(v.camera.global_basis.y)
		check(absf(projected - distance) < .001, "Vertical drag distance at pitch %s" % angle)
		if angle == 0.0:
			var center := root.get_visible_rect().get_center()
			var offset := v.camera.unproject_position(point) - center
			check(offset.distance_to(delta) < .1, "Scene should follow the cursor at eye level")
			check(travel.distance_to(Vector3.UP * distance) < .001, "No depth drift at eye level")
		check(v.level == level, "Panning should not change the displayed level")
		v.camera_pivot.position = start


func check_controls(v: Viewer) -> void:
	var start := v.camera_pivot.position
	var level := v.level
	var zoom := v.target_size
	var directions := {
		KEY_W: Vector3.FORWARD, KEY_S: Vector3.BACK,
		KEY_A: Vector3.LEFT, KEY_D: Vector3.RIGHT,
		KEY_SPACE: Vector3.UP, KEY_CTRL: Vector3.DOWN,
	}
	v.yaw = .7
	for angle in [0.0, -.9, .9]:
		v.pitch = angle
		for code in directions:
			v.follow = true
			v.update_camera()
			var before := v.camera.global_position
			v.set_key(code, true)
			v.move_with_keys(.02)
			v.set_key(code, false)
			v.update_camera()
			var travel := v.camera_pivot.position - start
			var expected: Vector3 = directions[code].rotated(Vector3.UP, v.yaw)
			var message := "Key %s at pitch %s" % [OS.get_keycode_string(code), angle]
			check(travel.normalized().distance_to(expected) < .001, message)
			check((v.camera.global_position - before).distance_to(travel) < .001, "Camera should travel with pivot")
			check(not v.follow and v.level == level and v.target_size == zoom, "Move without changing floor or zoom")
			v.camera_pivot.position = start
	var wheel := InputEventMouseButton.new()
	wheel.pressed = true
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	v._unhandled_input(wheel)
	var closer := v.target_size
	check(closer < zoom, "Wheel up should zoom in")
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	v._unhandled_input(wheel)
	check(v.target_size > closer, "Wheel down should zoom out")
	check(v.level == level, "Wheel zoom should preserve level")
	v.target_size = zoom


func check_free_eye(v: Viewer) -> void:
	check(v.camera.get_parent() == v.camera_pivot, "Lens should be attached to independent eye")
	v.yaw = 0
	v.pitch = 0
	v.place_pivot(Vector3(v.dims.x, 12, 0))
	v.set_key(KEY_W, true)
	v.set_key(KEY_D, true)
	v.step(.02)
	v.set_key(KEY_W, false)
	v.set_key(KEY_D, false)
	var outside := v.camera_pivot.global_position
	check(outside.x > v.dims.x and outside.z < 0, "WASD should cross map boundaries")
	var pose := v.camera.global_transform
	v.position = Vector3(5, 2, 3)
	v.action("higher")
	v.action("single")
	check(v.level == 3 and v.low == 3, "Change visible floors independently")
	check(v.camera.global_transform.is_equal_approx(pose), "Moving the fortress should not move the camera")
	v.position = Vector3.ZERO
	var anchor := v.detail_center()
	v.right_button(true)
	v.drag(Vector2(120, 85))
	v.right_button(false)
	check(v.detail_center() == anchor, "Turning moved the streaming anchor")
	for i in 2:
		v.action("projection")
		v.update_camera()
		check(v.camera.global_position == outside, "Turning and switching projection must not move the lens")

	var header := PackedInt32Array([1, 32, 32, 8, 10, 12, 4, 0, 0]).to_byte_array()
	v.packet(72, header)
	check(v.camera_pivot.position == outside, "Game viewport updates should leave free movement alone")
	v.action("follow")
	check(v.level == 4 and is_equal_approx(v.view_center().x, 10.5), "Explicit follow should re-center")
	check(v.detail_center().is_equal_approx(v.view_center()), "Framing must reset the streaming anchor")
	header.encode_u32(16, 14)
	v.packet(72, header)
	check(is_equal_approx(v.view_center().x, 14.5), "Follow should track the game viewport")


func check_desk(v: Viewer) -> void:
	# A workbench straight ahead, a wall just behind the eye and another at the perimeter.
	var cells := PackedInt32Array()
	cells.resize(256)
	cells[5 * 16 + 8] = 2
	cells[7 * 16 + 8] = 1
	cells[15 * 16 + 8] = 1
	v.terrain.blocks[Vector3i(0, 0, 2)] = cells
	var desk := Vector3i(8, 5, 2)
	v.entities.objects[desk] = "building_table"
	v.yaw = 0
	v.pitch = .2
	v.frame_point(Vector3(8.5, 2.32, 5.5), 5.0)
	v.update_camera()
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	for i in 12:
		v._unhandled_input(wheel)
	# Start turning while the final few frames of wheel smoothing are still pending.
	v.step(.4)
	var eye := v.camera.global_position
	check(eye == v.camera_pivot.global_position, "No camera offset at close range")
	check(eye.z > 6 and eye.z < 7, "Zoom should physically place the eye between desk and wall")
	var center := root.get_visible_rect().get_center()
	v.select_at(center)
	check(v.selected == desk, "Desk should be in front after zoom")
	v.right_button(true)
	v.drag(Vector2(16, -.2 / .006))
	v.step(.05)
	check(v.camera.global_position == eye, "Turning to eye level must not translate the lens")
	v.select_at(center)
	check(v.selected == desk, "Wall behind the eye should not obscure the desk after turning")
	v.drag(Vector2((PI / .006) - 16, 0))
	v.select_at(center)
	check(v.selected == Vector3i(8, 7, 2), "Turning around should reveal the near wall")
	check(v.camera.global_position == eye, "Half turn must keep the same eye position")
	v.right_button(false)
	v.action("rotate")
	v.step(.02)
	check(v.camera.global_position == eye, "Keyboard rotation must also turn in place")
	v.entities.objects.clear()


func run() -> void:
	var v := Viewer.new()
	root.add_child(v)
	var center := root.get_visible_rect().get_center()
	v.target_size = 1.0
	v.zoom(0.1)
	check(is_equal_approx(v.target_size, 0.1), "Zoom into sub-tile detail")
	v.zoom(10000.0)
	check(is_equal_approx(v.target_size, 1000.0), "Zoom out beyond the map")
	v.target_size = v.size
	var cells := PackedInt32Array()
	cells.resize(256)
	cells[5 * 16 + 8] = 1
	cells[8 * 16 + 8] = 1
	cells[11 * 16 + 8] = 2
	for perspective in [true, false]:
		if v.perspective != perspective:
			v.action("projection")
		v.terrain.blocks[Vector3i(0, 0, 2)] = cells
		v.yaw = 0
		v.pitch = .6
		v.place_pivot(Vector3(8.5, 2.39, 10.5))
		v.right_button(true)
		v.drag(Vector2(0, -100))
		check(is_zero_approx(v.pitch), "Right drag should reach eye level")
		check(v.camera.global_position.y > v.level, "Eye level should be above the floor")
		check(is_finite(v.view_depth()) and v.view_depth() >= v.dims.y, "Horizontal footprint")
		v.select_at(center)
		check(v.selected == Vector3i(8, 8, 2), "Horizontal ray should pass over floor and hit nearest wall")
		v.drag(Vector2(0, -20))
		check(v.camera.global_basis.z.y < 0, "Right drag should cross the horizon")
		for direction in [1, -1]:
			var before := v.camera.global_position
			v.drag(Vector2(80, direction * 900))
			check(v.camera.global_basis.is_finite(), "Finite camera basis at vertical limit")
			check(is_equal_approx(v.camera.global_basis.z.y, float(direction)), "Full vertical look")
			check(v.camera.global_position == before, "Look straight up or down without translating")
			v.place_pivot(Vector3(8.5, 2 + direction * 2, 8.5))
			v.select_at(center)
			check(v.selected == Vector3i(8, 8, 2), "Vertical ray should hit wall")
			v.drag(Vector2(0, -direction * 40))
			check(absf(v.pitch) < PI / 2, "Reverse drag should immediately leave vertical limit")
		v.right_button(false)
		check(not v.looking, "Release should end mouse look")
		var end_pitch := v.pitch
		v.drag(Vector2(0, 50))
		check(v.pitch == end_pitch, "Motion after release should not rotate")
		check_pan(v)
		check_controls(v)
		check_desk(v)
	check_free_eye(v)
	v.right_button(true)
	v.notification(Node.NOTIFICATION_WM_WINDOW_FOCUS_OUT)
	check(not v.looking, "Losing focus should end mouse look")
	v.right_button(true)
	var escape := InputEventKey.new()
	escape.keycode = KEY_ESCAPE
	escape.pressed = true
	v._unhandled_input(escape)
	check(not v.looking, "Escape should end mouse look")
	v.free()
	print("Camera checks failed: ", faults)
	quit(int(faults > 0))
