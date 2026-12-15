extends ShaderMaterial

# Kilometres in the atmosphere, tile units in the fortress. The integrated
# columns depend on solar elevation, never the camera or the current cut.
const RADIUS := 6371.
const TOP := RADIUS+80.
const MOLECULES := Vector3(.0058,.0135,.0331)
const AEROSOL := Vector3(.0039,.0039,.0039)
const SAMPLES := 192
const LEVELS := 64
var columns := PackedVector3Array()
var ambient := PackedVector3Array()
var elevation := -1.


func _init() -> void:
	shader = preload("res://shaders/atmosphere.gdshader")


func transmission(depth: Vector3) -> Vector3:
	return Vector3(exp(-depth.x),exp(-depth.y),exp(-depth.z))


func path(radius: float, cosine: float) -> float:
	var along := radius*cosine
	return sqrt(TOP*TOP-radius*radius+along*along)-along


func height(radius: float, cosine: float, length: float) -> float:
	return maxf(0.,sqrt(radius*radius+length*(length+2.*radius*cosine))-RADIUS)


func sunlight(altitude: float, cosine: float) -> Vector3:
	var radius := RADIUS+altitude
	var length := path(radius,cosine)
	var depth := Vector3.ZERO
	var start := 0.
	for i in range(1,17):
		# More steps in the dense lower atmosphere.
		var end := length*i*i/256.
		var h := height(radius,cosine,(start+end)*.5)
		depth += (MOLECULES*exp(-h/8.)+AEROSOL*exp(-h/1.25))*(end-start)
		start = end
	return transmission(depth)


func prepare(direction: Vector3, gain: float, cover: float) -> void:
	set_shader_parameter("solar",direction)
	set_shader_parameter("daylight",gain)
	set_shader_parameter("overcast",cover)
	var mu := maxf(0.,direction.y)
	if is_equal_approx(mu,elevation):
		return
	elevation = mu
	columns.resize(LEVELS)
	ambient.resize(LEVELS)
	for i in LEVELS:
		var altitude := 80.*i*i/float((LEVELS-1)*(LEVELS-1))
		columns[i] = sunlight(altitude,mu)
		var escape := Vector3.ZERO
		for k in 8:
			escape += sunlight(altitude,(k+.5)/8.)*.125
		# Isotropic higher orders, averaged over the sky hemisphere
		# with diffuse ground return. Absorption bounds each order.
		var scatter := (Vector3.ONE-escape)*.48
		var order := columns[i]*scatter+columns[0]*(.09*mu*exp(-altitude/8.))
		ambient[i] = order
		for k in 3:
			order *= scatter
			ambient[i] += order
	var table := Image.create_empty(SAMPLES,3,false,Image.FORMAT_RGBAF)
	for x in SAMPLES:
		var view := pow(float(x)/(SAMPLES-1),2.)
		var distance := path(RADIUS,view)
		var through := Vector3.ONE
		var rayleigh := Vector3.ZERO
		var mie := Vector3.ZERO
		var multiple := Vector3.ZERO
		var start := 0.
		for step in range(1,25):
			var end := distance*step*step/576.
			var h := height(RADIUS,view,(start+end)*.5)
			var level := minf(LEVELS-1.,sqrt(h/80.)*(LEVELS-1))
			var lo := mini(LEVELS-2,int(level))
			var sun := columns[lo].lerp(columns[lo+1],level-lo)
			var diffuse := ambient[lo].lerp(ambient[lo+1],level-lo)
			var r := MOLECULES*exp(-h/8.)
			var m := AEROSOL*exp(-h/1.25)
			var t := transmission((r+m)*(end-start))
			var integral := through*(Vector3.ONE-t)/(r+m)
			rayleigh += integral*r*sun
			mie += integral*m*sun*.91
			multiple += integral*(r+.91*m)*diffuse
			through *= t
			start = end
		table.set_pixel(x,0,Color(rayleigh.x,rayleigh.y,rayleigh.z))
		table.set_pixel(x,1,Color(mie.x,mie.y,mie.z))
		table.set_pixel(x,2,Color(multiple.x,multiple.y,multiple.z))
	set_shader_parameter("columns",ImageTexture.create_from_image(table))
	set_shader_parameter("sun_filter",columns[0])
