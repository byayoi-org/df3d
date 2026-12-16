shader_type spatial;
render_mode cull_disabled, specular_schlick_ggx;

#include "res://shaders/resident_art.gdshaderinc"

#include "res://shaders/resident_material.gdshaderinc"
uniform sampler2DArray baked_relief : filter_linear_mipmap, repeat_disable;
uniform sampler2DArray baked_occlusion : filter_linear_mipmap, repeat_disable;
uniform ivec3 portrait_slots;

// The portrait, tailoring and fibre marks are pigments. Directional light,
// shadowing and the half-vector are all evaluated by the scene BRDF.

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
	if (tag==9) {
		base = portrait(skin_tone.rgb,UV2*100.);
		rough = .18;
		spec = .54;
	} else if (tag == 3 || tag == 2 || (tag == 1 && dye.w < 0.)) {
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
	vec2 du = dFdx(UV), dv = dFdy(UV);
	vec3 dx = dFdx(VERTEX), dy = dFdy(VERTEX);
	vec2 micro = vec2(0.);
	int panel = int(round(fold_chart.z));
	float lod = log2(max(1.,512.*length(fwidth(fold_chart.xy))));
	if (tag!=0 && tag!=2 && tag!=3 && tag!=9 && dye.w>=0.) {
		int material_id = dye.w==5. ? 28 : (dye.w==4. || tag==5 ? 27 : 26);
		ResidentSample cloth = material_sample(material_id,UV,du,dv);
		rough += .43*(cloth.finish.x-(material_id==26 ? .88 : (material_id==27 ? .52 : .32)));
		micro = (cloth.normal*2.-1.)*.62;
		base *= mix(vec3(1.),cloth.pigment.rgb*2.,.28);
	}
	float cavity = 1.;
	if (panel>=1 && panel<=3 && lod<2.) {
		int slot = portrait_slots[panel-1]-1;
		if (slot>=0) {
			vec3 chart = vec3(fold_chart.xy,float(slot));
			vec4 texel = textureLod(baked_relief,chart,min(1.,lod));
			float strength = 1.-smoothstep(.7,2.,lod);
			cavity = mix(1.,textureLod(baked_occlusion,chart,min(1.,lod)).r,strength);
			micro += (texel.xy*2.-1.)*strength;
			rough -= texel.z*.044*strength;
			skin_wrap *= 1.+.32*(1.-texel.w)*strength;
		}
	}
	vec3 a = cross(dy,n), b = cross(n,dx);
	vec3 u = a*du.x+b*dv.x, v = a*du.y+b*dv.y;
	vec3 bump = u*micro.x/max(1.e-10,length(u))+v*micro.y/max(1.e-10,length(v));
	NORMAL = normalize(n+sign(dot(a,dx))*bump);
	world_n = mat3(INV_VIEW_MATRIX)*NORMAL;
	AO = cavity;
	vec4 field = irradiance(point,world_n);
	weather(point,world_n,field.a,TIME,base,rough);
	ALBEDO = OUTPUT_IS_SRGB ? base : pow(max(base,vec3(.0)),vec3(2.2));
	IRRADIANCE = surface_diffuse(SCREEN_UV,fortress_ambient(field,world_n,ambient_scale));
	RADIANCE = surface_gloss(SCREEN_UV,fortress_radiance(field));

	ROUGHNESS = clamp(rough,.12,.98);
	SPECULAR = spec;
	METALLIC = metal;
	EMISSION += local_direct(SCREEN_UV,ALBEDO,METALLIC,SPECULAR);
}

#define RESIDENT_SURFACE
#include "res://shaders/fortress_light.gdshaderinc"
