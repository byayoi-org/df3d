shader_type spatial;
// Refraction already includes the opaque scene. Keep only the nearest water
// surface, even when a bank or another section is submitted after it.
render_mode cull_disabled, depth_draw_always, fog_disabled;
#include "res://shaders/visibility.gdshaderinc"
#include "res://shaders/surface.gdshaderinc"
#include "res://shaders/heat.gdshaderinc"
uniform sampler2D depth_map : hint_depth_texture, filter_nearest, repeat_disable;
uniform sampler2D scene_map : hint_screen_texture, filter_linear_mipmap, repeat_disable;
uniform bool magma;
#include "res://shaders/room_capture.gdshaderinc"
uniform float snapshot_time=-1.;
uniform float wave_clock=-1.;

float view_depth(vec2 uv, mat4 inv_projection) {
	float depth=textureLod(depth_map,uv,0.0).r;
	vec4 p=inv_projection*vec4(uv*2.0-1.0,mix(CLIP_SPACE_FAR,1.0,depth),1.0);
	return -p.z/max(p.w,.00001);
}

varying vec2 sample_a;
varying vec2 sample_b;
varying float blend;

// Whole cycles per minute keep the wave phases continuous when TIME rolls over.
float wave_time() {
	return (wave_clock>=0. ? wave_clock : mod(TIME,60.)) * (TAU / 60.0);
}

float swell(vec2 p) {
	float t = wave_time();
	return sin(dot(p, vec2(2.4, .8)) + 12.0*t) + cos(dot(p, vec2(-.7, 2.8)) - 10.0*t);
}

// Use the same oblique waves for the surface slope (xy) and height (z).
vec3 ripples(vec2 p) {
	const vec2 k0 = vec2(8.4, 3.2);
	const vec2 k1 = vec2(-4.2, 5.6);
	const vec2 k2 = vec2(2.7, -12.1);
	const vec3 amplitude = vec3(.8, .75, .45);
	vec3 phase = vec3(dot(p, k0), dot(p, k1), dot(p, k2)) + vec3(10.0, -14.0, 17.0) * wave_time();
	vec3 slope = amplitude * cos(phase);
	return vec3((slope.x*k0 + slope.y*k1 + slope.z*k2) * .125, dot(amplitude, sin(phase)));
}

void vertex() {
	if(snapshot_time>=0. && CUSTOM0.y>=0.){
		VERTEX.y+=CUSTOM0.x*(1.-smoothstep(0.,.2,snapshot_time-CUSTOM0.y));
	}
	// Advect two short, staggered intervals. Each wraps only while its weight is zero.
	vec2 phase = fract(max(0.,wave_clock) * .5 + vec2(0.0, .5)) - .5;
	vec2 flow = UV2 / (1.0 + 2.0 * length(UV2));
	vec2 surface_xz = (MODEL_MATRIX*vec4(VERTEX,1.)).xz;
	sample_a = surface_xz - flow * phase.x;
	sample_b = surface_xz - flow * phase.y;
	blend = smoothstep(0.0, .5, abs(phase.x));
	float waves = mix(swell(sample_a), swell(sample_b), blend);
	VERTEX.y += waves * UV.y * .008;
}
void fragment() {
	vec3 ripple = mix(ripples(sample_a), ripples(sample_b), blend);
	float wave = ripple.z;
	vec3 gradient = vec3(ripple.x, 0.0, ripple.y);
	// Measure the contact with the bed before adding moving ripple normals.
	float gap = max(0.0, view_depth(SCREEN_UV, INV_PROJECTION_MATRIX) + VERTEX.z);
	float incidence = max(.08, abs(dot(NORMAL, VIEW)));
	float thickness = min(gap * incidence, UV.x);
	float contact = smoothstep(0.0, .045, thickness);
	float deep = smoothstep(.06, .26, UV.x);
	NORMAL = normalize(NORMAL + mat3(VIEW_MATRIX) * gradient * mix(.022, .075, deep));
	if (!FRONT_FACING) { NORMAL=-NORMAL; }
	float path = FRONT_FACING ? min(gap*length(VERTEX)/max(.001,-VERTEX.z),UV.x/incidence) : (snapshot_time>=0. ? length(VERTEX) : 0.);
	path*=smoothstep(0.,.09,length(VERTEX));
	contact*=smoothstep(0.,.08,length(VERTEX));
	vec2 uv = SCREEN_UV + NORMAL.xy * .021 * min(1.0, path) * contact;
	if (view_depth(uv,INV_PROJECTION_MATRIX)<-VERTEX.z) { uv=SCREEN_UV; }
	vec3 transmission=exp(-path*3.2*vec3(.65625,.24375,.14375));
	vec3 wet_point=(INV_VIEW_MATRIX*vec4(VERTEX,1.)).xyz;
	vec3 ambient_water=use_probes?irradiance(wet_point,vec3(0.,1.,0.)).rgb:vec3(.04);
	vec3 solar=fort_optics?textureLod(fort_sun_filter,SCREEN_UV,0.).rgb:vec3(0.);
	float caustic=clamp(dot(solar,vec3(.21,.72,.07)),0.,1.)*pow(.5+.25*wave,6.0)*.24*exp(-path)*contact;
	vec3 through=textureLod(scene_map,uv,clamp(path*.25,0.0,1.5)).rgb*(1.0+caustic);
	float fresnel=pow(1.0-clamp(dot(NORMAL,VIEW),0.0,1.0),5.0);
	float foam = (1.0 - smoothstep(.02, .32, min(gap, UV.y) + .04 * wave)) * deep;
	vec3 surface_pass=fort_optics?vec3(1.):transmission;
	EMISSION = interface_light(SCREEN_UV,uv,VERTEX,mix(vec3(1.0),surface_pass*(1.0-fresnel)*.84,contact),through,INV_PROJECTION_MATRIX,ambient_water,caustic);
	vec3 body=fort_optics?vec3(0.):vec3(.018,.105,.13)*(vec3(1.)-transmission);
	ALBEDO = (body + .3 * foam) * contact;
	ROUGHNESS = mix(.52, mix(.24, .105, deep) + .24 * foam, contact);
	SPECULAR = .58 * contact;
	if (has_surface && !magma) {
		vec3 p=(INV_VIEW_MATRIX*vec4(VERTEX,1.)).xyz;
		vec3 n=normalize(mat3(INV_VIEW_MATRIX)*NORMAL);
		vec3 v=normalize(CAMERA_POSITION_WORLD-p);
		RADIANCE=world_specular(p,n,v,ROUGHNESS,CAMERA_POSITION_WORLD);
		IRRADIANCE=scene_ambient(world_irradiance(p,n,true,CAMERA_POSITION_WORLD),true);
	} else if (use_probes && !magma) {
		vec3 p = (INV_VIEW_MATRIX*vec4(VERTEX,1.)).xyz;
		vec3 n = normalize(mat3(INV_VIEW_MATRIX)*NORMAL);
		vec4 field = irradiance(p,n);
		vec4 capture = vec4(0.0);
		if (use_room_atlas) {
			capture = room_capture(p+n*.018,reflect(normalize(p-CAMERA_POSITION_WORLD),n),ROUGHNESS);
		}
		RADIANCE = interface_reflection(SCREEN_UV,-VERTEX.z,capture,room_reflection(p,n,CAMERA_POSITION_WORLD,ROUGHNESS,field));
		IRRADIANCE = fortress_ambient(field,n,ambient_scale);
	}
	ALPHA=1.0;
	if (magma) {
		ALBEDO = vec3(.38,.036,.008);
		EMISSION = hot_surface(wet_point.xz);
		ROUGHNESS = .47;
	}
}
