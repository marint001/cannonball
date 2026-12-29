shader_type spatial;
// Asphalt, concrete and dirt. UV is in metres inside the tile; COLOR.rgb is the surface tint.
uniform sampler2D grain : filter_linear_mipmap_anisotropic, repeat_enable;

void fragment() {
	float fine = texture(grain, UV * 0.5).r;
	float broad = texture(grain, UV * 0.02).r;
	ALBEDO = COLOR.rgb * (0.72 + 0.32 * fine + 0.3 * (broad - 0.5));
	ROUGHNESS = 0.92;
	SPECULAR = 0.25;
}
