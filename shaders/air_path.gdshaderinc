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
	ivec2 extent = textureSize(fort_prefix,0)/ivec2(8,int(fort_air.y)/8+1);
	vec2 grid = clamp(uv*prefix_info(1).zw/fort_air.z-.5,vec2(0.),vec2(extent)-1.);
	vec4 result = vec4(0.);
	for (int k=0;k<4;k++) {
		ivec2 offset = ivec2(k%2,k/2);
		ivec2 q = min(extent-1,ivec2(grid)+offset);
		vec2 w = mix(1.-fract(grid),fract(grid),vec2(offset));
		int last = int(texelFetch(fort_prefix,q+ivec2(0,extent.y*(int(fort_air.y)/8)),0).r);
		int i = min(int(slice),last);
		int j = min(i+1,last);
		vec4 a = texelFetch(fort_prefix,q+extent*ivec2(i%8,i/8),0);
		vec4 b = texelFetch(fort_prefix,q+extent*ivec2(j%8,j/8),0);
		result += mix(a,b,fract(slice))*w.x*w.y;
	}
	return mix(vec4(0.,0.,0.,1.),result,min(1.,t*fort_air.y));
}
