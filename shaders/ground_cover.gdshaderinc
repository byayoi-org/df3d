// Reference height is smoothed independently of the dynamic render scale.
// The sign distinguishes the orthographic map from a perspective tour.
uniform vec4 ground_view = vec4(0.);

float clump_area(vec3 anchor) {
	float scale = ground_view.w<0. ? -ground_view.w : ground_view.w/max(.01,distance(ground_view.xyz,anchor));
	return smoothstep(17.,45.,scale);
}
