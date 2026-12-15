shader_type canvas_item;

void fragment(){
	vec2 p = UV - vec2(0.46,0.47);
	float r = length(p*vec2(1.1,1.25));
	float noise = fract(sin(dot(floor(FRAGCOORD.xy),vec2(12.9898,78.233)))*43758.5453);
	COLOR = vec4(mix(vec3(0.125,0.177,0.196),vec3(0.025,0.051,0.073),smoothstep(0.08,0.87,r)) + (noise-0.5)*0.009,1.0);
}
