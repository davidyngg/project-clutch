shader_type spatial;

uniform float near_depth = 2.0;
uniform float far_depth = 7.0;

uniform float color_strength : hint_range(0.0, 1.0) = 0.8;

void fragment() {
	float depth = -VERTEX.z;

	float t = clamp(
		(depth - near_depth) /
		(far_depth - near_depth),
		0.0, 1.0
	);

	vec3 near_color = vec3(1.0, 0.25, 0.15);
	vec3 mid_color = vec3(0.15, 0.95, 0.45);
	vec3 far_color = vec3(0.15, 0.45, 1.0);

	vec3 color;

	if (t < 0.5) {
		color = mix(
			near_color,
			mid_color,
			t * 2.0
		);
	} else {
		color = mix(
			mid_color,
			far_color,
			(t - 0.5) * 2.0
		);
	}

	ALBEDO = mix(vec3(0.9), color, color_strength);
	

	ROUGHNESS = 0.65;
	METALLIC = 0.0;
	SPECULAR = 0.3;
}