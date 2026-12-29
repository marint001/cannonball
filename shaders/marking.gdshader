shader_type spatial;
// Painted lines. UV.x is metres along the road, UV.y is 1 for dashed lines. Slightly worn.
uniform sampler2D grain : filter_linear_mipmap_anisotropic, repeat_enable;

void fragment() {
	if (UV.y > 0.5 && fract(UV.x / 10.0) > 0.4) {
		discard;
	}
	float wear = texture(grain, UV2 * 0.3).r;
	ALBEDO = COLOR.rgb * (0.7 + 0.3 * wear);
	ROUGHNESS = 0.7;
}
