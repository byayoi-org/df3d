shader_type spatial;
render_mode specular_schlick_ggx;

#include "res://shaders/surface.gdshaderinc"

uniform float ambient_scale = 0.5;
instance uniform vec3 coat_tint = vec3(1.0);
varying vec3 local;
varying vec3 point;

void vertex() {
	local = VERTEX;
	point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

float grain(vec3 p) {
	vec3 cell = floor(p);
	vec3 w = fract(p);
	w = w * w * (3.0 - 2.0*w);
	vec4 seed = dot(cell,vec3(1.0,57.0,113.0)) + vec4(0.0,1.0,57.0,58.0);
	vec4 a = fract(sin(seed)*4375.83);
	vec4 b = fract(sin(seed+113.0)*4375.83);
	vec4 r = mix(a,b,w.z);
	return mix(mix(r.x,r.y,w.x),mix(r.z,r.w,w.x),w.y) - .5;
}

uniform sampler2D fort_sun_filter : filter_nearest, repeat_disable;

varying vec3 sun_path;

void fragment() {
	sun_path = fort_optics ? textureLod(fort_sun_filter,SCREEN_UV,0.).rgb : vec3(1.);
	// Coat details stay in object space. Fade out fibres below pixel size.
	float coat = smoothstep(.64,.83,COLOR.a);
	vec3 fibre = vec3(local.x,local.y-.53*local.z,local.z+.32*local.y);
	fibre *= vec3(408.0,357.0,94.0);
	float footprint = max(length(dFdx(fibre)),length(dFdy(fibre)));
	float tufts = grain(fibre) * (1.0-smoothstep(.35,1.4,footprint));
	float hairs = grain(fibre*3.25) * (1.0-smoothstep(.14,.48,footprint));
	float variation = grain(local*34.0)*.056 + tufts*.17 + hairs*.33;
	vec3 color = COLOR.rgb * mix(vec3(1.0),coat_tint*(1.0+variation),coat);
	ALBEDO = OUTPUT_IS_SRGB ? color : pow(color,vec3(2.2));
	ROUGHNESS = clamp(COLOR.a+coat*(tufts+hairs)*.09,.1,.97);
	// Perturb the coat in model space without changing smooth eyes, bills or horns.
	vec3 fuzz = mat3(VIEW_MATRIX * MODEL_MATRIX) * vec3(hairs,tufts,-.32*tufts);
	NORMAL = normalize(NORMAL + fuzz*coat*.23);
	RIM = .13*coat;
	RIM_TINT = .64;
	vec3 n = mat3(INV_VIEW_MATRIX)*NORMAL;
	vec4 field = irradiance(point,n);

	IRRADIANCE = surface_diffuse(SCREEN_UV,fortress_ambient(field,n,ambient_scale));
	RADIANCE = surface_gloss(SCREEN_UV,fortress_radiance(field));
	weather(point,n,field.a,TIME,ALBEDO,ROUGHNESS);
	EMISSION += local_direct(SCREEN_UV,ALBEDO,METALLIC,SPECULAR,dot(NORMAL,VIEW));
}

#include "res://shaders/fortress_light.gdshaderinc"
