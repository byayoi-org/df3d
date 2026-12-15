extends RefCounted

const PlantMesh = preload("res://scripts/plant_mesh.gd")
const SHRUBS := ["hazel", "willow", "bracken", "lingonberry"]
const SAPLINGS := ["young_birch", "young_alder"]
const DRY_SHRUBS := ["dry_scrub", "dry_thicket"]
const DRY_SAPLINGS := ["dry_whip", "dry_fork"]
const GRASSES := ["fescue", "bentgrass", "ryegrass"]
const HERBS := ["dock", "daisies"]
const ROCK_SITES := ["rock_moss","hanging_root","bank_reeds","dripstone"]
var material := ShaderMaterial.new()


func initialize(meshes: Dictionary) -> void:
	material.shader = preload("res://shaders/vegetation.gdshader")
	# One mipmapped noise field supplies the grain for all plant surfaces.
	var noise := FastNoiseLite.new()
	noise.frequency = .14
	noise.fractal_octaves = 4
	var grain := noise.get_seamless_image(256, 256)
	grain.generate_mipmaps()
	material.set_shader_parameter("grain", ImageTexture.create_from_image(grain))
	for key in SHRUBS + SAPLINGS + DRY_SHRUBS + DRY_SAPLINGS + GRASSES + HERBS + ROCK_SITES:
		var plant := PlantMesh.new(key)
		if key in ROCK_SITES:
			plant.rock_cluster(key)
		elif key in GRASSES:
			plant.tuft(key == "ryegrass", key == "fescue")
		elif key in HERBS:
			plant.rosette(key == "daisies")
		elif key == "bracken":
			plant.fern()
		elif key in SAPLINGS or key in DRY_SAPLINGS:
			plant.sapling(-1.0 if key in ["young_birch", "dry_whip"] else 1.0, key in DRY_SAPLINGS)
		else:
			plant.bush(key in ["willow", "dry_thicket"], key in DRY_SHRUBS, key == "lingonberry")
		meshes[key] = plant.build(key, material)


# The batch's four custom floats encode drying, warmth and brightness for
# plants. Rotation is measured in quarter turns and need not be an integer.
func woody(batch, p: Vector3, seed_n: int, sapling: bool, dead: bool) -> void:
	var choices := SAPLINGS if sapling else SHRUBS
	if dead:
		choices = DRY_SAPLINGS if sapling else DRY_SHRUBS
	var key: String = choices[seed_n % choices.size()]
	var height := .67 + .28 * ((seed_n >> 4) & 255) / 255.0
	var breadth := height * (.96 + .34 * ((seed_n >> 12) & 255) / 255.0)
	if not sapling:
		breadth *= 1.18
		height *= 1.09
	if dead:
		height *= .55
		breadth *= .67
	var turn := ((seed_n >> 20) & 1023) / 256.0
	var shift := Vector3(cos(turn*TAU), 0, sin(turn*TAU)) * (.04 + .1*(seed_n % 11)/10.0)
	batch.put(key, p+shift, Vector3(breadth,height,breadth), 0, (seed_n >> 5) % 101,
			.91 + (seed_n % 21)*.01, 0, turn)


# Stagger several small root clusters across the tile, with taller and
# shorter patches extending across block boundaries. No mutable RNG state.
# Candidate positions and priorities do not depend on the current LOD.
# A 4x4 lattice needs just the eight neighbours, even across DF pages.
static func candidate(cell: Vector3i) -> Vector3:
	var h := absi(hash(cell))
	return Vector3((cell.x+.09+.82*(h&255)/255.)*.25,cell.y,(cell.z+.09+.82*((h>>8)&255)/255.)*.25)


static func spaced(cell: Vector3i, p: Vector3) -> bool:
	var score := hash(cell)
	for i in 9:
		if i==4:
			continue
		var other := cell+Vector3i(i%3-1,0,i/3-1)
		if hash(other)<score and p.distance_squared_to(candidate(other))<.0289:
			return false
	return true


func ground(batch, p: Vector3, seed_n: int, material_name: String, slope: Vector2i, walls: int) -> void:
	var dry := material_name in ["GRASS_DRY", "GRASS_DEAD"]
	var faded := material_name == "GRASS_DEAD"
	var undergrowth := material_name == "PLANT"
	var patch := .5 + .25*sin(p.x*.71 + p.z*.29) + .25*sin(p.z*1.16 - p.x*.33)
	var count := 4 + int(patch*3) + (seed_n % 2)
	var height := (.84 + patch*.6) * (1.15 if material_name == "GRASS_DARK" else .97)
	if undergrowth or dry:
		count = 2 + seed_n % 3
		height *= .72 if not faded else .43
	for i in count:
		var h := absi(hash(Vector2i(seed_n, i)))
		var slot := (seed_n+7*i)&15
		var cell := Vector3i(floori(p.x)*4+slot%4,roundi(p.y),floori(p.z)*4+slot/4)
		var at := candidate(cell)
		if not spaced(cell,at) or (walls and (at-p).length_squared()<.085):
			continue
		var offset := at-p
		if slope != Vector2i.ZERO:
			var rise := .5+offset.dot(Vector3(slope.x,0,slope.y))
			if rise>.8:
				continue
			at.y += rise-.035
			if rise<.26 and h%4==0:
				batch.prop("pebbles",at-Vector3.UP*.03,Vector3(.12,.08,.15),h%4)
				continue
		var edge := .5
		for j in 4:
			if walls & (1<<j):
				edge = minf(edge,.5-offset.dot(Vector3.BACK.rotated(Vector3.UP,j*PI*.5)))
		if edge<.07:
			continue
		var key: String = GRASSES[h % 2] if faded or h % 5 else "ryegrass"
		if not dry and h % 7 == 0:
			key = "daisies" if h % 35 == 0 else "dock"
		var spread := 1.01 + .34*((h >> 5) & 255)/255.0
		var size := Vector3(spread, height*(.79 + .41*((h >> 13) & 255)/255.0), spread)
		var light := (.85 + .23*((h >> 21) & 255)/255.0)*lerpf(.65,1,smoothstep(.06,.26,edge))
		var straw := (100 if faded else 48 + h % 44) if dry else 0
		batch.put(key, at, size, straw, h % 101, light, 0, (h & 1023)/256.0)


# A wall and its neighbour share a single directed contact. Seed in world
# coordinates so approaching the same shore through another page keeps it.
func rock_site(map, batch, at: Vector3i) -> void:
	if map.building_tiles.has(at):
		return
	var h := absi(hash(at))
	var wall: bool = map.tile_info(at.x,at.y,at.z)[0]=="WALL"
	var center := Vector3(at.x+.5,at.z,at.y+.5)
	for j in 4:
		var side := (j+h)&3
		var d: Vector2i = map.CARDINAL[side]
		var normal := Vector3i(d.x,d.y,0)
		var adj := at+normal
		if not map.known(adj) or map.building_tiles.has(adj):
			continue
		var code: int = map.get_cell(adj.x,adj.y,adj.z)
		var wet := (code>>16)&7
		if code&(1<<19) or map.tile_info(adj.x,adj.y,adj.z)[0] not in ["EMPTY","FLOOR","PEBBLES","BOULDER"]:
			continue
		var axis := Vector3(d.x,0,d.y)
		var extent := .75+float((h>>17)&127)*.004
		var tangent := axis.cross(Vector3.UP)
		var shift := tangent*(float((h>>9)&255)/255.-.5)*.62
		if wall:
			if map.engravings.on_wall(at,normal):
				continue
			var p := center+axis*.515+shift
			var height: float = wet*map.water.DEPTH_STEP if wet else .08+float((h>>12)%31)*.01
			if height<.62 and (wet or code&(1<<21)):
				batch.put("rock_moss",p+Vector3.UP*height,Vector3.ONE*extent,0,h%67,.86,1,side)
			var roof := adj+Vector3i.BACK
			if map.known(roof) and not map.building_tiles.has(roof) and map.has_floor_slab(roof.x,roof.y,roof.z):
				var top: Array = map.tile_info(roof.x,roof.y,roof.z)
				if top[1] in ["STONE","MINERAL","FEATURE","SOIL","ROOT"] and not (code&(1<<20) or wet>=4):
					var key := "hanging_root" if top[1] in ["SOIL","ROOT"] else "dripstone"
					batch.put(key,p+axis*.064+Vector3.UP*(1.-map.SLAB_DEPTH+.02),Vector3.ONE*extent,0,h%59,.89,1,side)
			return
		if wet and code&(1<<20):
			var cell := Vector3i(at.x*4+clampi(2+d.x*2,0,3),at.z,at.y*4+clampi(2+d.y*2,0,3))
			var p := candidate(cell)
			if spaced(cell,p):
				batch.put("bank_reeds",p,Vector3.ONE*extent,0,h%91,.95,0,side)
			return
