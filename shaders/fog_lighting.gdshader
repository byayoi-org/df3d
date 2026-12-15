shader_type canvas_item;
render_mode unshaded;
#include "res://shaders/visibility.gdshaderinc"
uniform vec3 low;
uniform vec3 extent;
uniform vec3 eye;
uniform mat3 view_basis;
uniform vec2 tangent;
uniform int lamp_count;
uniform sampler3D fog_distance : filter_linear, repeat_disable;
uniform bool distance_enabled;
uniform float extinction_scale=1.;
uniform bool cast_shadows=true;
uniform vec3 lamps[16];
uniform sampler3D field : filter_linear, repeat_disable;

float light_path(vec3 p,vec3 dir,float len){
	float solid=fine_step>0. ? trace_field(p,dir,len,cast_shadows,!distance_enabled) : 1.;
	if(!distance_enabled || solid<.001){return solid;}
	float ds=len/12.;
	float optical=0.;
	for(int i=0;i<12;i++){
		vec3 uv=(p+dir*(float(i)+.5)*ds-low)/extent;
		if(any(lessThan(uv,vec3(0))) || any(greaterThanEqual(uv,vec3(1)))){break;}
		optical+=textureLod(field,uv,0.).a*extinction_scale*ds*(1.-smoothstep(.5,1.,textureLod(fog_distance,uv,0.).r));
	}
	return solid*exp(-optical);
}

// 32 view-aligned slices, eight columns by four rows. Clip each ray against
// both sides of the volume before reconstructing the froxel center.
void fragment() {
	vec2 tile = UV*vec2(8.,4.);
	float slice = floor(tile.x)+8.*floor(tile.y);
	vec2 ndc = (fract(tile)-.5)*vec2(2.,-2.);
	vec3 ray = normalize(view_basis*vec3(ndc*tangent,-1.));
	vec3 a = (low-eye)/ray;
	vec3 b = (low+extent-eye)/ray;
	vec3 front = min(a,b);
	vec3 back = max(a,b);
	float entry = max(0.,max(front.x,max(front.y,front.z)));
	float end = min(back.x,min(back.y,back.z));
	vec3 energy=vec3(.12,.17,.22);
	if (entry<end) {
		vec3 p=eye+ray*mix(entry,end,(slice+.5)/32.);
		if (textureLod(field,(p-low)/extent,0.).a>.0001) {
			float sunlight = sun_power*light_path(p,sun_dir,20.);
			energy+=vec3(1.,.94,.84)*sunlight*(.42+.5*pow(max(dot(ray,sun_dir),0.),6.));
			for (int j=0;j<lamp_count;j++) {
				vec3 dir=lamps[j]-p;
				float len=length(dir);
				if (len<8.) { energy+=vec3(1.,.42,.12)*light_path(p,dir/max(.01,len),len)*3.2*pow(1.-len*.125,2.); }
			}
		}
	}
	COLOR = vec4(energy/(1.+energy),1.);
}
