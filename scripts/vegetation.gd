extends RefCounted

const PlantMesh = preload("res://scripts/plant_mesh.gd")
const SHRUBS := ["hazel", "willow", "bracken", "lingonberry"]
const SAPLINGS := ["young_birch", "young_alder"]
const DRY_SHRUBS := ["dry_scrub", "dry_thicket"]
const DRY_SAPLINGS := ["dry_whip", "dry_fork"]
const GRASSES := ["fescue", "bentgrass", "ryegrass"]
const HERBS := ["dock", "daisies"]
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
	for key in SHRUBS + SAPLINGS + DRY_SHRUBS + DRY_SAPLINGS + GRASSES + HERBS:
		var plant := PlantMesh.new(key)
		if key in GRASSES:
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
	var phase := (seed_n & 1023) * TAU/1024.0
	for i in count:
		var h := absi(hash(Vector2i(seed_n, i)))
		var angle := phase + i*PlantMesh.GOLDEN_ANGLE
		var radius := .45 * sqrt((i + .26) / count)
		var at := p + Vector3(cos(angle), 0, sin(angle))*radius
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
