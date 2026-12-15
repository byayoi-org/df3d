#[compute]
#version 450
layout(local_size_x=8,local_size_y=8,local_size_z=1) in;
layout(rgba16f,set=0,binding=0) uniform image2D scene;
layout(set=0,binding=1) uniform sampler2D depth_buffer;
layout(set=0,binding=2) uniform sampler2D normals;
layout(rgba16f,set=0,binding=3) readonly uniform image2D previous;
layout(rgba16f,set=0,binding=4) writeonly uniform image2D current;
layout(r32ui,set=0,binding=5) readonly uniform uimage2D old_normal;
layout(r32ui,set=0,binding=6) writeonly uniform uimage2D new_normal;
layout(set=0,binding=7) uniform sampler2D velocity;
layout(r32ui,set=0,binding=8) readonly uniform uimage2D old_material;
layout(r32ui,set=0,binding=9) writeonly uniform uimage2D new_material;
layout(set=0,binding=10,std430) buffer Histogram { uint bins[64]; };
layout(push_constant,std430) uniform Parameters {
    vec4 row_x;
    vec4 row_y;
    vec4 row_z;
    vec4 projection; // tangent half FOV on each axis and near/far
    vec4 prior;      // previous tangent, exposure ratio and history weight
    vec4 low;        // view-space dirty bounds
    vec4 high;
} params;

void main() {
    ivec2 size=imageSize(scene);
    ivec2 pixel=ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(pixel,size))) return;
    vec4 input_color=imageLoad(scene,pixel);
    float d=texelFetch(depth_buffer,pixel,0).r;
    vec4 material=texelFetch(normals,pixel,0);
    vec4 fingerprint=vec4(clamp(input_color.rgb/(vec3(1.)+input_color.rgb),0.,1.),material.a);
    vec3 normal=material.xyz*2.-1.;
    normal=normal/max(.00001,length(normal));
    float z=params.projection.z*params.projection.w/mix(params.projection.z,params.projection.w,d);
    vec2 screen=(vec2(pixel)+.5)/vec2(size)*2.-1.;
    // The compositor sees linear HDR geometry before UI and tonemapping.
    // Sky has no depth. Omit emissive cores and favour local surfaces in
    // the central field of view over a bright exterior beyond a doorway.
    if (params.low.w>0. && (pixel.x&3)==1 && (pixel.y&3)==1 && d>0.) {
        vec3 hdr=max(input_color.rgb,vec3(0.));
        float value=dot(hdr,vec3(.2126,.7152,.0722));
        if (max(hdr.r,max(hdr.g,hdr.b))<4. && value>.00024) {
            float weight=1.+3.*exp(-dot(screen,screen)*2.8);
            weight*=1.+params.high.w*(1.-smoothstep(1.,5.,z));
            int bin=clamp(int((log2(value)+12.)*(64./14.)),0,63);
            atomicAdd(bins[bin],uint(round(weight*4.)));
        }
    }
    vec3 point=vec3(screen*params.projection.xy,-1.)*z;
    vec4 coord=vec4(point,1.);
    vec3 projected=vec3(dot(params.row_x,coord),dot(params.row_y,coord),dot(params.row_z,coord));
    bool changed=all(greaterThanEqual(point,params.low.xyz)) && all(lessThanEqual(point,params.high.xyz));
    float weight=0.;
    vec3 color=input_color.rgb;
    if (!changed && params.prior.w>0. && d>0. && projected.z<-.001 && abs(log2(params.prior.z))<.25) {
        vec2 mapped=(projected.xy/(-projected.z*params.prior.xy)*.5+.5)*vec2(size);
        vec2 motion=texelFetch(velocity,pixel,0).xy;
        vec2 object_uv=(vec2(pixel)+.5)-motion*vec2(size);
        // Reject independent motion that the rigid camera transform cannot predict.
        bool motion_matches=length(object_uv-mapped)<1.75;
        ivec2 tap=ivec2(floor(mapped));
        if (all(greaterThanEqual(tap,ivec2(0))) && all(lessThan(tap,size))) {
            vec4 old=imageLoad(previous,tap);
            vec3 expected=vec3(dot(params.row_x.xyz,normal),dot(params.row_y.xyz,normal),dot(params.row_z.xyz,normal));
            vec4 old_surface=unpackUnorm4x8(imageLoad(old_material,tap).r);
            vec4 stored=unpackSnorm4x8(imageLoad(old_normal,tap).r);
            vec2 other=(vec2(tap)+.5)/vec2(size)*2.-1.;
            vec3 prior_point=vec3(other*params.prior.xy,-1.)*old.a;
            float tolerance=max(.012,-projected.z*(.0016+2./float(size.y)));
            if (abs(projected.z+old.a)<tolerance && distance(prior_point,projected)<tolerance*1.4 && dot(stored.xyz,expected)>.93 && motion_matches && abs(old_surface.a-material.a)<.035 && distance(old_surface.rgb,fingerprint.rgb)<.12) {
                vec3 delta=old.rgb*params.prior.z-color;
                weight=params.prior.w*(1.-smoothstep(.03,.25,length(delta)/(1.+length(color))));
                color+=clamp(delta,vec3(-.05),vec3(.05))*weight;
            }
        }
    }
    imageStore(new_material,pixel,uvec4(packUnorm4x8(fingerprint)));
    imageStore(new_normal,pixel,uvec4(packSnorm4x8(vec4(normal,weight))));
    imageStore(current,pixel,vec4(color,d>0.?min(z,65000.):0.));
    imageStore(scene,pixel,vec4(color,input_color.a));
}
