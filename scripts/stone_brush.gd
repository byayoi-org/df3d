extends RefCounted

# Native tile forms. Bits 4-5 hold the quarter turn, as seen from above.
const BOULDER := 10
const PEBBLES := 11
# Center in the 8-sample tile, base relative to the floor, and uniform scale.
# Bury the narrow end of the source brush so the first row joins the slab.
const PARTS := {
	BOULDER: [Vector4(3.85, -1.75, 4, 1.23)],
	PEBBLES: [Vector4(2.35, -1.25, 2.45, .6), Vector4(5.8, -.95, 4.1, .5), Vector4(2, -.7, 5.85, .4)]
}
var fields := {}


static func sample_density(cells: PackedByteArray, size: Vector3i, point: Vector3) -> float:
	var base := Vector3i(point.floor())
	var f := point - Vector3(base)
	var value := 0.0
	for i in 8:
		var corner := Vector3i(i & 1, (i >> 1) & 1, i >> 2)
		var p := base + corner
		if p.x < 0 or p.y < 0 or p.z < 0 or p.x >= size.x or p.y >= size.y or p.z >= size.z:
			continue
		var w := Vector3.ONE - (f - Vector3(corner)).abs()
		value += w.x * w.y * w.z * cells[p.x + size.x * (p.y + size.y * p.z)]
	return value


func initialize(brushes, source: PackedByteArray) -> bool:
	var voxel: Dictionary = brushes.voxels[brushes.meshes.stone.resource_name]
	var size: Vector3i = voxel.size
	if not voxel.density or size != Vector3i(6, 7, 6):
		push_error("Unexpected stone density brush")
		return false
	# Resample once at startup. The worker and light probes use the same bytes.
	var origin := Vector3(size.x * .5, 0, size.z * .5) - Vector3.ONE * .5
	for form in [BOULDER, PEBBLES]:
		var grid := PackedByteArray()
		grid.resize(512)
		for part: Vector4 in PARTS[form]:
			var offset := Vector3(part.x, part.y, part.z)
			for i in 512:
				var center := Vector3(i % 8, (i >> 3) % 8, i >> 6) + Vector3.ONE * .5
				var point := (center - offset) / part.w + origin
				# Narrow the transition band around half fill after interpolation.
				# Faint tails otherwise create spurious crossings on thin edges.
				var fill := sample_density(voxel.cells, size, point)
				grid[i] = maxi(grid[i], clampi(roundi((fill - 127.5) * 3 + 127.5), 0, 255))
		# Support overhangs within one sample of the ground. A narrow air
		# gap here would turn the small stones into mushroom-shaped caps.
		for z in 8:
			for x in 8:
				var i := x + 64 * z
				grid[i] = maxi(grid[i], grid[i + 8])
		fields[form] = grid
		source.append_array(grid)
	return true


static func proxy(batch, p: Vector3, entry: int, mat: int, side: int, tint: int) -> void:
	var turn := (entry >> 4) & 3
	for part: Vector4 in PARTS[entry & 15]:
		var offset := Vector3(part.x - 4, part.y, part.z - 4).rotated(Vector3.UP, turn * PI / 2)
		var size: Vector3 = batch.brushes.sizes.stone * (part.w / 8)
		batch.put("stone", p + offset / 8, size, mat, side, 1, tint, turn)
