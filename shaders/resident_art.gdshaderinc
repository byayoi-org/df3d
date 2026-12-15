#include "res://shaders/surface.gdshaderinc"
#include "res://shaders/visibility.gdshaderinc"

// Colours are descriptor RGB in sRGB space. Keep instance vectors unconverted
// until the final output so both the compatibility and Forward+ paths agree.
instance uniform vec4 hair = vec4(.5);
instance uniform vec4 skin_tone = vec4(.5);
instance uniform vec4 iris = vec4(.5);
instance uniform vec4 eyes = vec4(0.);
instance uniform vec4 nose = vec4(0.);
instance uniform vec4 shape = vec4(0.);
instance uniform vec4 jaw = vec4(0.);
instance uniform vec4 brows = vec4(0.);
instance uniform vec4 fibre = vec4(0.);
instance uniform vec4 dye = vec4(.46,.46,.46,0.);
instance uniform vec4 craft = vec4(0.);
instance uniform vec4 tailoring = vec4(0.);
instance uniform vec4 band = vec4(0.);
instance uniform float hand = 0.;
varying vec3 point;

void vertex() {
	if (hand != 0.0 && VERTEX.x*hand < 0.) {
		VERTEX = vec3(0.);
	} else if (hand == 0. && COLOR.a<.04) {
		float drop = 1.-smoothstep(-1.7,.5,UV2.y);
		VERTEX.x += drop*.014*max(0.,fibre.x+.13)*sin(UV2.y*6.+UV2.x);
		VERTEX.x *= 1.+.055*fibre.y*drop;
	} else if (hand == 0. && abs(COLOR.a-.3)<.04 && abs(UV.x-.5)<.24) {
		vec2 p = UV2*100.;
		float chin = 1.-smoothstep(-101.,-31.,p.y);
		float cheek = 1.-smoothstep(4.,42.,abs(p.y+31.));
		VERTEX.x *= 1.+(.17*jaw.y+.08*jaw.w)*chin+.038*jaw.x*cheek;
		VERTEX.y -= chin*jaw.w*abs(p.x)*.00018;
		VERTEX.z += chin*jaw.z*.011;
		float tip = exp(-dot(p+vec2(0,28),p+vec2(0,28))*.003);
		VERTEX.x += tip*p.x*.00055*nose.x;
		VERTEX.y += tip*(nose.z*.006-nose.y*.008);
		VERTEX.z += tip*(nose.y*.009+nose.w*.005);
	} else if (abs(COLOR.a-.2)<.04 && abs(UV2.x)>1.0) {
		VERTEX.x *= 1.+shape.y*.075;
		VERTEX.y -= shape.w*.012*(1.-smoothstep(-.47,.05,UV2.y));
	}
	point = (MODEL_MATRIX*vec4(VERTEX,1.)).xyz;
}

float inside(float d) {
	float w = clamp(fwidth(d)*.55,.001,2.);
	return 1.-smoothstep(-w,w,d);
}

float oval(vec2 p,vec2 radii) {
	return inside(length(p/radii)-1.);
}

vec3 portrait(vec3 skin,vec2 xy) {
	vec2 p = vec2(abs(xy.x),xy.y);
	float masculine = max(shape.z,0.);
	float feminine = max(-shape.z,0.);
	skin *= 1.-.11*smoothstep(78.,126.,p.x)-.075*smoothstep(20.,62.,p.y);
	float cheek = exp(-dot((p-vec2(70,-28))/vec2(29,14),(p-vec2(70,-28))/vec2(29,14)));
	skin = mix(skin,skin*vec3(1.,.49,.58)+vec3(.17,0.,.035),(.30-.14*shape.z)*cheek);
	float centre = 51.-10.*eyes.x;
	vec2 q = (p-vec2(centre,0.))/vec2(26.+feminine,18.+4.2*eyes.z-4.6*masculine+2.*feminine);
	q.y -= (.10+.115*masculine)*q.x;
	vec3 ink = vec3(.115,.055,.099)+hair.rgb*.09;
	float x2 = q.x*q.x;
	float x6 = x2*x2*x2;
	float top = .96-(.43-.21*masculine)*x2-(.49+.21*masculine)*x6;
	float bottom = -.89+.38*x2+.55*x6;
	float upper = q.y-top;
	float lower = bottom-q.y;
	float lens = inside(max(upper,lower));
	float lash = inside(max(upper-.22-.12*q.x-.16*brows.w-.055*feminine,-upper-.06));
	lash *= inside(max(-q.x-1.,q.x-1.02));
	lash = max(lash,(1.-masculine)*inside(abs(q.y-.38-.64*(q.x-1.))-.13+.43*(q.x-1.))*inside(abs(q.x-1.07)-.19));
	lash = max(lash,feminine*inside(abs(q.y-.65-.9*(q.x-.86))-.065)*inside(abs(q.x-.944)-.115));
	float lid = inside(abs(lower)-.037)*inside(abs(q.x-.22)-.81);
	float fold = inside(abs(upper-.43-.08*eyes.y)-.032)*inside(abs(q.x-.20)-.52);
	vec2 r = (q+vec2(.055,.035))/vec2(.70+.13*eyes.w-.09*masculine,1.09+.12*eyes.w);
	float dist = length(r);
	vec3 lens_color = mix(vec3(1.,.977,.953),vec3(.70,.63,.72),smoothstep(-.44,-.2,upper));
	vec3 jewel = mix(iris.rgb*1.2+vec3(.08,.04,.035),iris.rgb*.25+ink*.52,smoothstep(-.76,.5,r.y));
	jewel += .055*sin(atan(r.y,r.x)*22.)*smoothstep(.4,.8,dist)*iris.rgb;
	jewel = mix(jewel,ink,inside(.86-dist));
	jewel = mix(jewel,ink*.64,oval(r-vec2(0,.095),vec2(.39,.62)));
	float gleam = inside(abs(length(r*vec2(1.,1.2))-.75)-.08)*smoothstep(.3,.63,-r.y);
	jewel += (iris.rgb+.27)*gleam*.57;
	float sign_x = sign(xy.x);
	jewel = mix(jewel,vec3(1.),oval(r-vec2(-sign_x*.38,.32),vec2(.206,.18)));
	jewel = mix(jewel,vec3(1.),oval(r-vec2(sign_x*.45,-.35),vec2(.09,.074)));
	lens_color = mix(lens_color,jewel,inside(dist-1.));
	float shadow = inside(max(upper-.47-.18*eyes.y,lower))*inside(abs(q.x)-1.04);
	skin *= 1.-.125*shadow-.29*fold;
	skin = mix(skin,lens_color,lens);
	skin = mix(skin,ink,max(lash,lid*.79));
	float brow_y = 37.-6.*masculine+9.*brows.z-5.*x2+q.x*(3.+1.5*masculine);
	float brow = inside(abs(p.y-brow_y)-2.8-2.8*masculine-2.6*brows.y+2.1*x2+masculine*q.x)*inside(abs(q.x)-1.08-.52*brows.x);
	skin = mix(skin,mix(hair.rgb,ink,.50),brow);
	vec3 lip = skin*vec3(.65,.35,.39);
	float tip = oval(xy-vec2(1.,-28.-nose.y*6.+nose.z*3.),vec2(2.4+nose.x,1.8));
	vec2 bridge = (xy-vec2(2.5,-19.))/vec2(5.+nose.x,10.);
	skin *= 1.-.103*exp(-dot(bridge,bridge));
	skin = mix(skin,lip,.44*tip);
	skin += vec3(.078,.057,.043)*oval(xy-vec2(-1.7,-24.),vec2(2.,2.4));
	float smile = inside(abs(p.y+59.+3.*masculine-(.012-.006*masculine)*p.x*p.x)-1.1-.45*shape.x)*inside(p.x-16.-4.*masculine);
	skin = mix(skin,lip,.16*feminine*oval(xy+vec2(0,58.),vec2(16.,3.6)));
	skin += vec3(.079,.052,.049)*oval(xy+vec2(2,63.+3.*masculine),vec2(6.,1.4));
	return mix(skin,lip,.95*smile);
}

float weave(float x) {
	return sin(x)*(1.-smoothstep(.8,3.1,fwidth(x)));
}

// Fibre response, tailoring, wear and dye are independent properties.
// Seams take the garment colour unless the item has an actual band improvement.
vec3 textile(int tag,vec2 uv,vec2 body,float lightness,float rim) {
	vec3 base = dye.rgb;
	if (dye.w < 0.) { return base; }
	float skill = clamp(craft.x/5.,0.,1.);
	float wear = clamp(craft.y/3.,0.,1.);
	float density = 1.+.25*max(0.,craft.z)+.12*max(0.,craft.w);
	float texture_grain = weave(uv.x*441.*density)*weave(uv.y*363.*density);
	float grain = weave(uv.x*325.+17.*sin(uv.y*88.))*weave(uv.y*162.);
	float sheen = smoothstep(.68,.91,lightness);
	if (tailoring.w>0.) {
		float evenness = clamp(tailoring.x*.2,0.,1.);
		base *= 1.+(.041-.033*evenness)*grain;
	}
	if (dye.w == 1.) {
		base *= .98+.054*texture_grain+.022*weave(uv.x*124.+uv.y*8.);
	} else if (dye.w == 2.) {
		base *= .96+.052*grain+.038*texture_grain+.026*weave(uv.x*80.);
		base += .077*rim;
	} else if (dye.w == 3.) {
		base += vec3(.16,.15,.18)*(sheen+.45*rim);
		base *= .98+.026*weave(uv.x*75.+uv.y*2.);
	} else if (dye.w == 4.) {
		base *= .95+.096*grain+.033*weave(uv.x*278.+uv.y*39.);
		base += .125*sheen+.045*smoothstep(.28,.45,rim);
	} else if (dye.w == 5.) {
#ifdef TOON
		base *= .9+.13*rim;
		base += vec3(.28,.28,.3)*smoothstep(.79,.83,lightness);
		base += .16*(1.-smoothstep(.02,.06,abs(lightness-.49)));
#endif
	}
	if (tag == 1 && tailoring.y>0.) {
		// Offset each course of mail by half a ring. Fade below pixel resolution.
		vec2 cell = vec2(uv.x*64.,body.y*6.3);
		float lod = 1.-smoothstep(.15,.48,length(fwidth(cell)));
		vec2 q = fract(cell+vec2(mod(floor(cell.y),2.)*.5,0.))-.5;
		float link = 1.-smoothstep(.068,.139,abs(length(q*vec2(1.,.81))-.327));
		base *= mix(.91,.64+link*(.39+q.y*.69),lod);
	} else if (tag == 1 && tailoring.z>0.) {
		float y = 1680.+body.y*100.;
		// Cloth gathers under the waist binding and relaxes toward the hem.
		float gather = 1.-smoothstep(15.,142.,abs(y-1038.));
		float drape = weave(uv.x*100.53+.008*y+.6*sin(uv.x*31.4));
		float seam = abs(abs(uv.x-.5)-.244);
		base *= 1.+.072*drape*gather-.16*gather*gather-.12*inside(seam-.002);
		base *= 1.-.12*exp(-abs(y-1465.)*.019);
	}
	if (tag == 4) {
		float edge = min(uv.y,1.-uv.y);
		float stitch = weave(uv.x*(220.+211.*skill));
		float row = inside(abs(edge-.18-.038*(1.-skill)*grain)-(.044+.034*(1.-skill)));
		base *= .76+.13*skill+.12*grain*wear-.13*inside(edge-.055);
		base += row*(.056+skill*.065)*smoothstep(-.6,-.18,stitch);
		if (band.w>0.) { base = mix(base,band.rgb,inside(edge-.27)); }
	} else if (tag == 5) {
		base *= .47;
	}
	float abrasion = wear*clamp(.26+.44*grain+.25*texture_grain+step(.45,abs(uv.y-.5))*.28,0.,1.);
	return mix(base,vec3(dot(base,vec3(.3,.59,.11))*.88+.14),abrasion);
}

