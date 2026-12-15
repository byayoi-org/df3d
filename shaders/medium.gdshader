shader_type fog;
uniform sampler3D field : filter_linear, repeat_disable;
uniform float noise_amount;
void fog() {
	vec4 medium = texture(field,UVW);
	float noise = sin(WORLD_POSITION.x*.51+TIME*.12)*cos(WORLD_POSITION.z*.44+WORLD_POSITION.y*.29);
	DENSITY = medium.a*(1.0+noise_amount*noise)*smoothstep(0.0,1.5,-SDF);
	ALBEDO = medium.rgb;
}
