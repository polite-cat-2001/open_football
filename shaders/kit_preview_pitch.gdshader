shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

// Crisp GPU pitch shader for the KitPreview3D diorama: mipmapped anisotropic
// grass texture at two world-space scales, mown stadium stripes, and screen-
// space anti-aliased field markings (zero CPU pixel baking, zero blocky texels).

uniform sampler2D grass_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool has_grass_tex = false;
uniform vec2 pitch_half = vec2(34.0, 52.5);
uniform bool draw_lines = true;

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

float line_aa(float dist, float half_width) {
	float fw = max(fwidth(dist), 0.015);
	return 1.0 - smoothstep(half_width - fw * 0.5, half_width + fw * 0.5, dist);
}

void fragment() {
	vec2 p = world_pos.xz;
	// Base lush stadium turf colour blended with mipmapped grass at two scales
	// so close-up blades stay fine while mid-distance stays smooth and natural.
	vec3 turf = vec3(0.11, 0.27, 0.085);
	if (has_grass_tex) {
		vec3 fine = texture(grass_tex, p / 2.6).rgb;
		vec3 macro = texture(grass_tex, p / 15.0 + vec2(0.37, 0.19)).rgb;
		// Desaturate high-frequency noise slightly in the distance via mip/macro mix.
		vec3 blade = mix(fine, macro, 0.35);
		// Normalize around mid-green so the texture gives rich grain without harsh specks.
		turf = mix(vec3(0.13, 0.29, 0.095), blade * vec3(0.88, 0.96, 0.78), 0.72);
	}

	// Mown grass bands along the pitch length (soft edge so bands never alias).
	float stripe_coord = p.y / 6.2;
	float stripe_wave = smoothstep(-0.08, 0.08, sin(stripe_coord * 3.14159265));
	float stripe_gain = mix(0.90, 1.08, stripe_wave);
	vec3 color = turf * stripe_gain;
	float rough = mix(0.93, 0.86, stripe_wave);

	if (draw_lines) {
		float hw = 0.075; // 15 cm painted chalk line
		vec2 ap = abs(p);
		float in_pitch = step(ap.x, pitch_half.x + hw) * step(ap.y, pitch_half.y + hw);

		float m = 0.0;
		// Touchlines and goal lines
		m = max(m, line_aa(abs(ap.x - pitch_half.x), hw) * step(ap.y, pitch_half.y + hw));
		m = max(m, line_aa(abs(ap.y - pitch_half.y), hw) * step(ap.x, pitch_half.x + hw));
		// Halfway line
		m = max(m, line_aa(ap.y, hw) * step(ap.x, pitch_half.x + hw));
		// Centre circle (9.15 m radius) and centre spot
		float r = length(p);
		m = max(m, line_aa(abs(r - 9.15), hw));
		m = max(m, line_aa(r, 0.22));
		// Penalty boxes (40.32 m wide x 16.5 m deep)
		float pen_y = pitch_half.y - 16.5;
		m = max(m, line_aa(abs(ap.y - pen_y), hw) * step(ap.x, 20.16 + hw));
		m = max(m, line_aa(abs(ap.x - 20.16), hw) * step(pen_y - hw, ap.y) * step(ap.y, pitch_half.y + hw));
		// Six-yard boxes (18.32 m wide x 5.5 m deep)
		float six_y = pitch_half.y - 5.5;
		m = max(m, line_aa(abs(ap.y - six_y), hw) * step(ap.x, 9.16 + hw));
		m = max(m, line_aa(abs(ap.x - 9.16), hw) * step(six_y - hw, ap.y) * step(ap.y, pitch_half.y + hw));

		m *= in_pitch;
		vec3 chalk = vec3(0.88, 0.90, 0.86);
		color = mix(color, chalk, m * 0.92);
		rough = mix(rough, 0.96, m);
	}

	ALBEDO = color;
	ROUGHNESS = rough;
	SPECULAR = 0.16;
}
