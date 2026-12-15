shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, ambient_light_disabled, specular_disabled;

uniform sampler2D scene_depth : hint_depth_texture, repeat_disable, filter_nearest;
uniform float simulation;
uniform sampler2D air : filter_nearest, repeat_disable;
uniform vec3 air_origin;
uniform float pixel_height = 1080.0;
varying float energy;
varying float phase;

void vertex() {
	vec3 anchor = MODEL_MATRIX[3].xyz;
	phase = INSTANCE_CUSTOM.x * 6.283185;
	float clock = INSTANCE_CUSTOM.w<0. ? -1.-INSTANCE_CUSTOM.w : (INSTANCE_CUSTOM.w>.5 ? simulation : TIME);
	float t = clock*(.38+.35*INSTANCE_CUSTOM.y);
	float heat = INSTANCE_CUSTOM.w<0. ? 0. : fract(INSTANCE_CUSTOM.w)*2.5;
	anchor.y += heat*.008*sin(t*2.8+phase);
	anchor += vec3(.021*sin(t+phase),.027*cos(t*.73+phase),.016*sin(t*.8-phase));
	vec3 center = (VIEW_MATRIX * vec4(anchor,1.0)).xyz;
	float depth = max(.001,-center.z);
	float pixels = .0011 * PROJECTION_MATRIX[1][1] * pixel_height / depth;
	float radius = clamp(pixels,.65,1.45);
	float size = 2.0*radius*depth/(pixel_height*PROJECTION_MATRIX[1][1]);
	energy = min(1.0,pixels*pixels/(radius*radius)) * smoothstep(.125,.26,depth)
		* (1.0-smoothstep(1.88,2.5,length(center))) * INSTANCE_CUSTOM.z;
	// Integrate only to this particle. Additive scattering behind a
	// dense smoke cell must not appear on the eye side of that cell.
	float tau = 0.;
	for (int i=0;i<6;i++) {
		vec3 p = mix(CAMERA_POSITION_WORLD,anchor,(float(i)+.5)/6.);
		ivec3 q = ivec3(floor(p-air_origin));
		if (all(greaterThanEqual(q,ivec3(0))) && all(lessThan(q,ivec3(32,7,32)))) {
			vec4 medium = texelFetch(air,ivec2(q.x,q.z+32*q.y),0);
			tau += medium.g+medium.a;
		}
	}
	energy *= exp(-tau*length(center)/6.);
	MODELVIEW_MATRIX = mat4(vec4(1.,0.,0.,0.),vec4(0.,1.,0.,0.),vec4(0.,0.,1.,0.),vec4(center,1.));
	VERTEX.xy *= size;
}

void fragment() {
	vec2 uv = UV*2.0-1.0;
	float z = textureLod(scene_depth, SCREEN_UV, 0.0).r;
	vec4 point = INV_PROJECTION_MATRIX*vec4(SCREEN_UV*2.0-1.0,z,1.0);
	float soft = smoothstep(.0,.06,VERTEX.z-point.z/point.w);
	ALBEDO = vec3(.94,.86,.72);
	vec2 twist = vec2(cos(phase),sin(phase));
	float shape = 1.+.16*dot(twist,uv);
	ALPHA = energy*soft*exp(-3.8*dot(uv,uv)*shape)*.36;
}

void light() {
	float g = .36;
	float hg = (1.0-g*g)/pow(max(.01,1.0+g*g+2.0*g*dot(VIEW,LIGHT)),1.5);
	DIFFUSE_LIGHT += ALBEDO*LIGHT_COLOR*ATTENUATION*hg*.24;
}
