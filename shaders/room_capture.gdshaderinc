uniform bool use_room_atlas;
uniform sampler2D room_atlas : filter_nearest, repeat_disable;


vec4 room_capture(vec3 point, vec3 dir, float rough) {
	vec4 source = texelFetch(room_atlas,ivec2(0,864),0);
	int slot = int(source.w)-1;
	vec3 extent = texelFetch(room_atlas,ivec2(1,864),0).xyz;
	vec3 delta = point-source.xyz;
	if (slot<0 || any(greaterThanEqual(abs(delta),extent))) { return vec4(0.0); }
	// Do not project the capture across a partition or a closed hatch.
	ivec3 prev = ivec3(floor(source.xyz-probe_origin));
	int steps = int(ceil(length(delta)*3.0));
	for (int i=1;i<=steps;i++) {
		ivec3 next = ivec3(floor(source.xyz-probe_origin+delta*(float(i)/float(steps))));
		if (all(equal(prev,next))) { continue; }
		ivec3 d = next-prev;
		if (dot(abs(vec3(d)),vec3(1.0))>1.0 || any(lessThan(next,ivec3(0))) || any(greaterThanEqual(next,ivec3(64,3,64)))) { return vec4(0.0); }
		int side = d.x!=0 ? int(d.x<0) : (d.z!=0 ? 2+int(d.z<0) : 4+int(d.y<0));
		int first = link_bits(texelFetch(probe_links,ivec2(prev.x,prev.z+64*prev.y),0));
		int second = link_bits(texelFetch(probe_links,ivec2(next.x,next.z+64*next.y),0));
		if (!passage(first,second,side)) { return vec4(0.0); }
		prev = next;
	}
	vec3 rays = (extent-delta*sign(dir))/max(abs(dir),vec3(.00001));
	vec3 p = delta+dir*min(rays.x,min(rays.y,rays.z));
	vec3 a = abs(p);
	int axis = a.x>a.y ? (a.x>a.z?0:2) : (a.y>a.z?1:2);
	int face = 2*axis+int(p[axis]<0.0);
	vec2 uv = (axis==0?p.yz:(axis==1?p.xz:p.xy))*.5/max(.0001,a[axis])+.5;
	ivec2 origin = ivec2(64*face,96*slot);
	vec4 sharp = texelFetch(room_atlas,origin+clamp(ivec2(uv*64.0),ivec2(0),ivec2(63)),0);
	vec4 soft = texelFetch(room_atlas,origin+ivec2(0,64)+clamp(ivec2(uv*32.0),ivec2(0),ivec2(31)),0);
	return mix(sharp,soft,smoothstep(.1,.45,rough));
}

