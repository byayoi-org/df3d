#[compute]
#version 450
layout(local_size_x=128) in;
layout(set=0,binding=0,std430) readonly buffer Candidates {vec4 rows[];};
layout(set=0,binding=1,std430) writeonly buffer Visible {vec4 destination[];};
layout(set=0,binding=2,std430) buffer Commands {uint command[];};
layout(set=0,binding=3,rg32f) readonly uniform image2D hierarchy;
layout(set=0,binding=4,std430) buffer History {uint prior[];};
layout(push_constant,std430) uniform Frame {
    mat4 clip;
    vec4 eye;
    vec4 bounds;
    ivec4 screen;
    uvec4 mode;
} f;
layout(set=0,binding=5,std430) buffer Counts {uvec4 sums[];};
shared uvec4 prefix[128];

bool visible_sample(int index,out float footprint) {
    footprint=1000.;
    int j=index*4;
    vec3 center=vec3(rows[j].w,rows[j+1].w,rows[j+2].w);
    float scale=max(length(rows[j].xyz),max(length(rows[j+1].xyz),length(rows[j+2].xyz)));
    float radius=scale*f.bounds.w+.024;
    float range_m=distance(center,f.eye.xyz);
    if (rows[j+3].w>1.5) {
        float scale_px=f.bounds.z<0.?-f.bounds.z:f.bounds.z/max(.01,range_m);
        if (scale_px<=17.) { footprint=0.; return false; }
    }
    if (range_m<2.+radius||f.eye.w<.5) return true;
    vec4 p=f.clip*vec4(center-f.eye.xyz,1.);
    vec4 delta=(abs(f.clip[0])+abs(f.clip[1])+abs(f.clip[2]))*radius;
    if (p.w<=delta.w||p.z+delta.z>=p.w-delta.w) return true;
    vec2 uv=.5+.5*p.xy/p.w;
    vec2 extent=.5*(delta.xy+abs(p.xy/p.w)*delta.w)/(p.w-delta.w);
    vec2 resolution=vec2(f.screen.xy);
    vec2 lo=(uv-extent)*resolution-2.,hi=(uv+extent)*resolution+2.;
    // Indirect commands are consumed on a later frame. Keep the off-screen
    // portion of a resident patch ready for a turn. The renderer already
    // culls entire ranges by their world-space bounds.
    if (any(lessThan(lo,vec2(0.)))||any(greaterThanEqual(hi,resolution))) return true;
    float pixels=scale*f.bounds.x*length(vec3(f.clip[0].y,f.clip[1].y,f.clip[2].y))*f.bounds.y*.5/p.w;
    footprint=pixels;
    float closest=(p.z+delta.z)/(p.w-delta.w);
    int offset=0,step_size=2;
    float span=max(hi.x-lo.x,hi.y-lo.y);
    while (step_size<128&&span>float(step_size)) {
        offset+=(f.screen.y+step_size-1)/step_size;
        step_size*=2;
    }
    ivec2 a=ivec2(lo)/step_size,b=ivec2(hi)/step_size;
    if (any(greaterThan(b-a,ivec2(1)))) return true;
    for (int y=a.y;y<=b.y;++y) for (int x=a.x;x<=b.x;++x) {
        if (imageLoad(hierarchy,ivec2(x,y+offset)).r<=closest+.00002) return true;
    }
    return false;
}

uvec4 scan(uint lane,uvec4 value) {
    prefix[lane]=value;
    barrier();
    for (uint stride=1u;stride<128u;stride<<=1) {
        uvec4 addend=lane>=stride?prefix[lane-stride]:uvec4(0u);
        barrier();
        prefix[lane]+=addend;
        barrier();
    }
    return prefix[lane];
}

void main() {
    uint lane=gl_LocalInvocationID.x,group=gl_WorkGroupID.x;
    uint i=group*128u+lane,n=uint(f.screen.z);
    uint groups=(n+127u)/128u;
    if (f.mode.x==0u) {
        uvec4 vote=uvec4(0);
        uint lod=3u,age=0u,stamp=0u;
        if (i<n) {
            uint old=prior[i],last=old&3u;
            float footprint;
            bool clear=visible_sample(int(i),footprint);
            age=clear?0u:min(2u,((old>>2)&3u)+1u);
            float px=footprint/max(f.bounds.x,.001);
            uint target=uint(px*.005<.7)+uint(px*.017<.7);
            target=min(target,f.mode.z-1u);
            if (last<target) {
                stamp=old>>4;
                if (stamp==0u) stamp=f.mode.w;
                if (((f.mode.w-stamp)&0xfffffu)<350u) target=last;
                else stamp=0u;
            } else if (last<3u) {
                if (target<last && px*(last==2u?.017:.005)<=1.2) target=last;
            }
            if (age<2u && footprint>(last==3u?1.2:.7)) {
                lod=target;
                vote[lod]=1u;
            }
            prior[i]=lod|(age<<2)|(stamp<<4);
        }
        uvec4 local=scan(lane,vote);
        if (i<n) sums[groups+i]=local-vote;
        if (lane==127u) sums[group]=local;
    } else if (f.mode.x==1u) {
        uvec4 total=uvec4(0);
        for (uint base=0u;base<groups;base+=128u) {
            uint j=base+lane;
            uvec4 value=j<groups?sums[j]:uvec4(0);
            uvec4 sum=scan(lane,value);
            if (j<groups) sums[j]=total+sum-value;
            total+=prefix[127];
            barrier();
        }
        if (lane==0u) sums[groups+n]=total;
    } else {
        uint bucket=f.mode.y;
        if (i==0u) command[1]=min(n,sums[groups+n][bucket]);
        if (i>=n||(prior[i]&3u)!=bucket) return;
        uint dst=sums[group][bucket]+sums[groups+i][bucket];
        if (dst<n) for (uint j=0u;j<4u;++j) destination[dst*4u+j]=rows[i*4u+j];
    }
}
