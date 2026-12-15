// DF coordinates (x,y,level). The header stores a page offset in texels.
// Within a page RGB stores a one-based atlas slot and A the craft quality.
uniform ivec3 engraving_grid = ivec3(0);
uniform int engraving_columns = 0;
uniform sampler2D engraving_lookup : filter_nearest, repeat_disable;
uniform sampler2D engraving_atlas : filter_linear_mipmap, repeat_disable;
uniform vec3 sun_dir = vec3(-.3,.87,.4);

ivec4 engraving_entry(int index) {
	return ivec4(round(255.0 * texelFetch(engraving_lookup, ivec2(index % 1024, index / 1024), 0)));
}

int engraving_number(ivec4 entry) {
	return entry.r + 256 * entry.g + 65536 * entry.b;
}

void engrave_floor(vec3 point, vec2 dx, vec2 dy, mat3 view, inout vec3 color,
		inout vec3 normal, inout float roughness, inout float occ) {
	ivec3 block = ivec3(ivec2(floor(point.xz / 16.0)), int(round(point.y)));
	if (any(lessThan(block, ivec3(0))) || any(greaterThanEqual(block, engraving_grid))) { return; }
	int index = block.x + engraving_grid.x * (block.y + engraving_grid.y * block.z);
	int page = engraving_number(engraving_entry(index));
	if (page == 0) { return; }
	ivec2 cell = ivec2(point.xz) % 16;
	ivec4 entry = engraving_entry(page + cell.y * 16 + cell.x);
	int slot = engraving_number(entry) - 1;
	if (slot < 0) { return; }
	float fade = 1.0 - smoothstep(.055, .14, max(length(dx), length(dy)));
	if (fade <= 0.0) { return; }
	float scale = 1.0 / float(engraving_columns);
	vec2 origin = vec2(ivec2(slot % engraving_columns, slot / engraving_columns));
	vec2 local = fract(point.xz);
	// A slight irregularity at the bevel keeps fine cuts in the stone grain.
	float footprint = max(length(dx), length(dy));
	vec2 chip = sin(local.yx * 291.0 + local * 117.0) * sin(local * 439.0);
	local += .0019 * chip * (1.0 - smoothstep(.002,.009,footprint));
	vec2 uv = (origin + local) * scale;
	// Explicit gradients keep neighbouring tiles from affecting the mip level.
	vec2 du = dx * scale;
	vec2 dv = dy * scale;
	vec2 step_uv = vec2(.009 * scale, 0.0);
	float cut = textureGrad(engraving_atlas, uv, du, dv).r;
	float west = textureGrad(engraving_atlas, uv - step_uv, du, dv).r;
	float east = textureGrad(engraving_atlas, uv + step_uv, du, dv).r;
	float north = textureGrad(engraving_atlas, uv - step_uv.yx, du, dv).r;
	float south = textureGrad(engraving_atlas, uv + step_uv.yx, du, dv).r;
	float depth = (.64 * cut + .09 * (west + east + north + south)) * fade;
	float finish = float(entry.a) * .2;
	vec3 slope = vec3(east - west, 0.0, south - north) * fade;
	normal = normalize(normal + view * slope * (.86 + .28 * finish));
	// Directional bevel contrast also survives the diffuse light of a cutaway.
	float bevel = calibrated_stone ? 0.0 : dot(slope.xz, sun_dir.xz) / max(.25, length(sun_dir.xz));
	float tone = 1.0 - .36 * depth + .32 * bevel + .10 * length(slope) * (1.0 - cut);
	color *= df_output(vec3(max(.18, tone)));
	occ *= 1.0 - .24 * depth;
	roughness = mix(roughness, .84 - .27 * finish, depth);
}
