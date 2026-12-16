extends RefCounted

const FORMAT := Mesh.ARRAY_CUSTOM_RG_FLOAT<<Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT

const PUDDLE_HEIGHT := .055
const PUDDLE_INSET := .27
const DEPTH_STEP := .13
const PUDDLE_FLOORS := ["FLOOR", "SHRUB", "SAPLING", "BOULDER", "PEBBLES"]
const CORNERS := [Vector2i.ZERO, Vector2i.RIGHT, Vector2i.ONE, Vector2i.DOWN]
const SIDES := [Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT]

var snapshots:={}
var clock:=0.
var wave_clock := 0.
var water := ShaderMaterial.new()
var lava := ShaderMaterial.new()


func _init() -> void:
	water.shader = preload("res://shaders/water.gdshader")
	lava.shader = water.shader
	lava.set_shader_parameter("magma", true)


func snapshot(key:Vector3i,old:PackedInt32Array,next:PackedInt32Array) -> void:
	for i in 256:
		if not ((old[i]^next[i])&0xf0000):
			continue
		var tile:=Vector3i(key.x*16+(i&15),key.y*16+(i>>4),key.z)
		snapshots[tile]=[old[i],clock]


func tick(dt:float, paused:bool) -> void:
	clock+=dt
	if not paused:
		wave_clock = fmod(wave_clock+dt,60.)
	for mat in [water,lava]:
		mat.set_shader_parameter("snapshot_time",clock)
		mat.set_shader_parameter("wave_clock",wave_clock)
	for tile in snapshots.keys():
		if clock-snapshots[tile][1]>.24:
			snapshots.erase(tile)


class Surface:
	var corners := {}
	var points := PackedVector3Array()
	var normals := PackedVector3Array()
	var uv := PackedVector2Array()
	var indices := PackedInt32Array()
	var flow := PackedVector2Array()
	var previous := PackedVector2Array()
	var hot: bool
	var z: int
	var origin: Vector3

	func _init(anchor: Vector3i, magma: bool) -> void:
		origin = Vector3(anchor)
		z = anchor.y
		hot = magma

	func matches(code: int) -> bool:
		return (code & (7 << 16)) != 0 and bool(code & (1 << 19)) == hot

	func corner(terrain, tile: Vector2i, delta: Vector2i) -> int:
		var p := tile + delta
		if corners.has(p):
			return corners[p]
		var step := delta * 2 - Vector2i.ONE
		var count := 0
		var depth := 0
		var prior:=0.
		var stamp:=-1.
		var offsets := Vector2.ZERO
		var weighted := Vector2.ZERO
		var puddle := not hot
		# Visit the owner and its two direct neighbours first. A pool
		# touching only at the diagonal needs its own height and vertex.
		for d: Vector2i in [Vector2i.ZERO, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ONE]:
			if d == Vector2i.ONE and count == 1:
				break
			var q := tile + step * d
			var other: int = terrain.get_cell(q.x, q.y, z)
			if not matches(other):
				continue
			var amount := (other >> 16) & 7
			count += 1
			depth += amount
			var delta_state=terrain.water.snapshots.get(Vector3i(q.x,q.y,z))
			if delta_state and bool(delta_state[0]&(1<<19))==hot:
				prior+=float((int(delta_state[0])>>16)&7)
				stamp=maxf(stamp,delta_state[1])
			else:
				prior+=amount
			var offset := Vector2(q - p) + Vector2(.5, .5)
			offsets += offset
			weighted += offset * amount
			puddle = puddle and amount == 1 and terrain.tile_info(q.x, q.y, z)[0] in PUDDLE_FLOORS
		var index := points.size()
		if count > 1:
			corners[p] = index
		var mean := depth / float(count)
		var h := PUDDLE_HEIGHT if puddle else mean * DEPTH_STEP
		# Both sections use the same wet neighbours, including across a seam.
		var top := Vector2(p)
		if puddle:
			top += offsets * (2.0 * PUDDLE_INSET / count)
		# Missing neighbours follow the local surface, so a level pool has no outflow.
		var slope := (offsets * mean - weighted) * DEPTH_STEP
		previous.append(Vector2(prior*DEPTH_STEP/count-h,stamp))
		points.append(Vector3(top.x-origin.x,h,top.y-origin.z))
		normals.append(Vector3(slope.x, 1.0, slope.y).normalized())
		uv.append(Vector2(h, count * .25))
		flow.append(slope)
		return index

	func add_tile(terrain, tile: Vector2i) -> void:
		var ids := []
		for delta: Vector2i in CORNERS:
			ids.append(corner(terrain, tile, delta))
		for c in [0, 1, 2, 0, 2, 3]:
			indices.append(ids[c])
		for side in 4:
			var d: Vector2i = SIDES[side]
			if matches(terrain.get_cell(tile.x + d.x, tile.y + d.y, z)):
				continue
			var n := points.size()
			var outward := Vector3(d.x, 0, d.y)
			for c in [side, (side + 1) % 4]:
				var index: int = ids[c]
				var p: Vector2i = tile + CORNERS[c]
				# A puddle slopes from its inset surface into the slab. Keep
				# separate horizontal normals only for exposed vertical sides.
				var low := is_equal_approx(uv[index].x, PUDDLE_HEIGHT)
				previous.append(previous[index])
				previous.append(Vector2(0,-1))
				points.append(points[index])
				normals.append(normals[index] if low else outward)
				uv.append(uv[index])
				flow.append(flow[index])
				points.append(Vector3(p.x-origin.x,-.05 if low else -.02,p.y-origin.z))
				normals.append(Vector3.UP if low else outward)
				uv.append(Vector2.ZERO)
				flow.append(Vector2.ZERO)
			indices.append_array(PackedInt32Array([n, n + 1, n + 2, n + 2, n + 1, n + 3]))

	# One record per vertex for the two optical depth layers. Use the
	# same interpolation, flow and shoreline weights as the water mesh.
	func depth_vertices() -> PackedByteArray:
		var values := PackedFloat32Array()
		values.resize(points.size()*12)
		for i in points.size():
			for j in 3:
				values[i*12+j] = points[i][j]
				values[i*12+3+j] = normals[i][j]
			values[i*12+6] = flow[i].x
			values[i*12+7] = flow[i].y
			values[i*12+8] = uv[i].y
			values[i*12+9] = previous[i].x
			values[i*12+10] = previous[i].y
			values[i*12+11] = uv[i].x
		return values.to_byte_array()

	func mesh() -> ArrayMesh:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = points
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_TEX_UV] = uv
		arrays[Mesh.ARRAY_TEX_UV2] = flow
		arrays[Mesh.ARRAY_INDEX] = indices
		arrays[Mesh.ARRAY_CUSTOM0]=previous.to_byte_array().to_float32_array()
		var result := ArrayMesh.new()
		result.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays,[],{},FORMAT)
		return result


func prepare(key: Vector3i, terrain, quadrant: int) -> Array:
	var liquids := []
	var cells: PackedInt32Array = terrain.blocks[key]
	var anchor := Vector3i(key.x*16+(quadrant&1)*8,key.z,key.y*16+(quadrant>>1)*8)
	var offset := (quadrant&1)*8+(quadrant>>1)*128
	var wet := PackedByteArray()
	wet.resize(64)
	for local in 64:
		var code := cells[offset+(local&7)+(local>>3)*16]
		if code & (7<<16):
			wet[local] = 2 if code & (1<<19) else 1
	# Separate pools can lie on opposite sides of a pane. Each needs its own
	# depth key, even if both are water and share the same terrain quadrant.
	for start_cell in 64:
		var kind := wet[start_cell]
		if not kind:
			continue
		var surface := Surface.new(anchor,kind==2)
		var queue: Array[int] = [start_cell]
		wet[start_cell] = 0
		while not queue.is_empty():
			var at: int = queue.pop_back()
			var p := Vector2i(at&7,at>>3)
			surface.add_tile(terrain,Vector2i(anchor.x,anchor.z)+p)
			for step: Vector2i in SIDES:
				var q := p+step
				if q.x<0 or q.x>=8 or q.y<0 or q.y>=8:
					continue
				var index := q.x+8*q.y
				if wet[index]==kind:
					wet[index] = 0
					queue.append(index)
		liquids.append(surface)
	return liquids


func payload(liquids: Array) -> int:
	var total := 0
	for surface: Surface in liquids:
		total += surface.points.size()*48 + surface.indices.size()*4
	return total


func install(section: Node3D, liquids: Array) -> void:
	section.set_meta(&"liquid_bytes",payload(liquids))
	var pools := []
	for surface: Surface in liquids:
		var hot := surface.hot
		var node := MeshInstance3D.new()
		node.mesh = surface.mesh()
		node.set_meta(&"liquid",true)
		node.position = surface.origin
		node.custom_aabb = node.mesh.get_aabb().grow(.06)
		# Sort from the patch centre after applying the quadrant transform.
		node.sorting_use_aabb_center = true
		const Scene = preload("res://scripts/ray_scene.gd")
		pools.append({"key":"liquid/%d" % node.get_instance_id(),"vertices":surface.points,"transform":node.transform,"bounds":node.transform*node.custom_aabb,
			"indices":surface.indices,"depth_vertices":PackedByteArray() if hot else surface.depth_vertices(),"flags":Scene.MAGMA|Scene.EMITTER if hot else 0})
		node.material_override = lava if hot else water
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		section.add_child(node)
	if not pools.is_empty():
		section.set_meta(&"water_geometry",pools)
