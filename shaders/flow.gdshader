shader_type fog;

uniform vec3 scattering;
uniform float extinction;
uniform float height_bias;
uniform float clock;
uniform float seed;
uniform vec3 drift;

void fog() {
	// Eight samples per axis in a DF cell. The linear gradient and both
	// waves have zero mean, so advection never changes the DF quantity.
	vec3 q = clamp(UVW, vec3(0.0), vec3(.9999));
	vec3 grid = (floor(q * 8.0) + .5) * .125;
	vec3 advected = grid-drift*clock;
	float a = sin(dot(advected,vec3(6.283185,12.56637,6.283185))+seed-clock*height_bias);
	float b = cos(dot(advected,vec3(-12.56637,6.283185,12.56637))+seed*.5+clock*.41);
	float amount = 1.0+height_bias*(grid.y-.5)+.24*a+.14*b;
	DENSITY = extinction*amount*float(SDF <= 0.0);
	ALBEDO = scattering;
}
