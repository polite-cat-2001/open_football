shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

// Recolours the gpf_kit UV atlas into three independent zones matching
// GameplayFootball's template_kit.png / kit-generator regions:
//   shirt:  UV.y < 419/1024  (pattern applies ONLY here)
//   shorts: 419/1024 <= UV.y < 583/1024
//   socks:  UV.y >= 583/1024
// Outside the UV islands (black background in base_mask) stays black.

const float SHIRT_Y_END = 419.0 / 1024.0;
const float SHORTS_Y_END = 583.0 / 1024.0;
// Horizontal distance from front/back shirt centre (0.25 / 0.75) where the
// torso ends and the sleeve begins in fullbody.ase UV space (~0.143).
const float SLEEVE_HALF_U = 0.145;

uniform sampler2D base_mask : source_color, filter_linear_mipmap;
uniform sampler2D normal_map : hint_normal, filter_linear_mipmap;
uniform bool has_normal_map = false;
uniform bool has_custom_texture = false;
uniform sampler2D custom_texture : source_color, filter_linear_mipmap;
uniform vec4 shirt_color : source_color = vec4(1.0);
uniform vec4 shorts_color : source_color = vec4(1.0);
uniform vec4 socks_color : source_color = vec4(1.0);
uniform vec4 pattern_color : source_color = vec4(1.0);
uniform int pattern = 0; // 0 plain, 1 stripes, 2 halves, 3 hoops, 4 sash
uniform float shade_multiplier = 1.0;

void fragment() {
	vec4 base = texture(base_mask, UV);
	vec3 srgb = pow(max(base.rgb, vec3(0.0)), vec3(1.0 / 2.2));
	bool inside = max(srgb.r, max(srgb.g, srgb.b)) > 0.15;
	vec3 color = vec3(0.0);
	if (inside) {
		if (has_custom_texture) {
			color = texture(custom_texture, UV).rgb;
		} else if (UV.y < SHIRT_Y_END) {
			color = shirt_color.rgb;
			bool on = false;
			if (pattern == 1) {
				// Mirror-symmetric stripes centred on chest/back (0.25 and 0.75)
				// at 8 stripes across the torso width (~0.286 UV -> 28.0); sleeves
				// stay solid shirt_color instead of checkerboarding at the seams.
				float d = abs(mod(UV.x, 0.5) - 0.25);
				on = d < SLEEVE_HALF_U && mod(floor(d * 28.0 + 0.5), 2.0) >= 1.0;
			} else if (pattern == 2) {
				on = mod(UV.x, 0.5) >= 0.25;
			} else if (pattern == 3) {
				on = mod(floor(UV.y * (1024.0 / 48.0)), 2.0) < 1.0;
			} else if (pattern == 4) {
				on = mod((UV.x - UV.y) * (1024.0 / 80.0), 1.0) < 0.5;
			}
			if (on) {
				color = pattern_color.rgb;
			}
		} else if (UV.y < SHORTS_Y_END) {
			color = shorts_color.rgb;
		} else {
			color = socks_color.rgb;
		}
	}
	ALBEDO = color * shade_multiplier;
	ROUGHNESS = 0.85;
	if (has_normal_map) {
		NORMAL_MAP = texture(normal_map, UV).rgb;
	}
}
