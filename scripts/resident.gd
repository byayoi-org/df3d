extends RefCounted

const Wardrobe = preload("res://scripts/wardrobe.gd")
const Accessory = preload("res://scripts/accessory.gd")
const Embroidery = preload("res://scripts/embroidery.gd")
const ARM_ROTATIONS := {13: 22.0, 31: -22.0}
const CHILD := 103
const BABY := 104
var trim_material := ShaderMaterial.new()
var trim_meshes := {}
var skin := Skin.new()
var rest: Array[Transform3D] = []
var parents := PackedInt32Array()
var names := PackedStringArray()


func bone(label: String, parent: int, pivot: Vector3) -> void:
	var absolute := Transform3D(Basis.IDENTITY,pivot*.001)
	skin.add_bind(rest.size(),absolute.inverse())
	rest.append(skin.get_bind_pose(parent)*absolute if parent>=0 else absolute)
	parents.append(parent)
	names.append(label)


func initialize() -> void:
	trim_material.shader = preload("res://shaders/resident_trim.gdshader")
	bone("root",-1,Vector3.ZERO)
	bone("pelvis",0,Vector3(0,963,-15))
	for s in [-1,1]:
		var side := "left_" if s<0 else "right_"
		bone(side+"hip",1,Vector3(101*s,913,-16))
		bone(side+"knee",rest.size()-1,Vector3(152*s,528,-15))
		bone(side+"ankle",rest.size()-1,Vector3(152*s,115,-65))
		bone(side+"toe",rest.size()-1,Vector3(152*s,37,83))
	bone("spine",1,Vector3(0,1070,-18))
	bone("chest",10,Vector3(0,1334,-24))
	bone("head",11,Vector3(0,1536,-38))
	for s in [-1,1]:
		var side := "left_" if s<0 else "right_"
		bone(side+"shoulder",11,Vector3(183*s,1430,-68))
		bone(side+"elbow",rest.size()-1,Vector3(365*s,1210,-112))
		bone(side+"wrist",rest.size()-1,Vector3(513*s,1052,-81))
		var palm := rest.size()-1
		for finger in 5:
			for j in 3:
				bone(side+"digit_%d_%d"%[finger,j],palm if j==0 else rest.size()-1,Wardrobe.digit(s,finger,j))


func add_part(skeleton: Skeleton3D, key: String, mesh: Mesh) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.name = key
	instance.mesh = mesh
	instance.skin = skin
	instance.skeleton = NodePath("..")
	skeleton.add_child(instance)
	return instance


func turn(skeleton: Skeleton3D, bone: int, axis: Vector3, degrees: float) -> void:
	var parent := skeleton.get_bone_parent(bone)
	var local := (skin.get_bind_pose(parent).basis * axis).normalized()
	var rotation := Quaternion(local, deg_to_rad(degrees))
	skeleton.set_bone_pose_rotation(bone, rotation * skeleton.get_bone_pose_rotation(bone))


func relax(skeleton: Skeleton3D) -> void:
	# Neutral resting pose for every resident.
	for side in 2:
		var offset := side*18
		var sign_x := 1 if side == 0 else -1
		var bend := 17
		turn(skeleton, 13+offset, Vector3.BACK, 3*sign_x)
		turn(skeleton, 13+offset, Vector3.RIGHT, bend*.36)
		turn(skeleton, 14+offset, Vector3.RIGHT, -bend)
		for first in [19,22,25,28]:
			turn(skeleton, first+offset, Vector3.BACK, 9*sign_x)
			turn(skeleton, first+offset+1, Vector3.BACK, 22*sign_x)
			turn(skeleton, first+offset+2, Vector3.BACK, 14*sign_x)


func tint(rgb: int, w := 0.0) -> Vector4:
	if rgb < 0:
		rgb = 0x808080
	return Vector4((rgb>>16 & 255)/255.0,(rgb>>8 & 255)/255.0,(rgb & 255)/255.0,w)


func part(skeleton: Skeleton3D, label: String, key: String) -> MeshInstance3D:
	var fit: int = skeleton.get_meta("fit",0)
	var cache_key := key+"@"+str(fit)
	if not trim_meshes.has(cache_key):
		trim_meshes[cache_key] = Wardrobe.new().build(key,trim_material,fit)
	return add_part(skeleton,label,trim_meshes[cache_key])


func head(skeleton: Skeleton3D, look: Dictionary, complexion: Vector4) -> void:
	var hair := tint(look.get("hair_color",-1))
	var face := part(skeleton,"face","face")
	face.set_instance_shader_parameter("hair",hair)
	face.set_instance_shader_parameter("skin_tone",complexion)
	face.set_instance_shader_parameter("iris",tint(look.get("iris",-1)))
	var fibre := Vector4.ZERO
	var ear_lobe := 0.0
	if look.has("contour"):
		var c: PackedByteArray = look.contour
		face.set_instance_shader_parameter("jaw",Vector4(c[0],c[1],c[2],c[3])*.01-Vector4.ONE)
		face.set_instance_shader_parameter("brows",Vector4(c[6],c[7],c[8],c[9])*.01-Vector4.ONE)
		fibre = Vector4(c[10]*.01-1,c[11]*.01-1,c[12]*.01-1,0)
		ear_lobe = c[13]*.01-1
	if look.has("face"):
		var f: PackedByteArray = look.face
		face.set_instance_shader_parameter("eyes",Vector4(f[0],f[1],f[2],f[3])*.01-Vector4.ONE)
		face.set_instance_shader_parameter("nose",Vector4(f[5],f[6],f[7],f[8])*.01-Vector4.ONE)
		face.set_instance_shader_parameter("shape",Vector4(f[4]*.01-1,f[9]*.01-1,skeleton.get_meta("fit"),ear_lobe))
	for area in ["hair","beard","moustache","sideburns"]:
		var style: Vector2i = look.get(area, Vector2i(-1,0))
		if style.x == 4 or style.y <= 0:
			continue
		# Cache nearby lengths together. A value of -1 means unstyled.
		var length := maxi(1,snappedi(mini(style.y,1000),5))
		var key := "%s-%d-%d" % [area,style.x if style.x >= 0 else 5,length]
		var strands := part(skeleton,area,key)
		strands.set_instance_shader_parameter("hair",hair)
		if area == "hair":
			strands.set_instance_shader_parameter("fibre",fibre)


func finish_for(item: Dictionary) -> int:
	match item.get("material",""):
		"THREAD": return 1
		"HAIR","WOOL","FUR": return 2
		"SILK": return 3
		"LEATHER": return 4
	return 5 if item.get("mat_type",-1)==0 else 0


func cloth(instance: MeshInstance3D, item: Dictionary) -> void:
	var finish := finish_for(item)
	var color: int = item.dye if item.dye >= 0 else item.base
	if item.cover >= 0:
		color = item.cover
	instance.set_instance_shader_parameter("dye",tint(color,finish))
	instance.set_instance_shader_parameter("craft",Vector4(item.quality,item.wear,item.cloth_quality,item.thread_quality))
	instance.set_instance_shader_parameter("tailoring",Vector4(item.dye_quality,float(item.type=="ITEM_ARMOR_MAIL_SHIRT"),
		float(item.type.begins_with("ITEM_ARMOR_") or "SKIRT" in item.type),float(item.dye>=0)))
	if item.bands >= 0:
		instance.set_instance_shader_parameter("band",tint(item.bands,1))


func decorate(skeleton: Skeleton3D, host: MeshInstance3D, item: Dictionary) -> void:
	var details: Array = item.get("decorations",[])
	var images := 0
	var rings := 0
	for detail in details:
		if detail.kind in [0,1] and not detail.image.is_empty():
			images += 1
	var image_index := 0
	for i in details.size():
		var detail: Dictionary = details[i]
		if detail.kind in [2,3] and detail.shape.is_empty():
			continue # actual covering and bands already applied to host
		if detail.kind in [0,1] and detail.image.is_empty():
			continue # unresolved art must never be replaced with another design
		var idx := rings if detail.kind==4 else image_index
		var renderer := Embroidery.new()
		var mesh := renderer.build_relief(item,detail,host.mesh,idx,maxi(1,images),trim_material,skeleton,skin)
		if detail.kind==4:
			rings+=1
		elif detail.kind in [0,1]:
			image_index+=1
		if not mesh:
			continue
		var relief := add_part(skeleton,"detail_%s_%s"%[item.id,i],mesh)
		relief.set_meta("parent_item",item.id)
		relief.set_meta("design",detail)
		var finish := finish_for(detail)
		relief.set_instance_shader_parameter("dye",tint(detail.dye if detail.dye>=0 else detail.base,finish))
		relief.set_instance_shader_parameter("craft",Vector4(detail.quality,item.wear,detail.cloth_quality,detail.dye_quality))


func dress(skeleton: Skeleton3D, look: Dictionary, complexion: Vector4) -> void:
	var layers: Array = look.get("worn",[]).duplicate()
	layers.sort_custom(func(a,b): return a.layer < b.layer)
	var hands := {}
	var feet := {}
	var torso := false
	var long_sleeves := false
	var legs := false
	var headwear := false
	var slots := {}
	for item in layers:
		var kind: String = item.type
		if kind.begins_with("item_"):
			var name_key: String = kind+"_"+item.part
			var slot: int = slots.get(name_key,0)
			slots[name_key] = slot+1
			var shape: Vector4 = skeleton.get_node("face").get_instance_shader_parameter("shape")
			var mesh := Accessory.new().build(item,trim_material,slot,skin,headwear,
				skeleton.has_node("beard"),skeleton.has_node("hair"),shape)
			if mesh:
				var ornament := add_part(skeleton,name_key if not slot else name_key+"_"+str(slot),mesh)
				ornament.set_meta("item_id",item.id)
				cloth(ornament,item)
				decorate(skeleton,ornament,item)
			continue
		if kind.begins_with("ITEM_HELM_"):
			headwear = true
		var side := 0
		if kind.begins_with("ITEM_GLOVES_"):
			if item.part not in ["LH","RH"]:
				continue
			side = 1 if item.part == "LH" else -1
			hands[side] = item
		elif kind.begins_with("ITEM_SHOES_"):
			if item.part not in ["LF","RF"]:
				continue
			side = 1 if item.part == "LF" else -1
			if not kind.ends_with("SANDAL"):
				feet[side] = true
		elif kind.begins_with("ITEM_ARMOR_") and kind not in ["ITEM_ARMOR_CLOAK","ITEM_ARMOR_CAPE"]:
			torso = true
			long_sleeves = long_sleeves or item.upper > 1
		elif kind.begins_with("ITEM_PANTS_"):
			legs = legs or (item.lower > 1 and not "SKIRT" in kind)
		var key := "%s|%d|%d|%d|%d" % [kind,item.layer,item.upper,item.lower,side]
		var garment := part(skeleton,kind+"_"+item.part,key)
		garment.set_meta("item_id",item.id)
		cloth(garment,item)
		decorate(skeleton,garment,item)
	# Keep the base figure simple when the game reports uncovered body parts.
	if not torso:
		part(skeleton,"body","body|0|0|0|0")
	if not long_sleeves:
		part(skeleton,"arms","arms|0|0|0|0").set_instance_shader_parameter("skin_tone",complexion)
	if not legs:
		part(skeleton,"legs","legs|0|0|0|0").set_instance_shader_parameter("skin_tone",complexion)
	for side in [-1,1]:
		if not feet.has(side):
			part(skeleton,"foot_%s"%side,"foot|0|0|0|%d"%side).set_instance_shader_parameter("skin_tone",complexion)
		var hand := part(skeleton,"hand_%s"%side,"hand|0|0|0|%d"%side)
		if hands.has(side):
			cloth(hand,hands[side])
		else:
			hand.set_instance_shader_parameter("dye",Vector4(complexion.x,complexion.y,complexion.z,-1))


func make(short_body: bool, look := {}) -> Node3D:
	var figure := Node3D.new()
	var skeleton := Skeleton3D.new()
	figure.add_child(skeleton)
	for index in rest.size():
		skeleton.add_bone(names[index])
		skeleton.set_bone_parent(index, parents[index])
		skeleton.set_bone_rest(index, rest[index])
	skeleton.reset_bone_poses()
	for index in ARM_ROTATIONS:
		turn(skeleton, index, Vector3.BACK, ARM_ROTATIONS[index])
	var height := clampf(look.get("height",100)*.01,.7,1.3)
	var breadth := clampf(look.get("breadth",100)*.01,.7,1.3)
	var bulk := clampf(look.get("bulk",100)*.01,.65,1.7)
	var growth := pow(clampf(look.get("growth",100)*.01,.05,1),1.0/3)
	# Preserve distinct silhouettes below the .76 tile slab. Both sexes use
	# the same growth curve and the same inventory rules.
	var sex: int = look.get("sex",-1)
	var fit := 0 if growth<.85 else (1 if sex==1 else (-1 if sex==0 else 0))
	skeleton.set_meta("fit",fit)
	var width := (.364 if short_body else .333)*lerpf(1,breadth,.58)*pow(bulk,.20)
	var tall := (.235 if short_body else .324)*lerpf(1,height,.28)
	var depth := (.34 if short_body else .314)*pow(bulk,.20)
	skeleton.scale = Vector3(width*(1.+fit*.047),minf(.335,tall),depth)*growth
	skeleton.set_bone_pose_scale(10,Vector3(1.07 if short_body else 1.0,1,1))
	var lift := skin.get_bind_pose(skeleton.get_bone_parent(12)).basis * Vector3.UP
	skeleton.set_bone_pose_position(12,rest[12].origin+lift.normalized()*.055)
	var head_size := Vector3(1.65,1.19,1.22) if short_body else Vector3(1.29,1.23,1.20)
	if look.has("contour"):
		head_size.x *= look.contour[5]*.01
		head_size.y *= look.contour[4]*.01
	skeleton.set_bone_pose_scale(12,head_size*(1.0+.35*(1-growth)))
	relax(skeleton)
	var complexion := tint(look.get("skin",-1))
	head(skeleton,look,complexion)
	dress(skeleton,look,complexion)
	skeleton.position.y = .008*skeleton.scale.y
	return figure


# Distance advances the gait. Interpolate toward the captured dressed rest
# pose on a stop, so two successive samples at the same DF cell never slide.
func stride(actor: Dictionary, distance: float, dt: float, lod_distance: float) -> void:
	var rig_node: Skeleton3D = actor.node.get_child(0) as Skeleton3D
	if not rig_node:
		return
	var weight: float = actor.get("stride_weight",0.0)
	if distance<.0001 and weight<=0.0:
		return
	var phase: float = actor.get("stride_phase",0.0)
	var length := maxf(.15,rig_node.scale.y*1.72)
	phase = fmod(phase + TAU*distance/length,TAU)
	weight = move_toward(weight,clampf(distance/maxf(.001,dt)*1.7,0.0,1.0),dt*8.0)
	actor.stride_phase = phase
	actor.stride_weight = weight
	actor.pose_age = actor.get("pose_age",0.0)+dt
	if weight>0 and actor.pose_age < (.1 if lod_distance>25 else (.05 if lod_distance>10 else .0)):
		return
	actor.pose_age = 0.0
	if not actor.has("neutral"):
		actor.neutral = {}
		for joint in [2,3,4,6,7,8,13,14,31,32]:
			actor.neutral[joint] = rig_node.get_bone_pose_rotation(joint)
	for joint in actor.neutral:
		rig_node.set_bone_pose_rotation(joint,actor.neutral[joint])
	for side in 2:
		var hip := 2+4*side
		var shoulder := 13+18*side
		var a := phase+PI*side
		var swing := sin(a)
		var bend := maxf(0.0,cos(a))
		var thigh := (-24.0*swing-11.0*bend)*weight
		var knee := (3.0+37.0*bend*bend)*weight
		turn(rig_node,hip,Vector3.RIGHT,thigh)
		turn(rig_node,hip+1,Vector3.RIGHT,knee)
		turn(rig_node,hip+2,Vector3.RIGHT,-thigh-knee+6*bend*weight)
		turn(rig_node,shoulder,Vector3.RIGHT,17*swing*weight)
		turn(rig_node,shoulder+1,Vector3.RIGHT,-8*bend*weight)
	rig_node.position.y = rig_node.scale.y*(.008-.036*sin(phase)*sin(phase)*weight)
