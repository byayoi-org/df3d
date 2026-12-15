uniform vec3 climate = vec3(0.0); // wetness, snow, cloud cover
uniform sampler2D rain_height : filter_nearest, repeat_disable;
uniform sampler2D snow_marks : filter_linear, repeat_disable;
uniform vec3 weather_origin=vec3(0.);
uniform float puddles=0.;
uniform sampler2D probes : filter_nearest, repeat_disable;
uniform vec3 probe_origin;
uniform bool use_probes = false;
uniform bool indirect = true;
const float SECTION_FILL = .36;
uniform bool immersive = false;
uniform bool below_cut = false;

uniform sampler2D probe_links : filter_nearest, repeat_disable;
uniform bool filtered_probes = true;
uniform bool smooth_samples = true;
uniform float transition_fill = 0.0;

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

// Coordinates are cell-centred. Test both paths to a diagonal so even
// touching wall corners cannot exchange energy. Never clamp into another
// storey's row of the 64 x 192 atlas.
vec4 probe_plane(ivec2 here, ivec2 step_dir, vec2 weight, vec3 normal, vec4 links, vec4 center) {
	ivec2 at_x = here+ivec2(step_dir.x,0);
	ivec2 at_z = here+ivec2(0,step_dir.y);
	int sx = step_dir.x > 0 ? 0 : 1;
	int sz = step_dir.y > 0 ? 2 : 3;
	int bits = link_bits(links);
	vec2 remain = 1.0-weight;
	float total = remain.x*remain.y;
	vec4 sum = incoming(links,normal,center)*total;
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
		sum += incoming(link_x,normal,texelFetch(probes,at_x,0))*w;
		total += w;
	}
	if (valid_z) {
		float w = remain.x*weight.y;
		sum += incoming(link_z,normal,texelFetch(probes,at_z,0))*w;
		total += w;
	}
	if (valid_x && valid_z) {
		vec4 diag = texelFetch(probe_links,here+step_dir,0);
		if (passage(link_bits(link_x),link_bits(diag),sz) && passage(link_bits(link_z),link_bits(diag),sx)) {
			float w = weight.x*weight.y;
			sum += incoming(diag,normal,texelFetch(probes,here+step_dir,0))*w;
			total += w;
		}
	}
	return sum/total;
}

vec4 sample_probes(vec3 p, vec3 normal, float plant, out float weather_sky) {
	weather_sky = 1.0;
	if (!use_probes) { return vec4(0.0,0.0,0.0,1.0); }
	vec4 outside = vec4(0.0,0.0,0.0,.42);
	vec3 point = p + normal * .12 - probe_origin;
	vec3 size = vec3(64.0,3.0,64.0);
	float fade = 0.0;
	if (any(lessThan(point,vec3(0.0))) || any(greaterThanEqual(point,size))) {
		weather_sky = outside.a;
		if (plant <= 0.0) { return outside; }
		// Only fade beyond the volume. Never add fallback sky inside a roofed cell.
		float distance_to_grid = distance(point,clamp(point,vec3(0.0),size));
		if (distance_to_grid >= 1.0) { return outside; }
		fade = mix(1.0,smoothstep(0.0,1.0,distance_to_grid),plant);
		point = clamp(point,vec3(.5),size-.5);
	}
	vec3 q = floor(point);
	ivec2 here = ivec2(int(q.x),int(q.z + q.y*64.0));
	vec4 field = texelFetch(probes,here,0);
	weather_sky = field.a;
	if (!filtered_probes && plant <= 0.0) { return field; }
	vec4 links = texelFetch(probe_links,here,0);
	int bits = link_bits(links);
	if ((bits & 64) == 0) { return outside*fade; }
	if (!smooth_samples) { return mix(incoming(links,normal,field),outside,fade); }
	vec3 f = fract(point)-.5;
	ivec2 dir = ivec2(mix(vec2(-1.0),vec2(1.0),step(vec2(0.0),f.xz)));
	field = probe_plane(here,dir,abs(f.xz),normal,links,field);
	// Blend vertically only through a real opening, never across a slab.
	int up = f.y > 0.0 ? 1 : -1;
	int side = up > 0 ? 4 : 5;
	if ((bits & (1 << side)) != 0 && int(q.y)+up >= 0 && int(q.y)+up < 3) {
		ivec2 other = here + ivec2(0,64*up);
		vec4 next_links = texelFetch(probe_links,other,0);
		if (passage(bits,link_bits(next_links),side)) {
			vec4 next = probe_plane(other,dir,abs(f.xz),normal,next_links,texelFetch(probes,other,0));
			field = mix(field,next,abs(f.y));
		}
	}
	// Bark and leaves span cells with different canopy coverage. Use the
	// same connected weights for skylight, keeping other surfaces local.
	field.a = mix(weather_sky,field.a,plant);
	field = mix(field,outside,fade);
	// Canopy shade varies gradually, but a roof still keeps rain and snow out.
	if (weather_sky > 0.0) { weather_sky = field.a; }
	return field;
}

vec4 irradiance(vec3 p, vec3 normal) {
	float sky;
	return sample_probes(p,normal,0.0,sky);
}

vec4 fortress_radiance(vec4 field) {
	if (!filtered_probes || !use_probes) { return vec4(0.0); }
	// Suppress the sky fallback in an unlit volume, leaving scene captures
	// and direct specular to supply the highlights near an actual source.
	float energy = max(field.r,max(field.g,field.b));
	float shield = (1.0-field.a)*(1.0-smoothstep(.0,.18,energy));
	return vec4(field.rgb*.36,shield);
}

// The exposed cut receives direct sun. Below it, a roof removes skylight
// without attenuating lamp bounce and the room's diffuse fill a second time.
float fortress_ao(float sky) {
	return below_cut || immersive ? mix(.82,1.0,sky) : max(SECTION_FILL,.18+.82*sky);
}

vec4 fortress_ambient(vec4 field, vec3 n, float energy) {
	vec3 ambient = vec3(.8,.89,1.0) * energy;
	if (below_cut || immersive) {
		// Compatibility shades in sRGB, Forward+ in linear light.
		float fill = immersive ? 0.0 : (OUTPUT_IS_SRGB ? .36 : .51);
		if (filtered_probes && immersive) {
			fill = transition_fill * (OUTPUT_IS_SRGB ? .36 : .51);
		}
		vec3 room = vec3(.77,.89,1.0) * fill * (.95 + .1*n.y);
		ambient = mix(room,ambient,field.a);
	} else {
		ambient *= max(SECTION_FILL,field.a);
	}
	ambient += field.rgb;
	return vec4(ambient, indirect && use_probes ? 1.0 : 0.0);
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

vec3 normal_layer(vec3 n, vec3 u, vec3 v, vec2 rg) {
	vec2 xy = rg * 2.0 - 1.0;
	vec3 bump = u*xy.x - v*xy.y;
	return normalize(bump - n * dot(n,bump) + n * sqrt(max(.001,1.0-dot(xy,xy))));
}
