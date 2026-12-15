// Forward+ owns the directional light and its cascades. Apply the RGB
// window/air path once, leaving local and indirect inputs untouched.
void light() {
	vec3 transmission = vec3(1.);
	if (fort_optics && LIGHT_IS_DIRECTIONAL) {
		transmission = sun_path;
	}
	float nl = clamp(dot(NORMAL,LIGHT),0.,1.);
	float nv = max(.001,dot(NORMAL,VIEW));
	vec3 h = normalize(VIEW+LIGHT);
	float nh = clamp(dot(NORMAL,h),0.,1.);
	float vh = max(.0,dot(VIEW,h));
	float a = max(.008,ROUGHNESS*ROUGHNESS);
	float den = nh*nh*(a*a-1.)+1.;
	float k = (ROUGHNESS+1.)*(ROUGHNESS+1.)*.125;
	float brdf = a*a/(PI*den*den*4.*mix(nv,1.,k)*mix(nl,1.,k));
	vec3 f0 = mix(vec3(.04),ALBEDO,METALLIC);
	vec3 fresnel = mix(f0,vec3(1.),pow(1.-vh,5.));
	vec3 incident = LIGHT_COLOR*transmission*ATTENUATION;
	float cosine = nl;
#ifdef VEGETATION_SURFACE
	cosine += max(0.,-dot(NORMAL,LIGHT))*leaf_transmission;
#endif
#ifdef RESIDENT_SURFACE
	cosine = max(0.,(dot(NORMAL,LIGHT)+skin_wrap)/(1.+skin_wrap))/(1.+skin_wrap);
	float longitudinal = dot(strand.xyz,h);
	float fiber_gloss = pow(max(0.,1.-longitudinal*longitudinal),28.);
	brdf = mix(brdf,.64*fiber_gloss,strand.w);
#endif
	DIFFUSE_LIGHT += incident*cosine*(1.-fresnel)*(1.-METALLIC)/PI;
	SPECULAR_LIGHT += incident*nl*brdf*fresnel*SPECULAR_AMOUNT;
}
