shader_type canvas_item;
render_mode unshaded;

uniform vec4 cyan : source_color = vec4(0.0, 0.9, 1.0, 1.0);
uniform vec4 violet : source_color = vec4(0.66, 0.25, 1.0, 1.0);

uniform vec2 rect_size = vec2(384.0, 94.0);
uniform float glow_strength : hint_range(0.0, 2.0) = 1.0;
uniform float corner_cut = 16.0;
uniform float brightness = 1.0;

// NEW: Support different corner styles and transparent interiors.
uniform bool rounded_corners = false;
uniform float corner_radius = 28.0;
uniform float fill_opacity : hint_range(0.0, 1.0) = 1.0;

void fragment() {
	vec2 uv = UV;
	vec2 p = (uv - 0.5) * rect_size;
	vec2 half_size = rect_size * 0.5 - vec2(12.0);

	// Original angled corners.
	vec2 q = abs(p) - half_size;

	float d = max(
		max(q.x, q.y),
		(q.x + q.y + corner_cut) * 0.7071
	);

	// NEW: Use rounded corners when enabled.
	if (rounded_corners) {
		vec2 r = abs(p) - half_size + vec2(corner_radius);

		d = length(max(r, vec2(0.0)))
			+ min(max(r.x, r.y), 0.0)
			- corner_radius;
	}

	// Blend cyan into violet horizontally.
	vec3 neon = mix(cyan.rgb, violet.rgb, uv.x);

	// Create the border, interior and glow.
	float border = 1.0 - smoothstep(0.8, 2.6, abs(d));
	float interior = 1.0 - smoothstep(-1.0, 1.0, d);
	float glow = exp(-max(d, 0.0) / 6.0);

	glow *= glow_strength * 0.5;
	glow *= 1.0 - smoothstep(8.0, 12.0, d);

	vec3 base = vec3(0.025, 0.045, 0.10);
	base += neon * 0.10;

	vec3 color = mix(base, neon, max(border, 1.0 - interior));

	// NEW: Allow the glow without covering the camera image.
	float outer_glow = glow * (1.0 - interior);

	float alpha = max(
		interior * fill_opacity,
		max(border, outer_glow)
	);

	COLOR = vec4(color * brightness, alpha);
}