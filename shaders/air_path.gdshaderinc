uniform bool fort_optics = false;
uniform sampler2D fort_clear_hdr : filter_linear, repeat_disable;
uniform sampler2D fort_prefix : filter_nearest, repeat_disable;
uniform vec4 fort_air;
uniform float fort_near;

vec4 path_prefix(vec2 uv,float distance_to_eye) {
	if (!fort_optics) {return vec4(0.,0.,0.,1.);}
	float t = fort_air.w>.5 ? distance_to_eye/fort_air.x : log2(1.+distance_to_eye*4.)/log2(1.+fort_air.x*4.);
	float slice = clamp(t*fort_air.y-1.,0.,fort_air.y-1.);
	ivec2 extent = textureSize(fort_prefix,0)/ivec2(8,int(fort_air.y)/8);
	ivec2 column = clamp(ivec2(uv*vec2(textureSize(fort_clear_hdr,0))/fort_air.z),ivec2(0),extent-1);
	int i = int(slice);
	int j = min(i+1,int(fort_air.y)-1);
	vec4 a = texelFetch(fort_prefix,column+extent*ivec2(i%8,i/8),0);
	vec4 b = texelFetch(fort_prefix,column+extent*ivec2(j%8,j/8),0);
	return mix(vec4(0.,0.,0.,1.),mix(a,b,fract(slice)),min(1.,t*fort_air.y));
}

