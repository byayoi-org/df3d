extends "res://scripts/character_mesh.gd"

const POLISHED := Color(1,1,1,.7)


func loop_at(center: Vector3, axis: Vector3, radius: float, wire: float, stretch := 1.0) -> void:
	var normal := axis.normalized()
	var x := normal.cross(Vector3.RIGHT if absf(normal.x)<.92 else Vector3.UP).normalized()
	var y := normal.cross(x)
	for j in 33:
		var a := j*TAU/32.
		var radial := x*cos(a)+y*sin(a)
		var mid := center+radius*(x*cos(a)+y*sin(a)*stretch)
		for i in 11:
			var b := i*TAU/10.
			vertex(mid+wire*(radial*cos(b)+normal*sin(b)),POLISHED,i/10.,j/32.,11)


func build(item: Dictionary, material: ShaderMaterial, slot: int, skin: Skin,
		hat: bool, beard: bool, hair: bool, shape: Vector4) -> ArrayMesh:
	var part: String = item.part
	var parent: String = item.get("parent","")
	var side := 1 if part.begins_with("L") or parent=="LH" or parent=="LF" else -1
	var z := 0.
	begin(HEAD)
	match item.type:
		"item_crown":
			var offset := 25 if hat else 0
			var y := 1748+offset+slot*32
			var rx := 180 if hat else (151 if hair else 135)
			var rz := 205 if hat else (175 if hair else 157)
			loft([[y,rx-9,rz-9,-10],[y+3,rx+2,rz+2,-10],
				[y+29,rx,rz,-10],[y+33,rx-7,rz-7,-10]],POLISHED,PI,64)
			for j in 3:
				for i in 81:
					var a := i*TAU/80
					var tip := pow((1.+cos(10.*a))*.5,2.)
					var r := 1.-j*.017
					vertex(Vector3(rx*r*sin(a),y+23+j*(6.+25.*tip),rz*r*cos(a)-10),POLISHED,i/80.,j*.5,81)
			for h in [5,28]:
				loop_at(Vector3(0,y+h,-10),Vector3.UP,rz,3.5,float(rx)/rz)
		"item_earring":
			var x := (130.*(1.+shape.y*.075)+slot*9)*side
			var y := 1644.-shape.w*10.6-slot*9
			bead(Vector3(x,y,8),Vector3(8,8,9),POLISHED,16)
			loop_at(Vector3(x+side*11,y-19,16),Vector3(.59*side,0,1),19,3.4)
			bead(Vector3(x+side*12,y-44,17),Vector3(6,11,6),POLISHED,12)
		"item_ring":
			var finger := clampi(int(part.trim_prefix("FINGER"))-1,0,4)
			var base := (46 if finger==0 else 49+4*(finger-1))+(30 if side==1 else 0)
			joint = base
			var pivot := skin.get_bind_pose(base).affine_inverse().origin*1000.
			var end := skin.get_bind_pose(base+1).affine_inverse().origin*1000.
			var center := pivot.lerp(end,(.84 if finger==0 else .43)+slot*.2)
			loop_at(center,end-pivot,16. if finger==0 else 13.,4.)
		"item_bracelet":
			joint = 42 if side<0 else 72
			var center := Vector3((510-slot*15)*side,1056+slot*16,-81)
			loop_at(center,Vector3(side,-1.12,.18),72.,7.)
			loop_at(center+Vector3(side,-1.12,.18)*10.,Vector3(side,-1.12,.18),70.,3.)
		"item_amulet","item_chain":
			joint = CHEST
			var y := (1208 if beard else 1316)-slot*48
			z = 162 if beard else 173
			for s in [-1,1]:
				cord([Vector4(61*s,1525,-79,3.5),Vector4(85*s,1542,-28,3.5),
					Vector4(117*s,1512,66,3.5),Vector4(119*s,1478,102,3.5),
					Vector4(88*s,1416,147,3.5),Vector4(48*s,lerpf(y,1416,.52),z,3.5),
					Vector4(0,y,z,3.5)],POLISHED,10)
			if item.type=="item_amulet":
				loop_at(Vector3(0,y-6,z),Vector3.BACK,9,3.)
				bead(Vector3(0,y-43,z),Vector3(28,33,8),POLISHED,24)
				loop_at(Vector3(0,y-43,z+3),Vector3.BACK,27,3.5,1.16)
		"item_backpack":
			joint = CHEST
			z = -256-slot*76
			loft([[997,124,52,z],[1024,169,85,z],[1301,160,85,z],
				[1331,148,63,z],[1344,6,3,z]],CLOTH,PI,32)
			loft([[1230,164,94,z],[1242,171,98,z],[1325,163,89,z],
				[1352,136,71,z],[1362,3,4,z]],SEAM)
			for s in [-1,1]:
				cord([Vector4(s*129,1041,z,18),Vector4(s*201,1140,-83,21),
					Vector4(s*171,1312,97,20),Vector4(s*140,1473,85,21),
					Vector4(s*137,1537,-63,20),Vector4(s*138,1482,-174,21),
					Vector4(s*115,1303,z,19)],CLOTH,12,.32)
		"item_flask":
			joint = HIP
			bead(Vector3(side*219,985,64),Vector3(71,109,65),CLOTH)
			loft([[1079,34,34,64,side*219],[1124,32,32,64,side*219]],SEAM)
	if count==0:
		return null
	return finish(item.type,material)
