extends RefCounted

# Split a completed indoor flood at door leaves, glazing and changes of
# storey. World-space apertures survive camera changes. Incomplete floods
# leave the conservative decision to Godot's frustum and depth occluders.
const SCREEN := Rect2(-1,-1,2,2)
var graph: Graph
var building: Graph
var pending: Graph
var task := -1
var visible := {}
var reached_pages := {}
var last := Transform3D.IDENTITY
var last_lens := Vector2.ZERO
var revision := 0
var obsolete := false


# No scene access from the worker. The snapshot owns just the classified
# cells of the current connected component, including transparent windows.
class Graph:
	var flags: Dictionary
	var center: Vector3i
	var origin := -1
	var regions := {}
	var edges := []
	var contents := []
	const Rooms = preload("res://scripts/room_cell.gd")

	func _init(cells: Dictionary, at: Vector3i) -> void:
		flags = cells
		center = at

	func assemble() -> void:
		var openings := {}
		for tile: Vector3i in flags:
			if regions.has(tile):
				continue
			var current := edges.size()
			var group := {}
			edges.append([])
			contents.append(group)
			regions[tile] = current
			var queue: Array[Vector3i] = [tile]
			var index := 0
			while index<queue.size():
				var p := queue[index]
				index += 1
				group[Vector3i(p.x>>3,p.y>>3,p.z)] = true
				var a: int = flags[p]
				for d: Vector3i in Rooms.STEPS:
					var q := p+d
					var b: int = flags.get(q,0)
					if not b or (d.z<0 and not a&Rooms.SHAFT) or (d.z>0 and not b&Rooms.SHAFT):
						continue
					if d.z or ((a^b)&(Rooms.LEAF|Rooms.GLASS)):
						if d.x+d.y+d.z>0:
							openings.get_or_add(d,[]).append(p)
						continue
					if not regions.has(q):
						regions[q] = current
						queue.append(q)
		for d: Vector3i in openings:
			var planes := {}
			for p: Vector3i in openings[d]:
				var a: int = regions[p]
				var b: int = regions[p+d]
				if a==b:
					continue
				var id := Vector3i(a,b,p[d.max_axis_index()])
				var uv := Vector2i(p.y if d.x else p.x,p.y if d.z else p.z)
				planes.get_or_add(id,{})[uv] = true
			for plane: Vector3i in planes:
				merge_openings(d,plane,planes[plane])
		origin = regions[center]
		flags = {}

	# Greedily cover each coplanar run with rectangles, never filling a
	# missing tile. Each rectangle is traversable in either direction.
	func merge_openings(d: Vector3i, plane: Vector3i, tiles: Dictionary) -> void:
		var keys := tiles.keys()
		keys.sort()
		for first: Vector2i in keys:
			if not tiles.has(first):
				continue
			var width := 1
			while tiles.has(first+Vector2i(width,0)):
				width += 1
			var height := 1
			while tiles.has(first+Vector2i(0,height)):
				var whole := true
				for x in width:
					if not tiles.has(first+Vector2i(x,height)):
						whole = false
						break
				if not whole:
					break
				height += 1
			for y in height:
				for x in width:
					tiles.erase(first+Vector2i(x,y))
			var horizontal := Vector3.BACK if d.x else Vector3.RIGHT
			var vertical := Vector3.BACK if d.z else Vector3.UP
			var c := Vector3(d.x,d.z,d.y)*(plane.z+1.)
			c += horizontal*(first.x+width*.5)+vertical*(first.y+height*.5)
			var u := horizontal*(width*.5+.02)
			var v := vertical*(height*.5+.02)
			var corners := PackedVector3Array([c-u-v,c-u+v,c+u+v,c+u-v])
			edges[plane.x].append([plane.y,corners])
			edges[plane.y].append([plane.x,corners])


func build(rooms, cells: Dictionary) -> void:
	graph = null
	obsolete = true
	reached_pages = rooms.reached_pages.duplicate()
	visible = reached_pages
	revision += 1
	pending = Graph.new(cells,rooms.center) if rooms.enclosed else null
	dispatch()


func dispatch() -> void:
	if task<0 and pending:
		building = pending
		obsolete = false
		pending = null
		task = WorkerThreadPool.add_task(building.assemble,false,"Indoor openings")


func close() -> void:
	if task>=0:
		WorkerThreadPool.wait_for_task_completion(task)
		task = -1


func collect() -> void:
	if task<0 or not WorkerThreadPool.is_task_completed(task):
		return
	close()
	if not obsolete:
		graph = building
		last_lens = Vector2.ZERO
	building = null
	dispatch()


func project(corners: PackedVector3Array, view: Transform3D, lens: Vector2) -> Rect2:
	var near := 0
	var rect := Rect2()
	var first := true
	for corner in corners:
		var p := view*corner
		if p.z>-.06:
			near += 1
			if p.z<=.06:
				return SCREEN
			continue
		var screen := Vector2(p.x,p.y)*lens/(-p.z)
		rect = Rect2(screen,Vector2.ZERO) if first else rect.expand(screen)
		first = false
	if near==4:
		return Rect2()
	# A crossing of the near plane seeds both sides of the doorway.
	return SCREEN if near else rect.grow(.006)


func update(camera: Camera3D) -> void:
	collect()
	if not graph or graph.origin<0:
		return
	var eye := camera.global_transform
	var projection := camera.get_camera_projection()
	var lens := Vector2(projection.x.x,projection.y.y)
	if last==eye and last_lens==lens:
		return
	last = eye
	last_lens = lens
	var view := eye.affine_inverse()
	var queue := [[graph.origin,SCREEN]]
	var windows := {}
	var pages := {}
	var visits := 0
	var budget := Time.get_ticks_usec()+500
	var count := 0
	while not queue.is_empty():
		var work: Array = queue.pop_back()
		var cell: int = work[0]
		var window: Rect2 = work[1]
		var spans: Array = windows.get_or_add(cell,[])
		var inside := false
		for old: Rect2 in spans:
			if old.encloses(window):
				inside = true
				break
		if inside:
			continue
		if spans.size()>=4:
			for old: Rect2 in spans:
				window = window.merge(old)
			spans.clear()
		spans.append(window)
		pages.merge(graph.contents[cell])
		count += 1
		if count>=512 or visits>=2048 or Time.get_ticks_usec()>=budget:
			# Retain only unresolved branches. Do not reopen a neighbouring
			# portal rejected earlier by the current camera.
			var remainder := []
			for item in queue:
				remainder.append(item[0])
			for edge in graph.edges[cell]:
				remainder.append(edge[0])
			while not remainder.is_empty():
				var region: int = remainder.pop_back()
				if windows.has(region):
					continue
				windows[region] = []
				pages.merge(graph.contents[region])
				for edge in graph.edges[region]:
					remainder.append(edge[0])
			break
		for edge in graph.edges[cell]:
			visits += 1
			var clipped := window.intersection(project(edge[1],view,lens))
			if clipped.has_area():
				var entry := [edge[0],clipped]
				var index := queue.bsearch_custom(entry,smaller)
				queue.insert(index,entry)
	if visible!=pages:
		visible = pages
		revision += 1


func smaller(a: Array,b: Array) -> bool:
	return a[1].get_area()<b[1].get_area()
