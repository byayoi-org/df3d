extends RefCounted

const SLIDING := ["building_floodgate","building_grate_wall","building_grate_floor","building_bars_vertical","building_bars_floor"]
const EXTENSION := [Vector3.ZERO,Vector3.RIGHT,Vector3.LEFT,Vector3.BACK,Vector3.FORWARD]


# Only the hinge row is a barrier after a raising bridge has folded.
# Retracting bridges leave the entire span to the underlying terrain.
static func hinge(cell: Vector2i, size: Vector2i, state: int) -> bool:
	match state>>8:
		1: return cell.x==0
		2: return cell.x==size.x-1
		3: return cell.y==0
		4: return cell.y==size.y-1
	return false


static func occupies(kind: String, state: int, cell: Vector2i, size: Vector2i) -> bool:
	if kind=="building_bridge":
		return (state&1)==0 or hinge(cell,size,state)
	return kind not in SLIDING or (state&1)!=0


static func deck_pose(cell: Vector2i, size: Vector2i, state: int) -> Transform3D:
	var center := Vector3(cell.x+.5,-.125,cell.y+.5)
	var along: Vector3 = EXTENSION[state>>8]
	if along==Vector3.ZERO:
		along = Vector3.RIGHT if size.x>size.y else Vector3.BACK
	var basis := Basis(along.cross(Vector3.UP),Vector3.UP,-along)
	if state&1:
		var rotation := Basis(along.cross(Vector3.UP),PI*.5)
		var pivot := center-along*.5+Vector3.UP*.125
		return Transform3D(rotation*basis,pivot+rotation*(center-pivot))
	return Transform3D(basis,center)
