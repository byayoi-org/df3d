shader_type spatial;
render_mode specular_schlick_ggx;

#include "res://shaders/surface.gdshaderinc"
#include "res://shaders/df_material.gdshaderinc"
#include "res://shaders/engravings.gdshaderinc"

// Each sampler contains only layers of the original dimensions and BC format.
uniform sampler2DArray albedo2048 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray albedo1024 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normal2048 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normal1024 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray scalar2048 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray scalar1024 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray scalar512 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray scalar256 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray scalar16 : filter_linear_mipmap, repeat_enable;
uniform sampler2DArray emissive2048 : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2DArray emissive1024 : source_color, filter_linear_mipmap, repeat_enable;
uniform vec4 surface[23];
uniform vec4 extra[23];
uniform float ambient_scale = .5;
uniform bool continuous = false;
// Signed focal length in render pixels. The same eye drives shadow passes.
uniform vec4 bevel_view = vec4(0.0);
uniform sampler2D bark_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D bark_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D bark_material : filter_linear_mipmap_anisotropic, repeat_enable;
// RGB is sRGB pigment. A selects bark (1), fibrous stipe (2) or cap (3).
uniform vec4 tree_paint[128];
uniform sampler2D tree_grain : filter_linear_mipmap, repeat_enable;
varying vec4 wood_paint;
uniform sampler2D displacement_bytes : filter_nearest, repeat_disable;
uniform vec4 displacement_slots[46];
uniform vec2 displacement_factors[46];
varying vec3 pos;
varying vec4 face;
varying vec4 df_finish;
varying vec3 norm;

varying vec4 layer_weights[12];
uniform bool visual_displacement = true;

uniform bool multiscale = true;

float scalar_layer(float index, vec2 uv, vec2 dx, vec2 dy) {
	if (index < 128.0) { return textureGrad(scalar2048,vec3(uv,index),dx,dy).r; }
	if (index < 256.0) { return textureGrad(scalar1024,vec3(uv,index-128.0),dx,dy).r; }
	if (index < 384.0) { return textureGrad(scalar512,vec3(uv,index-256.0),dx,dy).r; }
	if (index < 512.0) { return textureGrad(scalar256,vec3(uv,index-384.0),dx,dy).r; }
	return textureGrad(scalar16,vec3(uv,index-512.0),dx,dy).r;
}

struct SampleSet {
	vec3 base;
	vec2 rg;
	float rough;
	float occ;
};

// All four channels use the same tangent frame, coordinates and gradients.
// In the distance sample one broader layer, with overlap only in transition.
SampleSet sample_set(vec4 ids, vec2 uv, vec2 du, vec2 dv) {
	SampleSet s;
	s.base = ids.x < 128.0 ? textureGrad(albedo2048,vec3(uv,ids.x),du,dv).rgb : textureGrad(albedo1024,vec3(uv,ids.x-128.0),du,dv).rgb;
	s.rg = ids.y < 128.0 ? textureGrad(normal2048,vec3(uv,ids.y),du,dv).rg : textureGrad(normal1024,vec3(uv,ids.y-128.0),du,dv).rg;
	s.rough = scalar_layer(ids.z,uv,du,dv);
	s.occ = scalar_layer(ids.w,uv,du,dv);
	return s;
}

SampleSet terrain_set(vec4 ids, vec2 uv, vec2 du, vec2 dv, float fade) {
	if (fade <= 0.0) { return sample_set(ids,uv,du,dv); }
	SampleSet far_set = sample_set(ids,uv*.237+vec2(.32,.77),du*.237,dv*.237);
	far_set.rg = mix(vec2(.5),far_set.rg,.46);
	far_set.occ = mix(1.0,far_set.occ,.72);
	if (fade >= 1.0) { return far_set; }
	SampleSet s = sample_set(ids,uv,du,dv);
	s.base = mix(s.base,far_set.base,fade);
	s.rg = mix(s.rg,far_set.rg,fade);
	s.rough = mix(s.rough,far_set.rough,fade);
	s.occ = mix(s.occ,far_set.occ,fade);
	return s;
}

vec2 projected(vec3 point, vec3 normal, bool side) {
	if (!side) { return point.xz; }
	float across = abs(normal.z) < abs(normal.x) ? -point.z : point.x;
	return vec2(normal.z + normal.x > 0.0 ? -across : across, -point.y);
}

bool has_cover(int cap, int side) {
	return (cap >= 2 && cap <= 5) || (cap == 1 && (side == 0 || side == 9));
}

void vertex() {
	if (!continuous && UV.x < 0.0 && CUSTOM0.w > 0.0) {
		vec3 anchor = (MODEL_MATRIX * vec4(CUSTOM0.xyz,1.0)).xyz;
		float depth = bevel_view.w < 0.0 ? 1.0 : max(.001, distance(anchor,bevel_view.xyz));
		float pixels = abs(bevel_view.w)*CUSTOM0.w / depth;
		VERTEX = mix(CUSTOM0.xyz,VERTEX,smoothstep(.55,1.05,pixels));
	}
	pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	norm = normalize(transpose(inverse(mat3(MODEL_MATRIX))) * NORMAL);
	face = vec4(mod(INSTANCE_CUSTOM.xy,32.0), INSTANCE_CUSTOM.zw);
	df_finish = vec4(0.0);
	wood_paint = vec4(0.0);
	// The two mesh paths have no vertex paint. Use Godot's reserved colour
	// channel for these four weights to stay within Forward+'s varying limit.
	vec4 style_factors = vec4(0.0, 0.0, 0.0, continuous ? 0.0 : UV.y);
	if (continuous) {
		face = vec4(0.0);
		int treatment = int(CUSTOM0.w) >> 16;
		UV = vec2(float(treatment & 3), float((treatment >> 2) & 1));
		for (int group = 0; group < 12; group++) { layer_weights[group] = vec4(0.0); }
		vec2 secondary = vec2(int(CUSTOM0.w) & 255, (int(CUSTOM0.w) >> 8) & 255) / 256.0;
		vec3 weights = vec3(1.0 - secondary.x - secondary.y, secondary);
		float horizontal = smoothstep(.36,.94,abs(norm.y));
		float shift = 0.0;
		for (int i = 0; i < 3; i++) {
			int key = int(CUSTOM0[i]);
			int tint = (key >> 10) & 15;
			if ((key & 1023) == (15 | (15 << 5)) && (key & (1 << 23)) == 0) {
				wood_paint += tree_paint[(key >> 10) & 127] * weights[i];
			} else if ((key & (1 << 23)) != 0 && weights[i] > 0.0) {
				int id = ((key >> 10) & 255) | (((key >> 19) & 15) << 8);
				vec4 raw = df_lookup(id);
				int family = int(raw.a);
				int cap = key & 31;
				float w = weights[i] * (has_cover(cap,(key >> 5) & 31) ? 1.0-horizontal : 1.0);
				df_finish += vec4(raw.rgb, df_roughness(family)) * w;
				face += df_pattern_weights(family) * w;
				style_factors.w += w;
				// Both wood projections share slot 15. Reuse the spare side
				// weight for host rock without adding another varying.
				if (df_rock(family)) { layer_weights[9].w += w; }
			} else {
				style_factors.xyz += vec3(float(tint == 6), float(tint == 2), float((key >> 14) & 15)/15.0) * weights[i];
			}
			for (int axis = 0; axis < 2; axis++) {
				int id = (key >> (axis*5)) & 31;
				float w = weights[i] * (axis == 0 ? horizontal : 1.0-horizontal);
				// The two spare weight components (layer 23) carry triplanar
				// ROCK and CAVE separately from adjacent walls and floors.
				if ((key & (1 << 18)) != 0 && (id == 0 || id == 9) && all(lessThan(surface[id],vec4(128.0)))) {
					layer_weights[id == 0 ? 5 : 11].w += w;
					continue;
				}
				if (id == 15) { layer_weights[3].w += w; }
				else { layer_weights[axis*6+id/4][id%4] += w; }
				int slot = id*2 + axis;
				vec4 record = displacement_slots[slot];
				if (visual_displacement && record.x > 0.0 && w > 0.0) {
					vec2 coord = fract(projected(pos * 4.0, norm, axis==1) * record.w);
					ivec2 cell = ivec2(floor(coord * record.yz));
					int addr = int(record.x) + cell.y * int(record.y) + cell.x;
					float value = texelFetch(displacement_bytes, ivec2(addr % 256, addr / 256), 0).r;
					vec2 factors = displacement_factors[slot];
					shift += (value - factors.y) * factors.x * w * .25;
				}
			}
		}
		VERTEX += NORMAL * shift;
	} else {
		df_finish = df_lookup(df_instance_id(INSTANCE_CUSTOM.xy));
		if (face.x == 15.0 && face.y == 15.0 && df_finish.w < 0.0) {
			wood_paint = tree_paint[int(face.w) & 127];
			face.w = 0.0;
		}
	}
	COLOR = style_factors;
}

void fragment() {
	vec4 style_factors = COLOR;
	vec3 n = normalize(norm);
	// Material 15 is bark on both the horizontal and vertical wood surfaces.
	float wood = continuous ? layer_weights[3].w : float(wood_paint.a > .5);
	vec4 paint = wood_paint / max(wood,.0001);
	vec2 stone_weights = continuous ? vec2(layer_weights[5].w,layer_weights[11].w) : vec2(0.0);
	float detail = clamp(wood + stone_weights.x + stone_weights.y,0.0,1.0);
	if (continuous && visual_displacement) {
		vec3 displaced = (INV_VIEW_MATRIX * vec4(VERTEX,1.0)).xyz;
		vec3 geom = cross(dFdx(displaced),dFdy(displaced));
		if (dot(geom,geom)>1e-16) { n = normalize(n + normalize(geom)*sign(dot(n,geom))*.45*(1.0-detail)); }
	}
	// Quantized normals on a 45-degree ramp can land just below the tie.
	// Keep the tread material on every orientation of the same slope.
	bool top = abs(n.y) + (continuous ? 0.0 : .0001) >= max(abs(n.x),abs(n.z));
	vec3 c = vec3(0.0);
	vec3 mapped = vec3(0.0);
	vec3 glow = vec3(0.0);
	float rough = 0.0;
	float occ = 0.0;
	float metal = 0.0;
	float spec = 0.0;
	vec2 uv = pos.xz;
	// At a fork the dominant plane changes continuously. Use the world-space
	// derivatives for each projection so a turn never crosses a UV seam.
	vec3 dx = dFdx(pos);
	vec3 dy = dFdy(pos);
	float footprint = max(length(dx),length(dy));
	float far_mix = multiscale && continuous ? smoothstep(.024,.11,footprint) : 0.0;
	if (detail > .0001) {
		vec3 blend = n*n;
		blend *= blend;
		// Near a tight crotch the fitted normal can point along the triangle.
		// Suppress projections that collapse to a line on the actual surface.
		vec3 area = abs(cross(dx,dy));
		vec3 slope = area / max(1e-12,length(area));
		blend *= .01 + .99 * smoothstep(vec3(.02),vec3(.32),slope);
		blend /= max(dot(blend,vec3(1.0)),1e-8);
		for (int plane = 0; plane < 3; plane++) {
			if (blend[plane] < .0001) { continue; }
			vec3 u = plane == 0 ? vec3(0,0,1) : vec3(1,0,0);
			vec3 v = plane == 1 ? vec3(0,0,1) : vec3(0,-1,0);
			vec2 coord = vec2(dot(pos,u),dot(pos,v)) * .92;
			vec2 du = vec2(dot(dx,u),dot(dx,v)) * .92;
			vec2 dv = vec2(dot(dy,u),dot(dy,v)) * .92;
			for (int layer = 0; layer < 2; layer++) {
				float amount = blend[plane] * stone_weights[layer];
				if (amount < .0001) { continue; }
				vec4 channels = surface[layer == 0 ? 0 : 9];
				SampleSet stone = terrain_set(channels,coord,du,dv,far_mix);
				c += amount * stone.base;
				mapped += amount * normal_layer(n,u,v,stone.rg);
				rough += amount * stone.rough;
				occ += amount * stone.occ;
				spec += amount * .5;
			}
			float w = blend[plane] * wood;
			if (w < .0001) { continue; }
			if (paint.a > 1.5) {
				float cap = smoothstep(2.0,3.0,paint.a);
				vec2 scale = mix(vec2(3.3,.33),vec2(.54),cap);
				float pore = textureGrad(tree_grain,coord*scale,du*scale,dv*scale).r - .5;
				float grain = textureGrad(tree_grain,coord*7.0,du*7.0,dv*7.0).r - .5;
				float rib = sin((pos.x+pos.z)*57.0+sin(pos.y*4.1)+pore*1.7);
				rib *= 1.0-smoothstep(.01,.05,max(length(dx),length(dy)));
				vec3 tone = mix(paint.rgb,vec3(.97,.79,.6),cap*smoothstep(.0,.78,-n.y)*.72);
				c += w * df_output(tone*(.94 + .39*pore + .18*grain + .064*rib));
				mapped += w * normal_layer(n,u,v,vec2(.5)+vec2(.17*pore+.032*rib,.12*grain));
				rough += w * (.69 + .17*grain - cap*.16);
				occ += w * (.88 + .18*pore);
				spec += w * .36;
				continue;
			}
			vec3 mra = textureGrad(bark_material,coord,du,dv).rgb;
			vec2 rg = textureGrad(bark_normal,coord,du,dv).rg;
			rg += .23 * (textureGrad(bark_normal,coord*2.7,du*2.7,dv*2.7).rg - .5);
			vec3 bark = df_srgb(textureGrad(bark_albedo,coord,du,dv).rgb);
			float value = dot(bark,vec3(.3,.59,.11));
			c += w * df_output(mix(paint.rgb * clamp(.16+value*2.2,.23,1.57),bark,.15));
			mapped += w * normal_layer(n,u,v,rg);
			metal += w * mra.r;
			rough += w * mra.g;
			occ += w * mra.b;
			spec += w * .5;
		}
	}
	for (int axis = 0; axis < 2; axis++) {
		bool side = axis == 1;
		vec3 u = side && abs(n.x)>abs(n.z) ? vec3(0,0,1) : vec3(1,0,0);
		vec3 v = side ? vec3(0,-1,0) : vec3(0,0,1);
		for (int layer = 0; layer < 23; layer++) {
			float w = continuous ? layer_weights[axis*6+layer/4][layer%4] : float(top != side && layer == int(round(face[axis])));
			if (w <= .0001) { continue; }
			if (layer == 15 && (continuous || wood > .5)) { continue; }
			vec4 channels = surface[layer];
			vec4 other = extra[layer];
			float freq = continuous ? displacement_slots[layer*2+axis].w : 0.0;
			vec3 tangent = u;
			if (side && freq>0.0 && ((abs(n.x)>abs(n.z)) != (n.z+n.x>0.0))) { tangent = -u; }
			// Building layers start at Mat.CASTLE. Anchor the joints to the wall
			// instead of shifting the UVs and their mip gradients with the eye.
			bool building = layer >= 11;
			float scale = freq>0.0 ? 4.0*freq : (building ? .49 : .30);
			vec2 coord = vec2(dot(pos,tangent), dot(pos,v)) * scale;
			vec2 duv = vec2(dot(dx,tangent),dot(dx,v))*scale;
			vec2 dvv = vec2(dot(dy,tangent),dot(dy,v))*scale;
			if (!continuous && !building && !multiscale) {
				vec3 view = mat3(INV_VIEW_MATRIX)*VIEW;
				coord += vec2(dot(view,u),dot(view,v))*(scalar_layer(other.x,coord,duv,dvv)-.5)*.012;
			}
			float fade = building ? 0.0 : far_mix;
			if (side && multiscale && continuous && !building) {
				tangent = abs(n.x)>abs(n.z) ? vec3(0,0,sign(n.x)) : vec3(-sign(n.z),0,0);
				coord.x = dot(pos,tangent)*scale;
				duv.x = dot(dx,tangent)*scale;
				dvv.x = dot(dy,tangent)*scale;
			}
			SampleSet s = terrain_set(channels,coord,duv,dvv,fade);
			vec3 base = s.base;
			vec2 rg = s.rg;
			// Blend the second side only along oblique natural faces.
			if (side && continuous && !building && multiscale) {
				float ratio = min(abs(n.x),abs(n.z))/max(.0001,max(abs(n.x),abs(n.z)));
				float blend = .5*smoothstep(.32,1.0,ratio);
				if (blend > .001) {
					vec3 alt = abs(n.x)>abs(n.z) ? vec3(-sign(n.z),0,0) : vec3(0,0,sign(n.x));
					SampleSet t = terrain_set(channels,vec2(dot(pos,alt)*scale,coord.y),
						vec2(dot(dx,alt)*scale,duv.y),vec2(dot(dy,alt)*scale,dvv.y),fade);
					base = mix(base,t.base,blend);
					s.rough = mix(s.rough,t.rough,blend);
					s.occ = mix(s.occ,t.occ,blend);
					mapped += w*blend*(normal_layer(n,alt,v,t.rg)-normal_layer(n,tangent,v,rg));
				}
			}
			// Grass colour spans several tiles. Layer finer forest-floor fibres
			// between the stems without rescaling the terrain displacement.
			if (continuous && !side && far_mix < 1.0 && (layer == 2 || layer == 4)) {
				vec2 fine = pos.xz * .76;
				vec2 du = dx.xz * .76;
				vec2 dv = dy.xz * .76;
				vec2 ids = surface[4].xy;
				vec3 litter = ids.x < 128.0 ? textureGrad(albedo2048,vec3(fine,ids.x),du,dv).rgb : textureGrad(albedo1024,vec3(fine,ids.x-128.0),du,dv).rgb;
				vec2 blades = ids.y < 128.0 ? textureGrad(normal2048,vec3(fine,ids.y),du,dv).rg : textureGrad(normal1024,vec3(fine,ids.y-128.0),du,dv).rg;
				base = mix(base, litter, .37*(1.0-far_mix));
				rg = mix(rg, blades, .48*(1.0-far_mix));
			}
			c += w * base;
			mapped += w * normal_layer(n,tangent,v,rg);
			rough += w * s.rough;
			occ += w * s.occ;
			metal += w * (other.y < 0.0 ? 0.0 : scalar_layer(other.y,coord,duv,dvv));
			spec += w * (other.z < 0.0 ? .5 : scalar_layer(other.z,coord,duv,dvv));
			if (other.w >= 0.0) {
				glow += w * (other.w < 128.0 ? texture(emissive2048,vec3(coord,other.w)).rgb : texture(emissive1024,vec3(coord,other.w-128.0)).rgb);
			}
		}
	}
	NORMAL = normalize(mat3(VIEW_MATRIX)*mapped);
	METALLIC = metal;
	SPECULAR = spec;
	EMISSION = glow;
	ROUGHNESS = rough;
	int edges = continuous ? 0 : (int(round(face.w)) >> 4) & 15;
	float material_occ = occ;
	float foot = 0.0;
	float variant = continuous ? 0.0 : mod(round(face.w),16.0);
	if (edges != 0 && norm.y>0.5) {
		vec2 t = fract(pos.xz);
		float dist = 1.0;
		if ((edges & 1) != 0) { dist = min(dist,1.0-t.y); }
		if ((edges & 2) != 0) { dist = min(dist,1.0-t.x); }
		if ((edges & 4) != 0) { dist = min(dist,t.y); }
		if ((edges & 8) != 0) { dist = min(dist,t.x); }
		foot = 1.0 - smoothstep(.0,.28,dist);
		occ *= 0.52+0.48*smoothstep(0.0,0.67,dist);
	}
	float coverage = continuous ? style_factors.w : float(df_finish.w >= 0.0);
	if (!continuous && top && has_cover(int(round(face.x)),int(round(face.y)))) { coverage = 0.0; }
	float host = continuous ? layer_weights[9].w : float(df_rock(int(round(df_finish.w)))) * coverage;
	float body = df_body(df_srgb(c), material_occ, length(mapped-n));
	float rock_mask = clamp(host,0.0,1.0)*body;
	if (coverage > .0001) {
		int family = int(round(df_finish.w));
		vec3 pigment = df_finish.rgb / coverage;
		float value = dot(df_srgb(c), vec3(.3,.59,.11));
		float finish_rough = continuous ? df_finish.w / coverage : df_roughness(family);
		vec4 pattern = continuous ? face : df_pattern_weights(family);
		float texture_scale = df_pattern(pos, pattern, value-.44, max(length(dx),length(dy)));
		if (!continuous) {
			texture_scale *= df_grain(family,pos,value-.44,max(length(dx),length(dy)));
			if (family == 4 || family == 5) {
				value = mix(.43,value,.32);
				NORMAL = normalize(mat3(VIEW_MATRIX)*mix(n,mapped,.25));
			}
		}
		vec3 finish = df_pigment(pigment,value)*texture_scale;
		float painted = coverage;
		float response = .31;
		if (calibrated_stone && host > .0001) {
			painted = clamp(coverage-host*(1.0-body),0.0,1.0);
			finish += (df_srgb(c)-vec3(value))*.34*host;
			response = mix(response,.81,host);
		}
		c = mix(c, df_output(finish), painted);
		ROUGHNESS = mix(rough, clamp(finish_rough + response*(rough-.75)+.031,.13,.98), painted);
		METALLIC = mix(metal, continuous ? .24*face.w : df_metal(family), coverage);
	}
	if (continuous) {
		vec3 stone = mix(c,vec3(dot(c,vec3(.31,.56,.13))),.75)*vec3(.80,.89,1.07);
		c = mix(c,stone,style_factors.x) * (1.0 + style_factors.z*.16);
		EMISSION += style_factors.y * vec3(1.2,.22,.018);
	} else {
		c *= face.z;
		occ *= .81 + .19 * clamp(style_factors.w+.38,0.0,1.0);
	}
	if (variant == 1.0) {
		float ripples = sin(uv.x*7.0+TIME*1.7+sin(uv.y*7.0))+cos(uv.y*9.0+uv.x*3.0-TIME);
		c = mix(vec3(0.012,0.079,0.093),vec3(0.023,0.21,0.23),0.46+0.18*ripples) + c*0.32;
		ROUGHNESS = 0.22;
	} else if (variant == 2.0) {
		EMISSION = vec3(1.0,0.19,0.016) * (1.2 + 0.15*sin(TIME*3.0 + uv.x*3.0));
		c *= vec3(1.0,0.32,0.03);
	} else if (variant == 3.0) {
		c = mix(c, vec3(0.045,0.33,0.36),0.77);
	} else if (variant == 4.0) {
		c = mix(c, vec3(0.76,0.29,0.054),0.72);
	} else if (variant == 5.0) {
		c = mix(c, vec3(0.60,0.085,0.035),0.78);
	} else if (variant == 6.0) {
		float gray = dot(c, vec3(.31,.56,.13));
		c = mix(c,vec3(gray),.75)*vec3(.80,.89,1.07);
	} else if (variant == 7.0) {
		c = mix(c, vec3(0.050,0.22,0.20),0.55);
	} else if (variant == 8.0) {
		c = mix(c, vec3(0.90,0.62,0.24),0.63);
	}
	// Bit 8 identifies slab brushes. Furniture uses this same shader.
	bool carved_floor = norm.y>.65 && abs(pos.y-round(pos.y))<.15 && (continuous || (int(round(face.w)) & 256)!=0);
	bool carved_wall = abs(norm.y)<.45 && (continuous || (int(round(face.w)) & 1024)!=0);
	if (engraving_columns > 0 && (carved_floor || carved_wall)) {
		engrave_surface(pos,n,dx,dy,mat3(VIEW_MATRIX),c,NORMAL,ROUGHNESS,occ);
	}
	// Preserve the primary joint phase. Broad stains are a world-space
	// field shared by slabs, steps and walls, even around a vertical corner.
	float wet_patch = 0.0;
	if (multiscale && rock_mask > .001) {
		float patina = .48*sin(dot(pos,vec3(.61,.35,.37)) + .83*sin(dot(pos,vec3(.16,-.32,.24))))
			+ .32*cos(dot(pos,vec3(-.39,.42,.69))) + .20*sin(dot(pos,vec3(.37,.81,-.23)));
		float close = 1.0-smoothstep(.004,.030,footprint);
		float cavity = 1.0-smoothstep(.53,.98,material_occ);
		if (!continuous && abs(n.y)<.4) {
			foot = 1.0-smoothstep(.01,.24,abs(pos.y-round(pos.y)));
		}
		float dust = foot*clamp(.42+.3*patina+.28*cavity,0.0,1.0)*(1.0-climate.x);
		float wear = rock_mask*(.6+.4*patina);
		vec3 tone = df_srgb(c)*(1.0+.113*rock_mask*patina);
		ROUGHNESS += rock_mask*(.072*patina+.085*cavity);
		if (close > .001) {
			vec3 u = top || abs(n.z)>=abs(n.x) ? vec3(1,0,0) : vec3(0,0,1);
			vec3 v = top ? vec3(0,0,1) : vec3(0,-1,0);
			vec3 a = (.84*u-.54*v)*1.63;
			vec3 b = (.54*u+.84*v)*1.63;
			SampleSet fine = sample_set(surface[0],vec2(dot(pos,a),dot(pos,b)),
				vec2(dot(dx,a),dot(dx,b)),vec2(dot(dy,a),dot(dy,b)));
			float w = close*wear;
			tone *= clamp(1.0+.57*w*(df_srgb(fine.base)-.43),vec3(.80),vec3(1.18));
			ROUGHNESS += w*.56*(fine.rough-.72);
			vec3 bump = normal_layer(n,normalize(a),normalize(b),fine.rg);
			NORMAL = normalize(NORMAL+mat3(VIEW_MATRIX)*(bump-n)*w*.38);
		}
		c = df_output(mix(tone,vec3(.60,.53,.43),dust*.32*rock_mask));
		ROUGHNESS = clamp(ROUGHNESS + dust*.09*rock_mask,.14,.985);
		wet_patch = host*clamp(.45+.35*patina+.36*cavity+.14*foot,0.0,1.0);
	}
	if (continuous && detail < .5) {
		float polished = smoothstep(1.35,1.95,UV.x);
		float hewn = smoothstep(.2,.9,UV.x)*(1.0-polished);
		float wall = 1.0-smoothstep(.26,.85,abs(n.y));
		vec3 tangent = abs(n.z) > abs(n.x) ? vec3(1,0,0) : vec3(0,0,1);
		float run = dot(pos,tangent);
		float ledge = pos.y + .029*sin(2.4*run+.35*sin(pos.y*4.1));
		float rock = rock_mask*wall*(1.0-hewn)*(1.0-polished);
		float bedding = sin(ledge*38.0+.9*sin(ledge*7.0));
		c *= 1.0+rock*(.062*bedding+.048*cos(ledge*9.4))*(1.0-far_mix);
		float phase = run*142.0+pos.y*39.0+.81*sin(run*7.3+floor(pos.y*8.0));
		float stroke = hewn * (1.0-smoothstep(.005,.025,footprint));
		float score = pow(.5+.5*cos(phase),5.0);
		c *= 1.0-stroke*.16*score;
		NORMAL = normalize(NORMAL+mat3(VIEW_MATRIX)*tangent*(stroke*.19*score*sin(phase)));
		float damp = UV.y * (1.0-smoothstep(.03,.38,abs(pos.y-round(pos.y))));
		c *= 1.0-.28*damp;
		ROUGHNESS = mix(ROUGHNESS,.32,polished*.74);
		ROUGHNESS = mix(ROUGHNESS,.12,damp*.84);
	}
	vec3 dn = fwidth(NORMAL);
	ROUGHNESS = min(.99,sqrt(ROUGHNESS*ROUGHNESS + min(.13,.12*dot(dn,dn))));
	float weather_sky;
	vec4 light_field = sample_probes(pos,n,clamp(wood,0.0,1.0),weather_sky);
	float dry = ROUGHNESS;
	weather(pos,n,weather_sky,TIME,c,ROUGHNESS);
	if (multiscale && host > .001) {
		float wet = climate.x*exposure_at(pos,weather_sky);
		if (!continuous && (int(round(face.w)) & 2048)!=0 && abs(n.y)<.55) {
			float line = abs(n.z)>abs(n.x) ? pos.x : pos.z;
			float run = 1.0-fract(pos.y);
			float channel = sin(line*42.3+.8*sin(line*19.3)+run*.52);
			float drip = smoothstep(.56,1.0,channel)*(1.0-smoothstep(.08,.74,run));
			drip *= (1.0-smoothstep(.008,.045,footprint))*weather_sky;
			c *= 1.0-drip*(.07+.15*climate.x);
			wet = max(wet,climate.x*drip);
		}
		ROUGHNESS = mix(ROUGHNESS, mix(dry,.065,.48+.52*wet_patch),wet*(1.0-climate.y));
		c *= 1.0 + (.5-wet_patch)*.18*wet;
	}
	if (!continuous && (int(round(face.w)) & 512)!=0 && n.y>.8) {
		// A cut is a fresh section, never an exposed roof.
		vec2 plan = fract(pos.xz);
		float inset = min(min(plan.x,plan.y),min(1.0-plan.x,1.0-plan.y));
		float diagonal = abs(fract((pos.x+pos.z)*6.0)-.5);
		float score = (1.0-smoothstep(.07,.11,diagonal))*(1.0-smoothstep(.008,.05,footprint));
		c = mix(c,vec3(dot(c,vec3(.21,.72,.07))),.48)*(.79+.13*score+.15*smoothstep(.0,.022,inset));
		ROUGHNESS = .88;
	}
	AO = occ * fortress_ao(light_field.a);
	IRRADIANCE = fortress_ambient(light_field,n,ambient_scale);
	RADIANCE = room_reflection(pos,normalize(mat3(INV_VIEW_MATRIX)*NORMAL),CAMERA_POSITION_WORLD,ROUGHNESS,light_field);
	ALBEDO = c;
}
