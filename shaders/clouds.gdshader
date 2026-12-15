shader_type spatial;
render_mode cull_disabled, unshaded, depth_draw_never, fog_disabled;
uniform float cover;
uniform vec3 solar;
uniform float daylight;
varying vec3 world_point;

void vertex() {
	world_point=(MODEL_MATRIX*vec4(VERTEX,1.)).xyz;
}

float density(vec3 p) {
	vec2 q=p.xz*.032+TIME*vec2(.018,.006);
	float vapor=sin(q.x+cos(q.y))+cos(q.y*1.4)+.26*cos(q.x*3.5-q.y*2.5+p.y*.12);
	return smoothstep(1.6-cover*2.2,2.3-cover*1.1,vapor);
}

void fragment() {
	vec3 ray=normalize(world_point-CAMERA_POSITION_WORLD);
	float ds=1.5/max(.16,abs(ray.y));
	float trans=1.;
	vec3 radiance=vec3(0.);
	for(int i=0;i<12;i++){
		float t=(float(i)+.5)/12.;
		vec3 p=world_point+ray*((t-.5)*12.*ds);
		float cloud=density(p)*sin(PI*t);
		float absorb=1.-exp(-.22*ds*cloud*cover);
		float light=exp(-density(p+solar*6.)*1.55);
		radiance+=trans*absorb*mix(vec3(.42,.5,.63),vec3(.97,.95,.91),light);
		trans*=1.-absorb;
	}
	ALBEDO=radiance*(.015+.985*daylight)/max(.0001,1.-trans);
	ALPHA=(1.-trans)*smoothstep(.02,.19,abs(ray.y));
	ALPHA_HASH_SCALE=1.;
}
