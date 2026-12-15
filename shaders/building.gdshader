shader_type spatial;
render_mode specular_schlick_ggx;

#include "res://shaders/surface.gdshaderinc"
#include "res://shaders/df_material.gdshaderinc"

uniform float ambient_scale = .5;
uniform sampler2D grain_map : repeat_enable, filter_linear_mipmap_anisotropic;
varying vec3 point;
varying flat vec3 finish;
varying flat vec2 workmanship;
varying flat vec4 paint;
varying flat vec4 df_finish;
varying float elevation;
uniform float flame_time;
varying flat float flame_power;

void vertex() {
	float phase = dot(MODEL_MATRIX[3].xz,vec2(3.1,5.7));
	flame_power = 1.0+.047*sin(flame_time*8.3+phase)+.029*sin(flame_time*13.7-phase);
	if (abs(CUSTOM0.a-.9)<.01 && CUSTOM0.r>CUSTOM0.g) {
		VERTEX.x += .006*sin(phase+flame_time*6.5)*smoothstep(.0,.08,VERTEX.y);
		VERTEX.y *= flame_power;
	}
	point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	// Each part has its own longitudinal UVs. Vary the cut across instances.
	vec2 origin = MODEL_MATRIX[3].xz;
	UV += fract(origin * vec2(.753, .471));
	df_finish = df_dyed_finish(df_lookup(df_instance_id(INSTANCE_CUSTOM.xy)),INSTANCE_CUSTOM.w);
	float craft = floor(INSTANCE_CUSTOM.z*.25);
	workmanship = vec2(mod(craft,8.)/7.,floor(craft/8.)/3.);
	finish = vec3(mod(INSTANCE_CUSTOM.x,32.0), mod(INSTANCE_CUSTOM.z,4.), fract(dot(origin,vec2(.317,.715))));
	paint = CUSTOM0;
	if (df_finish.a >= 0.0 && mod(INSTANCE_CUSTOM.y,32.0) > .5) { paint.a = 0.0; }
	elevation = VERTEX.y;
}

uniform sampler2D fort_sun_filter : filter_nearest, repeat_disable;

varying vec3 sun_path;

void fragment() {
	sun_path = fort_optics ? textureLod(fort_sun_filter,SCREEN_UV,0.).rgb : vec3(1.);
	bool primary = paint.a < .1;
	bool stone = (primary && finish.x > .5) || (paint.a > .3 && paint.a < .5);
	bool wood = !stone && paint.a < .3;
	bool metal = paint.a > .5 && paint.a < .7;
	vec3 base = paint.rgb;
	bool resolved = primary && df_finish.a >= 0.0;
	int family = int(df_finish.a);
	if (resolved) {
		wood = family == 1;
		metal = family == 2;
		stone = !wood && !metal;
		base = df_finish.rgb * (.35 + base.r);
	} else if (primary && stone) {
		float value = .18 + base.r * .66;
		base = value * mix(vec3(.83,.91,1.0),vec3(1.0,.93,.80),finish.z);
	}
	vec2 uv = UV;
	float rings = texture(grain_map,uv * 1.7).r - .5;
	if (wood) {
		uv.y += .014*rings;
		uv *= vec2(.72,5.8);
	}
	float pattern = texture(grain_map,uv * 2.3).r - .5;
	float flecks = texture(grain_map,uv * (wood ? 8.2 : 18.0)).r - .5;
	float relief = pattern*.64 + flecks*.36;
	if (wood) {
		base *= 1.0 + .34*rings + .73*relief;
	} else if (stone) {
		float vein = 1.0 - smoothstep(.01,.07,abs(rings + pattern*.24));
		base *= 1.0 + .48*relief + .14*rings + .088*vein;
	} else if (paint.a > .9) {
		base *= (1.0 + .52*rings + .92*relief) * (.62 + .5*smoothstep(.009,.085,elevation));
	} else {
		base *= 1.0 + relief * (metal ? .54 : .26);
	}
	// Screen-space surface gradient, in view coordinates. Mips reduce the
	// perturbation on distant instances without requiring a second normal map.
	vec3 dx = dFdx(VERTEX);
	vec3 dy = dFdy(VERTEX);
	vec3 s = cross(dy, NORMAL);
	vec3 t = cross(NORMAL, dx);
	float det = dot(dx,s);
	float height = (pattern*.8 + flecks*.2) * (wood ? .00073 : .00055);
	vec3 grad = (s*dFdx(height) + t*dFdy(height)) * sign(det) / max(abs(det),1e-12);
	NORMAL = normalize(NORMAL - grad / (1.0 + length(grad)*1.45));
	base *= (.94 + .115*finish.z) * finish.y;
	if (resolved) {
		base *= df_pattern(point,df_pattern_weights(family),relief,length(fwidth(point)));
	}
	float wear = workmanship.y*smoothstep(.09,.35,abs(flecks)+.33*abs(pattern));
	float buff = workmanship.x*smoothstep(.12,.32,elevation);
	if (primary) {base=mix(base,base*vec3(.66,.61,.53),wear);}
	ALBEDO = df_output(base);
	if (abs(paint.a - .9) < .01) {
		bool fungus = paint.g > paint.r;
		float intensity = fungus ? 1.25 : 2.6*flame_power;
		EMISSION = df_output(paint.rgb) * intensity;
	}
	METALLIC = resolved ? df_metal(family) : (metal ? .68 : 0.0);
	ROUGHNESS = clamp((resolved ? df_roughness(family) : (metal ? .38 : (wood ? .62 : .79))) + .34*relief,.16,.96);
	if (primary) {ROUGHNESS=clamp(ROUGHNESS+.14*wear-.18*buff,.1,.98);}
	if (paint.a > .75 && paint.a < .86) {
		RIM = .16;
		RIM_TINT = .72;
	}
	ROUGHNESS = min(.99,sqrt(ROUGHNESS*ROUGHNESS + min(.12,.15*dot(grad,grad))));
	vec3 n = mat3(INV_VIEW_MATRIX)*NORMAL;
	vec4 field = irradiance(point,n);

	IRRADIANCE = surface_diffuse(SCREEN_UV,fortress_ambient(field,n,ambient_scale));
	RADIANCE = surface_gloss(SCREEN_UV,room_reflection(point,n,CAMERA_POSITION_WORLD,ROUGHNESS,field));
	weather(point,n,field.a,TIME,ALBEDO,ROUGHNESS);
	EMISSION += local_direct(SCREEN_UV,ALBEDO,METALLIC,SPECULAR,dot(NORMAL,VIEW));
}

#include "res://shaders/fortress_light.gdshaderinc"
