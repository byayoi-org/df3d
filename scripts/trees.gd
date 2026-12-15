extends RefCounted

const Crown = preload("res://scripts/tree_crown.gd")
const BARK = preload("res://scripts/brushes.gd").Mat.BARK
const CAP_WALL := 12
const CAP_RAMP := 13
const CAP_FLOOR := 14
# Species names and positions come from DF. Colours, relative diameters and
# the smaller structures inside a single DF tile are artistic approximations.
# Label, bark/stipe pigment, diameter %, crown mesh, optional cap pigment.
const SPECIES := {
	"": ["", "785f46", 100, "leaves"],
	"OAK": ["橡树", "64513d", 119, "leaves"],
	"ASH": ["白蜡树", "968573", 99, "leaves"],
	"ALDER": ["桤木", "715949", 93, "leaves"],
	"BIRCH": ["桦树", "ddd3c1", 81, "leaves"],
	"MAPLE": ["枫树", "8c7157", 101, "leaves"],
	"WALNUT": ["胡桃树", "594138", 108, "leaves"],
	"CHESTNUT": ["栗树", "614a39", 114, "leaves"],
	"APPLE": ["苹果树", "795041", 91, "orchard"],
	"PEAR": ["梨树", "948269", 98, "leaves"],
	"SAND_PEAR": ["砂梨树", "88684c", 92, "leaves"],
	"CHERRY": ["樱桃树", "854e40", 88, "orchard"],
	"APRICOT": ["杏树", "785343", 86, "orchard"],
	"PEACH": ["桃树", "76534b", 83, "orchard"],
	"PLUM": ["李树", "593f36", 87, "orchard"],
	"PERSIMMON": ["柿树", "50453a", 99, "orchard"],
	"ALMOND": ["扁桃树", "816454", 94, "orchard"],
	"PECAN": ["碧根果树", "796c5c", 110, "leaves"],
	"HAZEL": ["榛树", "91755c", 82, "roundleaf"],
	"BAYBERRY": ["杨梅树", "655048", 86, "roundleaf"],
	"PINE": ["松树", "925133", 90, "needles"],
	"CEDAR": ["雪松", "6e4232", 112, "needles"],
	"LARCH": ["落叶松", "80583c", 89, "needles"],
	"WILLOW": ["柳树", "655a3f", 109, "catkins"],
	"GINKGO": ["银杏", "98836a", 104, "fans"],
	"FEATHER": ["羽木", "ded3b6", 78, "plumes"],
	"HIGHWOOD": ["高木", "68402f", 124, "leaves"],
	"GLUMPRONG": ["暗枝木", "472d52", 93, "thorns"],
	"PALM": ["棕榈", "a17d52", 83, "fronds"],
	"DATE_PALM": ["海枣", "997050", 86, "fronds"],
	"BANANA": ["香蕉树", "919052", 92, "fronds"],
	"ABACA": ["蕉麻", "9eab56", 80, "fronds"],
	"PAPAYA": ["番木瓜树", "99967b", 76, "fronds"],
	"CARAMBOLA": ["杨桃树", "8e7051", 89, "orchard"],
	"CASHEW": ["腰果树", "805142", 101, "roundleaf"],
	"COFFEE": ["咖啡树", "725a42", 74, "citrus"],
	"TEA": ["茶树", "84725d", 78, "citrus"],
	"DURIAN": ["榴莲树", "655344", 118, "leaves"],
	"GUAVA": ["番石榴树", "ab8260", 82, "roundleaf"],
	"PARADISE_NUT": ["天堂坚果树", "6e5036", 121, "leaves"],
	"RAMBUTAN": ["红毛丹树", "733e32", 103, "leaves"],
	"AVOCADO": ["牛油果树", "5f503b", 96, "roundleaf"],
	"LIME": ["青柠树", "746041", 87, "citrus"],
	"POMELO": ["柚树", "736349", 97, "citrus"],
	"CITRON": ["香橼树", "947245", 84, "citrus"],
	"ORANGE": ["橘树", "71583a", 93, "citrus"],
	"BITTER_ORANGE": ["苦橙树", "86745a", 85, "citrus"],
	"FINGER_LIME": ["指橙树", "6b5737", 79, "citrus"],
	"ROUND_LIME": ["圆青柠树", "82704c", 88, "citrus"],
	"DESERT_LIME": ["沙漠青柠树", "997c54", 81, "citrus"],
	"KUMQUAT": ["金橘树", "786240", 76, "citrus"],
	"CUSTARD_APPLE": ["番荔枝树", "8b7757", 89, "roundleaf"],
	"LYCHEE": ["荔枝树", "88574c", 105, "leaves"],
	"MACADAMIA": ["澳洲坚果树", "85644c", 102, "leaves"],
	"OLIVE": ["橄榄树", "9a9482", 112, "leaves"],
	"POMEGRANATE": ["石榴树", "755539", 81, "orchard"],
	"CANDLENUT": ["石栗树", "796c5e", 113, "roundleaf"],
	"MANGO": ["芒果树", "765745", 111, "leaves"],
	"RUBBER": ["橡胶树", "9f9281", 100, "roundleaf"],
	"CACAO": ["可可树", "685444", 84, "roundleaf"],
	"MANGROVE": ["红树", "6a4b39", 110, "leaves"],
	"ACACIA": ["金合欢", "86563e", 98, "leaves"],
	"KAPOK": ["木棉", "91836c", 116, "leaves"],
	"MAHOGANY": ["桃花心木", "69382c", 115, "leaves"],
	"SAGUARO": ["巨柱仙人掌", "56814c", 112, ""],
	"BLOOD_THORN": ["血棘", "992433", 84, "thorns"],
	"FUNGIWOOD": ["菌木", "edbd51", 116, "shelves", "d98b2d"],
	"SPORE_TREE": ["孢子树", "69bcaf", 95, "spores", "358d93"],
	"TUNNEL_TUBE": ["隧道管木", "af6db6", 110, "tubes", "8b428e"],
	"TOWER_CAP": ["塔帽菇", "e8ddc5", 96, "", "ca9860"],
	"BLACK_CAP": ["黑帽菇", "857586", 105, "", "392f42"],
	"NETHER_CAP": ["冥帽菇", "8385c4", 93, "", "44398e"],
	"GOBLIN_CAP": ["哥布林帽菇", "f1ab85", 87, "", "d63026"],
	"_SNAG": ["", "847667", 88, ""],
	"_DRY": ["", "968579", 95, "", "79685b"]
}
var tokens := PackedStringArray()
var slots := {}
var profiles := []
var palette := PackedVector4Array()


func _init() -> void:
	var next_cap := SPECIES.size()
	palette.resize(128)
	for token in SPECIES:
		var row: Array = SPECIES[token]
		var index := profiles.size()
		var fungus := row.size() > 4
		slots[token] = index
		var color := Color(row[1])
		palette[index] = Vector4(color.r, color.g, color.b, 2 if fungus else 1)
		var cap_slot := 0
		if fungus:
			cap_slot = next_cap
			next_cap += 1
			color = Color(row[4])
			palette[cap_slot] = Vector4(color.r, color.g, color.b, 3)
		profiles.append({"slot":index, "diameter":row[2], "crown":row[3], "fungus":fungus,
				"cap":cap_slot, "warm":absi(hash(token)) % 101 if token else 50})


func initialize(brushes, surface, foliage: ShaderMaterial) -> void:
	var trunk := CylinderMesh.new()
	trunk.top_radius = .42
	trunk.bottom_radius = .54
	trunk.height = 1.0
	trunk.radial_segments = 8
	trunk.rings = 0
	trunk.material = brushes.shader
	brushes.meshes.far_stem = trunk
	# These shoots are thinner than a density sample. Keep a shared, bent
	# mesh between the last solid limb and each successive crown joint.
	var twig := Crown.new("shoot")
	twig.sprig(Vector3.ZERO, Vector3.UP, Color.WHITE, .044, .018)
	brushes.meshes.shoot = twig.build("shoot", brushes.shader)
	var cap := SphereMesh.new()
	cap.radial_segments = 10
	cap.rings = 5
	cap.material = brushes.shader
	brushes.meshes.far_cap = cap
	for material: ShaderMaterial in [brushes.shader, surface.material]:
		material.set_shader_parameter("tree_paint", palette)
		material.set_shader_parameter("tree_grain", foliage.get_shader_parameter("grain"))
	for key in ["shelves", "spores", "tubes", "thorns", "needles", "catkins", "fans", "plumes",
			"fronds", "roundleaf", "citrus", "orchard"]:
		var crown := Crown.new(key)
		crown.grow(key)
		brushes.meshes[key] = crown.build(key, foliage)
		if key not in ["shelves", "spores", "tubes"]:
			crown.shrink_to_sapling(key)
			brushes.meshes["young_" + key] = crown.build("young_" + key, foliage)
	for token in SPECIES:
		if SPECIES[token].size() <= 4:
			continue
		var key: String = "bud_" + token
		var bud := Crown.new(key)
		bud.bud(SPECIES[token][3], Color(SPECIES[token][1]), Color(SPECIES[token][4]))
		brushes.meshes[key] = bud.build(key, foliage)


# Bits 22..31 of D are an offset into J for tree cells. The original
# geological values 0..15 on older recordings never select a species.
static func species_index(code: int) -> int:
	return ((code >> 22) & 1023) - 16


func species(code: int) -> String:
	var i := species_index(code)
	return tokens[i] if i >= 0 and i < tokens.size() else ""


func profile(code: int, dead: bool, cap := false) -> Dictionary:
	var index: int = slots.get(species(code), 0)
	if cap and not profiles[index].fungus:
		index = slots.TOWER_CAP
	if dead:
		index = slots._DRY if profiles[index].fungus else slots._SNAG
	return profiles[index]


func label(code: int) -> String:
	var token := species(code)
	return SPECIES[token][0] if SPECIES.has(token) else token.replace("_", " ").to_lower()


static func pack(form: int, style: Dictionary, seed_n: int) -> int:
	var width: int = style.diameter | (128 if style.fungus else 0)
	return form | (style.slot << 8) | (width << 16) | ((seed_n & 15) << 28)


func cap_tile(terrain, x: int, y: int, z: int, shape: String, code: int, dead: bool) -> int:
	var style := profile(code, dead, true)
	var form := CAP_WALL if shape == "WALL" else (CAP_RAMP if shape == "RAMP" else CAP_FLOOR)
	var above: Array = terrain.tree_neighbor(x, y, z + 1, code)
	if above[1] == "MUSHROOM" and above[0] != "FLOOR":
		form |= terrain.UP
	if terrain.tree_neighbor(x, y, z - 1, code)[1] == "MUSHROOM":
		form |= terrain.DOWN
	var sides := 0
	var crowded := false
	for i in 4:
		var d: Vector2i = terrain.CARDINAL[i]
		var other: Array = terrain.tree_neighbor(x + d.x, y + d.y, z, code)
		if other[1] == "MUSHROOM":
			sides |= 1 << i
			if other[0] == "WALL":
				sides |= 16 << i
		elif not other[0] and terrain.tile_info(x + d.x, y + d.y, z)[1] == "MUSHROOM":
			crowded = true
	return form | (style.cap << 8) | (int(crowded) << 16) | (sides << 24)


static func segment(batch, start: Vector3, end: Vector3, width: float, slot: int) -> void:
	var delta := end - start
	var basis := Basis(Quaternion(Vector3.UP, delta.normalized()))
	var scale := Vector3(width, delta.length() + .32 * width, width)
	batch.put_basis("far_stem", (start + end) * .5, basis.scaled_local(scale), BARK, -1, 1, slot)


static func shoot(batch, start: Vector3, end: Vector3, girth: float, style: Dictionary, seed_n: int) -> void:
	var delta := end - start
	var width: float = girth * style.diameter * .01
	var basis := Basis(Quaternion(Vector3.UP, delta.normalized())) * Basis(Vector3.UP, seed_n % 31)
	batch.put_basis("shoot", start, basis.scaled_local(Vector3(width, delta.length(), width)),
			BARK, -1, 1, style.slot)


func crown(batch, p: Vector3, shape: String, style: Dictionary, seed_n: int, distant: bool, overlay: bool) -> void:
	var key: String = style.crown
	if not key:
		return
	var spray := shape in ["BRANCH", "TWIG"]
	var turn := ((seed_n >> 4) & 255) / 64.0
	var variation := (seed_n % 101) / 100.0
	var shade := .91 + variation * .18
	var width := (1.02 if shape == "BRANCH" else 1.16) + variation * .22
	if key == "leaves":
		if spray:
			var warm: int = style.warm
			var scale := Vector3(width, .76 + .004 * warm, width)
			batch.put("far_leaves" if distant else "leaves", p, scale, warm, 0, shade, 1, turn)
			batch.put("far_leaf_stems" if distant else "leaf_stems", p, scale, BARK, -1, 1, style.slot, turn)
		return
	# Procedural crowns have their own mesh LODs. The persistent base
	# section owns them at both distances, never the fine overlay as well.
	if overlay:
		return
	if not spray:
		if key not in ["shelves", "thorns", "tubes", "spores"] or shape not in ["WALL", "RAMP"]:
			return
		width = .52 + .21 * variation
		if key == "tubes" and shape != "RAMP":
			return
	elif style.fungus:
		width *= .69 + .22 * ((seed_n >> 16) & 255) / 255.0
	var scale := Vector3(width, width if style.fungus else .94, width)
	# vegetation.gdshader uses -1 for swaying crowns, +1 for rigid fungi
	# and 0 for ground vegetation, which keeps the local tile's skylight.
	batch.put(key, p, scale, 0, (style.warm + seed_n % 101) >> 1, shade, 1 if style.fungus else -1, turn)


func sapling(batch, p: Vector3, code: int, seed_n: int, dead: bool) -> bool:
	var style := profile(code, dead)
	if not style.fungus and (dead or style.crown in ["", "leaves"]):
		return false
	var size := (.58 + .004 * (seed_n % 101)) * (.64 if dead else 1.0)
	var key: String = "bud_" + ("_DRY" if dead else species(code)) if style.fungus else "young_" + style.crown
	batch.put(key, p, Vector3.ONE * size, 0, 50, 1, 1 if style.fungus else -1, (seed_n & 1023) / 256.0)
	return true
