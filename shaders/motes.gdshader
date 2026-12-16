shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, ambient_light_disabled, specular_disabled;

#include "res://shaders/air_path.gdshaderinc"

uniform sampler2D scene_depth : hint_depth_texture, repeat_disable, filter_nearest;
uniform float simulation;
uniform sampler2D air : filter_nearest, repeat_disable;
uniform vec3 air_origin;
uniform sampler2D sun_paths : filter_nearest,repeat_disable;
uniform vec3 sun_origin;
varying vec3 solar;
varying float humidity;
uniform float pixel_height = 1080.0;
varying float energy;
varying float phase;

void vertex() {
	vec3 anchor = MODEL_MATRIX[3].xyz;
	phase = INSTANCE_CUSTOM.x * 6.283185;
	float clock = INSTANCE_CUSTOM.w<0. ? -1.-INSTANCE_CUSTOM.w : simulation;
	float t = clock*(.38+.35*INSTANCE_CUSTOM.y);
	float heat = INSTANCE_CUSTOM.w<0. ? 0. : fract(INSTANCE_CUSTOM.w)*2.5;
	anchor.y += heat*.008*sin(t*2.8+phase);
	anchor += vec3(.021*sin(t+phase),.027*cos(t*.73+phase),.016*sin(t*.8-phase));
	humidity = 0.;
	solar = vec3(0.);
	ivec3 q = ivec3(floor(anchor-air_origin));
	if (INSTANCE_CUSTOM.w>=0. && all(greaterThanEqual(q,ivec3(0))) && all(lessThan(q,ivec3(32,7,32)))) {
		vec3 breeze = texelFetch(air,ivec2(q.x,q.z+32*q.y+224),0).xyz;
		humidity = smoothstep(.0021,.0108,texelFetch(air,ivec2(q.x,q.z+32*q.y),0).g);
		anchor += breeze*(.12-.05*humidity)*sin(phase+t*.6);
	}
	ivec3 sun_cell = ivec3(floor(anchor-sun_origin))+ivec3(0,2,0);
	if (fort_optics && all(greaterThanEqual(sun_cell,ivec3(0))) && all(lessThan(sun_cell,ivec3(64,7,64)))) {
		vec4 path = texelFetch(sun_paths,ivec2(sun_cell.x,sun_cell.z+64*sun_cell.y),0);
		solar = path.rgb*exp(-abs(path.a));
	}
	vec3 center = (VIEW_MATRIX * vec4(anchor,1.0)).xyz;
	float depth = max(.001,-center.z);
	float pixels = (.0011+.00025*humidity) * PROJECTION_MATRIX[1][1] * pixel_height / depth;
	float radius = clamp(pixels,.65,1.45);
	float size = 2.0*radius*depth/(pixel_height*PROJECTION_MATRIX[1][1]);
	energy = min(1.0,pixels*pixels/(radius*radius)) * smoothstep(.125,.26,depth)
		* (1.0-smoothstep(1.88,2.5,length(center))) * INSTANCE_CUSTOM.z;
	MODELVIEW_MATRIX = mat4(vec4(1.,0.,0.,0.),vec4(0.,1.,0.,0.),vec4(0.,0.,1.,0.),vec4(center,1.));
	VERTEX.xy *= size;
}

void fragment() {
	vec2 uv = UV*2.0-1.0;
	float z = textureLod(scene_depth, SCREEN_UV, 0.0).r;
	vec4 point = INV_PROJECTION_MATRIX*vec4(SCREEN_UV*2.0-1.0,z,1.0);
	float soft = smoothstep(.0,.06,VERTEX.z-point.z/point.w);
	ALBEDO = vec3(.94,.86,.72);
	vec2 twist = vec2(cos(phase),sin(phase));
	float shape = 1.+.16*dot(twist,uv);
	float fort_near = fort_optics ? prefix_info(1).x : 0.;
	float dist = fort_optics && prefix_info(0).w>.5 ? -VERTEX.z-fort_near : length(VERTEX)*(1.-fort_near/max(.0001,-VERTEX.z));
	float visibility = path_prefix(SCREEN_UV,max(0.,dist)).a;
	ALPHA = visibility*energy*soft*exp(-3.8*dot(uv,uv)*shape)*.36;
}

void light() {
	float g = mix(.35,.60,humidity);
	float hg = (1.0-g*g)/pow(max(.01,1.0+g*g+2.0*g*dot(VIEW,LIGHT)),1.5);
	DIFFUSE_LIGHT += ALBEDO*LIGHT_COLOR*ATTENUATION*hg*(LIGHT_IS_DIRECTIONAL?solar:vec3(1.))*.079577;
}
