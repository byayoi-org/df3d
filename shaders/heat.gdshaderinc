// RGB is the scene-linear source colour. W is mean intensity per tile².
// Radius is the projected emitting disc in tiles, independent of the
// distance regularisation used at the centre of a point source.
uniform vec4 fort_heat;
uniform float flame_time;

float flame_pulse(vec2 origin) {
	float phase=dot(floor(origin)+.5,vec2(3.1,5.7));
	return 1.+.012*sin(flame_time*3.2+phase)+.006*sin(flame_time*5.7-phase);
}

vec3 hot_surface(vec2 origin) {
	return fort_heat.rgb*(fort_heat.w*flame_pulse(origin)/(PI*.18*.18));
}
