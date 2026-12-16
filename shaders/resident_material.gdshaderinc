// Layer ID always addresses the tail. The sign of the published detail
// address selects its pool and zero means the entire high chain is absent.
uniform vec4 surfaces[29];
uniform sampler2DArray tail_pigment_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray tail_orientation_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray tail_finish_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray pigment_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray orientation_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray finish_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray large_pigment_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray large_orientation_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray large_finish_map : filter_linear_mipmap_anisotropic, repeat_enable;

struct ResidentSample {
	vec4 pigment;
	vec2 normal;
	vec2 finish;
};

ResidentSample material_sample(int id,vec2 uv,vec2 du,vec2 dv) {
	float slot = surfaces[id].x;
	float width = max(length(du),length(dv));
	float fade = slot==0. ? 1. : clamp(log2(max(1.,512.*width)),0.,1.);
	vec3 address = vec3(uv,abs(slot)-1.);
	vec4 base = vec4(0.);
	vec2 xy = vec2(.5), finish = vec2(0.);
	if (fade<1.) {
		if (slot<0.) {
			base = textureGrad(large_pigment_map,address,du,dv);
			xy = textureGrad(large_orientation_map,address,du,dv).rg;
			finish = textureGrad(large_finish_map,address,du,dv).rg;
		} else {
			base = textureGrad(pigment_map,address,du,dv);
			xy = textureGrad(orientation_map,address,du,dv).rg;
			finish = textureGrad(finish_map,address,du,dv).rg;
		}
	}
	if (fade>0.) {
		address.z = float(id);
		base = mix(base,textureGrad(tail_pigment_map,address,du,dv),fade);
		finish = mix(finish,textureGrad(tail_finish_map,address,du,dv).rg,fade);
		vec2 hi = xy*2.-1.;
		vec2 lo = textureGrad(tail_orientation_map,address,du,dv).rg*2.-1.;
		vec3 n = mix(vec3(hi,sqrt(max(.0001,1.-dot(hi,hi)))),vec3(lo,sqrt(max(.0001,1.-dot(lo,lo)))),fade);
		xy = normalize(n).xy*.5+.5;
	}
	return ResidentSample(base,xy,finish);
}
