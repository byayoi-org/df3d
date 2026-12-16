extends RefCounted

# A camera-local cache with a bounded number of new rays per frame. The first
# row stores the world anchor, so all material copies share the same mapping.
const WIDTH := 12
const COUNT := WIDTH*WIDTH*WIDTH
const REACH := 6.0
var image := Image.create_empty(WIDTH*3,WIDTH*WIDTH+1,false,Image.FORMAT_RGBAF)
var atlas := ImageTexture.create_from_image(image)
var surface: PackedByteArray
var normals: PackedByteArray
var visibility: PackedByteArray
var dims: Vector3i
var origin: Vector3
var spacing: float
var anchor := Vector3i(999999,0,0)
var cursor := 0
var epoch := 0
var order := []
var lamps := []
var exposure := -1.0
var rays := 0


func load_data(folder:String, data:Dictionary, start:Vector3) -> bool:
	dims=Vector3i(data.size[0],data.size[1],data.size[2])
	origin=start
	spacing=data.stride
	surface=FileAccess.get_file_as_bytes(folder+"surface.rgba")
	normals=FileAccess.get_file_as_bytes(folder+"surface-normal.rgba")
	visibility=FileAccess.get_file_as_bytes(folder+"visibility.rgba")
	for field in [surface,normals,visibility]:
		if field.size()!=dims.x*dims.y*dims.z*4:
			return false
	for z in WIDTH:
		for y in WIDTH:
			for x in WIDTH:
				order.append(Vector3i(x,y,z))
	var center:=Vector3i.ONE*(WIDTH>>1)
	order.sort_custom(func(a,b):return a.distance_squared_to(center)<b.distance_squared_to(center))
	return true


func index_of(cell:Vector3i) -> int:
	if cell.x<0 or cell.y<0 or cell.z<0 or cell.x>=dims.x or cell.y>=dims.y or cell.z>=dims.z:
		return -1
	return 4*(cell.x+dims.x*(cell.y+dims.y*cell.z))


func trace(point:Vector3, dir:Vector3, limit:float) -> Vector2:
	var a:=(point-origin)/spacing
	var stride:=Vector3.ONE/dir.abs().max(Vector3.ONE*.000001)
	var d:=.001
	while d<limit/spacing:
		var q:=a+dir*d
		var cell:=Vector3i(q.floor())
		var i:=index_of(cell)
		if i<0:
			break
		var mask:=surface[i+3]
		if mask!=0:
			var sub:=Vector3i(((q-Vector3(cell))*2.).floor())
			if mask & (1<<(sub.x+2*sub.y+4*sub.z)):
				return Vector2(i,d*spacing)
		var width:=.5 if mask else 1.
		var f:=q-width*(q/width).floor()
		var exit:=Vector3(width-f.x if dir.x>=0 else f.x,width-f.y if dir.y>=0 else f.y,width-f.z if dir.z>=0 else f.z)*stride
		d+=maxf(visibility[i+3]&127,minf(exit.x,minf(exit.y,exit.z)))+.0001
	return Vector2(-1,limit)


func inherit_field(previous,dirty:AABB) -> void:
	if not previous or previous.dims!=dims or previous.origin!=origin or previous.spacing!=spacing:
		return
	anchor=previous.anchor
	exposure=previous.exposure
	lamps=previous.lamps.duplicate()
	epoch=previous.epoch
	image.copy_from(previous.image)
	var affected:=dirty.grow(REACH+8.)
	var urgent:=[]
	var retained:=[]
	for cell:Vector3i in order:
		if affected.has_point(Vector3(cell+anchor)+Vector3.ONE*.5):
			image.fill_rect(Rect2i(cell.x*3,1+cell.y+cell.z*WIDTH,3,1),Color(0,0,0,0))
			urgent.append(cell)
		else:
			retained.append(cell)
	order=urgent+retained
	cursor=0
	atlas.update(image)


func refresh(eye:Vector3,sun:Vector3,power:float,ambient:float,gain:float,climate:Vector3,lights:Array,budget:int) -> void:
	var next:=Vector3i((eye/2).floor())*2-Vector3i.ONE*(WIDTH>>1)
	if next!=anchor or not is_equal_approx(gain,exposure) or lamps!=lights:
		var reset:=not is_equal_approx(gain,exposure) or lamps!=lights
		var offset:=next-anchor
		var old:=image.duplicate()
		image.fill(Color(0,0,0,0))
		if not reset and offset.length_squared()<WIDTH*WIDTH:
			for z in WIDTH:
				var prior:=z+offset.z
				if prior<0 or prior>=WIDTH:
					continue
				var a:=Vector2i(maxi(0,offset.x),maxi(0,offset.y))
				var size:=Vector2i(WIDTH-absi(offset.x),WIDTH-absi(offset.y))
				image.blit_rect(old,Rect2i(a*Vector2i(3,1)+Vector2i(0,1+prior*WIDTH),size*Vector2i(3,1)),
					Vector2i(3*(a.x-offset.x),1+z*WIDTH+a.y-offset.y))
		anchor=next
		cursor=0
		lamps=lights.duplicate()
		exposure=gain
		image.set_pixel(0,0,Color(anchor.x,anchor.y,anchor.z,1))
	for j in budget:
		var cell:Vector3i=order[cursor]
		cursor=(cursor+1)%COUNT
		epoch+=int(cursor==0)
		var p:=Vector3(cell+anchor)+Vector3.ONE*.5
		var idx:=index_of(Vector3i(((p-origin)/spacing).floor()))
		if idx<0 or visibility[idx]!=0:
			continue
		var rgb:=Vector3.ZERO
		var axis:=Vector3.ZERO
		var mean:=0.
		var second:=0.
		for k in 4:
			var angle:=float(cursor*4+k+epoch*COUNT*4)*2.399963
			var y:=(k+.5)*.5-1.
			var dir:=Vector3(sqrt(1-y*y)*cos(angle),y,sqrt(1-y*y)*sin(angle))
			var hit:=trace(p,dir,REACH)
			rays+=1
			mean+=hit.y*.25
			second+=hit.y*hit.y*.25
			var i:=int(hit.x)
			if i<0:
				continue
			var n:=(Vector3(normals[i],normals[i+1],normals[i+2])-Vector3.ONE*128.).normalized()
			if n.is_zero_approx():
				n=-dir
			var at:=p+dir*maxf(0.,hit.y-.08)
			var sky:=index_of(Vector3i(((at-origin)/spacing).floor()))
			var visible:=float(sky>=0 and visibility[sky+1]>0)
			var tint:=Vector3(surface[i],surface[i+1],surface[i+2])/255.
			tint=tint.lerp(Vector3(.79,.85,.9),climate.y*maxf(n.y,0)*visible)*(1.-.22*climate.x*visible)
			var light:=Vector3(.8,.89,1.)*ambient*visible
			if n.dot(sun)>0 and trace(at,sun,REACH).x<0:
				light+=Vector3.ONE*power*n.dot(sun)*visible
			for lamp:Vector3 in lamps:
				var path:=lamp-at
				var dist:=path.length()
				if dist<8. and n.dot(path)>0. and trace(at,path.normalized(),dist).x<0:
					light+=Vector3(1.,.42,.13)*3.2*pow(1.-dist*.125,2.)*n.dot(path.normalized())
			var sample:=tint*light*(.25/(1.+.18*hit.y))
			rgb+=sample
			axis+=dir*sample.length()
		var x:=cell.x*3
		var row:=cell.y+cell.z*WIDTH+1
		var old:=image.get_pixel(x,row)
		var weight:=1./minf(8.,old.a+1.)
		var samples:=[Color(rgb.x,rgb.y,rgb.z,minf(8.,old.a+1.)),Color(axis.x,axis.y,axis.z,mean),Color(second,0,0,0)]
		for channel in 3:
			var value:=image.get_pixel(x+channel,row).lerp(samples[channel],weight)
			if channel==0:
				value.a=samples[0].a
			image.set_pixel(x+channel,row,value)
	atlas.update(image)

