shader_type spatial;
render_mode cull_disabled, specular_disabled;

#define TOON
#include "res://shaders/resident_art.gdshaderinc"

void fragment() {
	vec3 n = normalize(NORMAL);
	if (dot(n,VIEW)<0.) { n = -n; }
	vec3 world_n = mat3(INV_VIEW_MATRIX)*n;
	float ndl = dot(world_n,normalize(sun_dir+vec3(.001,.001,0.)));
	float key = dot(n,normalize(vec3(-.48,.67,.58)));
	float rim = 1.-smoothstep(.04,.4,dot(n,VIEW));
	int tag = hand != 0. ? 1 : int(round(COLOR.a*10.));
	float lighting = .22*ndl+.78*key;
	float lit = .68*smoothstep(.07,.17,lighting)+.32*smoothstep(-.29,.73,lighting);
	vec3 base;
	if (tag == 3 || tag == 2) {
		base = skin_tone.rgb;
		if (tag == 3 && abs(UV.x-.5)<.24) {
			base = portrait(base,UV2*100.);
			lit = .78+.18*lit;
		} else if (tag == 2 && UV2.y>-.62 && abs(UV2.x)>1.) {
			float hollow = oval(vec2(abs(UV2.x),UV2.y)-vec2(1.235,-.15),vec2(.09,.16));
			base *= mix(vec3(1.),vec3(.84,.62,.68),hollow);
		}
	} else if (tag == 0) {
		float streak = .5+.5*weave(UV.x*31.416);
		float highlight = 1.-smoothstep(.057,.1,abs(key-.76+.042*streak));
		base = hair.rgb*(.81+.16*streak+.036*weave(UV.x*108.+UV.y*5.))+vec3(.038,.023,.044);
		base += vec3(.22,.19,.22)*highlight*(.4+.6*streak)*(.96+.46*fibre.z)+.081*rim;
	} else if (tag == 7 || tag == 8) {
		float glint = smoothstep(.65,.92,key);
		base = dye.rgb*(.86+.14*lit)+vec3(.09,.083,.07)*rim;
		float lustre = dye.w==5. ? .34 : (dye.w==3. ? .23 : .115);
		base += (lustre+.054*clamp(craft.x/5.,0.,1.))*glint+.06*weave(UV.y*79.)*float(tag==8);
	} else if (tag == 6) {
		base = vec3(.4);
	} else {
		base = textile(tag,UV,UV2,key,rim);
	}
	base *= mix(vec3(.72,.68,.8),vec3(1.04,1.02,1.),lit);
	base *= 1.-.32*(1.-smoothstep(.03,.13,dot(n,VIEW)));
	vec4 field = irradiance(point,world_n);
	float rough = .8;
	weather(point,world_n,field.a,TIME,base,rough);
	base = max(base,vec3(.001));
	ALBEDO = OUTPUT_IS_SRGB ? base : pow(base,vec3(2.2));
	IRRADIANCE = fortress_ambient(field,world_n,ambient_scale);
	RADIANCE = fortress_radiance(field);
	ROUGHNESS = rough;
}

void light() {
	float key = smoothstep(-.07,.1,dot(NORMAL,LIGHT));
	DIFFUSE_LIGHT += LIGHT_COLOR*ATTENUATION*key*(LIGHT_IS_DIRECTIONAL ? .068 : .18);
}
