shader_type spatial;
// A free camera can enter the rock. Show its inner faces as well.
render_mode cull_disabled;

uniform sampler2DArray albedo_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normal_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform int albedo_layer;
uniform int normal_layer;

void vertex() {
	// World-space projection keeps the grain aligned across merged blocks.
	vec3 p = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	UV = abs(NORMAL.y) > .5 ? p.xz : vec2(abs(NORMAL.x) > .5 ? p.z : p.x, -p.y);
	UV *= .23;
}

void fragment() {
	vec3 stone = texture(albedo_map, vec3(UV, float(albedo_layer))).rgb;
	float grain = dot(stone, vec3(.3, .58, .12));
	vec3 rock = grain * vec3(.82, .91, 1.0);
	ALBEDO = rock * .15;
	// Keep shaded ceilings and the inside of the rock legible in both renderers.
	EMISSION = OUTPUT_IS_SRGB ? (.048 + rock * .16) : (.004 + rock * .036);
	NORMAL_MAP = texture(normal_map, vec3(UV, float(normal_layer))).rgb;
	NORMAL_MAP_DEPTH = .75;
	ROUGHNESS = .97;
	SPECULAR = .12;
}
