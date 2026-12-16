#[vertex]
#version 450

// All positions, indices and poses belong to the current scene publication.
// No render-object IDs or private Forward+ light resources are needed.
layout(set=0,binding=0,std430) readonly buffer Geometry {float coordinates[];};
layout(set=0,binding=1,std430) readonly buffer Indices {uint indices[];};
layout(set=0,binding=2,std430) readonly buffer Instances {vec4 poses[];};
layout(push_constant,std430) uniform View {
    mat4 clip;
    vec4 origin;
    vec4 direction;
    ivec4 settings; // projection, start of instance range, light, peel
} view;
layout(location=0) out vec3 position;
layout(location=1) flat out vec3 color;
layout(location=2) flat out int face;
layout(location=3) out vec3 water_normal;
layout(location=4) out vec4 flow_phase;
layout(location=5) out vec2 water_blend;
layout(location=6) out vec3 leaf;

// Same advected waves as water.gdshader. The two peel layers and visible
// surface must agree on eye depth even at a grazing view angle.
float swell(vec2 p,float t) {
    return sin(dot(p,vec2(2.4,.8))+12.*t)+cos(dot(p,vec2(-.7,2.8))-10.*t);
}

void main() {
    leaf=vec3(0.);
    int projection=view.settings.x;
    if (projection==4) {
        gl_Position=vec4(4.*vec2(gl_VertexIndex&1,gl_VertexIndex>>1)-1.,1.,1.);
        return;
    }
    int row=(view.settings.y+gl_InstanceIndex)*4;
    int i=int(indices[gl_VertexIndex])*(projection==2?12:3);
    vec4 p=vec4(coordinates[i],coordinates[i+1],coordinates[i+2],1.);
    int lookup=int(poses[row+3].w);
    if (lookup!=0) {
        int offset=lookup+2*int(indices[gl_VertexIndex]);
        leaf=vec3(unpackHalf2x16(floatBitsToUint(coordinates[offset+1])),
                  unpackUnorm4x8(floatBitsToUint(coordinates[offset])).a);
    }
    water_normal=vec3(0.,1.,0.);
    if (projection==2) {
        water_normal=vec3(coordinates[i+3],coordinates[i+4],coordinates[i+5]);
        vec2 velocity=vec2(coordinates[i+6],coordinates[i+7]);
        vec2 flow=velocity/(1.+2.*length(velocity));
        float stamp=coordinates[i+10];
        if (stamp>=0.) p.y+=coordinates[i+9]*(1.-smoothstep(0.,.2,intBitsToFloat(view.settings.z)-stamp));
        vec2 phase=fract(view.origin.w*.5+vec2(0.,.5))-.5;
        float t=view.origin.w*(6.28318530718/60.);
        vec2 xz=p.xz+vec2(poses[row].w,poses[row+2].w);
        flow_phase=vec4(xz-flow*phase.x,xz-flow*phase.y);
        water_blend=vec2(smoothstep(0.,.5,abs(phase.x)),coordinates[i+11]);
        float waves=mix(swell(flow_phase.xy,t),swell(flow_phase.zw,t),water_blend.x);
        p.y+=waves*coordinates[i+8]*.008;
    }
    position=vec3(dot(poses[row],p),dot(poses[row+1],p),dot(poses[row+2],p));
    color=poses[row+3].rgb;
    face=0;
    if (projection==0) {
        vec3 axis=view.direction.xyz;
        vec3 right=normalize(cross(axis,abs(axis.y)<.95?vec3(0,1,0):vec3(1,0,0)));
        vec3 offset=position-view.origin.xyz;
        vec2 uv=vec2(dot(right,offset),dot(cross(axis,right),offset));
        gl_Position=vec4(uv/view.origin.w,.5-dot(axis,offset)/32.,1.);
    } else if (projection==1) {
        face=view.settings.w>>2;
        int axis=face/2;
        vec3 q=position-view.origin.xyz;
        float w=q[axis]*((face&1)==0?1.:-1.);
        vec2 xy=axis==0?q.yz:(axis==1?q.xz:q.xy);
        float width=view.settings.z<2?256.:128.;
        vec2 start=vec2(float(face)*width,float(view.settings.z)*128.+min(float(view.settings.z),2.)*128.);
        vec2 ndc=(2.*start*w+width*(xy+w))/vec2(1536.,1792.)-w;
        gl_Position=vec4(ndc,(w-.015)*view.origin.w/(view.origin.w-.015),w);
    } else {
        gl_Position=view.clip*vec4(position-view.origin.xyz,1.);
        gl_Position.z=gl_Position.w-gl_Position.z;
    }
}

#[fragment]
#version 450
layout(set=0,binding=3) uniform sampler2D first_layer;
layout(push_constant,std430) uniform View {
    mat4 clip;
    vec4 origin;
    vec4 direction;
    ivec4 settings;
} view;
layout(location=0) in vec3 position;
layout(location=1) flat in vec3 color;
layout(location=2) flat in int face;
layout(location=3) in vec3 water_normal;
layout(location=4) in vec4 flow_phase;
layout(location=5) in vec2 water_blend;
layout(location=6) in vec3 leaf;
layout(set=0,binding=4) uniform sampler2D blade_mask;
layout(location=0) out vec4 result;

vec2 water_slope(vec2 p) {
    const vec2 k0=vec2(8.4,3.2),k1=vec2(-4.2,5.6),k2=vec2(2.7,-12.1);
    vec3 phase=vec3(dot(k0,p),dot(k1,p),dot(k2,p))+vec3(10.,-14.,17.)*view.origin.w*(6.28318530718/60.);
    vec3 slope=vec3(.8,.75,.45)*cos(phase);
    return (slope.x*k0+slope.y*k1+slope.z*k2)*.125;
}

void main() {
    if (abs(leaf.z-.33)<.02 && texture(blade_mask,vec2(.5+.5*leaf.x,leaf.y)).r<.5) discard;
    if (view.settings.x==4) result=vec4(1.);
    else if (view.settings.x==0) {
        result=vec4(gl_FragCoord.z);
    } else if (view.settings.x==1) {
        int slot=view.settings.z;
        int base=(view.settings.w&3)==2?64:128;
        int width=slot<2?base*2:base;
        ivec2 pixel=ivec2(gl_FragCoord.xy)-ivec2(face*width,slot*base+min(slot,2)*base);
        if (min(pixel.x,pixel.y)<0||max(pixel.x,pixel.y)>=width) discard;
        result=vec4(length(position-view.origin.xyz)/view.origin.w);
    } else {
        float distance_z=dot(position-view.origin.xyz,view.direction.xyz);
        if (view.settings.w>0) {
            float previous=abs(texelFetch(first_layer,ivec2(gl_FragCoord.xy),0).r);
            if (previous==0.||distance_z<=previous+.003) discard;
        }
        vec3 n=normalize(cross(dFdx(position),dFdy(position)));
        vec3 ray=view.direction.w>.5?view.direction.xyz:normalize(position-view.origin.xyz);
        if (view.settings.x==2) {
            vec2 slope=mix(water_slope(flow_phase.xy),water_slope(flow_phase.zw),water_blend.x);
            float wave=mix(.022,.075,smoothstep(.06,.26,water_blend.y));
            result=vec4(distance_z,normalize(normalize(water_normal)+vec3(slope.x,0.,slope.y)*wave));
        } else {
            vec3 tint=pow(mix(vec3(.82),color,.3),vec3(1./max(.35,abs(dot(n,ray)))));
            result=view.settings.w==3?vec4(-log(max(vec3(.0001),tint)),0.):vec4(-distance_z,tint);
        }
    }
}
