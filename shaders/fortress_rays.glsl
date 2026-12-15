#[compute]
#version 460
#extension GL_EXT_ray_query : require
#extension GL_EXT_buffer_reference2 : require
#extension GL_EXT_buffer_reference_uvec2 : require

layout(local_size_x=8,local_size_y=8,local_size_z=1) in;
layout(buffer_reference,std430,buffer_reference_align=4) readonly buffer Vertices { float xyz[]; };
layout(buffer_reference,std430,buffer_reference_align=4) readonly buffer Indices { uint index[]; };
struct ObjectData { uvec4 pointers; uvec4 material; };
struct Sample { vec4 position; vec4 normal; vec4 color; uvec4 identity; };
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
	vec4 changed_min;
	vec4 climate; // cloud height, coverage, exchange phase, active fine bricks
	vec4 air_origin;
	vec4 shadow_keys[16]; // 12 lamp remaps and 4 world-aligned solar cascades
	vec4 swatches[32];
	vec4 missing[12];
	mat4 inverse_clip;
	mat4 clip;
	mat4 previous_clip;
	vec4 edits[64];
} world;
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

layout(set=0,binding=22) uniform sampler2DArray pigment_tail;
layout(set=0,binding=23) uniform sampler2DArray finish_tail;

struct SecondaryRay { vec4 start; vec4 axis; vec4 energy; };
layout(set=0,binding=24,std430) buffer Work {
    uint visibility_count;
    uint bucket_count[4];
    uint prefix[5];
    uint reserved[6];
    vec4 primary[12288];
    SecondaryRay pending[8192];
    uint tiles_by_gloss[4*256*176];
} work;
layout(set=0,binding=25,std430) buffer Dispatch { uvec4 dimensions[2]; };
layout(set=0,binding=26) uniform sampler2D cloud_map;
layout(set=0,binding=27) uniform sampler2D interfaces;
layout(set=0,binding=28,rgba16f) uniform image2D interface_gloss;
layout(set=0,binding=29) uniform sampler2D events;
layout(set=0,binding=30) uniform sampler2D bricks;

layout(push_constant,std430) uniform Params {
	vec4 eye; // camera origin and frame
	vec4 right_axis; vec4 up_axis; vec4 back_axis;
	vec4 projection; // tan half FOV, near & far
	ivec4 grid; // sample width, height, stage, world invalidation stamp
	ivec4 cache; // staging slot, face, published slot, history allowed
	ivec4 quota; // GI, secondary, gloss, contacts
} params;

const uint GI=0u, SECONDARY=1u, REFLECTION=2u, CONTACT=3u, ROOM=4u, MEDIUM=5u, SHADOW=7u;
const float PI=3.14159265;
const int PAGE=256*176;

const ivec3 EXTENT=ivec3(64,3,64);

uint scramble(uint x) {
	x ^= x>>16u; x *= 0x7feb352du;
	x ^= x>>15u; x *= 0x846ca68bu;
	return x^(x>>16u);
}

bool valid(ivec3 c) { return all(greaterThanEqual(c,ivec3(0))) && all(lessThan(c,EXTENT)); }
bool dirty(vec3 p) {
	for (int i=0;i<int(world.changed_min.w);++i)
		if (all(greaterThanEqual(p,world.edits[2*i].xyz)) && all(lessThanEqual(p,world.edits[2*i+1].xyz))) return true;
	return false;
}
ivec2 at(ivec3 c) { return ivec2(c.x,c.z+64*c.y); }
bool missing_geometry(ivec3 c) {
	int line=c.y*16+c.z/4;
	return (int(world.missing[line/4][line%4])&(1<<(c.x/4)))!=0;
}
int opening(ivec3 c) { return int(round(texelFetch(links,at(c),0).r*255.)); }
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
int clip_ray(vec3 p,vec3 dir,float distance,bool solar,out vec3 filter_color) {
	filter_color=vec3(1.);
	vec3 rel=p-world.origin.xyz;
	ivec3 cell=ivec3(floor(rel));
	if (!valid(cell)) return -1;
	int mask=opening(cell);
	if ((mask&64)==0) return -1;
	ivec3 delta=ivec3(sign(dir));
	vec3 dt=1./max(abs(dir),vec3(.00001));
	vec3 t=mix(fract(rel),1.-fract(rel),step(vec3(0.),dir))*dt;
	int panes=0;
	float optical=0.;
	float previous=0.;
	for (int i=0;i<20;i++) {
		if (missing_geometry(cell)) return -1;
		if ((mask&128)!=0 && world.limits.w>.5) {
			ivec2 base=cell.xz&ivec2(~3);
			ivec2 air_min=base+ivec2(world.origin.xz-world.air_origin.xz);
			// Do not skip optical integration in an active air brick.
			if (world.air_origin.w<.5 || any(lessThanEqual(air_min,ivec2(-4))) || any(greaterThanEqual(air_min,ivec2(32)))) {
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
		if (world.air_origin.w>0.) {
			ivec3 q=cell+ivec3(world.origin.xyz-world.air_origin.xyz);
			if (all(greaterThanEqual(q,ivec3(0))) && all(lessThan(q,ivec3(32,7,32)))) {
				float end_at=min(t[axis],distance);
				optical+=(end_at-previous)*extinction(q,p+dir*((end_at+previous)*.5));
			}
		}
		if (t[axis]>=distance) {
			filter_color*=exp(-optical);
			return 1;
		}
		previous=t[axis];
		int side=(axis==0?0:(axis==2?2:4))+int(delta[axis]<0);
		t[axis]+=dt[axis];
		// Only a known exterior cell with an open top can terminate the
		// analytical part of a ray towards the sun.
		if (solar && axis==1 && delta.y>0 && cell.y==EXTENT.y-1 &&
			(mask&16)!=0 && texelFetch(field,at(cell),0).a>0.) {
			filter_color*=exp(-optical);
			return 1;
		}
		cell[axis]+=delta[axis];
		if (!valid(cell)) return -1;
		int next=opening(cell);
		vec4 material=texelFetch(surfaces,at(cell),0);
		if ((mask&(1<<side))==0 || (next&(1<<(side^1)))==0) {
			if ((next&64)==0 && material.a==0.) return -1;
			return 0;
		}
		if (material.a>.25 && material.a<.75) {
			if (++panes>2) return -1;
			int across=material.a>.5?0:2;
			if (axis!=across) return 0;
			float plane=(float(cell[across])+.5-rel[across])/dir[across];
			vec3 point=fract(rel+dir*plane);
			vec2 st=vec2(across==0?point.z:point.x,point.y/.76);
			if (any(lessThan(st,vec2(.1)))||any(greaterThan(st,vec2(.9)))||
				abs(abs(st.x-.5)-.1667)<.019||abs(st.y-.5)<.02) return 0;
			filter_color*=pow(mix(vec3(.82),material.rgb,.3),vec3(1./max(.3,abs(dir[across]))));
		}
		mask=next;
	}
	return -1;
}

int clip_path(vec3 p,vec3 dir,float distance,out vec3 filter_color) {
	return clip_ray(p,dir,distance,false,filter_color);
}

struct Hit {
	float t; vec3 n; vec3 base; uint id; uint flags;
	float metal; float rough; float emission;
};
vec3 vertex(Vertices data,uint i) {
	uint j=i*3u;
	return vec3(data.xyz[j],data.xyz[j+1u],data.xyz[j+2u]);
}

const uint PAINTED=32u,FINISH=256u,UNIFORM_FINISH=2048u,STONE=4096u;

// The same periodic low-frequency pages as rasterization, shared by
// every BLAS. A widening reflection cone increases the sampling footprint.
vec4 recipe(uint id,vec2 uv,float cone) {
	float frequency=id>=11u?1.6:.92;
	vec3 coord=vec3(fract(uv*frequency),float(id));
	float lod=clamp(log2(max(1.,cone*frequency*128.)),0.,7.);
	vec3 base=textureLod(pigment_tail,coord,lod).rgb;
	vec2 finish=textureLod(finish_tail,coord,lod).rg;
	return vec4(base*finish.g,finish.r);
}

// Decode exactly the three continuous brush IDs and interpolation
// weights written by the voxel generator for each corner. The top and
// side may carry different rock, soil, grass and DF material channels.
void voxel_material(ObjectData row,uint primitive,vec2 bary,vec3 p,float cone,inout Hit hit) {
	Indices data=Indices(row.pointers.zw);
	vec3 mix_corner=vec3(1.-bary.x-bary.y,bary);
	float top=smoothstep(.36,.94,abs(hit.n.y));
	vec3 base=vec3(0.);
	vec2 finish=vec2(0.);
	for (uint v=0u;v<3u;v++) {
		uint offset=row.material.w+4u*data.index[primitive*3u+v];
		uint factors=uint(uintBitsToFloat(data.index[offset+3u]));
		vec2 other=vec2(factors&255u,(factors>>8u)&255u)/256.;
		vec3 weights=mix_corner[v]*vec3(1.-other.x-other.y,other);
		for (uint k=0u;k<3u;k++) {
			if (weights[k]<=0.) continue;
			uint key=uint(uintBitsToFloat(data.index[offset+k]));
			uint cap=key&31u, side=(key>>5u)&31u;
			vec4 a=world.swatches[cap],b=world.swatches[side];
			vec2 wall=vec2(abs(hit.n.x)>abs(hit.n.z)?p.z:p.x,-p.y);
			if (side<11u) wall.x*=abs(hit.n.x)>abs(hit.n.z)?sign(hit.n.x):-sign(hit.n.z);
			vec4 surface=mix(recipe(side,wall,cone),recipe(cap,p.xz,cone),top);
			vec3 rgb=surface.rgb;
			vec2 ar=vec2(uint(a.w)>>8u,uint(a.w)&255u)/255.;
			vec2 br=vec2(uint(b.w)>>8u,uint(b.w)&255u)/255.;
			vec2 mr=mix(br,ar,top);
			mr.y=surface.a;
			if ((key&(1u<<23u))!=0u) {
				uint id=((key>>10u)&255u)|(((key>>19u)&15u)<<8u);
				vec4 pigment=texelFetch(palette,ivec2(id&63u,id>>6u),0);
				int family=int(round(pigment.a*255.));
				bool cover=(cap>=2u && cap<=5u) || (cap==1u && (side==0u || side==9u));
				float weight=cover?1.-top:1.;
				float rough=family==1?.61:(family==2?.32:(family==10?.24:(family==11?.36:.76)));
				float metal=family==2?.81:(family==8?.24:0.);
				rgb=mix(rgb,pow(pigment.rgb,vec3(2.2))*clamp(dot(rgb,vec3(.21,.72,.07))*3.+.51,.57,1.52),weight);
				mr=mix(mr,vec2(metal,rough),weight);
			}
			base+=rgb*weights[k];
			finish+=mr*weights[k];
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
	if (row.material.w==0u) return;
	Indices data=Indices(row.pointers.zw);
	if ((hit.flags&1u)!=0u) {
		voxel_material(row,primitive,bary,p,cone,hit);
	} else if ((hit.flags&PAINTED)!=0u) {
		vec4 paint=unpackUnorm4x8(data.index[row.material.w+data.index[primitive*3u]]);
		bool primary=paint.a<.1 || (hit.flags&UNIFORM_FINISH)!=0u;
		if (primary && (hit.flags&FINISH)!=0u) {
			hit.base=tint.rgb*pow(.35+paint.r,2.2);
		} else {
			vec3 rgb=primary && (hit.flags&STONE)!=0u?vec3(.18+.66*paint.r):paint.rgb;
			hit.base=pow(rgb,vec3(2.2));
			hit.metal=paint.a>.5 && paint.a<.7?.68:0.;
			hit.rough=hit.metal>0.?.38:(paint.a<.3?.62:.79);
			if (abs(paint.a-.9)<.01) hit.emission=paint.g>paint.r?1.25:2.6;
		}
		if (primary) {
			float wear=float((hit.flags>>19u)&3u)/3.;
			float polish=float((hit.flags>>16u)&7u)/7.;
			hit.rough=clamp(hit.rough+.08*wear-.12*polish,.1,.98);
			hit.base*=1.-.16*wear;
		}
		hit.base*=tint.a*2.;
	} else {
		hit.base=unpackUnorm4x8(data.index[row.material.w+primitive]).rgb;
	}
}

bool query_scene(vec3 p,vec3 dir,float limit,uint category,uint mask,out Hit hit) {
	hit=Hit(limit,vec3(0.),vec3(0.),0u,0u,0.,.7,0.);
	// All primary, visibility, shadow, capture and contact launches acquire
	// their own ticket. Exhaustion is unresolved, never a bright miss.
	uint budget=category<=CONTACT?uint(params.quota[category]):(category==ROOM?4096u:category==MEDIUM?6144u:2048u);
	if (atomicAdd(requests[category],1u)>=budget || atomicAdd(requests[6],1u)>=65536u) {
		hit.t=-1.;
		return false;
	}
	if (category!=MEDIUM) atomicAdd(counts[category],1u);
	rayQueryEXT q;
	uint flags=gl_RayFlagsNoneEXT;
	bool occlusion=category==SECONDARY;
	if (occlusion) flags|=gl_RayFlagsTerminateOnFirstHitEXT;
	rayQueryInitializeEXT(q,scene,flags,mask,p,.006,dir,limit);
	while (rayQueryProceedEXT(q)) {
		if (rayQueryGetIntersectionTypeEXT(q,false)!=gl_RayQueryCandidateIntersectionTriangleEXT) continue;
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
	if (hit.emission>2.) {
		// Use the actual wick origin to match the lamp and flame phase.
		float phase=dot(rayQueryGetIntersectionObjectToWorldEXT(q,true)[3].xz,vec2(3.1,5.7));
		hit.emission*=1.+.047*sin(world.daylight.w*8.3+phase)+.029*sin(world.daylight.w*13.7-phase);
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
	depths[page*64+lane]=blocker.t;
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

float static_visibility(vec3 p,vec3 L,float reach,int source,out float gap) {
	gap=reach;
	if (world.limits.w<.5) return -1.;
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
	float cached=static_visibility(p,L,reach,source,gap);
	if (cached==0. || (cached>0. && world.limits.z<.5)) return cached;
	Hit blocker;
	// A request without a resident page uses one exact query. With a
	// valid static page only hinges and skinning remain to be tested.
	if (query_scene(p,L,reach,category,cached<0.?3u:2u,blocker)) {
		gap=blocker.t;
		return 0.;
	}
	return blocker.t<0.?max(0.,cached):(cached<0.?1.:cached);
}

vec3 strongest(vec3 p,vec3 n,float sky,uint rotation,out vec3 direction,out float distance,out int source) {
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
		float scale=color.w*max(0.,dot(d/len,n))*pow(1.-len/lamp.w,2.)/(1.+8.*len*len);
		// Rotate comparable lights over the receiver while preserving
		// their actual radiometry. GI uses the unperturbed ranking.
		float rank=scale;
		if (rotation!=0u) rank*=.7+.6*float(scramble(rotation+uint(i))&255u)/255.;
		if (rank>best) {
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
	bool found=query_scene(p,dir,8.,category,7u,hit);
	if (hit.t<0.) return vec4(0.);
	vec3 tint;
	int path=clip_path(p,dir,max(.0,hit.t-.13),tint);
	if (path<0 && found) return vec4(0.);
	if (!found) {
		vec4 sky=radiance(p);
		if (dir.y>.0 && sky.a>.96 && clip_ray(p,dir,8.,true,tint)==1) {
			vec2 q=fract((p.xz+dir.xz*((world.climate.x-p.y)/max(.08,dir.y)))/1024.);
			float tau=world.climate.y>.001?textureLod(cloud_map,q,0.).r:0.;
			vec3 clear=mix(vec3(.5,.63,.83),vec3(.09,.24,.57),dir.y);
			return vec4(tint*mix(world.daylight.rgb*.68,clear,exp(-tau/max(.16,dir.y)))*(.024+.7*world.sun.w),1.);
		}
		return vec4(0.);
	}
	if (path==0) return vec4(0.,0.,0.,1.);
	vec3 point=p+dir*hit.t;
	vec3 sample_at=point+hit.n*.095;
	vec4 indirect=radiance(sample_at);
	vec3 direct=vec3(0.);
	{
		vec3 L;
		float reach;
		int source;
		vec3 start=point+hit.n*.018;
		direct=strongest(start,hit.n,indirect.a,0u,L,reach,source);
		if (max(direct.x,max(direct.y,direct.z))>.001 && reach>.01) {
			vec3 trans;
			float gap;
			if (clip_ray(start,L,reach,source<0,trans)!=1) direct=vec3(0.);
			else if (sample_index>=0 && params.quota.y>0) {
                uint slot=atomicAdd(work.visibility_count,1u);
                if (slot<uint(params.quota.y)) {
                    vec3 factor=hit.base*(1.-hit.metal)/PI;
                    work.pending[slot]=SecondaryRay(vec4(start,float(sample_index)),vec4(L,reach),
                        vec4(factor*direct*tint*trans,float(source)));
                    direct=vec3(0.);
                } else direct*=trans*max(0.,static_visibility(start,L,reach,source,gap));
            }
			else if (params.quota.w>0) {
				float covered=static_visibility(start,L,reach,source,gap);
				// Gloss and room rays may reuse visibility, but never
				// spend a second query outside the secondary budget.
				direct*=trans*max(0.,covered);
			} else direct*=trans;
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
	vec3 color=hit.base*(incoming*((1.-hit.metal)/PI)+hit.emission);
	if (category!=GI) {
		vec3 f0=mix(vec3(.04),hit.base,hit.metal);
		float grazing=pow(1.-max(0.,dot(hit.n,-dir)),5.);
		color+=incoming*mix(f0,vec3(1.),grazing)*(.34-.26*hit.rough);
	}
	return vec4(min(color,vec3(3.))*tint,1.);
}

int probe_slot(ivec3 c,int layer) {
	return layer*16384+(c.x&31)+32*(c.z&31)+1024*(c.y&15);
}
int direction_bin(vec3 d) {
	vec3 a=abs(d);
	int axis=a.x>a.y?(a.x>a.z?0:2):(a.y>a.z?1:2);
	return axis*2+int(d[axis]<0.);
}

void update_probe(int job) {
	proposals[job].point=vec4(0.);
	int rays=params.quota.x/256;
	if (rays==0) return;
	int frame=int(params.eye.w);
	int layer=job<128?0:(job<192?1:(job<224?2:3));
	float pitch=layer==0?.5:(layer==1?2.:(layer==2?8.:.25));
	int slot;
	vec3 p;
	if (layer==3) {
		int request=job-224;
		vec4 anchor=world.special[request];
		if (anchor.w<=0.) return;
		p=anchor.xyz;
		slot=49152+int(anchor.w)-1;
	} else {
		int radius=layer==0?16:(layer==1?6:2);
		int height=layer==0?4:1;
		int side=radius*2;
		int ordinal=job-(layer==0?0:(layer==1?128:192));
		int stride=layer==0?128:(layer==1?64:32);
		int volume=side*side*height;
		if (ordinal>=volume) return;
		int number=((frame*stride+ordinal)*157)%volume;
		ivec3 c=ivec3(floor(world.focus.xyz/pitch));
		c+=ivec3(number%side-radius,number/(side*side)-height/2,(number/side)%side-radius);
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
	vec4 prior=probes[slot].point;
	bool keep=prior.w==float(params.grid.w) && distance(prior.xyz,p)<.01;
	if (keep) {
		float error=0.;
		for (int i=0;i<6;i++) error=max(error,probes[slot].moments[i].z);
		int age=(frame-int(probes[slot].moments[0].w))&65535;
		int interval=layer==3?6:(layer==0?64:96);
		if (error<.016 && age<interval) return;
	}
	float spin=float(scramble(uint(slot)+uint(frame)*48271u)&65535u)*(.0000958738);
	for (int i=0;i<rays;i++) {
		float h=2.*(float(i)+.5)/float(rays)-1.;
		float phi=spin+float(i)*2.399963;
		vec3 dir=vec3(sqrt(1.-h*h)*vec2(cos(phi),sin(phi)),h).xzy;
		Hit hit;
		int sample_index=job*rays+i;
		vec4 value=trace_light(p,dir,GI,sample_index,hit);
		work.primary[sample_index]=vec4(value.rgb,value.a>0.?hit.t:-1.);
	}
	proposals[job].point=vec4(p,float(slot+1));
}

void secondary_ray(uint index) {
	if (index>=min(work.visibility_count,uint(params.quota.y))) return;
	SecondaryRay item=work.pending[index];
	float gap;
	float visible=visibility(item.start.xyz,item.axis.xyz,item.axis.w,int(item.energy.w),SECONDARY,gap);
	int target=int(item.start.w);
	work.primary[target].rgb=min(vec3(3.),work.primary[target].rgb+visible*item.energy.rgb);
}

void publish_probe(int job) {
	int slot=int(proposals[job].point.w)-1;
	if (slot<0) return;
	vec3 p=proposals[job].point.xyz;
	int rays=params.quota.x/256;
	int frame=int(params.eye.w);
	vec4 prior=probes[slot].point;
	bool keep=prior.w==float(params.grid.w)&&distance(prior.xyz,p)<.01;
	vec4 weights[6];
	vec2 moments[6];
	for (int i=0;i<6;i++) { weights[i]=vec4(0.); moments[i]=vec2(0.); }
	float spin=float(scramble(uint(slot)+uint(frame)*48271u)&65535u)*(.0000958738);
	for (int i=0;i<rays;i++) {
		float h=2.*(float(i)+.5)/float(rays)-1.;
		float phi=spin+float(i)*2.399963;
		vec3 dir=vec3(sqrt(1.-h*h)*vec2(cos(phi),sin(phi)),h).xzy;
		vec4 value=work.primary[job*rays+i];
		if (value.w<0.) continue;
		int bin=direction_bin(dir);
		weights[bin]+=vec4(value.rgb,1.);
		moments[bin]+=vec2(value.w,value.w*value.w);
	}
	for (int i=0;i<6;i++) {
		float count=weights[i].w;
		vec4 energy=vec4(PI*weights[i].rgb/max(1.,count),float(count>0.));
		vec4 moment=vec4(moments[i]/max(1.,count),0.,0.);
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
		moment.w=float(frame);
		proposals[job].energy[i]=energy;
		proposals[job].moments[i]=moment;
	}
	probes[slot]=proposals[job];
	probes[slot].point.w=float(params.grid.w);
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
	int side=direction_bin(dir);
	vec2 moments=probes[slot].moments[side].xy;
	float variance=max(.0001,moments.y-moments.x*moments.x);
	float error=max(0.,distance-moments.x-.055);
	float confidence=variance/(variance+error*error);
	vec4 light=probes[slot].energy[side];
	float weight=pow(confidence,3.)*(1.-distance/radius)*smoothstep(-.2,.6,facing)*light.w;
	if (weight<.015) return vec4(0.);
	vec3 filter_color;
	if (clip_path(position.xyz,dir,max(.0,distance-.09),filter_color)!=1) return vec4(0.);
	return vec4(light.rgb*filter_color,1.)*weight;
}

vec4 bounce(vec3 point,vec3 n) {
	vec4 total=vec4(0.);
	for (int layer=0;layer<3;layer++) {
		float pitch=layer==0?.5:(layer==1?2.:8.);
		ivec3 c=ivec3(floor((point+n*.12)/pitch));
		total+=probe_sample(probe_slot(c,layer),point,n,1.48*pitch);
		if (total.w>.22) break;
	}
	for (int i=0;i<int(world.focus.w);i++) {
		vec4 anchor=world.special[i];
		if (distance(point,anchor.xyz)<.84) total+=probe_sample(49152+int(anchor.w)-1,point,n,.84);
	}
	return vec4(total.rgb/max(.001,total.a),smoothstep(.015,.36,total.a));
}

vec3 face_vector(int face,vec2 uv) {
	if (face<2) return vec3(face==0?1.:-1.,uv);
	if (face<4) return vec3(uv.x,face==2?1.:-1.,uv.y);
	return vec3(uv,face==4?1.:-1.);
}
void update_room(ivec2 xy) {
	if (all(equal(xy,ivec2(0)))) {
		imageStore(room,ivec2(0,864),vec4(world.capture.xyz,float(params.cache.z+1)));
		imageStore(room,ivec2(1,864),vec4(world.capture.w>0.?vec3(5.,1.2,5.):vec3(8.),1.));
	}
	if (params.cache.y<0 || any(greaterThanEqual(xy,ivec2(64)))) return;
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
	for (int y=-2;y<=2;y++) for (int x=-2;x<=2;x++) {
		vec2 uv=(vec2(xy)+.5+vec2(x,y)*1.35)/16.-1.;
		vec3 dir=face_vector(face,uv);
		vec4 color=imageLoad(room,room_texel(dir,params.cache.x,false));
		total+=vec4(color.rgb*color.a,color.a)/(1.+float(x*x+y*y));
	}
	vec4 filtered=vec4(total.rgb/max(.001,total.a),min(1.,total.a));
	imageStore(room,ivec2(face*64,params.cache.x*96+64)+xy,filtered);
}

vec4 room_sample(vec3 p,vec3 dir,float roughness) {
	if (params.cache.z<0) return vec4(0.);
	vec3 offset=p-world.capture.xyz;
	vec3 extent=world.capture.w>0.?vec3(5.,1.2,5.):vec3(8.);
	if (any(greaterThanEqual(abs(offset),extent))) return vec4(0.);
	vec3 path=(extent-offset*sign(dir))/max(abs(dir),vec3(.00001));
	vec3 projected=offset+dir*min(path.x,min(path.y,path.z));
	vec3 tint;
	float length_to_cell=length(offset);
	if (length_to_cell>.01 && clip_path(world.capture.xyz,offset/length_to_cell,length_to_cell,tint)!=1) return vec4(0.);
	vec4 sharp=imageLoad(room,room_texel(projected,params.cache.z,false));
	vec4 wide=imageLoad(room,room_texel(projected,params.cache.z,true));
	return mix(sharp,wide,smoothstep(.1,.45,roughness));
}

vec3 reconstruct(vec2 uv,float d) {
	vec4 q=world.inverse_clip*vec4(uv*2.-1.,d,1.);
	return q.xyz/q.w;
}

float view_z(float d) {
	return world.old_axes[2].w>.5 ? mix(params.projection.w,params.projection.z,d) :
		params.projection.z*params.projection.w/mix(params.projection.z,params.projection.w,d);
}

// Trace this frame's depth ranges, then require a matching reprojected
// unfogged colour. A depth crossing alone is not a screen hit.
vec4 screen_hit(vec3 p,vec3 dir,out float travel) {
	travel=0.;
	if (world.limits.y<.5 || params.cache.w==0) return vec4(0.);
	ivec2 size=imageSize(image);
	float t=.035,prev=0.;
	int level=1;
	for (int i=0;i<38 && t<8.;++i) {
		vec3 q=p+dir*t;
		vec4 projected=world.clip*vec4(q,1.);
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
		vec4 old=world.previous_clip*vec4(world_hit,1.);
		vec2 prior=old.xy/old.w*.5+.5;
		if (old.w<=0.||any(lessThan(prior,vec2(0.)))||any(greaterThanEqual(prior,vec2(1.)))) break;
		ivec2 at=ivec2(prior*vec2(size));
		vec4 hdr=texelFetch(clear_hdr,at,0);
		float expected=dot(world.old_eye.xyz-world_hit,world.old_axes[2].xyz);
		if (hdr.a<=0.||abs(hdr.a-expected)>.025+.003*expected||length(texelFetch(motion,at,0).xy)>.065) break;
		vec3 trans;
		if (clip_path(p,dir,max(.0,t-.05),trans)!=1) break;
		travel=t;
		vec2 border=min(uv,1.-uv);
		return vec4(hdr.rgb*trans,smoothstep(.003,.06,min(border.x,border.y)));
	}
	return vec4(0.);
}

vec3 surface_position(ivec2 xy,out vec3 n,out float rough,out float depth) {
	vec4 encoded=texelFetch(normal_roughness,xy,0);
	rough=clamp(min(encoded.w,1.-encoded.w)*(127./63.),0.,1.);
	mat3 basis=mat3(params.right_axis.xyz,params.up_axis.xyz,params.back_axis.xyz);
	n=normalize(basis*(encoded.xyz*2.-1.));
	float d=texelFetch(depth_buffer,xy,0).r;
	depth=d;
	return reconstruct((vec2(xy)+.5)/vec2(imageSize(image)),d);
}

void classify_tile(ivec2 tile) {
	if (any(greaterThanEqual(tile,params.grid.xy))) return;
	int key=tile.y*params.grid.x+tile.x;
	int slot=key+PAGE*(int(params.eye.w)&1);
	samples[slot].position=vec4(0.);
	if (params.quota.z==0&&params.quota.w==0) return;
	ivec2 xy=ivec2((vec2(tile)+.5)*vec2(imageSize(image))/vec2(params.grid.xy));
	float depth=texelFetch(depth_buffer,xy,0).r;
	float front=texelFetch(interfaces,xy,0).r;
	if (depth<=0. && front==0.) return;
	float encoded=texelFetch(normal_roughness,xy,0).a;
	float rough=min(encoded,1.-encoded)*127./63.;
	uint bucket=front!=0.?0u:(rough<.23?1u:(rough<.58?2u:3u));
	uint at_index=atomicAdd(work.bucket_count[bucket],1u);
	work.tiles_by_gloss[bucket*uint(PAGE)+at_index]=uint(key);
}

void plan_tiles() {
	uint total=0u;
	work.prefix[0]=0u;
	for (int i=0;i<4;++i) {
		total+=work.bucket_count[i];
		work.prefix[i+1]=total;
	}
	dimensions[1]=uvec4((total+63u)/64u,1u,1u,0u);
}

void trace_tile(uint index) {
	if (index>=work.prefix[4]) return;
	int bucket=0;
	while (index>=work.prefix[bucket+1]) bucket++;
	int packed=int(work.tiles_by_gloss[uint(bucket*PAGE)+index-work.prefix[bucket]]);
	ivec2 tile=ivec2(packed%params.grid.x,packed/params.grid.x);
	if (any(greaterThanEqual(tile,params.grid.xy))) return;
	int linear=tile.y*params.grid.x+tile.x;
	int frame=int(params.eye.w);
	int slot=linear+PAGE*(frame&1);
	Sample result=Sample(vec4(0.),vec4(0.),vec4(0.),uvec4(0u));
	ivec2 size=imageSize(image);
	vec2 tile_size=vec2(size)/vec2(params.grid.xy);
	uint seed=scramble(uint(linear)+uint(frame)*65537u);
	vec2 jitter=vec2(seed&255u,(seed>>8u)&255u)/256.;
	ivec2 xy=clamp(ivec2((vec2(tile)+.25+jitter*.5)*tile_size),ivec2(0),size-1);
	// Give thin glossy features priority without assigning an entire queue
	// to one reflective object. Every tile can issue at most one gloss ray.
	ivec2 alt=clamp(ivec2((vec2(tile)+1.-jitter)*tile_size),ivec2(0),size-1);
	float a=texelFetch(normal_roughness,xy,0).a;
	float b=texelFetch(normal_roughness,alt,0).a;
	if (min(b,1.-b)+.08<min(a,1.-a) && texelFetch(depth_buffer,alt,0).r>0.) xy=alt;
	vec3 n;
	float rough,depth;
	vec3 p=surface_position(xy,n,rough,depth);
	vec3 from=p+n*.025;
	if (bucket==0 && params.quota.z>0) {
		ivec2 receiver=ivec2((vec2(tile)+.5)*tile_size);
		vec4 plane=texelFetch(interfaces,receiver,0);
		vec3 axis=-params.back_axis.xyz;
		vec3 ray=normalize(reconstruct((vec2(receiver)+.5)/vec2(size),.5)-params.eye.xyz);
		vec3 point=params.eye.xyz+ray*abs(plane.x)/max(.001,dot(axis,ray));
		vec3 normal=plane.yzw;
		ivec3 cell=ivec3(floor(point-world.origin.xyz));
		if (plane.x<0.&&valid(cell)) normal=texelFetch(surfaces,at(cell),0).a>.5?vec3(1,0,0):vec3(0,0,1);
		vec3 dir=reflect(ray,normal);
		vec3 origin=point+.026*dir;
		if (open_cell(origin) && (depth<=0.||abs(plane.r)<dot(p-params.eye.xyz,axis))) {
			Hit hit;
			vec4 spec=trace_light(origin,dir,REFLECTION,-1,hit);
			if (spec.a<=0.) spec=room_sample(origin,dir,.15);
			ivec2 lo=ivec2(ceil(vec2(tile)*tile_size-.5)),hi=ivec2(ceil(vec2(tile+1)*tile_size-.5));
			for (int y=lo.y;y<hi.y;++y) for (int x=lo.x;x<hi.x;++x) {
				ivec2 pixel=ivec2(x,y);
				float z=texelFetch(interfaces,pixel,0).r;
				if (abs(z-plane.r)<.04 && z*plane.r>0.) imageStore(interface_gloss,pixel,spec);
			}
		}
	}
	if (depth<=0. || distance(p,params.eye.xyz)>world.limits.x || !open_cell(from)) {
		samples[slot]=result;
		return;
	}
	result.position=vec4(p,1.);
	result.normal=vec4(n,rough);
	vec3 view=world.old_axes[2].w>.5?-params.back_axis.xyz:normalize(p-params.eye.xyz);
	vec4 ambient=radiance(from);
	vec3 reflected=reflect(view,n);
	if (rough<.63 && params.quota.z>0 && bucket!=0) {
		float travel;
		vec4 screen=screen_hit(from,reflected,travel);
		vec4 value=vec4(0.);
		if (screen.a<.999) {
			Hit hit;
			vec4 traced=trace_light(from,reflected,REFLECTION,-1,hit);
			vec4 fallback=room_sample(from,reflected,rough);
			float b=traced.a*(1.-smoothstep(.3,.65,rough));
			value=mix(fallback,vec4(traced.rgb,1.),b);
			result.identity.xy=uvec2(hit.id,floatBitsToUint(max(0.,hit.t)));
			result.identity.w=hit.flags;
		} else result.identity.y=floatBitsToUint(travel);
		result.color=mix(value,vec4(screen.rgb,1.),screen.a);
	}
	int cells=params.grid.x*params.grid.y;
	if ((linear*157+frame*109)%cells<params.quota.w) {
		vec3 L;
		float reach;
		int source;
		vec3 power=strongest(from,n,ambient.a,seed,L,reach,source);
		if (max(power.r,max(power.g,power.b))>.003 && reach>.018) {
			float gap;
			vec3 trans;
			if (clip_ray(from,L,reach,source<0,trans)==1) {
				float occlusion=1.-visibility(from,L,reach,source,CONTACT,gap);
				result.position.w=1.-.82*occlusion*(1.-smoothstep(.06,.6,gap));
				result.identity.w|=uint(source+2)<<24;
			}
		}
	}
	result.identity.z=uint(params.grid.w);
	if (params.cache.w!=0 && !dirty(p)) {
		vec4 other=world.previous_clip*vec4(p,1.);
		vec2 uv=other.xy/other.w*.5+.5;
		bool rigid=length(texelFetch(motion,clamp(ivec2(uv*vec2(size)),ivec2(0),size-1),0).xy)<.05;
		ivec2 q=ivec2(floor(uv*vec2(params.grid.xy)));
		if (rigid && (result.identity.w&16u)==0u && other.w>.001 && all(greaterThanEqual(q,ivec2(0))) && all(lessThan(q,params.grid.xy))) {
			Sample prior=samples[q.x+q.y*params.grid.x+PAGE*(1-(frame&1))];
			float dt=abs(uintBitsToFloat(prior.identity.y)-uintBitsToFloat(result.identity.y));
			if (prior.identity.z==uint(params.grid.w) && prior.identity.x==result.identity.x && dt<.12 &&
				distance(prior.position.xyz,p)<.075 && dot(n,prior.normal.xyz)>.94 && abs(prior.normal.a-rough)<.07) {
				result.color+=clamp(prior.color-result.color,vec4(-.055),vec4(.055))*.54;
			}
		}
	}
	samples[slot]=result;
}

void resolve(ivec2 xy) {
	ivec2 size=imageSize(image);
	if (any(greaterThanEqual(xy,size))) return;
	vec3 n;
	float depth,rough;
	vec3 p=surface_position(xy,n,rough,depth);
	float distance_to_eye=distance(p,params.eye.xyz);
	if (depth<=0. || distance_to_eye>world.limits.x) return;
	vec2 uv=(vec2(xy)+.5)/vec2(size)*vec2(params.grid.xy)-.5;
	ivec2 first=ivec2(floor(uv));
	vec4 sum=vec4(0.);
	float weight=0.,contact=1.,owner=0.;
	for (int i=0;i<4;i++) {
		ivec2 q=clamp(first+ivec2(i&1,i>>1),ivec2(0),params.grid.xy-1);
		Sample tap=samples[q.x+q.y*params.grid.x+PAGE*(int(params.eye.w)&1)];
		if (tap.position.w==0.) continue;
		vec3 delta=tap.position.xyz-p;
		float w=smoothstep(.72,.98,dot(tap.normal.xyz,n));
		w*=1.-smoothstep(.03,.17,abs(tap.normal.w-rough));
		w*=1.-smoothstep(.005,.026+.001*distance_to_eye,abs(dot(n,delta)));
		w*=1.-smoothstep(.02,.035+.021*distance_to_eye,length(delta));
		vec2 offset=1.-abs(uv-vec2(q));
		w*=max(.0,offset.x*offset.y);
		sum+=tap.color*w;
		float contribution=1.-(1.-tap.position.w)*smoothstep(.015,.35,w);
		if (contribution<contact) {
			contact=contribution;
			owner=float(tap.identity.w>>24);
		}
		weight+=w;
	}
	float fade=1.-smoothstep(world.limits.x*.76,world.limits.x,distance_to_eye);
	if (params.quota.x>0 && open_cell(p+n*.025)) {
		vec4 indirect=bounce(p,n);

		imageStore(irradiance,xy,vec4(indirect.rgb,indirect.a*fade));
	}
	if (weight<.005) return;
	imageStore(contacts,xy,vec4(owner,contact,0.,0.));
	sum/=weight;
	if ((xy.x&7)==0 && (xy.y&7)==0) atomicAdd(counts[6],1u);
	imageStore(image,xy,vec4(sum.rgb,sum.a*fade*min(1.,weight/.35)));
}

// The 32x32x6 near field has its own budget within the global counter.
void beam_visibility(ivec2 pixel) {
	vec3 cell=vec3(pixel.x,pixel.y/32,pixel.y%32);
	vec3 p=floor(world.focus.xyz*vec3(4.,2.,4.))+cell-vec3(16.,3.,16.)+.5;
	p*=vec3(.25,.5,.25);
	vec4 result=vec4(1.,1.,1.,0.);
	if (params.quota.w>0 && world.sun.w>0. && open_cell(p)) {
		vec3 tr;
		if (clip_ray(p,world.sun.xyz,16.,true,tr)==1) {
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
		if (dirty(probes[slot].point.xyz)) probes[slot].point.w=0.;
	} else if (params.grid.z==0) update_probe(xy.y*16+xy.x);
	else if (params.grid.z==1) {
		if (xy==ivec2(0)) dimensions[0]=uvec4((min(work.visibility_count,uint(params.quota.y))+63u)/64u,1u,1u,0u);
	} else if (params.grid.z==2) secondary_ray(gl_WorkGroupID.x*64u+gl_LocalInvocationIndex);
	else if (params.grid.z==3) publish_probe(xy.y*16+xy.x);
	else if (params.grid.z==4) {
		update_room(xy);
		classify_tile(xy);
	} else if (params.grid.z==5) {
		if (xy==ivec2(0)) plan_tiles();
	} else if (params.grid.z==6) trace_tile(gl_WorkGroupID.x*64u+gl_LocalInvocationIndex);
	else if (params.grid.z==7) resolve(xy);
	else filter_room(xy,int(gl_GlobalInvocationID.z));
}
