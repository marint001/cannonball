shader_type spatial;
// Asphalt, concrete and dirt. UV is metres inside the tile. UV2 is (position in lanes, metres along).
// COLOR.rgb is the surface tint; COLOR.a is 0 for concrete.
uniform sampler2D grain : filter_linear_mipmap_anisotropic, repeat_enable;

void fragment() {
	float fine = texture(grain, UV * 1.9).r;
	float coarse = texture(grain, UV * 0.4).r;
	float broad = texture(grain, UV * 0.013).r;
	float shade = 0.94 + 0.22 * (fine - 0.5) + 0.08 * (coarse - 0.5) + 0.12 * (broad - 0.5);
	float polish = 0.0;
	if (UV2.x > 0.0) {
		// Tyres polish two bands in each lane; oil darkens the middle.
		float lane = fract(UV2.x);
		float tyres = smoothstep(0.13, 0.03, abs(abs(lane - 0.5) - 0.23));
		float oil = smoothstep(0.12, 0.0, abs(lane - 0.5));
		shade *= 1.0 - 0.10 * tyres - 0.05 * oil;
		polish = 0.10 * tyres;
		if (COLOR.a < 0.5) { // concrete slabs with joints every 5 m and between lanes
			float across = abs(fract(UV2.y / 5.0 + 0.5) - 0.5) * 5.0;
			float beside = min(lane, 1.0 - lane) * 3.4;
			float joint = 1.0 - smoothstep(0.0, max(fwidth(UV2.y), 0.03), across);
			joint = max(joint, 1.0 - smoothstep(0.0, max(fwidth(UV2.x) * 3.4, 0.03), beside));
			shade *= 1.0 - 0.35 * joint;
		}
	}
	ALBEDO = COLOR.rgb * shade;
	ROUGHNESS = 0.9 - polish;
	SPECULAR = 0.3;
}
