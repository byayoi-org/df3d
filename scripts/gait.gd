extends RefCounted

# Pose sampling follows projected displacement. The actor root always
# follows the stream. Only the skinned child is displaced to meet the floor.
var age := 0.
var interval := 0.
var previous := {}
var target := {}
var origin := Vector3.ZERO
var destination := Vector3.ZERO
var floor_level := 0.
var soles := Vector2.ZERO
var contacts := PackedFloat32Array()
var distance := 0.
var elapsed := 0.


func height(map, foot: Vector3, layer: int) -> float:
	var x := floori(foot.x)
	var y := floori(foot.z)
	var info: Array = map.tile_info(x,y,layer)
	if info[0]!="RAMP":
		return 0.
	var fraction := foot-Vector3(x,layer,y)
	if map.Ramps.built(info):
		return map.Ramps.height(map.ramp_profile(x,y,layer)&map.Ramps.HIGH,fraction)
	var dir: Vector2i = map.CARDINAL[map.climb(x,y,layer)]
	return clampf(.5+Vector2(fraction.x-.5,fraction.z-.5).dot(Vector2(dir)),0.,1.)


func advance(actor: Dictionary, map, metres: float, dt: float, step: float, person: bool, animator) -> void:
	var node: Node3D = actor.node
	if not node.get_child_count():
		return
	var rig := node.get_child(0) as Skeleton3D
	if not rig or not rig.visible:
		return
	age += dt
	elapsed += dt
	distance += metres
	if step==0. or age>=interval or target.is_empty():
		var span := 0.146*rig.scale.x if person else minf(.16,rig.get_meta(&"gait").height*rig.scale.y*.41)
		var side := node.basis.x*span
		var layer := roundi(actor.target.y)
		var feet := Vector2(height(map,node.position-side,layer),height(map,node.position+side,layer))
		var floor_y := minf(feet.x,feet.y)
		if not person:
			var gait: Dictionary = rig.get_meta(&"gait")
			var old := contacts
			contacts = PackedFloat32Array()
			if gait.pairs:
				floor_y = INF
				for i in 2*gait.pairs:
					var pivot: Vector3 = gait.origins[5+i*3]
					var place := node.position+node.basis*(pivot*rig.scale)
					var ground := height(map,place,layer)
					floor_y = minf(floor_y,ground)
					contacts.append(ground)
				for i in contacts.size():
					contacts[i] = (contacts[i]-floor_y)/maxf(.01,rig.scale.y)
				if contacts!=old:
					actor.stance = Vector2.INF
		soles = (feet-Vector2.ONE*floor_y)/maxf(.01,rig.scale.y)
		if step>0.:
			previous.clear()
			origin = rig.position
			if person:
				for i in [1,2,3,4,6,7,8,10,11,12,13,14,31,32]:
					previous[i] = rig.get_bone_pose_rotation(i)
			else:
				for i in rig.get_bone_count():
					previous[i] = rig.get_bone_pose_rotation(i)
		rig.position.y -= floor_level
		animator.stride(actor,distance,elapsed,soles)
		floor_level = floor_y
		rig.position.y += floor_level
		if step>0.:
			destination = rig.position
			for i in previous:
				target[i] = rig.get_bone_pose_rotation(i)
		else:
			target.clear()
		age = 0.
		interval = step
		elapsed = 0.
		distance = 0.
	if interval>0.:
		var t := clampf((age+dt)/interval,0.,1.)
		for i in target:
			var a: Quaternion = previous[i]
			rig.set_bone_pose_rotation(i,a.slerp(target[i],t))
		rig.position = origin.lerp(destination,t)
