uniform sampler3D surface_field : filter_nearest, repeat_disable;
uniform sampler2D dynamic_cache : filter_nearest, repeat_disable;
uniform bool dynamic_gi = false;

uniform bool has_surface = false;
uniform bool world_reflections = false;
uniform sampler3D world_light : filter_linear, repeat_disable;
uniform sampler3D world_emission : filter_linear, repeat_disable;
uniform sampler3D world_direction : filter_linear, repeat_disable;
uniform sampler3D near_light : filter_nearest, repeat_disable;
uniform sampler3D near_emission : filter_nearest, repeat_disable;
uniform sampler3D near_direction : filter_nearest, repeat_disable;
uniform float near_step = 0.0;
uniform sampler3D visibility_field : filter_nearest, repeat_disable;
uniform vec3 grid_origin;
uniform float grid_spacing = 0.0;
uniform bool packed_visibility = false;
uniform float fine_step = 0.0;
uniform vec3 sun_dir = vec3(0,1,0);
uniform float sun_power = 1.0;
uniform float ambient_scale = 0.5;

// Sky visibility gates only sky irradiance. Material AO is applied once by
// the renderer and cannot extinguish lamp bounce in a sealed room.
vec4 scene_ambient(vec4 field, bool manual) {
    return vec4(field.rgb + vec3(.8,.89,1.)*ambient_scale*field.a, float(manual && grid_spacing>0.));
}

vec4 occupancy_at(vec3 p) {
    vec3 uvw = (p-grid_origin)/(vec3(textureSize(visibility_field,0))*fine_step);
    if (any(lessThan(uvw,vec3(0))) || any(greaterThanEqual(uvw,vec3(1)))) { return vec4(0,1,0,0); }
    return textureLod(visibility_field,uvw,0.0);
}

vec4 face_at(vec3 cell) {
    vec3 size=vec3(textureSize(surface_field,0));
    if (any(lessThan(cell,vec3(0))) || any(greaterThanEqual(cell,size))) { return vec4(0.); }
    vec4 packed=textureLod(surface_field,cell/size,0.);
    ivec3 sub=ivec3(fract(cell)*2.);
    int bit=sub.x+2*sub.y+4*sub.z;
    return vec4(packed.rgb,float((int(round(packed.a*255.))>>bit)&1));
}

float trace_field(vec3 p, vec3 dir, float length_world, bool shadows, bool media) {
    float t = 1.0;
    // Exact cell exit distances near geometry, with conservative empty-space skips.
    vec3 ray = sign(dir)*max(abs(dir),vec3(.00001));
    vec3 reciprocal = 1.0/max(abs(ray),vec3(.00001));
    vec3 start = (p-grid_origin)/fine_step;
    float end = length_world/fine_step;
    float d = .0001;
    for (int j=0;j<48;j++) {
        if (d>=end || t<.01) { break; }
        vec3 cell = start+dir*d;
        vec4 hit = occupancy_at(p+dir*(d*fine_step));
        float code = round(hit.a*255.0);
        float skip = packed_visibility ? mod(code,128.0) : 0.0;
        vec3 exit_dist = mix(fract(cell),1.0-fract(cell),step(vec3(0.0),dir))*reciprocal;
        float width = max(skip,min(exit_dist.x,min(exit_dist.y,exit_dist.z)));
        float fog = packed_visibility ? step(128.0,code) : hit.a;
        if (shadows) {
            if (has_surface && skip<.5) {
                vec3 sub=fract(cell*2.);
                vec3 sub_exit=mix(sub,1.-sub,step(vec3(0.),dir))*reciprocal*.5;
                width=min(sub_exit.x,min(sub_exit.y,sub_exit.z));
                t*=1.-face_at(cell).a;
            } else { t *= (1.0-hit.r)*(1.0-hit.b); }
        }
        if (media) { t *= exp(-.062*fog*min(width,end-d)); }
        d += width+.0001;
    }
    return t;
}

float transmission(vec3 p, vec3 dir, float length_world) {
    return trace_field(p,dir,length_world,true,true);
}

float sky_at(vec3 p, vec3 n) {
    if (fine_step<=0.0) { return 1.0; }
    vec4 occ = occupancy_at(p+n*fine_step*.65);
    if (occ.r>.5) { occ=occupancy_at(p+n*fine_step*1.25); }
    return occ.g*(1.0-occ.b*.48);
}

vec3 live_bounce(vec3 q,vec3 n) {
    vec4 anchor=texelFetch(dynamic_cache,ivec2(0),0);
    vec3 pt=q-anchor.xyz-.5;
    if (anchor.a<.5 || any(lessThan(pt,vec3(-1))) || any(greaterThan(pt,vec3(12)))) { return vec3(0.); }
    vec3 acc=vec3(0.);
    for(int i=0;i<8;i++){
        vec3 corner=vec3(float(i&1),float((i>>1)&1),float(i>>2));
        vec3 cell=floor(pt)+corner;
        if(any(lessThan(cell,vec3(0))) || any(greaterThanEqual(cell,vec3(12)))) { continue; }
        ivec2 at=ivec2(int(cell.x*3.),int(1.+cell.y+cell.z*12.));
        vec4 rgb=texelFetch(dynamic_cache,at,0);
        if(rgb.a<.5){continue;}
        vec4 axis=texelFetch(dynamic_cache,at+ivec2(1,0),0);
        float variance=max(.02,texelFetch(dynamic_cache,at+ivec2(2,0),0).r-axis.w*axis.w);
        vec3 path=cell-pt;
        float d=length(path);
        float err=max(0.,d-axis.w);
        vec3 w=1.-abs(path);
        float tr=transmission(q,path/max(.0001,d),d);
        vec3 direction=axis.xyz/max(.001,length(axis.xyz));
        acc+=rgb.rgb*w.x*w.y*w.z*tr*variance/(variance+err*err)*clamp(1.+dot(direction,n),.1,1.8)*min(1.,rgb.a*.25);
    }
    return acc;
}

// Screen-space reflections are composited over this off-screen fallback.
vec4 world_specular(vec3 p,vec3 n,vec3 view_dir,float roughness,vec3 observer) {
    if (!has_surface || !world_reflections || roughness>.61 || distance(p,observer)>32.) { return vec4(0.); }
    vec3 dir=reflect(-view_dir,n);
    vec3 start=(p-grid_origin)/fine_step+n*.66;
    float t=.15;
    vec3 u=normalize(cross(dir,abs(dir.y)<.95 ? vec3(0,1,0) : vec3(1,0,0)));
    for(int i=0;i<28;i++){
        vec3 cell=start+dir*t;
        vec4 surface=face_at(cell);
        if(surface.a>.5){
            float r=roughness*roughness*t*.45;
            vec3 v=cross(dir,u);
            vec4 a=face_at(cell+u*r), b=face_at(cell-u*r), c=face_at(cell+v*r), d=face_at(cell-v*r);
            vec3 color=(surface.rgb+a.rgb*a.a+b.rgb*b.a+c.rgb*c.a+d.rgb*d.a)/(1.+a.a+b.a+c.a+d.a);
            vec3 at=grid_origin+(cell-dir*.7)*fine_step;
            vec3 uv=(at-grid_origin)/grid_spacing/vec3(textureSize(world_light,0));
            vec3 energy=textureLod(world_light,uv,0.).rgb*ambient_scale+textureLod(world_emission,uv,0.).rgb;
            energy+=occupancy_at(at).g*(ambient_scale+sun_power*.32);
            return vec4(color*energy,1.-smoothstep(.32,.73,roughness));
        }
        t+=max(.36,mod(round(occupancy_at(grid_origin+cell*fine_step).a*255.),128.));
        if(t>32.){break;}
    }
    return vec4(0.);
}

vec4 world_irradiance(vec3 p,vec3 n,bool manual,vec3 observer) {
    if (grid_spacing<=0.0) { return vec4(0,0,0,1); }
    vec3 size = vec3(textureSize(world_light,0));
    if (fine_step<=0.0) {
        vec4 old = texture(world_light,((p-grid_origin)/grid_spacing+n*.72+.5)/size);
        return vec4(manual ? old.rgb : vec3(0.0),old.a);
    }
    float sky = sky_at(p,n);
    vec3 rgb = vec3(0.0);
    if (manual) {
        vec3 q = p+n*.68*fine_step;
        float range_m=distance(observer,p);
        // A distant pixel covers several probes. Use hardware interpolation
        // outside the near field and fade instead of changing at a page swap.
        vec3 coarse=vec3(0.);
        if(range_m>28.){
            vec3 uv=((q-grid_origin-.5*fine_step)/grid_spacing+.5)/size;
            vec4 cached=textureLod(world_light,uv,0.);
            vec3 axis=textureLod(world_direction,uv,0.).rgb;
            float solar=max(dot(axis,sun_dir),0.)*sun_power*sky;
            coarse=(textureLod(world_emission,uv,0.).rgb+cached.rgb*(ambient_scale+solar/max(.015,dot(cached.rgb,vec3(.333)))))/max(.5,cached.a);
            if(range_m>=44.) { return vec4(coarse,sky); }
        }
        if (occupancy_at(q).r>.5) { q += n*.62*fine_step; }
        float solar_visibility = -1.0;
        for (int pass=0;pass<2;pass++) {
            bool dense = pass==0;
            if (dense && near_step<=0.0) { continue; }
            float pitch = dense ? near_step : grid_spacing;
            vec3 dims = dense ? vec3(textureSize(near_light,0)) : size;
            vec3 cell = (q-grid_origin-.5*fine_step)/pitch;
            vec3 f = fract(cell);
            float total = 0.0;
            vec3 bounce = vec3(0.0);
            vec3 glow = vec3(0.0);
            vec3 direction = vec3(0.0);
            for (int tap=0;tap<8;tap++) {
                vec3 corner = vec3(float(tap&1),float((tap>>1)&1),float(tap>>2));
                vec3 probe = floor(cell)+corner;
                if (any(lessThan(probe,vec3(0))) || any(greaterThanEqual(probe,dims))) { continue; }
                vec3 uv = (probe+.5)/dims;
                vec4 light = dense ? textureLod(near_light,uv,0.) : textureLod(world_light,uv,0.);
                if (light.a<.5) { continue; }
                vec4 src = dense ? textureLod(near_emission,uv,0.) : textureLod(world_emission,uv,0.);
                vec4 axis = dense ? textureLod(near_direction,uv,0.) : textureLod(world_direction,uv,0.);
                vec3 path = (probe-cell)*pitch;
                float dist = length(path);
                vec3 unit = path/max(dist,.0001);
                vec3 weights = mix(1.0-f,f,corner);
                float w = weights.x*weights.y*weights.z*clamp(.75+dot(unit,n),.05,1.);
                if (packed_visibility) {
                    // Evaluate first-hit distances from the probe towards the shaded point.
                    vec3 packed = mix(vec3(src.a),vec3(axis.a),step(vec3(0.),path));
                    vec3 reach = mod(floor((packed+.5)/vec3(1,8,64)),8.);
                    vec3 clearance = reach-.5-abs(path)/fine_step;
                    w *= clamp(min(clearance.x,min(clearance.y,clearance.z))+.85,.04,1.);
                }
                if (w<.00001) { continue; }
                float tr = transmission(q,unit,dist);
                total += w*tr;
                bounce += light.rgb*w*tr;
                glow += src.rgb*w*tr;
                direction += axis.xyz*w*tr;
            }
            if (total<.002) { continue; }
            float norm = max(total,.12);
            float solar = max(0.,dot(direction,sun_dir))*sun_power;
            if (solar>.0001) {
                solar_visibility=transmission(q,sun_dir,24.*fine_step);
                solar *= solar_visibility;
            }
            rgb = (glow+bounce*ambient_scale+solar*bounce/max(.015,dot(bounce,vec3(.333))))/norm;
            break;
        }
        rgb=mix(rgb,coarse,smoothstep(28.,44.,range_m));
    }
    if (manual && dynamic_gi) { rgb+=live_bounce(p+n*.68*fine_step,n); }
    return vec4(rgb,sky);
}
