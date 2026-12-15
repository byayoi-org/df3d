shader_type spatial;
render_mode cull_disabled, specular_schlick_ggx;

#include "res://shaders/surface.gdshaderinc"

uniform sampler2DArray pigment_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray orientation_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray finish_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec4 rock_layers; // Horizontal and vertical layer IDs, then repeats per tile.
uniform float ambient_scale = .5;
varying vec3 pos;
varying vec3 face;
varying vec3 sun_path;

void vertex() {
	pos = (MODEL_MATRIX * vec4(VERTEX,1.)).xyz;
	// Mask boxes are axis aligned, even when a whole page shares one box.
	face = NORMAL;
}

void fragment() {
	// The top of the mask and its interior remain identifiable in a cutaway.
	// Outside walls and ceilings belong to the lit side of the boundary.
	bool mask = !FRONT_FACING || face.y > .5;
	bool horizontal = abs(face.y) > .5;
	vec3 u = abs(face.x) > .5 ? vec3(0,0,1) : vec3(1,0,0);
	vec3 v = horizontal ? vec3(0,0,1) : vec3(0,-1,0);
	vec2 layer = horizontal && !mask ? rock_layers.xz : rock_layers.yw;
	vec3 coord = vec3(vec2(dot(pos,u),dot(pos,v))*layer.y,layer.x);
	vec3 stone = texture(pigment_map,coord).rgb;
	vec2 rg = texture(orientation_map,coord).rg;
	vec2 finish = texture(finish_map,coord).rg;
	vec3 n = FRONT_FACING ? face : -face;
	vec3 mapped = normal_layer(n,u,v,rg);
	// A solid hidden page can form the visible roof of an excavated
	// room. Carry the same cut across that boundary without revealing it.
	float footprint = max(length(dFdx(pos)),length(dFdy(pos)));
	if (!mask && n.y<-.5 && footprint<.036) {
		float strength = 1.15*(1.-smoothstep(.007,.036,footprint));
		float rough = finish.x;
		float occ = finish.y;
		tool_cut(pos,vec3(.8,0,.6),vec3(-.6,0,.8),1.,strength,stone,mapped,rough,occ);
		finish = vec2(rough,occ);
	}
	NORMAL = normalize(mat3(VIEW_MATRIX)*mapped);
	AO = finish.y;
	METALLIC = 0.;
	SPECULAR = mask ? .12 : .5;
	ROUGHNESS = mask ? .97 : min(1.,finish.x);
	sun_path = vec3(1.);
	if (mask) {
		vec3 rock = dot(stone,vec3(.3,.58,.12))*vec3(.82,.91,1.);
		ALBEDO = rock*.15;
		EMISSION = OUTPUT_IS_SRGB ? (.048+rock*.16) : (.004+rock*.036);
		IRRADIANCE = vec4(0.);
		RADIANCE = vec4(0.);
	} else {
		ALBEDO = stone;
		vec4 field = irradiance(pos,n);
		IRRADIANCE = surface_diffuse(SCREEN_UV,fortress_ambient(field,n,ambient_scale));
		RADIANCE = surface_gloss(SCREEN_UV,fortress_radiance(field));
		sun_path = fort_optics ? textureLod(fort_sun_filter,SCREEN_UV,0.).rgb : vec3(1.);
		EMISSION = local_direct(SCREEN_UV,ALBEDO,METALLIC,SPECULAR);
	}
}

#include "res://shaders/fortress_light.gdshaderinc"
