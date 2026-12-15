shader_type spatial;
#include "res://shaders/surface.gdshaderinc"

uniform sampler2DArray base_maps : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normal_maps : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray scalar_maps : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray emission_maps : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D records : filter_nearest, repeat_disable;
#include "res://shaders/visibility.gdshaderinc"
uniform bool building;
uniform float transition = 1.0;
uniform bool transition_out = false;
uniform bool visual_displacement = true;
uniform vec4 tile_edges=vec4(0.);
uniform int display = 1;
uniform float spacing = .5;
varying vec3 point;
varying vec3 shifted;
varying vec3 direction;
varying flat vec4 pal0;
varying flat vec4 pal1;
varying flat vec4 pal2;
varying vec4 w0;
varying vec4 w1;
varying vec4 w2;
varying float displacement;

struct Sample {
	vec3 base;
	vec3 normal;
	vec3 emission;
	vec4 pbr;
	float height;
	float mask;
};

vec4 get_record(int id, int field) {
	return texelFetch(records,ivec2(field,id),0);
}

vec2 coords(vec3 p, int plane) {
	if (plane==0) { return p.zy * vec2(1.0,-1.0); }
	if (plane==1) { return p.xz; }
	return p.xy * vec2(1.0,-1.0);
}

Sample sample_row(int id, int plane, vec3 p, vec3 n) {
	vec4 maps = get_record(id,0);
	vec4 extra = get_record(id,1);
	vec4 params = get_record(id,2);
	vec2 uv = coords(p,plane)*params.x;
	vec3 u = plane==0 ? vec3(0,0,1) : vec3(1,0,0);
	vec3 v = plane==1 ? vec3(0,0,1) : vec3(0,-1,0);
	vec4 base = texture(base_maps,vec3(uv,maps.x));
	vec2 rg = texture(normal_maps,vec3(uv,maps.y)).rg;
	vec4 pbr = vec4(texture(scalar_maps,vec3(uv,maps.z)).r, texture(scalar_maps,vec3(uv,maps.w)).r,
		extra.y<0.0 ? 0.0 : texture(scalar_maps,vec3(uv,extra.y)).r,
		extra.z<0.0 ? .5 : texture(scalar_maps,vec3(uv,extra.z)).r);
	vec3 emission = vec3(0.0);
	if (extra.w>=0.0) {
		emission = texture(emission_maps,vec3(uv,extra.w)).rgb * params.w;
	}
	float height = texture(scalar_maps,vec3(uv,extra.x)).r;
	return Sample(base.rgb,normal_layer(n,u,v,rg),emission,pbr,height,base.a);
}

Sample blend(Sample a, Sample b, float w) {
	return Sample(mix(a.base,b.base,w),mix(a.normal,b.normal,w),mix(a.emission,b.emission,w),
		mix(a.pbr,b.pbr,w),mix(a.height,b.height,w),mix(a.mask,b.mask,w));
}

Sample projected_sample(int row, vec3 p, vec3 n, vec3 factors) {
	if (factors.y>.999) { return sample_row(row,1,p,n); }
	Sample side = sample_row(row,0,p,n);
	if (factors.x<.999) {
		side = blend(side,sample_row(row,2,p,n),factors.z);
	}
	if (factors.y>.001) { side = blend(side,sample_row(row,1,p,n),factors.y); }
	return side;
}

vec3 projection(int flags, vec3 n, vec2 curve) {
	float up = smoothstep(.38,.93,abs(n.y));
	if ((flags & 1)==0) { up=1.0; }
	else if ((flags & 6)==0) { up=0.0; }
	float right = clamp(abs(n.z)/max(.001,abs(n.x)+abs(n.z))*curve.x+curve.y,0.0,1.0);
	return vec3(1.0-right,up,right);
}

float height_at(int row, vec3 p, vec3 f) {
	vec4 values = get_record(row,2);
	if (values.y==0.0) { return values.z; }
	float map = get_record(row,1).x;
	float h = textureLod(scalar_maps,vec3(p.xz*values.x,map),0.0).r;
	if (f.y<1.0) {
		float x = textureLod(scalar_maps,vec3(coords(p,0)*values.x,map),0.0).r;
		float z = textureLod(scalar_maps,vec3(coords(p,2)*values.x,map),0.0).r;
		h = mix(mix(x,z,f.z),h,f.y);
	}
	return h*values.y+values.z;
}

void vertex() {
	point = VERTEX;
	direction = NORMAL;
	pal0 = round(CUSTOM0*255.0);
	pal1 = round(CUSTOM1*255.0);
	pal2 = round(CUSTOM2*255.0);
	w0 = CUSTOM3;
	w1 = COLOR;
	w2 = vec4(UV,UV2);
	displacement = 0.0;
	if (!building && visual_displacement) {
		float used_weights = 0.0;
		for (int i=0;i<12;i++) {
			int id = int(i<4 ? pal0[i%4] : (i<8 ? pal1[i%4] : pal2[i%4]));
			if (id>=254) { break; }
			float w = i<4 ? w0[i%4] : (i<8 ? w1[i%4] : w2[i%4]);
			if (w<=0.0) { continue; }
			vec4 record = get_record(id,0);
			int flags = int(get_record(id,3).x);
			vec3 f = projection(flags,NORMAL,get_record(id,2).xy);
			float h = height_at(int(record.x),point,f);
			if (record.z>0.0) {
				vec2 curve=get_record(id,2).zw;
				float amount=clamp(distance(MAIN_CAM_INV_VIEW_MATRIX[3].xyz,point)*curve.x+curve.y,0.0,1.0);
				h=mix(h,height_at(int(record.x)+1,point,f),amount);
			}
			if ((flags&320)==64 && climate.y>0.0) { h += snow_depth(point,sky_at(point,NORMAL))*f.y*.08; }
			displacement += h*w;
			used_weights += w;
		}
		displacement /= max(.00001,used_weights);
		// Different texture mip tails can sample different heights. Keep both
		// owners of a tile edge on the same native vertices and blend inward.
		if (tile_edges.z>tile_edges.x) {
			vec2 d=min(point.xz-tile_edges.xy,tile_edges.zw-point.xz);
			float margin=max(fine_step,.5);
			displacement*=smoothstep(margin,3.*margin,min(d.x,d.y));
		}
		VERTEX += NORMAL*clamp(displacement,-.18,.18);
	}
	shifted = VERTEX;
}

Sample terrain_layer(int id, vec3 p, vec3 n, float dist) {
	vec4 rec = get_record(id,0);
	vec4 detail = get_record(id,1);
	vec4 curve = get_record(id,2);
	int flags = int(get_record(id,3).x);
	vec3 f = projection(flags,n,curve.xy);
	int row = int(rec.x);
	Sample s = projected_sample(row,p,n,f);
	if (rec.z>0.0) {
		Sample overlay = projected_sample(row+1,p,n,f);
		float w = clamp(dist*curve.z+curve.w,0.0,1.0);
		s = blend(s,overlay,clamp(w+(overlay.height-s.height)*rec.w*w*(1.0-w),0.0,1.0));
	}
	float opacity = clamp(dist*detail.x+detail.y,0.0,1.0);
	if (rec.y>rec.z+1.0 && opacity>.001) {
		Sample d = projected_sample(row+int(rec.y)-1,p,n,f);
		float w = opacity * mix(detail.w,detail.z,s.mask) * ((flags&8)!=0 ? s.mask : 1.0);
		if ((flags&16)!=0) { d.normal = normalize(s.normal+d.normal-n); }
		s = blend(s,d,clamp(w,0.0,1.0));
	}
	return s;
}

Sample wall(int slot, int edges, int axis, int state, vec3 p, vec3 n) {
	int id = slot+256;
	vec4 rec = get_record(id,0);
	vec4 ranges = get_record(id,1);
	int row = int(rec.x);
	int face = n.y>.5 ? 1 : (n.y<-.5 ? 2 : 0);
	Sample s = sample_row(row+face,axis,p,n);
	vec2 t = fract(vec2(p[(axis+1)%3],p[(axis+2)%3])/spacing);
	vec4 border = vec4(t,1.0-t);
	float d = 1.0;
	for (int i=0;i<4;i++) {
		if ((edges & (1<<i))!=0) { d=min(d,border[i]); }
	}
	float noise = sample_row(row+5,axis,p,n).height;
	float mix_noise = clamp(noise*ranges.z+ranges.w,0.0,1.0);
	float radius = clamp(rec.y/spacing,.025,.48);
	float edge = 1.0-smoothstep(0.0,radius,d);
	if ((state&8)!=0) {
		edge=max(edge,smoothstep(.3,.7,noise)*.72);
		s.base*=.75+.25*noise;
	}
	if (rec.z>.5 && face==1) { edge=max(edge, .45*mix_noise); }
	if (face!=0 && get_record(id,2).x>.5) { edge=0.0; }
	if (edge>0.0) {
		Sample trim = sample_row(row+(face==1 ? 4 : 3),axis,p,n);
		float amount = pow(edge,max(rec.w,.1));
		amount += amount*(1.0-amount)*((trim.height-s.height)*ranges.x+(mix_noise-.5)*ranges.y);
		s = blend(s,trim,clamp(amount,0.0,1.0));
		vec3 bevel = vec3(0.0);
		for (int j=0;j<4;j++) {
			if ((edges&(1<<j))!=0) { bevel[(axis+1+j%2)%3] += (j<2 ? -1.0 : 1.0)*(1.0-smoothstep(0.0,radius,border[j])); }
		}
		s.normal = normalize(s.normal+bevel*.55);
	}
	return s;
}

void fragment() {
	if (transition<1.0) {
		float threshold=fract(52.982*fract(dot(floor(FRAGCOORD.xy),vec2(.06711,.005837))));
		if ((threshold<transition)==transition_out) { discard; }
	}
	vec3 n = normalize(direction);
	vec3 geom = cross(dFdx(shifted),dFdy(shifted));
	if (visual_displacement && !building && dot(geom,geom)>1e-16) {
		n = normalize(n + normalize(geom)*sign(dot(n,geom))*.55);
	}
	float dist = distance(CAMERA_POSITION_WORLD,point);
	Sample s = Sample(vec3(.48),n,vec3(0.0),vec4(1.0,1.0,0.0,.5),0.0,1.0);
	float total=0.0;
	float largest=0.0;
	float dominant=pal0.x;
	bool missing=false;
	vec4 light_data=world_irradiance(shifted,n,indirect,CAMERA_POSITION_WORLD);
	if (building) {
		s = wall(int(pal0.x),int(pal0.y),int(pal0.z),int(pal0.w),point,n);
		weather(point,n,light_data.a,TIME,s.base,s.pbr.x);
		largest=1.0;
	} else {
		for (int i=0;i<12;i++) {
			int id = int(i<4 ? pal0[i%4] : (i<8 ? pal1[i%4] : pal2[i%4]));
			if (id==255) { break; }
			float w = i<4 ? w0[i%4] : (i<8 ? w1[i%4] : w2[i%4]);
			if (w<.0001) { continue; }
			if (id==254) { missing=true; continue; }
			if (w>largest) { dominant=float(id); largest=w; }
			Sample layer = terrain_layer(id,point,n,dist);
			layer_weather(int(get_record(id,3).x),point,n,light_data.a,TIME,layer.base,layer.pbr.x);
			w *= max(.05,1.0+(layer.height-.5)*get_record(id,0).w);
			total += w;
			s = blend(s,layer,w/total);
		}
	}
	s.normal=snow_normal(point,s.normal,light_data.a);
	ALBEDO = s.base;
	NORMAL = normalize(mat3(VIEW_MATRIX)*s.normal);
	ROUGHNESS = s.pbr.x;
	AO = s.pbr.y;
	METALLIC = s.pbr.z;
	SPECULAR = s.pbr.w;
	EMISSION = s.emission;
	IRRADIANCE = scene_ambient(light_data,indirect);
	RADIANCE = world_specular(shifted,normalize(s.normal),normalize(CAMERA_POSITION_WORLD-shifted),ROUGHNESS,CAMERA_POSITION_WORLD);
	if (display==0) { ALBEDO=vec3(.48); NORMAL=mat3(VIEW_MATRIX)*n; ROUGHNESS=1.0; EMISSION=vec3(0.0); }
	if (display==13) {
		ALBEDO=vec3(1.); NORMAL=normalize(mat3(VIEW_MATRIX)*n); SPECULAR=0.; METALLIC=0.;
		AO=1.; ROUGHNESS=1.; EMISSION=vec3(0.); IRRADIANCE=vec4(0.,0.,0.,1.);
	} else if (display>=2) {
		vec3 debug = s.base;
		if (display==2) { debug=fract((dominant+1.0)*vec3(.61,.37,.17)); }
		if (display==3) { debug=vec3(largest,1.0-largest,0.0); }
		if (display==4) { debug=s.normal*.5+.5; }
		if (display==5) { debug=vec3(s.pbr.x); }
		if (display==6) { debug=vec3(.5+displacement*2.0); }
		if (display==7) { debug=missing ? vec3(.48) : vec3(.02,.16,.06); }
		if (display==8) { debug=vec3(dist/256.0); }
		if (display==10) { debug=vec3(light_data.a); }
		if (display==11) { debug=light_data.rgb; }
		if (display==12) { debug=s.emission; }
		// Raw interpolated attributes, before height blending or normalization.
		if (display==14) { debug=w0.xyz; }
		if (display==15) { debug=vec3(w0.w,w1.xy); }
		if (display==16) { debug=vec3(w1.zw,w2.x); }
		if (display==17) { debug=w2.yzw; }
		if (display==18) { debug=vec3(dot(w0+w1+w2,vec4(1.))); }
		if (display>=14 && building) { debug=vec3(0.); }
		if (display>=14) { IRRADIANCE=vec4(0.); RADIANCE=vec4(0.,0.,0.,1.); METALLIC=0.; ROUGHNESS=1.; }
		ALBEDO=vec3(0.0); SPECULAR=0.0; METALLIC=0.0; EMISSION=debug;
	}
}
