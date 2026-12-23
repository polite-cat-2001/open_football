shader_type canvas_item;

uniform vec2 margin = vec2(0.115, 0.165);
uniform float phase_offset = 0.0;
uniform float time_override = -1.0;
uniform float wave_amp_y = 0.062;
uniform float wave_amp_x = 0.018;
uniform float wave_freq = 7.2;
uniform float wave_speed = 2.8;
uniform float normal_strength = 0.42;
uniform float shadow_strength = 0.36;
uniform float highlight_strength = 0.24;
uniform float weave_strength = 0.018;
uniform vec2 drop_shadow_offset = vec2(0.032, 0.068);
uniform float drop_shadow_softness = 0.065;
uniform float drop_shadow_alpha = 0.48;
uniform vec4 border_color = vec4(0.04, 0.06, 0.14, 0.28);

float flag_pin(float x) {
	return mix(0.22, 1.0, smoothstep(0.0, 0.78, clamp(x, 0.0, 1.0)));
}

float flag_height(vec2 p, float t) {
	float pin = flag_pin(p.x);
	float w1 = sin(p.x * wave_freq - t * wave_speed + p.y * 1.35);
	float w2 = sin(p.x * (wave_freq * 1.72) - t * (wave_speed * 1.31) - p.y * 2.15) * 0.34;
	float w3 = sin(p.x * (wave_freq * 0.62) - t * (wave_speed * 0.76) + p.y * 0.65) * 0.24;
	return (w1 + w2 + w3) * pin;
}

vec2 displace_uv(vec2 p, float t, out float h_out) {
	float h = flag_height(p, t);
	h_out = h;
	float pin = flag_pin(p.x);
	// 3D-like wave displacement: vertical billow + subtle horizontal foreshortening in folds.
	float dy = h * wave_amp_y;
	float dx = (cos(p.x * wave_freq - t * wave_speed + p.y * 1.35) * 0.65 - 0.35 * h * h) * wave_amp_x * pin;
	return vec2(p.x - dx, p.y - dy);
}

float rounded_box_sdf(vec2 p, vec2 b, float r) {
	vec2 q = abs(p) - b + vec2(r);
	return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

void fragment() {
	float t = (time_override >= 0.0) ? time_override : (TIME + phase_offset);
	vec2 p = (UV - margin) / (1.0 - 2.0 * margin);

	float h = 0.0;
	vec2 fp = displace_uv(p, t, h);

	// Analytical screen-space anti-aliasing along the curved cloth boundary.
	vec2 px_size = max(fwidth(fp), vec2(0.002));
	float aa = max(px_size.x, px_size.y) * 1.15;
	float corner_r = 0.016;
	float sdf = rounded_box_sdf(fp - vec2(0.5), vec2(0.5), corner_r);
	float flag_mask = 1.0 - smoothstep(-aa, aa, sdf);

	// Soft 3D floating drop shadow behind the flag, shifting subtly with wave depth.
	float h_sh = 0.0;
	vec2 sp = displace_uv(p - drop_shadow_offset - vec2(0.010, 0.016) * max(h, 0.0), t, h_sh);
	float sh_sdf = rounded_box_sdf(sp - vec2(0.5), vec2(0.5), corner_r + 0.015);
	float sh_mask = (1.0 - smoothstep(-drop_shadow_softness * 0.35, drop_shadow_softness, sh_sdf))
		* drop_shadow_alpha * COLOR.a;

	// Sample flag texture with crisp mipmapped filtering.
	vec4 tex = texture(TEXTURE, clamp(fp, vec2(0.0), vec2(1.0)));

	// True 3D surface normal from central differences of the cloth heightfield.
	vec2 eps = vec2(0.014, 0.014);
	float hx1 = flag_height(p + vec2(eps.x, 0.0), t);
	float hx0 = flag_height(p - vec2(eps.x, 0.0), t);
	float hy1 = flag_height(p + vec2(0.0, eps.y), t);
	float hy0 = flag_height(p - vec2(0.0, eps.y), t);
	float dh_dx = (hx1 - hx0) / (2.0 * eps.x);
	float dh_dy = (hy1 - hy0) / (2.0 * eps.y);
	vec3 N = normalize(vec3(-dh_dx * normal_strength, -dh_dy * normal_strength, 1.0));

	// Key light from top-left-front + gentle ambient fill + silk Blinn-Phong sheen.
	vec3 L = normalize(vec3(-0.42, -0.52, 0.75));
	vec3 V = vec3(0.0, 0.0, 1.0);
	vec3 H = normalize(L + V);

	float ndotl = dot(N, L);
	float wrap_diff = clamp((ndotl + 0.35) / 1.35, 0.0, 1.0);
	// Deepen troughs and lift crests based on 3D normal & height.
	float fold_ao = clamp(0.88 + h * 0.08, 0.72, 1.08);
	float light = mix(1.0 - shadow_strength, 1.0 + highlight_strength * 0.65, wrap_diff) * fold_ao;

	// Subtle silk specular highlight on wave crests (softened on bright white stripes).
	float luma = dot(tex.rgb, vec3(0.299, 0.587, 0.114));
	float spec = pow(max(dot(N, H), 0.0), 18.0) * highlight_strength * mix(1.0, 0.45, luma);

	// Micro cloth weave texture (very subtle physical fabric feel).
	float weave = (sin(fp.x * 340.0) * sin(fp.y * 230.0)) * weave_strength;

	// Gentle stitched-edge / rim darkening right along the cloth perimeter.
	float hem = 1.0 - smoothstep(0.0, 0.018, -sdf);
	vec3 flag_rgb = tex.rgb * (light + weave) + vec3(spec);
	flag_rgb = mix(flag_rgb, mix(flag_rgb * 0.78, border_color.rgb, border_color.a), hem * 0.65);

	// Soft top rim gleam for crisp 3D separation on dark scrim.
	float rim = (1.0 - smoothstep(0.0, 0.012, -sdf)) * clamp(0.5 - fp.y, 0.0, 1.0) * 0.16;
	flag_rgb += vec3(rim);

	float fg_a = flag_mask * COLOR.a;
	vec3 sh_rgb = vec3(0.01, 0.02, 0.06);

	// Premultiplied-style alpha composite of flag over floating drop shadow.
	float out_a = fg_a + sh_mask * (1.0 - fg_a);
	vec3 out_rgb = (flag_rgb * fg_a + sh_rgb * sh_mask * (1.0 - fg_a)) / max(out_a, 0.0001);
	COLOR = vec4(clamp(out_rgb, vec3(0.0), vec3(1.0)), out_a);
}
