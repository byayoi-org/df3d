extends RefCounted

const Joinery = preload("res://scripts/buildings/joinery.gd")

# Each material number is the layer in tools/fortress_assets.py RECIPES.
enum Mat {
	ROCK,
	DIRT,
	GRASS,
	DRY,
	LEAF,
	MOSS,
	ICE,
	SNOW,
	CLAY,
	CAVE,
	SAND,
	CASTLE,
	MASONRY,
	WOOD,
	PLANK,
	BARK,
	MARBLE,
	IRON,
	BRONZE,
	RED,
	PAVING,
	BRICK,
	HARDWOOD
}
var bevels = preload("res://scripts/bevels.gd").new()
var meshes := {}
var voxels := {}
var sizes := {}
var tiles: Array
var shader := ShaderMaterial.new()
var glass := ShaderMaterial.new()
var assets := preload("res://scripts/resident_mips.gd").new()
var resident = preload("res://scripts/resident.gd").new()


func load_local(fixtures) -> bool:
	var path := "res://.local/fortress.json"
	if not FileAccess.file_exists(path):
		return false
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not data is Dictionary or not data.has_all(["bytes","recipes","tiles"]):
		return false
	shader.shader = preload("res://shaders/voxel.gdshader")
	if not assets.initialize(data,shader):
		return false
	tiles = data.tiles
	fixtures.prepare_grain()
	for key in Joinery.STRUCTURE+Joinery.GOODS+["bed_carved","chair_carved","table_carved"]:
		var model := Joinery.new()
		model.draw(key)
		var structural: bool = key in Joinery.STRUCTURE
		meshes[key] = model.finish(key,shader if structural else fixtures.material)
		if structural:
			sizes[key] = Vector3.ONE
	sizes.steps = Vector3(8,8,1)
	sizes.stone = Vector3(6,7,6)
	density("soil",Vector3i(8,2,8))
	density("rock",Vector3i(8,8,8))
	density("ramp",Vector3i(8,8,8))
	density("stone",Vector3i(6,7,6))
	glass.shader = preload("res://shaders/window.gdshader")
	var pane := QuadMesh.new()
	pane.size = Vector2(.992,.992)
	pane.material = glass
	pane.set_meta(&"ray_geometry",[{"key":"glass","vertices":PackedVector3Array([Vector3(-.496,-.496,0),Vector3(.496,-.496,0),
		Vector3(.496,.496,0),Vector3(-.496,.496,0)]),"indices":PackedInt32Array([0,1,2,0,2,3]),"flags":0}])
	meshes["glazing"] = pane
	resident.initialize()
	return true


func density(key: String, size: Vector3i) -> void:
	var cells := PackedByteArray()
	for z in size.z:
		for y in size.y:
			for x in size.x:
				var seam := sin(x*1.72+z*.91+y*.65)*cos(y*.74-z*.57)
				var fill := 225.+28.*seam
				match key:
					"soil":
						fill = 247.+7.*seam
					"rock":
						fill -= 47.*maxf(0.,cos(y*2.1+.57*seam))
					"ramp":
						fill = 128.+(z-y)*184.+seam*19.
					"stone":
						var p := (Vector3(x,y,z)+Vector3.ONE*.5)/Vector3(size)*2.-Vector3.ONE
						fill = 128.+(1.-p.length()+.084*seam)*412.
				cells.append(clampi(roundi(fill),0,255))
	voxels[key] = {"size":size,"density":true,"cells":cells}
