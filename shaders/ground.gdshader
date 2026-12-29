shader_type spatial;
// Grass and bare earth beside the road. Tiles are 1000 m wide.
uniform sampler2D grain : filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec3 grass : source_color = vec3(0.43, 0.46, 0.25);
uniform vec3 earth : source_color = vec3(0.55, 0.47, 0.32);

void fragment() {
	float broad = 0.65 * texture(grain, UV * 3.0).r + 0.35 * texture(grain, UV * 23.0).r;
	float fine = texture(grain, UV * 200.0).r;
	ALBEDO = mix(grass, earth, smoothstep(0.35, 0.7, broad)) * (0.75 + 0.45 * fine);
	ROUGHNESS = 1.0;
	SPECULAR = 0.1;
}
