extends "res://scripts/engraving_pattern.gd"

# The outline engine is shared with clothing and stone engravings. The host
# supplies a fitted basis. Everything is clipped to the receiving panel.
const Model = preload("res://scripts/buildings/mesh.gd")
var model := Model.new()


func strand(points: Array, thickness := .045) -> void:
	var last := Vector3.ZERO
	for i in points.size():
		var point: Vector2 = points[i]
		var q := center + scale * (point * Vector2(mirror,1)).rotated(angle)
		var p := Vector3(clampf(q.x,-1,1),clampf(q.y,-1,1),.0)*42
		if i and last.distance_squared_to(p)>.002:
			model.beam(last,p,maxf(.63,scale*thickness*39),1.9,Model.BODY,.16)
		last = p


func carve(kind: int, image: Dictionary) -> Dictionary:
	match kind:
		0,1,9:
			if image:
				picture(image,Vector2.ZERO,1.0)
		2:
			for s in [-1,1]:
				model.box(Vector3(47*s,0,0),Vector3(6,100,3),Model.BODY,.72)
				model.box(Vector3(0,47*s,0),Vector3(88,6,3),Model.BODY,.72)
				for t in [-1,1]:
					model.stud(Vector3(47*s,47*t,1.5),2,Model.BODY)
		3,7,8:
			model.box(Vector3.ZERO,Vector3(97,97,1.2),Model.BODY,.4)
		4:
			model.stud(Vector3(0,32,0),8,Model.BODY)
			model.rim(Vector3(0,0,6),Vector3.BACK,35,6,5,Model.BODY,28)
		5:
			model.rod(Vector3.ZERO,Vector3.BACK*33,20,Model.BODY,12,3.0)
	if model.count == 0:
		return {"bytes":0,"streams":[]}
	var data := model.tool.commit_to_arrays()
	return {"bytes":model.count*44+data[Mesh.ARRAY_INDEX].size()*4,"streams":[data]}
