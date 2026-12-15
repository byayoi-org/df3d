shader_type spatial;
render_mode unshaded, depth_draw_never, depth_test_disabled, cull_disabled, fog_disabled;
uniform sampler2D depth_map : hint_depth_texture, filter_nearest, repeat_disable;
uniform float surface_y;
uniform float immersion;
uniform float scattering;

void vertex(){
	POSITION=vec4(VERTEX.xy,1.,1.);
}

void fragment(){
	float depth=textureLod(depth_map,SCREEN_UV,0.).r;
	vec4 view=INV_PROJECTION_MATRIX*vec4(SCREEN_UV*2.-1.,mix(CLIP_SPACE_FAR,1.,depth),1.);
	vec3 ray=(mat3(INV_VIEW_MATRIX)*view.xyz)/max(.00001,view.w);
	float distance_in_water=length(ray);
	if(ray.y>0.){
		distance_in_water*=clamp((surface_y-CAMERA_POSITION_WORLD.y)/ray.y,0.,1.);
	}
	float optical=distance_in_water*immersion;
	vec3 transmission=exp(-vec3(.96,.46,.28)*optical);
	float opacity=1.-dot(transmission,vec3(.25,.55,.2));
	vec3 color=vec3(.012,.095,.105)*scattering*(1.-transmission)/max(.0001,opacity);
	ALBEDO=OUTPUT_IS_SRGB ? pow(color,vec3(1./2.2)) : color;
	ALPHA=opacity;
}
