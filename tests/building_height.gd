extends "res://tests/buildings.gd"

# The ordinary building tests use stand-ins. Exercise fitted props, variable
# workshop equipment and cargo with the meshes actually imported on this host.
const VARIANTS := {
	"workshop": [0, 1, 2, 5, 6, 12, 13, 15, 16, 17, 19, 22],
	"door": [0, 16],
	"hatch": [0, 16],
}


func _initialize() -> void:
	entities.brushes = preload("res://scripts/brushes.gd").new()
	if not entities.brushes.load_local():
		push_error("Missing or outdated local asset cache")
		entities.root.free()
		quit(1)
		return
	var cases := 0
	for name: String in Descriptions.OBJECTS:
		if not name.begins_with("building_"):
			continue
		var kind := name.trim_prefix("building_")
		var span: Vector2 = SIZES.get(kind, Vector2.ONE)
		if kind in ["workshop", "furnace"]:
			span = Vector2(3, 3)
		for sub in VARIANTS.get(kind, [0]):
			var batch := Batch.new(entities.brushes)
			batch.offset = Vector3(.5, 12, .5)
			entities.building(batch, kind, span, 0, sub, Vector3i(0, 0, 12))
			check_clearance(batch, kind)
			cases += 1
	check(cases > 0 and entities.fixtures.missing.is_empty(), "Missing building models")
	entities.root.free()
	print("Building height cases: ", cases, "  Failures: ", errors)
	quit(int(errors > 0))
