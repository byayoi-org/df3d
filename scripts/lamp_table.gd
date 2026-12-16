extends RefCounted

# The first entries own projection slots. Contact tracing uses all emitters.
# Membership and the mean radiance are immutable for the life of this table.
const SHADOWS := 12
const TILE_METRES := 3.2
const LUX_PER_UNIT := 1000.
const SUN_LUX := 1340.
const FIRE_LUMENS := 17500.
const SOLID_ANGLE := 4.*PI
const FIRE_POWER := FIRE_LUMENS/(SOLID_ANGLE*LUX_PER_UNIT*TILE_METRES*TILE_METRES)
const SUN_ENERGY := SUN_LUX/LUX_PER_UNIT
const PROBE_UNITS := 255.

var points := []
var ids := []
var anchors := []
var shadow_ids := []
var lenses := PackedVector4Array()
var physical := PackedFloat32Array()
var radiance := PackedFloat32Array()
var weights := PackedFloat32Array()
var flames := PackedInt32Array()
var sources := {}
var changing := true


func _init(ordered: Array = [], records: Dictionary = {}, lit: int = 0) -> void:
	points = ordered
	sources = records
	anchors = ordered.slice(0,mini(SHADOWS,lit))
	for i in points.size():
		var p: Vector3 = points[i]
		var lamp: Dictionary = sources[p]
		var tint: Color = lamp.light_color.srgb_to_linear()
		ids.append(lamp.id)
		physical.append_array(PackedFloat32Array([p.x,p.y,p.z,lamp.radius,tint.r,tint.g,tint.b,lamp.power]))
		if i<anchors.size():
			lenses.append(Vector4(p.x,p.y,p.z,lamp.radius))
			shadow_ids.append(lamp.id)
		if lamp.flame:
			flames.append(i)
	radiance = physical
	weights.resize(anchors.size())


func animate(clock: float, shares: Dictionary, shadows: Dictionary, transfer: bool) -> void:
	# Packed arrays detach on the first edit while the renderer keeps the
	# previous snapshot. Stable lights do not allocate or rewrite anything.
	for i in anchors.size():
		var weight: float = shadows[anchors[i]]
		if not is_equal_approx(weights[i],weight):
			weights[i] = weight
	if changing or transfer:
		for i in points.size():
			radiance[i*8+7] = physical[i*8+7]*shares[points[i]]
	changing = transfer
	for i in flames:
		var p: Vector3 = points[i]
		var phase := p.x*3.1+p.z*5.7
		var power: float = physical[i*8+7]*shares[p]*(1.0+.012*sin(clock*3.2+phase)+.006*sin(clock*5.7-phase))
		if not is_equal_approx(radiance[i*8+7],power):
			radiance[i*8+7] = power
