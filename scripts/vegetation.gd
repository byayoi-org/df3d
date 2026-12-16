extends RefCounted

const PlantMesh = preload("res://scripts/plant_mesh.gd")
const Batch = preload("res://scripts/batch.gd")
const SHRUBS := ["hazel", "willow", "bracken", "lingonberry"]
const SAPLINGS := ["young_birch", "young_alder"]
const DRY_SHRUBS := ["dry_scrub", "dry_thicket"]
const DRY_SAPLINGS := ["dry_whip", "dry_fork"]
const GRASSES := ["fescue", "bentgrass", "ryegrass"]
const HERBS := ["dock", "daisies"]
const ROCK_SITES := ["rock_moss","hanging_root","bank_reeds","dripstone"]
var material := ShaderMaterial.new()
var pebble_bounds: AABB
var footprints := {}


func initialize(meshes: Dictionary) -> void:
	pebble_bounds = meshes["pebbles"].get_aabb()
	material.shader = preload("res://shaders/vegetation.gdshader")
	# One mipmapped noise field supplies the grain for all plant surfaces.
	var noise := FastNoiseLite.new()
	noise.frequency = .14
	noise.fractal_octaves = 4
	var grain := noise.get_seamless_image(256, 256)
	grain.generate_mipmaps()
	material.set_shader_parameter("grain", ImageTexture.create_from_image(grain))
	material.set_shader_parameter("blade_mask",blade_coverage())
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
		if key in GRASSES+HERBS+["bracken","bank_reeds"]:
			footprints[key] = preload("res://scripts/ground_atlas.gd").footprint(plant)
		var shadow: bool = key in SHRUBS+SAPLINGS+DRY_SHRUBS+DRY_SAPLINGS+["bank_reeds","hanging_root"]
		meshes[key] = plant.build(key,material,preload("res://scripts/ray_scene.gd").FOLIAGE if shadow else -1)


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
		var other := cell+Vector3i(i%3-1,0,floori(i/3.)-1)
		if hash(other)<score and p.distance_squared_to(candidate(other))<.0289:
			return false
	return true


static func ground(buffers: Dictionary, bounds: AABB, p: Vector3, seed_n: int, material_name: String, slope: Vector2i, walls: int, habitat: int) -> void:
	var dry := material_name in ["GRASS_DRY", "GRASS_DEAD"]
	var faded := material_name == "GRASS_DEAD"
	var undergrowth := material_name == "PLANT"
	var patch := .5 + .25*sin(p.x*.71 + p.z*.29) + .25*sin(p.z*1.16 - p.x*.33)
	var shade := (.06 if habitat&16 else .64)+.075*int(walls!=0)
	var shore := habitat&15
	var moisture := clampf(.49*shade+.29*patch+.47*int(shore!=0)-.14*slope.y,0.,1.)
	var area := 3.2*3.2*(sqrt(2.) if slope!=Vector2i.ZERO else 1.)
	var density := .36+.27*patch+.13*moisture
	if not habitat&16 and not undergrowth:
		density *= .14 if moisture>.52 else 0.
	var height := (.84 + patch*.6) * (1.15 if material_name == "GRASS_DARK" else .97)
	if undergrowth or dry:
		density *= .53
		height *= .72 if not faded else .43
	var target := area*density
	var count := mini(16,floori(target)+int(float(seed_n&1023)/1024.<fposmod(target,1.)))
	for i in count:
		var h := absi(hash(Vector2i(seed_n, i)))
		var slot := (seed_n+7*i)&15
		var cell := Vector3i(floori(p.x)*4+slot%4,roundi(p.y),floori(p.z)*4+(slot>>2))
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
				var fitted := Batch.fit_prop(bounds,at-Vector3.UP*.03,Vector3(.12,.08,.15),h%4)
				Batch.append_instance(buffers,"pebbles",fitted.origin,fitted.basis,0,0,1.,0)
				continue
		var edge := .5
		var bank := 1.
		for j in 4:
			if shore&(1<<j):
				bank = minf(bank,.5-offset.dot(Vector3.BACK.rotated(Vector3.UP,j*PI*.5)))
			if walls & (1<<j):
				edge = minf(edge,.5-offset.dot(Vector3.BACK.rotated(Vector3.UP,j*PI*.5)))
		if edge<.07 or bank<.095:
			continue
		var key: String = GRASSES[h % 2] if faded or h % 5 else "ryegrass"
		if not dry and h % 7 == 0:
			key = "daisies" if h % 35 == 0 else "dock"
		if not dry and bank<.21 and h%3==0:
			key = "bank_reeds"
		elif not dry and shade>.45 and moisture>.36 and h%5==0:
			key = "bracken"
		var spread := 1.01 + .34*((h >> 5) & 255)/255.0
		var size := Vector3(spread, height*(.79 + .41*((h >> 13) & 255)/255.0), spread)
		var light := (.85 + .23*((h >> 21) & 255)/255.0)*lerpf(.65,1,smoothstep(.06,.26,edge))
		var straw := (100 if faded else 48 + h % 44) if dry else 0
		var basis := Basis(Vector3.UP,(h&1023)/256.0*PI/2.).scaled_local(size)
		Batch.append_instance(buffers,key,at,basis,straw,clampi(h%61+roundi(40.*(1.-moisture)),0,100),light*(1.-shade*.15),2)


# A wall and its neighbour share a single directed contact. Seed in world
# coordinates so approaching the same shore through another page keeps it.
func rock_site(map, batch, at: Vector3i, free: int) -> int:
	var added := 0
	if map.building_tiles.has(at):
		return added
	var h := absi(hash([map.brushes.world_seed,at]))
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
				added += 1
			var roof := adj+Vector3i.BACK
			if added<free and map.known(roof) and not map.building_tiles.has(roof) and map.has_floor_slab(roof.x,roof.y,roof.z):
				var top: Array = map.tile_info(roof.x,roof.y,roof.z)
				if top[1] in ["STONE","MINERAL","FEATURE","SOIL","ROOT"] and not (code&(1<<20) or wet>=4):
					var key := "hanging_root" if top[1] in ["SOIL","ROOT"] else "dripstone"
					batch.put(key,p+axis*.064+Vector3.UP*(1.-map.SLAB_DEPTH+.02),Vector3.ONE*extent,0,h%59,.89,1,side)
					added += 1
			return added
		if wet and code&(1<<20):
			var cell := Vector3i(at.x*4+clampi(2+d.x*2,0,3),at.z,at.y*4+clampi(2+d.y*2,0,3))
			var p := candidate(cell)
			if spaced(cell,p):
				batch.put("bank_reeds",p,Vector3.ONE*extent,0,h%91,.95,0,side)
				added += 1
			return added
	return added


# Integrate the cutout over each mip footprint. Choose the threshold
# quantile independently per level to keep the same covered area.
func blade_coverage() -> Texture2D:
	var width := 64
	var pixels := Image.create_empty(width,width,false,Image.FORMAT_R8)
	var covered := 0
	for y in width:
		for x in width:
			var t := (y+.5)/width
			var edge := .97-.11*t+.04*sin(38.*t)
			var value := smoothstep(-.06,.06,edge-absf((x+.5)*2./width-1.))
			covered += int(value>=.5)
			pixels.set_pixel(x,y,Color(value,0.,0.))
	pixels.generate_mipmaps()
	var data := pixels.get_data()
	for i in range(1,pixels.get_mipmap_count()+1):
		var n := width>>i
		var start := pixels.get_mipmap_offset(i)
		var histogram := data.slice(start,start+n*n)
		histogram.sort()
		var threshold := maxi(1,histogram[mini(n*n-1,roundi(n*n*(1.-float(covered)/(width*width))))])
		for j in range(start,start+n*n):
			data[j] = clampi(128+data[j]-threshold,0,255)
	return ImageTexture.create_from_image(Image.create_from_data(width,width,true,Image.FORMAT_R8,data))
