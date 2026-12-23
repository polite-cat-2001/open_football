shader_type canvas_item;

uniform vec2 margin = vec2(0.08, 0.11);
uniform float phase_offset = 0.0;
uniform float time_override = -1.0;
uniform float wave_amp_y = 0.042;
uniform float wave_amp_x = 0.012;
uniform float wave_freq = 7.5;
uniform float wave_speed = 3.2;
uniform float shadow_strength = 0.24;
uniform float highlight_strength = 0.14;
uniform float edge_aa = 0.004;
uniform float border_width = 0.005;
uniform vec4 border_color = vec4(0.05, 0.07, 0.14, 0.35);

void fragment() {
	float t = (time_override >= 0.0) ? time_override : (TIME + phase_offset);
	vec2 p = (UV - margin) / (1.0 - 2.0 * margin);
	float pin = smoothstep(0.0, 0.85, clamp(p.x, 0.0, 1.0));

	float w1 = sin(p.x * wave_freq - t * wave_speed + p.y * 1.4);
	float w2 = sin(p.x * (wave_freq * 1.85) - t * (wave_speed * 1.37) - p.y * 2.2) * 0.32;
	float disp_y = (w1 + w2) * wave_amp_y * pin;
	float disp_x = cos(p.x * wave_freq - t * wave_speed) * wave_amp_x * pin;

	vec2 fp = vec2(p.x - disp_x, p.y - disp_y);
	float mask = smoothstep(0.0, edge_aa, fp.x)
		* smoothstep(0.0, edge_aa, 1.0 - fp.x)
		* smoothstep(0.0, edge_aa, fp.y)
		* smoothstep(0.0, edge_aa, 1.0 - fp.y);

	vec4 col = texture(TEXTURE, clamp(fp, vec2(0.0), vec2(1.0)));
	float slope = cos(p.x * wave_freq - t * wave_speed + p.y * 1.4) * pin;
	col.rgb *= 1.0 + clamp(slope, -1.0, 0.0) * shadow_strength
		+ clamp(slope, 0.0, 1.0) * highlight_strength;

	float edge_d = min(min(fp.x, 1.0 - fp.x), min(fp.y, 1.0 - fp.y));
	float border_mix = 1.0 - smoothstep(border_width * 0.6, border_width, edge_d);
	col.rgb = mix(col.rgb, border_color.rgb, border_mix * border_color.a);
	col.a = mask * COLOR.a;

	COLOR = col;
}
