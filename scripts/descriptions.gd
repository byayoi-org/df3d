extends RefCounted

const Fixtures = preload("res://scripts/fixture_catalog.gd")

const M = preload("res://scripts/brushes.gd").Mat
const Trees = preload("res://scripts/trees.gd")

const ANIMALS = {
	"CAT": "猫",
	"DOG": "狗",
	"BIRD_GOOSE": "鹅",
	"BIRD_RAVEN": "渡鸦",
	"OPOSSUM": "负鼠",
	"HORSE": "马",
	"REINDEER": "驯鹿",
	"UNICORN": "独角兽",
	"DONKEY": "驴",
	"MULE": "骡",
	"COW": "牛",
	"YAK": "牦牛",
	"WATER_BUFFALO": "水牛",
	"PIG": "猪",
	"SHEEP": "绵羊",
	"GOAT": "山羊",
	"LLAMA": "大羊驼",
	"ALPACA": "羊驼",
	"RABBIT": "兔",
	"BIRD_DUCK": "鸭",
	"BIRD_CHICKEN": "鸡",
	"BIRD_TURKEY": "火鸡",
	"CENOZOIC_PLATYBELODON": "铲齿象",
	"EQUIPMENT_WAGON": "货车",
	"DWARF": "矮人",
	"HUMAN": "人类",
	"ELF": "精灵",
	"GOBLIN": "哥布林",
	"KOBOLD": "狗头人",
	"CYCLOPS": "独眼巨人",
	"MINOTAUR": "牛头人",
	"TOAD": "蟾蜍",
	"BIRD_GUINEAFOWL": "珍珠鸡",
	"FISH_TROUT_RAINBOW": "虹鳟",
	"CRETACEOUS_AMMONITE_MAN": "菊石人",
	"MUSSEL": "贻贝",
	"GIANT_GOAT_MOUNTAIN": "巨型山羊",
	"CAVY": "豚鼠",
	"GIANT_SPONGE": "巨型海绵"
}
const SHAPES = {
	"EMPTY": "空地",
	"RAMP_TOP": "坡顶",
	"WALL": "墙",
	"FLOOR": "地面",
	"BOULDER": "巨石",
	"PEBBLES": "碎石",
	"FORTIFICATION": "垛口",
	"STAIR_UP": "上行楼梯",
	"STAIR_DOWN": "下行楼梯",
	"STAIR_UPDOWN": "双向楼梯",
	"RAMP": "斜坡",
	"SHRUB": "灌木",
	"SAPLING": "幼树",
	"BRANCH": "树枝",
	"TRUNK_BRANCH": "树干",
	"TWIG": "枝叶",
	"BROOK_BED": "溪床",
	"BROOK_TOP": "溪面",
	"ENDLESS_PIT": "深坑"
}
const MATERIALS = {
	"TREE": "树木",
	"ROOT": "树根",
	"MUSHROOM": "菌木",
	"GRASS_LIGHT": "浅草",
	"GRASS_DARK": "深草",
	"GRASS_DRY": "干草",
	"GRASS_DEAD": "枯草",
	"SOIL": "土壤",
	"STONE": "岩石",
	"MINERAL": "矿脉",
	"CONSTRUCTION": "人工砌筑",
	"FROZEN_LIQUID": "冰",
	"LAVA_STONE": "熔岩石",
	"RIVER": "河流",
	"POOL": "水池",
	"BROOK": "溪流",
	"PLANT": "植物",
	"MAGMA": "岩浆",
	"ASHES": "灰烬",
	"FIRE": "火"
}
const OBJECTS = {
	"building_bed": "床",
	"building_table": "桌",
	"building_chair": "椅",
	"building_door": "门",
	"building_farmplot": "农田",
	"building_wagon": "篷车",
	"building_cabinet": "柜子",
	"building_box": "储物箱",
	"building_nest_box": "巢箱",
	"building_display_furniture": "展台",
	"building_offering_place": "祭坛",
	"building_slab": "石碑",
	"building_cage": "笼子",
	"building_trap": "陷阱",
	"building_armorstand": "盔甲架",
	"building_weaponrack": "武器架",
	"building_archerytarget": "箭靶",
	"building_traction_bench": "牵引床",
	"building_gear_assembly": "齿轮组",
	"building_axle_horizontal": "水平传动轴",
	"building_axle_vertical": "垂直传动轴",
	"building_windmill": "风车",
	"building_water_wheel": "水轮",
	"building_screw_pump": "螺旋泵",
	"building_rollers": "滚轮",
	"building_grate_floor": "地板格栅",
	"building_grate_wall": "墙面格栅",
	"building_bars_floor": "地板栅栏",
	"building_bars_vertical": "竖栅栏",
	"building_floodgate": "水闸",
	"building_road_dirt": "土路",
	"building_workshop": "工坊",
	"building_road_paved": "铺装路",
	"building_bridge": "桥",
	"building_well": "井",
	"building_hatch": "舱门",
	"building_statue": "雕像",
	"item_statue": "雕像",
	"building_furnace": "熔炉",
	"building_bookcase": "书架",
	"building_coffin": "棺材",
	"building_construction": "在建结构",
	"building_tradedepot": "贸易站",
	"building_support": "支柱",
	"item_wood": "原木",
	"item_boulder": "石料",
	"item_rough": "原石",
	"item_box": "箱子",
	"item_bag": "袋子",
	"item_goblet": "酒杯",
	"item_barrel": "桶",
	"item_bar": "条锭",
	"item_blocks": "砌块",
	"item_thread": "线",
	"item_cloth": "布料",
	"item_bucket": "提桶",
	"item_seeds": "种子",
	"item_cage": "笼子",
	"item_rock": "小石块",
	"item_anvil": "铁砧",
	"item_fish_raw": "鲜鱼",
	"item_food": "熟食", "item_plate": "餐盘", "item_fish": "处理好的鱼",
	"item_cheese": "奶酪", "item_egg": "蛋", "item_meat": "肉",
	"item_remains": "残骸",
	"item_bin": "储物箱",
	"item_tool": "工具",
	"item_ammo": "弹药",
	"item_corpse": "尸体",
	"item_corpsepiece": "遗骸",
	"item_book": "书"
}
const FURNACES := ["木炭炉","冶炼炉","玻璃炉","窑炉","岩浆冶炼炉","岩浆玻璃炉","岩浆窑炉","自定义熔炉"]
const WORKSHOPS = [
	"木工坊",
	"农夫工坊",
	"石匠工坊",
	"工艺坊",
	"珠宝坊",
	"锻造坊",
	"岩浆锻造坊",
	"制弓坊",
	"机械工坊",
	"攻城工坊",
	"屠宰场",
	"皮革工坊",
	"制革坊",
	"裁缝坊",
	"渔场",
	"酿酒坊",
	"织布机",
	"手磨",
	"兽舍",
	"厨房",
	"制灰坊",
	"染坊",
	"磨坊",
	"自定义工坊",
	"工具工坊"
]


const ART_ITEMS := {
	1:"宝石", 5:"原木", 6:"门", 7:"水闸", 8:"床", 9:"椅子", 10:"链条", 11:"瓶子", 12:"酒杯",
	13:"乐器", 14:"玩具", 15:"窗", 16:"笼子", 17:"桶", 18:"提桶", 19:"捕兽笼", 20:"桌子",
	21:"棺材", 22:"雕像", 24:"兵器", 25:"护甲", 26:"鞋", 27:"盾牌", 28:"头盔", 29:"手套",
	30:"箱子", 31:"袋子", 32:"储物箱", 33:"盔甲架", 34:"兵器架", 35:"柜子", 36:"小雕像",
	37:"护符", 38:"权杖", 39:"弹药", 40:"王冠", 41:"戒指", 42:"耳环", 43:"手镯", 44:"宝石",
	45:"铁砧", 54:"植物", 55:"皮革", 56:"植物产物", 57:"线", 58:"布料", 59:"图腾", 60:"裤子",
	61:"背包", 62:"箭袋", 71:"奶酪", 74:"硬币", 76:"石块", 77:"管道", 78:"舱门", 79:"格栅",
	80:"手磨", 81:"磨盘", 82:"夹板", 83:"拐杖", 84:"牵引床", 85:"石膏绷带", 86:"工具",
	87:"石碑", 88:"蛋", 89:"书", 90:"纸张", 91:"树枝"
}


static func art_subject(design: Dictionary) -> String:
	var image: Dictionary = design.get("image",{})
	var parts := PackedStringArray()
	if design.get("title",""):
		parts.append(design.title)
	for element in image.get("elements",[]):
		var name: String = ANIMALS.get(element.token,element.token) if element.kind == 0 else element.token
		if element.kind == 0 and element.token.begins_with("FORGOTTEN_BEAST_"):
			name = "遗忘巨兽"
		elif element.kind == 2 and Trees.SPECIES.has(element.token):
			name = Trees.SPECIES[element.token][0]
		elif element.kind == 4:
			name = ART_ITEMS.get(element.id, "")
		if not name:
			name = ["生物","植物","树木","图形","物品"][element.kind] + " #%d" % element.id
		if element.count > 1:
			name += " ×%d" % element.count
		elif element.count < 0:
			name += "群" if element.kind==0 else "（多个）"
		parts.append(name)
		if parts.size() >= 4:
			break
	for relation: Vector3i in image.get("relations",[]):
		var verb: String = {1:"被围绕",4:"劳作",5:"致意",7:"交谈",8:"拥抱",17:"欣赏",23:"臣服",36:"祈祷",47:"凯旋"}.get(relation.z,"")
		if verb:
			parts.append(verb)
			break
	if not image.get("elements",[]):
		parts.append("题材未读取")
	return " · ".join(parts)


static func describe(viewer, p: Vector3i) -> String:
	var code: int = viewer.terrain.get_cell(p.x, p.y, p.z)
	var id := code & 65535
	var info: Array = viewer.brushes.tiles[id if id < viewer.brushes.tiles.size() else 0]
	var parts := PackedStringArray()
	var terrain: String = MATERIALS.get(info[1], "")
	var shape: String = SHAPES.get(info[0], "")
	if terrain != "" or shape != "":
		var ground := terrain + shape if info[1] != "TREE" else ("树干" if shape == "墙" else shape)
		if info[1] in ["TREE", "ROOT", "MUSHROOM"] or info[0] == "SAPLING":
			var species: String = viewer.terrain.trees.label(code)
			if info[1] == "MUSHROOM":
				ground = "菌盖"
			elif info[1] == "ROOT":
				ground = "树根"
			elif info[0] == "SAPLING":
				ground = "幼苗" if viewer.terrain.trees.profile(code, false).fungus else "幼树"
			elif viewer.terrain.trees.profile(code, false).fungus:
				ground = "菌簇" if info[0] in ["BRANCH", "TWIG"] else "菌柄"
			elif info[0] == "RAMP":
				ground = "倾斜树干"
			if info[2].contains("DEAD"):
				ground = "枯死" + ground
			if species:
				ground = species + " · " + ground
		var raw: Dictionary = viewer.terrain.material_at(p.x, p.y, p.z)
		if raw:
			if info[1] == "STONE" and info[0] in ["BOULDER", "PEBBLES"]:
				ground = raw.label + shape
			elif (info[1] in ["SOIL", "PLANT"] or info[1].begins_with("GRASS_")) and raw.natural.x in [M.ROCK, M.CAVE]:
				ground += "（下伏%s）" % raw.label
			else:
				ground += "（%s）" % raw.label
		parts.append(ground)
	if viewer.terrain.engravings.records.has(p) and not viewer.terrain.unexplored.contains(p.x, p.y, p.z):
		var record: Dictionary = viewer.terrain.engravings.records[p]
		var art: Dictionary = viewer.entities.catalog.images.get(record.ref, {})
		var surface := "地面雕刻" if record.flags&1 else "墙面雕刻"
		parts.append(surface + " · " + (art_subject({"image":art}) if art else "图符") + " · 作者 #%d" % record.author)
	if viewer.entities.objects.has(p):
		var key: String = viewer.entities.objects[p]
		var text: String = Fixtures.TITLES.get(key,OBJECTS.get(key,key.trim_prefix("building_").trim_prefix("item_")))
		if key in ["building_statue","item_statue"]:
			text += " · " + art_subject(viewer.entities.statues.get(p,{}))
		if viewer.entities.details.has(p):
			var detail: Array = viewer.entities.details[p]
			var sub: int = detail[2]
			if key == "building_workshop" and sub >= 0 and sub < WORKSHOPS.size():
				text = WORKSHOPS[sub]
			elif key=="building_furnace" and sub>=0 and sub<FURNACES.size():
				text = FURNACES[sub]
			if detail[1] <= 0:
				text += " · 在建"
			elif key in ["building_door", "building_hatch"]:
				text += " · 关闭" if sub & 16 else " · 开启"
			elif key=="building_bridge":
				text += (" · 升起" if sub>>8 else " · 缩回") if sub&1 else " · 放下"
			elif key in preload("res://scripts/fixture_state.gd").SLIDING:
				text += " · 关闭" if sub&1 else " · 开启"
			if viewer.entities.building_materials.has(p):
				text += "（%s）" % viewer.entities.building_materials[p]
			text += " #%d" % detail[0]
			var craft: String = viewer.entities.products.describe(detail[0])
			if craft:
				text += " · "+craft
		parts.append(text)
	var count: int = viewer.entities.item_counts.get(p, 0)
	var names: Array = viewer.entities.item_materials.get(p, [])
	if count > 1 or (count == 1 and viewer.entities.details.has(p)):
		parts.append("地面物品共 %d 件" % count)
	if not names.is_empty():
		parts[-1] += "（%s%s）" % ["、".join(names.slice(0, 3)), "等" if names.size() > 3 else ""]
	var selected_item: int = viewer.tracked.get("host",0)
	for item in viewer.entities.piles.get(p,[]):
		if selected_item<0 and selected_item!=item:
			continue
		var craft: String = viewer.entities.products.describe(item)
		if item==selected_item:
			var row: PackedByteArray = viewer.entities.object_rows[item]
			var token := row.slice(21,21+row[20]).get_string_from_ascii()
			parts.append("%s #%d" % [OBJECTS.get(token,token.trim_prefix("item_")),~item])
		if craft:
			parts.append(craft)
			break
	for unit_id in viewer.entities.actors:
		var actor = viewer.entities.actors[unit_id]
		if Vector3i(actor.target.x, actor.target.z, actor.target.y) == p:
			var species: String = ANIMALS.get(actor.race, actor.race.replace("_", " ").to_lower())
			parts.append((species if species else "生物") + " #%d" % unit_id)
			break
	if (code >> 16) & 7:
		parts.append(("岩浆 " if code & (1 << 19) else "水 ") + str((code >> 16) & 7) + "/7")
	parts.append_array(viewer.air.describe(viewer.terrain,p))
	return "  /  ".join(parts) if not parts.is_empty() else "无可见地物"
