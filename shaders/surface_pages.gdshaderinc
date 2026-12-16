// Sixteen guard texels allow derivatives to cross a page at a frame edge.
float surface_page(sampler2DArray atlas, vec2 local, float width, vec2 dx, vec2 dy) {
	vec2 p = clamp(local,vec2(0.),vec2(.9999999))*width;
	vec2 tile = floor(p);
	vec3 address = vec3((16.+480.*fract(p))/512.,tile.x+width*tile.y);
	return textureGrad(atlas,address,dx*(width*480./512.),dy*(width*480./512.)).r;
}
