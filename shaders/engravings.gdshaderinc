// DF coordinates (x,y,level). The header stores a page offset in texels.
// Within a page RGB stores a one-based atlas slot and A the craft quality.
#include "res://shaders/surface_pages.gdshaderinc"
uniform sampler2DArray carving_0 : filter_linear_mipmap, repeat_disable;
uniform sampler2DArray carving_1 : filter_linear_mipmap, repeat_disable;
uniform int carving_id_0 = -1;
uniform int carving_id_1 = -1;
uniform ivec3 engraving_grid = ivec3(0);
uniform int engraving_columns = 0;
uniform sampler2DArray engraving_lookup : filter_nearest, repeat_disable;
uniform sampler2DArray engraving_atlas : filter_linear_mipmap, repeat_disable;
uniform vec3 sun_dir = vec3(-.3,.87,.4);

ivec4 engraving_entry(int index) {
	return ivec4(round(255.0 * texelFetch(engraving_lookup, ivec3(index%512,(index/512)%512,index/262144), 0)));
}

int engraving_number(ivec4 entry) {
	return entry.r + 256 * entry.g + 65536 * entry.b;
}

vec3 carve_detail(sampler2DArray atlas, vec2 local, vec2 dx, vec2 dy) {
	vec2 step_uv = vec2(max(.00036,max(length(dx),length(dy))),0.);
	float cut = surface_page(atlas,local,7.,dx,dy);
	vec2 slope = vec2(surface_page(atlas,local+step_uv,7.,dx,dy)-surface_page(atlas,local-step_uv,7.,dx,dy),
		surface_page(atlas,local+step_uv.yx,7.,dx,dy)-surface_page(atlas,local-step_uv.yx,7.,dx,dy));
	return vec3(slope,cut);
}

void engrave_surface(vec3 point, vec3 n, vec3 px, vec3 py, mat3 view, inout vec3 color,
		inout vec3 normal, inout float roughness, inout float occ) {
	bool floor_face = n.y>.65;
	vec3 axis = abs(n.x)>abs(n.z) ? vec3(sign(n.x),0,0) : vec3(0,0,sign(n.z));
	int side = floor_face ? 0 : (axis.x<-.5 ? 1 : (axis.x>.5 ? 2 : (axis.z<-.5 ? 3 : 4)));
	vec3 u = floor_face ? vec3(1,0,0) : cross(vec3(0,1,0),axis);
	vec3 v = floor_face ? vec3(0,0,1) : vec3(0,-1,0);
	vec2 dx = vec2(dot(px,u),dot(px,v));
	vec2 dy = vec2(dot(py,u),dot(py,v));
	vec2 here = floor_face ? point.xz : point.xz-axis.xz*.16;
	int level = floor_face ? int(round(point.y)) : int(floor(point.y));
	ivec3 block = ivec3(ivec2(floor(here / 16.0)),level);
	if (any(lessThan(block, ivec3(0))) || any(greaterThanEqual(block, engraving_grid))) { return; }
	int index = block.x + engraving_grid.x * (block.y + engraving_grid.y * block.z);
	ivec4 header = engraving_entry(index);
	int page = engraving_number(header)+header.a*16777216;
	if (page == 0) { return; }
	ivec2 cell = ivec2(here) % 16;
	ivec4 entry = engraving_entry(page + side*256 + cell.y * 16 + cell.x);
	int slot = engraving_number(entry) - 1;
	if (slot < 0) { return; }
	if (!floor_face) { dx.y/=.62; dy.y/=.62; }
	float fade = 1.0 - smoothstep(.16,.44,max(length(dx), length(dy)));
	if (fade <= 0.0) { return; }
	float scale = 1.0 / float(engraving_columns);
	float layer = float(slot/(engraving_columns*engraving_columns));
	vec2 origin = vec2(ivec2(slot % engraving_columns, (slot / engraving_columns)%engraving_columns));
	vec2 local = floor_face ? fract(point.xz) : vec2(fract(dot(point,u)),1.0-(fract(point.y)-.08)/.62);
	if (any(lessThan(local,vec2(.015))) || any(greaterThan(local,vec2(.985)))) { return; }
	// A slight irregularity at the bevel keeps fine cuts in the stone grain.
	float footprint = max(length(dx), length(dy));
	vec2 chip = sin(local.yx * 291.0 + local * 117.0) * sin(local * 439.0);
	local += .00082 * chip * (1.0 - smoothstep(.002,.009,footprint));
	vec2 uv = (origin + local) * scale;
	// Explicit gradients keep neighbouring tiles from affecting the mip level.
	vec2 du = dx * scale;
	vec2 dv = dy * scale;
	vec2 step_uv = vec2(.009 * scale, 0.0);
	float cut = textureGrad(engraving_atlas, vec3(uv,layer), du, dv).r;
	float west = textureGrad(engraving_atlas, vec3(uv - step_uv,layer), du, dv).r;
	float east = textureGrad(engraving_atlas, vec3(uv + step_uv,layer), du, dv).r;
	float north = textureGrad(engraving_atlas, vec3(uv - step_uv.yx,layer), du, dv).r;
	float south = textureGrad(engraving_atlas, vec3(uv + step_uv.yx,layer), du, dv).r;
	float depth = (.64 * cut + .09 * (west + east + north + south)) * fade;
	float finish = float(entry.a) * .2;
	vec3 slope = (u*(east-west)+v*(south-north))*fade;
	float fine = 1.-smoothstep(.00095,.0034,footprint);
	if (fine>0. && (slot==carving_id_0 || slot==carving_id_1)) {
		vec3 detail = slot==carving_id_0 ? carve_detail(carving_0,local,dx,dy) : carve_detail(carving_1,local,dx,dy);
		depth = mix(depth,detail.z,fine);
		slope = mix(slope,(u*detail.x+v*detail.y)*.81+slope*.19,fine);
	}
	normal = normalize(normal + view * slope * (.86 + .28 * finish));
	// Directional bevel contrast also survives the diffuse light of a cutaway.
	float bevel = calibrated_stone ? 0.0 : dot(slope.xz, sun_dir.xz) / max(.25, length(sun_dir.xz));
	float tone = 1.0 - .36 * depth + .32 * bevel + .10 * length(slope) * (1.0 - cut);
	color *= df_output(vec3(max(.18, tone)));
	occ *= 1.0 - .24 * depth;
	roughness = mix(roughness, .84 - .27 * finish, depth);
}
