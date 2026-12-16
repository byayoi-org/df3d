uniform vec3 climate = vec3(0.0); // wetness, snow, cloud cover
uniform sampler2D rain_height : filter_nearest, repeat_disable;
uniform sampler2D snow_marks : filter_linear, repeat_disable;
uniform vec3 weather_origin=vec3(0.);
uniform float puddles=0.;
uniform sampler2D probes : filter_nearest, repeat_disable;
uniform vec3 probe_origin;
uniform bool use_probes = false;
uniform bool indirect = true;

uniform sampler2DArray probe_openings : filter_linear_mipmap, repeat_disable;
uniform sampler2D probe_surfaces : filter_nearest, repeat_disable;
uniform sampler2D probe_links : filter_nearest, repeat_disable;
uniform bool filtered_probes = true;
uniform bool smooth_samples = true;

int link_bits(vec4 data) {
	return int(round(data.r*255.0));
}

bool passage(int a, int b, int side) {
	return (a & (1 << side)) != 0 && (b & (1 << (side^1))) != 0;
}

vec4 incoming(vec4 data, vec3 normal, vec4 field) {
	vec3 moment = (data.gba*255.0-128.0)/127.0;
	return vec4(field.rgb*clamp(1.0+.68*dot(moment,normal),.4,1.6),field.a);
}

// Resolve the vertical path at each tap before filtering across a landing.
// Only the stair column can draw light from below a neighbouring slab.
vec4 probe_column(ivec2 at, vec3 normal, vec4 links, vec4 field, float vertical) {
	vec4 value = incoming(links,normal,field);
	int side = vertical > 0.0 ? 4 : 5;
	if (vertical != 0.0 && (link_bits(links) & (1 << side)) != 0) {
		ivec2 other = at + ivec2(0, vertical > 0.0 ? 64 : -64);
		vec4 next_links = texelFetch(probe_links,other,0);
		if ((link_bits(next_links) & (1 << (side^1))) != 0) {
			vec4 next = incoming(next_links,normal,texelFetch(probes,other,0));
			value = mix(value,next,abs(vertical));
		}
	}
	return value;
}

// Coordinates are cell-centred. Test both paths to a diagonal so even
// touching wall corners cannot exchange energy. Never clamp into another
// storey's row of the 64 x 192 atlas.
vec4 probe_plane(ivec2 here, ivec2 step_dir, vec2 weight, vec3 normal, vec4 links, vec4 center, float vertical) {
	ivec2 at_x = here+ivec2(step_dir.x,0);
	ivec2 at_z = here+ivec2(0,step_dir.y);
	int sx = step_dir.x > 0 ? 0 : 1;
	int sz = step_dir.y > 0 ? 2 : 3;
	int bits = link_bits(links);
	vec2 remain = 1.0-weight;
	float total = remain.x*remain.y;
	vec4 sum = probe_column(here,normal,links,center,vertical)*total;
	int row = here.y%64+step_dir.y;
	bool valid_x = at_x.x >= 0 && at_x.x < 64;
	bool valid_z = row >= 0 && row < 64;
	vec4 link_x = vec4(0.0);
	vec4 link_z = vec4(0.0);
	if (valid_x) {
		link_x = texelFetch(probe_links,at_x,0);
		valid_x = passage(bits,link_bits(link_x),sx);
	}
	if (valid_z) {
		link_z = texelFetch(probe_links,at_z,0);
		valid_z = passage(bits,link_bits(link_z),sz);
	}
	if (valid_x) {
		float w = weight.x*remain.y;
		sum += probe_column(at_x,normal,link_x,texelFetch(probes,at_x,0),vertical)*w;
		total += w;
	}
	if (valid_z) {
		float w = remain.x*weight.y;
		sum += probe_column(at_z,normal,link_z,texelFetch(probes,at_z,0),vertical)*w;
		total += w;
	}
	if (valid_x && valid_z) {
		vec4 diag = texelFetch(probe_links,here+step_dir,0);
		if (passage(link_bits(link_x),link_bits(diag),sz) && passage(link_bits(link_z),link_bits(diag),sx)) {
			float w = weight.x*weight.y;
			sum += probe_column(here+step_dir,normal,diag,texelFetch(probes,here+step_dir,0),vertical)*w;
			total += w;
		}
	}
	return sum/total;
}

const vec3 PROBE_EXTENT = vec3(64.,3.,64.);

// Keep the wall's sky exposure continuous across the edge of the local
// volume. Reflected room light may only come from inside that volume.
float probe_margin(vec3 point) {
	vec3 edge = min(point,PROBE_EXTENT-point);
	return min(edge.x,min(edge.y,edge.z));
}

vec4 sample_probes(vec3 p, vec3 normal, float plant, out float weather_sky) {
	weather_sky = 1.0;
	if (!use_probes) { return vec4(0.0,0.0,0.0,1.0); }
	vec4 outside = vec4(0.0,0.0,0.0,.42);
	vec3 point = p + normal * .12 - probe_origin;
	if (plant > 0.0) {
		// Keep the normal bias of roots and low leaves above their slab.
		float ground = floor(p.y - probe_origin.y + .005);
		point.y = max(point.y,ground + .001);
	}
	float margin = probe_margin(point);
	if (margin <= -1.) {
		weather_sky = outside.a;
		return outside;
	}
	// Hold only the exhausted coordinate at the last cell centre. The
	// other axes must still interpolate along the facade and its openings.
	point = clamp(point,vec3(.5),PROBE_EXTENT-.5);
	float fade = smoothstep(0.,1.,-margin);
	vec3 q = floor(point);
	ivec2 here = ivec2(int(q.x),int(q.z + q.y*64.0));
	vec4 field = texelFetch(probes,here,0);
	weather_sky = field.a;
	vec4 links = texelFetch(probe_links,here,0);
	int bits = link_bits(links);
	if ((bits & 64) == 0) {
		weather_sky = outside.a*fade;
		return outside*fade;
	}
	if (filtered_probes || plant > 0.) {
		if (smooth_samples) {
			vec3 f = fract(point)-.5;
			ivec2 dir = ivec2(mix(vec2(-1.0),vec2(1.0),step(vec2(0.0),f.xz)));
			field = probe_plane(here,dir,abs(f.xz),normal,links,field,f.y);
		} else {
			field = incoming(links,normal,field);
		}
	}
	field.rgb *= smoothstep(0.,.75,margin);
	field = mix(field,outside,fade);
	// Diffuse sky follows connected light samples. Rain and snow still
	// follow the local roof, with gradual coverage through a canopy.
	weather_sky = mix(weather_sky,outside.a,fade);
	if (weather_sky > 0.0) { weather_sky = mix(weather_sky,field.a,plant); }
	return field;
}

vec4 irradiance(vec3 p, vec3 normal) {
	float sky;
	vec4 field = sample_probes(p,normal,0.0,sky);
	// These callers also use alpha directly for weather exposure.
	return vec4(field.rgb,sky);
}

vec4 fortress_radiance(vec4 field) {
	if (!filtered_probes || !use_probes) { return vec4(0.0); }
	// RADIANCE.a replaces the engine sky. A lamp can brighten a room
	// without opening the roof, even when a reflection ray has no hit.
	return vec4(field.rgb*.36,1.0-clamp(field.a,0.0,1.0));
}

// Trace the reflected direction through the same paired openings used
// for diffuse transport. Only opaque, known hits override a room capture.
// The slab of a descending crossing belongs to the current cell.
vec4 room_reflection(vec3 p, vec3 n, vec3 eye, float rough, vec4 field) {
	vec4 result = fortress_radiance(field);
	if (!indirect || !filtered_probes || !use_probes || rough>=.55 || distance(p,eye)>15.0) {
		return result;
	}
	vec3 start = p+n*.08-probe_origin;
	float confidence = smoothstep(0.,.75,probe_margin(start));
	if (confidence <= 0.) { return result; }
	vec3 ray = reflect(normalize(p-eye),n);
	ivec3 cell = ivec3(floor(start));
	ivec3 extent = ivec3(PROBE_EXTENT);
	ivec3 delta = ivec3(sign(ray));
	vec3 step_size = 1.0/max(abs(ray),vec3(.00001));
	vec3 t = mix(fract(start),vec3(1.0)-fract(start),step(vec3(0.0),ray))*step_size;
	ivec2 src = ivec2(cell.x,cell.z+cell.y*64);
	vec4 outgoing = texelFetch(probe_links,src,0);
	vec3 filter_color = vec3(1.0);
	int panes = 0;
	float begin_at = 0.;
	if ((link_bits(outgoing)&64)==0) { return result; }
	for (int i=0;i<12;i++) {
		int axis = t.x<t.y ? (t.x<t.z ? 0 : 2) : (t.y<t.z ? 1 : 2);
		float travel = t[axis];
		vec4 pane = texelFetch(probe_surfaces,src,0);
		if (pane.a>.01 && pane.a<.99) {
			int kind = pane.a>.25 && pane.a<.75 ? 0 : int(round(25.*min(pane.a,1.-pane.a)));
			int plane = kind==3 || kind==4 ? 1 : (pane.a>.5 ? 0 : 2);
			if (abs(ray[plane])>.0001) {
				float hit = (float(cell[plane])+(plane==1 ? .04 : .5)-start[plane])/ray[plane];
				if (hit>=begin_at && hit<travel) {
					vec3 at = start+ray*hit-vec3(cell);
					vec2 uv = plane==1 ? at.xz : vec2(plane==0 ? 1.-at.z : at.x,at.y/(kind==5 ? 1. : .68));
					if (any(lessThan(uv,vec2(0.))) || any(greaterThan(uv,vec2(1.)))) { break; }
					float lod = clamp(log2(max(1.,hit*rough*24.)),0.,6.);
					float through = textureLod(probe_openings,vec3(uv,float(kind)),lod).r;
					vec2 slope = plane==1 ? ray.xz : vec2(plane==0 ? -ray.z : ray.x,ray.y/(kind==5 ? 1. : .68));
					vec2 d = slope*(kind==5 ? .36 : ((kind==0 || kind==6) ? .15 : .04))/ray[plane];
					if (any(greaterThan(abs(uv-.5)+abs(d),vec2(.5)))) { break; }
					through = min(through,min(textureLod(probe_openings,vec3(uv+d,float(kind)),lod).r,
						textureLod(probe_openings,vec3(uv-d,float(kind)),lod).r));
					if (through<.01) { break; }
					filter_color *= through;
					if (kind==0 || kind==6) {
						panes++;
						if (panes>2) { break; }
						filter_color *= pow(mix(vec3(.82),pane.rgb,.3),vec3(1./max(.3,abs(ray[plane]))));
					}
				}
			}
		}
		begin_at = travel;
		if (travel>8.0) { break; }
		t[axis] += step_size[axis];
		cell[axis] += delta[axis];
		if (cell[axis]<0 || cell[axis]>=extent[axis]) { break; }
		int side = (axis==0 ? 0 : (axis==2 ? 2 : 4))+int(delta[axis]<0);
		ivec2 dst = ivec2(cell.x,cell.z+cell.y*64);
		vec4 next_link = texelFetch(probe_links,dst,0);
		if (!passage(link_bits(outgoing),link_bits(next_link),side)) {
			ivec2 face = side==5 && (link_bits(outgoing)&32)==0 ? src : dst;
			vec4 albedo = texelFetch(probe_surfaces,face,0);
			if (albedo.a<.75) { break; }
			vec3 normal = vec3(0.0);
			normal[axis] = -float(delta[axis]);
			vec4 light_sample = incoming(outgoing,normal,texelFetch(probes,src,0));
			vec3 reflected = filter_color*albedo.rgb*(light_sample.rgb + vec3(.46,.52,.6)*light_sample.a);
			float weight = .38*confidence*(1.0-smoothstep(.25,.55,rough))*(1.0-smoothstep(4.0,8.0,travel));
			float alpha = weight+(1.0-weight)*result.a;
			return vec4(mix(result.rgb,reflected,weight/max(.001,alpha)),alpha);
		}
		src = dst;
		outgoing = next_link;
	}
	return result;
}

vec4 fortress_ambient(vec4 field, vec3 n, float energy) {
	// The field already contains bounced energy. Only open directions
	// receive diffuse skylight, independent of cutaway inspection.
	float horizon = clamp(.5+.5*n.y,0.,1.);
	vec3 sky = mix(vec3(.54,.59,.67),vec3(.8,.89,1.),horizon)*field.a*energy;
	return vec4(field.rgb+sky,indirect && use_probes ? 1.0 : 0.0);
}


vec2 weather_uv(vec3 p) {
	return (p.xz-weather_origin.xy)/(max(.001,weather_origin.z)*vec2(textureSize(rain_height,0)));
}

float exposure_at(vec3 p,float sky) {
	if(weather_origin.z<=0.){return sky;}
	vec2 uv=weather_uv(p);
	if(any(lessThan(uv,vec2(0))) || any(greaterThanEqual(uv,vec2(1)))){return sky;}
	float h=textureLod(rain_height,uv,0.).r;
	return sky*smoothstep(h-.44,h-.14,p.y);
}

float snow_depth(vec3 p,float sky) {
	float pressure=weather_origin.z>0. ? textureLod(snow_marks,weather_uv(p),0.).r : 0.;
	return climate.y*exposure_at(p,sky)*(1.-.92*pressure);
}

vec3 snow_normal(vec3 p,vec3 n,float sky) {
	if(climate.y<=.001 || n.y<.3 || weather_origin.z<=0.){return n;}
	vec3 dx=vec3(.16,0.,0.), dz=dx.yzx;
	vec2 gradient=vec2(snow_depth(p-dx,sky)-snow_depth(p+dx,sky),snow_depth(p-dz,sky)-snow_depth(p+dz,sky));
	return normalize(n+vec3(gradient.x,0.,gradient.y)*.23);
}

void layer_weather(int flags, vec3 point, vec3 normal, float sky, float t, inout vec3 base, inout float rough) {
	float wet = ((flags&512)==0 ? climate.x : 0.0)*exposure_at(point,sky);
	float snow = ((flags&256)==0 ? snow_depth(point,sky) : 0.0)*smoothstep(.3,.96,normal.y);
	float frost = ((flags&128)==0 ? climate.y : 0.0)*exposure_at(point,sky)*.14;
	base = mix(base*(1.0-.22*wet),vec3(.79,.85,.9),max(snow,frost));
	rough = mix(mix(rough,mix(.24,.065,puddles*smoothstep(.8,1.,normal.y)),wet),.83,snow);
	if ((flags&1024)!=0) { rough-=frost*.4*pow(abs(sin(dot(point,vec3(72,89,61))+t*.5)),16.0); }
}

void weather(vec3 point, vec3 normal, float sky, float t, inout vec3 base, inout float rough) {
	float wet = climate.x * exposure_at(point,sky) * (.95+.05*sin(point.x*1.75+point.z+t*.05));
	float snow = snow_depth(point,sky) * smoothstep(.3,.96,normal.y);
	base = mix(base * (1.0-.22*wet), vec3(.79,.85,.9), snow);
	rough = mix(mix(rough, .13, wet), .83, snow);
}

// A staggered row of short, hollow-ground cuts. The trough and its
// sloping shoulders share a footprint, including on rounded corners.
void tool_cut(vec3 point, vec3 tangent, vec3 across, float ceiling, float strength,
		inout vec3 color, inout vec3 normal, inout float rough, inout float occ) {
	float run = dot(point,tangent);
	float drift = .035*sin(2.8*run)+.11*run;
	vec2 plane = vec2(run,dot(point,across)+drift)/vec2(.24,mix(.055,.10,ceiling));
	float row = floor(plane.y);
	plane.x += .5*mod(row,2.)+.19*sin(2.31*row);
	vec2 cell = floor(plane);
	float seed = fract(52.982*fract(dot(cell,vec2(.06711056,.00583715))));
	vec2 p = fract(plane)-.5;
	float taper = 1.-smoothstep(.16,.47,abs(p.x));
	float h = p.y+.18*(seed-.5)+p.x*(seed-.5)*.24+.23*p.x*p.x;
	float width = .13+.14*seed;
	float slope = clamp(h/width,-1.,1.);
	float hollow = 1.-slope*slope;
	float weight = strength*taper*hollow;
	float profile = (.36+.64*seed)*weight;
	float pit = profile*hollow;
	vec3 direction = across+tangent*(.11+.098*cos(2.8*run));
	vec3 nick = direction*(.63*profile*slope);
	normal = normalize(normal+nick-normal*dot(normal,nick));
	color *= 1.+.07*seed*weight-.26*pit;
	occ *= 1.-.18*pit;
	rough += .09*pit;
}

vec3 normal_layer(vec3 n, vec3 u, vec3 v, vec2 rg) {
	vec2 xy = rg * 2.0 - 1.0;
	vec3 bump = u*xy.x - v*xy.y;
	return normalize(bump - n * dot(n,bump) + n * sqrt(max(.001,1.0-dot(xy,xy))));
}

#include "res://shaders/air_path.gdshaderinc"

// Screen signals contain incoming light only. The surface owns the BRDF.
uniform sampler2D fort_local_light : filter_nearest, repeat_disable;
uniform sampler2D fort_sun_filter : filter_nearest, repeat_disable;
uniform sampler2D fort_light_guide : filter_nearest, repeat_disable;
uniform sampler2D fort_edge_map : filter_nearest, repeat_disable;
uniform sampler2D fort_diffuse : filter_nearest, repeat_disable;
uniform sampler2D fort_glossy : filter_nearest, repeat_disable;
uniform sampler2D fort_front : filter_nearest, repeat_disable;
uniform sampler2D fort_absorb : filter_nearest, repeat_disable;
uniform sampler2D fort_wet_light : filter_nearest, repeat_disable;
uniform sampler2D fort_submerged : filter_nearest, repeat_disable;
uniform sampler2D fort_back : filter_nearest, repeat_disable;
uniform sampler2D fort_interface_gloss : filter_nearest, repeat_disable;

vec3 local_direct(vec2 uv,vec3 pigment,float metal,float spec) {
	if (!fort_optics) {return vec3(0.);}
	vec4 diffuse_light = textureLod(fort_local_light,uv*vec2(1.,.5),0.);
	vec4 reflected = textureLod(fort_local_light,uv*vec2(1.,.5)+vec2(0.,.5),0.);
	vec3 grazing = vec3(diffuse_light.a,reflected.a,textureLod(fort_sun_filter,uv,0.).a);
	vec3 f0 = mix(vec3(.16*spec*spec),min(pigment,vec3(1.)),metal);
	return diffuse_light.rgb*pigment*(1.-metal)*(1.-f0)+reflected.rgb*f0+grazing;
}

vec4 incoming_signal(sampler2D signal_map,vec2 uv) {
	ivec2 dims=textureSize(fort_sun_filter,0);
	ivec2 pixel=clamp(ivec2(uv*vec2(dims)),ivec2(0),dims-1);
	ivec2 base=ivec2(texelFetch(fort_edge_map,pixel/16,0).xy);
	if (base.x>=0) {return texelFetch(signal_map,base+pixel%16,0);}
	ivec2 center=pixel/2;
	vec4 plane=texelFetch(fort_light_guide,center,0);
	if (plane.w<=0.) {return vec4(0.);}
	vec4 total=vec4(0.);
	float sum=0.;
	for(int i=0;i<4;i++) {
		ivec2 q=min(center+ivec2(i&1,i>>1),textureSize(fort_light_guide,0)-1);
		vec4 other=texelFetch(fort_light_guide,q,0);
		vec2 bilinear=1.-abs(vec2(q)-vec2(pixel)*.5);
		float w=bilinear.x*bilinear.y*smoothstep(.88,.98,dot(other.xyz,plane.xyz));
		w*=1.-smoothstep(.005+.003*plane.w,.025+.012*plane.w,abs(other.w-plane.w));
		if(w<=0.) {continue;}
		ivec2 adjacent=ivec2(texelFetch(fort_edge_map,q/8,0).xy);
		ivec2 address=adjacent.x<0?q:adjacent+(q*2)%16;
		vec4 radiance=texelFetch(signal_map,address,0);
		total+=vec4(radiance.rgb*radiance.a,radiance.a)*w;
		sum+=w;
	}
	return vec4(total.rgb/max(.0001,total.a),total.a/max(.0001,sum));
}

vec4 surface_diffuse(vec2 uv,vec4 coarse) {
	if (!fort_optics || !indirect) {return coarse;}
	vec4 fine = incoming_signal(fort_diffuse,uv);
	return vec4(mix(coarse.rgb,fine.rgb,fine.a),coarse.a);
}

vec4 surface_gloss(vec2 uv,vec4 coarse) {
	if (!fort_optics || !indirect) {return coarse;}
	vec4 incoming_light = incoming_signal(fort_glossy,uv);
	float weight = incoming_light.a+(1.-incoming_light.a)*coarse.a;
	return vec4(mix(coarse.rgb,incoming_light.rgb,incoming_light.a/max(.0001,weight)),weight);
}

vec4 interface_reflection(vec2 screen,float signed_depth,vec4 capture,vec4 coarse) {
	float coverage=capture.a+(1.-capture.a)*coarse.a;
	coarse=vec4(mix(coarse.rgb,capture.rgb,capture.a/max(.0001,coverage)),coverage);
	if (!fort_optics) {return coarse;}
	float z=textureLod(fort_front,screen,0.).x;
	if (z*signed_depth<=0.) {return coarse;}
	vec4 fine=textureLod(fort_interface_gloss,screen,0.);
	float tolerance=.006+abs(z)*.001;
	fine.a*=1.-smoothstep(tolerance,tolerance*3.,abs(z-signed_depth));
	float weight=fine.a+(1.-fine.a)*coarse.a;
	return vec4(mix(coarse.rgb,fine.rgb,fine.a/max(.0001,weight)),weight);
}

vec3 segment_light(vec4 a,vec4 b,vec3 radiance) {
	if (a.a<.001) {return vec3(0.);}
	return max(vec3(0.),b.rgb-a.rgb)/a.a+clamp(b.a/a.a,0.,1.)*radiance;
}

vec3 interface_light(vec2 screen,vec2 refracted,vec3 vertex,vec3 transmission,vec3 background,mat4 inv_lens,vec3 room_light,float focus) {
	if (!fort_optics) {return background*transmission;}
	vec4 fort_air=prefix_info(0);
	float fort_near=prefix_info(1).x;
	float z=-vertex.z;
	float slope=fort_air.w>.5?1.:length(vertex)/max(.00001,z);
	vec4 a=path_prefix(screen,max(0.,z-fort_near)*slope);
	if (a.a<.003) {return a.rgb;}
	vec4 first=textureLod(fort_front,screen,0.);
	vec4 entry=textureLod(fort_front,refracted,0.);
	vec4 clear_color=textureLod(fort_clear_hdr,refracted,0.);
	float hit=abs(entry.r);
	if (any(lessThan(refracted,vec2(0.)))||any(greaterThanEqual(refracted,vec2(1.)))||
		first.r*entry.r<=0.||abs(hit-z)>.08+.04*z||(clear_color.a>0.&&clear_color.a<=hit)) {
		return a.rgb+a.a*transmission*room_light;
	}
	vec4 exit_ray=inv_lens*vec4(refracted*2.-1.,1.,1.);
	float scale=fort_air.w>.5?1.:length(exit_ray.xyz)/max(.00001,-exit_ray.z);
	float start=max(0.,hit-fort_near)*scale;
	vec4 enter=path_prefix(refracted,start);
	float end_at=clear_color.a>0.?max(start,(clear_color.a-fort_near)*scale):fort_air.x;
	vec4 b=path_prefix(refracted,end_at);
	vec4 next=textureLod(fort_back,refracted,0.);
	float second=(abs(next.r)-fort_near)*scale;
	vec3 source=clear_color.rgb*exp(-textureLod(fort_absorb,refracted,0.).rgb)*(1.+focus);
	float crossing=textureLod(fort_submerged,refracted,0.).r;
	float water=max(0.,crossing-fort_near)*scale;
	vec4 wet=crossing>0.?textureLod(fort_wet_light,refracted,0.):vec4(0.);
	vec3 water_tr=exp(-vec3(.65625,.24375,.14375)*3.2*abs(wet.a));
	if (wet.a>0.&&water>=start-.004&&water<end_at) {
		float exit_at=min(water+wet.a,end_at);
		vec4 rear=path_prefix(refracted,exit_at);
		source=wet.rgb+water_tr*segment_light(rear,b,source);
		end_at=water;
		b=path_prefix(refracted,end_at);
	}
	if (next.r<0.&&second>start+.004&&second<end_at) {
		vec4 middle=path_prefix(refracted,second);
		source=next.gba*segment_light(middle,b,source);
		b=middle;
	}
	vec3 result=a.rgb+a.a*transmission*segment_light(enter,b,source);
	if (wet.a<0.) {result=wet.rgb+water_tr*result;}
	return result;
}
