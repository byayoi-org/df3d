#[compute]
#version 450
layout(local_size_x=8,local_size_y=8) in;
layout(rgba16f,set=0,binding=0) readonly uniform image2D scene;
layout(set=0,binding=1) uniform sampler2D depth_buffer;
layout(set=0,binding=2,std430) buffer Histogram { uint bins[64]; };
layout(push_constant,std430) uniform Meter { vec4 lens; };

void main() {
    ivec2 size=textureSize(depth_buffer,0);
    ivec2 pixel=ivec2(gl_GlobalInvocationID.xy)*4+1;
    if (any(greaterThanEqual(pixel,size))) return;
    float d=texelFetch(depth_buffer,pixel,0).r;
    if (d<=0.) return;
    vec4 sample_color=imageLoad(scene,pixel/4);
    if (sample_color.a<=0.) return;
    vec3 hdr=max(sample_color.rgb,vec3(0.));
    float value=dot(hdr,vec3(.2126,.7152,.0722));
    if (value<.00024 || max(hdr.r,max(hdr.g,hdr.b))>=4.) return;
    float z=lens.z>.5?mix(lens.y,lens.x,d):lens.x*lens.y/mix(lens.x,lens.y,d);
    vec2 screen=(vec2(pixel)+.5)/vec2(size)*2.-1.;
    float weight=(1.+3.*exp(-dot(screen,screen)*2.8))*(1.+lens.w*(1.-smoothstep(1.,5.,z)));
    int bin=clamp(int((log2(value)+12.)*(64./14.)),0,63);
    atomicAdd(bins[bin],uint(round(weight*4.)));
}
