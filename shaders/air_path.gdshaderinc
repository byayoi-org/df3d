uniform bool fort_optics = false;
uniform sampler2D fort_clear_hdr : filter_linear, repeat_disable;
uniform sampler2D fort_prefix : filter_linear, repeat_disable;
// Layout and lens accompany the exact atlas sampled by this material.
vec4 prefix_info(int column) {
	return texelFetch(fort_prefix,ivec2(column,textureSize(fort_prefix,0).y-1),0);
}

vec4 path_prefix(vec2 uv,float distance_to_eye) {
	if (!fort_optics) {return vec4(0.,0.,0.,1.);}
	vec4 fort_air = prefix_info(0);
	float t = fort_air.w>.5 ? distance_to_eye/fort_air.x : log2(1.+distance_to_eye*4.)/log2(1.+fort_air.x*4.);
	float slice = clamp(t*fort_air.y-1.,0.,fort_air.y-1.);
	ivec2 extent = textureSize(fort_prefix,0)/ivec2(8,int(fort_air.y)/8);
	// Interpolate neighbouring columns, clamping to the centres of the
	// outer texels to avoid sampling another slice in the packed atlas.
	vec2 column = clamp(uv*prefix_info(1).zw/fort_air.z,vec2(.5),vec2(extent)-.5);
	vec2 inv_size = 1./vec2(textureSize(fort_prefix,0));
	int i = int(slice);
	int j = min(i+1,int(fort_air.y)-1);
	vec4 a = textureLod(fort_prefix,(column+vec2(extent*ivec2(i%8,i/8)))*inv_size,0.);
	vec4 b = textureLod(fort_prefix,(column+vec2(extent*ivec2(j%8,j/8)))*inv_size,0.);
	return mix(vec4(0.,0.,0.,1.),mix(a,b,fract(slice)),min(1.,t*fort_air.y));
}

