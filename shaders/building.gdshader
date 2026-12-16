shader_type spatial;
render_mode specular_schlick_ggx;

#include "res://shaders/surface.gdshaderinc"
#include "res://shaders/heat.gdshaderinc"
#include "res://shaders/df_material.gdshaderinc"

uniform float ambient_scale = .5;
#include "res://shaders/resident_material.gdshaderinc"
uniform sampler2DArray baked_relief : filter_linear_mipmap, repeat_disable;
uniform sampler2DArray baked_occlusion : filter_linear_mipmap, repeat_disable;
uniform int sculpt_slots[512];
#include "res://shaders/surface_pages.gdshaderinc"
uniform bool portal_active = false;
uniform bool chalice_active = false;
uniform sampler2DArray portal_trim : filter_linear_mipmap, repeat_disable;
uniform sampler2DArray chalice_trim : filter_linear_mipmap, repeat_disable;
varying vec3 cut_position;


varying vec3 point;
varying vec3 sun_path;
varying flat vec4 tint;
varying flat vec4 response;
varying flat vec2 workmanship;
varying flat float emission;
varying vec4 baked;
varying vec4 seams;

void vertex() {
	cut_position = VERTEX;
	baked = CUSTOM1;
	seams = CUSTOM2;
	int x = int(INSTANCE_CUSTOM.x);
	int y = int(INSTANCE_CUSTOM.y);
	int host = ((x>>5)&63) | (((y>>5)&63)<<6);
	bool textile = abs(CUSTOM0.a-.8)<.02;
	bool emitter = (y&131072)!=0 && abs(CUSTOM0.a-.9)<.02;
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
		emission = fort_heat.w*flame_pulse(MODEL_MATRIX[3].xz)/(PI*.065*.065);
	}
	point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	sun_path = fort_optics ? textureLod(fort_sun_filter,SCREEN_UV,0.).rgb : vec3(1.);
	vec3 geometric = normalize(mat3(INV_VIEW_MATRIX)*NORMAL);
	vec2 st = UV*2.;
	vec2 du = dFdx(st), dv = dFdy(st);
	ResidentSample layer = material_sample(int(response.z),st,du,dv);
	vec4 pigment = layer.pigment;
	vec3 pattern = pigment.rgb*2.;
	float close_detail = 1.-smoothstep(.035,.18,max(length(du),length(dv)));
	vec2 xy = layer.normal*2.-1.;
	int style_id = int(round(UV2.y));
	int page = sculpt_slots[clamp(style_id>>2,0,511)]-1;
	float has_bake = 0.;
	vec4 relief = vec4(.5,.5,0.,1.);
	float cavity = 1.;
	if (page>=0 && seams.a>.5 && close_detail>0.) {
		// A two-texel island gutter permits filtering through mip one.
		float lod = log2(max(1.,512.*length(fwidth(baked.xy))));
		has_bake = close_detail*(1.-smoothstep(.8,2.,lod));
		vec3 chart = vec3(baked.xy,float(page));
		relief = textureLod(baked_relief,chart,min(1.,lod));
		cavity = mix(1.,textureLod(baked_occlusion,chart,min(1.,lod)).r,has_bake);
		xy += (relief.xy*2.-1.)*has_bake;
	}
	xy *= inversesqrt(max(1.,dot(xy,xy)));
	vec2 finish = layer.finish;
	float reference = response.z==28. ? .32 : (response.z==27. ? .52 :
		(response.z==26. ? .88 : (response.z==25. ? .76 : .61)));
	float close = close_detail;
	vec3 dx = dFdx(VERTEX), dy = dFdy(VERTEX);
	if (response.z==25. && response.w>=0.) {
		pattern *= df_pattern(point,df_pattern_weights(int(response.w)),pigment.a-.5,max(length(dx),length(dy)));
	}
	vec3 a = cross(dy,NORMAL), b = cross(NORMAL,dx);
	vec3 u = a*du.x+b*dv.x, v = a*du.y+b*dv.y;
	float handed = sign(dot(a,dx));
	vec3 bump = u*xy.x/max(length(u),1e-10)+v*xy.y/max(length(v),1e-10);
	if (seams.a>.5) {
		bump = TANGENT*xy.x+BINORMAL*xy.y;
		handed = 1.;
	}
	float chasing = 0.;
	if ((style_id&3)==1 && portal_active && abs(cut_position.z)>.021) {
		vec2 local = vec2(cut_position.x+.5,1.-cut_position.y);
		chasing = surface_page(portal_trim,local,7.,dFdx(local),dFdy(local))-.502;
	}
	if ((style_id&3)==2 && chalice_active) {
		vec2 radial = cut_position.xz;
		vec2 local = vec2(.5+atan(radial.y,radial.x)/6.2831853,1.-cut_position.y/.184);
		vec2 around = vec2(-radial.y,radial.x)/max(.0001,6.2831853*dot(radial,radial));
		vec2 ddx = vec2(dot(around,dFdx(radial)),dFdx(local.y));
		vec2 ddy = vec2(dot(around,dFdy(radial)),dFdy(local.y));
		chasing = surface_page(chalice_trim,local,1.,ddx,ddy)-.502;
	}
	chasing *= close_detail*(.5+.5*workmanship.x);
	vec3 chisel = (a*dFdx(chasing)+b*dFdy(chasing))*.00032/max(abs(dot(a,dx)),1.e-10);
	bump -= chisel;
	pattern *= 1.+.49*chasing;
	float wear = workmanship.y*clamp(1.+close*(finish.y-.94)*2.,.4,1.15);
	ALBEDO = df_output(tint.rgb)*tint.a;
	METALLIC = response.y;
	ROUGHNESS = clamp(response.x+finish.x-reference+.08*wear-.12*workmanship.x,.1,.99);
	if (emission>0.) {
		EMISSION = fort_heat.rgb*emission;
		ROUGHNESS = .75;
	} else {
		ALBEDO *= pattern*(1.-.16*wear);
		
		float edge = relief.b*has_bake;
		float grime = has_bake*clamp((1.-cavity)+.42*seams.b,0.,1.);
		AO = finish.y*cavity;
		ALBEDO *= 1.-.19*grime;
		ROUGHNESS = clamp(ROUGHNESS+.15*grime-.09*edge*(1.+workmanship.x),.09,.99);
		if (response.y>.45) {
			float oxide = smoothstep(.33,.75,finish.x*.72+grime*.45+.17*(1.-edge));
			ALBEDO = mix(ALBEDO,ALBEDO*vec3(.75,.51,.33),oxide);
			METALLIC *= 1.-oxide;
			ROUGHNESS = mix(ROUGHNESS,.76,oxide);
		}
		NORMAL = normalize(NORMAL*sqrt(max(.01,1.-dot(xy,xy))) + handed*bump*close);
		if (response.z==26.) { RIM=.11+.11*(1.-relief.a); RIM_TINT=.72; }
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
	ROUGHNESS = df_filtered_roughness(ROUGHNESS,NORMAL,0.);
	IRRADIANCE = surface_diffuse(SCREEN_UV,fortress_ambient(field,n,ambient_scale));
	RADIANCE = surface_gloss(SCREEN_UV,room_reflection(point,n,CAMERA_POSITION_WORLD,ROUGHNESS,field));
	EMISSION += local_direct(SCREEN_UV,ALBEDO,METALLIC,SPECULAR);
}

#include "res://shaders/fortress_light.gdshaderinc"
