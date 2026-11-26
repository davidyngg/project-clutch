shader_type canvas_item;
render_mode unshaded;

uniform float animation_speed : hint_range(0.0, 2.0) = 0.5;
uniform float glow_strength : hint_range(0.0, 2.0) = 1.0;
uniform float particle_strength : hint_range(0.0, 1.0) = 0.6;

uniform vec4 cyan : source_color = vec4(0.0, 0.9, 1.0, 1.0);
uniform vec4 violet : source_color = vec4(0.66, 0.25, 1.0, 1.0);

// Creates a repeatable random value for each particle.
float random_value(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

// Creates a bright line surrounded by a softer glow.
float neon_line(float distance_to_line) {
	float core = exp(-distance_to_line * 180.0);
	float halo = exp(-distance_to_line * 25.0);
	return core * 0.7 + halo * 0.25;
}

void fragment() {
	vec2 uv = UV;
	float t = TIME * animation_speed;

	// Dark navy background.
	vec3 color = vec3(0.018, 0.028, 0.07);

	// Ambient cyan and violet lighting.
	float left_glow = exp(-length(uv - vec2(0.0, 0.8)) * 4.0);
	float right_glow = exp(-length(uv - vec2(1.0, 0.2)) * 4.0);

	color += cyan.rgb * left_glow * 0.12;
	color += violet.rgb * right_glow * 0.15;

	// Animated ribbons around the screen edges.
	float wave1 = 0.12 + 0.10 * sin(uv.x * 4.0 + t);
	float wave2 = 0.88 + 0.10 * sin(uv.x * 4.0 - t);

	float ribbon1 = neon_line(abs(uv.y - wave1));
	float ribbon2 = neon_line(abs(uv.y - wave2));

	color += cyan.rgb * ribbon1 * glow_strength;
	color += violet.rgb * ribbon2 * glow_strength;

	// Floating particles.
	float aspect = SCREEN_PIXEL_SIZE.y / SCREEN_PIXEL_SIZE.x;
	vec2 grid = uv * vec2(aspect, 1.0) * 35.0;
	grid.y += t * 0.2;

	vec2 cell = floor(grid);
	vec2 local = fract(grid) - 0.5;

	float seed = random_value(cell);
	float particle = 1.0 - smoothstep(
		0.015, 0.055, length(local)
	);

	float pulse = 0.5 + 0.5 * sin(t * 2.0 + seed * 50.0);

	color += mix(cyan.rgb, violet.rgb, seed)
		* particle * pulse * step(0.65, seed)
		* particle_strength;

	COLOR = vec4(color, 1.0);
}