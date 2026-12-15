shader_type spatial;
render_mode cull_disabled, specular_schlick_ggx;

#include "res://shaders/resident_art.gdshaderinc"

// The portrait, tailoring and fibre marks are pigments. Directional light,
// shadowing and the half-vector are all evaluated by the scene BRDF.
uniform sampler2D fort_sun_filter : filter_nearest, repeat_disable;

varying vec3 sun_path;
varying vec4 strand;
varying float skin_wrap;

void fragment() {
	sun_path = fort_optics ? textureLod(fort_sun_filter,SCREEN_UV,0.).rgb : vec3(1.);
	vec3 n = normalize(NORMAL);
	if (dot(n,VIEW)<0.) { n = -n; }
	NORMAL = n;
	vec3 world_n = mat3(INV_VIEW_MATRIX)*n;
	int tag = int(round(COLOR.a*10.));
	vec3 tangent = dFdy(VERTEX)*dFdx(UV.x)-dFdx(VERTEX)*dFdy(UV.x);
	strand = vec4(tangent/max(.000001,length(tangent)),tag==0 ? .72 : (dye.w==3. ? .23 : 0.));
	skin_wrap = (tag==2 || tag==3) ? .21 : 0.;
	vec3 base;
	float rough = .84;
	float spec = .27;
	float metal = 0.;
	if (tag == 3 || tag == 2 || (tag == 1 && dye.w < 0.)) {
		base = tag == 1 ? dye.rgb : skin_tone.rgb;
		rough = .61;
		spec = .33;
		if (tag == 3 && abs(UV.x-.5)<.24) {
			base = portrait(base,UV2*100.);
		} else if (tag == 2 && UV2.y>-.62 && abs(UV2.x)>1.) {
			float hollow = oval(vec2(abs(UV2.x),UV2.y)-vec2(1.235,-.15),vec2(.09,.16));
			base *= mix(vec3(1.),vec3(.84,.62,.68),hollow);
		}
	} else if (tag == 0) {
		float streak = weave(UV.x*31.416);
		base = hair.rgb*(.90+.08*streak+.036*weave(UV.x*108.+UV.y*5.))+vec3(.028,.018,.03);
		rough = clamp(.48+.044*streak-.055*fibre.z,.34,.63);
		spec = .48;
	} else if (tag == 6) {
		base = vec3(.4);
	} else {
		if (tag == 7 || tag == 8) {
			base = dye.rgb+.06*weave(UV.y*79.)*float(tag==8);
		} else {
			base = textile(tag,UV,UV2,0.,0.);
		}
		if (dye.w == 2.) { rough = .93; spec = .20; }
		if (dye.w == 3.) { rough = .43; spec = .52; }
		if (dye.w == 4.) { rough = .56; spec = .39; }
		if (dye.w == 5.) { rough = .31; metal = .91; spec = .50; }
		rough += .12*clamp(craft.y/3.,0.,1.)-.06*clamp(craft.x/5.,0.,1.);
	}
	vec4 field = irradiance(point,world_n);
	weather(point,world_n,field.a,TIME,base,rough);
	ALBEDO = OUTPUT_IS_SRGB ? base : pow(max(base,vec3(.0)),vec3(2.2));
	IRRADIANCE = surface_diffuse(SCREEN_UV,fortress_ambient(field,world_n,ambient_scale));
	RADIANCE = surface_gloss(SCREEN_UV,fortress_radiance(field));

	ROUGHNESS = clamp(rough,.12,.98);
	SPECULAR = spec;
	METALLIC = metal;
	EMISSION += local_direct(SCREEN_UV,ALBEDO,METALLIC,SPECULAR,dot(NORMAL,VIEW));
}

#define RESIDENT_SURFACE
#include "res://shaders/fortress_light.gdshaderinc"
