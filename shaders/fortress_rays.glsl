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
	vec4 changed_max;
	vec4 air_origin;
	vec4 shadow_keys[28]; // 24 lamp remaps and 4 world-aligned solar cascades
	vec4 swatches[32];
	vec4 missing[12];
} world;
layout(set=0,binding=9,std430) buffer Stats { uint counts[8]; };
layout(set=0,binding=10,std430) buffer Samples { Sample samples[]; };
layout(set=0,binding=11,std430) buffer Irradiance { Probe probes[65536]; Probe proposals[256]; };
layout(set=0,binding=12,rgba32f) uniform image2D room;
layout(set=0,binding=13) uniform sampler2D air;
layout(set=0,binding=14) uniform sampler2D motion;
const int SHADOW_TILES=148*256;
layout(set=0,binding=15,std430) buffer Shadows {
	uvec4 tiles[SHADOW_TILES]; // built stamp, requested stamp, demand, age
	float depths[];
};

layout(set=0,binding=16) uniform sampler2D palette;

layout(push_constant,std430) uniform Params {
	vec4 eye; // camera origin and frame
	vec4 right_axis; vec4 up_axis; vec4 back_axis;
	vec4 projection; // tan half FOV, near & far
	ivec4 grid; // sample width, height, stage, world invalidation stamp
	ivec4 cache; // staging slot, face, published slot, history allowed
	ivec4 quota; // GI, secondary, gloss, contacts
} params;

const uint GI=0u, SECONDARY=1u, REFLECTION=2u, CONTACT=3u, ROOM=4u, SHADOW=7u;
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
	return world.changed_min.w>0. && all(greaterThanEqual(p,world.changed_min.xyz)) && all(lessThanEqual(p,world.changed_max.xyz));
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
				vec4 density=texelFetch(air,ivec2(q.x,q.z+32*q.y),0);
				optical+=(min(t[axis],distance)-previous)*(density.g+density.a);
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
			filter_color*=mix(vec3(.82),material.rgb,.3);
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

const uint PAINTED=32u,TEXTURED=64u,FINISH=256u,ACCESSORY=512u,FITTINGS=1024u,UNIFORM_FINISH=2048u,STONE=4096u;

vec2 vertex_uv(Indices data,uint base,uint index) {
	uint at=base+index*2u;
	return uintBitsToFloat(uvec2(data.index[at],data.index[at+1u]));
}

vec4 material_map(ObjectData row,uint primitive,vec2 bary,bool mra) {
	Indices data=Indices(row.pointers.zw);
	uint at=row.material.w;
	uvec2 color_size=uvec2(data.index[at],data.index[at+1u]);
	uvec2 material_size=uvec2(data.index[at+2u],data.index[at+3u]);
	uint color=at+4u;
	uint material=color+color_size.x*color_size.y;
	uint start=material+material_size.x*material_size.y;
	uint first=primitive*3u;
	vec2 uv=vertex_uv(data,start,data.index[first])*(1.-bary.x-bary.y)
		+vertex_uv(data,start,data.index[first+1u])*bary.x+vertex_uv(data,start,data.index[first+2u])*bary.y;
	uvec2 size=mra?material_size:color_size;
	uvec2 pixel=min(uvec2(fract(uv)*vec2(size)),size-1u);
	return unpackUnorm4x8(data.index[(mra?material:color)+pixel.x+pixel.y*size.x]);
}

// Decode exactly the three continuous brush IDs and interpolation
// weights written by the voxel generator for each corner. The top and
// side may carry different rock, soil, grass and DF material channels.
void voxel_material(ObjectData row,uint primitive,vec2 bary,inout Hit hit) {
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
			vec3 rgb=mix(b.rgb,a.rgb,top);
			vec2 ar=vec2(uint(a.w)>>8u,uint(a.w)&255u)/255.;
			vec2 br=vec2(uint(b.w)>>8u,uint(b.w)&255u)/255.;
			vec2 mr=mix(br,ar,top);
			if ((key&(1u<<23u))!=0u) {
				uint id=((key>>10u)&255u)|(((key>>19u)&15u)<<8u);
				vec4 pigment=texelFetch(palette,ivec2(id&63u,id>>6u),0);
				int family=int(round(pigment.a*255.));
				bool cover=(cap>=2u && cap<=5u) || (cap==1u && (side==0u || side==9u));
				float weight=cover?1.-top:1.;
				float rough=family==1?.61:(family==2?.32:(family==10?.24:(family==11?.36:.76)));
				float metal=family==2?.81:(family==8?.24:0.);
				rgb=mix(rgb,pow(pigment.rgb,vec3(2.2)),weight);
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

void resolve_material(ObjectData row,uint primitive,vec2 bary,inout Hit hit) {
	vec4 tint=unpackUnorm4x8(row.material.x);
	hit.base=tint.rgb;
	hit.id=row.material.z;
	hit.flags=row.material.y;
	hit.metal=(hit.flags&4u)!=0u?.81:0.;
	hit.rough=hit.metal>0.?.32:.72;
	if (row.material.w==0u) return;
	Indices data=Indices(row.pointers.zw);
	if ((hit.flags&1u)!=0u) {
		voxel_material(row,primitive,bary,hit);
	} else if ((hit.flags&TEXTURED)!=0u) {
		vec3 base=material_map(row,primitive,bary,false).rgb;
		vec3 mra=material_map(row,primitive,bary,true).rgb;
		float replace=(hit.flags&(FINISH|ACCESSORY))==FINISH?1.:0.;
		if ((hit.flags&FITTINGS)!=0u) replace*=1.-smoothstep(.4,.8,mra.r);
		float value=dot(base,vec3(.3,.59,.11));
		hit.base=mix(pow(base,vec3(2.2)),tint.rgb*(.45+value),replace)*tint.a*2.;
		hit.metal=mix(mra.r,hit.metal,replace);
		hit.rough=mix(mra.g,hit.rough,replace);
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
		hit.base*=tint.a*2.;
	} else {
		hit.base=unpackUnorm4x8(data.index[row.material.w+primitive]).rgb;
	}
}

bool query_scene(vec3 p,vec3 dir,float limit,uint category,uint mask,out Hit hit) {
	hit=Hit(limit,vec3(0.),vec3(0.),0u,0u,0.,.7,0.);
	atomicAdd(counts[category],1u);
	rayQueryEXT q;
	uint flags=gl_RayFlagsNoneEXT;
	bool occlusion=category==SECONDARY;
	if (occlusion) flags|=gl_RayFlagsTerminateOnFirstHitEXT;
	rayQueryInitializeEXT(q,scene,flags,mask,p,.006,dir,limit);
	while (rayQueryProceedEXT(q)) {
		if (rayQueryGetIntersectionTypeEXT(q,false)!=gl_RayQueryCandidateIntersectionTriangleEXT) continue;
		ObjectData candidate=objects[rayQueryGetIntersectionInstanceCustomIndexEXT(q,false)];
		uint primitive=rayQueryGetIntersectionPrimitiveIndexEXT(q,false);
		vec2 bary=rayQueryGetIntersectionBarycentricsEXT(q,false);
		if ((candidate.material.y&128u)==0u || material_map(candidate,primitive,bary,false).a>=.5) rayQueryConfirmIntersectionEXT(q);
	}
	if (rayQueryGetIntersectionTypeEXT(q,true)!=gl_RayQueryCommittedIntersectionTriangleEXT) return false;
	atomicAdd(counts[5],1u);
	hit.t=rayQueryGetIntersectionTEXT(q,true);
	if (occlusion || category==CONTACT || category==SHADOW) return true;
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
	resolve_material(row,primitive,rayQueryGetIntersectionBarycentricsEXT(q,true),hit);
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

int shadow_owner(int face) { return face<144?face/6:24+face-144; }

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
	if (face<144) {
		vec4 lamp=world.lights[int(key.y)*2];
		dir=normalize(face_vector(face%6,uv));
		start=lamp.xyz+dir*.026;
		limit=lamp.w;
	} else {
		mat3 basis=solar_basis();
		dir=-basis[2];
		float span=float(8<<(face-144));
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
			vec3 local=transpose(basis)*(p-world.shadow_keys[24+i].xyz);
			float span=float(8<<i);
			uv=local.xy*(2./span);
			z=12.-local.z;
			texel=span/128.;
			if (max(abs(uv.x),abs(uv.y))<.98 && z>.01 && z<23.99) { face=144+i; break; }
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
	return cached<0.?1.:cached;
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

vec4 trace_light(vec3 p,vec3 dir,uint category,bool secondary,out Hit hit) {
	bool found=query_scene(p,dir,8.,category,7u,hit);
	vec3 tint;
	int path=clip_path(p,dir,max(.0,hit.t-.13),tint);
	if (path<0) return vec4(0.);
	if (!found || path==0) return vec4(0.,0.,0.,1.);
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
			else if (secondary) direct*=trans*visibility(start,L,reach,source,SECONDARY,gap);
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
	if (!open_cell(p)) return;
	vec4 prior=probes[slot].point;
	bool keep=prior.w==float(params.grid.w) && distance(prior.xyz,p)<.01;
	if (keep) {
		float error=0.;
		for (int i=0;i<6;i++) error=max(error,probes[slot].moments[i].z);
		int age=(frame-int(probes[slot].moments[0].w))&65535;
		int interval=layer==3?6:(layer==0?64:96);
		if (error<.016 && age<interval) return;
	}
	vec4 weights[6];
	vec2 moments[6];
	for (int i=0;i<6;i++) { weights[i]=vec4(0.); moments[i]=vec2(0.); }
	float spin=float(scramble(uint(slot)+uint(frame)*48271u)&65535u)*(.0000958738);
	for (int i=0;i<rays;i++) {
		float h=2.*(float(i)+.5)/float(rays)-1.;
		float phi=spin+float(i)*2.399963;
		vec3 dir=vec3(sqrt(1.-h*h)*vec2(cos(phi),sin(phi)),h).xzy;
		Hit hit;
		vec4 value=trace_light(p,dir,GI,job*rays+i<params.quota.y,hit);
		if (value.w==0.) continue;
		int bin=direction_bin(dir);
		weights[bin]+=value;
		moments[bin]+=vec2(hit.t,hit.t*hit.t);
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
	proposals[job].point=vec4(p,float(slot+1));
}

void publish_probe(int job) {
	int slot=int(proposals[job].point.w)-1;
	if (slot<0) return;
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

vec3 bounce(vec3 point,vec3 n) {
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
	return total.rgb/max(.18,total.a);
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
	vec4 value=trace_light(world.capture.xyz,dir,ROOM,false,hit);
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

// Forward+ already shaded stable screen hits. Trace through the depth
// buffer first so a lamp seen there does not get a second mirror image.
bool covered_by_screen(vec3 p,vec3 dir) {
	if (world.limits.y<.5) return false;
	mat3 to_view=transpose(mat3(params.right_axis.xyz,params.up_axis.xyz,params.back_axis.xyz));
	vec3 start=to_view*(p-params.eye.xyz);
	vec3 step_dir=to_view*dir;
	float t=.045;
	for (int i=0;i<14;i++) {
		vec3 q=start+t*step_dir;
		if (-q.z<params.projection.z) return false;
		vec2 uv=(q.xy/(-q.z*params.projection.xy)+1.)*.5;
		if (any(lessThan(uv,vec2(.015))) || any(greaterThan(uv,vec2(.985)))) return false;
		float d=texelFetch(depth_buffer,ivec2(uv*vec2(imageSize(image))),0).r;
		float depth=params.projection.z*params.projection.w/mix(params.projection.z,params.projection.w,d);
		float gap=-q.z-depth;
		if (gap>=0.) return gap<.018+.07*t;
		t*=1.48;
	}
	return false;
}

vec3 surface_position(ivec2 xy,out vec3 n,out float rough,out float depth) {
	vec4 encoded=texelFetch(normal_roughness,xy,0);
	rough=clamp(min(encoded.w,1.-encoded.w)*(127./63.),0.,1.);
	mat3 basis=mat3(params.right_axis.xyz,params.up_axis.xyz,params.back_axis.xyz);
	n=normalize(basis*(encoded.xyz*2.-1.));
	float d=texelFetch(depth_buffer,xy,0).r;
	depth=d;
	float z=params.projection.z*params.projection.w/mix(params.projection.z,params.projection.w,d);
	vec2 ndc=(vec2(xy)+.5)/vec2(imageSize(image))*2.-1.;
	return params.eye.xyz+basis*vec3(ndc*params.projection.xy,-1.)*z;
}

void trace_tile(ivec2 tile) {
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
	if (depth<=0. || distance(p,params.eye.xyz)>world.limits.x || !open_cell(from)) {
		samples[slot]=result;
		return;
	}
	result.position=vec4(p,1.);
	result.normal=vec4(n,rough);
	vec3 view=normalize(p-params.eye.xyz);
	vec4 ambient=radiance(from);
	vec3 reflected=reflect(view,n);
	float fresnel=.065+.42*pow(1.-abs(dot(n,view)),5.);
	vec3 indirect=params.quota.x>0?bounce(p,n):vec3(0.);
	result.color.rgb=vec3(0.);
	if (rough<.63 && linear<params.quota.z && !covered_by_screen(from,reflected)) {
		Hit hit;
		vec4 color=trace_light(from,reflected,REFLECTION,false,hit);
		vec4 fallback=room_sample(from,reflected,rough);
		if (fallback.a>0.) color=mix(fallback,color,color.a*(1.-smoothstep(.2,.65,rough)));
		result.color.rgb+=color.rgb*fresnel*(1.-smoothstep(.22,.63,rough));
		result.identity.xy=uvec2(hit.id,floatBitsToUint(hit.t));
		result.identity.w=hit.flags;
	}
	int cells=params.grid.x*params.grid.y;
	if ((linear*157+frame*109)%cells<params.quota.w-int(counts[7])) {
		vec3 L;
		float reach;
		int source;
		vec3 power=strongest(from,n,ambient.a,seed,L,reach,source);
		if (max(power.r,max(power.g,power.b))>.003 && reach>.018) {
			float gap;
			vec3 trans;
			if (clip_ray(from,L,reach,source<0,trans)==1) {
				float occlusion=1.-visibility(from,L,reach,source,CONTACT,gap);
				result.color.a=.27*occlusion*(1.-smoothstep(.06,.6,gap));
			}
		}
	}
	// Forward+ already shadowed the direct lobe. Only the added
	// low-frequency bounce lacks this near-contact detail.
	result.color.rgb+=indirect*.28*(1.-result.color.a);
	result.identity.z=uint(params.grid.w);
	if (params.cache.w!=0 && !dirty(p)) {
		vec3 relative=p-world.old_eye.xyz;
		mat3 old_basis=mat3(world.old_axes[0].xyz,world.old_axes[1].xyz,world.old_axes[2].xyz);
		vec3 other=transpose(old_basis)*relative;
		vec2 uv=(other.xy/max(.0001,-other.z)/vec2(world.old_axes[0].w,world.old_axes[1].w)+1.)*.5;
		vec2 moved=vec2(xy)+.5-texelFetch(motion,xy,0).xy*vec2(size);
		bool rigid=distance(moved,uv*vec2(size))<1.75;
		ivec2 q=ivec2(floor(uv*vec2(params.grid.xy)));
		if (rigid && (result.identity.w&16u)==0u && other.z<-.001 && all(greaterThanEqual(q,ivec2(0))) && all(lessThan(q,params.grid.xy))) {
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
	float weight=0.;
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
		weight+=w;
	}
	if (weight<.005) return;
	sum/=max(.35,weight);
	if (max(sum.a,dot(sum.rgb,vec3(1.)))<.00001) return;
	if ((xy.x&7)==0 && (xy.y&7)==0) atomicAdd(counts[6],1u);
	vec4 base=imageLoad(image,xy);
	vec3 glossy=min(sum.rgb,vec3(.21)+base.rgb*.44);
	vec3 corrected=base.rgb+glossy;
	imageStore(image,xy,vec4(mix(base.rgb,corrected,1.-smoothstep(world.limits.x*.76,world.limits.x,distance_to_eye)),base.a));
}

void main() {
	ivec2 xy=ivec2(gl_GlobalInvocationID.xy);
	if (params.grid.z==-2) fill_shadow();
	else if (params.grid.z<0) {
		int slot=xy.y*256+xy.x;
		if (dirty(probes[slot].point.xyz)) probes[slot].point.w=0.;
	} else if (params.grid.z==0) update_probe(xy.y*16+xy.x);
	else if (params.grid.z==1) publish_probe(xy.y*16+xy.x);
	else if (params.grid.z==2) {
		update_room(xy);
		trace_tile(xy);
	} else if (params.grid.z==3) resolve(xy);
	else filter_room(xy,int(gl_GlobalInvocationID.z));
}
