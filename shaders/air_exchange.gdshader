shader_type fog;

uniform sampler2D air : filter_nearest, repeat_disable;
uniform float phase;

void fog() {
	ivec3 c = ivec3(clamp(UVW*vec3(32.,7.,32.),vec3(0.),vec3(31.,6.,31.)));
	vec4 state = texelFetch(air,ivec2(c.x,c.z+32*c.y),0);
	float level = mix(state.r,state.g,phase);
	vec3 p = WORLD_POSITION;
	float variation = sin(dot(p,vec3(1.33,.8,1.7))-TIME*.034) * cos(p.y*1.4-TIME*.05);
	float lift = state.b * sin(p.y*5.-TIME*.83+variation);
	DENSITY = max(0.,level-.0032) * (1.+variation*.075+lift*.12) * float(SDF<=0.);
	ALBEDO = mix(vec3(.83,.86,.89),vec3(.92,.81,.68),state.b);
}
