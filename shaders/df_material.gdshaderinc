// scripts/materials.gd stores sRGB pigments and a Family byte. Fetch once
// per vertex. Index zero preserves the original material and shading.
uniform sampler2D df_palette : filter_nearest, repeat_disable;
uniform bool df_palette_enabled = false;
uniform bool calibrated_stone = true;

bool df_rock(int family) {
	return family == 9 || family == 10 || family == 11 || family == 13 || family == 14;
}

// No semantic mortar map is available. Use the original material AO,
// relief and colour outliers before contact shadows or weather are added.
float df_body(vec3 raw, float visibility, float relief) {
	float value = dot(raw,vec3(.3,.59,.11));
	float chroma = max(raw.r,max(raw.g,raw.b)) - min(raw.r,min(raw.g,raw.b));
	float recess = smoothstep(.42,.92,visibility) * smoothstep(.11,.31,value);
	float inclusions = max(smoothstep(.16,.38,chroma),smoothstep(.63,.85,value));
	return recess * (1.0-inclusions) * (1.0-.64*smoothstep(.27,.69,relief));
}

vec4 df_lookup(int id) {
	if (!df_palette_enabled || id == 0) { return vec4(0.0,0.0,0.0,-1.0); }
	vec4 raw = texelFetch(df_palette, ivec2(id & 63, id >> 6), 0);
	return vec4(raw.rgb, round(raw.a * 255.0));
}

int df_instance_id(vec2 layers) {
	return (int(layers.x) >> 5) | ((int(layers.y) >> 5) << 6);
}

float df_roughness(int family) {
	if (family == 1) { return .61; } // wood
	if (family == 2) { return .32; } // smelted metal
	if (family == 3) { return .18; } // glass and gems
	if (family == 5) { return .52; }
	if (family == 8) { return .46; } // ore
	if (family == 10) { return .24; } // volcanic glass
	if (family == 11) { return .36; } // polished stone
	if (family == 6 || family == 7 || family == 12) { return .91; }
	return .76;
}

// Normal derivatives stay inside the triangle. A unit ramp across a
// narrow face adds the missing turn at its edges to the same box filter.
float df_filtered_roughness(float rough, vec3 n, float face_coord) {
	vec4 surface = vec4(n,face_coord);
	vec4 dx = dFdx(surface), dy = dFdy(surface);
	float variance = min(.12,(dot(dx,dx)+dot(dy,dy))/12.);
	float alpha = rough*rough;
	return min(.99,sqrt(sqrt(alpha*alpha+variance)));
}

float df_metal(int family) {
	return family == 2 ? .81 : (family == 8 ? .24 : 0.0);
}

vec4 df_pattern_weights(int family) {
	return vec4(float(family == 13), float(family == 14), float(family == 10 || family == 11), float(family == 8));
}

// Break up the colour in world space so the grain crosses tile boundaries.
// Fade the fine inclusions before they become smaller than a pixel.
float df_pattern(vec3 p, vec4 weights, float relief, float footprint) {
	float bands = dot(p,vec3(5.4,46.0,7.6)) + sin(dot(p,vec3(9.0,3.0,5.0))) + relief*3.0;
	float vein = dot(p,vec3(8.0,4.4,6.2)) + 1.5*sin(bands*.17) + relief*2.8;
	float stripe = smoothstep(.75,.99,cos(vein));
	float speckle = sin(dot(p,vec3(247.0,141.0,172.0))) * cos(dot(p,vec3(144.0,-219.0,103.0)));
	float fine = 1.0 - smoothstep(.002,.012,footprint);
	return 1.0 + (weights.x*.43*speckle*fine + weights.y*.15*sin(bands)
		+ weights.z*.27*stripe + weights.w*.44*smoothstep(.25,.85,speckle)*fine)
		* (1.0 - smoothstep(.025,.095,footprint));
}

vec3 df_srgb(vec3 base) {
	return OUTPUT_IS_SRGB ? base : pow(max(base,vec3(0.0)),vec3(1.0/2.2));
}

vec3 df_output(vec3 paint) {
	return OUTPUT_IS_SRGB ? paint : pow(max(paint,vec3(0.0)),vec3(2.2));
}

// Keep texture relief and dark seams instead of multiplying two already
// dark base colours. Both renderers work in the same pigment space here.
vec3 df_pigment(vec3 pigment, float value) {
	float light = clamp(.08 + value*1.90,.12,1.38);
	float peak = max(pigment.r,max(pigment.g,pigment.b))*light;
	// Keep pale limestone, sand and light woods below clipping in full sun.
	float knee = OUTPUT_IS_SRGB ? .51 : .67;
	return pigment * (light/(1.0+max(peak-knee,0.0)*.82));
}

// Small props and loose stock have no board-scale or woven texture layer.
float df_grain(int family, vec3 p, float relief, float footprint) {
	if (family == 1) {
		float rings = p.z*162.0 + p.y*103.0 + sin(p.x*12.0+p.z*8.0)*1.5 + relief*4.0;
		float wave = .08*sin(rings) + .045*cos(2.1*rings);
		return 1.0 + wave*(1.0-smoothstep(.004,.022,footprint));
	}
	if (family == 4) {
		vec2 threads = (p.xz+p.y)*462.0;
		float weave = sin(threads.x)*cos(threads.y);
		return 1.0 + .16*weave*(1.0-smoothstep(.001,.007,footprint));
	}
	if (family == 5) { return 1.0 + .26*relief; }
	return 1.0;
}

vec4 df_dyed_finish(vec4 substrate, float style) {
	if (style >= 0.0) { return substrate; }
	int rgb = (-int(style)-1)>>1;
	vec3 pigment = vec3((rgb>>14)&127,(rgb>>7)&127,rgb&127)/127.0;
	return vec4(mix(pigment,substrate.rgb,.13),substrate.a<0.0 ? 4.0 : substrate.a);
}
