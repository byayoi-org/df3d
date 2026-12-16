extends RefCounted

# Per-fortress table. The same entry drives the inspector, voxel brushes,
# imported props and the primary parts of procedural furniture.
const M = preload("res://scripts/brushes.gd").Mat
enum Family { OTHER, WOOD, METAL, GEM, CLOTH, LEATHER, SAND, SOIL, ORE, STONE,
	GLASSY_ROCK, MARBLE, CLAY, GRANITE, BEDDED }

# DF's solid-state colours include absolute black, white and several identical
# greys. Keep readable darks, distinguish the common rocks and give timber
# its cut colour. Other raws (including modded ones) use their own RGB.
const SWATCHES := {
	"OBSIDIAN":["黑曜石","393846"], "JET":["煤玉","24353a"], "GABBRO":["辉长岩","505560"],
	"GRANITE":["花岗岩","b68e84"], "DIORITE":["闪长岩","989fa7"], "BASALT":["玄武岩","454849"],
	"ANDESITE":["安山岩","747080"], "RHYOLITE":["流纹岩","b87e6b"], "DACITE":["英安岩","958981"],
	"LIMESTONE":["石灰岩","d7c8a5"], "DOLOMITE":["白云岩","dfa998"], "MARBLE":["大理石","ede8db"],
	"CHALK":["白垩","e6dcbe"], "QUARTZITE":["石英岩","dac6cb"], "SANDSTONE":["砂岩","c58c56"],
	"CLAYSTONE":["黏土岩","998273"], "SHALE":["页岩","685048"], "MUDSTONE":["泥岩","827063"], "SILTSTONE":["粉砂岩","b48965"],
	"PHYLLITE":["千枚岩","637b71"], "SLATE":["板岩","4e6076"], "GNEISS":["片麻岩","948679"],
	"SCHIST":["片岩","687a8a"], "CHERT":["燧石","95765c"], "TALC":["滑石","bdd0bb"],
	"BAUXITE":["铝土矿","b54730"], "MALACHITE":["孔雀石","2caa84"], "HEMATITE":["赤铁矿","863b31"],
	"MAGNETITE":["磁铁矿","3f4955"], "GALENA":["方铅矿","72758c"], "LIMONITE":["褐铁矿","bc8337"],
	"TETRAHEDRITE":["黝铜矿","5a7075"], "COBALTITE":["辉砷钴矿","506493"], "PYRITE":["黄铁矿","d6b15e"],
	"SPHALERITE":["闪锌矿","845562"], "GARNIERITE":["硅镁镍矿","82ac85"], "CASSITERITE":["锡石","885838"],
	"MICROCLINE":["微斜长石","62c6cb"], "ORTHOCLASE":["正长石","d2a38f"], "MICA":["云母","9b9282"],
	"OLIVINE":["橄榄石","93a94d"], "GYPSUM":["石膏","f0dfbd"], "KAOLINITE":["高岭石","e6d7bd"],
	"COAL_BITUMINOUS":["烟煤","383739"], "LIGNITE":["褐煤","4e3e35"], "CINNABAR":["朱砂","d7372e"],
	"IRON":["铁","858583"], "STEEL":["钢","b6cbe0"], "PIG_IRON":["生铁","686771"],
	"COPPER":["铜","ce7547"], "BRONZE":["青铜","b08a44"], "BISMUTH_BRONZE":["铋青铜","bd895e"],
	"GOLD":["金","efb73c"], "SILVER":["银","e2e6e9"], "ZINC":["锌","acb6bd"], "TIN":["锡","bcbaa5"],
	"SANDY_LOAM":["砂壤土","b58953"], "LOAM":["壤土","805335"], "SILT_LOAM":["粉壤土","a98059"],
	"CLAY_LOAM":["黏壤土","865136"], "SANDY_CLAY_LOAM":["砂质黏壤土","a96845"],
	"SILTY_CLAY_LOAM":["粉质黏壤土","835d4b"], "SANDY_CLAY":["砂质黏土","bf7448"],
	"SILTY_CLAY":["粉质黏土","994e36"], "SILT":["粉土","957561"], "CLAY":["黏土","ae5941"],
	"FIRE_CLAY":["耐火黏土","a4442e"], "PEAT":["泥炭","513821"], "SAND_RED":["红砂","cc7044"],
	"SAND_YELLOW":["黄砂","e0b463"], "SAND_WHITE":["白砂","efdfbd"], "SAND_BLACK":["黑砂","4c4947"],
	"SAND_TAN":["棕砂","be905c"], "PINE":["松木","ce9251"], "GINKGO":["银杏木","edd08a"],
	"WILLOW":["柳木","a77753"], "FEATHER":["羽木","f0e2bd"], "OAK":["橡木","986239"],
	"PEAR":["梨木","bd7860"], "APPLE":["苹果木","a34f32"], "BIRCH":["桦木","e1c69d"],
	"CEDAR":["雪松木","aa583f"], "MAPLE":["枫木","d09665"], "WALNUT":["胡桃木","603d2b"],
	"TUNNEL_TUBE":["隧道管木","895198"], "BLACK_CAP":["黑帽菇木","373031"],
	"NETHER_CAP":["冥帽菇木","50396a"], "GOBLIN_CAP":["哥布林帽菇木","bc382d"],
	"FUNGIWOOD":["菌木","d4ab37"], "BLOOD_THORN":["血棘木","9b2f38"], "HIGHWOOD":["高木","744429"],
	"RUBY":["红宝石","cb3146"], "SAPPHIRE":["蓝宝石","3a53c1"], "LAPIS_LAZULI":["青金石","344a9b"],
	"CAT_S_EYE":["猫眼石","91a658"], "GLASS_GREEN":["绿玻璃","609e80"], "GLASS_CLEAR":["透明玻璃","c1e3e2"]
}
const PRODUCTS := {"SILK":"丝", "THREAD":"纤维", "LEATHER":"皮革", "HAIR":"毛", "SEED":"种子", "COAL":"煤"}
const SOURCES := {"SPIDER_CAVE":"洞穴蜘蛛", "SPIDER_CAVE_GIANT":"巨型洞穴蜘蛛", "GRASS_TAIL_PIG":"猪尾草",
	"REED_ROPE":"绳苇", "SHEEP":"绵羊", "ALPACA":"羊驼", "LLAMA":"美洲驼", "COW":"牛", "HORSE":"马"}
var entries := {}
var calibrated := true
var revision := 0
var bound := []
var image := Image.create_empty(64, 128, false, Image.FORMAT_RGBA8)
var texture: ImageTexture


func bind(shaders: Array) -> void:
	bound = shaders
	texture = ImageTexture.create_from_image(image)
	for shader: ShaderMaterial in shaders:
		shader.set_shader_parameter("df_palette", texture)
		shader.set_shader_parameter("df_palette_enabled", true)
		shader.set_shader_parameter("calibrated_stone", calibrated)


func set_calibrated(enabled: bool) -> void:
	if enabled == calibrated:
		return
	calibrated = enabled
	for shader: ShaderMaterial in bound:
		shader.set_shader_parameter("calibrated_stone", enabled)
	# CPU bounce and the pigment atlas must change in the same update.
	for id in entries:
		var row: Dictionary = entries[id]
		var fresh := resolve(id, row.raw_family, row.rgb, row.token, row.source, enabled)
		row.merge(fresh, true)
		paint(row)
	if texture:
		texture.update(image)
	revision += 1


# Lower half of the palette holds linear roughness, metallic fraction
# and the joinery texture layer for both raster and ray hits.
const ROUGH := [.76,.61,.32,.18,.88,.52,.91,.91,.46,.76,.24,.36,.91,.76,.76]
const LAYER := [25,23,28,25,26,27,25,25,25,25,25,25,25,25,25]


static func metal(family: int) -> float:
	return .81 if family==Family.METAL else (.24 if family==Family.ORE else 0.)


static func diffuse(row: Dictionary, craft := 0) -> Vector3:
	var rgb: Color = row.color
	return Vector3(pow(rgb.r,2.2),pow(rgb.g,2.2),pow(rgb.b,2.2))*(1.-metal(row.family))*(1.-.16*((craft>>3)/3.))


func paint(row: Dictionary) -> void:
	image.set_pixel(row.id & 63, row.id >> 6, Color(row.color, row.family / 255.0))
	image.set_pixel(row.id & 63, 64+(row.id >> 6),Color(ROUGH[row.family],metal(row.family),LAYER[row.family]/255.))


func clear() -> void:
	entries.clear()
	image.fill(Color.TRANSPARENT)
	if texture:
		texture.update(image)


static func decode(data: PackedByteArray) -> Array:
	var rows := []
	var off := 0
	while off + 15 <= data.size():
		var id := data.decode_u16(off)
		var token_end := off + 14 + data[off + 13]
		if token_end >= data.size():
			break
		var end := token_end + 1 + data[token_end]
		if end > data.size() or id == 0 or id >= 4096:
			break
		var token := data.slice(off + 14, token_end).get_string_from_ascii()
		var source := data.slice(token_end + 1, end).get_string_from_ascii()
		var row := resolve(id, data[off + 12], data.decode_s32(off + 8), token, source)
		row.type = data.decode_s16(off + 2)
		row.index = data.decode_s32(off + 4)
		rows.append(row)
		off = end
	return rows


func receive(rows: Array) -> void:
	var pairs := PackedByteArray()
	for row: Dictionary in rows:
		var id: int = row.id
		if not calibrated:
			row = row.duplicate()
			row.merge(resolve(id,row.raw_family,row.rgb,row.token,row.source,false),true)
		entries[id] = row
		pairs.append_array(PackedByteArray([id&255,id>>8,row.natural.x,row.natural.y]))
		paint(row)
		revision += 1
	preload("res://scripts/scene_compiler.gd").submit(&"pigments",pairs)
	if texture:
		texture.update(image)


static func resolve(id: int, family: int, rgb: int, token: String, source: String, calibrate := true) -> Dictionary:
	var raw_family := family
	var key := source if source and (not token or family == Family.WOOD) else token
	var label := key
	var color := Color.hex((rgb << 8) | 255) if rgb >= 0 else Color("#a89b87")
	var known := SWATCHES.has(key) and (calibrate or key != "CLAYSTONE")
	if known:
		label = SWATCHES[key][0]
		color = Color(SWATCHES[key][1])
	else:
		if token and family != Family.WOOD:
			label = str(SOURCES.get(source, source)) + (" · " if source else "") + str(PRODUCTS.get(token, token))
		elif family == Family.WOOD:
			label += "木"
		color = color.lerp(Color("#87766b"), .24)
		if family == Family.WOOD:
			color = color.lerp(Color("#965831"), .27)
		# Many raws share a descriptor (grey wool, brown hide, white gems).
		# Offset only the value and warmth, consistently across the whole map.
		var seed_bits := (source + "/" + token).hash()
		var warmth := ((seed_bits & 255) / 255.0 - .5) * .13
		var light := (((seed_bits >> 8) & 255) / 255.0 - .5) * .22
		color = (color * Color(1.0+light+warmth, 1.0+light, 1.0+light-warmth)).clamp()
	match key:
		"OBSIDIAN", "JET": family = Family.GLASSY_ROCK
		"MARBLE", "ALABASTER", "QUARTZITE": family = Family.MARBLE
		"GRANITE", "DIORITE", "GABBRO", "ANDESITE": family = Family.GRANITE
		"SHALE", "SLATE", "SILTSTONE", "SANDSTONE", "GNEISS", "SCHIST": family = Family.BEDDED
	if family == Family.SOIL and key.contains("CLAY"):
		family = Family.CLAY
	# Limit only uncalibrated host rocks, leaving ore, gems and timber distinct.
	if calibrate and not known:
		var limit := 1.0
		match family:
			Family.STONE: limit = .24
			Family.BEDDED: limit = .32
			Family.GRANITE: limit = .26
			Family.GLASSY_ROCK, Family.MARBLE: limit = .16
		if color.s > limit:
			var grey := color.get_luminance()
			# Preserve luminance as saturation is reduced.
			var weight := limit * grey / maxf(.001, color.v * (color.s - limit) + limit * grey)
			color = Color(grey, grey, grey).lerp(color, weight)
	var built := Vector2i(M.CASTLE, M.MASONRY)
	var natural := Vector2i(M.ROCK, M.CAVE)
	match family:
		Family.WOOD:
			built = Vector2i(M.WOOD if color.v > .6 else M.HARDWOOD, M.PLANK)
		Family.METAL:
			var metal_layer := M.BRONZE if color.r > color.b + .12 else M.IRON
			built = Vector2i(metal_layer, metal_layer)
		Family.GLASSY_ROCK:
			built = Vector2i(M.PAVING, M.MASONRY)
			natural = Vector2i(M.CAVE, M.CAVE)
		Family.GEM, Family.MARBLE:
			built = Vector2i(M.MARBLE, M.MARBLE)
			natural = Vector2i(M.CAVE, M.CAVE)
		Family.SAND: natural = Vector2i(M.SAND, M.SAND)
		Family.CLAY: natural = Vector2i(M.CLAY, M.CLAY)
		Family.SOIL: natural = Vector2i(M.DIRT, M.DIRT)
		Family.ORE, Family.GRANITE, Family.BEDDED:
			built = Vector2i(M.PAVING, M.BRICK)
			natural = Vector2i(M.CAVE, M.ROCK)
		Family.CLOTH, Family.LEATHER, Family.OTHER:
			built = Vector2i(M.DIRT, M.DIRT)
	return {"id":id, "token":token, "source":source, "label":label, "color":color,
		"raw_family":raw_family, "rgb":rgb, "family":family, "built":built, "natural":natural}
