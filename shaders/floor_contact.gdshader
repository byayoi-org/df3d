shader_type spatial;
render_mode unshaded, fog_disabled, cull_disabled, depth_draw_never, depth_test_disabled;

// Compatibility has no built-in SSAO. Only sample near the occupied floor,
// where thin legs and shoes are smaller than the filtered shadow footprint.
uniform sampler2D depth_map : hint_depth_texture, filter_nearest, repeat_disable;

void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

vec3 view_point(vec2 uv, mat4 inv_projection) {
	float depth = textureLod(depth_map, uv, 0.0).r;
	vec4 p = inv_projection * vec4(uv * 2.0 - 1.0, mix(CLIP_SPACE_FAR, 1.0, depth), 1.0);
	return p.xyz / max(p.w, 1e-6);
}

void fragment() {
	vec3 p = view_point(SCREEN_UV, INV_PROJECTION_MATRIX);
	vec3 up = VIEW_MATRIX[1].xyz;
	float height = fract(CAMERA_POSITION_WORLD.y) + dot(p, up);
	float fade = (1.0 - smoothstep(.015, .065, abs(height))) * (1.0 - smoothstep(9., 18., -p.z));
	if (fade <= 0.0) { discard; }
	const float radius = .15;
	float w = max(.6, PROJECTION_MATRIX[2].w * p.z + PROJECTION_MATRIX[3].w);
	vec2 span = .5 * radius * vec2(PROJECTION_MATRIX[0].x, PROJECTION_MATRIX[1].y) / w;
	// Rotate a short spiral per pixel to avoid outlines at each sample radius.
	float angle = TAU * fract(52.982 * fract(dot(FRAGCOORD.xy, vec2(.06711056, .00583715))));
	vec2 axis = vec2(cos(angle), sin(angle));
	float occlusion = 0.0;
	for (int i = 1; i <= 16; ++i) {
		float r = float(i) / 16.0;
		vec2 uv = SCREEN_UV + span * axis * r * r;
		axis = mat2(vec2(-.73737,.67549), vec2(-.67549,-.73737)) * axis;
		uv = (floor(uv * VIEWPORT_SIZE) + .5) / VIEWPORT_SIZE;
		vec3 delta = view_point(uv, INV_PROJECTION_MATRIX) - p;
		float d = length(delta);
		float above = max(0., dot(up, delta) / max(d, .003) - .12);
		occlusion += above * (1.0 - smoothstep(.02, radius, d));
	}
	ALBEDO = vec3(0.);
	ALPHA = min(.36, occlusion * (2.7/16.)) * fade;
}
