#[compute]
#version 450
layout(constant_id=0) const int family=0;
layout(local_size_x=8,local_size_y=8) in;

layout(set=0,binding=0) uniform sampler2D depth_map;
layout(set=0,binding=1) uniform sampler2D normals;
layout(set=0,binding=2) uniform sampler2D field;
layout(set=0,binding=3) uniform sampler2D links;
layout(set=0,binding=4) uniform sampler2D surfaces;
layout(set=0,binding=5) uniform sampler2D air;
layout(set=0,binding=6) uniform sampler2D events;
layout(rgba16f,set=0,binding=7) uniform image2D scene;
layout(rgba16f,set=0,binding=8) uniform image2D clear_hdr;
layout(rgba16f,set=0,binding=9) uniform image2D fog;
layout(rgba16f,set=0,binding=10) uniform image2D history;
layout(rgba16f,set=0,binding=11) uniform image2D local_light;
layout(rgba16f,set=0,binding=12) uniform image2D glossy;
layout(rgba16f,set=0,binding=13) uniform image2D diffuse;
layout(rg32f,set=0,binding=14) uniform image2D hierarchy;
layout(rg32ui,set=0,binding=15) uniform uimage2D clusters;
layout(rg16f,set=0,binding=16) uniform image2D velocity;
layout(set=0,binding=17) uniform sampler2D movement;
layout(set=0,binding=18,std430) readonly buffer Frame {
    mat4 inverse_clip;
    mat4 previous_clip;
    vec4 eye;
    vec4 origin; // probe origin, outdoor air beyond the local field
    vec4 air_origin;
    vec4 sun;
    vec4 sunlight;
    vec4 weather;
    vec4 lens; // near, far, volume extent, orthographic
    vec4 quality; // slices, pixel pitch, reuse, lamp count
    vec4 lamps[128];
    vec4 keys[16];
    mat4 clip;
    vec4 tracing;
    vec4 page;
    vec4 options;
    vec4 climate;
    vec4 edits[64];
    vec4 inspection;
    vec4 lamp_slots[3]; // Raster atlas slots of the twelve shadowed lamps.
    vec4 shadow_weights[3];
    vec4 temporal;
    uint pending;
    uint additions[];
} f;
layout(set=0,binding=19,std430) buffer Shadows {uint cache[];};
layout(set=0,binding=20,rgba16f) writeonly uniform image2D sun_filter;
layout(set=0,binding=21,rgba16f) readonly uniform image2D beam;
layout(set=0,binding=22,rg32ui) uniform uimage2D subdivision;
layout(set=0,binding=23,rgba16f) uniform image2D fine_columns;
layout(set=0,binding=24) uniform sampler2D solar_depth;
layout(set=0,binding=25) uniform sampler2D lamp_depth;
layout(set=0,binding=26) uniform sampler2D front_layer;
layout(set=0,binding=27) uniform sampler2D back_layer;
layout(set=0,binding=28,rgba16f) uniform image2D interface_gloss;
layout(set=0,binding=29,rgba16f) uniform image2D cloud_map;
layout(set=0,binding=30) uniform sampler2D residual;
layout(set=0,binding=31,r16f) uniform image2D bricks;
layout(set=0,binding=32) uniform sampler2D moving_sun;
layout(set=0,binding=33) uniform sampler2D moving_lamps;
layout(set=0,binding=34) uniform sampler2D sky_columns;
layout(set=0,binding=35,rgba16f) uniform image2D aerial;
layout(set=0,binding=59,std430) readonly buffer SkyBoundary {vec4 sky_ray[];};
#include "res://shaders/distance_field.glslinc"
layout(set=0,binding=60) uniform sampler2D material_palette;
layout(set=0,binding=61,rgba16f) uniform image2D field_gloss;
layout(set=0,binding=47,rgba16f) uniform image2D dense;
layout(set=0,binding=63,rgba16f) writeonly uniform image2D wet_light;
layout(set=0,binding=51) uniform sampler2D submerged;
layout(set=0,binding=52,rgba16f) readonly uniform image2D previous_hdr;
layout(set=0,binding=53,rg16f) readonly uniform image2D previous_motion;
layout(set=0,binding=54,rgba16f) readonly uniform image2D previous_air;
layout(push_constant,std430) uniform Pass {ivec4 stage;};
const float PI=3.14159265;
const float M=3.2;
ivec2 size() {return imageSize(clear_hdr);}
ivec2 column_count() {return imageSize(fog)/ivec2(8,int(f.quality.x)/8+1);}
ivec2 atlas(ivec2 p,int slice) {return p+column_count()*ivec2(slice&7,slice>>3);}
float linear_depth(float d) {
    return f.lens.w>.5?mix(f.lens.y,f.lens.x,d):f.lens.x*f.lens.y/mix(f.lens.x,f.lens.y,d);
}
vec3 position(vec2 uv,float depth) {
    vec4 p=f.inverse_clip*vec4(uv*2.-1.,depth,1.);
    return f.eye.xyz+p.xyz/p.w;
}
float boundary(float i) {
    float t=i/f.quality.x;
    return f.lens.w>.5?f.lens.z*t:(exp2(log2(1.+f.lens.z*4.)*t)-1.)*.25;
}
float slice_at(float distance) {
    float t=f.lens.w>.5?distance/f.lens.z:log2(1.+distance*4.)/log2(1.+f.lens.z*4.);
    return clamp(t*f.quality.x-1.,0.,f.quality.x-1.);
}
ivec2 cell_uv(ivec3 p) {return ivec2(p.x,p.z+64*p.y);}
int cell_mask(ivec3 p) {
    if (any(lessThan(p,ivec3(0)))||any(greaterThanEqual(p,ivec3(64,3,64)))) return 0;
    return int(round(texelFetch(links,cell_uv(p),0).r*255.));
}
bool media_cell(vec3 p,out ivec2 uv) {
    ivec3 c=ivec3(floor(p-f.air_origin.xyz));
    uv=ivec2(c.x,c.z+32*c.y);
    return all(greaterThanEqual(c,ivec3(0)))&&all(lessThan(c,ivec3(32,7,32)));
}
bool affected(vec3 p) {
    for (int i=0;i<int(f.climate.x);++i) {
        if (all(greaterThanEqual(p,f.edits[2*i].xyz))&&all(lessThanEqual(p,f.edits[2*i+1].xyz))) return true;
    }
    return false;
}
float condensate(vec2 q,float h) {
    q=q*(2.*PI)+vec2(.004,.0017)*f.sunlight.w;
    float shape=sin(5.*q.x+cos(3.*q.y))+cos(7.*q.y)
        +.36*cos(19.*q.x-11.*q.y+h*1.8)+.16*sin(32.*q.y+27.*q.x+h*3.5);
    return smoothstep(1.57-f.weather.y*2.2,2.3-f.weather.y*1.1,shape)*max(0.,1.-h*h);
}
// Aerial transmittance beyond the local volume. Rayleigh and Mie
// coefficients use the same kilometre scale as the sky column integrals.
void air_table(ivec2 pixel) {
    vec2 t=vec2(pixel)/vec2(127.,31.);
    float km=8.*t.x*t.x;
    float height=km*t.y*t.y;
    vec3 molecular=vec3(.0058,.0135,.0331);
    float dust=.0039+.021*f.weather.y+.055*f.weather.x;
    vec2 altitude=height/vec2(8.,1.25);
    vec2 mean=altitude.x<.00001?vec2(1.):(1.-exp(-altitude))/altitude;
    vec3 tau=km*(mean.x*molecular+mean.y*dust);
    imageStore(aerial,pixel,vec4(exp(-tau),km*dust*mean.y));
}
vec3 distance_haze(vec3 rgb,vec3 dir,float tiles) {
    float h=sqrt(max(0.,dir.y));
    vec2 address=vec2(sqrt(clamp(tiles*M/8000.,0.,1.)),h)*vec2(127.,31.);
    ivec2 base=ivec2(floor(address));
    vec4 path=vec4(0.);
    for (int i=0;i<4;++i) {
        ivec2 delta=ivec2(i&1,i>>1);
        vec2 w=1.-abs(fract(address)-vec2(delta));
        path+=imageLoad(aerial,min(base+delta,ivec2(127,31)))*w.x*w.y;
    }
    int x=int(round(h*191.));
    float mu=clamp(dot(dir,f.sun.xyz),-1.,1.);
    float g=.77;
    float mie=(1.-g*g)/pow(1.+g*g-2.*g*mu,1.5);
    vec3 sky=.75*(1.+mu*mu)*texelFetch(sky_columns,ivec2(x,0),0).rgb+
        mie*texelFetch(sky_columns,ivec2(x,1),0).rgb+texelFetch(sky_columns,ivec2(x,2),0).rgb;
    vec3 haze=mix(sky*1.48,mix(vec3(.64,.68,.71),vec3(.24,.28,.33),h),f.weather.y*.8);
    return rgb*path.rgb+haze*min(1.,f.sun.w)*(1.-path.rgb);
}
void clouds(ivec2 pixel) {
    if (f.weather.y<=.001||f.options.w<.5) return;
    vec2 uv=(vec2(pixel)+.5)/256.;
    float tau=0.,energy=0.;
    int n=f.quality.y>12.?4:8;
    for (int i=0;i<n;++i) {
        float t=(float(i)+.5)/float(n);
        float amount=condensate(uv,t*2.-1.)*f.weather.y*(3.8/float(n));
        float shade=condensate(uv+f.sun.xz*.007,t*2.-.4);
        energy+=exp(-tau)*(1.-exp(-amount))*exp(-shade*1.8);
        tau+=amount;
    }
    imageStore(cloud_map,pixel,vec4(tau,energy,0.,1.));
}
vec2 cloud_path(vec3 p,vec3 d) {
    if (f.weather.y<=.001||f.options.w<.5||d.y<=.001) return vec2(1.,0.);
    vec2 pos=fract((p.xz+d.xz*((f.climate.y-p.y)/max(.08,d.y)))/1024.)*256.-.5;
    ivec2 base=ivec2(floor(pos));
    vec2 weights=fract(pos),data=vec2(0.);
    for (int i=0;i<4;++i) {
        ivec2 q=ivec2(i&1,i>>1);
        vec2 w=mix(1.-weights,weights,vec2(q));
        data+=imageLoad(cloud_map,(base+q)&ivec2(255)).xy*w.x*w.y;
    }
    return vec2(exp(-data.x/max(.16,d.y)),data.y/max(.0001,1.-exp(-data.x)));
}
const float gradient[5]=float[5](-.32,-.23,.33,0.,.26);
void bake_brick() {
    int slot=int(gl_WorkGroupID.x);
    ivec2 cell=ivec2(texelFetch(events,ivec2(slot%32,1344+slot/32),0).rg);
    vec4 data=texelFetch(events,cell+ivec2(0,1120),0);
    float sim=data.r<0.?f.sunlight.w:data.r;
    float heat=data.r<0.?texelFetch(air,cell,0).z:0.;
    vec3 wind=data.r<0.?texelFetch(air,cell+ivec2(0,224),0).xyz:vec3(0.);
    ivec2 xy=ivec2(gl_LocalInvocationID.xy);
    // Both harmonics have zero discrete mean in every 8³ brick.
    for (int z=0;z<8;++z) {
        vec3 q=(vec3(xy,z)+.5)/8.-wind*sin(sim*.8)*.48;
        float wave=.18*cos(2.*PI*(q.x+q.z)-sim*.6)+.13*sin(2.*PI*q.y-sim*(.43+heat));
        imageStore(bricks,ivec2(xy.x+8*xy.y+64*z,slot),vec4(wave));
    }
}
vec2 modulation(vec3 p,vec4 meta) {
    if (meta.b<1.||meta.b>f.climate.z||meta.a<=0.) return vec2(1.,0.);
    ivec3 q=ivec3(fract(p)*8.);
    float wave=imageLoad(bricks,ivec2(q.x+q.y*8+q.z*64,int(meta.b)-1)).r;
    return vec2(1.+wave,(float(q.y)+.5)*.25-1.);
}
float water_level(vec3 p) {
    ivec2 uv;
    return media_cell(p,uv)?texelFetch(events,uv+ivec2(0,1120),0).g:0.;
}
float density(vec3 p) {
    if (f.air_origin.w<.5) return 0.;
    ivec2 uv;
    if (!media_cell(p,uv)) return .003;
    vec4 gas=texelFetch(air,uv,0);
    vec4 meta=texelFetch(events,uv+ivec2(0,1120),0);
    if (fract(p.y)<meta.g) return 0.;
    float sigma=mix(gas.x,gas.y,f.weather.w);
    if (meta.b<1.||meta.b>f.climate.z) return sigma+gas.w;
    vec2 m=modulation(p,meta);
    for (int j=0;j<5;++j) sigma+=texelFetch(events,uv+ivec2(0,224*j),0).a*(m.x+gradient[j]*m.y);
    return sigma;
}
// Only a visible surface also receives Forward+'s full directional shadow.
// Air samples have to establish sky visibility within the local field.
const int SEGMENT=0, SURFACE_SUN=1, AIR_SUN=2;
vec3 transmittance(vec3 p,vec3 L,float distance,int path_kind) {
    bool solar=path_kind!=SEGMENT;
    vec3 rel=p-f.origin.xyz;
    ivec3 c=ivec3(floor(rel)),step_dir=ivec3(sign(L));
    int bits=cell_mask(c);
    if ((bits&64)==0) {
        FieldPoint outer;
        float travel=.003;
        vec3 transfer=vec3(1.);
        int status=world_walk(p,L,solar?128.:distance,solar,travel,outer,transfer);
        if (status!=(solar?1:2)) return vec3(0.);
        return transfer*(solar?cloud_path(p,L).x:1.)*exp(-.003*M*travel);
    }
    vec3 dt=1./max(abs(L),vec3(.00001));
    vec3 edge=mix(fract(rel),1.-fract(rel),step(vec3(0.),L))*dt;
    float previous=0.,tau=0.;
    vec3 tint=vec3(1.);
    for (int i=0;i<104;++i) {
        int axis=edge.x<edge.y?(edge.x<edge.z?0:2):(edge.y<edge.z?1:2);
        float t=min(edge[axis],distance);
        if (f.pending!=0u && f.options.y>.5) {
            uint box=f.additions[c.x+64*c.z+4096*c.y];
            if (box!=0u) {
                vec3 lo=vec3((uvec3(box)>>uvec3(0,5,10))&31u)/31.;
                vec3 hi=vec3((uvec3(box)>>uvec3(15,20,25))&31u)/31.;
                vec3 inv=mix(-dt,dt,greaterThanEqual(L,vec3(0.)));
                vec3 a=(vec3(c)+lo-rel)*inv,b=(vec3(c)+hi-rel)*inv;
                vec3 near_face=min(a,b),far_face=max(a,b);
                float enter=max(near_face.x,max(near_face.y,near_face.z));
                float leave=min(far_face.x,min(far_face.y,far_face.z));
                if (enter>.002 && enter<min(leave,t) && enter<distance-.02) return vec3(0.);
            }
        }
        tint*=panel_segment(texelFetch(surfaces,cell_uv(c),0),rel-vec3(c),L,previous,t);
        if (max(tint.r,max(tint.g,tint.b))<.001) return vec3(0.);
        vec2 segment=split_medium(p.y,L.y,previous,t,water_level(p+L*((previous+t)*.5)));
        if (segment.x>0.) tint*=exp(-water_extinction*M*segment.x);
        tau+=density(p+L*segment.y)*max(0.,t-previous-segment.x)*M;
        if (!solar&&t>=distance) return tint*exp(-tau);
        if (solar && (bits&16)!=0) {
            float sky=texelFetch(field,cell_uv(c),0).a;
            // The upper link includes the slab just beyond this volume.
            // Continue through open air below a high overhang. The cascade
            // casts its shadow along L, not vertically down the whole column.
            bool top=c.y==2 && axis==1 && step_dir.y>0 && t<distance;
            if (sky>.96) return tint*exp(-tau)*cloud_path(p,L).x;
            if (top) {
                vec4 path=solar_inlet(ivec3(floor(rel+L*t)),1,true);
                return tint*path.rgb*exp(-tau-.003*M*path.w)*cloud_path(p,L).x;
            }
        }
        if (solar&&axis!=1&&((c[axis]==0&&step_dir[axis]<0)||(c[axis]==63&&step_dir[axis]>0))) {
            int face=axis==0?0:2;
            if ((bits&(1<<(face+int(step_dir[axis]<0))))==0) break;
            vec4 path=solar_inlet(c,axis,true);
            return tint*path.rgb*exp(-tau-.003*M*path.w)*cloud_path(p,L).x;
        }
        if (t>=distance) break;
        previous=t;
        int side=(axis==0?0:axis==2?2:4)+int(step_dir[axis]<0);
        edge[axis]+=dt[axis];
        c[axis]+=step_dir[axis];
        int other=cell_mask(c);
        if ((bits&(1<<side))==0||(other&(1<<(side^1)))==0) break;
        bits=other;
    }
    return vec3(0.);
}
float solar_page(vec3 p,vec3 L) {
    vec3 right=normalize(cross(L,abs(L.y)<.95?vec3(0,1,0):vec3(1,0,0)));
    vec3 offset=p-f.page.xyz;
    vec2 uv=.5+vec2(dot(right,offset),dot(cross(L,right),offset))*(.5/f.page.w);
    if (any(lessThan(uv,vec2(.003)))||any(greaterThanEqual(uv,vec2(.997)))) return -1.;
    float ref=.5-dot(offset,L)/32.-.00063;
    float weight=0.;
    for (int j=0;j<4;++j) {
        vec2 tap=uv+(vec2(j&1,j>>1)-.5)/512.;
        weight+=.25*step(ref,min(textureLod(solar_depth,tap,0.).x,textureLod(moving_sun,tap,0.).x));
    }
    return weight;
}

// Solar cascades extend beyond the local raster page.
float traced_sun(vec3 p,vec3 L) {
    if (f.tracing.x<.5) return 1.;
    ivec3 cell=ivec3(floor(p*vec3(4.,2.,4.))-floor(f.tracing.yzw*vec3(4.,2.,4.)))+ivec3(16,3,16);
    if (all(greaterThanEqual(cell,ivec3(0)))&&all(lessThan(cell,ivec3(32,6,32)))) {
        vec4 tap=imageLoad(beam,ivec2(cell.x,cell.z+cell.y*32));
        if (tap.a>0.) return tap.r;
    }
    vec2 uv;
    int face=-1,owner=0;
    float z,texel;
    vec3 x=normalize(cross(L,abs(L.y)<.95?vec3(0.,1.,0.):vec3(1.,0.,0.)));
    mat3 basis=mat3(x,cross(L,x),L);
    for (int i=0;i<4;++i) {
        owner=12+i;
        vec3 q=transpose(basis)*(p-f.keys[owner].xyz);
        float span=float(8<<i);
        uv=q.xy*(2./span);
        z=12.-q.z;
        texel=span/128.;
        if (max(abs(uv.x),abs(uv.y))<.98&&z>.01&&z<23.99) {face=72+i;break;}
    }
    uint stamp=uint(f.keys[owner].w);
    if (face<0||stamp==0u) return 1.;
    ivec2 xy=clamp(ivec2((uv+1.)*64.),ivec2(0),ivec2(127));
    int page=face*256+xy.y/8*16+xy.x/8;
    if (cache[4*page]!=stamp) {
        atomicExchange(cache[4*page+1],stamp);
        atomicAdd(cache[4*page+2],1u);
        return 1.;
    }
    float recorded=uintBitsToFloat(cache[76*256*4+page*64+(xy.y%8)*8+xy.x%8]);
    return recorded<0.?1.:smoothstep(-.35*texel,.35*texel,recorded+.009+.62*texel-z);
}

float solar_shadow(vec3 p,vec3 L) {
    if (f.options.y<.5) return 1.;
    float page=solar_page(p,L);
    if (page==0.||page==1.) return page;
    if (page<0.) return traced_sun(p,L);
    return f.tracing.x>.5?mix(page,traced_sun(p,L),.35):page;
}

vec2 lamp_uv(vec3 dir,out int face) {
    vec3 a=abs(dir);
    int axis=a.x>a.y?(a.x>a.z?0:2):(a.y>a.z?1:2);
    face=axis*2+int(dir[axis]<0.);
    return .5+.5*(axis==0?dir.yz:(axis==1?dir.xz:dir.xy))/a[axis];
}
vec3 lamp_ray(int face,ivec2 xy,int side) {
    vec2 uv=(vec2(xy)+.5)*(2./float(side))-1.;
    float axis=(face&1)==0?1.:-1.;
    return face<2?vec3(axis,uv):(face<4?vec3(uv.x,axis,uv.y):vec3(uv,axis));
}

// Radial depths belong to texel centres. Intersect each centre ray with
// the receiver plane, especially on floors and ceilings at grazing angles.
float lamp_layer(sampler2D map,int base,int slot,int face,vec2 uv,vec3 n,float plane,float r,float radius,bool volume) {
    int side=slot<2?base*2:base;
    int row=base*(slot+min(2,slot));
    vec2 pixel=uv*float(side);
    ivec2 center=clamp(ivec2(pixel),ivec2(0),ivec2(side-1));
    if (volume) {
        float z=texelFetch(map,ivec2(face*side,row)+center,0).r*radius;
        return smoothstep(-.012,.012,z+.009+r/float(side)-r);
    }
    // Quadratic B-spline weights stay continuous when the centre changes.
    vec2 fxy=pixel-vec2(center);
    vec2 weights[3]=vec2[3](.5*(1.-fxy)*(1.-fxy),.5+fxy*(1.-fxy),.5*fxy*fxy);
    float footprint=r/float(side);
    float bias=.002+.12*footprint;
    // The same displaced mesh feeds the atlas and the receiver. Limit
    // grazing bias to the receiver footprint and grow the kernel with
    // blocker distance and the radius of the emissive surface.
    if (base==128 && plane>0.) {
        float cosine=max(.08,plane/r);
        bias+=min(.75*footprint,.002*(1./cosine-1.));
    }
    float blocker=texelFetch(map,ivec2(face*side,row)+center,0).r*radius;
    float area_radius=min(.046,radius/44.);
    float penumbra=area_radius*max(0.,r-blocker)/max(.012,blocker);
    int stride=clamp(int(round(.5*penumbra/max(.0002,footprint))),1,5);
    float sum=0.;
    for (int i=0;i<9;++i) {
        ivec2 offset=ivec2(i%3,i/3);
        ivec2 xy=center+(offset-1)*stride;
        int layer_face=face;
        vec3 ray=lamp_ray(face,xy,side);
        if (min(xy.x,xy.y)<0||max(xy.x,xy.y)>=side) {
            vec2 adjacent=lamp_uv(ray,layer_face);
            xy=clamp(ivec2(adjacent*float(side)),ivec2(0),ivec2(side-1));
            ray=lamp_ray(layer_face,xy,side);
        }
        float z=texelFetch(map,ivec2(layer_face*side,row)+xy,0).r*radius;
        float cosine=-dot(n,normalize(ray));
        float ref=cosine>0.&&plane>0.?min(r,plane/cosine):r;
        float visibility=smoothstep(-bias,bias,z+bias-ref);
        sum+=weights[offset.x].x*weights[offset.y].y*visibility;
    }
    return sum;
}

float lamp_shadow(vec3 n,vec3 L,float r,int source,bool volume) {
    if (f.options.y<.5 || source>=int(f.options.x)) return 1.;
    int face;
    vec2 uv=lamp_uv(-L,face);
    int slot=int(f.lamp_slots[source/4][source%4]);
    float radius=f.lamps[2*source].w;
    float plane=dot(n,L)*r;
    // Both raster layers cover the full lamp. Sparse static ray pages
    // serve secondary hits and must not darken this surface as they arrive.
    float fixed_vis=lamp_layer(lamp_depth,128,slot,face,uv,n,plane,r,radius,volume);
    float moving_vis=lamp_layer(moving_lamps,64,slot,face,uv,n,plane,r,radius,volume);
    return min(fixed_vis,moving_vis);
}
#include "res://shaders/light_transport.glslinc"
#include "res://shaders/receiver.glslinc"
layout(set=0,binding=64,std430) buffer TileLists { uvec4 args[5]; uint tiles[]; } lists;
layout(set=0,binding=65,rgba16f) writeonly uniform image2D light_guide;
layout(set=0,binding=66,rg32f) writeonly uniform image2D edge_map;
int depth_bin(float z) {
    float t=f.lens.w>.5?z/f.lens.y:log2(1.+z)/log2(1.+f.lens.y);
    return clamp(int(t*16.),0,15);
}
// One bit per active lamp. Bound both ends of the depth interval, including
// off-axis frusta. Visibility and attenuation belong to the actual receiver.
void cluster(ivec2 id) {
    if (any(greaterThanEqual(id,imageSize(clusters)))) return;
    vec2 first=vec2(id.x,id.y/16)*64.;
    vec3 lower=vec3(1e20),upper=-lower;
    for (int end=0;end<2;++end) {
        float t=float(id.y%16+end)/16.;
        float z=max(f.lens.x,f.lens.w>.5?f.lens.y*t:exp2(t*log2(1.+f.lens.y))-1.);
        float d=f.lens.w>.5?(f.lens.y-z)/(f.lens.y-f.lens.x):(f.lens.x*f.lens.y/z-f.lens.x)/(f.lens.y-f.lens.x);
        for (int corner=0;corner<4;++corner) {
            vec2 uv=min(vec2(1.),(first+64.*vec2(corner&1,corner>>1))/vec2(size()));
            vec3 p=position(uv,clamp(d,0.,1.));
            lower=min(lower,p);
            upper=max(upper,p);
        }
    }
    uvec2 included=uvec2(0);
    uvec4 major=uvec4(0u);
    vec4 score=vec4(0.);
    vec3 center=(lower+upper)*.5;
    for (int i=0;i<int(f.quality.w);++i) {
        vec4 lamp=f.lamps[2*i];
        vec3 delta=lamp.xyz-clamp(lamp.xyz,lower,upper);
        float reach=lamp.w+.03;
        if (dot(delta,delta)>reach*reach) continue;
        included[i/32]|=1u<<uint(i%32);
        vec4 color=f.lamps[2*i+1];
        float rank=color.w*dot(color.rgb,vec3(.2126,.7152,.0722))/(.03+dot(center-lamp.xyz,center-lamp.xyz));
        offer_lamp(major,score,i,rank);
    }
    imageStore(clusters,id,uvec4(included,0u,0u));
    imageStore(main_lamps,id,major);
}
ivec2 parent_cluster(ivec2 q) {return ivec2(q.x/4,(q.y/64)*16+(q.y%16));}
void refine_lights(ivec2 q) {
    if (any(greaterThanEqual(q,imageSize(refined_lamps)))) return;
    ivec2 cluster_id=parent_cluster(q);
    uvec2 ids=imageLoad(clusters,cluster_id).xy;
    if (bitCount(ids.x)+bitCount(ids.y)<=4) return;
    vec2 uv=(vec2(q.x,q.y/16)*16.+8.)/vec2(size());
    float t=(float(q.y%16)+.5)/16.;
    float z=max(f.lens.x,f.lens.w>.5?f.lens.y*t:exp2(t*log2(1.+f.lens.y))-1.);
    float d=f.lens.w>.5?(f.lens.y-z)/(f.lens.y-f.lens.x):(f.lens.x*f.lens.y/z-f.lens.x)/(f.lens.y-f.lens.x);
    vec3 point=position(uv,d);
    vec4 score=vec4(0.);
    uvec4 major=uvec4(0u);
    while ((ids.x|ids.y)!=0u) {
        int w=ids.x!=0u?0:1;
        int slot=w*32+findLSB(ids[w]);ids[w]&=ids[w]-1u;
        vec3 delta=f.lamps[slot*2].xyz-point;
        vec4 color=f.lamps[slot*2+1];
        offer_lamp(major,score,slot,dot(color.rgb,vec3(.21,.72,.07))*color.a/(.03+dot(delta,delta)));
    }
    imageStore(refined_lamps,q,major);
}
uvec4 projected_lamps(ivec2 pixel,int slice,ivec2 index,uvec2 ids) {
    if (bitCount(ids.x)+bitCount(ids.y)>4)
        return imageLoad(refined_lamps,ivec2(pixel.x/16,pixel.y/16*16+slice));
    return imageLoad(main_lamps,index);
}

float phase(float cosine,float g) {
    return (1.-g*g)/(4.*PI*pow(max(.0001,1.+g*g-2.*g*cosine),1.5));
}

// Residual lamp energy is stored at cell centres. As with the room
// probes, a diagonal tap needs two open paths around the corner.
bool connected(int a,int b,int side) {
    return (a&(1<<side))!=0 && (b&(1<<(side^1)))!=0;
}
vec3 residual_light(vec3 p,ivec3 cell,int mask) {
    vec2 delta=fract(p.xz)-.5;
    vec2 t=abs(delta);
    int sx=delta.x>0.?0:1,sz=delta.y>0.?2:3;
    ivec3 x=cell+ivec3(sx==0?1:-1,0,0);
    ivec3 z=cell+ivec3(0,0,sz==2?1:-1);
    int mx=cell_mask(x),mz=cell_mask(z);
    bool along_x=connected(mask,mx,sx),along_z=connected(mask,mz,sz);
    float weight=(1.-t.x)*(1.-t.y);
    vec3 light=texelFetch(residual,cell_uv(cell),0).rgb*weight;
    if (along_x) {
        float w=t.x*(1.-t.y);
        light+=texelFetch(residual,cell_uv(x),0).rgb*w;
        weight+=w;
    }
    if (along_z) {
        float w=t.y*(1.-t.x);
        light+=texelFetch(residual,cell_uv(z),0).rgb*w;
        weight+=w;
    }
    if (along_x && along_z) {
        ivec3 diagonal=x+z-cell;
        int md=cell_mask(diagonal);
        if (connected(mx,md,sz) && connected(mz,md,sx)) {
            float w=t.x*t.y;
            light+=texelFetch(residual,cell_uv(diagonal),0).rgb*w;
            weight+=w;
        }
    }
    return light/weight;
}
vec3 local(vec3 p,vec3 geometric,vec3 n,vec3 view,ivec2 pixel,float depth,float rough,bool volume,out vec3 spec,out vec3 grazing) {
    spec=vec3(0.);
    grazing=vec3(0.);
    ivec2 index=ivec2(pixel.x/64,pixel.y/64*16+depth_bin(depth));
    uvec2 ids=imageLoad(clusters,index).xy;
    uvec2 bright=lamp_mask(projected_lamps(pixel,index.y%16,index,ids));
    vec3 start=p+geometric*.024;
    ivec3 c=ivec3(floor(start-f.origin.xyz));
    int mask=cell_mask(c);
    if ((mask&64)==0) return vec3(0.);
    vec3 sum=residual_light(start-f.origin.xyz,c,mask);
    uvec4 reachable=imageLoad(cell_lamps,cell_uv(c));
    ids&=reachable.xy;
    if (volume) {
        ids&=reachable.zw;
        sum+=imageLoad(lamp_remainder,cell_uv(c)).rgb/(4.*PI);
    }
    while (any(notEqual(ids,uvec2(0u)))) {
        int word=ids.x!=0u?0:1;
        int slot=32*word+findLSB(ids[word]);
        ids[word]&=ids[word]-1u;
        vec4 lamp=f.lamps[slot*2],color=f.lamps[slot*2+1];
        vec3 v=lamp.xyz-p;
        float r=max(.012,length(v));
        if (r>=lamp.w) continue;
        vec3 L=v/r;
        float nl=volume?1.:max(0.,dot(n,L));
        if (nl<=0.) continue;
        vec3 path=lamp.xyz-start;
        float reach=max(.001,length(path));
        vec3 attenuation=lamp_transmission(start,path/reach,max(.001,reach-.015),slot);
        if (max(attenuation.x,max(attenuation.y,attenuation.z))==0.) continue;
        float vis=lamp_shadow(geometric,L,r,slot,volume);
        if (!volume) {
            vec2 contact=(imageLoad(signals,pixel).x&4u)!=0u?imageLoad(local_light,pixel).rg:vec2(0.,1.);
            if (int(contact.x)==slot+2) vis=min(vis,contact.y);
        }
        if (slot<int(f.options.x)) {
            float weight=f.shadow_weights[slot/4][slot%4];
            vis=mix(1.,vis,smoothstep(0.,1.,weight));
        }
        // Spread the near-field peak over the luminous area of the lamp.
        float core=lamp.w/12.;
        vec3 power=color.rgb*color.w*vis*attenuation*pow(1.-r/lamp.w,2.)/(core*core+r*r);
        if (volume) {sum+=power*phase(dot(L,-view),.35);continue;}
        float nv=max(.01,dot(n,view));
        vec3 h=(view+L)/max(.0001,length(view+L));
        // Schlick's angle belongs to each light. Keep the two coefficients
        // separate until the surface supplies its coloured F0.
        float edge=pow(1.-clamp(dot(view,h),0.,1.),5.);
        sum+=power*(nl*(1.-edge)/PI);
        if ((bright[word]&(1u<<uint(slot%32)))==0u && r>lamp.w*.38 && rough>.28) continue;
        float nh=clamp(dot(n,h),0.,1.),a=max(.008,rough*rough);
        float denom=nh*nh*(a*a-1.)+1.;
        float distribution=a*a/(PI*denom*denom);
        float k=(rough+1.)*(rough+1.)*.125;
        vec3 highlight=power*distribution*nl/(4.*mix(nv,1.,k)*mix(nl,1.,k));
        spec+=highlight*(1.-edge);
        grazing+=highlight*edge;
    }
    vec3 edge=min(start-f.origin.xyz,f.origin.xyz+vec3(64.,3.,64.)-start);
    float coverage=smoothstep(0.,.45,min(edge.x,min(edge.y,edge.z)));
    spec*=coverage;
    grazing*=coverage;
    return sum*coverage;
}
// Levels are packed vertically. Min is conservative for reversed depth,
// max is needed separately when tracing a reflective segment.
void reduce_depth(ivec2 id) {
    int level=stage.y;
    int side=1<<level;
    ivec2 dims=(size()+side-1)/side;
    if (any(greaterThanEqual(id,dims))) return;
    vec2 bounds=vec2(1.,0.);
    for (int i=0;i<4;++i) {
        ivec2 p=id*2+ivec2(i&1,i>>1);
        if (any(greaterThanEqual(p,(size()+side/2-1)/(side/2)))) {bounds.x=0.;continue;}
        vec2 value=level==1?vec2(texelFetch(depth_map,p,0).r):imageLoad(hierarchy,p+ivec2(0,stage.w)).rg;
        bounds=vec2(min(bounds.x,value.x),max(bounds.y,value.y));
    }
    imageStore(hierarchy,id+ivec2(0,stage.z),vec4(bounds,0.,0.));
}
// Reproject a refined screen hit into the previous clear HDR frame.
// A hole, a moving hit, or a depth mismatch leaves environment radiance.
vec4 screen_gloss(vec3 p,vec3 dir,float rough) {
    float lo=.012,hi=.035;
    int level=1;
    for (int i=0;i<38&&hi<8.;i++) {
        vec4 clip=f.clip*vec4(p+dir*hi-f.eye.xyz,1.);
        vec2 uv=clip.xy/clip.w*.5+.5;
        if (clip.w<=0.||any(lessThan(uv,vec2(.002)))||any(greaterThan(uv,vec2(.998)))) break;
        ivec2 xy=ivec2(uv*vec2(size()));
        int offset=0;
        for (int k=1;k<level;k++) offset+=(size().y+(1<<k)-1)>>k;
        vec2 range=imageLoad(hierarchy,(xy>>level)+ivec2(0,offset)).rg;
        if (clip.z/clip.w>range.y+.00001) {
            lo=hi;
            hi+=max(.014,hi*.03)*float(1<<level);
            level=min(level+1,5);
            continue;
        }
        if (level>1) {level--;hi=mix(lo,hi,.5);continue;}
        float sampled=texelFetch(depth_map,xy,0).r;
        float dz=linear_depth(clip.z/clip.w)-linear_depth(sampled);
        if (sampled<=0.||dz<0.) {lo=hi;hi+=.025; continue;}
        for (int j=0;j<6;++j) {
            float mid=.5*(hi+lo);
            clip=f.clip*vec4(p+dir*mid-f.eye.xyz,1.);
            uv=clip.xy/clip.w*.5+.5;
            xy=clamp(ivec2(uv*vec2(size())),ivec2(0),size()-1);
            float scene_depth=texelFetch(depth_map,xy,0).r;
            if (clip.z/clip.w>scene_depth) lo=mid; else hi=mid;
        }
        vec3 hit=p+dir*hi;
        if (affected(hit)) break;
        clip=f.clip*vec4(hit-f.eye.xyz,1.);
        uv=clip.xy/clip.w*.5+.5;
        xy=clamp(ivec2(uv*vec2(size())),ivec2(0),size()-1);
        float hit_depth=texelFetch(depth_map,xy,0).r;
        if (hit_depth<=0.) break;
        vec3 right=normalize(f.inverse_clip[0].xyz);
        vec3 up=-normalize(f.inverse_clip[1].xyz);
        vec3 hit_normal=mat3(right,up,cross(right,up))*(texelFetch(normals,xy,0).xyz*2.-1.);
        if (dot(hit_normal,dir)>-.06) break;
        float gap=abs(linear_depth(clip.z/clip.w)-linear_depth(hit_depth));
        float thickness=.022+.025*hi;
        float confidence=1.-smoothstep(.4*thickness,thickness,gap);
        if (confidence<=0.) break;
        vec4 old=f.previous_clip*vec4(hit-f.eye.xyz,1.);
        uv=old.xy/old.w*.5+.5;
        if (old.w<=0.||any(lessThan(uv,vec2(.01)))||any(greaterThan(uv,vec2(.99)))) break;
        float expected=linear_depth(old.z/old.w);
        float tolerance=.026+.003*expected;
        vec2 pixel=uv*vec2(size())-.5;
        ivec2 first=ivec2(floor(pixel));
        vec4 hdr=vec4(0.);
        for (int j=0;j<4;j++) {
            ivec2 at=first+ivec2(j&1,j>>1);
            if (any(lessThan(at,ivec2(0)))||any(greaterThanEqual(at,size()))) continue;
            vec4 tap=imageLoad(clear_hdr,at);
            if (tap.a<=0.) continue;
            vec2 w=1.-abs(pixel-vec2(at));
            float weight=1.-smoothstep(.5*tolerance,tolerance,abs(tap.a-expected));
            weight*=1.-smoothstep(.035,.065,length(imageLoad(velocity,at).xy));
            hdr+=vec4(tap.rgb,1.)*(weight*w.x*w.y);
        }
        if (hdr.a<.001) break;
        float edge=min(min(uv.x,uv.y),min(1.-uv.x,1.-uv.y));
        return vec4(hdr.rgb/hdr.a*transmittance(p,dir,max(.001,hi-.03),SEGMENT),
            hdr.a*confidence*smoothstep(.01,.085,edge)*(1.-smoothstep(.22,.57,rough)));
    }
    return vec4(0.);
}

vec3 receiver_normal(ivec2 pixel,vec3 p,float depth,vec3 fallback) {
	ivec2 extent=size();
	// Differentiate the homogeneous projection before dividing. Subtracting
	// two absolute positions loses the small edges of nearby flat surfaces.
	vec4 z_axis=f.inverse_clip[2];
	vec3 slope=z_axis.xyz-(p-f.eye.xyz)*z_axis.w;
	float w0=f.inverse_clip[3].w;
	vec3 edges[2];
	for (int i=0;i<2;i++) {
		ivec2 step_xy=ivec2(1-i,i);
		ivec2 a=clamp(pixel-step_xy,ivec2(0),extent-1);
		ivec2 b=clamp(pixel+step_xy,ivec2(0),extent-1);
		float za=texelFetch(depth_map,a,0).r,zb=texelFetch(depth_map,b,0).r;
		vec3 stride=f.inverse_clip[i].xyz*(2./float(extent[i]));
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

struct Receiver {vec3 p;vec3 n;vec3 dir;float depth;float rough;int kind;};
Receiver mirror_at(ivec2 id) {
    vec2 uv=(vec2(id)+.5)/vec2(size());
    float d=texelFetch(depth_map,id,0).x;
    vec4 pane=optical_layer(front_layer,id);
    vec4 nr=texelFetch(normals,id,0);
    vec3 x=normalize(f.inverse_clip[0].xyz),y=-normalize(f.inverse_clip[1].xyz);
    vec3 n=mat3(x,y,cross(x,y))*(nr.xyz*2.-1.);
    float rough=min(nr.a,1.-nr.a)*(255./127.);
    int kind=d>0.?1:0;
    float z=linear_depth(d);
    if (pane.r!=0.&&abs(pane.r)<z) {
        kind=pane.r<0.?2:3;
        n=pane.yzw;
        z=abs(pane.r);
        d=(f.lens.x*f.lens.y/z-f.lens.x)/(f.lens.y-f.lens.x);
        rough=kind==2?.16:.1;
    }
    vec3 point=position(uv,d);
    if (kind==2) {
        ivec3 cell=ivec3(floor(point-f.origin.xyz));
        n=cell_mask(cell)!=0&&texelFetch(surfaces,cell_uv(cell),0).a>.5?vec3(1,0,0):vec3(0,0,1);
    }
    vec3 dir=normalize(point-f.eye.xyz);
    n=normalize(n)*(dot(n,dir)>0.?-1.:1.);
    vec3 reflected=reflect(dir,n);
    vec3 geo=kind==1?receiver_normal(id,point,d,n):n;
    return Receiver(offset_surface(point,geo,reflected,kind==1?.012:.004),n,reflected,z,rough,kind);
}
float mirror_weight(Receiver a,Receiver b) {
    if (a.kind!=b.kind) return 0.;
    float dw=1.-smoothstep(.008,.029+.008*a.depth,abs(a.depth-b.depth));
    return dw*smoothstep(.89,.995,dot(a.n,b.n))*(1.-smoothstep(.05,.18,abs(a.rough-b.rough)));
}
ivec2 half_point(ivec2 id) {
    int t=int(f.temporal.y);
    return min(size()-1,id*2+ivec2(t&1,t>>1));
}
void half_reflection(ivec2 q) {
    if (any(greaterThanEqual(q,imageSize(dense)))) return;
    vec4 value=vec4(0.);
    if (f.quality.z>.5&&f.tracing.y>.5) {
        Receiver r=mirror_at(half_point(q));
        if (r.kind>0&&r.rough<.57&&!affected(r.p)) value=screen_gloss(r.p,r.dir,r.rough);
    }
    imageStore(dense,q,value);
}
ivec2 field_pixel(ivec2 id) {
    return half_point(ivec2((vec2(id)+.5)*vec2(imageSize(dense))/vec2(imageSize(field_gloss))));
}
void outer_reflection(ivec2 q) {
    if (any(greaterThanEqual(q,imageSize(field_gloss)))) return;
    ivec2 pixel=field_pixel(q);
    Receiver r=mirror_at(pixel);
    vec4 result=vec4(0.);
    if (r.kind>0&&r.rough<.48&&(imageLoad(screen_blocks,pixel/16).r&6u)!=0u&&imageLoad(dense,pixel/2).a<.85) {
        float t=.035;
        vec3 filter_color=vec3(1.);
        FieldPoint hit;
        int status=world_walk(r.p,r.dir,28.,true,t,hit,filter_color);
        if (status==0&&t>.045) {
            vec3 point=r.p+r.dir*t;
            vec3 normal=world_normal(point,hit.pitch,r.dir);
            vec3 air_point=point+normal*max(.03,hit.pitch*.73);
            ivec3 c=ivec3(floor(air_point-f.origin.xyz));
            if ((cell_mask(c)&64)!=0&&!affected(point)) {
                vec4 bounce=texelFetch(field,cell_uv(c),0);
                vec3 pigment=hit.material==0u?vec3(.22,.21,.19):texelFetch(material_palette,ivec2(hit.material&63u,hit.material>>6u),0).rgb;
                vec3 light=bounce.rgb/PI+bounce.a*vec3(.11,.15,.19);
                if (f.sun.w>0.&&dot(normal,f.sun.xyz)>0.)
                    light+=f.sunlight.rgb*f.sun.w*dot(normal,f.sun.xyz)*solar_shadow(air_point,f.sun.xyz)*solar_transmission(air_point,SURFACE_SUN)/PI;
                result=vec4(pigment*light*filter_color*exp(-.003*M*t),hit.pitch<.5?.72:.38);
            }
        } else if (status==1) {
            float h=sqrt(max(0.,r.dir.y));
            int x=int(round(h*191.));
            float mu=dot(r.dir,f.sun.xyz);
            vec3 sky=texelFetch(sky_columns,ivec2(x,0),0).rgb*.75*(1.+mu*mu)+texelFetch(sky_columns,ivec2(x,2),0).rgb;
            result=vec4(filter_color*sky*exp(-.003*M*t),.78);
        }
    }
    imageStore(field_gloss,q,result);
}
vec4 software_reflection(ivec2 pixel) {
    Receiver r=mirror_at(pixel);
    if (r.rough>=.57||r.kind==0) return vec4(0.);
    float w=mirror_weight(r,mirror_at(half_point(pixel/2)));
    vec4 screen=imageLoad(dense,pixel/2);
    if (w<.85&&f.tracing.y>.5&&f.quality.z>.5&&!affected(r.p)) screen=screen_gloss(r.p,r.dir,r.rough);
    else screen.a*=w;
    if (screen.a>.85||r.rough>=.48) return screen;
    vec2 uv=(vec2(pixel)+.5)*vec2(imageSize(field_gloss))/vec2(size())-.5;
    vec4 sum=vec4(0.);
    for (int i=0;i<4;i++) {
        ivec2 q=ivec2(floor(uv))+ivec2(i&1,i>>1);
        if (any(lessThan(q,ivec2(0)))||any(greaterThanEqual(q,imageSize(field_gloss)))) continue;
        vec4 off=imageLoad(field_gloss,q);
        if (off.a<=0.) continue;
        vec2 tent=1.-abs(uv-vec2(q));
        float weight=tent.x*tent.y*mirror_weight(r,mirror_at(field_pixel(q)));
        sum+=vec4(off.rgb,1.)*off.a*weight;
    }
    float outside=(1.-screen.a)*(1.-smoothstep(.29,.48,r.rough));
    float coverage=screen.a+outside*sum.a;
    return vec4((screen.rgb*screen.a+outside*sum.rgb)/max(.0001,coverage),coverage);
}

void fill_light(ivec2 pixel,uint bits,float d,float rough);
void shade(ivec2 pixel) {
    if (any(greaterThanEqual(pixel,size()))) return;
    vec2 uv=(vec2(pixel)+.5)/vec2(size());
    float d=texelFetch(depth_map,pixel,0).r;
    uint bits=imageLoad(screen_blocks,pixel/16).r;
    if ((bits>>10u)==0u&&signal_writer(pixel,bits)) {
        float r=texelFetch(normals,pixel,0).a;
        fill_light(pixel,bits,d,min(r,1.-r)*(255./127.));
    }
    if (d<=0.) return;
    vec3 p=position(uv,d);
    vec4 normal=texelFetch(normals,pixel,0);
    vec3 n=normalize(normal.xyz*2.-1.);
    vec3 right=normalize(f.inverse_clip[0].xyz);
    vec3 up=-normalize(f.inverse_clip[1].xyz);
    n=mat3(right,up,cross(right,up))*n;
    vec3 V=normalize(position(uv,1.)-position(uv,0.));
    float rough=min(normal.a,1.-normal.a)*(255./127.);
    vec3 spec=vec3(0.),light=vec3(0.),grazing=vec3(0.);
    vec3 geometric=d>0.?receiver_normal(pixel,p,d,n):n;
    if (d>0.) light=local(p,geometric,n,V,pixel,linear_depth(d),rough,false,spec,grazing);
    vec2 contact=(imageLoad(signals,pixel).x&4u)!=0u?imageLoad(local_light,pixel).rg:vec2(0.,1.);
    vec3 filter_rgb=vec3(1.);
    vec3 start=offset_surface(p,geometric,geometric,.012);
    ivec3 cell=ivec3(floor(start-f.origin.xyz));
    if (d>0.&&f.sun.w>0.) {
        if ((cell_mask(cell)&64)!=0) {
            filter_rgb=solar_transmission(start,SURFACE_SUN);
            if (int(contact.x)==1) filter_rgb*=contact.y;
        } else if (all(greaterThanEqual(cell,ivec3(0)))&&all(lessThan(cell,ivec3(64,3,64)))) {
            filter_rgb=vec3(0.);
        } else filter_rgb=vec3(cloud_path(p,f.sun.xyz).x);
    }
    // Pack grazing RGB in the three spare alpha channels of these full-size maps.
    imageStore(sun_filter,pixel,vec4(filter_rgb,grazing.b));
    imageStore(local_light,pixel,vec4(light,grazing.r));
    imageStore(local_light,pixel+ivec2(0,size().y),vec4(spec,grazing.g));

}

void shade_interface(ivec2 pixel) {
    if (any(greaterThanEqual(pixel,size()))) return;
    vec4 pane=optical_layer(front_layer,pixel);
    if (pane.r==0.) return;
    float d=texelFetch(depth_map,pixel,0).x;
    vec2 uv=(vec2(pixel)+.5)/vec2(size());
    vec3 V=normalize(position(uv,1.)-position(uv,0.));
    uint valid=imageLoad(signals,pixel).x;
    vec4 reflection=(valid&8u)!=0u?imageLoad(interface_gloss,pixel):vec4(0.);
    bool software=f.tracing.x<.5&&f.tracing.z>.5;
    bool front=pane.r!=0.&&abs(pane.r)<linear_depth(d);
    if (software&&front) reflection=software_reflection(pixel);
    if (!software&&f.options.z>.5&&f.quality.z>.5&&pane.r!=0.&&abs(pane.r)<linear_depth(d)) {
        float z=abs(pane.r);
        float receiver_d=f.lens.w>.5?(f.lens.y-z)/(f.lens.y-f.lens.x):(f.lens.x*f.lens.y/z-f.lens.x)/(f.lens.y-f.lens.x);
        vec3 receiver=position(uv,receiver_d);
        vec3 N=normalize(pane.yzw);
        if (pane.r<0.) {
            ivec3 at=ivec3(floor(receiver-f.origin.xyz));
            float direction=cell_mask(at)!=0?texelFetch(surfaces,cell_uv(at),0).a:0.;
            N=direction>.5?vec3(1,0,0):vec3(0,0,1);
        }
        vec3 ray=reflect(-V,N);
        vec4 screen=screen_gloss(receiver+.021*ray,ray,pane.r<0.?.16:.1);
        float coverage=screen.a+(1.-screen.a)*reflection.a;
        reflection=vec4(mix(reflection.rgb,screen.rgb,screen.a/max(.0001,coverage)),coverage);
    }
    if (pane.r!=0.) imageStore(interface_gloss,pixel,reflection);
}

void fill_light(ivec2 pixel,uint bits,float d,float rough) {
    ivec2 address=signal_address(pixel,bits);
    uint valid=imageLoad(signals,pixel).x;
    if ((valid&1u)==0u) imageStore(diffuse,address,vec4(0.));
    if ((valid&2u)!=0u) return;
    vec4 reflection=vec4(0.);
    if (d>0.&&f.tracing.x<.5&&f.tracing.z>.5&&rough<.57) {
        float pane=optical_layer(front_layer,pixel).r;
        if (pane==0.||abs(pane)>=linear_depth(d)) reflection=software_reflection(pixel);
    }
    imageStore(glossy,address,reflection);
}

void resample_edge(ivec2 p) {
    if (any(greaterThanEqual(p,size()))) return;
    uint bits=imageLoad(screen_blocks,p/16).r;
    float a=texelFetch(normals,p,0).w;
    fill_light(p,bits,texelFetch(depth_map,p,0).x,min(a,1.-a)*(255./127.));
}
#include "res://shaders/volume.glslinc"

// A block gets its two leading candidates first. Unclaimed slots enter
// the common pool. Each priority band sees the completed preceding band.
void borrow_column(ivec2 q,uint cutoff) {
    if (any(greaterThanEqual(q,column_count()))) return;
    uvec2 entry=imageLoad(subdivision,q).xy;
    if ((entry.x&0x80000000u)==0u||(entry.x&0x7fffffffu)<cutoff) return;
    uint capacity=min(uint(jobs.xy.length()),uint(f.temporal.z)*uint(((column_count().x+7)/8)*((column_count().y+7)/8)));
    uint index=atomicAdd(jobs.count,0u);
    while (index<capacity) {
        uint old=atomicCompSwap(jobs.count,index,index+1u);
        if (old==index) {
            jobs.xy[index]=uint(q.x)|(uint(q.y)<<16u);
            if ((index&15u)==0u) atomicAdd(jobs.groups,1u);
            imageStore(subdivision,q,uvec4(index+1u,entry.y,0u,0u));
            return;
        }
        index=old;
    }
    imageStore(subdivision,q,uvec4(0u,entry.y,0u,0u));
}
void select_columns(ivec2 block) {
    ivec2 begin=block*8;
    if (any(greaterThanEqual(begin,column_count()))) return;
    uvec2 best=uvec2(0u);
    ivec2 first=begin,second=begin;
    for (int i=0;i<64;++i) {
        ivec2 q=begin+ivec2(i&7,i>>3);
        if (any(greaterThanEqual(q,column_count()))) continue;
        uint merit=imageLoad(subdivision,q).x&0x7fffffffu;
        if (merit>best.x) {second=first;first=q;best=uvec2(merit,best.x);}
        else if (merit>best.y) {second=q;best.y=merit;}
    }
    if (best.x>0u) borrow_column(first,1u);
    if (best.y>0u&&f.temporal.z>=2.) borrow_column(second,1u);
}
// The first water crossing is kept even if two glass surfaces precede it.
// Integrate only the wet interval. Signed length distinguishes an exit
// from an entry and lets the transparent pass reuse the shifted ray.
vec4 integrate_water(ivec2 pixel,vec2 uv,vec4 plane,float distance_to_hit,bool inside) {
    vec3 start=position(uv,1.);
    vec3 dir=normalize(position(uv,0.)-start);
    float slope=f.lens.w>.5?1.:length(start-f.eye.xyz)/f.lens.x;
    float cut=plane.x>0.?max(0.,plane.x-f.lens.x)*slope:distance_to_hit;
    float first=inside?0.:cut;
    float last=inside?min(cut,distance_to_hit):distance_to_hit;
    if (!inside) {
        float other=(optical_layer(back_layer,pixel).r-f.lens.x)*slope;
        if (other>first+.003) last=min(last,other);
        // The injected boundary follows the actual wave, even when it is
        // a few millimetres above the cell's mean water level.
        float cursor=first+.001;
        vec3 inv_dir=1./max(vec3(1.e-6),abs(dir));
        for (int i=0;i<24&&cursor<last;i++) {
            vec3 q=start+cursor*dir;
            float h=water_level(q);
            ivec2 at;
            bool covered=media_cell(q,at);
            if (i>0 && covered && (h<=0.||fract(q.y)>h+.018)) {last=cursor;break;}
            vec3 edge=mix(fract(q),1.-fract(q),greaterThanEqual(dir,vec3(0.)))*inv_dir;
            if (!covered) {last=min(last,cursor+edge.y);break;}
            if (dir.y>1.e-5 && h>0.) edge.y=min(edge.y,max(.001,h-fract(q.y))/dir.y);
            cursor+=min(edge.x,min(edge.y,edge.z))+.0002;
        }
    }
    float length_wet=clamp(last-first,0.,16.);
    if (length_wet<=.0001) return vec4(0.);
    int count=clamp(int(ceil(length_wet*5.)),1,7);
    float step_wet=length_wet/float(count);
    vec3 t=exp(-water_extinction*M*step_wet);
    vec3 sum=vec3(0.),tr=vec3(1.);
    vec3 scatter=vec3(.022,.079,.077)*(1.-t)/water_extinction;
    float cosine=dot(dir,f.sun.xyz);
    for (int i=0;i<count;i++) {
        float center=first+(float(i)+.5)*step_wet;
        vec3 p=start+dir*center;
        ivec3 c=ivec3(floor(p-f.origin.xyz));
        vec3 light=vec3(0.);
        if ((cell_mask(c)&64)!=0) {
            light=texelFetch(field,cell_uv(c),0).rgb/PI;
            vec3 spec,grazing;
            if (f.quality.w>0.) light+=local(p,vec3(0.),vec3(0.),-dir,pixel,f.lens.x+center/slope,.5,true,spec,grazing);
            if (f.sun.w>0.) {
                vec3 sun=solar_transmission(p,AIR_SUN)*solar_shadow(p,f.sun.xyz);
                float ripple=clamp(dot(plane.yw,vec2(1.7,2.3)),-.4,.4);
                light+=f.sunlight.rgb*f.sun.w*sun*phase(cosine,.74)*(1.+ripple*exp(-abs(center-cut)));
            }
        }
        sum+=tr*scatter*light;
        tr*=t;
        if (tr.b<.003) break;
    }
    return vec4(sum,inside?-length_wet:length_wet);
}

void composite(ivec2 pixel) {
    if (any(greaterThanEqual(pixel,size()))) return;
    vec4 hdr=imageLoad(scene,pixel);
    float d=texelFetch(depth_map,pixel,0).r;
    float z=linear_depth(d);
    vec2 uv=(vec2(pixel)+.5)/vec2(size());
    // Opaque depth already masks the sky along each view ray, including under overhangs.
    if (d<=0.&&f.lens.w<.5&&f.options.w>.5&&f.weather.y>.001) {
        vec3 dir=normalize(position(uv,0.)-position(uv,1.));
        vec2 cloud=cloud_path(f.eye.xyz,dir);
        vec3 scatter=mix(vec3(.34,.41,.59),f.sunlight.rgb,cloud.y)*(.015+.79*f.sun.w);
        hdr.rgb=mix(hdr.rgb,scatter,(1.-cloud.x)*smoothstep(.015,.15,dir.y));
        imageStore(scene,pixel,hdr);
    }
    imageStore(clear_hdr,pixel,vec4(hdr.rgb,d>0.?min(65000.,z):0.));
    float length_view=d>0.?length(position(uv,d)-position(uv,1.)):f.lens.z;
    bool in_water=f.lens.w<.5&&fract(f.eye.y)<water_level(f.eye.xyz);
    vec4 crossing=optical_layer(submerged,pixel);
    vec4 wet=vec4(0.);
    if (in_water||crossing.r>0.) {
        wet=integrate_water(pixel,uv,crossing,length_view,in_water);
        if (imageSize(wet_light).x>1) imageStore(wet_light,pixel,wet);
    }
    if (f.air_origin.w<=0.) {
        if (in_water) imageStore(scene,pixel,vec4(wet.rgb+hdr.rgb*exp(water_extinction*M*wet.a),hdr.a));
        return;
    }
    float s=slice_at(length_view);
    vec2 grid=(vec2(pixel)+.5)/f.quality.y-.5;
    vec4 result=vec4(0.);
    float weights=0.;
    ivec2 cell=pixel/int(f.quality.y);
    float center_light=imageLoad(fog,limits_at(cell,1)).y;
    for (int i=0;i<4;i++) {
        ivec2 q=clamp(ivec2(floor(grid))+ivec2(i&1,i>>1),ivec2(0),column_count()-1);
        vec2 w=1.-abs(grid-vec2(q));
        ivec2 center=min(ivec2((vec2(q)+.5)*f.quality.y),size()-1);
        float depth=linear_depth(texelFetch(depth_map,center,0).r);
        float weight=max(.0,w.x*w.y)/(.005+abs(depth-z));
        float luma=imageLoad(fog,limits_at(q,1)).y;
        weight/=1.+4.*abs(luma-center_light)/(.003+center_light+luma);
        result+=prefix_ray(q,length_view)*weight;
        weights+=weight;
    }
    result/=max(.0000001,weights);
    uvec2 selected=imageLoad(subdivision,cell).xy;
    int slot=int(selected.x)-1;
    if (slot>=0) {
        ivec2 sub=pixel/int(.5*f.quality.y)%2;
        int last=int(imageLoad(fine_columns,fine_address(slot,sub,int(f.quality.x))).x);
        s=min(s,float(last));
        vec4 a=imageLoad(fine_columns,fine_address(slot,sub,int(s)));
        vec4 b=imageLoad(fine_columns,fine_address(slot,sub,min(int(s)+1,last)));
        vec2 edge=abs(fract((vec2(pixel)+.5)/f.quality.y)-.5);
        float w=smoothstep(0.,8.,float(selected.y))*(1.-smoothstep(.3,.55,max(edge.x,edge.y)));
        result=mix(result,mix(vec4(0.,0.,0.,1.),mix(a,b,fract(s)),min(1.,length_view/boundary(1.))),w);
    }
    if (slot>=0) result=resolve_slit(pixel,cell,length_view,result);
    result=resolve_smoke(pixel,d,result);
    if (d>0.&&length_view>f.lens.z&&f.origin.w>0.) {
        vec3 dir=normalize(position(uv,0.)-position(uv,1.));
        hdr.rgb=distance_haze(hdr.rgb,dir,length_view-f.lens.z);
    }
    vec3 final_color=result.rgb+result.a*hdr.rgb;
    if (in_water) final_color=wet.rgb+final_color*exp(water_extinction*M*wet.a);
    imageStore(scene,pixel,vec4(final_color,hdr.a));
}
void finish_pixel(ivec2 pixel) {
    if (any(greaterThanEqual(pixel,size()))) return;
    imageStore(velocity,pixel,texelFetch(movement,pixel,0));
    vec4 hdr=imageLoad(scene,pixel);
    float d=texelFetch(depth_map,pixel,0).r;
    vec2 uv=(vec2(pixel)+.5)/vec2(size());
    if (all(equal(pixel%4,ivec2(1)))) {
        vec3 p=position(uv,d);
        ivec3 q=ivec3(floor(p-f.origin.xyz));
        bool known=(cell_mask(q)&64)!=0||(world_point(p).flags&1u)!=0u;
        imageStore(physical,pixel/4,vec4(hdr.rgb,float(known)));
    }
    // Keep display-only fill out of reflection history, room captures,
    // the world probes and the illumination of airborne particles.
    if (d>0.&&(f.climate.w>0.||f.inspection.w>0.)) {
        vec3 p=position(uv,d);
        vec3 right=normalize(f.inverse_clip[0].xyz);
        vec3 up=-normalize(f.inverse_clip[1].xyz);
        vec3 n=mat3(right,up,cross(right,up))*normalize(texelFetch(normals,pixel,0).xyz*2.-1.);
        vec3 delta=p-f.inspection.xyz;
        float lamp=f.inspection.w*(1.-smoothstep(1.,7.,length(delta.xz)))*step(abs(delta.y-.38),.62);
        vec3 geometric=receiver_normal(pixel,p,d,n);
        ivec3 c=ivec3(floor(p+.035*geometric-f.origin.xyz));
        float sky=(cell_mask(c)&64)!=0?texelFetch(field,cell_uv(c),0).a:0.;
        ivec3 surface=ivec3(floor(p-.035*geometric-f.origin.xyz));
        vec4 tint=vec4(0.);
        if (all(greaterThanEqual(surface,ivec3(0)))&&all(lessThan(surface,ivec3(64,3,64))))
            tint=texelFetch(surfaces,cell_uv(surface),0);
        float diffuse=max(0.,dot(n,normalize(vec3(-3.2,7.2,1.65)-delta*lamp)));
        float amount=(1.-sky)*f.climate.w*(.13+.16*diffuse)+lamp*(.19+.54*diffuse);
        vec3 hue=hdr.rgb/(.045+max(hdr.r,max(hdr.g,hdr.b)));
        vec3 base=mix(.24*hue,tint.rgb,.54*tint.a);
        hdr.rgb+=max(base,vec3(.035))*vec3(.77,.89,1.)*amount;
        imageStore(scene,pixel,hdr);
    }
}
shared uint tile_flags,nearest_z,farthest_z,gloss_min,gloss_max;
uint tile_count() {ivec2 n=imageSize(screen_blocks);return uint(n.x*n.y);}
void queue_tile(int queue,ivec2 tile) {
    uint slot=atomicAdd(lists.args[queue].w,1u);
    uint limit=tile_count();
    if (queue==4) limit=min(limit,uint(imageSize(screen_blocks).x*((imageSize(glossy).y-imageSize(light_guide).y)/16)));
    if (slot>=limit) return;
    lists.tiles[uint(queue)*tile_count()+slot]=uint(tile.x)|(uint(tile.y)<<16u);
    atomicMax(lists.args[queue].x,min(65535u,slot+1u));
    if(slot>=65535u) atomicMax(lists.args[queue].y,slot/65535u+1u);
    if (queue==4) {
        uint mask=imageLoad(screen_blocks,tile).x;
        imageStore(screen_blocks,tile,uvec4(mask|((slot+1u)<<10u)));
        int w=imageSize(screen_blocks).x;
        imageStore(edge_map,tile,vec4(float(int(slot)%w*16),float(int(slot)/w*16+imageSize(light_guide).y),0.,0.));
    }
}
ivec2 queued_tile() {
    uint code=lists.tiles[uint(stage.y)*tile_count()+gl_WorkGroupID.x+65535u*gl_WorkGroupID.y];
    return ivec2(code&65535u,code>>16u);
}
void mark_block(ivec2 tile) {
    if (any(greaterThanEqual(tile,imageSize(screen_blocks)))) return;
    if (gl_LocalInvocationIndex==0u) {
        tile_flags=0u;nearest_z=0u;farthest_z=floatBitsToUint(1.);
        gloss_min=floatBitsToUint(1.);gloss_max=0u;
    }
    barrier();
    uint bits=0u;
    for (int j=0;j<2;++j) for (int i=0;i<2;++i) {
        ivec2 q=tile*16+ivec2(gl_LocalInvocationID.xy)+8*ivec2(i,j);
        if (any(greaterThanEqual(q,size()))) continue;
        imageStore(signals,q,uvec4(0u));
        float d=texelFetch(depth_map,q,0).x;
        vec4 nr=texelFetch(normals,q,0);
        float rough=min(nr.a,1.-nr.a)*(255./127.);
        if (((q.x|q.y)&1)==0) imageStore(light_guide,q/2,vec4(nr.xyz*2.-1.,d>0.?linear_depth(d):0.));
        if (d>0.) {
            bits|=1u;
            atomicMax(nearest_z,floatBitsToUint(d));
            atomicMin(farthest_z,floatBitsToUint(d));
            atomicMin(gloss_min,floatBitsToUint(rough));
            atomicMax(gloss_max,floatBitsToUint(rough));
            if (rough<.64) bits|=2u;
            for(int k=0;k<2;k++) {
                ivec2 adj=max(ivec2(0),q-ivec2(k,1-k));
                float z=texelFetch(depth_map,adj,0).x;
                vec3 normal=texelFetch(normals,adj,0).xyz*2.-1.;
                if (dot(normal,nr.xyz*2.-1.)<.955||abs(linear_depth(d)-linear_depth(z))>.012+.012*linear_depth(d)) bits|=32u;
            }
            if (((q.x|q.y)&3)==0 && affected(position((vec2(q)+.5)/vec2(size()),d))) bits|=64u;
        } else bits|=128u;
        if (optical_layer(front_layer,q).x!=0.) bits|=4u;
    }
    atomicOr(tile_flags,bits);
    barrier();
    if (gl_LocalInvocationIndex!=0u) return;
    bits=tile_flags;
    if (f.inspection.w>0.||f.climate.w>0.) bits|=8u;
    if (f.climate.z>0.&&imageLoad(dense_tiles,tile).x!=0u) bits|=16u;
    if ((bits&1u)!=0u) {
        float near_z=linear_depth(uintBitsToFloat(nearest_z)),far_z=linear_depth(uintBitsToFloat(farthest_z));
        bool lamps=false;
        for (int k=depth_bin(near_z);k<=depth_bin(far_z)&&f.quality.w>0.;k++) {
            if (any(notEqual(imageLoad(clusters,ivec2(tile.x/4,tile.y/4*16+k)).xy,uvec2(0u)))) {lamps=true;break;}
        }
        if (lamps) bits|=256u;
        if (uintBitsToFloat(gloss_min)<.24||uintBitsToFloat(gloss_max)-uintBitsToFloat(gloss_min)>.18) bits|=512u;
        if (near_z<32.&&(lamps||f.sun.w>0.)) queue_tile(0,tile);
    }
    if ((bits&6u)!=0u) queue_tile(1,tile);
    if ((bits&16u)!=0u) queue_tile(2,tile);
    if ((bits&4u)!=0u) queue_tile(3,tile);
    imageStore(screen_blocks,tile,uvec4(bits));
    imageStore(edge_map,tile,vec4(-1.));
}
void classify_edge(ivec2 tile) {
    if (any(greaterThanEqual(tile,imageSize(screen_blocks)))) return;
    uint bits=imageLoad(screen_blocks,tile).r;
    if ((bits&1u)==0u||(bits>>10u)!=0u) return;
    int rank=(bits&(4u|32u|128u|512u))!=0u?2:((bits&(16u|64u|256u))!=0u?1:0);
    if (rank==stage.y) queue_tile(4,tile);
}
void owner_at(ivec2 p) {
    if (any(greaterThanEqual(p,size()))) return;
    uint bits=imageLoad(screen_blocks,p/16).x;
    uint owner=0u;
    if ((bits&1u)!=0u) {
        float d=texelFetch(depth_map,p,0).r;
        if (d>0.&&linear_depth(d)<32.) {
            vec3 point=position((vec2(p)+.5)/vec2(size()),d);
            vec3 right=normalize(f.inverse_clip[0].xyz),up=-normalize(f.inverse_clip[1].xyz);
            vec3 n=mat3(right,up,cross(right,up))*normalize(texelFetch(normals,p,0).xyz*2.-1.);
            ivec3 cell=ivec3(floor(point+.026*n-f.origin.xyz));
            float score=max(0.,dot(n,f.sun.xyz))*f.sun.w;
            if ((cell_mask(cell)&64)==0) score=0.;
            else score*=texelFetch(field,cell_uv(cell),0).a;
            owner=score>.003?1u:0u;
            int slice=depth_bin(linear_depth(d));
            ivec2 sector=ivec2(p.x/64,p.y/64*16+slice);
            uvec2 ids=imageLoad(clusters,sector).xy;
            uvec4 candidates=projected_lamps(p,slice,sector,ids);
            uvec2 allowed=(cell_mask(cell)&64)!=0?imageLoad(cell_lamps,cell_uv(cell)).xy:uvec2(0u);
            for (int j=0;j<4;j++) {
                int id=int(candidates[j])-1;
                if (id<0||id>=int(f.quality.w)) continue;
                if ((allowed[id/32]&(1u<<uint(id&31)))==0u) continue;
                vec4 lamp=f.lamps[2*id],color=f.lamps[2*id+1];
                vec3 delta=lamp.xyz-point;
                float r=length(delta);
                if (r>=lamp.w||r<.035) continue;
                float weight=dot(color.rgb,vec3(.21,.72,.07))*color.w*max(0.,dot(delta/r,n))*pow(1.-r/lamp.w,2.)/(r*r+lamp.w*lamp.w/144.);
                if (weight>max(.003,score)) {owner=uint(id+2);score=weight;}
            }
        }
    }
    imageStore(signals,p,uvec4(0u,owner,0u,0u));
}

void remap_screen(ivec2 p) {
    if (any(greaterThanEqual(p,size()))) return;
    ivec2 dims=imageSize(previous_hdr);
    vec2 uv=(vec2(p)+.5)*vec2(dims)/vec2(size())-.5;
    ivec2 anchor=clamp(ivec2(round(uv)),ivec2(0),dims-1);
    vec4 center=imageLoad(previous_hdr,anchor);
    vec3 total=vec3(0.);
    float area=0.;
    for (int i=0;i<4;i++) {
        ivec2 q=ivec2(floor(uv))+ivec2(i&1,i>>1);
        vec2 w=1.-abs(vec2(q)-uv);
        vec4 sample_hdr=imageLoad(previous_hdr,clamp(q,ivec2(0),dims-1));
        float weight=w.x*w.y*(1.-smoothstep(.005,.018+.002*center.w,abs(sample_hdr.w-center.w)));
        total+=sample_hdr.rgb*weight;
        area+=weight;
    }
    imageStore(clear_hdr,p,vec4(total/max(.001,area),center.w));
    imageStore(velocity,p,imageLoad(previous_motion,anchor));
}

void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    if (stage.x==6||stage.x==19||stage.x==24||stage.x==26||stage.x==29) {
        uint slot=gl_WorkGroupID.x+65535u*gl_WorkGroupID.y;
        if (slot>=lists.args[stage.y].w) return;
        if (stage.x==29&&slot>=uint(imageSize(screen_blocks).x*((imageSize(glossy).y-imageSize(light_guide).y)/16))) return;
    }
    if (family==0) {
        if (stage.x==0) reduce_depth(p);
        if (stage.x==15) mark_block(ivec2(gl_WorkGroupID.xy));
        if (stage.x==20) remap_screen(p);
        if (stage.x==28) classify_edge(p);
    } else if (family==1) {
        if (stage.x==1) cluster(p);
        if (stage.x==2) shade(p);
        if (stage.x==6) {
            ivec2 base=queued_tile()*16+ivec2(gl_LocalInvocationID.xy);
            for(int k=0;k<4;k++) owner_at(base+8*ivec2(k&1,k>>1));
        }
        if (stage.x==13) sweep_sun(p);
        if (stage.x==14) integrate_lamp(p);
        if (stage.x==21) light_cells(p);
        if (stage.x==22) refine_lights(p);
    } else if (family==2) {
        if (stage.x==24) half_reflection(queued_tile()*8+ivec2(gl_LocalInvocationID.xy));
        if (stage.x==25) outer_reflection(p);
        if (stage.x==26||stage.x==29) {
            ivec2 base=queued_tile()*16+ivec2(gl_LocalInvocationID.xy);
            for(int k=0;k<4;k++) {
                ivec2 pixel=base+8*ivec2(k&1,k>>1);
                if(stage.x==26) shade_interface(pixel);
                else resample_edge(pixel);
            }
        }
    } else if (family==3) {
        if (stage.x==23) project_beam(p);
        if (stage.x==27) borrow_column(p,uint(stage.y));
        if (stage.x==12&&all(lessThan(p,imageSize(fog)))) imageStore(history,p,imageLoad(fog,p));
        if (stage.x==11) select_columns(p);
        if (stage.x==10) air_table(p);
        if (stage.x==9) bake_brick();
        if (stage.x==8) clouds(p);
        if (stage.x==16) prepare_medium(p);
        if (stage.x==17) rank_columns(p);
        if (stage.x==18&&p.y==0) project_smoke(p.x);
        if (stage.x==19) sample_smoke(queued_tile()*8+ivec2(gl_LocalInvocationID.xy));
        if (stage.x==3) integrate(p,false);
        if (stage.x==7) {
            uint index=16u*gl_WorkGroupID.x+gl_LocalInvocationIndex/4u;
            if (index>=jobs.count) return;
            uint q=jobs.xy[index];
            integrate(ivec2(q&65535u,q>>16u)*2+ivec2(gl_LocalInvocationIndex&1u,(gl_LocalInvocationIndex>>1u)&1u),true);
        }
    } else if (family==4) {
        if (stage.x==4) composite(p);
        if (stage.x==5) finish_pixel(p);
    }
}
