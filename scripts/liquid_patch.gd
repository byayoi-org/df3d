extends MeshInstance3D

# Only cells near a changed shoreline are simulated. The outside boundary
# is closed. Signed flux is applied to both endpoints in the same operation.
const DOWN:=Vector3i.DOWN
const HORIZONTAL:=[Vector3i.RIGHT,Vector3i.BACK]
var wet:Dictionary={}
var allowed:Dictionary={}
var domain:Dictionary={}
var origin:Vector3
var scale_m:=.5
var elapsed:=0.
var stable:=0
var initial:=0.
var dirty_bounds:=AABB()
signal changed(box:AABB)


func configure(data:Dictionary,material:ShaderMaterial) -> void:
	origin=Vector3(data.origin[0],data.origin[1],data.origin[2])
	scale_m=data.pitch
	for row in data.columns:
		var x:=int(row[0])
		var z:=int(row[1])
		domain[Vector2i(x,z)]=true
		for run in row[2]:
			for y in range(int(run[0]),int(run[1])):
				allowed[Vector3i(x,y,z)]=true
		for entry in row[3]:
			var cell:=Vector3i(x,int(entry[0]),z)
			wet[cell]=float(entry[1])
			initial+=float(entry[1])
	material_override=material
	cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rebuild()


# Retain water that has already moved when a second brush enlarges the domain.
# Shrinking or undoing a patch restores the published native columns.
func inherit_flow(previous) -> bool:
	if not previous or previous.origin!=origin or previous.scale_m!=scale_m:
		return false
	for col in previous.domain:
		if not domain.has(col):
			return false
	var retained:=wet.duplicate()
	var total:float=previous.initial
	for cell:Vector3i in wet:
		if previous.domain.has(Vector2i(cell.x,cell.z)):
			retained.erase(cell)
		else:
			total+=wet[cell]
	if absf(total-initial)>.0001:
		return false
	retained.merge(previous.wet,true)
	wet=retained
	stable=0
	rebuild()
	return true


func mark(p:Vector3i) -> void:
	var box:=AABB(origin+Vector3(p)*scale_m,Vector3.ONE*scale_m)
	dirty_bounds=dirty_bounds.merge(box) if dirty_bounds.has_volume() else box


func transfer(a:Vector3i,b:Vector3i,amount:float) -> float:
	if amount<0.:
		return transfer(b,a,-amount)
	if amount<.00001 or not allowed.has(b):
		return 0.
	var before:float=wet.get(a,0.)
	var after:float=wet.get(b,0.)
	var moved:=minf(amount,minf(before,1.-after))
	if moved<=.00001:
		return 0.
	if before<=moved:
		wet.erase(a)
	else:
		wet[a]=before-moved
	wet[b]=after+moved
	mark(a)
	mark(b)
	return moved


func step() -> float:
	var flux:=0.
	var active:=wet.keys()
	active.sort_custom(func(a,b):return a.y<b.y)
	for a:Vector3i in active:
		flux+=transfer(a,a+DOWN,1.)
	for d:Vector3i in HORIZONTAL:
		var edges:={}
		for a:Vector3i in wet:
			edges[a]=true
			edges[a-d]=true
		for a:Vector3i in edges:
			var b:=a+d
			var diff:float=wet.get(a,0.)-wet.get(b,0.)
			flux+=transfer(a,b,.22*diff)
	return flux


func _process(delta:float) -> void:
	if stable>=3 or not is_visible_in_tree():
		return
	elapsed+=delta
	if elapsed<.08:
		return
	elapsed=fmod(elapsed,.08)
	var flow:=step()
	stable=stable+1 if flow<.0001 else 0
	if flow>0.:
		rebuild()
		changed.emit(dirty_bounds)
		dirty_bounds=AABB()


func quad(st:SurfaceTool,corners:Array,normal:Vector3,depth:float,shore:float,flow:Vector2) -> void:
	for i in [0,1,2,0,2,3]:
		st.set_normal(normal)
		st.set_uv(Vector2(depth,shore))
		st.set_uv2(flow)
		st.add_vertex(corners[i])


func rebuild() -> void:
	var st:=SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for p:Vector3i in wet:
		var h:float=wet[p]
		var a:=origin+(Vector3(p)+Vector3.UP*h)*scale_m
		var x:=Vector3.RIGHT*scale_m
		var z:=Vector3.BACK*scale_m
		var shore:=1.
		var flow:=Vector2.ZERO
		var depth:=h
		var below:=p+DOWN
		while wet.has(below):
			depth+=wet[below]
			below+=DOWN
		for d:Vector3i in [Vector3i.RIGHT,Vector3i.LEFT,Vector3i.FORWARD,Vector3i.BACK]:
			var height:float=wet.get(p+d,0.)
			if not allowed.has(p+d):
				shore-=.23
				continue
			flow+=Vector2(d.x,d.z)*(h-height)
			if height>=h-.001:
				continue
			var center:=a+(x+z+Vector3(d)*scale_m)*.5
			var edge:=Vector3(d).cross(Vector3.UP)*scale_m*.5
			var drop:=Vector3.DOWN*(h-height)*scale_m
			quad(st,[center-edge,center+edge,center+edge+drop,center-edge+drop],Vector3(d),h*scale_m,.12,Vector2(d.x,d.z))
		if not wet.has(p-DOWN):
			quad(st,[a,a+x,a+x+z,a+z],Vector3.UP,depth*scale_m,shore,flow)
	mesh=st.commit() if not wet.is_empty() else null

