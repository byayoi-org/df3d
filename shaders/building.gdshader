shader_type spatial;
render_mode specular_schlick_ggx;

#include "res://shaders/surface.gdshaderinc"
#include "res://shaders/df_material.gdshaderinc"

uniform float ambient_scale = .5;
uniform sampler2DArray pigment_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray orientation_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray finish_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform float first_finish;
uniform float flame_time;
varying vec3 point;
varying vec3 sun_path;
varying flat vec4 tint;
varying flat vec4 response;
varying flat vec2 workmanship;
varying flat float emission;

void vertex() {
	int x = int(INSTANCE_CUSTOM.x);
	int y = int(INSTANCE_CUSTOM.y);
	int host = ((x>>5)&63) | (((y>>5)&63)<<6);
	bool textile = abs(CUSTOM0.a-.8)<.02;
	bool emitter = abs(CUSTOM0.a-.9)<.02;
	bool hardware = abs(CUSTOM0.a-.6)<.02;
	bool body = CUSTOM0.a<.1 || (hardware && (y&31)!=0);
	bool stone = body && (x&31)!=0;
	int id = body ? host : 0;
	if (textile) {
		id = x>>11;
		if (id==0) {
			int family = int(df_lookup(host).a);
			if (family==4 || family==5) { id = host; }
		}
	}
	vec4 raw = df_lookup(id);
	vec3 base = CUSTOM0.rgb;
	vec3 params = textile ? vec3(.88,0.,26.) : (hardware ? vec3(.32,.81,28.) :
		(stone || CUSTOM0.a>.3 ? vec3(.76,0.,25.) : vec3(.61,0.,23.)));
	if (raw.a>=0.) {
		params = texelFetch(df_palette,ivec2(id&63,64+(id>>6)),0).rgb;
		params.z = round(params.z*255.);
		base = raw.rgb*(body && !hardware ? .38+CUSTOM0.r : 1.);
		// Freshly cut edges catch the light even on jet and black-cap
		// timber. Leave the body pigment and metal hardware unchanged.
		if (body && !hardware && (params.z==23. || params.z==25.)) {
			float edge = smoothstep(.63,.77,CUSTOM0.r);
			base = mix(base,vec3(1.),edge*.095*(1.-max(raw.r,max(raw.g,raw.b))));
			params.x = max(.19,params.x-.13*edge);
		}
	} else if (stone && !hardware) {
		base = vec3(.18+.66*CUSTOM0.r);
	}
	if (textile || raw.a==4. || raw.a==5. || (y&65536)!=0) {
		base = df_dyed_finish(vec4(base,raw.a),INSTANCE_CUSTOM.w).rgb;
	}
	if (params.z==23. && UV2.x>.5) { params.z=24.; }
	int craft = textile && (x>>11)!=0 ? (y>>11)&31 : int(INSTANCE_CUSTOM.z*.25);
	workmanship = vec2(float(craft&7)/7.,float(craft>>3)/3.);
	if (emitter) { workmanship=vec2(0.); }
	tint = vec4(base,mod(INSTANCE_CUSTOM.z,4.));
	response = vec4(params,raw.a);
	emission = 0.;
	if (emitter) {
		emission = 1.25;
		if ((y&131072)!=0) {
			float phase = dot(MODEL_MATRIX[3].xz,vec2(3.1,5.7));
			float power = 1.0+.047*sin(flame_time*8.3+phase)+.029*sin(flame_time*13.7-phase);
			VERTEX.x += .006*sin(phase+flame_time*6.5)*smoothstep(.0,.08,VERTEX.y);
			VERTEX.y *= power;
			emission = 2.6*power;
		}
	}
	point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	sun_path = fort_optics ? textureLod(fort_sun_filter,SCREEN_UV,0.).rgb : vec3(1.);
	vec3 geometric = normalize(mat3(INV_VIEW_MATRIX)*NORMAL);
	vec2 st = UV*2.;
	vec2 du = dFdx(st), dv = dFdy(st);
	vec3 address = vec3(st,first_finish+response.z-23.);
	vec4 pigment = textureGrad(pigment_map,address,du,dv);
	vec3 pattern = pigment.rgb*2.;
	vec2 xy = textureGrad(orientation_map,address,du,dv).rg*2.-1.;
	vec2 finish = textureGrad(finish_map,address,du,dv).rg;
	float reference = response.z==28. ? .32 : (response.z==27. ? .52 :
		(response.z==26. ? .88 : (response.z==25. ? .76 : .61)));
	float close = 1.-smoothstep(.035,.18,max(length(du),length(dv)));
	vec3 dx = dFdx(VERTEX), dy = dFdy(VERTEX);
	if (response.z==25. && response.w>=0.) {
		pattern *= df_pattern(point,df_pattern_weights(int(response.w)),pigment.a-.5,max(length(dx),length(dy)));
	}
	vec3 a = cross(dy,NORMAL), b = cross(NORMAL,dx);
	vec3 u = a*du.x+b*dv.x, v = a*du.y+b*dv.y;
	float handed = sign(dot(a,dx));
	vec3 bump = u*xy.x/max(length(u),1e-10)+v*xy.y/max(length(v),1e-10);
	float wear = workmanship.y*clamp(1.+close*(finish.y-.94)*2.,.4,1.15);
	ALBEDO = df_output(tint.rgb)*tint.a;
	METALLIC = response.y;
	ROUGHNESS = clamp(response.x+finish.x-reference+.08*wear-.12*workmanship.x,.1,.99);
	if (emission>0.) {
		EMISSION = ALBEDO*emission;
		ROUGHNESS = .75;
	} else {
		ALBEDO *= pattern*(1.-.16*wear);
		AO = finish.y;
		NORMAL = normalize(NORMAL*sqrt(max(.01,1.-dot(xy,xy))) + handed*bump*close);
		if (response.z==26.) { RIM=.16; RIM_TINT=.72; }
		if (response.z==28.) { METALLIC *= 1.-.6*smoothstep(.46,.72,finish.x); }
	}
	vec3 n = mat3(INV_VIEW_MATRIX)*NORMAL;
	// A bevel on a foot can be closer to the slab than the probe bias.
	// Keep its receiver in the room, even when the detail normal points down.
	vec3 receiver = point;
	float floor_y = floor(point.y+.005);
	if (point.y-floor_y<.12) {
		receiver.y = max(point.y,floor_y+.001-.12*geometric.y);
	}
	vec4 field = irradiance(receiver,geometric);

	weather(point,n,field.a,TIME,ALBEDO,ROUGHNESS);
	ROUGHNESS = df_filtered_roughness(ROUGHNESS,NORMAL);
	IRRADIANCE = surface_diffuse(SCREEN_UV,fortress_ambient(field,n,ambient_scale));
	RADIANCE = surface_gloss(SCREEN_UV,room_reflection(point,n,CAMERA_POSITION_WORLD,ROUGHNESS,field));
	EMISSION += local_direct(SCREEN_UV,ALBEDO,METALLIC,SPECULAR);
}

#include "res://shaders/fortress_light.gdshaderinc"
