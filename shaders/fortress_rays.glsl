#[compute]
#version 460
#extension GL_EXT_ray_query : require
#extension GL_EXT_buffer_reference2 : require
#extension GL_EXT_buffer_reference_uvec2 : require

layout(local_size_x=8,local_size_y=8,local_size_z=1) in;
// Packed XYZ positions, then material words at ObjectData.material.w (zero if absent).
layout(buffer_reference,std430,buffer_reference_align=4) readonly buffer Vertices { uint words[]; };
layout(buffer_reference,std430,buffer_reference_align=4) readonly buffer Indices { uint index[]; };
struct ObjectData { uvec4 pointers; uvec4 material; vec4 custom; };
struct Contact {
	vec4 point; // world receiver and linear eye depth
	vec4 plane; // geometric normal, visibility
	uvec4 state; // stable emitter, last sample, confidence (0 = unobserved), current lamp index
};
struct Sample {
	vec4 position; // receiver, scene coverage
	vec4 normal; // plane and roughness. Negative for water/glass, 1 for matte surfaces
	vec4 color; // premultiplied ray history, including observed misses
	vec4 display; // spatial reconstruction and room fill, never fed back
	uvec4 identity; // hit, distance, scene stamp (0 if unobserved), frame and flags
	Contact contact;
};
struct Probe { vec4 point; vec4 energy[6]; vec4 moments[6]; };
layout(set=0,binding=0) uniform accelerationStructureEXT scene;
layout(set=0,binding=1,std430) readonly buffer Instances { ObjectData objects[]; };
layout(set=0,binding=2,rgba16f) uniform image2D image;
layout(set=0,binding=3) uniform sampler2D depth_buffer;
layout(set=0,binding=4) uniform sampler2D normal_roughness;
layout(set=0,binding=5) uniform sampler2D field;
layout(set=0,binding=6) uniform sampler2D links;
layout(set=0,binding=7) uniform sampler2D surfaces;
layout(set=0,binding=8,std430) readonly buffer Lighting {
	vec4 origin; // RGB grid origin, active light count
	vec4 sun; vec4 daylight;
	vec4 focus;
	vec4 lights[48];
	vec4 special[32]; // warm probes at doors, stairs and lamps
	vec4 capture;
	vec4 old_eye;
	vec4 old_axes[3];
	vec4 limits;
	vec4 updates; // near probe block in world space, any surface edits
	vec4 climate; // cloud height, coverage, exchange phase, active fine bricks
	vec4 air_origin;
	vec4 shadow_keys[16]; // 12 lamp remaps and 4 world-aligned solar cascades
	vec4 material_maps[32]; // array slot, repeats, metallic, dielectric reflectance
	vec4 missing[12];
	mat4 inverse_clip;
	mat4 clip;
	mat4 previous_clip;
	vec4 edits[576]; // world edits, moving blockers, geometry refreshes
	vec4 tree_paint[128];
	vec4 room_min;vec4 room_max;
	vec4 emitter[16];
	vec4 contact_lamps[64];
	vec4 page_center;
	vec4 page_axis;
	vec4 lamp_face[3];
	vec4 heat;
} world;
layout(set=0,binding=41) uniform sampler2D raster_sun;
layout(set=0,binding=42) uniform sampler2D raster_lamps;
layout(set=0,binding=43) uniform sampler2D raster_moving_sun;
layout(set=0,binding=44) uniform sampler2D raster_moving_lamps;
layout(set=0,binding=9,std430) buffer Stats { uint counts[8]; uint requests[8]; };
layout(set=0,binding=10,std430) buffer Samples { Sample samples[]; };
layout(set=0,binding=11,std430) buffer Irradiance { Probe probes[65536]; Probe proposals[256]; };
layout(set=0,binding=12,rgba32f) uniform image2D room;
layout(set=0,binding=13) uniform sampler2D air;
layout(set=0,binding=14) uniform sampler2D motion;
const int SHADOW_TILES=76*256;
layout(set=0,binding=15,std430) buffer Shadows {
	uvec4 tiles[SHADOW_TILES]; // built stamp, requested stamp, demand, age
	float depths[];
};

layout(set=0,binding=16) uniform sampler2D palette;
layout(set=0,binding=17,rgba16f) writeonly uniform image2D irradiance;
layout(set=0,binding=18) uniform sampler2D clear_hdr;
layout(set=0,binding=19) uniform sampler2D hierarchy;
layout(set=0,binding=20,rgba16f) writeonly uniform image2D beam;
layout(set=0,binding=21,rgba16f) writeonly uniform image2D contacts;

layout(set=0,binding=47) uniform sampler2DArray tail_pigment_map;
layout(set=0,binding=48) uniform sampler2DArray tail_finish_map;
layout(set=0,binding=49) uniform sampler2D blade_mask;
layout(set=0,binding=22) uniform sampler2DArray pigment_map;
layout(set=0,binding=23) uniform sampler2DArray finish_map;

const int PAGE=256*176;
struct SecondaryRay { vec4 start; vec4 axis; vec4 energy; };
layout(set=0,binding=24,std430) buffer Work {
    uint visibility_count;
    uint bucket_count[4];
    uint prefix[5];
    uint reserved[6];
    uint active_job[256];
    uvec2 directions[256];
    uint pending_count[256];
    uvec2 pending_jobs[256];
    vec4 primary[12288];
    SecondaryRay pending[12288];
    uint tiles_by_gloss[4*PAGE];
    uvec2 gloss_start[PAGE/64+1];
    uint contact_start[PAGE/64+1];
} work;
layout(set=0,binding=25,std430) buffer Dispatch { uvec4 dimensions[3]; };
layout(set=0,binding=26) uniform sampler2D cloud_map;
layout(set=0,binding=27) uniform sampler2D interfaces;
layout(set=0,binding=28,rgba16f) uniform image2D interface_gloss;
layout(set=0,binding=29) uniform sampler2D events;
layout(set=0,binding=30) uniform sampler2D bricks;
layout(set=0,binding=31) uniform sampler2DArray large_pigment_map;
layout(set=0,binding=32) uniform sampler2DArray large_finish_map;
layout(set=0,binding=33) uniform sampler2DArray metal_mask;
layout(set=0,binding=34) uniform sampler2D ice_glow;
layout(set=0,binding=35) uniform sampler2D mineral_glow;

layout(set=0,binding=46) uniform sampler2D probe_regions;
layout(set=0,binding=45,std430) readonly buffer SkyBoundary {vec4 sky_ray[];};
#include "res://shaders/distance_field.glslinc"
layout(set=0,binding=39,rg32ui) uniform uimage2D signals;
layout(set=0,binding=40,r32ui) readonly uniform uimage2D screen_blocks;
#include "res://shaders/receiver.glslinc"
layout(push_constant,std430) uniform Params {
	vec4 eye; // camera origin and frame
	vec3 right_axis; float near_clip;
	vec3 up_axis; float far_clip;
	vec4 back_axis;
	int near_cursor; int coarse_cursor; int probe_rays; int contact_cursor;
	ivec4 grid; // sample width, height, stage, world invalidation stamp
	ivec4 cache; // staging slot, face, published slot, history allowed
	ivec4 quota; // GI, secondary, gloss, contacts
} params;

const uint GI=0u, SECONDARY=1u, REFLECTION=2u, CONTACT=3u, ROOM=4u, MEDIUM=5u, SHADOW=7u;
const float PI=3.14159265;

const ivec3 EXTENT=ivec3(64,3,64);

uint scramble(uint x) {
	x ^= x>>16u; x *= 0x7feb352du;
	x ^= x>>15u; x *= 0x846ca68bu;
	return x^(x>>16u);
}

bool valid(ivec3 c) { return all(greaterThanEqual(c,ivec3(0))) && all(lessThan(c,EXTENT)); }
bool edited(vec3 p,int layer) {
	if (world.updates.w==0.) return false;
	ivec3 c=ivec3(floor(p-world.origin.xyz));
	if (!valid(c)) return false;
	int bits=int(world.edits[layer*192+c.y*64+c.z][c.x>>4]);
	return (bits&(1<<(c.x&15)))!=0;
}
bool dirty(vec3 p) { return edited(p,0); }
ivec2 at(ivec3 c) { return ivec2(c.x,c.z+64*c.y); }
bool missing_geometry(ivec3 c) {
	int line=c.y*16+c.z/4;
	return (int(world.missing[line/4][line%4])&(1<<(c.x/4)))!=0;
}
// Smoothly reduce the weight of ray hits approaching an incomplete
// 4x4 block. The material can still use its local room reflection.
float scene_confidence(vec3 p) {
	vec3 q=p-world.origin.xyz;
	ivec3 c=ivec3(floor(q));
	if (!valid(c) || missing_geometry(c)) return 0.;
	float confidence=1.;
	ivec2 base=(c.xz/4)*4;
	for (int i=0;i<4;++i) {
		ivec2 d=ivec2(i==0?4:i==1?-4:0,i==2?4:i==3?-4:0);
		ivec3 other=c+ivec3(d.x,0,d.y);
		if (!valid(other) || !missing_geometry(other)) continue;
		vec2 delta=abs(q.xz-vec2(base+d)-2.)-2.;
		confidence=min(confidence,smoothstep(0.,1.25,max(delta.x,delta.y)));
	}
	for (int side=-1;side<=1;side+=2) {
		ivec3 other=c+ivec3(0,side,0);
		if (valid(other) && missing_geometry(other)) {
			float gap=side>0?1.-fract(q.y):fract(q.y);
			confidence=min(confidence,smoothstep(0.,.5,gap));
		}
	}
	return confidence;
}
int opening(ivec3 c) { return int(round(texelFetch(links,at(c),0).r*255.)); }
float component_at(vec3 p) {
	ivec3 c=ivec3(floor(p-world.origin.xyz));
	return valid(c)?texelFetch(probe_regions,at(c),0).a:0.;
}
bool open_cell(vec3 p) {
	ivec3 c=ivec3(floor(p-world.origin.xyz));
	return valid(c) && (opening(c)&64)!=0;
}
vec4 radiance(vec3 p) {
	ivec3 c=ivec3(floor(p-world.origin.xyz));
	if (!valid(c)) return vec4(0.);
	return texelFetch(field,at(c),0);
}

// The view and all indirect paths sample the same world-space perturbation.
// Lacking a fine slot leaves the full, absolute coarse concentration.
float extinction(ivec3 cell,vec3 p) {
	ivec2 uv=ivec2(cell.x,cell.z+32*cell.y);
	vec4 gas=texelFetch(air,uv,0);
	vec4 meta=texelFetch(events,uv+ivec2(0,1120),0);
	if (fract(p.y)<meta.g) return 0.;
	float sigma=mix(gas.x,gas.y,world.climate.z);
	if (meta.b<1. || meta.b>world.climate.w) return sigma+gas.w;
	ivec3 q=ivec3(fract(p)*8.);
	float wave=texelFetch(bricks,ivec2(q.x+q.y*8+q.z*64,int(meta.b)-1),0).r;
	float slope=(float(q.y)+.5)*.25-1.;
	const float gradient[5]=float[5](-.32,-.23,.33,0.,.26);
	for (int j=0;j<5;++j)
		sigma+=texelFetch(events,uv+ivec2(0,224*j),0).a*(1.+wave+gradient[j]*slope);
	return sigma;
}

// Clip to observed voxels, including holes in partially resident pages.
// -1 indicates an unresolved boundary, 0 a blocker, 1 an open ray.
int clip_ray(vec3 p,vec3 dir,float distance,bool solar,bool require_geometry,out vec3 filter_color) {
	filter_color=vec3(1.);
	vec3 rel=p-world.origin.xyz;
	ivec3 cell=ivec3(floor(rel));
	if (!valid(cell)) return -1;
	int mask=opening(cell);
	if ((mask&64)==0) return -1;
	ivec3 delta=ivec3(sign(dir));
	vec3 dt=1./max(abs(dir),vec3(.00001));
	vec3 t=mix(fract(rel),1.-fract(rel),step(vec3(0.),dir))*dt;
	float optical=0.;
	float previous=0.;
	for (int i=0;i<20;i++) {
		if (require_geometry && missing_geometry(cell)) {
			FieldPoint outer;
			float t0=previous+.002;
			int path=world_walk(p,dir,solar?128.:distance,solar,t0,outer,filter_color);
			filter_color*=exp(-optical);
			return path==2?(solar?-1:1):path;
		}
		if ((mask&128)!=0) {
			ivec2 base=cell.xz&ivec2(~3);
			ivec2 air_min=base+ivec2(world.origin.xz-world.air_origin.xz);
			// Do not skip optical integration in an active air brick.
			if (any(lessThanEqual(air_min,ivec2(-4))) || any(greaterThanEqual(air_min,ivec2(32)))) {
				ivec2 steps=mix(cell.xz-base,base+3-cell.xz,greaterThan(delta.xz,ivec2(0)));
				vec2 edge=t.xz+vec2(steps)*dt.xz;
				float end=min(t.y,min(edge.x,edge.y));
				if (end>=distance) {
					filter_color*=exp(-optical);
					return 1;
				}
				// Stop in the last interior cell. The regular test below
				// still checks both sides of every patch or storey boundary.
				ivec2 skip=clamp(ivec2(ceil((vec2(end)-t.xz)/dt.xz-1e-5)),ivec2(0),steps);
				cell.xz+=skip*delta.xz;
				t.xz+=vec2(skip)*dt.xz;
				if (any(greaterThan(skip,ivec2(0)))) mask=opening(cell);
			}
		}
		int axis=t.x<t.y ? (t.x<t.z?0:2) : (t.y<t.z?1:2);
		{
			ivec3 q=cell+ivec3(world.origin.xyz-world.air_origin.xyz);
			if (all(greaterThanEqual(q,ivec3(0))) && all(lessThan(q,ivec3(32,7,32)))) {
				float end_at=min(t[axis],distance);
				float level=texelFetch(events,ivec2(q.x,q.z+32*q.y+1120),0).g;
				vec2 split=split_medium(p.y,dir.y,previous,end_at,level);
				if (split.x>0.) filter_color*=exp(-water_extinction*3.2*split.x);
				if (world.air_origin.w>0.) optical+=3.2*max(0.,end_at-previous-split.x)*extinction(q,p+dir*split.y);
			}
		}
		filter_color*=panel_segment(texelFetch(surfaces,at(cell),0),rel-vec3(cell),dir,previous,min(t[axis],distance));
		if (max(filter_color.r,max(filter_color.g,filter_color.b))<.001) return 0;
		if (t[axis]>=distance) {
			filter_color*=exp(-optical);
			return 1;
		}
		previous=t[axis];
		int side=(axis==0?0:(axis==2?2:4))+int(delta[axis]<0);
		t[axis]+=dt[axis];
		// Only a known exterior cell with an open top can terminate the
		// analytical part of a ray towards the sun.
		if (solar&&((delta[axis]>0&&cell[axis]==EXTENT[axis]-1)||(delta[axis]<0&&cell[axis]==0))) {
			if ((mask&(1<<side))==0||dir.y<=0.) return 0;
			vec4 inlet=solar_inlet(cell,axis,true);
			filter_color*=inlet.rgb*exp(-optical-.003*3.2*inlet.w);
			return inlet.w>0.?1:0;
		}
		cell[axis]+=delta[axis];
		if (!valid(cell)) {
			FieldPoint outer;
			float t0=previous+.002;
			int path=world_walk(p,dir,solar?128.:distance,solar,t0,outer,filter_color);
			filter_color*=exp(-optical);
			return path==2?(solar?-1:1):path;
		}
		int next=opening(cell);
		vec4 material=texelFetch(surfaces,at(cell),0);
		if ((mask&(1<<side))==0 || (next&(1<<(side^1)))==0) {
			if ((next&64)==0 && material.a==0.) return -1;
			return 0;
		}
		mask=next;
	}
	return -1;
}

int clip_path(vec3 p,vec3 dir,float distance,out vec3 filter_color) {
	return clip_ray(p,dir,distance,false,true,filter_color);
}

struct Hit {
	float t; vec3 n; vec3 base; uint id; uint flags;
	float metal; float rough; float emission;
	vec3 glow;
};
vec3 vertex(Vertices data,uint i) {
	uint j=i*3u;
	return uintBitsToFloat(uvec3(data.words[j],data.words[j+1u],data.words[j+2u]));
}

const uint PAINTED=32u, BRUSH=64u, FOLIAGE=256u;

struct Finish {
	vec3 base;
	float metal;
	float rough;
	float occlusion;
	vec3 glow;
};

// The same complete mip chains as rasterization, shared by
// every BLAS. A widening reflection cone increases the sampling footprint.
void resident_finish(uint id,vec2 uv,float footprint,out vec3 base,out vec2 finish) {
	float slot=world.material_maps[id].x;
	float fade=slot==0.?1.:clamp(log2(max(1.,512.*footprint)),0.,1.);
	base=vec3(0.);
	finish=vec2(0.);
	if (fade<1.) {
		vec3 addr=vec3(uv,abs(slot)-1.);
		float lod=log2(max(1.,footprint*(slot<0.?2048.:1024.)));
		base=slot<0.?textureLod(large_pigment_map,addr,lod).rgb:textureLod(pigment_map,addr,lod).rgb;
		finish=slot<0.?textureLod(large_finish_map,addr,lod).rg:textureLod(finish_map,addr,lod).rg;
	}
	if (fade>0.) {
		float lod=log2(max(1.,footprint*256.));
		base=mix(base,textureLod(tail_pigment_map,vec3(uv,id),lod).rgb,fade);
		finish=mix(finish,textureLod(tail_finish_map,vec3(uv,id),lod).rg,fade);
	}
}

Finish recipe(uint id,vec2 uv,float cone) {
	vec4 layer=world.material_maps[id];
	vec2 coord=uv*layer.y;
	float lod=log2(max(1.,cone*layer.y*(id==6u?2048.:1024.)));
	vec3 base;
	vec2 finish;
	resident_finish(id,coord,cone*layer.y,base,finish);
	if (id==25u) base*=vec3(.44,.40,.35);
	float metal=layer.z;
	if (id==17u || id==18u) metal=textureLod(metal_mask,vec3(coord.xy,float(id-17u)),lod).r;
	vec3 glow=vec3(0.);
	if (id==6u) glow=textureLod(ice_glow,coord.xy,lod).rgb;
	if (id==19u) glow=textureLod(mineral_glow,coord.xy,lod).rgb;
	return Finish(base,metal,finish.r,finish.g,glow);
}

// Match the pigment and finish response in voxel.gdshader. Preserve the
// texel variation when applying a DF swatch, including in polished stone.
Finish terrain_finish(uint cap,uint side,uint id,float top,vec2 wall,vec2 plan,vec3 n,float cone) {
	bool cover=(cap>=2u && cap<=5u) || (cap==1u && (side==0u || side==9u));
	if (cover && n.y<0.) top=0.;
	if (-n.y>=max(abs(n.x),abs(n.z))) wall=plan;
	Finish s;
	if (top<=0.) s=recipe(side,wall,cone);
	else if (top>=1.) s=recipe(cap,plan,cone);
	else {
		Finish a=recipe(side,wall,cone), b=recipe(cap,plan,cone);
		s=Finish(mix(a.base,b.base,top),mix(a.metal,b.metal,top),
			mix(a.rough,b.rough,top),mix(a.occlusion,b.occlusion,top),mix(a.glow,b.glow,top));
	}
	float coverage=cover?1.-top:1.;
	if (id!=0u && coverage>0.) {
		ivec2 index=ivec2(id&63u,id>>6u);
		vec4 paint=texelFetch(palette,index,0);
		vec2 params_mat=texelFetch(palette,index+ivec2(0,64),0).rg;
		int family=int(round(paint.a*255.));
		bool stone=(family>=9 && family<=11) || family==13 || family==14;
		vec3 raw=pow(s.base,vec3(1./2.2));
		float value=dot(raw,vec3(.3,.59,.11));
		float scale=clamp(.08+1.90*value,.12,1.38);
		float peak=max(paint.r,max(paint.g,paint.b))*scale;
		vec3 tint=paint.rgb*scale/(1.+max(peak-.67,0.)*.82);
		float painted=coverage;
		if (stone) {
			painted*=smoothstep(.42,.92,s.occlusion)*smoothstep(.11,.31,value);
			tint+=(raw-value)*.34;
		}
		s.base=mix(s.base,pow(max(tint,vec3(0.)),vec3(2.2)),painted);
		s.rough=mix(s.rough,clamp(params_mat.x+(stone?.81:.31)*(s.rough-.75)+.031,.13,.98),painted);
		s.metal=mix(s.metal,params_mat.y,coverage);
	}
	s.base*=s.occlusion;
	return s;
}

// Both instanced branches and continuous trunks store a species slot
// in place of the DF mineral index. Match the raster bark and cap tint.
void wood_finish(uint slot,vec3 n,inout Finish s) {
	vec4 paint=world.tree_paint[slot&127u];
	vec3 bark=pow(s.base/max(.01,s.occlusion),vec3(1./2.2));
	float value=dot(bark,vec3(.3,.59,.11));
	vec3 tone=mix(paint.rgb*clamp(.16+value*2.2,.23,1.57),bark,.15);
	if (paint.a>1.5) {
		float cap=smoothstep(2.,3.,paint.a);
		tone=mix(paint.rgb,vec3(.97,.79,.6),cap*smoothstep(0.,.78,-n.y)*.72);
		s.rough=.69-cap*.16;
	}
	s.base=pow(tone,vec3(2.2))*s.occlusion;
}

// Instanced walls, floors, trim and stairs carry their layer pair and
// palette index in INSTANCE_CUSTOM. They have no per-vertex lookup table.
vec3 heat_radiance(vec2 origin,float radius) {
	float phase=dot(floor(origin)+.5,vec2(3.1,5.7));
	float pulse=1.+.012*sin(world.daylight.w*3.2+phase)+.006*sin(world.daylight.w*5.7-phase);
	return world.heat.rgb*(world.heat.w*pulse/(PI*radius*radius));
}

void brush_material(vec4 custom,vec3 p,float cone,inout Hit hit) {
	uvec2 layers=uvec2(custom.xy);
	uint cap=layers.x&31u,side=layers.y&31u;
	uint id=(layers.x>>5u)|((layers.y>>5u)<<6u);
	vec3 axis=abs(hit.n);
	float top=float(axis.y+.0001>=max(axis.x,axis.z));
	vec2 wall=vec2(axis.x>axis.z?p.z:p.x,-p.y);
	Finish s=terrain_finish(cap,side,id,top,wall,p.xz,hit.n,cone);
	if (cap==15u && side==15u && id==0u) wood_finish(uint(custom.w),hit.n,s);
	hit.base=s.base*custom.z;
	hit.glow=(uint(custom.w)&15u)==2u && cap!=15u?heat_radiance(p.xz,.18):s.glow;
	hit.metal=s.metal;
	hit.rough=s.rough;
}

// Decode exactly the three continuous brush IDs and interpolation
// weights written by the voxel generator for each corner. The top and
// side may carry different rock, soil, grass and DF material channels.
void voxel_material(ObjectData row,uint primitive,vec2 bary,vec3 p,float cone,inout Hit hit) {
	Vertices data=Vertices(row.pointers.xy);
	Indices indices=Indices(row.pointers.zw);
	vec3 mix_corner=vec3(1.-bary.x-bary.y,bary);
	float top=smoothstep(.36,.94,abs(hit.n.y));
	vec3 base=vec3(0.);
	vec2 finish=vec2(0.);
	for (uint v=0u;v<3u;v++) {
		uint offset=row.material.w+4u*indices.index[primitive*3u+v];
		uint factors=uint(uintBitsToFloat(data.words[offset+3u]));
		vec2 other=vec2(factors&255u,(factors>>8u)&255u)/256.;
		vec3 weights=mix_corner[v]*vec3(1.-other.x-other.y,other);
		for (uint k=0u;k<3u;k++) {
			if (weights[k]<=0.) continue;
			uint key=uint(uintBitsToFloat(data.words[offset+k]));
			uint cap=key&31u, side=(key>>5u)&31u;
			if (hit.n.y<-.5) {
				if (cap==20u || cap==21u) cap=0u;
				if (side==20u || side==21u) side=0u;
			}
			vec2 wall=vec2(abs(hit.n.x)>abs(hit.n.z)?p.z:p.x,-p.y);
			if (side!=15u) wall.x*=abs(hit.n.x)>abs(hit.n.z)?sign(hit.n.x):-sign(hit.n.z);
			uint id=(key&(1u<<23u))!=0u?((key>>10u)&255u)|(((key>>19u)&15u)<<8u):0u;
			Finish s=terrain_finish(cap,side,id,top,wall,p.xz,hit.n,cone);
			if (cap==15u && side==15u && (key&(1u<<23u))==0u) wood_finish(key>>10u,hit.n,s);
			base+=s.base*weights[k];
			bool lava=(key&(1u<<23u))==0u && cap!=15u && ((key>>10u)&15u)==2u;
			hit.glow+=(lava?heat_radiance(p.xz,.18):s.glow)*weights[k];
			finish+=vec2(s.metal,s.rough)*weights[k];
		}
	}
	hit.base=base;
	hit.metal=finish.x;
	hit.rough=finish.y;
}

void resolve_material(ObjectData row,uint primitive,vec2 bary,vec3 p,float cone,inout Hit hit) {
	vec4 tint=unpackUnorm4x8(row.material.x);
	hit.base=tint.rgb;
	hit.id=row.material.z;
	hit.flags=row.material.y;
	hit.metal=(hit.flags&4u)!=0u?.81:0.;
	hit.rough=hit.metal>0.?.32:.72;
	if ((hit.flags&32768u)!=0u) {
		hit.glow=heat_radiance(p.xz,.18);
		hit.base=vec3(.38,.036,.008);
		hit.rough=.47;
		return;
	}
	if ((hit.flags&BRUSH)!=0u) {
		brush_material(row.custom,p,cone,hit);
		return;
	}
	if (row.material.w==0u) return;
	Vertices data=Vertices(row.pointers.xy);
	if ((hit.flags&1u)!=0u) {
		voxel_material(row,primitive,bary,p,cone,hit);
	} else if ((hit.flags&FOLIAGE)!=0u) {
		Indices indices=Indices(row.pointers.zw);
		vec3 weights=vec3(1.-bary.x-bary.y,bary);
		vec4 paint=vec4(0.);
		for (uint j=0u;j<3u;j++) {
			uint offset=row.material.w+2u*indices.index[primitive*3u+j];
			paint+=weights[j]*unpackUnorm4x8(data.words[offset]);
		}
		float green=step(.2,paint.a)*(1.-step(.84,paint.a));
		float warm=row.custom.y*.01;
		paint.rgb*=mix(vec3(1.),vec3(.86+.28*warm,1.,1.12-.29*warm),green);
		hit.base=pow(max(paint.rgb*row.custom.z,vec3(0.)),vec3(2.2));
		hit.metal=0.;
		hit.rough=.86-.22*green;
	} else if ((hit.flags&PAINTED)!=0u) {
		Indices indices=Indices(row.pointers.zw);
		uvec3 offsets;
		for (uint j=0u;j<3u;j++) offsets[j]=row.material.w+2u*indices.index[primitive*3u+j];
		uint word=data.words[offsets.x];
		vec4 paint=unpackUnorm4x8(word);
		int x=int(row.custom.x), y=int(row.custom.y);
		int host=((x>>5)&63)|(((y>>5)&63)<<6);
		bool cloth=abs(paint.a-.8)<.02, hardware=abs(paint.a-.6)<.02;
		bool body=paint.a<.1 || (hardware && (y&31)!=0);
		bool stone=body && (x&31)!=0;
		int id=cloth?x>>11:(body?host:0);
		if (cloth && id==0) {
			int family=int(round(texelFetch(palette,ivec2(host&63,host>>6),0).a*255.));
			if (family==4 || family==5) id=host;
		}
		vec4 raw=texelFetch(palette,ivec2(id&63,id>>6),0);
		vec3 params_mat=cloth?vec3(.88,0.,26.):(hardware?vec3(.32,.81,28.):
			(stone || paint.a>.3?vec3(.76,0.,25.):vec3(.61,0.,23.)));
		vec3 base=paint.rgb;
		if (id!=0) {
			params_mat=texelFetch(palette,ivec2(id&63,64+(id>>6)),0).rgb;
			params_mat.z=round(params_mat.z*255.);
			base=raw.rgb*(body && !hardware?.38+paint.r:1.);
			if (body && !hardware && (params_mat.z==23. || params_mat.z==25.)) {
				float edge=smoothstep(.63,.77,paint.r);
				base=mix(base,vec3(1.),edge*.095*(1.-max(raw.r,max(raw.g,raw.b))));
				params_mat.x=max(.19,params_mat.x-.13*edge);
			}
		} else if (stone && !hardware) base=vec3(.18+.66*paint.r);
		int family=int(round(raw.a*255.));
		if (row.custom.w<0. && (cloth || family==4 || family==5 || (y&65536)!=0)) {
			int rgb=(-int(row.custom.w)-1)>>1;
			base=mix(vec3((rgb>>14)&127,(rgb>>7)&127,rgb&127)/127.,base,.13);
		}
		int craft=cloth && (x>>11)!=0?(y>>11)&31:int(row.custom.z*.25);
		float wear=float(craft>>3)/3.;
		hit.base=pow(base,vec3(2.2))*mod(row.custom.z,4.);
		if ((y&131072)!=0 && abs(paint.a-.9)<.02) {
			hit.glow=heat_radiance(p.xz,.065);
			hit.metal=0.; hit.rough=.75;
			return;
		}
		hit.base*=1.-.16*wear;
		hit.metal=params_mat.y;
		hit.rough=params_mat.x+.08*wear-.12*float(craft&7)/7.;
		if (params_mat.z==23. && (word&0x01000000u)!=0u) params_mat.z=24.;
		if (cone<.12) {
			vec2 uv=vec2(0.);
			vec3 weights=vec3(1.-bary.x-bary.y,bary);
			for (int j=0;j<3;j++) uv+=weights[j]*unpackHalf2x16(data.words[offsets[j]+1u]);
			vec3 pigment;
			vec2 finish;
			resident_finish(uint(params_mat.z),2.*uv,2.*cone,pigment,finish);
			float amount=1.-smoothstep(.04,.12,cone);
			hit.base*=mix(vec3(1.),2.*pigment,amount);
			float rough=finish.x;
			float ref=params_mat.z==28.?.32:(params_mat.z==27.?.52:(params_mat.z==26.?.88:(params_mat.z==25.?.76:.61)));
			hit.rough+=amount*(rough-ref);
			if (params_mat.z==28.) hit.metal*=1.-amount*.6*smoothstep(.46,.72,rough);
		}
		hit.rough=clamp(hit.rough,.1,.99);
	} else {
		uint finish=data.words[row.material.w+primitive];
		hit.base=unpackUnorm4x8(finish).rgb;
		hit.metal=(finish&0x80000000u)!=0u?.91:0.;
		hit.rough=float((finish>>24u)&127u)/127.;
	}
}

bool query_scene(vec3 p,vec3 dir,float limit,uint category,uint mask,out Hit hit) {
	hit=Hit(limit,vec3(0.),vec3(0.),0u,0u,0.,.7,0.,vec3(0.));
	// All primary, visibility, shadow, capture and contact launches acquire
	// their own ticket. Exhaustion is unresolved, never a bright miss.
	uint budget=category<=CONTACT?uint(params.quota[category]):(category==ROOM?4096u:2048u);
	if (atomicAdd(requests[category],1u)>=budget || atomicAdd(requests[6],1u)>=37888u) {
		hit.t=-1.;
		return false;
	}
	if (category!=MEDIUM) atomicAdd(counts[category],1u);
	rayQueryEXT q;
	uint flags=gl_RayFlagsNoneEXT;
	bool occlusion=category==SECONDARY;
	if (occlusion) flags|=gl_RayFlagsTerminateOnFirstHitEXT;
	float minimum=.5*origin_error(p,.005);
	if (limit<=minimum) return false;
	rayQueryInitializeEXT(q,scene,flags,mask,p,minimum,dir,limit);
	while (rayQueryProceedEXT(q)) {
		if (rayQueryGetIntersectionTypeEXT(q,false)!=gl_RayQueryCandidateIntersectionTriangleEXT) continue;
		ObjectData candidate=objects[rayQueryGetIntersectionInstanceCustomIndexEXT(q,false)];
		if ((candidate.material.y&FOLIAGE)!=0u) {
			uint tri=3u*rayQueryGetIntersectionPrimitiveIndexEXT(q,false);
			Vertices data=Vertices(candidate.pointers.xy);
			Indices elements=Indices(candidate.pointers.zw);
			uint base=candidate.material.w;
			uint v0=base+2u*elements.index[tri];
			float kind=unpackUnorm4x8(data.words[v0]).a;
			if (abs(kind-.33)<.02) {
				vec2 b=rayQueryGetIntersectionBarycentricsEXT(q,false);
				vec2 uv=(1.-b.x-b.y)*unpackHalf2x16(data.words[v0+1u]);
				uv+=b.x*unpackHalf2x16(data.words[base+2u*elements.index[tri+1u]+1u]);
				uv+=b.y*unpackHalf2x16(data.words[base+2u*elements.index[tri+2u]+1u]);
				float lod=clamp(log2(max(1.,rayQueryGetIntersectionTEXT(q,false)*.48)),0.,6.);
				if (textureLod(blade_mask,vec2(.5+.5*uv.x,uv.y),lod).r<.5) continue;
			}
		}
		rayQueryConfirmIntersectionEXT(q);
	}
	if (rayQueryGetIntersectionTypeEXT(q,true)!=gl_RayQueryCommittedIntersectionTriangleEXT) return false;
	atomicAdd(counts[5],1u);
	hit.t=rayQueryGetIntersectionTEXT(q,true);
	if (occlusion || category==CONTACT || category==SHADOW || category==MEDIUM) return true;
	ObjectData row=objects[rayQueryGetIntersectionInstanceCustomIndexEXT(q,true)];
	Vertices verts=Vertices(row.pointers.xy);
	Indices indices=Indices(row.pointers.zw);
	uint primitive=rayQueryGetIntersectionPrimitiveIndexEXT(q,true);
	uint first=primitive*3u;
	vec3 a=vertex(verts,indices.index[first]);
	vec3 b=vertex(verts,indices.index[first+1u]);
	vec3 c=vertex(verts,indices.index[first+2u]);
	mat3 inverse_basis=mat3(rayQueryGetIntersectionWorldToObjectEXT(q,true));
	hit.n=normalize(transpose(inverse_basis)*cross(b-a,c-a));
	if (dot(hit.n,dir)>0.) hit.n=-hit.n;
	vec3 point=p+dir*hit.t;
	float cone=category==REFLECTION?.0025+.006*hit.t:.055+.11*hit.t;
	resolve_material(row,primitive,rayQueryGetIntersectionBarycentricsEXT(q,true),point,cone,hit);
	ivec3 qair=ivec3(floor(point-world.air_origin.xyz));
	if (all(greaterThanEqual(qair,ivec3(0)))&&all(lessThan(qair,ivec3(32,7,32)))) {
		vec4 event=texelFetch(air,ivec2(qair.x,qair.z+qair.y*32),0);
		hit.rough=min(.99,hit.rough+.05*min(1.,event.w));
	}
	return true;
}

int direction_bin(vec3 d);
vec3 face_vector(int face,vec2 uv);

mat3 solar_basis() {
	vec3 z=world.sun.xyz;
	vec3 x=normalize(cross(z,abs(z.y)<.95?vec3(0.,1.,0.):vec3(1.,0.,0.)));
	return mat3(x,cross(z,x),z);
}

int shadow_owner(int face) { return face<72?face/6:12+face-72; }

shared uint scores[64];
shared int candidates[64];

// Each group owns a disjoint subset of the previous frame's requests.
// A busy wall cannot consume another group's share of the frame.
void fill_shadow() {
	int lane=int(gl_LocalInvocationIndex), group=int(gl_WorkGroupID.x);
	int groups=int(gl_NumWorkGroups.x);
	uint best=0u;
	int choice=-1;
	for (int page=group+groups*lane;page<SHADOW_TILES;page+=groups*64) {
		uvec4 state=tiles[page];
		if (state.z==0u) continue;
		uint stamp=uint(world.shadow_keys[shadow_owner(page/256)].w);
		if (stamp==0u || state.y!=stamp || state.x==stamp) {
			tiles[page].zw=uvec2(0u);
			continue;
		}
		uint score=min(4096u,state.z)+state.w;
		tiles[page].w=min(65536u,state.w+32u);
		if (score>best) { choice=page; best=score; }
	}
	candidates[lane]=choice;
	scores[lane]=best;
	barrier();
	for (int step_size=32;step_size>0;step_size/=2) {
		if (lane<step_size && scores[lane+step_size]>scores[lane]) {
			candidates[lane]=candidates[lane+step_size];
			scores[lane]=scores[lane+step_size];
		}
		barrier();
	}
	int page=candidates[0];
	if (page<0) return;
	int face=page/256;
	vec4 key=world.shadow_keys[shadow_owner(face)];
	vec2 pixel=vec2(page%16,(page/16)%16)*8.+vec2(gl_LocalInvocationID.xy)+.5;
	vec2 uv=pixel/64.-1.;
	vec3 start,dir;
	float limit;
	if (face<72) {
		vec4 lamp=world.lights[int(key.y)*2];
		dir=normalize(face_vector(face%6,uv));
		start=lamp.xyz+dir*.026;
		limit=lamp.w;
	} else {
		mat3 basis=solar_basis();
		dir=-basis[2];
		float span=float(8<<(face-72));
		start=key.xyz+basis*vec3(uv*span*.5,12.);
		limit=24.;
	}
	Hit blocker;
	query_scene(start,dir,limit,SHADOW,1u,blocker);
	// Receivers measure distance from the light centre, before the launch offset.
	depths[page*64+lane]=face<72 && blocker.t>=0. ? min(limit,blocker.t+.026) : blocker.t;
	if (lane==0) tiles[page]=uvec4(uint(key.w),0u,0u,0u);
}

// A negative depth is a request, never a visible sample. Static depth
// is stored separately from coloured glass, air and live occluders.
float shadow_depth(int face,ivec2 xy,uint importance) {
	if (any(lessThan(xy,ivec2(0))) || any(greaterThanEqual(xy,ivec2(128)))) return -1.;
	int page=face*256+(xy.y/8)*16+xy.x/8;
	uint stamp=uint(world.shadow_keys[shadow_owner(face)].w);
	if (stamp==0u) return -1.;
	if (tiles[page].x!=stamp) {
		atomicExchange(tiles[page].y,stamp);
		atomicAdd(tiles[page].z,importance);
		return -1.;
	}
	return depths[page*64+(xy.y%8)*8+xy.x%8];
}

// 0 and 1 are unambiguous raster decisions. A discontinuity, unpublished
// geometry or lack of coverage falls through to the sparse ray pages.
float raster_visibility(vec3 p,vec3 L,float reach,int source,out float gap) {
	gap=reach;
	if (world.page_center.w<=0.||world.page_axis.w<0.||edited(p,2)) return -1.;
	float threshold=0.,texel=0.,span=0.;
	ivec2 xy;
	if (source<0) {
		vec3 n=world.page_axis.xyz;
		vec3 x=normalize(cross(n,abs(n.y)<.95?vec3(0.,1.,0.):vec3(1.,0.,0.)));
		vec3 offset=p-world.page_center.xyz;
		vec2 uv=.5+.5*vec2(dot(offset,x),dot(offset,cross(n,x)))/world.page_center.w;
		if (any(lessThan(uv,vec2(.005)))||any(greaterThan(uv,vec2(.995)))) return -1.;
		xy=ivec2(uv*512.);
		span=32.;
		threshold=16.-dot(offset,n);
		texel=world.page_center.w/256.;
	} else {
		if (source>=int(world.page_axis.w)) return -1.;
		int slot=int(world.lamp_face[source/4][source%4]);
		int side=slot<2?256:128;
		int face=direction_bin(-L);
		vec2 uv=.5-.5*(face<2?L.yz:(face<4?L.xz:L.xy))/max(.001,abs(L[face/2]));
		if (any(lessThan(uv,vec2(.012)))||any(greaterThan(uv,vec2(.988)))) return -1.;
		xy=ivec2(uv*float(side))+ivec2(face*side,(slot+min(2,slot))*128);
		threshold=reach;
		span=world.lights[source*2].w;
		texel=2.*reach/float(side);
	}
	if (threshold<.01||threshold>=span) return -1.;
	float darkest=span,lightest=0.;
	for (int i=0;i<4;i++) {
		ivec2 at=xy+ivec2(2*(i&1)-1,2*(i>>1)-1);
		float a=source<0?texelFetch(raster_sun,at,0).r:texelFetch(raster_lamps,at,0).r;
		float b=source<0?texelFetch(raster_moving_sun,at/2,0).r:texelFetch(raster_moving_lamps,at/2,0).r;
		float z=min(a,b)*span;
		darkest=min(darkest,z);
		lightest=max(lightest,z);
	}
	gap=max(0.,threshold-darkest);
	float bias=origin_error(p,.012)+texel*.62;
	if (threshold-darkest<=bias) return 1.;
	if (threshold-lightest>bias) return 0.;
	return -1.;
}

float static_visibility(vec3 p,vec3 L,float reach,int source,out float gap) {
	gap=reach;
	int face;
	vec2 uv;
	float z=reach,texel;
	if (source>=0) {
		int side=direction_bin(-L);
		face=int(world.shadow_keys[source].x)*6+side;
		uv=-(side<2?L.yz:(side<4?L.xz:L.xy))/max(.001,abs(L[side/2]));
		texel=reach/64.;
	} else {
		mat3 basis=solar_basis();
		face=-1;
		for (int i=0;i<4;i++) {
			vec3 local=transpose(basis)*(p-world.shadow_keys[12+i].xyz);
			float span=float(8<<i);
			uv=local.xy*(2./span);
			z=12.-local.z;
			texel=span/128.;
			if (max(abs(uv.x),abs(uv.y))<.98 && z>.01 && z<23.99) { face=72+i; break; }
		}
		if (face<0) return -1.;
	}
	ivec2 xy=clamp(ivec2((uv+1.)*64.),ivec2(0),ivec2(127));
	float depth=shadow_depth(face,xy,4u);
	if (depth<0.) return -1.;
	float bias=.009+.62*texel;
	gap=max(0.,z-depth);
	float visible=float(gap<=bias);
	float radius=source>=0?.034*gap/max(.045,depth):.00465*gap;
	int width=clamp(int(round(radius/max(.001,texel))),0,3);
	if (width==0) return visible;
	float count=1.;
	for (int i=0;i<4;i++) {
		ivec2 offset=ivec2(i<2?1:-1,(i&1)==0?1:-1)*width;
		float tap=shadow_depth(face,xy+offset,1u);
		if (tap<0.) continue;
		visible+=float(z-tap<=bias);
		count+=1.;
	}
	return visible/count;
}

float visibility(vec3 p,vec3 L,float reach,int source,uint category,out float gap) {
	float raster=raster_visibility(p,L,reach,source,gap);
	if (raster>=0.) return raster;
	float cached=static_visibility(p,L,reach,source,gap);
	if (cached==0. || (cached>0. && world.limits.z<.5)) return cached;
	Hit blocker;
	// A request without a resident page uses one exact query. With a
	// valid static page only hinges and skinning remain to be tested.
	if (query_scene(p,L,reach,category,cached<0.?3u:2u,blocker)) {
		gap=blocker.t;
		return 0.;
	}
	return blocker.t<0.?cached:(cached<0.?1.:cached);
}

uint light_key(int source);
vec3 strongest(vec3 p,vec3 n,float sky,out vec3 direction,out float distance,out int source) {
	source=-1;
	direction=world.sun.xyz;
	distance=8.;
	float best=sky*world.sun.w*max(0.,dot(direction,n));
	vec3 power=world.daylight.rgb*best;
	for (int i=0;i<int(world.origin.w);i++) {
		vec4 lamp=world.lights[2*i];
		vec3 d=lamp.xyz-p;
		float len=length(d);
		if (len>=lamp.w || len<.035) continue;
		vec4 color=world.lights[2*i+1];
		float core=lamp.w/12.;
		float scale=color.w*max(0.,dot(d/len,n))*pow(1.-len/lamp.w,2.)/(core*core+len*len);
		float rank=scale*dot(color.rgb,vec3(.21,.72,.07));
		if (rank>best || (rank==best && source>=0 && light_key(i)<light_key(source))) {
			best=rank;
			source=i;
			direction=d/len;
			distance=len-.026;
			power=color.rgb*scale;
		}
	}
	return power;
}

// Material colour comes from the same instance table as its transform.
// Continuous meshes resolve the actual rock or slab at the hit, not the
// material of a neighbouring screen pixel.
int probe_slot(ivec3 c,int layer);
vec4 probe_sample(int slot,vec3 point,vec3 n,float radius);

vec4 trace_light(vec3 p,vec3 dir,uint category,int sample_index,out Hit hit) {
	// A lamp anchor sits inside its flame. Explicit lights supply the
	// first leg of GI, while a mirror should still see the flame.
	// Stop the triangle segment at the first missing subpage or the
	// working sphere. Only its unrepresented suffix can touch the SDF.
	vec3 offset=p-vec3(floor(world.focus.x*.5)*2.+1.,floor(world.focus.y)+.5,floor(world.focus.z*.5)*2.+1.);
	float axial=dot(offset,dir);
	float radius=params.back_axis.w;
	float limit=dot(offset,offset)>=radius*radius?0.:clamp(sqrt(max(0.,radius*radius-dot(offset,offset)+axial*axial))-axial,0.,radius);
	vec3 inv=1./max(abs(dir),vec3(.00001));
	for (float t=0.;t<limit;) {
		vec3 q=p+dir*t-world.origin.xyz;
		ivec3 cell=ivec3(floor(q));
		if (!valid(cell)||missing_geometry(cell)) {limit=t;break;}
		vec3 span=vec3(4.,1.,4.);
		vec3 u=fract(q/span);
		vec3 edge=mix(u,1.-u,greaterThanEqual(dir,vec3(0.)))*span*inv;
		t+=min(edge.x,min(edge.y,edge.z))+.0005;
	}
	hit=Hit(limit,vec3(0.),vec3(0.),0u,0u,0.,.7,0.,vec3(0.));
	bool found=limit>.007 && query_scene(p,dir,limit,category,category==GI?3u:7u,hit);
	if (hit.t<0.) return vec4(0.);
	vec3 tint=vec3(1.);
	float confidence=1.;
	if (limit>.007 && clip_path(p,dir,max(.0,hit.t-(found?.13:.002)),tint)!=1) return vec4(0.);
	if (!found) {
		FieldPoint outer;
		float t=max(.012,limit);
		int path=world_walk(p,dir,96.,true,t,outer,tint);
		if (path<0||path==2) {hit.t=-1.;return vec4(0.);}
		hit.t=t;
		tint*=exp(-.003*3.2*max(0.,t-limit));
		if (path==1) {
			vec2 q=fract((p.xz+dir.xz*((world.climate.x-p.y)/max(.08,dir.y)))/1024.);
			float tau=world.climate.y>.001?textureLod(cloud_map,q,0.).r:0.;
			vec3 clear=mix(vec3(.5,.63,.83),vec3(.09,.24,.57),dir.y);
			return vec4(tint*mix(world.daylight.rgb*.68,clear,exp(-tau/max(.16,dir.y)))*(.024+.7*world.sun.w),1.);
		}
		hit.n=world_normal(p+dir*t,outer.pitch,dir);
		hit.id=outer.material;
		hit.base=outer.material>0u?texelFetch(palette,ivec2(int(outer.material)&63,int(outer.material)>>6),0).rgb:vec3(.23,.21,.19);
		confidence=outer.pitch<.5?.72:.4;
	}
	vec3 point=p+dir*hit.t;
	vec3 sample_at=point+hit.n*.095;
	vec4 indirect=radiance(sample_at);
	vec3 direct=vec3(0.);
	{
		vec3 L;
		float reach;
		int source;
		vec3 start=point+hit.n*.018;
		direct=strongest(start,hit.n,indirect.a,L,reach,source);
		if (max(direct.x,max(direct.y,direct.z))>.001 && reach>.01) {
			vec3 trans;
			float gap;
			int path=clip_ray(start,L,reach,source<0,true,trans);
			if (path<0 && category==GI) return vec4(0.);
			if (path!=1) direct=vec3(0.);
			else {
				direct*=trans;
				float page=raster_visibility(start,L,reach,source,gap);
				float covered=page>=0.?page:static_visibility(start,L,reach,source,gap);
				if (page>=0. || covered==0. || (covered==1. && world.limits.z<.5)) {
					direct*=covered;
				} else if (sample_index>=0 && params.quota.y>0) {
					// Store by the original direction. The next pass derives
					// a deterministic visibility rank from the bit set.
					uint slot=uint(sample_index);
					vec3 factor=hit.base*(1.-hit.metal)/PI;
					work.pending[slot]=SecondaryRay(vec4(start,float(sample_index)),vec4(L,reach),
						vec4(factor*direct*tint,float(source)));
					direct=vec3(0.);
				} else if (params.quota.w>0 || params.quota.y>0) {
					// A pending shadow page affects only the direct lobe.
					// Keep the hit, its emission and indirect illumination.
					direct*=max(0.,covered);
				}
			}
		}
	}
	vec3 incoming=indirect.rgb+indirect.a*world.daylight.rgb*.3+direct;
	if (params.quota.x>0) {
		int slot=probe_slot(ivec3(floor(sample_at*2.)),0);
		vec4 old=probe_sample(slot,point,hit.n,.74);
		// The previous irradiance field is immutable throughout this
		// dispatch. Limit feedback independently from the current hit.
		incoming+=min(vec3(.8),old.rgb/max(.18,old.a))*.38;
	}
	vec3 color=hit.base*(incoming*((1.-hit.metal)/PI)+hit.emission)+hit.glow;
	if (category!=GI) {
		vec3 f0=mix(vec3(.04),hit.base,hit.metal);
		float grazing=pow(1.-max(0.,dot(hit.n,-dir)),5.);
		color+=incoming*mix(f0,vec3(1.),grazing)*(.34-.26*hit.rough);
	}
	return vec4(min(color,vec3(3.))*tint,confidence);
}

int probe_slot(ivec3 c,int layer) {
	return layer*16384+(c.x&31)+32*(c.z&31)+1024*(c.y&15);
}
int direction_bin(vec3 d) {
	vec3 a=abs(d);
	int axis=a.x>a.y?(a.x>a.z?0:2):(a.y>a.z?1:2);
	return axis*2+int(d[axis]<0.);
}

// The same world probe always integrates the same spherical Fibonacci
// pattern. Both tracing and publication use exactly the same lobe bins.
vec3 probe_direction(int slot,int i,int rays) {
	float spin=float(scramble(uint(slot))&65535u)*.0000958738;
	float h=2.*(float(i)+.5)/float(rays)-1.;
	float phi=spin+float(i)*2.399963;
	return vec3(sqrt(1.-h*h)*vec2(cos(phi),sin(phi)),h).xzy;
}

void classify_probe(int job) {
	proposals[job].point=vec4(0.);
	work.pending_count[job]=0u;
	int rays=params.probe_rays;
	if (job*rays>=params.quota.x) return;
	int frame=int(params.eye.w);
	int pair_index=job/2;
	int coarse=params.coarse_cursor+pair_index;
	int layer=(job&1)==0?0:((coarse&1)==0?1:((coarse&3)==1?2:3));
	float pitch=layer==0?.5:(layer==1?2.:(layer==2?8.:.25));
	int slot;
	vec3 p;
	if (layer==3) {
		int request=(coarse/4)%32;
		vec4 anchor=world.special[request];
		if (anchor.w<=0.) return;
		p=anchor.xyz;
		slot=49152+int(anchor.w)-1;
	} else {
		int radius=layer==0?16:(layer==1?6:2);
		int height=layer==0?4:1;
		int side=radius*2;
		int ordinal=layer==0?params.near_cursor+pair_index:(layer==1?coarse/2:(coarse/4)%32);
		int volume=side*side*height;
		if (layer==2 && ordinal>=volume) return;
		ivec3 c;
		if (layer==0 && world.limits.w>.5) {
			// A short frame resumes the edited block at its next half-cell.
			ordinal=int(world.limits.w)-1+pair_index;
			if (ordinal>=128) return;
			c=ivec3(world.updates.xyz)*2+ivec3(ordinal%8,ordinal/64,(ordinal/8)%8);
		} else {
			int number=(ordinal*157)%volume;
			c=ivec3(floor(world.focus.xyz/pitch));
			c+=ivec3(number%side-radius,number/(side*side)-height/2,(number/side)%side-radius);
		}
		slot=probe_slot(c,layer);
		p=(vec3(c)+.5)*pitch;
		if (layer!=0) p.y=floor(world.focus.y)+.44;
	}
	if (!open_cell(p)) {
		vec3 initial=p;
		for (int j=0;j<6;j++) {
			vec3 off=vec3(0.);off[j/2]=(j%2==0?.18:-.18);
			if (open_cell(initial+off)) {p=initial+off; break;}
		}
		if (!open_cell(p)) return;
	}
	if (missing_geometry(ivec3(floor(p-world.origin.xyz)))) return;
	FieldPoint wall=world_point(p);
	if (wall.pitch==.125&&wall.distance<.14) {
		vec3 gradient=world_normal(p,wall.pitch,vec3(0.));
		vec3 shifted=p+gradient*clamp(.14-wall.distance,.0,.18);
		if (all(equal(floor(shifted),floor(p)))&&world_point(shifted).distance>wall.distance) p=shifted;
	}
	vec4 prior=probes[slot].point;
	bool keep=prior.w==float(params.grid.w) && distance(prior.xyz,p)<.01&&probes[slot].moments[5].w==component_at(p);
	if (keep) {
		float error=0.;
		for (int i=0;i<6;i++) error=max(error,probes[slot].moments[i].z);
		int age=(frame-int(probes[slot].moments[0].w))&65535;
		int interval=layer==3?6:(layer==0?64:96);
		if (error<.016 && age<interval) return;
	}
	proposals[job].point=vec4(p,float(slot+1));
}

shared uvec2 lanes[64];
shared uint wanted_directions[2];
uvec2 scan_jobs(uvec2 count) {
	uint lane=gl_LocalInvocationIndex;
	lanes[lane]=count;
	barrier();
	for (uint stride=1u;stride<64u;stride*=2u) {
		uvec2 n=lane>=stride?lanes[lane-stride]:uvec2(0);
		barrier();
		lanes[lane]+=n;
		barrier();
	}
	return lanes[lane]-count;
}

shared uint brick_size[64];
shared uint spatial_jobs[256];
shared uint sector_bits[12];
shared uint direction_order[48];
shared vec3 ray_axis[48];

uint spatial_bin(vec3 p) {
	uvec3 cell=uvec3(ivec3(floor(p/4.)))&uvec3(3u);
	return cell.x+4u*cell.z+16u*cell.y;
}

// Binning only reorders execution. Samples, history and the secondary
// budget always refer to the original proposal and Fibonacci direction.
void plan_probes() {
	uint first=gl_LocalInvocationIndex*4u,n=0u;
	for (uint i=first;i<first+4u;i++) {
		classify_probe(int(i));
		n+=uint(proposals[i].point.w>0.);
	}
	uint lane=gl_LocalInvocationIndex;
	brick_size[lane]=0u;
	uint start=scan_jobs(uvec2(n,0)).x;
	uint total=lanes[63].x;
	if (first==0u) dimensions[2]=uvec4(total,1u,1u,0u);
	if (total<24u) {
		for (uint i=first;i<first+4u;i++)
			if (proposals[i].point.w>0.) work.active_job[start++]=i;
		return;
	}
	for (uint i=first;i<first+4u;i++) {
		vec4 point=proposals[i].point;
		if (point.w<=0.) continue;
		uint brick=spatial_bin(point.xyz);
		uint k=atomicAdd(brick_size[brick],1u);
		spatial_jobs[start++]=i|(brick<<8u)|(k<<16u);
	}
	barrier();
	uint base=scan_jobs(uvec2(brick_size[lane],0u)).x;
	brick_size[lane]=base;
	barrier();
	for (uint i=lane;i<total;i+=64u) {
		uint record=spatial_jobs[i];
		work.active_job[brick_size[(record>>8u)&63u]+(record>>16u)]=record&255u;
	}
}

void sort_directions(int lane,int sector) {
	if (lane<12) sector_bits[lane]=0u;
	barrier();
	if (sector>=0) atomicOr(sector_bits[sector*2+(lane>>5)],1u<<uint(lane&31));
	barrier();
	if (sector>=0) {
		int word=sector*2+(lane>>5);
		int rank=bitCount(sector_bits[word]&((1u<<uint(lane&31))-1u));
		for (int i=0;i<word;i++) rank+=bitCount(sector_bits[i]);
		direction_order[rank]=uint(lane);
	}
	barrier();
}

void shoot_probe() {
	int job=int(work.active_job[gl_WorkGroupID.x]);
	int lane=int(gl_LocalInvocationIndex);
	if (lane<2) wanted_directions[lane]=0u;
	vec4 origin=proposals[job].point;
	int sector=-1;
	if (lane<params.probe_rays) {
		ray_axis[lane]=probe_direction(int(origin.w)-1,lane,params.probe_rays);
		sector=direction_bin(ray_axis[lane]);
	}
	bool reorder=gl_NumWorkGroups.x>=8u;
	if (reorder) sort_directions(lane,sector);
	else barrier();
	if (lane<params.probe_rays) {
		int original=reorder?int(direction_order[lane]):lane;
		int index=job*params.probe_rays+original;
		work.pending[index].start.w=-1.;
		Hit hit;
		vec4 value=trace_light(origin.xyz,ray_axis[original],GI,index,hit);
		work.primary[index]=vec4(value.rgb,value.a>0.?hit.t:-1.);
		if (work.pending[index].start.w>=0.)
			atomicOr(wanted_directions[original>>5],1u<<uint(original&31));
	}
	barrier();
	if (lane==0) {
		uvec2 bits=uvec2(wanted_directions[0],wanted_directions[1]);
		work.directions[job]=bits;
		work.pending_count[job]=uint(bitCount(bits.x)+bitCount(bits.y));
	}
}

void plan_secondary() {
	uint first=gl_LocalInvocationIndex*4u;
	uvec2 n=uvec2(0);
	for (uint job=first;job<first+4u;job++) {
		uint count=work.pending_count[job];
		n+=uvec2(uint(count!=0u),count);
	}
	uvec2 base=scan_jobs(n);
	for (uint job=first;job<first+4u;job++) {
		uint count=work.pending_count[job];
		if (count==0u) continue;
		work.pending_jobs[base.x++]=uvec2(job,base.y);
		base.y+=count;
	}
	if (first==0u) {
		work.visibility_count=lanes[63].y;
		dimensions[0]=uvec4(lanes[63].x,1u,1u,0u);
	}
}

void secondary_ray() {
	uvec2 job=work.pending_jobs[gl_WorkGroupID.x];
	uint lane=gl_LocalInvocationIndex;
	uvec2 bits=work.directions[job.x];
	uint bit=1u<<(lane&31u);
	bool enabled=(bits[lane>>5u]&bit)!=0u;
	uint count=work.pending_count[job.x];
	if (count>=16u) {
		int bin=-1;
		if (enabled) bin=direction_bin(work.pending[job.x*uint(params.probe_rays)+lane].axis.xyz);
		sort_directions(int(lane),bin);
		if (lane>=count) return;
		lane=direction_order[lane];
		bit=1u<<(lane&31u);
	} else if (!enabled) return;
	uint ordinal=uint(bitCount(bits[lane>>5u]&(bit-1u)))+(lane>=32u?uint(bitCount(bits.x)):0u);
	SecondaryRay item=work.pending[job.x*uint(params.probe_rays)+lane];
	uint rank=job.y+ordinal+uint(params.eye.w),limit=uint(params.quota.y);
	bool exact=work.visibility_count<=limit || (rank*limit)%work.visibility_count<limit;
	float gap;
	float visible=exact?visibility(item.start.xyz,item.axis.xyz,item.axis.w,int(item.energy.w),SECONDARY,gap):
		static_visibility(item.start.xyz,item.axis.xyz,item.axis.w,int(item.energy.w),gap);
	int target=int(item.start.w);
	if (visible<0.) {
		// An outstanding page has no visibility measurement. Exclude this
		// direction from both irradiance and distance moments until it does.
		work.primary[target].w=-1.;
		return;
	}
	work.primary[target].rgb=min(vec3(3.),work.primary[target].rgb+visible*item.energy.rgb);
}

shared vec4 primary_rays[48];
shared int lobe[48];
void publish_probe(int job) {
	int slot=int(proposals[job].point.w)-1;
	if (slot<0) return;
	vec3 p=proposals[job].point.xyz;
	int rays=params.probe_rays;
	int frame=int(params.eye.w);
	vec4 prior=probes[slot].point;
	bool keep=prior.w==float(params.grid.w)&&distance(prior.xyz,p)<.01&&probes[slot].moments[5].w==component_at(p);
	int lane=int(gl_LocalInvocationIndex);
	if (lane<rays) {
		primary_rays[lane]=work.primary[job*rays+lane];
		lobe[lane]=direction_bin(probe_direction(slot,lane,rays));
	}
	barrier();
	if (lane<6) {
		int i=lane;
		vec4 weights=vec4(0.);
		vec2 moments=vec2(0.);
		for (int j=0;j<rays;j++) {
			vec4 value=primary_rays[j];
			if (value.w<0.||lobe[j]!=i) continue;
			weights+=vec4(value.rgb,1.);
			moments+=vec2(value.w,value.w*value.w);
		}
		float count=weights.w;
		// A single resolved ray in a lobe must not replace a complete
		// hemisphere at full confidence while neighbouring pages arrive.
		vec4 energy=vec4(PI*weights.rgb/max(1.,count),1.)*smoothstep(0.,4.,count);
		vec4 moment=vec4(moments/max(1.,count),0.,0.);
		moment.z=1.;
		if (keep && count==0.) {
			energy=probes[slot].energy[i];
			moment=probes[slot].moments[i];
		} else if (keep && probes[slot].energy[i].w>0.) {
			vec4 old=probes[slot].energy[i];
			moment.z=length(old.rgb-energy.rgb);
			energy=mix(old,energy,.24);
			moment=mix(probes[slot].moments[i],moment,.24);
		}
		moment.w=i==5?component_at(p):float(frame);
		probes[slot].energy[i]=energy;
		probes[slot].moments[i]=moment;
	}
	barrier();
	if (lane==0) probes[slot].point=vec4(p,float(params.grid.w));
}

vec4 probe_sample(int slot,vec3 point,vec3 n,float radius) {
	vec4 position=probes[slot].point;
	if (position.w!=float(params.grid.w)) return vec4(0.);
	vec3 dir=point-position.xyz;
	float distance=length(dir);
	if (distance>=radius || distance<.001) return vec4(0.);
	dir/=distance;
	float facing=dot(n,-dir);
	if (facing<-.2) return vec4(0.);
	float receiver=component_at(point+n*.045);
	if (receiver==0.||component_at(position.xyz)!=receiver) return vec4(0.);
	int side=direction_bin(dir);
	vec2 moments=probes[slot].moments[side].xy;
	float variance=max(.0001,moments.y-moments.x*moments.x);
	float error=max(0.,distance-moments.x-.055);
	float confidence=variance/(variance+error*error);
	// The distance moments look towards the receiver. Incident light
	// arrives from its outward hemisphere, not from the receiver itself.
	if (probes[slot].energy[side].w<=0.) return vec4(0.);
	float weight=pow(confidence,3.)*(1.-distance/radius)*smoothstep(-.2,.6,facing);
	if (weight<.015) return vec4(0.);
	vec4 light=vec4(0.);
	// Each cosine hemisphere spans the forward cube face and half of
	// each lateral face. Accumulate the same support in the confidence.
	for (int axis=0;axis<3;++axis) {
		float lobe=n[axis]*n[axis];
		vec4 positive=probes[slot].energy[2*axis];
		vec4 negative=probes[slot].energy[2*axis+1];
		light+=(n[axis]<0.?negative:positive)*(.55*lobe);
		light+=(positive+negative)*(.1125*(1.-lobe));
	}
	if (light.w<=0.) return vec4(0.);
	vec3 filter_color;
	// Interpolation reads already published light. The current passage
	// masks still reject walls, unknown cells and closed doors while a
	// replacement BLAS is pending. New ray measurements require residency.
	if (clip_ray(position.xyz,dir,max(.0,distance-.09),false,false,filter_color)!=1) return vec4(0.);
	return vec4(light.rgb*filter_color,light.w)*weight;
}

vec4 bounce(vec3 point,vec3 n) {
	vec4 total=vec4(0.);
	for (int layer=0;layer<3;layer++) {
		float pitch=layer==0?.5:(layer==1?2.:8.);
		vec3 grid=(point+n*.12)/pitch;
		// Only near probes have several vertical samples per storey.
		vec3 centered=grid-vec3(.5,layer==0?.5:0.,.5);
		ivec3 c=ivec3(floor(centered));
		// update_probe publishes one coarse plane at the focus storey.
		// Use its slot on both sides of a height boundary. Distance,
		// visibility and slab crossings still use the actual receiver.
		if (layer!=0) c.y=int(floor(world.focus.y/pitch));
		float need=1.-smoothstep(.015,.36,total.w);
		for (int i=0;i<(layer==0?8:4);i++) {
			ivec3 offset=ivec3(i&1,i>>2,(i>>1)&1);
			vec3 w=1.-abs(fract(centered)-vec3(offset));
			float weight=need*w.x*w.z*(layer==0?w.y:1.);
			if (weight>.001) total+=probe_sample(probe_slot(c+offset,layer),point,n,1.48*pitch)*weight;
		}
		if (total.w>=.36) break;
	}
	for (int i=0;i<int(world.focus.w);i++) {
		vec4 anchor=world.special[i];
		if (distance(point,anchor.xyz)<.84) total+=probe_sample(49152+int(anchor.w)-1,point,n,.84);
	}
	// Retain the connected room field when few directions have resolved.
	return vec4(total.rgb/max(.001,total.a),total.a/(total.a+.22));
}

vec3 face_vector(int face,vec2 uv) {
	if (face<2) return vec3(face==0?1.:-1.,uv);
	if (face<4) return vec3(uv.x,face==2?1.:-1.,uv.y);
	return vec3(uv,face==4?1.:-1.);
}
void update_room(ivec2 xy) {
	if (all(equal(xy,ivec2(0)))) {
		imageStore(room,ivec2(0,864),vec4(world.capture.xyz,float(params.cache.z+1)));
		imageStore(room,ivec2(1,864),world.room_min);
		imageStore(room,ivec2(2,864),world.room_max);
	}
	if (params.cache.y<0 || any(greaterThanEqual(xy,ivec2(64)))) return;
	// Carry valid faces across a sparse update without tracing them again.
	if (params.cache.z>=0 && int(world.room_max.w)!=63) {
		for (int i=0;i<6;++i) if ((int(world.room_max.w)&(1<<i))==0) {
			vec4 prior=imageLoad(room,ivec2(i*64,params.cache.z*96)+xy);
			imageStore(room,ivec2(i*64,params.cache.x*96)+xy,prior);
		}
	}
	vec3 dir=normalize(face_vector(params.cache.y,(vec2(xy)+.5)/32.-1.));
	Hit hit;
	vec4 value=trace_light(world.capture.xyz,dir,ROOM,-1,hit);
	imageStore(room,ivec2(params.cache.y*64,params.cache.x*96)+xy,value);
}

ivec2 room_texel(vec3 dir,int slot,bool wide) {
	int face=direction_bin(dir);
	vec2 uv=face<2?dir.yz:(face<4?dir.xz:dir.xy);
	uv/=max(.001,abs(dir[face/2]));
	int side=wide?32:64;
	ivec2 xy=clamp(ivec2((uv*.5+.5)*float(side)),ivec2(0),ivec2(side-1));
	return ivec2(face*64,slot*96+(wide?64:0))+xy;
}

// The staging slot is not made visible until all six faces are complete.
// Sample through the neighbouring face when the filter straddles a seam.
void filter_room(ivec2 xy,int face) {
	vec4 total=vec4(0.);
	float weight=0.;
	for (int y=-2;y<=2;y++) for (int x=-2;x<=2;x++) {
		vec2 uv=(vec2(xy)+.5+vec2(x,y)*1.35)/16.-1.;
		vec3 dir=face_vector(face,uv);
		vec4 color=imageLoad(room,room_texel(dir,params.cache.x,false));
		float w=1./(1.+float(x*x+y*y));
		total+=vec4(color.rgb*color.a,color.a)*w;
		weight+=w;
	}
	vec4 filtered=vec4(total.rgb/max(.001,total.a),total.a/weight);
	imageStore(room,ivec2(face*64,params.cache.x*96+64)+xy,filtered);
}

// Bilinear taps may belong to different cube faces. Keep missing directions
// transparent while interpolating within a face and between the two lobes.
vec4 room_lobe(vec3 dir,bool wide) {
	int face=direction_bin(dir);
	vec2 uv=face<2?dir.yz:(face<4?dir.xz:dir.xy);
	float side=wide?32.:64.;
	vec2 pixel=(uv/abs(dir[face/2])*.5+.5)*side-.5;
	vec4 sum=vec4(0.);
	for (int i=0;i<4;i++) {
		vec2 q=floor(pixel)+vec2(i&1,i>>1);
		vec2 w=1.-abs(pixel-q);
		vec3 ray=face_vector(face,(q+.5)*(2./side)-1.);
		if ((int(world.room_min.w)&(1<<direction_bin(ray)))!=0) continue;
		vec4 tap=imageLoad(room,room_texel(ray,params.cache.z,wide));
		sum+=vec4(tap.rgb,1.)*(w.x*w.y*tap.a);
	}
	return sum;
}

vec4 room_sample(vec3 p,vec3 dir,float roughness) {
	if (params.cache.z<0) return vec4(0.);
	vec3 offset=p-world.capture.xyz;
	if (any(lessThan(offset,world.room_min.xyz))||any(greaterThan(offset,world.room_max.xyz))) return vec4(0.);
	vec3 edge=mix(world.room_min.xyz,world.room_max.xyz,greaterThanEqual(dir,vec3(0.)));
	vec3 path=abs(edge-offset)/max(abs(dir),vec3(.00001));
	vec3 projected=offset+dir*min(path.x,min(path.y,path.z));
	vec3 tint;
	float length_to_cell=length(offset);
	if (length_to_cell>.01 && clip_path(world.capture.xyz,offset/length_to_cell,length_to_cell,tint)!=1) return vec4(0.);
	vec4 value=mix(room_lobe(projected,false),room_lobe(projected,true),smoothstep(.1,.45,roughness));
	return vec4(value.rgb/max(.0001,value.a),value.a);
}

vec3 reconstruct(vec2 uv,float d) {
	vec4 q=world.inverse_clip*vec4(uv*2.-1.,d,1.);
	return params.eye.xyz+q.xyz/q.w;
}

float view_z(float d) {
	return world.old_axes[2].w>.5 ? mix(params.far_clip,params.near_clip,d) :
		params.near_clip*params.far_clip/mix(params.near_clip,params.far_clip,d);
}

// Trace this frame's depth ranges, then require a matching reprojected
// unfogged colour. A depth crossing alone is not a screen hit.
vec4 screen_hit(vec3 p,vec3 dir) {
	if (world.limits.y<.5 || params.cache.w==0) return vec4(0.);
	ivec2 size=imageSize(signals);
	float t=.035,prev=0.;
	int level=1;
	for (int i=0;i<38 && t<8.;++i) {
		vec3 q=p+dir*t;
		vec4 projected=world.clip*vec4(q-params.eye.xyz,1.);
		if (projected.w<=0.) break;
		vec3 ndc=projected.xyz/projected.w;
		vec2 uv=ndc.xy*.5+.5;
		if (any(lessThan(uv,vec2(.002))) || any(greaterThanEqual(uv,vec2(.998)))) break;
		ivec2 pixel=ivec2(uv*vec2(size));
		int y=0;
		for (int k=1;k<level;++k) y+=(size.y+(1<<k)-1)>>k;
		vec2 range=texelFetch(hierarchy,(pixel>>level)+ivec2(0,y),0).rg;
		if (ndc.z>range.y+.00001) {
			prev=t;
			t+=max(.016,t*.03)*float(1<<level);
			level=min(5,level+1);
			continue;
		}
		if (level>1) {
			--level;
			t=mix(prev,t,.5);
			continue;
		}
		float d=texelFetch(depth_buffer,pixel,0).r;
		float gap=view_z(ndc.z)-view_z(d);
		if (gap<0.) {prev=t;t+=.035;continue;}
		if (gap>.026+.04*t) {
			if (t-prev<.004) break;
			t=mix(prev,t,.5);continue;
		}
		vec3 world_hit=reconstruct(uv,d);
		if (dirty(world_hit)) break;
		vec3 normal=mat3(params.right_axis.xyz,params.up_axis.xyz,params.back_axis.xyz)*(texelFetch(normal_roughness,pixel,0).xyz*2.-1.);
		if (dot(normal,dir)>-.06) break;
		vec4 old=world.previous_clip*vec4(world_hit-params.eye.xyz,1.);
		vec2 prior=old.xy/old.w*.5+.5;
		if (old.w<=0.||any(lessThan(prior,vec2(0.)))||any(greaterThanEqual(prior,vec2(1.)))) break;
		float expected=dot(world.old_eye.xyz-world_hit,world.old_axes[2].xyz);
		float tolerance=.025+.003*expected;
		vec2 texel=prior*vec2(size)-.5;
		ivec2 first=ivec2(floor(texel));
		vec4 hdr=vec4(0.);
		for (int j=0;j<4;j++) {
			ivec2 at=first+ivec2(j&1,j>>1);
			if (any(lessThan(at,ivec2(0))) || any(greaterThanEqual(at,size))) continue;
			vec4 tap=texelFetch(clear_hdr,at,0);
			if (tap.a<=0.) continue;
			vec2 w=1.-abs(texel-vec2(at));
			float quality=1.-smoothstep(.5*tolerance,tolerance,abs(tap.a-expected));
			quality*=1.-smoothstep(.035,.065,length(texelFetch(motion,at,0).xy));
			hdr+=vec4(tap.rgb,1.)*(w.x*w.y*quality);
		}
		if (hdr.a<.001) break;
		vec3 trans;
		if (clip_path(p,dir,max(.0,t-.05),trans)!=1) break;
		vec2 border=min(uv,1.-uv);
		return vec4(hdr.rgb*trans/hdr.a,hdr.a*smoothstep(.003,.06,min(border.x,border.y)));
	}
	return vec4(0.);
}

vec3 surface_position(ivec2 xy,out vec3 n,out float rough,out float depth) {
	vec4 encoded=texelFetch(normal_roughness,xy,0);
	rough=min(encoded.w,1.-encoded.w)*(255./127.);
	mat3 basis=mat3(params.right_axis.xyz,params.up_axis.xyz,params.back_axis.xyz);
	n=normalize(basis*(encoded.xyz*2.-1.));
	float d=texelFetch(depth_buffer,xy,0).r;
	depth=d;
	return reconstruct((vec2(xy)+.5)/vec2(imageSize(signals)),d);
}

vec3 receiver_normal(ivec2 pixel,vec3 p,float depth,vec3 fallback) {
	ivec2 extent=imageSize(signals);
	// Differentiate the homogeneous projection before dividing. Subtracting
	// two absolute positions loses the small edges of nearby flat surfaces.
	vec4 z_axis=world.inverse_clip[2];
	vec3 slope=z_axis.xyz-(p-params.eye.xyz)*z_axis.w;
	float w0=world.inverse_clip[3].w;
	vec3 edges[2];
	for (int i=0;i<2;i++) {
		ivec2 step_xy=ivec2(1-i,i);
		ivec2 a=clamp(pixel-step_xy,ivec2(0),extent-1);
		ivec2 b=clamp(pixel+step_xy,ivec2(0),extent-1);
		float za=texelFetch(depth_buffer,a,0).r,zb=texelFetch(depth_buffer,b,0).r;
		vec3 stride=world.inverse_clip[i].xyz*(2./float(extent[i]));
		vec3 left=(stride+slope*(depth-za))/(w0+za*z_axis.w);
		vec3 right=(stride+slope*(zb-depth))/(w0+zb*z_axis.w);
		bool use_a=za>0. && a!=pixel;
		bool use_b=zb>0. && b!=pixel;
		if (!use_a && !use_b) return fallback;
		edges[i]=use_a && (!use_b || dot(left,left)<dot(right,right)) ? left : right;
	}
	vec3 face=cross(edges[0],edges[1]);
	if (dot(face,face)<1e-18) return fallback;
	return normalize(face)*(dot(face,fallback)<0.?-1.:1.);
}

uint light_key(int source) {
	if (source<0) return 1u;
	return uint(world.emitter[source/4][source%4]);
}

uint tile_group(ivec2 tile) {
	return uint((tile.y/8)*(params.grid.x/8)+tile.x/8);
}

// Rank only eligible receivers. A sky pixel or a tile with no owner
// cannot spend the contact allocation. Rotation is independent of atomics.
bool refresh_contact(ivec2 tile,uint ordinal) {
	uint n=work.contact_start[PAGE/64];
	uint quota=uint(params.quota.w);
	if (ordinal==64u || n==0u) return false;
	uint rank=work.contact_start[tile_group(tile)]+ordinal;
	return n<=quota || (rank*quota+uint(params.contact_cursor))%n<quota;
}

// Give every tile a whole rotation before fading a measurement. A short
// frame on reflective floors can stretch a rotation beyond 48 frames.
float contact_lifetime() {
	return max(18.,ceil(float(PAGE)/float(max(1,params.quota.w)))+2.);
}

Contact contact_sample(ivec2 tile,vec3 p,vec3 start,vec3 normal,uint ordinal) {
	uint frame=uint(params.eye.w);
	Contact result=Contact(vec4(p,dot(params.eye.xyz-p,params.back_axis.xyz)),vec4(normal,1.),uvec4(0));
	if (params.quota.w==0) return result;
	vec3 L;
	float reach;
	int source;
	ivec2 receiver=min(imageSize(signals)-1,ivec2((vec2(tile)+.5)*vec2(imageSize(signals))/vec2(params.grid.xy)));
	source=int(imageLoad(signals,receiver).y)-2;
	if (source< -1||source>=64) return result;
	if (source>=0 && world.contact_lamps[source].w<=0.) return result;
	L=source<0?world.sun.xyz:world.contact_lamps[source].xyz-start;
	reach=source<0?8.:length(L)-.026;
	if (reach<=.018) return result;
	L=normalize(L);
	uint key=light_key(source);
	result.state=uvec4(key,frame,0u,uint(source+2));
	bool reset=dirty(p) || edited(p,1);
	if (params.cache.w!=0 && !reset) {
		vec4 clip=world.previous_clip*vec4(p-params.eye.xyz,1.);
		vec2 uv=clip.xy/clip.w*.5+.5;
		if (clip.w>.001 && all(greaterThanEqual(uv,vec2(0.))) && all(lessThan(uv,vec2(1.)))) {
			ivec2 first=ivec2(floor(uv*vec2(params.grid.xy)-.5));
			float z=dot(world.old_eye.xyz-p,world.old_axes[2].xyz);
			float best=.03+.006*z;
			// Keep the measured world point until its next ray. Replacing
			// it by each receiver along the way makes a shadow follow the eye.
			for (int i=0;i<4;i++) {
				ivec2 q=first+ivec2(i&1,i>>1);
				if (any(lessThan(q,ivec2(0))) || any(greaterThanEqual(q,params.grid.xy))) continue;
				int previous=q.x+q.y*params.grid.x+PAGE*(1-int(frame&1u));
				Contact old=samples[previous].contact;
				if (old.state.x!=key || old.state.z==0u || float((frame-old.state.y)&65535u)>=contact_lifetime()+30.) continue;
				vec3 delta=old.point.xyz-p;
				float gap=length(delta);
				if (gap>=best || dot(old.plane.xyz,normal)<=.95 || abs(dot(normal,delta))>=.012 ||
					abs(old.point.w-z)>=.025+.005*z) continue;
				ivec2 pixel=ivec2((vec2(q)+.5)*vec2(imageSize(signals))/vec2(params.grid.xy));
				if (length(texelFetch(motion,pixel,0).xy)>=.035) continue;
				best=gap;
				result.point=vec4(old.point.xyz,dot(params.eye.xyz-old.point.xyz,params.back_axis.xyz));
				result.plane=old.plane;
				result.state.yz=old.state.yz;
			}
		}
	}
	if (!refresh_contact(tile,ordinal)) return result;
	vec3 transmission;
	// A distant roof or the boundary of the probe volume is not a
	// near-field blocker. The direct pass already clips the full path.
	float limit=min(.61,reach);
	if (clip_ray(start,L,limit,source<0,true,transmission)<0) return result;
	Hit blocker;
	bool blocked=query_scene(start,L,limit,CONTACT,3u,blocker);
	if (blocker.t<0.) return result;
	float visibility=blocked ? .18+.82*smoothstep(.06,.6,blocker.t) : 1.;
	float prior=min(.72,float(result.state.z)*.16);
	result.point=vec4(p,dot(params.eye.xyz-p,params.back_axis.xyz));
	result.plane=vec4(normal,mix(visibility,result.plane.w,prior));
	result.state.y=frame;
	result.state.z=min(8u,result.state.z+1u);
	return result;
}

// Atomic compaction controls execution order only. Rank opaque reflectors
// in fixed screen order within each 8x8 group before distributing rays.
shared uint gloss_bits[6];

ivec2 tile_center(ivec2 tile) {
	// Match classification and tracing even when a grid centre falls
	// exactly between pixels at a non-integer render scale.
	return ((2*tile+1)*imageSize(signals))/(2*params.grid.xy);
}

vec3 reflection_point(ivec2 tile,vec3 p,vec3 plane);
vec3 interface_point(ivec2 xy,vec4 layer,out vec3 plane);

// Resolve reusable screen paths before allocating off-screen work. Both
// classes keep their original sample index even when the quota is full.
vec4 tile_screen(ivec2 tile,ivec2 pixel,bool pane) {
	if (params.cache.w==0||world.limits.y<.5) return vec4(0.);
	vec3 plane,p;
	if (pane) p=interface_point(pixel,optical_layer(interfaces,pixel),plane);
	else {
		vec3 n;float r,z;
		p=surface_position(pixel,n,r,z);
		plane=receiver_normal(pixel,p,z,n);
	}
	p=reflection_point(tile,p,plane);
	vec3 from=offset_surface(p,plane,reflect(normalize(p-params.eye.xyz),plane),pane?.004:.012);
	if (dirty(from)) return vec4(0.);
	return screen_hit(from,reflect(normalize(p-params.eye.xyz),plane));
}

void classify_tile(ivec2 tile) {
	uint lane=gl_LocalInvocationIndex;
	if (lane<6u) gloss_bits[lane]=0u;
	barrier();
	int key=tile.y*params.grid.x+tile.x;
	int slot=key+PAGE*(int(params.eye.w)&1);
	samples[slot].position=vec4(0.);
	samples[slot].contact.state=uvec4(0u);
	ivec2 xy=tile_center(tile);
	float depth=texelFetch(depth_buffer,xy,0).r;
	float front=optical_layer(interfaces,xy).r;
	float encoded=texelFetch(normal_roughness,xy,0).a;
	float rough=min(encoded,1.-encoded)*(255./127.);
	bool pane=front!=0. && abs(front)<view_z(depth) && params.quota.z>0;
	bool nearby=depth>0. && view_z(depth)<=world.limits.x;
	bool gloss=!pane && nearby && rough<.63 && params.quota.z>0;
	uint bit=1u<<(lane&31u),base=pane?2u:0u;
	bool contact=nearby && params.quota.w>0 && imageLoad(signals,xy).y!=0u;
	if (contact) atomicOr(gloss_bits[4u+(lane>>5u)],bit);
	vec4 screen=vec4(0.);
	if (gloss||pane) {
		screen=tile_screen(tile,xy,pane);
		samples[slot].display=screen;
		if (screen.a<.85) atomicOr(gloss_bits[base+(lane>>5u)],bit);
	}
	barrier();
	if (lane==0u) work.gloss_start[tile_group(tile)]=uvec2(
		bitCount(gloss_bits[0])+bitCount(gloss_bits[1]),bitCount(gloss_bits[2])+bitCount(gloss_bits[3]));
	if (lane==0u) work.contact_start[tile_group(tile)]=uint(bitCount(gloss_bits[4])+bitCount(gloss_bits[5]));
	if (!pane && !gloss && !contact) return;
	uint ordinal=uint(bitCount(gloss_bits[4u+(lane>>5u)]&(bit-1u)));
	if (lane>=32u) ordinal+=uint(bitCount(gloss_bits[4]));
	if (!contact) ordinal=64u;
	uint rank=uint(bitCount(gloss_bits[base+(lane>>5u)]&(bit-1u)));
	if (lane>=32u) rank+=uint(bitCount(gloss_bits[base]));
	uint bucket=pane?0u:(!gloss?3u:(rough<.23?1u:2u));
	uint at_index=atomicAdd(work.bucket_count[bucket],1u);
	work.tiles_by_gloss[bucket*uint(PAGE)+at_index]=uint(key)|(rank<<16u)|(ordinal<<23u);
}

void plan_tiles() {
	const uint span=uint(PAGE/64)/64u;
	uint first=gl_LocalInvocationIndex*span;
	uvec2 prefix=uvec2(0u);
	uvec2 local_counts[span];
	for (uint i=0u;i<span;i++) {
		local_counts[i]=work.gloss_start[first+i];
		prefix+=local_counts[i];
	}
	prefix=scan_jobs(prefix);
	for (uint i=0u;i<span;i++) {
		work.gloss_start[first+i]=prefix;
		prefix+=local_counts[i];
	}
	if (gl_LocalInvocationIndex==0u) work.gloss_start[PAGE/64]=lanes[63];
	barrier();
	uint contacts=0u;
	uint local_contacts[span];
	for (uint i=0u;i<span;i++) {
		local_contacts[i]=work.contact_start[first+i];
		contacts+=local_contacts[i];
	}
	contacts=scan_jobs(uvec2(contacts,0u)).x;
	for (uint i=0u;i<span;i++) {
		work.contact_start[first+i]=contacts;
		contacts+=local_contacts[i];
	}
	if (gl_LocalInvocationIndex!=0u) return;
	work.contact_start[PAGE/64]=lanes[63].x;
	uint total=0u;
	work.prefix[0]=0u;
	for (int i=0;i<4;++i) {
		total+=work.bucket_count[i];
		work.prefix[i+1]=total;
	}
	dimensions[1]=uvec4((total+63u)/64u,1u,1u,0u);
}

// A sparse ray represents a whole screen tile. Intersect its unjittered
// centre line with the receiver plane so TAA cannot sweep it across leaves.
// The full-resolution screen trace still uses the pixel's detail normal.
vec3 reflection_point(ivec2 tile,vec3 p,vec3 plane) {
	vec2 ndc=(vec2(tile)+.5)*2./vec2(params.grid.xy)-1.;
	vec3 axis=-params.back_axis.xyz+world.inverse_clip[0].xyz*ndc.x+world.inverse_clip[1].xyz*ndc.y;
	float slope=dot(axis,plane);
	if (slope>=-.08) return p;
	vec3 offset=p-params.eye.xyz;
	vec3 centred=axis*(dot(offset,plane)/slope);
	return length(centred-offset)<.012 ? params.eye.xyz+centred : p;
}

// Depth varies rapidly on a plane seen at a grazing angle. Reconstruct
// the actual surface and compare signed plane distances, never eye Z alone.
vec3 interface_point(ivec2 xy,vec4 layer,out vec3 plane) {
	vec2 uv=(vec2(xy)+.5)/vec2(imageSize(signals));
	vec4 far_point=world.inverse_clip*vec4(uv*2.-1.,0.,1.);
	vec3 axis=far_point.xyz;
	vec3 p=params.eye.xyz+axis*(abs(layer.r)/max(.000001,-dot(axis,params.back_axis.xyz)));
	if (layer.r<0.) {
		ivec3 cell=ivec3(floor(p-world.origin.xyz));
		plane=valid(cell) && texelFetch(surfaces,at(cell),0).a>.5?vec3(1,0,0):vec3(0,0,1);
	} else {
		plane=normalize(layer.yzw);
	}
	if (dot(plane,axis)>0.) plane=-plane;
	return p;
}

bool same_receiver(float a,float b) {
	return (a<0. || b<0.) ? a==b : abs(a-b)<.15;
}

void accumulate_gloss(inout Sample result) {
	vec3 p=result.position.xyz;
	vec3 plane=result.normal.xyz;
	if (params.cache.w==0 || dirty(p) || edited(p,1) || (result.identity.w&16u)!=0u) return;
	vec4 clip=world.previous_clip*vec4(p-params.eye.xyz,1.);
	if (clip.w<=.001) return;
	vec2 uv=clip.xy/clip.w*.5+.5;
	if (any(lessThan(uv,vec2(0.))) || any(greaterThanEqual(uv,vec2(1.)))) return;
	if (length(texelFetch(motion,ivec2(uv*vec2(imageSize(signals))),0).xy)>=.05) return;
	uint frame=uint(params.eye.w);
	ivec2 q=ivec2(uv*vec2(params.grid.xy));
	Sample prior=samples[q.x+q.y*params.grid.x+PAGE*(1-int(frame&1u))];
	uint age=(frame-(prior.identity.w>>16u))&65535u;
	if (prior.position.w<=0. || prior.identity.z!=uint(params.grid.w) || age>=32u ||
		(prior.identity.w&16u)!=0u || !same_receiver(prior.normal.w,result.normal.w) ||
		abs(prior.normal.w-result.normal.w)>.08 || dot(plane,prior.normal.xyz)<.98) return;
	vec3 delta=prior.position.xyz-p;
	if (abs(dot(plane,delta))>=.012 || length(delta)>=.075) return;
	vec3 old_view=normalize(prior.position.xyz-world.old_eye.xyz);
	vec3 view=normalize(p-params.eye.xyz);
	float drift=length(reflect(old_view,prior.normal.xyz)-reflect(view,plane));
	float tolerance=.016+.6*result.normal.w*result.normal.w;
	float trust=1.-smoothstep(.25*tolerance,tolerance,drift);
	if (trust<=0.) return;
	// The stored radiance is scene-linear. Clamp the old display signal
	// to a variance interval computed on the same receiver plane.
	float exposure=max(.01,world.old_axes[0].w);
	float old_exposure=max(.01,world.old_eye.w);
	vec3 old_display=prior.color.rgb*old_exposure;
	vec3 adjusted=old_display*(exposure/old_exposure);
	float count=0.,m1=0.,m2=0.;
	for (int k=0;k<9;++k) {
		ivec2 at=q+ivec2(k%3-1,k/3-1);
		if (any(lessThan(at,ivec2(0)))||any(greaterThanEqual(at,params.grid.xy))) continue;
		Sample other=samples[at.x+at.y*params.grid.x+PAGE*(1-int(frame&1u))];
		if (other.identity.z!=uint(params.grid.w)||dot(other.normal.xyz,plane)<.96||
			abs(other.normal.w-result.normal.w)>.08||abs(dot(other.position.xyz-p,plane))>.023) continue;
		float lum=dot(other.color.rgb,vec3(.21,.72,.07))*exposure;
		m1+=lum;m2+=lum*lum;count++;
	}
	if (count>1.) {
		float mean=m1/count,spread=.012+1.8*sqrt(max(0.,m2/count-mean*mean));
		float luma=dot(adjusted,vec3(.21,.72,.07));
		adjusted*=clamp(luma,max(0.,mean-spread),mean+spread)/max(.00001,luma);
	}
	prior.color.rgb=adjusted/exposure;
	// Only an unscheduled or budget-denied ray can inherit the old stamp.
	// A measured miss contributes zero coverage now, even on a bright edge.
	if (result.identity.z==0u) {
		result.color=prior.color*(trust*(age>16u?.85:1.));
		result.identity=prior.identity;
	} else {
		bool same=prior.identity.x==result.identity.x &&
			abs(uintBitsToFloat(prior.identity.y)-uintBitsToFloat(result.identity.y))<.12;
		result.color=mix(result.color,prior.color,trust*(same?.78:.55));
	}
}

void trace_tile(uint index) {
	if (index>=work.prefix[4]) return;
	int bucket=0;
	while (index>=work.prefix[bucket+1]) bucket++;
	uint packed=work.tiles_by_gloss[uint(bucket*PAGE)+index-work.prefix[bucket]];
	int linear=int(packed&65535u);
	ivec2 tile=ivec2(linear%params.grid.x,linear/params.grid.x);
	if (any(greaterThanEqual(tile,params.grid.xy))) return;
	int frame=int(params.eye.w);
	uvec2 count=work.gloss_start[PAGE/64];
	uint budget=uint(params.quota.z);
	uint panes=min(count.y,budget-min(count.x,budget/2u));
	// Both kinds of receiver keep validated history between ray visits.
	uint type=bucket==0?1u:0u;
	uint quota=type==1u?panes:budget-panes;
	uint rank=work.gloss_start[tile_group(tile)][type]+((packed>>16u)&127u);
	bool refresh=((rank+uint(frame))*quota)%max(1u,count[type])<quota;
	int slot=linear+PAGE*(frame&1);
	Sample result=Sample(vec4(0.),vec4(0.),vec4(0.),vec4(0.),uvec4(0u),Contact(vec4(0.),vec4(0.),uvec4(0u)));
	ivec2 xy=tile_center(tile);
	vec3 n;
	float rough,depth;
	vec3 p=surface_position(xy,n,rough,depth);
	vec3 geometric=receiver_normal(xy,p,depth,n);
	vec3 from=offset_surface(p,geometric,geometric,.012);
	bool solid=depth>0. && distance(p,params.eye.xyz)<=world.limits.x && open_cell(from);
	if (solid && (packed>>23u)<64u) result.contact=contact_sample(tile,p,from,geometric,packed>>23u);
	bool pane=bucket==0;
	bool gloss=bucket!=3;
	if (pane) {
		vec4 layer=optical_layer(interfaces,xy);
		p=interface_point(xy,layer,geometric);
		rough=layer.r<0.?-.16:-.1;
	} else if (!solid) {
		samples[slot]=result;
		return;
	}
	if (gloss) {
		p=reflection_point(tile,p,geometric);
		from=offset_surface(p,geometric,reflect(normalize(p-params.eye.xyz),geometric),pane?.004:.012);
	}
	if (pane && !open_cell(from)) {
		samples[slot]=result;
		return;
	}
	result.position=vec4(p,max(.001,scene_confidence(from)));
	result.normal=vec4(geometric,gloss?rough:1.);
	vec4 screen=gloss?samples[slot].display:vec4(0.);
	if (gloss && (refresh||screen.a>.001)) {
		vec3 reflected=reflect(normalize(p-params.eye.xyz),geometric);
		Hit hit;
		vec4 traced=screen;
		hit.t=0.;hit.id=0u;hit.flags=0u;
		if (refresh&&screen.a<.85) {
			vec4 offscreen=trace_light(from,reflected,REFLECTION,-1,hit);
			float fill=(1.-screen.a)*offscreen.a;
			float weight=screen.a+fill;
			traced=vec4((screen.rgb*screen.a+offscreen.rgb*fill)/max(.0001,weight),weight);
			if (hit.t<0.&&screen.a>.001) hit.t=0.;
		}
		if (hit.t>=0.) {
			result.color=vec4(traced.rgb,1.)*traced.a;
			result.identity=uvec4(hit.id,floatBitsToUint(hit.t),uint(params.grid.w),(uint(frame)<<16u)|(hit.flags&65535u));
		}
	}
	if (gloss) accumulate_gloss(result);
	samples[slot]=result;
}

// Integrate the reflection footprint on the sparse grid before upsampling.
// Reject other receiver planes, but allow different reflected objects (e.g.
// leaves against the sky) to share a footprint. Read only history fields
// here so neighbouring invocations can write display independently.
void filter_gloss(ivec2 tile) {
	int base=PAGE*(int(params.eye.w)&1);
	int slot=base+tile.y*params.grid.x+tile.x;
	vec4 point=samples[slot].position;
	if (point.w<=0.) return;
	vec4 plane=samples[slot].normal;
	if (plane.w>=.63) return;
	float sigma=mix(.8,1.65,smoothstep(.08,.32,abs(plane.w)));
	float falloff=-.72135/(sigma*sigma);
	float depth=distance(point.xyz,params.eye.xyz);
	float tolerance=.005+.001*depth;
	vec4 total=vec4(0.);
	float weight=0.;
	for (int y=-3;y<=3;y++) for (int x=-3;x<=3;x++) {
		ivec2 q=tile+ivec2(x,y);
		if (any(lessThan(q,ivec2(0))) || any(greaterThanEqual(q,params.grid.xy))) continue;
		int at_index=base+q.y*params.grid.x+q.x;
		vec4 other=samples[at_index].position;
		if (other.w<=0. || samples[at_index].identity.z!=uint(params.grid.w)) continue;
		vec4 surface=samples[at_index].normal;
		if (!same_receiver(plane.w,surface.w)) continue;
		vec3 delta=other.xyz-point.xyz;
		float gap=max(abs(dot(delta,plane.xyz)),abs(dot(delta,surface.xyz)));
		float w=exp2(float(x*x+y*y)*falloff)*other.w;
		w*=smoothstep(.96,.998,dot(surface.xyz,plane.xyz));
		w*=1.-smoothstep(tolerance,2.*tolerance,gap);
		w*=1.-smoothstep(.04,.15,abs(surface.w-plane.w));
		if (samples[slot].identity.z!=0u) {
			float t=uintBitsToFloat(samples[slot].identity.y);
			float delta_t=abs(t-uintBitsToFloat(samples[at_index].identity.y));
			w*=1.-smoothstep(.18,.8+.35*t+abs(plane.w),delta_t);
		}
		total+=samples[at_index].color*w;
		weight+=w;
	}
	vec4 value=total/max(1.,weight);
	if (value.a<.999) {
		vec3 dir=reflect(normalize(point.xyz-params.eye.xyz),plane.xyz);
		vec4 capture=room_sample(offset_surface(point.xyz,plane.xyz,dir,.012),dir,abs(plane.w));
		value+=vec4(capture.rgb,1.)*(capture.a*(1.-value.a));
	}
	samples[slot].display=value;
}

// Each 2x2 footprint shares the probe interpolation only on a common
// plane. All invocations rendezvous before out-of-frame lanes retire.
shared vec4 indirect_quad[16];
shared vec4 point_quad[16];
shared vec3 normal_quad[16];
void resolve(ivec2 xy) {
	ivec2 size=imageSize(signals);
	bool inside=all(lessThan(xy,size));
	ivec2 qxy=min(size-1,xy);
	uint mask=imageLoad(screen_blocks,qxy/16).x;
	vec3 n;
	float depth,rough;
	vec3 p=surface_position(qxy,n,rough,depth);
	float distance_to_eye=distance(p,params.eye.xyz);
	bool solid=inside&&depth>0.&&distance_to_eye<=world.limits.x;
	vec3 geometric=solid?receiver_normal(qxy,p,depth,n):n;
	vec3 start=offset_surface(p,geometric,geometric,.012);
	bool diffuse=solid&&params.quota.x>0&&open_cell(start);
	int quad=(xy.x&7)/2+4*((xy.y&7)/2);
	bool primary=((xy.x|xy.y)&1)==0;
	if (primary) {
		indirect_quad[quad]=diffuse?bounce(p,geometric):vec4(0.);
		point_quad[quad]=vec4(p,diffuse?1.:0.);
		normal_quad[quad]=geometric;
	}
	barrier();
	if (!inside||(mask&5u)==0u) return;
	vec4 layer=optical_layer(interfaces,xy);
	bool pane=params.quota.z>0 && layer.r!=0. && abs(layer.r)<view_z(depth);
	if (!solid && !pane) return;
	bool writer=signal_writer(xy,mask);
	ivec2 address=signal_address(xy,mask);
	if (!writer&&!pane&&imageLoad(signals,xy).y==0u) return;
	vec2 uv=(vec2(xy)+.5)/vec2(size)*vec2(params.grid.xy)-.5;
	ivec2 first=ivec2(floor(uv));
	vec4 sum=vec4(0.);
	float weight=0.,occlusion=0.,coverage=0.;
	vec3 plane=geometric;
	vec3 receiver=p;
	if (pane) {
		receiver=interface_point(xy,layer,plane);
		rough=layer.r<0.?-.16:-.1;
	}
	float range=distance(receiver,params.eye.xyz);
	uvec4 signal=imageLoad(signals,xy);
	int owner=int(signal.y)-2;
	for (int i=0;i<4;i++) {
		ivec2 q=first+ivec2(i&1,i>>1);
		if (any(lessThan(q,ivec2(0))) || any(greaterThanEqual(q,params.grid.xy))) continue;
		Sample tap=samples[q.x+q.y*params.grid.x+PAGE*(int(params.eye.w)&1)];
		vec2 offset=1.-abs(uv-vec2(q));
		if (tap.position.w>0. && same_receiver(tap.normal.w,rough)) {
			vec3 delta=tap.position.xyz-receiver;
			float w=smoothstep(.86,.98,dot(tap.normal.xyz,plane));
			w*=1.-smoothstep(.03,.15,abs(tap.normal.w-rough));
			float gap=max(abs(dot(plane,delta)),abs(dot(tap.normal.xyz,delta)));
			w*=1.-smoothstep(.005,.026+.001*range,gap);
			// Projected footprints stretch along a receding floor.
			float incidence=abs(dot(plane,normalize(params.eye.xyz-receiver)));
			w*=1.-smoothstep(.02,.035+.021*range,max(.08,incidence)*length(delta));
			w*=max(.0,offset.x*offset.y);
			sum+=tap.display*(tap.position.w*w);
			weight+=w;
		}
		Contact c=tap.contact;
		if (solid && c.state.z>0u && c.state.w==uint(owner+2)) {
			float age=float((uint(params.eye.w)-c.state.y)&65535u);
			vec3 separation=c.point.xyz-p;
			float support=max(0.,offset.x*offset.y)*smoothstep(.86,.98,dot(c.plane.xyz,geometric));
			support*=1.-smoothstep(.005,.02+.001*distance_to_eye,abs(dot(geometric,separation)));
			support*=1.-smoothstep(.025,.06+.02*distance_to_eye,length(separation));
			support*=1.-smoothstep(.02+.006*distance_to_eye,.08+.025*distance_to_eye,
				abs(c.point.w-dot(params.eye.xyz-p,params.back_axis.xyz)));
			float confidence=mix(.65,1.,min(1.,float(c.state.z)*.25));
			float lifetime=contact_lifetime();
			occlusion+=(1.-c.plane.w)*support*confidence*(1.-smoothstep(lifetime,lifetime+30.,age));
			coverage+=support;
		}
	}
	vec3 relative=start-world.origin.xyz;
	vec3 margin=min(relative,vec3(EXTENT)-relative);
	float fade=smoothstep(0.,.75,min(margin.x,min(margin.y,margin.z)))*
		(1.-smoothstep(world.limits.x*.76,world.limits.x,distance_to_eye));
	if (diffuse&&writer) {
		vec3 gap=point_quad[quad].xyz-p;
		bool edge=point_quad[quad].w==0.||dot(normal_quad[quad],geometric)<.965||
			abs(dot(gap,geometric))>.006+.0005*distance_to_eye||length(gap)>.044+.009*distance_to_eye;
		vec4 indirect=(!primary&&edge)?bounce(p,geometric):indirect_quad[quad];

		signal.x|=1u;
		imageStore(irradiance,address,vec4(indirect.rgb,indirect.a*fade));
	}
	if (coverage>.005) {
		// Unsupported taps retain the full-resolution raster visibility.
		float contact=1.-occlusion/max(1.,coverage)*fade;
		signal.x|=4u;
		imageStore(contacts,xy,vec4(float(owner+2),contact,0.,0.));
	}
	if (pane) {
		// The grid carries premultiplied radiance. Missing support near a
		// silhouette reduces confidence instead of painting across it.
		if (sum.a>.0001) {
			imageStore(interface_gloss,xy,vec4(sum.rgb/sum.a,sum.a/max(.65,weight)));
			signal.x|=8u;
		}
		imageStore(signals,xy,signal);
		return;
	}
	if (!writer) {imageStore(signals,xy,signal);return;}
	// Screen hits belong to the actual pixel, especially along fine grooves
	// and small fittings. Only off-screen radiance uses the sparse grid.
	vec4 reflection=sum*((1.-smoothstep(.3,.63,rough))/max(.35,weight));
	if (params.quota.z>0 && rough<.57 && params.cache.w!=0 && world.limits.y>.5 && !dirty(p)) {
		vec3 view=world.old_axes[2].w>.5?-params.back_axis.xyz:normalize(p-params.eye.xyz);
		vec3 dir=reflect(view,n);
		vec4 screen=dot(dir,geometric)>0.?screen_hit(offset_surface(p,geometric,dir,.012),dir):vec4(0.);
		float strength=screen.a*(1.-smoothstep(.22,.57,rough));
		reflection=mix(reflection,vec4(screen.rgb,1.),strength);
	}
	if (reflection.a>=.0001) signal.x|=2u;
	imageStore(signals,xy,signal);
	if (reflection.a<.0001) return;
	if ((xy.x&7)==0 && (xy.y&7)==0) atomicAdd(counts[6],1u);
	imageStore(image,address,vec4(reflection.rgb/reflection.a,fade*reflection.a));
}

// The 32x32x6 near field has its own budget within the global counter.
void beam_visibility(ivec2 pixel) {
	vec3 cell=vec3(pixel.x,pixel.y/32,pixel.y%32);
	vec3 p=floor(world.focus.xyz*vec3(4.,2.,4.))+cell-vec3(16.,3.,16.)+.5;
	p*=vec3(.25,.5,.25);
	vec4 result=vec4(1.,1.,1.,0.);
	uint sequence=uint(pixel.x+32*pixel.y)+uint(params.eye.w);
	if (params.quota.w>0 && world.sun.w>0. && open_cell(p) &&
		(sequence%3u)==0u && (edited(p,1)||edited(p,2)||radiance(p).a<.95)) {
		vec3 tr;
		float gap;
		if (raster_visibility(p,world.sun.xyz,16.,-1,gap)<0.&&clip_ray(p,world.sun.xyz,16.,true,true,tr)==1) {
			Hit hit;
			bool blocked=query_scene(p,world.sun.xyz,12.,MEDIUM,3u,hit);
			if (hit.t>=0.) result=vec4(vec3(blocked?0.:1.),1.);
		}
	}
	imageStore(beam,pixel,result);
}

void main() {
	ivec2 xy=ivec2(gl_GlobalInvocationID.xy);
	if (params.grid.z==-3) beam_visibility(xy);
	else if (params.grid.z==-2) fill_shadow();
	else if (params.grid.z<0) {
		int slot=xy.y*256+xy.x;
		vec4 point=probes[slot].point;
		if (point.w!=float(params.grid.w)) return;
		if (dirty(point.xyz)) probes[slot].point.w=0.;
		else if (edited(point.xyz,2)) probes[slot].moments[0].z=1.;
	} else if (params.grid.z==0) plan_probes();
	else if (params.grid.z==10) shoot_probe();
	else if (params.grid.z==1) {
		plan_secondary();
	} else if (params.grid.z==2) secondary_ray();
	else if (params.grid.z==3) publish_probe(int(work.active_job[gl_WorkGroupID.x]));
	else if (params.grid.z==4) {
		update_room(xy);
		classify_tile(xy);
	} else if (params.grid.z==5) {
		plan_tiles();
	} else if (params.grid.z==6) trace_tile(gl_WorkGroupID.x*64u+gl_LocalInvocationIndex);
	else if (params.grid.z==7) filter_gloss(xy);
	else if (params.grid.z==8) resolve(xy);
	else filter_room(xy,int(gl_GlobalInvocationID.z));
}
