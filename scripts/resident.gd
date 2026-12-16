extends RefCounted

const Wardrobe = preload("res://scripts/wardrobe.gd")
const Accessory = preload("res://scripts/accessory.gd")
const Embroidery = preload("res://scripts/embroidery.gd")
const ARM_ROTATIONS := {13: 22.0, 31: -22.0}
const CHILD := 103
const BABY := 104
var trim_material := ShaderMaterial.new()
var trim_meshes := {}
var pending := {}
var jobs := preload("res://scripts/model_jobs.gd").new()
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
	bone("head",Wardrobe.CHEST,Vector3(0,1536,-38))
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


func turn(skeleton: Skeleton3D, bone_index: int, axis: Vector3, degrees: float) -> void:
	var parent := skeleton.get_bone_parent(bone_index)
	var local := (skin.get_bind_pose(parent).basis * axis).normalized()
	var rotation := Quaternion(local, deg_to_rad(degrees))
	skeleton.set_bone_pose_rotation(bone_index, rotation * skeleton.get_bone_pose_rotation(bone_index))


func relax(skeleton: Skeleton3D, look: Dictionary) -> void:
	# Neutral resting pose for every resident.
	for side in 2:
		var offset := side*18
		var sign_x := 1 if side == 0 else -1
		var grasp := 0.
		for item in look.get("worn",[]):
			if item.part==("RH" if side==0 else "LH") and item.type in ["item_goblet","item_bucket","item_flask","item_book","item_bag","item_tool"]:
				grasp = .58 if item.type=="item_book" else 1.
		var bend := 17.+grasp*42.
		turn(skeleton,16+offset,Vector3.UP,-34.*grasp*sign_x)
		turn(skeleton,17+offset,Vector3.BACK,28.*grasp*sign_x)
		turn(skeleton, 13+offset, Vector3.BACK, 3*sign_x)
		turn(skeleton, 13+offset, Vector3.RIGHT, bend*.36)
		turn(skeleton, 14+offset, Vector3.RIGHT, -bend)
		for first in [19,22,25,28]:
			turn(skeleton, first+offset, Vector3.BACK, (9+49*grasp)*sign_x)
			turn(skeleton, first+offset+1, Vector3.BACK, (22+51*grasp)*sign_x)
			turn(skeleton, first+offset+2, Vector3.BACK, (14+22*grasp)*sign_x)


func tint(rgb: int, w := 0.0) -> Vector4:
	if rgb < 0:
		rgb = 0x808080
	return Vector4((rgb>>16 & 255)/255.0,(rgb>>8 & 255)/255.0,(rgb & 255)/255.0,w)


func part(skeleton: Skeleton3D, label: String, key: String) -> MeshInstance3D:
	var fit: int = skeleton.get_meta("fit",0)
	var cache_key := key+"@"+str(fit)
	if trim_meshes.has(cache_key):
		return add_part(skeleton,label,trim_meshes[cache_key])
	var target := add_part(skeleton,label,null)
	skeleton.set_meta(&"pending",int(skeleton.get_meta(&"pending",0))+1)
	skeleton.visible = false
	if not pending.has(cache_key):
		pending[cache_key] = []
		var tailor := Wardrobe.new()
		jobs.enqueue(cache_key,tailor.tailor.bind(key,fit),publish_part.bind(cache_key,key))
	pending[cache_key].append(weakref(target))
	return target


func publish_part(packet: Dictionary, cache_key: String, key: String) -> void:
	var mesh: ArrayMesh
	if not packet.meshes.is_empty():
		mesh = Wardrobe.upload(key,trim_material,packet)
		trim_meshes[cache_key] = mesh
	for ref: WeakRef in pending[cache_key]:
		var target := ref.get_ref() as MeshInstance3D
		if not target or not target.is_inside_tree():
			continue
		target.mesh = mesh
		var skeleton := target.get_parent() as Skeleton3D
		if mesh and target.has_meta(&"decoration"):
			decorate(skeleton,target,target.get_meta(&"decoration"))
			target.remove_meta(&"decoration")
		var left := int(skeleton.get_meta(&"pending"))-1
		skeleton.set_meta(&"pending",left)
		skeleton.visible = left==0
	pending.erase(cache_key)
	if trim_meshes.size()>384:
		trim_meshes.erase(trim_meshes.keys()[0])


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
		var shape := Vector4(f[4]*.01-1,f[9]*.01-1,skeleton.get_meta("fit"),ear_lobe)
		skeleton.set_meta(&"face_shape",shape)
		face.set_instance_shader_parameter("shape",shape)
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
	if not host.mesh:
		host.set_meta(&"decoration",item)
		return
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
		renderer.fit_panel(item,host.mesh,skeleton,skin)
		var host_data: Dictionary = host.mesh.get_meta(&"ray_skin")
		var build_detail := renderer.build_relief.bind(detail,host_data,idx,maxi(1,images))
		if detail.kind==4:
			rings+=1
		elif detail.kind in [0,1]:
			image_index+=1
		var relief := add_part(skeleton,"detail_%s_%s"%[item.id,i],null)
		var work_key := "detail_"+str(relief.get_instance_id())
		jobs.enqueue(work_key,build_detail,finish_detail.bind(weakref(relief)))
		relief.set_meta("parent_item",item.id)
		relief.set_meta("design",detail)
		var finish := finish_for(detail)
		relief.set_instance_shader_parameter("dye",tint(detail.dye if detail.dye>=0 else detail.base,finish))
		relief.set_instance_shader_parameter("craft",Vector4(detail.quality,item.wear,detail.cloth_quality,detail.dye_quality))


func finish_detail(packet: Dictionary, relief_ref: WeakRef) -> void:
	var instance := relief_ref.get_ref() as MeshInstance3D
	if instance and not packet.meshes.is_empty():
		instance.mesh = Wardrobe.upload("detail",trim_material,packet)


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
			var shape: Vector4 = skeleton.get_meta(&"face_shape",Vector4.ZERO)
			var label: String = name_key if not slot else name_key+"_"+str(slot)
			var beard := skeleton.has_node("beard")
			var hair := skeleton.has_node("hair")
			var cache_key := str([label,item.get("parent",""),slot,headwear,beard,hair,shape])
			var ornament := add_part(skeleton,label,trim_meshes.get(cache_key))
			if not ornament.mesh:
				var maker := Accessory.new()
				if not pending.has(cache_key):
					pending[cache_key] = []
					jobs.enqueue(cache_key,maker.build.bind(item,slot,headwear,beard,hair,shape),publish_part.bind(cache_key,kind))
				pending[cache_key].append(weakref(ornament))
				skeleton.set_meta(&"pending",int(skeleton.get_meta(&"pending",0))+1)
				skeleton.visible = false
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
	skeleton.set_bone_pose_position(Wardrobe.HEAD,rest[Wardrobe.HEAD].origin+Vector3.UP*.055)
	var head_size := Vector3(1.65,1.19,1.22) if short_body else Vector3(1.29,1.23,1.20)
	if look.has("contour"):
		head_size.x *= look.contour[4]*.01
		head_size.y *= look.contour[5]*.01
	skeleton.set_bone_pose_scale(Wardrobe.HEAD,head_size*(1.0+.35*(1-growth)))
	relax(skeleton,look)
	var complexion := tint(look.get("skin",-1))
	head(skeleton,look,complexion)
	dress(skeleton,look,complexion)
	skeleton.position.y = .008*skeleton.scale.y
	return figure


# The stream continues to own the unit root. Store the fitted furniture
# transform in tile coordinates and move only the visual skeleton.
func supported_pose(actor: Dictionary, support: Array) -> bool:
	if support.is_empty() and not actor.has("support"):
		return false
	var node: Node3D = actor.node
	var rig := node.get_child(0) as Skeleton3D
	if not rig or not rig.visible:
		return false
	if actor.get("support",[])!=support:
		actor.gait = preload("res://scripts/gait.gd").new()
		actor.stride_weight = 0.
		actor.stance = Vector2.INF
		actor.appearance_revision = actor.get("appearance_revision",0)+1
		rig.basis = Basis.from_scale(rig.scale.abs())
		rig.position = Vector3.ZERO
		stride(actor,0.,.016,Vector2.ZERO)
		if support.is_empty():
			actor.erase("support")
			return false
		actor.support = support
		var lying: bool = support[2]
		for side in 2:
			var hip := 2+side*4
			var shoulder := 13+side*18
			turn(rig,hip,Vector3.RIGHT,-8. if lying else -87.)
			turn(rig,hip+1,Vector3.RIGHT,14. if lying else 91.)
			turn(rig,hip+2,Vector3.RIGHT,-6. if lying else -4.)
			turn(rig,shoulder,Vector3.RIGHT,-10. if lying else -23.)
			turn(rig,shoulder+1,Vector3.RIGHT,-19. if lying else -42.)
		turn(rig,12,Vector3.RIGHT,7. if lying else 11.)
	var pose: Transform3D = support[1]
	var scale := rig.scale.abs()
	var basis := pose.basis.orthonormalized()
	var anchor: Vector3
	if support[2]:
		anchor = pose*Vector3(0,.352,-.65)+basis.z*(scale.y*1.675)+Vector3.UP*(scale.z*.162)
		basis = basis*Basis(Vector3.RIGHT,-PI*.5)
	else:
		anchor = pose*Vector3(0,.45,.044)-Vector3.UP*(scale.y*.819)
	rig.transform = node.transform.affine_inverse()*Transform3D(basis.scaled_local(scale),actor.target+anchor)
	return true


# Distance advances the gait. Interpolate toward the captured dressed rest
# pose on a stop, so two successive samples at the same DF cell never slide.
func stride(actor: Dictionary, distance: float, dt: float, soles: Vector2) -> void:
	var rig_node: Skeleton3D = actor.node.get_child(0) as Skeleton3D
	if not rig_node or not rig_node.visible:
		return
	var weight: float = actor.get("stride_weight",0.0)
	if distance<.0001 and weight<=0.0 and actor.get("stance",Vector2.ZERO)==soles:
		return
	actor.stance = soles
	var phase: float = actor.get("stride_phase",0.0)
	var length := maxf(.15,rig_node.scale.y*1.72)
	phase = fmod(phase + TAU*distance/length,TAU)
	weight = move_toward(weight,clampf(distance/maxf(.001,dt)*1.7,0.0,1.0),dt*8.0)
	actor.stride_phase = phase
	actor.stride_weight = weight
	if not actor.has("neutral"):
		actor.neutral = {}
		for joint in [1,2,3,4,6,7,8,10,11,12,13,14,31,32]:
			actor.neutral[joint] = rig_node.get_bone_pose_rotation(joint)
	for joint in actor.neutral:
		rig_node.set_bone_pose_rotation(joint,actor.neutral[joint])
	var sway := sin(phase-.42)*weight
	turn(rig_node,1,Vector3.UP,4.4*sway)
	turn(rig_node,10,Vector3.UP,-6.1*sway)
	turn(rig_node,11,Vector3.BACK,2.1*sway)
	turn(rig_node,12,Vector3.BACK,-1.8*sway)
	for side in 2:
		var hip := 2+4*side
		var shoulder := 13+18*side
		var a := phase+PI*side
		var swing := sin(a)
		var bend := maxf(0.0,cos(a))
		var pitch := rad_to_deg(acos(clampf(1.-soles[side]/.798,.6,1.)))
		var thigh := clampf((-24.0*swing-11.0*bend)*weight-pitch,-71.,31.)
		var knee := clampf((3.0+37.0*bend*bend)*weight+2.*pitch,0.,116.)
		turn(rig_node,hip,Vector3.RIGHT,thigh)
		turn(rig_node,hip+1,Vector3.RIGHT,knee)
		turn(rig_node,hip+2,Vector3.RIGHT,clampf(-thigh-knee+6*bend*weight,-48.,43.))
		turn(rig_node,shoulder,Vector3.RIGHT,17*swing*weight)
		turn(rig_node,shoulder+1,Vector3.RIGHT,-8*bend*weight)
		# Keep boot soles level in stance. The bulge is local to the
		# bending segment and follows the skin under the outer garment.
		rig_node.set_bone_pose_scale(hip+1,Vector3(1.+.075*weight*bend,1.,1.+.04*weight*bend))
		rig_node.set_bone_pose_scale(shoulder+1,Vector3(1.,1.+.045*bend*weight,1.+.05*bend*weight))
		rig_node.set_bone_pose_scale(shoulder,Vector3(1.,1.+.02*absf(swing)*weight,1.))
	rig_node.position.y = rig_node.scale.y*(.008-.036*sin(phase)*sin(phase)*weight)
