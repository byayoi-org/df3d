shader_type spatial;
render_mode cull_disabled, specular_schlick_ggx;

#include "res://shaders/surface.gdshaderinc"
#include "res://shaders/df_material.gdshaderinc"
#include "res://shaders/visibility.gdshaderinc"
varying vec3 point;
uniform sampler2D albedo_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_map : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D material_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D height_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D emissive_map : hint_default_black, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D albedo1_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal1_map : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D material1_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D height1_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D translucency_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D tint_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform int display = 1;
uniform bool layered;
uniform bool foliage;
uniform float wind_time = -1.0;
uniform bool has_tint;
uniform bool skinned;
uniform bool cutout;
uniform bool two_sided;
uniform bool is_leaf;
uniform bool ghost_passage = false;
uniform bool has_height;
varying flat float brightness;
varying flat float crown;
varying flat float leaf_warmth;
varying flat vec4 df_finish;
uniform bool main_surface = true;
uniform bool keep_fittings = false;

void vertex() {
	point = (MODEL_MATRIX * vec4(VERTEX,1.0)).xyz;
	df_finish = df_lookup(main_surface && !foliage && !skinned ? df_instance_id(INSTANCE_CUSTOM.xy) : 0);
	crown = float(foliage && INSTANCE_CUSTOM.w == 1.0);
	leaf_warmth = crown * (INSTANCE_CUSTOM.x*.01 - .5);
	if (foliage) {
		float t=wind_time<0.0 ? TIME : wind_time;
		float wind=sin(dot(point.xz,vec2(.6,.4))+t*1.8)+.45*cos(point.z+t*2.7);
		// The sapling cards mark their free tips in red. Their inner edge
		// must stay on the rigid shoot even when the spray points down.
		float sway = crown > .5 ? COLOR.r * .55 : clamp(VERTEX.y,0.0,3.0);
		VERTEX.x+=wind*sway*.026;
	}
	brightness = skinned ? 1.0 : INSTANCE_CUSTOM.z;
	// The frame shares the origin with the door leaf. Only pivot the leaf.
	if (is_leaf && INSTANCE_CUSTOM.w > 0.5) {
		mat3 hinge = mat3(vec3(0,0,1),vec3(0,1,0),vec3(-1,0,0));
		vec3 pivot = vec3(-0.773,0,0);
		VERTEX = pivot + hinge * (VERTEX-pivot);
		NORMAL = hinge * NORMAL;
		TANGENT = hinge * TANGENT;
		BINORMAL = hinge * BINORMAL;
	}
}

void fragment() {
	if (!two_sided && !FRONT_FACING) { discard; }
	// Let the visitor see through the part of the door about to cross the lens.
	// The frame, hinge state and distant views retain their usual appearance.
	if (ghost_passage) {
		float coverage = smoothstep(.23, .46, length(VERTEX));
		float sample_pos = fract(52.982 * fract(dot(FRAGCOORD.xy,vec2(0.06711,0.005837))));
		if (coverage <= sample_pos) { discard; }
	}
	vec2 uv = UV;
	float blend = layered ? COLOR.a : 0.0;
	if (has_height) {
		float height = texture(height_map,UV).r;
		if (layered) { height = mix(height,texture(height1_map,UV).r,blend); }
		float relief = height - 0.5;
		uv += relief * 0.003 * vec2(dot(VIEW,TANGENT),dot(VIEW,BINORMAL));
	}
	vec4 base = texture(albedo_map,uv);
	if (cutout && foliage) {
		// Foliage mips preserve coverage at 0.5. Screen-space dithering would
		// punch the same holes through every overlapping layer of leaves.
		// Keep leaf cards from filling the view as the eye enters a crown.
		float near_eye = crown * (1.0 - smoothstep(.24,.58,distance(point,CAMERA_POSITION_WORLD)));
		if (base.a < .5 + .62*near_eye) { discard; }
	} else if (cutout) {
		float coverage = smoothstep(0.0,1.0,smoothstep(0.0,1.0,base.a));
		float sample_pos = fract(52.982 * fract(dot(FRAGCOORD.xy,vec2(0.06711,0.005837))));
		if (coverage <= sample_pos) { discard; }
	}
	vec3 mra = texture(material_map,uv).rgb;
	vec2 rg = texture(normal_map,uv).rg;
	if (layered) {
		base.rgb = mix(base.rgb,texture(albedo1_map,uv).rgb,blend);
		mra = mix(mra,texture(material1_map,uv).rgb,blend);
		rg = mix(rg,texture(normal1_map,uv).rg,blend);
	}
	if (has_tint) { base.rgb *= mix(vec3(1.0),vec3(0.92,0.81,0.73),texture(tint_map,uv).r); }
	if (df_finish.a >= 0.0) {
		int family = int(df_finish.a);
		float w = keep_fittings ? 1.0 - smoothstep(.4,.8,mra.r) : 1.0;
		float value = dot(df_srgb(base.rgb),vec3(.3,.59,.11));
		float footprint = length(fwidth(point));
		float grain = df_pattern(point,df_pattern_weights(family),value-.44,footprint);
		grain *= df_grain(family,point,value-.44,footprint);
		vec3 pigment = df_pigment(df_finish.rgb,value) * grain;
		if (calibrated_stone && df_rock(family)) {
			vec3 raw = df_srgb(base.rgb);
			w *= df_body(raw,mra.b,length(2.0*rg-1.0));
			pigment += (raw-vec3(value))*.32;
		}
		base.rgb = mix(base.rgb,df_output(pigment),w);
		mra.r = mix(mra.r,df_metal(family),w);
		mra.g = mix(mra.g,clamp(df_roughness(family)+.33*(mra.g-.6),.14,.96),w);
		// A polished slab should not retain the depth of a sawn timber grain.
		if (family != 1) { rg = mix(rg,vec2(.5),.51*w); }
	}
	ALBEDO = base.rgb * brightness * (vec3(1.0) + leaf_warmth*vec3(.64,.12,-.42));
	METALLIC = mra.r;
	ROUGHNESS = mra.g;
	AO = mra.b;
	EMISSION = texture(emissive_map,uv).rgb;
	if (foliage) {
		BACKLIGHT = ALBEDO * texture(translucency_map,uv).r * (.6 + .32*crown);
	}
	vec2 xy = rg*2.0-1.0;
	float nz = sqrt(max(0.0,1.0-dot(xy,xy)));
	NORMAL = normalize(TANGENT*xy.x - BINORMAL*xy.y + NORMAL*nz);
	if (two_sided && !FRONT_FACING && !foliage) { NORMAL = -NORMAL; }
	vec3 n = mat3(INV_VIEW_MATRIX)*NORMAL;
	float weather_sky;
	if (grid_spacing > 0.0) {
		vec4 field = world_irradiance(point,n,indirect,CAMERA_POSITION_WORLD);
		weather_sky = field.a;
		IRRADIANCE = scene_ambient(field,indirect);
		RADIANCE = world_specular(point,n,normalize(CAMERA_POSITION_WORLD-point),ROUGHNESS,CAMERA_POSITION_WORLD);
	} else {
		vec4 field = sample_probes(point,n,crown,weather_sky);
		AO *= fortress_ao(field.a);
		IRRADIANCE = fortress_ambient(field,n,ambient_scale);
		RADIANCE = fortress_radiance(field);
	}
	weather(point,n,weather_sky,TIME,ALBEDO,ROUGHNESS);
	if (display==0) { ALBEDO=vec3(.48); ROUGHNESS=1.0; EMISSION=vec3(0); }
	if (display==4 || display==8 || display==9) {
		EMISSION=display==4 ? n*.5+.5 : (display==8 ? vec3(distance(point,CAMERA_POSITION_WORLD)/256.0) : ALBEDO);
		ALBEDO=vec3(0.0); SPECULAR=0.0; METALLIC=0.0;
	}
}
