extends RefCounted

# Order is shared by the native sky columns, SDF planes and the material array.
const PANELS := ["window","building_grate_wall","building_bars_vertical",
	"building_grate_floor","building_bars_floor","stone_embrasure","gem_frame"]
const GLASS := {"building_window_glass":0,"building_window_gem":6}
const WALL_OPENINGS := ["building_door","building_floodgate","building_window_glass","building_window_gem"]
const REVEALS := WALL_OPENINGS+["building_hatch"]
const ACCENTS := REVEALS+["building_bars_vertical","building_grate_wall"]
const PARTITIONS := ACCENTS+["building_bridge","building_bars_floor","building_grate_floor"]
const ADDITIONS := ["chain","instrument","siegeengine","weapon"]
const TITLES := {"building_window_glass":"玻璃窗","building_window_gem":"宝石窗","building_chain":"锁链",
	"building_instrument":"乐器","building_siegeengine":"攻城器械","building_weapon":"固定武器"}
const FRAME_DEPTH := .30
const GEM_BIT := 1<<25


static func panel(name: String) -> int:
	return GLASS.get(name,PANELS.find(name))


static func across(map, at: Vector3i) -> bool:
	return map.tile_info(at.x,at.y-1,at.z)[0]=="WALL" and map.tile_info(at.x,at.y+1,at.z)[0]=="WALL"


static func pigment(entities, id: int) -> Color:
	var row: PackedByteArray = entities.object_rows[id]
	var raw: Dictionary = entities.terrain.materials.entries.get(row.decode_u16(row.size()-2),{})
	var glass: Color = raw.get("color",Color(.79,.88,.92))
	return glass.srgb_to_linear()
