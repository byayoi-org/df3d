shader_type spatial;
render_mode cull_disabled, specular_schlick_ggx;

#include "res://shaders/surface.gdshaderinc"
#include "res://shaders/ground_cover.gdshaderinc"

uniform float wind_time = 0.0;
uniform float ambient_scale = .5;
uniform sampler2D blade_mask : filter_linear_mipmap, repeat_disable;
uniform sampler2D grain : filter_linear_mipmap, repeat_enable;
varying vec3 point;
varying vec2 grain_uv;
varying flat vec4 tint;
varying vec4 paint;
varying float root;

void vertex() {
	bool carpet = INSTANCE_CUSTOM.w>1.5;
	if (carpet) {
		VERTEX *= sqrt(clump_area(MODEL_MATRIX[3].xyz));
	}
	point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	// Use one continuous displacement field for wood and leaves, including
	// their shared attachment points. The root stays below the soil.
	grain_uv = point.xz + point.y*vec2(.61, .92);
	float h = max(0.0, point.y - MODEL_MATRIX[3].y);
	root = 1.0-smoothstep(.0,.07,h);
	bool crown = INSTANCE_CUSTOM.w<-.5;
	float phase = crown ? (-INSTANCE_CUSTOM.w-1.)*.02454369 : 0.;
	float gust = sin(dot(point.xz, vec2(.86, .65)) + 1.85*wind_time+phase);
	gust += .35*cos(point.z*3.7 - wind_time*2.65);
	float flex = crown ? smoothstep(.02,.42,length(VERTEX))*.43 : h*smoothstep(.0,.064,h);
	vec3 breeze = vec3(.93, 0.0, .37) * (gust*flex*.036);
	if (INSTANCE_CUSTOM.w < .5 || carpet) {
		VERTEX += breeze * MODEL_NORMAL_MATRIX;
		point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	}
	tint = vec4(INSTANCE_CUSTOM.xyz,carpet ? 0. : clamp(INSTANCE_CUSTOM.w,-1.,1.));
	paint = CUSTOM0;
}


varying vec3 sun_path;
varying float leaf_transmission;

void fragment() {
	sun_path = fort_optics ? textureLod(fort_sun_filter,SCREEN_UV,0.).rgb : vec3(1.);
	// Linear distance across the leaf and along its midrib. Filter out veins
	// smaller than a pixel so very fine blades don't sparkle in motion.
	if (abs(paint.a-.33)<.02 && texture(blade_mask,vec2(.5+.5*UV.x,UV.y)).r<.5) discard;
	float width = abs(UV.x);
	float detail = 1.0 - smoothstep(.08, .45, fwidth(UV.x) + fwidth(UV.y));
	vec3 c = paint.rgb;
	float soft = step(.2, paint.a);
	float green = soft * (1.0 - step(.84, paint.a));
	bool fan = paint.a > .73 && paint.a < .84;
	float rib = 1.0 - smoothstep(.016, .08, width);
	// Sample in rest space. Wind then moves the pattern with the branch.
	float fleck = texture(grain, grain_uv*8.5).r - .5;
	float stain = texture(grain, grain_uv*1.42).r - .5;
	float veins = abs(fract(UV.y*7.0 - width*(1.75-.7*width) + .16*stain) - .5);
	float lateral = (1.0 - smoothstep(.015, .09, veins)) * (1.0-.72*width);
	float fibre = texture(grain, UV*vec2(.28,.17) + grain_uv*.3).r - .5;
	if (green > .0) {
		float warm = tint.y*.01;
		c *= vec3(.86 + .28*warm, 1.0, 1.12 - .29*warm);
		float dry = tint.x*.01;
		c = mix(c, vec3(1.21, 1.02, .65)*c.g, dry);
		if (fan) {
			// Each vein forks towards the scalloped rim. Fade the smaller
			// branches independently before they fall below one pixel.
			float ray = UV.x / max(.04, UV.y);
			float frequency = ray * 13.0 + .13*stain;
			float footprint = fwidth(frequency);
			float ribs = 1.0 - smoothstep(.015, .13, abs(fract(frequency) - .5));
			float forks = 1.0 - smoothstep(.015, .14, abs(fract(frequency*2.0) - .5));
			float lines = ribs * (1.0 - smoothstep(.14, .58, footprint));
			lines += forks * smoothstep(.21, .67, UV.y) * (1.0 - smoothstep(.08, .28, footprint));
			float fringe = smoothstep(.94, 1.0, UV.y + .025*fleck);
			float fold = sin(ray*18.0 + .31*stain) * .05;
			c *= .94 + .16*fleck + .22*stain + detail*(fold + .13*lines);
			c += vec3(.075, .058, .009) * fringe * detail;
		} else if (paint.a > .55 && paint.a < .63) {
			// Arching secondary veins get finer towards the margin.
			float curve = UV.y*8.5 - 1.56*width - .51*width*width + .055*stain;
			float d = abs(fract(curve) - .5);
			float fine = abs(fract(curve*3.0 + .19*stain) - .5);
			float lateral_vein = (1.0 - smoothstep(.0, .079, d)) * (1.0 - .85*width);
			float fine_vein = (1.0 - smoothstep(.0, .087, fine)) * (1.0 - smoothstep(.03, .15, fwidth(curve)));
			float central = 1.0 - smoothstep(.0, .044 - .025*UV.y, width);
			c *= .96 + .21*fleck + .24*stain + detail*(.18*lateral_vein + .065*fine_vein);
			c += vec3(.091,.081,.024)*central*detail;
		} else {
			float lines = paint.a > .5 ? .23*lateral : .38*fibre;
			c *= 1.0 + .25*fleck + .28*stain + detail*(lines + rib*.27 + .09*smoothstep(.87, 1.0, width));
			c.r += max(.0,stain-.15)*.19;
		}
	} else if (paint.a > .1 && soft < .5) {
		// Radial gills on the underside, subtle growth rings on the skin.
		float underside = smoothstep(.15, .77, -(mat3(INV_VIEW_MATRIX) * NORMAL).y);
		float spoke = sin(atan(UV.y, UV.x)*36.0 + stain*1.8);
		float gills = smoothstep(.0,.85,spoke)*smoothstep(.1,.62,length(UV));
		float rings = sin(length(UV)*29.0 + 1.7*stain);
		c *= 1.0 + .18*fleck + .32*stain + mix(.055*rings, -.18*gills, underside)*detail;
	} else if (soft < .5) {
		c *= .92 + .53*fleck + .41*stain + .46*fibre;
	}
	c *= tint.z * (1.0-root*green*.29);
	ALBEDO = OUTPUT_IS_SRGB ? c : pow(c, vec3(2.2));
	SPECULAR = mix(.22, .31, green);
	ROUGHNESS = .86 - .22*green + fleck*.15;
	// Blended upward normals let the underside receive skylight. Light passing
	// through the leaf contributes on the opposite side.
	vec3 n = mat3(INV_VIEW_MATRIX) * NORMAL;
	n = normalize(n + vec3(fleck, .32*soft, fibre*.7) * vec3(.23, 1.0, .23));
	NORMAL = mat3(VIEW_MATRIX) * n;
	leaf_transmission = (fan ? .31 : .44*soft)*(1.0-.7*root);
	if (abs(paint.a-.15)<.02) leaf_transmission = .37*smoothstep(.62,1.,length(UV));
	float weather_sky;
	vec4 field = sample_probes(point,n,abs(tint.w),weather_sky);

	IRRADIANCE = surface_diffuse(SCREEN_UV,fortress_ambient(field,n,ambient_scale));
	RADIANCE = surface_gloss(SCREEN_UV,fortress_radiance(field));
	weather(point,n,weather_sky,wind_time,ALBEDO,ROUGHNESS);
	EMISSION += local_direct(SCREEN_UV,ALBEDO,METALLIC,SPECULAR);
}

#define VEGETATION_SURFACE
#include "res://shaders/fortress_light.gdshaderinc"
