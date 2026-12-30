shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_schlick_ggx;

// Goal net: the NetSim cloth is a deforming triangle grid whose vertices arrive
// without normals. Derive one normal per triangle from screen derivatives (flat
// shading, like the original C++ net) and face it to the camera, so a pocket and
// both sides of the net take the light instead of a per-preset tint.
//
// The original netting texture is a 1-px thread on a 32-px tile; minified that
// breaks into dashes, so the thread is a procedural grid whose width grows with
// the on-screen cell size. The net stays continuous at any distance and turns
// denser at grazing angles, like real netting.

uniform vec4 net_tint : source_color = vec4(1.0);
uniform float net_thread : hint_range(0.0, 0.1) = 0.03125;
uniform float net_uv_scale : hint_range(0.5, 4.0) = 1.0;
uniform bool use_vertex_normal = false;
uniform bool use_pristine_grid = false;

void fragment() {
	if (!use_vertex_normal) {
		vec3 view_normal = normalize(cross(dFdx(VERTEX), dFdy(VERTEX)));
		if (dot(view_normal, VERTEX) > 0.0) {
			view_normal = -view_normal;
		}
		NORMAL = normalize((INV_VIEW_MATRIX * vec4(view_normal, 0.0)).xyz);
	} else {
		// Smooth interpolated vertex normal (already in view space, flipped for back faces by cull_disabled).
		// Subtle backlight keeps braided white twine luminous on back-lit folds instead of turning black.
		BACKLIGHT = vec3(0.45);
	}

	float net_alpha = 0.0;
	if (!use_pristine_grid) {
		vec2 fw = fwidth(UV);
		vec2 half_thread = max(vec2(net_thread * 0.5), 0.35 * fw);
		vec2 cell = abs(fract(UV) - 0.5);
		vec2 cover = 1.0 - smoothstep(half_thread - 0.5 * fw, half_thread + 0.5 * fw, cell);
		net_alpha = max(cover.x, cover.y);
	} else {
		// Ben Golus "Pristine Grid" energy-preserving AA for fine FIFA stadium netting
		// (116 mm square opening, 4.4 mm braided twine -> stays thin and airy at any distance).
		vec2 net_uv = UV * net_uv_scale;
		vec2 uv_ddx = dFdx(net_uv);
		vec2 uv_ddy = dFdy(net_uv);
		vec2 uv_deriv = max(
			vec2(length(vec2(uv_ddx.x, uv_ddy.x)), length(vec2(uv_ddx.y, uv_ddy.y))),
			vec2(1e-5)
		);
		vec2 target_w = vec2(net_thread);
		vec2 draw_w = clamp(target_w, uv_deriv, vec2(0.5));
		vec2 line_aa = uv_deriv * 1.5;
		vec2 grid_uv = 1.0 - abs(fract(net_uv) * 2.0 - 1.0);
		vec2 grid2 = smoothstep(draw_w + line_aa, draw_w - line_aa, grid_uv);
		// Preserve visual thickness when threads become sub-pixel by scaling alpha proportionally.
		vec2 coverage = clamp(target_w / draw_w, vec2(0.0), vec2(1.0));
		grid2 *= pow(coverage, vec2(0.82));
		// Smoothly fade to average coverage at extreme grazing/far distances (zero moire).
		grid2 = mix(grid2, target_w, clamp(uv_deriv * 2.0 - 1.0, vec2(0.0), vec2(1.0)));
		net_alpha = grid2.x + grid2.y - grid2.x * grid2.y;
	}

	ALBEDO = net_tint.rgb;
	ALPHA = net_alpha * net_tint.a;
	ROUGHNESS = 0.88;
}
