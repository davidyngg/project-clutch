shader_type canvas_item;

uniform float time_scale = 1.0;
uniform vec4 color_a : source_color = vec4(0.02, 0.03, 0.15, 1.0);
uniform vec4 color_b : source_color = vec4(0.08, 0.05, 0.22, 1.0);
uniform vec4 glow_color : source_color = vec4(0.24, 0.75, 1.0, 1.0);
uniform vec4 glow_color_2 : source_color = vec4(0.62, 0.35, 1.0, 1.0);

void fragment() {
	vec2 uv = UV;
	float t = TIME * 0.25 * time_scale;

	vec2 p = uv;
	p.y += sin((uv.x * 6.0) + t) * 0.03;
	p.x += cos((uv.y * 5.0) + t * 1.2) * 0.02;

	float wave1 = sin((p.x + p.y + t) * 8.0);
	float wave2 = sin((p.x * 4.0 - p.y * 7.0 - t * 1.4));

	float blend = 0.5 + 0.5 * sin(t + uv.y * 3.0);
	vec3 base = mix(color_a.rgb, color_b.rgb, uv.y + blend * 0.15);

	float glow = smoothstep(0.65, 1.0, wave1 * 0.5 + 0.5) * 0.18;
	float glow2 = smoothstep(0.7, 1.0, wave2 * 0.5 + 0.5) * 0.16;

	vec3 final_color = base;
	final_color += glow * glow_color.rgb;
	final_color += glow2 * glow_color_2.rgb;

	COLOR = vec4(final_color, 1.0);
}