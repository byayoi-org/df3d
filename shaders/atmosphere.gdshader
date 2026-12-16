shader_type sky;

uniform sampler2D columns : filter_linear, repeat_disable;
uniform vec3 solar;
uniform vec3 sun_filter;
uniform float daylight;
uniform float overcast;

void sky() {
	float mu = clamp(dot(EYEDIR,solar),-1.,1.);
	float height = max(0.,EYEDIR.y);
	float x = (sqrt(height)*191.+.5)/192.;
	vec3 molecules = texture(columns,vec2(x,1./6.)).rgb;
	vec3 aerosol = texture(columns,vec2(x,.5)).rgb;
	vec3 diffuse = texture(columns,vec2(x,5./6.)).rgb;
	float g = .77;
	float phase = (1.-g*g)/pow(1.+g*g-2.*g*mu,1.5);
	vec3 scattered = (.75*(1.+mu*mu)*molecules+phase*aerosol+diffuse)*1.48;
	vec3 haze = mix(vec3(.64,.68,.71),vec3(.24,.28,.33),sqrt(height));
	vec3 air = mix(scattered,haze,overcast*.8);
	// The directional light already supplies the shadowed solar highlight.
	// Keep the tiny, bright disc out of the filtered environment map.
	if (!AT_CUBEMAP_PASS) {
		float disc = 1.-smoothstep(.0041,.0056,length(EYEDIR-solar));
		air += disc*sun_filter*16.*(1.-overcast);
	}
	vec3 ground = vec3(.068,.058,.048)*(1.+.6*EYEDIR.y);
	vec3 day = mix(ground,air,smoothstep(-.11,.01,EYEDIR.y));
	COLOR = day*daylight+vec3(.003,.006,.014)*(1.-daylight);
}
