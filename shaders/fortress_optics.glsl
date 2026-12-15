#[compute]
#version 450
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
layout(rgba16f,set=0,binding=10) readonly uniform image2D history;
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
    vec4 origin;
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
} f;
layout(set=0,binding=19,std430) buffer Shadows {uint cache[];};
layout(set=0,binding=20,rgba16f) writeonly uniform image2D sun_filter;
layout(set=0,binding=21,rgba16f) readonly uniform image2D beam;
layout(set=0,binding=22,r32ui) uniform uimage2D subdivision;
layout(set=0,binding=23,rgba16f) uniform image2D fine_columns;
layout(set=0,binding=24,std430) buffer Allocation {uint next_column;};
layout(set=0,binding=25) uniform sampler2D solar_depth;
layout(set=0,binding=26) uniform sampler2D lamp_depth;
layout(set=0,binding=27) uniform sampler2D front_layer;
layout(set=0,binding=28) uniform sampler2D back_layer;
layout(set=0,binding=29,rgba16f) uniform image2D interface_gloss;
layout(set=0,binding=30,rgba16f) uniform image2D cloud_map;
layout(set=0,binding=31,rgba32f) uniform image2D omitted;
layout(set=0,binding=32) uniform sampler2D residual;
layout(set=0,binding=33,r16f) uniform image2D bricks;
layout(set=0,binding=34) uniform sampler2D moving_sun;
layout(set=0,binding=35) uniform sampler2D moving_lamps;
layout(set=0,binding=36) uniform sampler2D sky_columns;
layout(set=0,binding=37,rgba16f) uniform image2D aerial;
layout(push_constant,std430) uniform Pass {ivec4 stage;};
const float PI=3.14159265;
const float M=3.2;
ivec2 size() {return imageSize(clear_hdr);}
ivec2 column_count() {return imageSize(fog)/ivec2(8,int(f.quality.x)/8);}
ivec2 atlas(ivec2 p,int slice) {return p+column_count()*ivec2(slice&7,slice>>3);}
float linear_depth(float d) {
    return f.lens.w>.5?mix(f.lens.y,f.lens.x,d):f.lens.x*f.lens.y/mix(f.lens.x,f.lens.y,d);
}
vec3 position(vec2 uv,float depth) {
    vec4 p=f.inverse_clip*vec4(uv*2.-1.,depth,1.);
    return p.xyz/p.w;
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
float density(vec3 p) {
    if (f.air_origin.w<.5) return 0.;
    ivec2 uv;
    if (!media_cell(p,uv)) return .003*M;
    vec4 gas=texelFetch(air,uv,0);
    vec4 meta=texelFetch(events,uv+ivec2(0,1120),0);
    if (fract(p.y)<meta.g) return 0.;
    float sigma=mix(gas.x,gas.y,f.weather.w);
    if (meta.b<1.||meta.b>f.climate.z) return sigma+gas.w;
    vec2 m=modulation(p,meta);
    for (int j=0;j<5;++j) sigma+=texelFetch(events,uv+ivec2(0,224*j),0).a*(m.x+gradient[j]*m.y);
    return sigma;
}
// March paired cell faces. Reachable sky must be explicitly present in
// the uncut field. Undefined neighbours and shut leaves cannot emit light.
vec3 transmittance(vec3 p,vec3 L,float distance,bool solar) {
    vec3 rel=p-f.origin.xyz;
    ivec3 c=ivec3(floor(rel)),step_dir=ivec3(sign(L));
    int bits=cell_mask(c);
    if ((bits&64)==0) return vec3(0.);
    vec3 dt=1./max(abs(L),vec3(.00001));
    vec3 edge=mix(fract(rel),1.-fract(rel),step(vec3(0.),L))*dt;
    float previous=0.,tau=0.;
    vec3 tint=vec3(1.);
    for (int i=0;i<24;++i) {
        int axis=edge.x<edge.y?(edge.x<edge.z?0:2):(edge.y<edge.z?1:2);
        float t=min(edge[axis],distance);
        tau+=density(p+L*((previous+t)*.5))*(t-previous);
        if (!solar&&t>=distance) return tint*exp(-tau);
        if (solar&&texelFetch(field,cell_uv(c),0).a>.96&&(bits&16)!=0) return tint*exp(-tau)*cloud_path(p,L).x;
        if (t>=distance) break;
        previous=t;
        int side=(axis==0?0:axis==2?2:4)+int(step_dir[axis]<0);
        edge[axis]+=dt[axis];
        c[axis]+=step_dir[axis];
        int other=cell_mask(c);
        if ((bits&(1<<side))==0||(other&(1<<(side^1)))==0) break;
        vec4 pane=texelFetch(surfaces,cell_uv(c),0);
        if (pane.a>.25&&pane.a<.75) {
            if (axis!=(pane.a>.5?0:2)) return vec3(0.);
            float plane=(float(c[axis])+.5-rel[axis])/L[axis];
            vec3 hit=fract(rel+L*plane);
            vec2 st=vec2(axis==0?hit.z:hit.x,hit.y/.76);
            if (any(lessThan(st,vec2(.1)))||any(greaterThan(st,vec2(.9)))||
                abs(abs(st.x-.5)-.1667)<.019||abs(st.y-.5)<.02) return vec3(0.);
            tint*=pow(mix(vec3(.82),pane.rgb,.3),vec3(1./max(.3,abs(L[axis]))));
        }
        bits=other;
    }
    return vec3(0.);
}
// Off-screen and moving occluders share the same light-space coordinates.
float page_visibility(vec3 p,vec3 L,float distance,int source) {
    if (f.options.y<.5||source>=int(f.options.x)) return 1.;
    if (source<0) {
        vec3 right=normalize(cross(L,abs(L.y)<.95?vec3(0,1,0):vec3(1,0,0)));
        vec3 offset=p-f.page.xyz;
        vec2 uv=.5+vec2(dot(right,offset),dot(cross(L,right),offset))*(.5/f.page.w);
        if (any(lessThan(uv,vec2(.003)))||any(greaterThanEqual(uv,vec2(.997)))) return 1.;
        float ref=.5-dot(offset,L)/32.-.00063;
        float weight=0.;
        for (int j=0;j<4;++j) {
            vec2 tap=uv+(vec2(j&1,j>>1)-.5)/512.;
            weight+=.25*step(ref,min(textureLod(solar_depth,tap,0.).x,textureLod(moving_sun,tap,0.).x));
        }
        return weight;
    }
    vec3 a=abs(L);
    int axis=a.x>a.y?(a.x>a.z?0:2):(a.y>a.z?1:2);
    int face=axis*2+int(L[axis]>0.);
    vec2 uv=.5-.5*(axis==0?L.yz:(axis==1?L.xz:L.xy))/a[axis];
    int side=source<2?256:128;
    ivec2 start=ivec2(face*side,128*(source+min(2,source)));
    ivec2 tap=start+clamp(ivec2(uv*side),ivec2(0),ivec2(side-1));
    float z=min(texelFetch(lamp_depth,tap,0).r,texelFetch(moving_lamps,tap/2,0).r)*f.lamps[2*source].w;
    return smoothstep(-.012,.012,z+.009+distance/float(side)-distance);
}
// The ray pass owns allocation and retirement. Both receiver passes
// request unresolved pages using the same stable light slot and stamp.
float traced_shadow(vec3 p,vec3 L,float distance,int source,bool volume) {
    if (f.tracing.x<.5||source>=12) return 1.;
    vec2 uv;
    int face=-1,owner=0;
    float z=distance,texel=distance/64.;
    if (source>=0) {
        vec3 a=abs(L);
        int axis=a.x>a.y?(a.x>a.z?0:2):(a.y>a.z?1:2);
        owner=int(f.keys[source].x);
        face=owner*6+2*axis+int(L[axis]>0.);
        uv=-(axis==0?L.yz:(axis==1?L.xz:L.xy))/a[axis];
    } else {
        if (volume) {
            ivec3 q=ivec3(floor(p*vec3(4.,2.,4.))-floor(f.tracing.yzw*vec3(4.,2.,4.)))+ivec3(16,3,16);
            if (all(greaterThanEqual(q,ivec3(0)))&&all(lessThan(q,ivec3(32,6,32)))) {
                vec4 tap=imageLoad(beam,ivec2(q.x,q.z+q.y*32));
                if (tap.a>0.) return tap.r;
            }
        }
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
    }
    uint stamp=uint(f.keys[owner].w);
    if (face<0||stamp==0u) return 1.;
    ivec2 xy=clamp(ivec2((uv+1.)*64.),ivec2(0),ivec2(127));
    int page=face*256+xy.y/8*16+xy.x/8;
    if (cache[4*page]!=stamp) {
        atomicExchange(cache[4*page+1],stamp);
        atomicAdd(cache[4*page+2],volume?1u:3u);
        return 1.;
    }
    float recorded=uintBitsToFloat(cache[76*256*4+page*64+(xy.y%8)*8+xy.x%8]);
    return recorded<0.?1.:smoothstep(-.35*texel,.35*texel,recorded+.009+.62*texel-z);
}

float cached_shadow(vec3 p,vec3 L,float distance,int source,bool volume) {
    if (f.options.y<.5) return 1.;
    return min(page_visibility(p,L,distance,source),traced_shadow(p,L,distance,source,volume));
}
int depth_bin(float z) {
    float t=f.lens.w>.5?z/f.lens.y:log2(1.+z)/log2(1.+f.lens.y);
    return clamp(int(t*16.),0,15);
}
void cluster(ivec2 id) {
    if (any(greaterThanEqual(id,imageSize(clusters)))) return;
    int layer=id.y%16;
    vec2 uv=(vec2(id.x,id.y/16)+.5)*64./vec2(size());
    float t=(float(layer)+.5)/16.;
    float z=f.lens.w>.5?f.lens.y*t:exp2(t*log2(1.+f.lens.y))-1.;
    float d=f.lens.w>.5?1.-t:(f.lens.x*f.lens.y/max(z,.001)-f.lens.x)/(f.lens.y-f.lens.x);
    vec3 p=position(uv,d);
    float radius=length(p-position(uv+32./vec2(size()),d))+
        (f.lens.w>.5?f.lens.y/32.:(z+1.)*(exp2(log2(1.+f.lens.y)/32.)-1.));
    vec3 spill=vec3(0.);
    float scores[8];
    uint ids[8];
    for (int i=0;i<8;++i) {scores[i]=0.;ids[i]=0u;}
    for (int i=0;i<int(f.quality.w);++i) {
        vec4 lamp=f.lamps[2*i],power=f.lamps[2*i+1];
        float r=length(p-lamp.xyz);
        if (r>lamp.w+radius) continue;
        float score=dot(power.rgb,vec3(.21,.72,.07))*power.w/(.04+r*r);
        uint index=uint(i+1);
        for (int j=0;j<8;++j) if (score>scores[j]) {
            float old=scores[j]; scores[j]=score; score=old;
            uint tmp=ids[j]; ids[j]=index; index=tmp;
        }
        if (index!=0u) {
            vec4 dropped=f.lamps[2*index-2],flux=f.lamps[2*index-1];
            vec3 delta=dropped.xyz-p;
            float length_to=max(.01,length(delta));
            if (length_to<dropped.w)
                spill+=flux.rgb*flux.w*transmittance(p,delta/length_to,length_to,false)*
                    pow(1.-length_to/dropped.w,2.)/(.04+length_to*length_to);
        }
    }
    uvec4 packed=uvec4(0u);
    for (int i=0;i<8;i++) packed[i/4]|=ids[i]<<(8*(i%4));
    imageStore(clusters,id,packed);
    ivec3 c=ivec3(floor(p-f.origin.xyz));
    int cell=(c.x&63)+64*(c.z&63)+4096*c.y;
    imageStore(omitted,id,vec4(spill*.25/PI,float(cell)));
}
float phase(float cosine,float g) {
    return (1.-g*g)/(4.*PI*pow(max(.0001,1.+g*g-2.*g*cosine),1.5));
}
vec3 local(vec3 p,vec3 n,vec3 view,ivec2 pixel,float depth,float rough,bool volume,out vec3 spec) {
    spec=vec3(0.);
    ivec2 index=ivec2(pixel.x/64,pixel.y/64*16+depth_bin(depth));
    uvec2 ids=imageLoad(clusters,index).xy;
    vec3 sum=vec3(0.);
    ivec3 c=ivec3(floor(p-f.origin.xyz));
    if ((cell_mask(c)&64)!=0) {
        vec4 extra=imageLoad(omitted,index);
        int cell=(c.x&63)+64*(c.z&63)+4096*c.y;
        if (int(extra.w)==cell) sum=extra.rgb;
        sum+=texelFetch(residual,cell_uv(c),0).rgb;
    }
    for (int i=0;i<(volume?2:8);++i) {
        int slot=int((ids[i/4]>>(8*(i%4)))&255u)-1;
        if (slot<0) break;
        vec4 lamp=f.lamps[slot*2],color=f.lamps[slot*2+1];
        vec3 v=lamp.xyz-p;
        float r=max(.012,length(v));
        if (r>=lamp.w) continue;
        vec3 L=v/r;
        float nl=volume?1.:max(0.,dot(n,L));
        if (nl<=0.) continue;
        vec3 attenuation=transmittance(p,L,max(.001,r-.015),false);
        if (max(attenuation.x,max(attenuation.y,attenuation.z))==0.) continue;
        float vis=cached_shadow(p,L,r,slot,volume);
        if (!volume) {
            vec2 contact=imageLoad(local_light,pixel).rg;
            if (int(contact.x)==slot+2) vis=min(vis,contact.y);
        }
        vec3 power=color.rgb*color.w*vis*attenuation*pow(1.-r/lamp.w,2.)/(.04+r*r);
        if (volume) {sum+=power*phase(dot(L,-view),.35);continue;}
        sum+=power*nl/PI;
        float nv=max(.01,dot(n,view));
        vec3 h=normalize(view+L);
        float nh=max(0.,dot(n,h)),a=max(.003,rough*rough);
        float denom=nh*nh*(a*a-1.)+1.;
        float distribution=a*a/(PI*denom*denom);
        float k=(rough+1.)*(rough+1.)*.125;
        spec+=power*distribution*nl/(4.*mix(nv,1.,k)*mix(nl,1.,k));
    }
    return sum;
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
    float lo=.012,hi=lo;
    for (int i=0;i<22;i++) {
        hi+=.029*(1.+.34*float(i));
        vec4 clip=f.clip*vec4(p+dir*hi,1.);
        vec2 uv=clip.xy/clip.w*.5+.5;
        if (clip.w<=0.||any(lessThan(uv,vec2(.002)))||any(greaterThan(uv,vec2(.998)))) break;
        ivec2 xy=ivec2(uv*vec2(size()));
        float sampled=texelFetch(depth_map,xy,0).r;
        float dz=linear_depth(clip.z/clip.w)-linear_depth(sampled);
        if (sampled<=0.||dz<0.) {lo=hi; continue;}
        if (dz>.3) break;
        for (int j=0;j<5;++j) {
            float mid=.5*(hi+lo);
            clip=f.clip*vec4(p+dir*mid,1.);
            uv=clip.xy/clip.w*.5+.5;
            xy=clamp(ivec2(uv*vec2(size())),ivec2(0),size()-1);
            float scene_depth=texelFetch(depth_map,xy,0).r;
            if (clip.z/clip.w>scene_depth) lo=mid; else hi=mid;
        }
        vec3 hit=p+dir*hi;
        if (affected(hit)) break;
        vec4 old=f.previous_clip*vec4(hit,1.);
        uv=old.xy/old.w*.5+.5;
        if (old.w<=0.||any(lessThan(uv,vec2(.01)))||any(greaterThan(uv,vec2(.99)))) break;
        xy=ivec2(uv*vec2(size()));
        vec4 hdr=imageLoad(clear_hdr,xy);
        float expected=linear_depth(old.z/old.w);
        if (hdr.a<=0.||abs(hdr.a-expected)>.026+.003*expected||length(imageLoad(velocity,xy).xy)>.05) break;
        float edge=min(min(uv.x,uv.y),min(1.-uv.x,1.-uv.y));
        return vec4(hdr.rgb*transmittance(p,dir,max(.001,hi-.03),false),
            smoothstep(.01,.085,edge)*(1.-smoothstep(.22,.57,rough)));
    }
    return vec4(0.);
}

void shade(ivec2 pixel) {
    if (any(greaterThanEqual(pixel,size()))) return;
    vec2 uv=(vec2(pixel)+.5)/vec2(size());
    float d=texelFetch(depth_map,pixel,0).r;
    vec3 p=position(uv,d);
    vec4 normal=texelFetch(normals,pixel,0);
    vec3 n=normalize(normal.xyz*2.-1.);
    vec3 right=normalize(f.inverse_clip[0].xyz);
    vec3 up=-normalize(f.inverse_clip[1].xyz);
    n=mat3(right,up,cross(right,up))*n;
    vec3 V=normalize(position(uv,1.)-position(uv,0.));
    float rough=min(normal.a,1.-normal.a)*127./63.;
    vec3 spec=vec3(0.),light=vec3(0.);
    if (d>0.) light=local(p+n*.024,n,V,pixel,linear_depth(d),rough,false,spec);
    vec2 contact=imageLoad(local_light,pixel).rg;
    vec3 filter_rgb=vec3(1.);
    vec3 start=p+n*.026;
    ivec3 cell=ivec3(floor(start-f.origin.xyz));
    if (d>0.&&dot(n,f.sun.xyz)>0.&&f.sun.w>0.) {
        if ((cell_mask(cell)&64)!=0) {
            filter_rgb=transmittance(start,f.sun.xyz,16.,true);
            if (int(contact.x)==1) filter_rgb*=contact.y;
        } else if (all(greaterThanEqual(cell,ivec3(0)))&&all(lessThan(cell,ivec3(64,3,64)))) {
            filter_rgb=vec3(0.);
        } else filter_rgb=vec3(cloud_path(p,f.sun.xyz).x);
    }
    imageStore(sun_filter,pixel,vec4(filter_rgb,1.));
    vec4 pane=texelFetch(front_layer,pixel,0);
    vec4 reflection=imageLoad(interface_gloss,pixel);
    if (f.options.z>.5&&f.quality.z>.5&&pane.r!=0.&&abs(pane.r)<linear_depth(d)) {
        float z=abs(pane.r);
        float receiver_d=f.lens.w>.5?(f.lens.y-z)/(f.lens.y-f.lens.x):(f.lens.x*f.lens.y/z-f.lens.x)/(f.lens.y-f.lens.x);
        vec3 receiver=position(uv,receiver_d);
        vec3 N=pane.yzw;
        if (pane.r<0.) {
            ivec3 at=ivec3(floor(receiver-f.origin.xyz));
            float direction=cell_mask(at)!=0?texelFetch(surfaces,cell_uv(at),0).a:0.;
            N=direction>.5?vec3(1,0,0):vec3(0,0,1);
        }
        vec3 ray=reflect(-V,N);
        vec4 screen=screen_gloss(receiver+.021*ray,ray,pane.r<0.?.16:.1);
        reflection=mix(reflection,vec4(screen.rgb,1.),screen.a);
    }
    imageStore(interface_gloss,pixel,reflection);
    if (f.tracing.x<.5&&f.tracing.y>.5&&f.quality.z>.5&&d>0.&&rough<.57&&!affected(p)) {
        imageStore(glossy,pixel,screen_gloss(start,reflect(-V,n),rough));
    }
    imageStore(local_light,pixel,vec4(light,1.));
    imageStore(local_light,pixel+ivec2(0,size().y),vec4(spec,1.));

}
ivec2 fine_address(int slot,ivec2 quadrant,int slice) {
    int index=slot*4+quadrant.y*2+quadrant.x;
    return ivec2(index%512,index/512*int(f.quality.x)+slice);
}
void integrate(ivec2 id,bool fine) {
    ivec2 parent=fine?id/2:id;
    if (any(greaterThanEqual(parent,column_count()))) return;
    int slot=-1;
    if (fine) {
        slot=int(imageLoad(subdivision,parent).x)-1;
        if (slot<0) return;
    }
    float pitch=f.quality.y/(fine?2.:1.);
    ivec2 pixel=min(size()-1,ivec2((vec2(id)+.5)*pitch));
    bool detail=false;
    float far_depth=0.,near_depth=f.lens.y;
    // The hierarchy stores conservative min and max reversed Z.
    ivec2 first=ivec2(vec2(id)*pitch)/4;
    ivec2 last=min(size()-1,ivec2(vec2(id+1)*pitch)-1)/4;
    for (int y=first.y;y<=last.y;++y) for (int x=first.x;x<=last.x;++x) {
        vec2 z=imageLoad(hierarchy,ivec2(x,y+(size().y+1)/2)).rg;
        far_depth=max(far_depth,linear_depth(z.x));
        near_depth=min(near_depth,linear_depth(z.y));
    }
    detail=far_depth-near_depth>max(.055,.08*near_depth);
    vec2 uv=(vec2(pixel)+.5)/vec2(size());
    vec3 start=position(uv,1.);
    vec3 dir=normalize(position(uv,0.)-start);
    float end_at=f.lens.w>.5?far_depth:far_depth*length(start-f.eye.xyz)/f.lens.x;
    vec3 S=vec3(0.);
    float T=1.;
    for (int i=0;i<int(f.quality.x);++i) {
        float lo=boundary(float(i)),hi=boundary(float(i+1)),mid=(lo+hi)*.5;
        ivec2 dst=fine?fine_address(slot,id%2,i):atlas(id,i);
        if (lo>end_at||T<.003||f.air_origin.w<.5) {
            if (fine) imageStore(fine_columns,dst,vec4(S,T));
            else imageStore(fog,dst,vec4(S,T));
            continue;
        }
        vec3 p=start+dir*mid;
        ivec2 auv;
        bool valid=media_cell(p,auv);
        vec4 gas=valid?texelFetch(air,auv,0):vec4(0.);
        vec4 metadata=valid?texelFetch(events,auv+ivec2(0,1120),0):vec4(0.);
        ivec3 c=ivec3(floor(p-f.origin.xyz));
        bool known=(cell_mask(c)&64)!=0;
        bool in_field=all(greaterThanEqual(c,ivec3(0)))&&all(lessThan(c,ivec3(64,3,64)));
        float outside=known?texelFetch(field,cell_uv(c),0).a:(in_field?0.:f.origin.w);
        float pane=known?texelFetch(surfaces,cell_uv(c),0).a:0.;
        detail=detail||gas.w>.002||metadata.g>0.||(pane>.25&&pane<.75);
        float background=mix(gas.x,gas.y,f.weather.w);
        if (background<=0.) background=outside*.003*M;
        float sigma=background;
        vec3 event_source=vec3(0.),event_light=vec3(0.);
        if (gas.w>0.) {
            const float phases[5]=float[5](.66,.45,.27,.34,.59);
            vec2 weight=modulation(p,metadata);
            for (int j=0;j<5;++j) {
                vec4 a=texelFetch(events,auv+ivec2(0,224*j),0);
                float amount=weight.x+gradient[j]*weight.y;
                sigma+=a.w*amount;
                event_source+=a.rgb*amount;
                event_light+=a.rgb*amount*phase(dot(dir,f.sun.xyz),phases[j]);
            }
        }
        if (fract(p.y)<metadata.g) sigma=0.;
        if (sigma>.000001 && T>.003 && f.air_origin.w>0.) {
            vec3 sky=known?texelFetch(field,cell_uv(c),0).rgb:vec3(0.);
            vec3 solar=vec3(0.);
            if (f.sun.w>0.) solar=f.sunlight.rgb*f.sun.w*(known?transmittance(p,f.sun.xyz,16.,true)*cached_shadow(p,f.sun.xyz,16.,-1,true):vec3(outside*cloud_path(p,f.sun.xyz).x));
            vec3 spec;
            vec3 lamps=known?local(p,vec3(0.),-dir,pixel,mid,.5,true,spec):vec3(0.);
            vec3 indirect=sky/PI+vec3(.037,.051,.07)*outside+lamps;
            float cosine=dot(dir,f.sun.xyz);
            vec3 J=background*vec3(.79,.83,.91)*(indirect+solar*phase(cosine,.44));
            J+=event_source*indirect+event_light*solar;
            float segment=exp(-sigma*(hi-lo));
            S+=T*J*(1.-segment)/sigma;
            T*=segment;
        }
        vec4 value=vec4(S,T);
        if (!fine && f.quality.z>.5 && valid && sigma>0. && !affected(p)) {
            vec3 wind=metadata.r>=0.&&gas.w>0.?vec3(0.):texelFetch(air,auv+ivec2(0,224),0).xyz*f.weather.z;
            vec4 old=f.previous_clip*vec4(p-wind,1.);
            vec2 prev=old.xy/old.w*.5+.5;
            if (old.w>0.&&all(greaterThanEqual(prev,vec2(0.)))&&all(lessThan(prev,vec2(1.)))) {
                ivec2 q=ivec2(prev*vec2(column_count()));
                int j=int(slice_at(max(0.,linear_depth(old.z/old.w)-f.lens.x)));
                vec4 h=imageLoad(history,atlas(q,j));
                float delta=length(h.rgb-value.rgb);
                if (abs(h.a-T)<.015&&delta<.004+.05*length(S))
                    value.rgb=mix(value.rgb,h.rgb,.68);
            }
        }
        if (fine) imageStore(fine_columns,dst,value);
        else imageStore(fog,dst,value);
    }
    if (!fine) {
        uint address=0u;
        if (detail&&f.quality.y<16.&&f.air_origin.w>.5) {
            uint capacity=uint(column_count().x*column_count().y/10);
            uint index=atomicAdd(next_column,1u);
            if (index<capacity) address=index+1u;
        }
        imageStore(subdivision,id,uvec4(address));
    }
}
void composite(ivec2 pixel) {
    if (any(greaterThanEqual(pixel,size()))) return;
    vec4 hdr=imageLoad(scene,pixel);
    float d=texelFetch(depth_map,pixel,0).r;
    float z=linear_depth(d);
    vec2 uv=(vec2(pixel)+.5)/vec2(size());
    if (d<=0.&&f.lens.w<.5) {
        if (f.origin.w<=0.) hdr.rgb=vec3(0.);
        else {
            vec3 dir=normalize(position(uv,0.)-position(uv,1.));
            vec2 cloud=cloud_path(f.eye.xyz,dir);
            vec3 scatter=mix(vec3(.34,.41,.59),f.sunlight.rgb,cloud.y)*(.015+.79*f.sun.w);
            hdr.rgb=mix(hdr.rgb,scatter,(1.-cloud.x)*smoothstep(.015,.15,dir.y));
        }
        imageStore(scene,pixel,hdr);
    }
    imageStore(clear_hdr,pixel,vec4(hdr.rgb,d>0.?min(65000.,z):0.));
    // Keep display-only fill out of reflection history, room captures,
    // the world probes and the illumination of airborne particles.
    if (d>0.&&(f.climate.w>0.||f.inspection.w>0.)) {
        vec3 p=position(uv,d);
        vec3 right=normalize(f.inverse_clip[0].xyz);
        vec3 up=-normalize(f.inverse_clip[1].xyz);
        vec3 n=mat3(right,up,cross(right,up))*normalize(texelFetch(normals,pixel,0).xyz*2.-1.);
        vec3 delta=p-f.inspection.xyz;
        float lamp=f.inspection.w*(1.-smoothstep(1.,7.,length(delta.xz)))*step(abs(delta.y-.38),.62);
        ivec3 c=ivec3(floor(p+.035*n-f.origin.xyz));
        float sky=(cell_mask(c)&64)!=0?texelFetch(field,cell_uv(c),0).a:0.;
        ivec3 surface=ivec3(floor(p-.035*n-f.origin.xyz));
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
    if (f.air_origin.w<=0.) return;
    float length_view=d>0.?length(position(uv,d)-position(uv,1.)):f.lens.z;
    ivec2 eye_uv;
    if (media_cell(f.eye.xyz,eye_uv)&&f.lens.w<.5) {
        float water=texelFetch(events,eye_uv+ivec2(0,1120),0).g;
        if (fract(f.eye.y)<water) {
            float surface_z=texelFetch(front_layer,pixel,0).r;
            float wet=surface_z>0.?min(length_view,surface_z*length(position(uv,1.)-f.eye.xyz)/f.lens.x):length_view;
            vec3 tr=exp(-vec3(2.1,.78,.46)*wet);
            hdr.rgb=mix(vec3(.018,.105,.13),hdr.rgb,tr);
        }
    }
    float s=slice_at(length_view);
    vec2 grid=(vec2(pixel)+.5)/f.quality.y-.5;
    vec4 result=vec4(0.);
    float weights=0.;
    for (int i=0;i<4;i++) {
        ivec2 q=clamp(ivec2(floor(grid))+ivec2(i&1,i>>1),ivec2(0),column_count()-1);
        vec2 w=1.-abs(grid-vec2(q));
        ivec2 center=min(ivec2((vec2(q)+.5)*f.quality.y),size()-1);
        float depth=linear_depth(texelFetch(depth_map,center,0).r);
        float weight=max(.0,w.x*w.y)/(.005+abs(depth-z));
        vec4 a=imageLoad(fog,atlas(q,int(s)));
        vec4 b=imageLoad(fog,atlas(q,min(int(s)+1,int(f.quality.x)-1)));
        result+=mix(a,b,fract(s))*weight;
        weights+=weight;
    }
    result/=max(.0000001,weights);
    ivec2 cell=pixel/int(f.quality.y);
    int slot=int(imageLoad(subdivision,cell).x)-1;
    if (slot>=0) {
        ivec2 sub=pixel/int(.5*f.quality.y)%2;
        vec4 a=imageLoad(fine_columns,fine_address(slot,sub,int(s)));
        vec4 b=imageLoad(fine_columns,fine_address(slot,sub,min(int(s)+1,int(f.quality.x)-1)));
        result=mix(a,b,fract(s));
    }
    if (length_view<boundary(1.)) result=mix(vec4(0.,0.,0.,1.),result,length_view/boundary(1.));
    if (d>0.&&length_view>f.lens.z&&f.origin.w>0.) {
        vec3 dir=normalize(position(uv,0.)-position(uv,1.));
        hdr.rgb=distance_haze(hdr.rgb,dir,length_view-f.lens.z);
    }
    imageStore(scene,pixel,vec4(result.rgb+result.a*hdr.rgb,hdr.a));
}
void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    if (stage.x==6&&all(lessThan(p,size()))) {
        imageStore(local_light,p,vec4(0.,1.,0.,0.));
        imageStore(diffuse,p,vec4(0.));
        imageStore(glossy,p,vec4(0.));
        imageStore(interface_gloss,p,vec4(0.));
    }
    if (stage.x==10) air_table(p);
    if (stage.x==9) bake_brick();
    if (stage.x==8) clouds(p);
    if (stage.x==0) reduce_depth(p);
    if (stage.x==1) cluster(p);
    if (stage.x==2) shade(p);
    if (stage.x==3||stage.x==7) integrate(p,stage.x==7);
    if (stage.x==4) composite(p);
    if (stage.x==5&&all(lessThan(p,size()))) imageStore(velocity,p,texelFetch(movement,p,0));
}
