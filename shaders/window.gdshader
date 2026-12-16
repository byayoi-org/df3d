shader_type spatial;
render_mode cull_disabled, depth_draw_never, specular_schlick_ggx, fog_disabled;

#include "res://shaders/surface.gdshaderinc"
#include "res://shaders/df_material.gdshaderinc"
#include "res://shaders/room_capture.gdshaderinc"

uniform sampler2D behind : hint_screen_texture, filter_linear_mipmap, repeat_disable;
uniform float ambient_scale = .5;
uniform sampler2D depth_map : hint_depth_texture, filter_nearest, repeat_disable;
varying vec3 transmission;
varying float gem;
varying vec3 point;

void vertex() {
	vec4 raw = df_lookup(df_instance_id(INSTANCE_CUSTOM.xy));
	vec3 tint = raw.w<0. ? vec3(.79,.88,.92) : raw.rgb;
	transmission = mix(vec3(.82),df_output(tint),.3);
	gem = float(INSTANCE_CUSTOM.w==1.);
	point = (MODEL_MATRIX*vec4(VERTEX,1.)).xyz;
}

void fragment() {
	if (!FRONT_FACING) { NORMAL = -NORMAL; }
	vec2 p = UV*vec2(11.,8.);
	vec2 wave = vec2(sin(p.x*3.1+p.y*.83),cos(p.y*3.8-p.x*.68));
	vec2 facet = abs(fract(p)-.5);
	vec2 cut = facet.x>facet.y ? vec2(sign(fract(p.x)-.5),0.) : vec2(0.,sign(fract(p.y)-.5));
	vec2 slope = mix(.009*wave,.048*cut,gem);
	float fine = 1.-smoothstep(.06,.35,length(fwidth(p)));
	NORMAL = normalize(NORMAL + mat3(VIEW_MATRIX)*mat3(MODEL_MATRIX)*vec3(slope*fine,0.));
	float cosine = clamp(dot(NORMAL,VIEW),0.,1.);
	float fresnel = .04+.96*pow(1.-cosine,5.);
	vec2 uv = SCREEN_UV+NORMAL.xy*.006;
	float d = textureLod(depth_map,uv,0.).r;
	vec4 other = INV_PROJECTION_MATRIX*vec4(uv*2.-1.,mix(CLIP_SPACE_FAR,1.,d),1.);
	if (other.z/other.w>VERTEX.z) { uv = SCREEN_UV; }
	vec3 trans = pow(transmission,vec3(1./max(.35,cosine)));
	EMISSION = interface_light(SCREEN_UV,uv,VERTEX,trans*(1.-fresnel),textureLod(behind,uv,.24+gem*.18).rgb,INV_PROJECTION_MATRIX,use_probes?irradiance(point,normalize(mat3(INV_VIEW_MATRIX)*NORMAL)).rgb:vec3(.04),0.);
	ALBEDO = transmission*.021;
	SPECULAR = .54+.13*gem;
	ROUGHNESS = mix(.17,.1,gem);
	ALPHA = 1.;
	if (use_probes) {
		vec3 n = normalize(mat3(INV_VIEW_MATRIX)*NORMAL);
		vec3 dir = reflect(normalize(point-CAMERA_POSITION_WORLD),n);
		vec4 field = irradiance(point,n);
		vec4 capture = vec4(0.);
		if (use_room_atlas) { capture = room_capture(point+n*.018,dir,ROUGHNESS); }
		RADIANCE = interface_reflection(SCREEN_UV,VERTEX.z,capture,room_reflection(point,n,CAMERA_POSITION_WORLD,ROUGHNESS,field));
		IRRADIANCE = fortress_ambient(field,n,ambient_scale);
	}
}
