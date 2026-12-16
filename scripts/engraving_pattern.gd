extends "res://scripts/embroidery.gd"

# Share the art_image layout and outlines with embroidery. Instead of projecting
# thread onto a garment, cut each stroke into a monochrome tile height field.
const Catalog = preload("res://scripts/art_catalog.gd")
const SIZE := 256
const FRAME := '<path stroke-width="11" d="M128 64 H896 L960 128 V896 L896 960 H128 L64 896 V128 Z"/>'
var paths := PackedStringArray()


func strand(points: Array, thickness := .045) -> void:
	var coords := PackedStringArray()
	for point: Vector2 in points:
		var q := center + scale * (point * Vector2(mirror, 1)).rotated(angle)
		coords.append("%d %d" % [roundi(512 + q.x * 405), roundi(512 - q.y * 405)])
	var width := maxi(10, roundi(620 * scale * thickness))
	paths.append('<path stroke-width="%d" d="M%s"/>' % [width, " ".join(coords)])


func figure(token: String, verb: int) -> void:
	if token == "DWARF" and verb < 0:
		# A bearded face. Keep the full body for action scenes.
		poly([-.76,.27,-.62,.65,-.3,.87,.3,.87,.62,.65,.76,.27,-.76,.27],.065)
		poly([-.66,.49,.66,.49])
		poly([0,.83,0,.51])
		for s in [-1,1]:
			poly([.63*s,.26,.63*s,-.27,.44*s,-.61,0,-.93],.065)
			poly([.38*s,.11,.25*s,.08],.062)
			poly([.1*s,.14,.17*s,-.1,0,-.16])
			poly([0,-.16,.23*s,-.14,.46*s,-.34,.23*s,-.35,0,-.26])
			poly([.18*s,-.44,.12*s,-.66],.037)
	elif "SNAIL" in token:
		ellipse(-.21,.08,.57,.57,.064)
		poly([-.19,.12,-.05,.19,.04,.01,-.13,-.14,-.44,-.08,-.53,.21,-.32,.44,.17,.49])
		poly([-.44,-.47,-.87,-.62,.54,-.62,.81,.11,.47,.15,.23,-.29],.065)
		for s in [-1,1]:
			poly([.62,.12,.62+.23*s,.51])
	elif "SPIDER" in token or token in ["TICK","MOSQUITO","GNAT_BLOOD"]:
		ellipse(0,.4,.22,.21,.066)
		ellipse(0,-.18,.33,.4,.066)
		for s in [-1,1]:
			for j in 4:
				var y := .39 - j*.24
				poly([.24*s,y,.58*s,y*1.5,.86*s,y*2.1],.053)
	elif token.begins_with("BIRD_") or "LORIKEET" in token:
		poly([-.88,.34,-.26,.12,.28,.21,.31,.54,.55,.73,.82,.58,.98,.4,.72,.35,
			.62,-.19,.24,-.49,-.27,-.41,-.88,.34],.064)
		poly([-.4,.08,-.1,-.21,.19,-.15,.32,.07,-.4,.08])
		poly([.09,-.49,.09,-.8,.38,-.8])
		ellipse(.58,.52,.035,.035)
	elif token == "MINOTAUR":
		for s in [-1,1]:
			poly([0,.55,.32*s,.58,.52*s,.37,.32*s,-.54,0,-.78],.067)
			poly([.42*s,.49,.67*s,.51,.85*s,.88,.91*s,.46,.7*s,.2,.51*s,.19],.057)
			poly([.3*s,.17,.16*s,.06],.065)
		ellipse(0,-.52,.39,.26,.064)
		for s in [-1,1]:
			ellipse(.14*s,-.5,.04,.04)
	else:
		super.figure(token,verb)


func plant(tree: bool, token := "") -> void:
	if tree and token in ["PAPAYA","COCONUT_PALM","DATE_PALM"]:
		poly([-.13,-.87,-.04,.36,.06,.36,.14,-.87,-.13,-.87])
		for s in [-1,1]:
			poly([0,.39,.25*s,.79,.55*s,.91,.32*s,.58,0,.39])
			poly([0,.39,.52*s,.6,.9*s,.46,.55*s,.4,0,.39])
			poly([0,.39,.59*s,.24,.78*s,-.13,.41*s,.09,0,.39])
			ellipse(.19*s,.05,.08,.18,.037)
		for y in [-.3,-.48,-.66]:
			poly([-.07,y,.07,y+.06],.027)
	elif tree and token.ends_with("_CAP"):
		poly([-.91,.06,-.58,.57,0,.81,.58,.57,.91,.06,-.91,.06],.067)
		poly([-.16,.06,-.3,-.78,.3,-.78,.16,.06],.064)
		for s in [-1,1]:
			ellipse(.37*s,.38,.1,.07)
	elif tree and token not in ["PINE","CEDAR","FIR","SPRUCE","LARCH"]:
		poly([-.13,-.83,-.08,-.09,-.48,.23,0,.02,.48,.23,.08,-.09,.13,-.83,-.13,-.83])
		poly([-.13,-.31,-.58,-.31,-.88,.02,-.79,.4,-.51,.49,-.33,.82,0,.92,
			.33,.82,.51,.49,.79,.4,.88,.02,.58,-.31,.13,-.31],.065)
		poly([0,.02,0,.59])
	else:
		super.plant(tree,token)


func object_motif(id: int) -> void:
	match id:
		7: # Floodgate
			poly([-.76,-.68,-.76,.68,.76,.68,.76,-.68,-.76,-.68],.066)
			for s in [-1,1]:
				poly([.49*s,-.66,.49*s,.66])
				poly([-.48,.44*s,.48,.44*s])
				ellipse(.61*s,0,.055,.055,.035)
			for x in [-.24,0.,.24]:
				poly([x,-.44,x,.44],.039)
		8,84: # Bed or traction bench
			poly([-.87,.22,.87,.22,.87,-.06,-.87,-.06,-.87,.22],.057)
			for x in [-.7,.7]:
				poly([x,-.08,x,-.54],.075)
			if id == 84:
				poly([-.69,.24,-.69,.52,-.23,.52,-.23,.24])
				ellipse(.6,.48,.25,.25,.055)
				poly([.6,.48,.86,.69])
				for x in [-.13,.1]:
					poly([x,.2,x,-.31],.044)
			else:
				poly([-.84,.22,-.84,.63,-.39,.63,-.39,.26])
				poly([-.39,.47,.71,.47,.71,.22])
		5,77:
			ellipse(-.52,-.31,.34,.39)
			ellipse(-.52,-.31,.17,.21)
			poly([-.73,0,.37,.75,.71,.66,.88,.29,.77,.02,-.33,-.62])
		9:
			poly([-.53,.82,.53,.82,.53,-.8],.068)
			poly([-.53,.82,-.53,-.8],.068)
			poly([-.54,-.18,.54,-.18,.54,.02,-.54,.02,-.54,-.18])
			for x in [-.26,0.,.26]:
				poly([x,.03,x,.82])
		22,36:
			ellipse(0,.61,.23,.25,.065)
			poly([-.46,.28,.46,.28,.27,-.13,.39,-.56,-.39,-.56,-.27,-.13,-.46,.28])
			poly([-.63,-.57,.63,-.57,.63,-.78,-.63,-.78,-.63,-.57])
		33,83:
			poly([-.42,.81,0,.18,.42,.81,-.42,.81])
			poly([0,.18,0,-.77],.085)
			poly([-.37,-.79,.37,-.79])
			if id == 33:
				poly([-.69,.38,-.21,.59,0,.38,.21,.59,.69,.38,.41,.23,.33,-.29,-.33,-.29,-.41,.23,-.69,.38])
		45:
			poly([-.93,.46,.84,.46,.84,.07,.41,.07,.23,-.28,.62,-.63,
				-.54,-.63,-.2,-.28,-.34,.04,-.72,.17,-.93,.46],.069)
		71:
			poly([-.85,-.57,.83,-.57,.83,.24,.42,.65,-.85,-.04,-.85,-.57],.061)
			poly([-.85,-.04,.83,.24])
			for x in [-.52,.1,.56]:
				ellipse(x,-.24,.09,.1)
		_:
			super.object_motif(id)


func outline(image: Dictionary) -> String:
	paths.clear()
	if image:
		picture(image, Vector2.ZERO, 1.)
	return "".join(paths)


# Geometric CP437 tiles missing from Godot's default font.
func glyph_outline(tile: int) -> String:
	paths.clear()
	center = Vector2.ZERO
	scale = 1.
	angle = 0.
	mirror = 1.
	match tile:
		1,2:
			ellipse(0,0,.8,.8,.061)
			for x in [-.26,.26]:
				ellipse(x,.25,.07,.07)
			poly([-.43,-.21,-.24,-.4,.24,-.4,.43,-.21],.063)
		4: symbol("DIAMOND")
		15: symbol("SUN")
		17: poly([-.8,0,.54,.68,.54,-.68,-.8,0],.09)
		27:
			poly([-.8,0,.8,0],.11)
			poly([-.24,.57,-.8,0,-.24,-.57],.11)
		127: poly([-.8,-.63,-.8,.08,0,.79,.8,.08,.8,-.63,-.8,-.63],.09)
		220: poly([-.8,0,.8,0,.8,-.76,-.8,-.76,-.8,0],.11)
		240:
			for y in [-.4,0.,.4]:
				poly([-.85,y,.85,y],.1)
	return "".join(paths)


# When no outline is available, use the engraving's own CP437 display tile.
func glyph_image(tile: int, resolution: int) -> Image:
	if tile < 33 or tile == 255:
		return null
	var code := tile if tile < 128 else Catalog.EXTENDED.unicode_at(tile - 128)
	var server := TextServerManager.get_primary_interface()
	var font := ThemeDB.fallback_font.find_variation({})
	var size := Vector2i(resolution, 0)
	var glyph := server.font_get_glyph_index(font, resolution, code, 0)
	if not glyph:
		return null
	server.font_render_glyph(font, size, glyph)
	var idx := server.font_get_glyph_texture_idx(font, size, glyph)
	if idx < 0:
		return null
	var rect := Rect2i(server.font_get_glyph_uv_rect(font, size, glyph))
	var src := server.font_get_texture_image(font, size, idx).get_region(rect)
	var glyph_size := Vector2(rect.size) * (.61 * resolution / maxi(rect.size.x, rect.size.y))
	src.resize(roundi(glyph_size.x), roundi(glyph_size.y), Image.INTERPOLATE_LANCZOS)
	src.convert(Image.FORMAT_RGBA8)
	return src


func raster(outline_data: String, tile: int, resolution := SIZE) -> Image:
	if not outline_data:
		outline_data = glyph_outline(tile)
	var svg := '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 1024 1024">' % [resolution,resolution]
	svg += '<rect width="1024" height="1024" fill="black"/><g fill="none" stroke="white" stroke-linecap="round" stroke-linejoin="round">'
	var mask := Image.new()
	if mask.load_svg_from_string(svg + FRAME + outline_data + '</g></svg>') != OK:
		return null
	if not outline_data:
		var glyph := glyph_image(tile,resolution)
		if glyph:
			mask.blend_rect(glyph, Rect2i(Vector2i.ZERO, glyph.get_size()), Vector2i(Vector2(mask.get_size()-glyph.get_size())*.5))
	mask.convert(Image.FORMAT_R8)
	return mask
