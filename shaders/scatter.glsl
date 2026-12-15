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
} f;
shared uint prefix[128];
shared uint total;

bool needed(int index) {
    int j=index*4;
    vec3 center=vec3(rows[j].w,rows[j+1].w,rows[j+2].w);
    float scale=max(length(rows[j].xyz),max(length(rows[j+1].xyz),length(rows[j+2].xyz)));
    float radius=scale*f.bounds.w+.024;
    if (distance(center,f.eye.xyz)<2.+radius||f.eye.w<.5) return true;
    vec4 p=f.clip*vec4(center,1.);
    vec4 delta=(abs(f.clip[0])+abs(f.clip[1])+abs(f.clip[2]))*radius;
    if (p.w<=delta.w||p.z+delta.z>=p.w-delta.w) return true;
    vec2 uv=.5+.5*p.xy/p.w;
    vec2 extent=.5*(delta.xy+abs(p.xy/p.w)*delta.w)/(p.w-delta.w);
    vec2 resolution=vec2(f.screen.xy);
    vec2 lo=(uv-extent)*resolution-2.,hi=(uv+extent)*resolution+2.;
    if (any(lessThan(hi,vec2(0.)))||any(greaterThanEqual(lo,resolution))) return false;
    if (any(lessThan(lo,vec2(0.)))||any(greaterThanEqual(hi,resolution))) return true;
    float pixels=scale*f.bounds.x*length(vec3(f.clip[0].y,f.clip[1].y,f.clip[2].y))*resolution.y*.5/p.w;
    if (pixels<(prior[index]>0u?.8:1.5)) return false;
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

void main() {
    int lane=int(gl_LocalInvocationID.x);
    if (lane==0) total=0u;
    barrier();
    for (int base=0;base<f.screen.z;base+=128) {
        int index=base+lane;
        uint keep=index<f.screen.z&&needed(index)?1u:0u;
        if (index<f.screen.z) prior[index]=keep;
        prefix[lane]=keep;
        barrier();
        for (int n=1;n<128;n*=2) {
            uint addend=lane>=n?prefix[lane-n]:0u;
            barrier();
            prefix[lane]+=addend;
            barrier();
        }
        if (keep!=0u) {
            int dst=4*int(total+prefix[lane]-1u);
            for (int j=0;j<4;++j) destination[dst+j]=rows[index*4+j];
        }
        barrier();
        if (lane==0) total+=prefix[127];
        barrier();
    }
    if (lane==0) {
        for (int surface=0;surface<f.screen.w;++surface)
            command[5*surface+1]=min(total,uint(f.screen.z));
    }
}
