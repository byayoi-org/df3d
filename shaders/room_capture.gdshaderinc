uniform bool use_room_atlas;
uniform sampler2D room_atlas : filter_nearest, repeat_disable;


int capture_axis(vec3 p) {
	vec3 a = abs(p);
	return a.x>a.y ? (a.x>a.z?0:2) : (a.y>a.z?1:2);
}

vec2 capture_uv(vec3 p,int axis) {
	return (axis==0?p.yz:(axis==1?p.xz:p.xy))*.5/max(.0001,abs(p[axis]))+.5;
}

// Reproject taps outside the face onto the adjacent cube face. Filter
// premultiplied values so an unknown direction never becomes a black patch.
vec4 capture_lobe(int slot,vec3 p,int width) {
	int axis = capture_axis(p);
	vec2 pixel = capture_uv(p,axis)*float(width)-.5;
	vec4 sum = vec4(0.);
	for (int i=0;i<4;i++) {
		vec2 corner = floor(pixel)+vec2(float(i&1),float(i>>1));
		vec2 w = 1.-abs(pixel-corner);
		vec2 uv = (corner+.5)*(2./float(width))-1.;
		float side = sign(p[axis]);
		vec3 ray = axis==0?vec3(side,uv):(axis==1?vec3(uv.x,side,uv.y):vec3(uv,side));
		int next_axis = capture_axis(ray);
		int face = 2*next_axis+int(ray[next_axis]<0.);
		ivec2 coord = ivec2(capture_uv(ray,next_axis)*float(width));
		ivec2 origin = ivec2(64*face,96*slot+(width==32?64:0));
		if ((int(texelFetch(room_atlas,ivec2(1,864),0).w)&(1<<face))!=0) { continue; }
		vec4 tap = texelFetch(room_atlas,origin+clamp(coord,ivec2(0),ivec2(width-1)),0);
		sum += vec4(tap.rgb,1.)*(tap.a*w.x*w.y);
	}
	return sum;
}

vec4 room_capture(vec3 point, vec3 dir, float rough) {
	vec4 source = texelFetch(room_atlas,ivec2(0,864),0);
	int slot = int(source.w)-1;
	vec3 lower = texelFetch(room_atlas,ivec2(1,864),0).xyz;
	vec3 upper = texelFetch(room_atlas,ivec2(2,864),0).xyz;
	vec3 delta = point-source.xyz;
	if (slot<0 || any(lessThan(delta,lower)) || any(greaterThan(delta,upper))) { return vec4(0.0); }
	// Do not project the capture across a partition or a closed hatch.
	vec3 start = source.xyz-probe_origin;
	ivec3 cell = ivec3(floor(start));
	ivec3 target = ivec3(floor(start+delta));
	if (any(lessThan(cell,ivec3(0))) || any(greaterThanEqual(cell,ivec3(64,3,64))) ||
		any(lessThan(target,ivec3(0))) || any(greaterThanEqual(target,ivec3(64,3,64)))) { return vec4(0.); }
	// Visit each crossed cell face once. Marching at constant intervals
	// could cross two faces in one step and reject an open diagonal.
	ivec3 step_dir = ivec3(sign(delta));
	vec3 stride = 1./max(abs(delta),vec3(.000001));
	vec3 edge = mix(fract(start),1.-fract(start),step(vec3(0.),delta))*stride;
	int bits = link_bits(texelFetch(probe_links,ivec2(cell.x,cell.z+64*cell.y),0));
	for (int i=0;i<20;i++) {
		if (all(equal(cell,target))) { break; }
		vec3 t = edge+1e9*step(abs(vec3(cell-target)),vec3(.5));
		int axis = t.x<t.y ? (t.x<t.z?0:2) : (t.y<t.z?1:2);
		int side = (axis==0?0:(axis==2?2:4))+int(step_dir[axis]<0);
		edge[axis] += stride[axis];
		cell[axis] += step_dir[axis];
		int other = link_bits(texelFetch(probe_links,ivec2(cell.x,cell.z+64*cell.y),0));
		if (!passage(bits,other,side)) { return vec4(0.); }
		bits = other;
	}
	if (any(notEqual(cell,target))) { return vec4(0.); }
	vec3 rays = abs(mix(lower,upper,greaterThanEqual(dir,vec3(0.)))-delta)/max(abs(dir),vec3(.00001));
	vec3 p = delta+dir*min(rays.x,min(rays.y,rays.z));
	vec4 color = mix(capture_lobe(slot,p,64),capture_lobe(slot,p,32),smoothstep(.1,.45,rough));
	return vec4(color.rgb/max(.0001,color.a),color.a);
}

