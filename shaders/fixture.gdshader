shader_type spatial;
#include "res://shaders/surface.gdshaderinc"
#include "res://shaders/visibility.gdshaderinc"
uniform bool flame;
uniform vec4 finish : source_color;
uniform float metal;
uniform int display=1;
varying vec3 point;

void vertex(){
	point=(MODEL_MATRIX*vec4(VERTEX,1.)).xyz;
}

void fragment(){
	vec3 n=normalize(mat3(INV_VIEW_MATRIX)*NORMAL);
	vec4 field=world_irradiance(point,n,indirect,CAMERA_POSITION_WORLD);
	ALBEDO=finish.rgb*(.9+.1*sin(dot(point,vec3(56.,27.,15.))));
	ROUGHNESS=mix(.76,.32,metal);
	METALLIC=metal;
	IRRADIANCE=scene_ambient(field,indirect);
	weather(point,n,field.a,TIME,ALBEDO,ROUGHNESS);
	RADIANCE=world_specular(point,n,normalize(CAMERA_POSITION_WORLD-point),ROUGHNESS,CAMERA_POSITION_WORLD);
	if(flame){ EMISSION=vec3(5.4,1.65,.23)*(.91+.09*sin(TIME*4.+point.y*9.)); }
	if(display==0){ ALBEDO=vec3(.48); EMISSION=vec3(0.); }
	if(display>=2){
		EMISSION=display==4 ? n*.5+.5 : (display==8 ? vec3(distance(point,CAMERA_POSITION_WORLD)/256.) : ALBEDO);
		ALBEDO=vec3(0.);
	}
}
