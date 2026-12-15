shader_type spatial;
render_mode unshaded, cull_front, depth_draw_never, depth_test_disabled, fog_disabled;
uniform sampler2D lighting_atlas : filter_linear, repeat_disable;
uniform vec2 tangent;
uniform mat3 view_basis;
uniform sampler3D field : filter_linear, repeat_disable;
uniform sampler2D depth_map : hint_depth_texture, filter_nearest;
uniform vec3 low;
uniform vec3 extent;
uniform float noise_amount;
uniform sampler3D fog_distance : filter_linear, repeat_disable;
uniform bool distance_enabled;
uniform float extinction_scale=1.;
varying vec3 back;
void vertex() {
	back = (MODEL_MATRIX*vec4(VERTEX,1.0)).xyz;
}
void fragment() {
	vec3 eye = CAMERA_POSITION_WORLD;
	vec3 ray = normalize(back-eye);
	vec3 entry = min((low-eye)/ray,(low+extent-eye)/ray);
	float start = max(0.0,max(entry.x,max(entry.y,entry.z)));
	float depth = texture(depth_map,SCREEN_UV).r;
	vec4 hit = INV_PROJECTION_MATRIX * vec4(SCREEN_UV*2.0-1.0,mix(CLIP_SPACE_FAR,1.,depth),1.0);
	float end = min(length(back-eye), length(hit.xyz/hit.w));
	float interval = max(0.0,length(back-eye)-start)/32.0;
	vec3 view_ray = transpose(view_basis)*ray;
	vec2 tile_uv = .5+vec2(.5,-.5)*view_ray.xy/(-view_ray.z*tangent);
	vec2 inset = vec2(4.,2.)/vec2(textureSize(lighting_atlas,0));
	tile_uv=clamp(tile_uv,inset,1.-inset);
	vec3 scatter = vec3(0.0);
	float trans = 1.0;
	for (int i=0;i<32;i++) {
		float base=start+float(i)*interval;
		if (base>=end || trans<.005) { break; }
		float step_size=min(interval,end-base);
		vec3 p = eye+ray*(base+.5*step_size);
		vec3 uvw = (p-low)/extent;
		vec4 m = texture(field,uvw);
		float fade = smoothstep(0.0,.035,min(min(min(uvw.x,uvw.y),uvw.z),min(min(1.0-uvw.x,1.0-uvw.y),1.0-uvw.z)));
		float edge=distance_enabled ? 1.-smoothstep(.5,1.,textureLod(fog_distance,uvw,0.).r) : 1.;
		float absorb = 1.0-exp(-step_size*m.a*extinction_scale*edge*fade*(1.0+noise_amount*sin(p.x*.51+TIME*.12)*cos(p.z*.44+p.y*.29)));
		vec2 at=(vec2(float(i%8),float(i/8))+tile_uv)/vec2(8.,4.);
		vec3 encoded=textureLod(lighting_atlas,at,0.).rgb;
		vec3 energy=encoded/max(vec3(.01),1.-encoded);
		scatter += trans*absorb*m.rgb*energy;
		trans *= 1.0-absorb;
	}
	// Both backends integrate linear radiance. Compatibility blends transparent
	// surfaces in display space, including this unshaded volume.
	vec3 linear_color = scatter*vec3(.66,.77,.85)/max(.001,1.0-trans);
	ALBEDO = OUTPUT_IS_SRGB ? mix(linear_color*12.92,1.055*pow(max(vec3(0.),linear_color),vec3(1./2.4))-.055,step(vec3(.0031308),linear_color)) : linear_color;
	ALPHA = 1.0-trans;
}
