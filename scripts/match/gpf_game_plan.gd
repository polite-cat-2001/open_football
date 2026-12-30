class_name GpfGamePlan
extends Control
# Game plan screen shared by the pre-match hub and the in-match pause menu.
# Layout follows the career prototype / FIFA reference: one half per team, a
# tab strip (SQUAD / FORMATIONS / ROLES), a player header with a radar, a
# vertical pitch, a bottom drawer (bench + reserve, scheme cards or role tiles)
# and a READY overlay that replaces the whole half.
#
# Two data sources, never read by the screen itself:
#   prematch: MatchLineup objects (swaps rewrite the lineup used by the package)
#   match:    GpfRuntimeNode.get_squad() plus the substitution/plan bridge

signal close_requested
signal lineup_changed
signal ready_changed(team_id: int, ready: bool)

const HINTS_SCENE := preload("res://scenes/ui/ui_hints_bar.tscn")

# Career prototype theme (web/src/styles/theme.css + squad*.css).
const C_TILE := UiTokens.TILE
const C_INK := UiTokens.INK
const C_INK2 := UiTokens.INK_2
const C_FOCUS_FILL := UiTokens.FOCUS_FILL
const C_FOCUS_INK := UiTokens.FOCUS_INK
const C_FOCUS_INK2 := UiTokens.FOCUS_INK_2
const C_RAIL := UiTokens.RAIL
const C_MARK := UiTokens.FOCUS_MARK
const C_WIN := Color(0.184, 0.490, 0.310, 1.0)
const C_LOSS := Color(0.698, 0.227, 0.282, 1.0)
const C_WARN := Color(0.651, 0.416, 0.0, 1.0)
const C_PITCH := Color("#528023")
const C_PITCH_HI := Color("#5a8929")
const C_PITCH_LINE := Color(1.0, 1.0, 1.0, 0.86)
const C_TILE_ALT := Color(0.910, 0.925, 0.949, 1.0)
const C_SHADOW := Color(0.016, 0.035, 0.078, 0.30)
const C_PANEL_BG := Color(0.190, 0.160, 0.300, 0.78)
const C_SCRIM := Color(0.015, 0.035, 0.078, 0.18)

const TAB_SQUAD := 0
const TAB_FORMATIONS := 1
const TAB_ROLES := 2
const TAB_NAMES: Array[String] = ["SQUAD", "FORMATIONS", "ROLES"]
const TAB_KEYS: Array[String] = [
	"plan.tab.squad",
	"plan.tab.formations",
	"plan.tab.roles",
]
# FORMATIONS and ROLES share one drawer height so the pitch above them keeps
# the same size when the tab changes.
const TAB_DRAWER_H := 224.0
const TAB_DRAWER_MIN_H := 168.0

# User-facing role order from GamePlanPage::planRoleOrder.
const TEAM_ROLE_ROWS := [
	{"role": 0, "name": "Captain", "key": "plan.role.captain"},
	{"role": 3, "name": "Free kick far", "key": "plan.role.fk_far"},
	{"role": 2, "name": "Free kick near", "key": "plan.role.fk_near"},
	{"role": 1, "name": "Penalty taker", "key": "plan.role.penalty"},
	{"role": 4, "name": "Left corner", "key": "plan.role.corner_left"},
	{"role": 5, "name": "Right corner", "key": "plan.role.corner_right"},
]

const RADAR_AXES := [
	{"label": "Tempo", "key": "plan.radar.tempo", "keys": ["physical_velocity", "physical_acceleration"]},
	{"label": "Shots", "key": "plan.radar.shots", "keys": ["technical_shot", "physical_shotpower", "technical_volley"]},
	{"label": "Pass", "key": "plan.radar.pass", "keys": ["technical_shortpass", "technical_highpass", "mental_vision"]},
	{"label": "Dribble", "key": "plan.radar.dribble", "keys": ["technical_ballcontrol", "technical_dribble", "physical_agility"]},
	{"label": "Defence", "key": "plan.radar.defence", "keys": ["technical_standingtackle", "technical_slidingtackle", "mental_defensivepositioning"]},
	{"label": "Phys", "key": "plan.radar.phys", "keys": ["physical_stamina", "mental_resilience", "physical_reaction"]},
]

const STAT_LABELS := {
	"physical_balance": "Balance",
	"physical_reaction": "Reaction",
	"physical_acceleration": "Acceleration",
	"physical_velocity": "Velocity",
	"physical_stamina": "Stamina",
	"physical_agility": "Agility",
	"physical_shotpower": "Shot power",
	"technical_standingtackle": "Stand. tackle",
	"technical_slidingtackle": "Slide tackle",
	"technical_ballcontrol": "Ball control",
	"technical_dribble": "Dribbling",
	"technical_shortpass": "Short pass",
	"technical_highpass": "High pass",
	"technical_header": "Header",
	"technical_shot": "Shot",
	"technical_volley": "Volley",
	"mental_calmness": "Calmness",
	"mental_workrate": "Work rate",
	"mental_resilience": "Resilience",
	"mental_defensivepositioning": "Def. positioning",
	"mental_offensivepositioning": "Off. positioning",
	"mental_vision": "Vision",
}


static func _tab_labels() -> Array[String]:
	var out: Array[String] = []
	for key in TAB_KEYS:
		out.append(UiText.t(key))
	return out


static func _role_title(row_index: int) -> String:
	if row_index < 0 or row_index >= TEAM_ROLE_ROWS.size():
		return ""
	return UiText.t(str(TEAM_ROLE_ROWS[row_index]["key"]))


static func _stat_label(stat_key: String) -> String:
	if STAT_LABELS.has(stat_key):
		return UiText.t("plan.stat.%s" % stat_key)
	return stat_key

const DEFAULT_COLORS := {
	0: Color(0.16, 0.32, 0.95),
	1: Color(0.95, 0.16, 0.12),
}
const PHOTO_ASPECT := 0.80
const ROW_REPEAT_MS := 180
const READY_HOLD_MS := 550
const BENCH_SIZE := MatchLineup.BENCH_SIZE


static func _draw_texture_contain(canvas: CanvasItem, texture: Texture2D,
		rect: Rect2, align_bottom := true, modulate := Color(1, 1, 1, 1)) -> void:
	if texture == null:
		return
	var tex_size := texture.get_size()
	if tex_size.x <= 0.0 or tex_size.y <= 0.0:
		return
	var scale := minf(rect.size.x / tex_size.x, rect.size.y / tex_size.y)
	var draw_size := tex_size * scale
	var y := rect.position.y + rect.size.y - draw_size.y
	if not align_bottom:
		y = rect.position.y + (rect.size.y - draw_size.y) * 0.5
	var position := Vector2(rect.position.x + (rect.size.x - draw_size.x) * 0.5, y)
	canvas.draw_texture_rect(texture, Rect2(position, draw_size), false, modulate)


static func _draw_refresh_icon(canvas: CanvasItem, center: Vector2, radius: float,
		color: Color) -> void:
	var r := maxf(4.0, radius * 0.76)
	var stroke := clampf(radius * 0.28, 1.8, 2.6)
	var start_angle := deg_to_rad(40.0)
	var end_angle := deg_to_rad(312.0)
	var head := maxf(3.6, stroke * 1.95)
	var tip_angle := deg_to_rad(322.0)
	var radial := Vector2(cos(tip_angle), sin(tip_angle))
	var tangent := Vector2(-sin(tip_angle), cos(tip_angle))
	var head_center := center + radial * r
	var arrow := PackedVector2Array([
		head_center + tangent * (head * 0.70),
		head_center - tangent * (head * 0.45) + radial * (head * 0.68),
		head_center - tangent * (head * 0.45) - radial * (head * 0.68),
	])
	var shadow_offset := Vector2(1.0, 1.0)
	var shadow_color := Color(0.0, 0.0, 0.0, 0.45)
	var shadow_arrow := PackedVector2Array()
	for pt in arrow:
		shadow_arrow.append(pt + shadow_offset)
	canvas.draw_arc(center + shadow_offset, r, start_angle, end_angle, 24,
		shadow_color, stroke, true)
	canvas.draw_colored_polygon(shadow_arrow, shadow_color)
	canvas.draw_arc(center, r, start_angle, end_angle, 24, color, stroke, true)
	canvas.draw_colored_polygon(arrow, color)


static func _fatigue_bar_polygon(rect: Rect2, slant: float) -> PackedVector2Array:
	return PackedVector2Array([
		rect.position + Vector2(slant, 0.0),
		rect.position + Vector2(rect.size.x, 0.0),
		rect.position + Vector2(rect.size.x - slant, rect.size.y),
		rect.position + Vector2(0.0, rect.size.y),
	])


static func _draw_fatigue_bar(canvas: CanvasItem, rect: Rect2, percent: int) -> void:
	if rect.size.x <= 0.0 or rect.size.y <= 0.0:
		return
	var slant := clampf(rect.size.y * 0.8, 1.5, 4.0)
	var outer := _fatigue_bar_polygon(rect, slant)
	canvas.draw_colored_polygon(outer, Color(0.0, 0.0, 0.0, 0.92))
	var inset := 1.0
	var inner_rect := Rect2(rect.position + Vector2(inset, inset),
		rect.size - Vector2(inset * 2.0, inset * 2.0))
	var inner := _fatigue_bar_polygon(inner_rect, maxf(1.0, slant * 0.7))
	var ratio := clampf(float(percent) / 100.0, 0.0, 1.0)
	var fill := Rect2(rect.position, Vector2(rect.size.x * ratio, rect.size.y))
	var pieces := Geometry2D.intersect_polygons(inner, PackedVector2Array([
		fill.position,
		fill.position + Vector2(fill.size.x, 0.0),
		fill.position + fill.size,
		fill.position + Vector2(0.0, fill.size.y),
	]))
	var fill_color := C_WIN if percent >= 50 else C_LOSS
	for piece in pieces:
		canvas.draw_colored_polygon(piece, fill_color)
	var outline := outer.duplicate()
	outline.append(outer[0])
	canvas.draw_polyline(outline, Color(0.0, 0.0, 0.0, 1.0), 1.0)


static func _pending_suffix(entry: Dictionary) -> String:
	if bool(entry.get("pending_out", false)):
		return " -"
	if bool(entry.get("pending_in", false)):
		return " +"
	return ""


class GamePlanPitch extends Control:
	signal card_clicked(panel_index: int, entry_index: int)
	signal card_hovered(panel_index: int, entry_index: int)

	var panel_index := 0
	var team_color := Color(0.2, 0.4, 0.9)
	var kit: Dictionary = {}
	var _kit_key := ""
	var _kit_thumb: Texture2D = null
	var cards: Array = []
	var cursor := -1
	var held := -1
	var editing := false
	var strength := -1
	var strength_delta := 0
	var _hover_index := -1

	var SHIRT_POLY := PackedVector2Array([
		Vector2(80, 10), Vector2(58, 18), Vector2(26, 32), Vector2(8, 76),
		Vector2(50, 94), Vector2(66, 74), Vector2(66, 186), Vector2(174, 186),
		Vector2(174, 74), Vector2(190, 94), Vector2(232, 76), Vector2(214, 32),
		Vector2(182, 18), Vector2(160, 10), Vector2(150, 20), Vector2(135, 27),
		Vector2(120, 32), Vector2(105, 27), Vector2(92, 20),
	])
	var COLLAR_POLY := PackedVector2Array([
		Vector2(80, 10), Vector2(92, 20), Vector2(105, 27), Vector2(120, 32),
		Vector2(135, 27), Vector2(150, 20), Vector2(160, 10),
	])

	func _exit_tree() -> void:
		KitThumbnail3D.cancel(self)

	func set_kit(value: Dictionary) -> void:
		var next_kit := value.duplicate(true) if value is Dictionary else {}
		var next_key := KitTexture.key_for(next_kit) if not next_kit.is_empty() else ""
		if next_key == _kit_key and (_kit_thumb != null or next_key.is_empty()):
			kit = next_kit
			return
		KitThumbnail3D.cancel(self)
		kit = next_kit
		_kit_key = next_key
		_kit_thumb = KitThumbnail3D.request(kit, _on_kit_thumb_ready, self) if not kit.is_empty() else null
		queue_redraw()

	func _on_kit_thumb_ready(tex: Texture2D, key: String) -> void:
		if tex == null or key != _kit_key:
			return
		_kit_thumb = tex
		queue_redraw()

	func set_cards(value: Array) -> void:
		cards = value
		queue_redraw()

	func set_markers(new_cursor: int, new_held: int, is_editing: bool) -> void:
		cursor = new_cursor
		held = new_held
		editing = is_editing
		queue_redraw()

	func set_strength(value: int, delta: int) -> void:
		strength = value
		strength_delta = delta
		queue_redraw()

	func _draw() -> void:
		var area := get_size()
		if area.x <= 0.0 or area.y <= 0.0:
			return
		_draw_pitch_surface(area)

		for card in cards:
			var entry: Dictionary = card["entry"]
			var rect: Rect2 = card["rect"]
			var photo: Rect2 = card["photo"]
			var name_rect: Rect2 = card["name"]
			var role_rect: Rect2 = card["role"]
			var bar_rect: Rect2 = card["bar"]
			var focused := editing and int(card["entry_index"]) == cursor
			var anchored := editing and int(card["entry_index"]) == held
			if focused:
				draw_rect(rect.grow(maxf(2.0, rect.size.x * 0.04)), C_FOCUS_FILL, true)
			var texture: Texture2D = card.get("photo_texture", null)
			if texture != null:
				GpfGamePlan._draw_texture_contain(self, texture, photo)
			elif _kit_thumb != null:
				_draw_kit_thumb(photo)
			elif not kit.is_empty():
				_draw_kit_2d(photo)
			else:
				_draw_silhouette(photo)
			draw_rect(role_rect, Color(0.031, 0.078, 0.059, 0.72), true)

			var role := str(card.get("display_role", entry.get("role", "")))
			var rating := int(entry.get("rating", -1))
			var role_size := maxi(11, int(photo.size.y * 0.32))
			var rating_size := maxi(16, int(photo.size.y * 0.46))
			var role_color := BenchCard._pos_color(role)
			var rating_color := C_FOCUS_INK
			draw_string(UiTheme.inter(500), Vector2(role_rect.position.x + 2.0,
				role_rect.position.y + role_rect.size.y * 0.76), UiText.pos(role),
				HORIZONTAL_ALIGNMENT_LEFT, role_rect.size.x * 0.62, role_size, role_color)
			if rating >= 0:
				draw_string(UiTheme.barlow(700), Vector2(role_rect.position.x + role_rect.size.x * 0.60,
					role_rect.position.y + role_rect.size.y * 0.80), str(rating),
					HORIZONTAL_ALIGNMENT_RIGHT, role_rect.size.x * 0.38, rating_size, rating_color)

			var name := UiText.ltr_isolate(_short_name(str(entry.get("name", "")))
				+ GpfGamePlan._pending_suffix(entry))
			var name_size := maxi(14, int(photo.size.y * 0.40))
			var name_color := C_MARK if focused else C_FOCUS_INK
			draw_string(UiTheme.barlow(700), Vector2(name_rect.position.x + 1.0,
				name_rect.position.y + name_rect.size.y * 0.82 + 1.0), name,
				HORIZONTAL_ALIGNMENT_CENTER, name_rect.size.x - 2.0, name_size,
				Color(0, 0, 0, 0.65))
			draw_string(UiTheme.barlow(700), Vector2(name_rect.position.x,
				name_rect.position.y + name_rect.size.y * 0.82), name,
				HORIZONTAL_ALIGNMENT_CENTER, name_rect.size.x, name_size, name_color)

			var fatigue := clampi(int(entry.get("fatigue", 100)), 0, 100)
			GpfGamePlan._draw_fatigue_bar(self, bar_rect, fatigue)

			if not bool(entry.get("available", true)):
				draw_rect(rect.grow(1.0), Color(0.88, 0.25, 0.22, 0.90), false, 1.5)
			if anchored:
				var icon_radius := clampf(rect.size.x * 0.105, 6.5, 9.0)
				GpfGamePlan._draw_refresh_icon(self,
					Vector2(rect.end.x - icon_radius - 2.0,
						rect.position.y + icon_radius + 2.0), icon_radius, C_RAIL)

		if strength >= 0:
			_draw_strength_badge(area)

	func _draw_pitch_surface(area: Vector2) -> void:
		var top_y := area.y * 0.02
		var bottom_y := area.y * 0.98
		var top_left := Vector2(area.x * 0.13, top_y)
		var top_right := Vector2(area.x * 0.87, top_y)
		var bottom_left := Vector2(area.x * 0.02, bottom_y)
		var bottom_right := Vector2(area.x * 0.98, bottom_y)
		var surface := PackedVector2Array([top_left, top_right, bottom_right, bottom_left])
		var shadow := PackedVector2Array()
		for point in surface:
			shadow.append(point + Vector2(0.0, area.y * 0.024))
		draw_colored_polygon(shadow, Color(0.0, 0.0, 0.0, 0.35))
		draw_colored_polygon(surface, C_PITCH)

		# Mowing bands: 8 keeps the halfway line on a stripe edge.
		var bands := 8
		for band in bands:
			if band % 2 != 0:
				continue
			var v0 := float(band) / float(bands)
			var v1 := float(band + 1) / float(bands)
			draw_colored_polygon(PackedVector2Array([
				_pitch_point(area, 0.0, v0),
				_pitch_point(area, 1.0, v0),
				_pitch_point(area, 1.0, v1),
				_pitch_point(area, 0.0, v1),
			]), C_PITCH_HI)

		var line_width := maxf(2.0, area.x * 0.0026)
		var line_color := C_PITCH_LINE
		draw_polyline(_closed(surface), Color(0.0, 0.0, 0.0, 0.30), line_width + 0.5)
		draw_polyline(_closed(surface), line_color, line_width)
		draw_line(_pitch_point(area, 0.0, 0.5), _pitch_point(area, 1.0, 0.5),
			line_color, line_width)
		var center := _pitch_point(area, 0.5, 0.5)
		_draw_ellipse(center, area.x * 0.11, area.y * 0.075, line_color, line_width)
		draw_circle(center, maxf(1.6, line_width), line_color)
		_draw_penalty_area(area, true, line_color, line_width)
		_draw_penalty_area(area, false, line_color, line_width)

	func _pitch_point(area: Vector2, u: float, v: float) -> Vector2:
		var left_x := lerpf(area.x * 0.13, area.x * 0.02, v)
		var right_x := lerpf(area.x * 0.87, area.x * 0.98, v)
		return Vector2(lerpf(left_x, right_x, u),
			lerpf(area.y * 0.02, area.y * 0.98, v))

	func _draw_penalty_area(area: Vector2, top: bool, color: Color,
			width: float) -> void:
		var goal_v := 0.0 if top else 1.0
		var far_v := 0.1875 if top else 0.8125
		# Three sides only: the goal-line edge is already the pitch outline, and
		# drawing it again made that horizontal line read thicker.
		draw_polyline(PackedVector2Array([
			_pitch_point(area, 0.75, goal_v),
			_pitch_point(area, 0.75, far_v),
			_pitch_point(area, 0.25, far_v),
			_pitch_point(area, 0.25, goal_v),
		]), color, width)
		var goal_far_v := 0.0729 if top else 0.9271
		draw_polyline(PackedVector2Array([
			_pitch_point(area, 0.60, goal_v),
			_pitch_point(area, 0.60, goal_far_v),
			_pitch_point(area, 0.40, goal_far_v),
			_pitch_point(area, 0.40, goal_v),
		]), color, width)
		draw_circle(_pitch_point(area, 0.5, 0.125 if top else 0.875),
			maxf(1.4, width * 0.8), color)

	static func _cubic_bezier(p0: Vector2, p1: Vector2, p2: Vector2, p3: Vector2,
			t: float) -> Vector2:
		var u := 1.0 - t
		return u * u * u * p0 + 3.0 * u * u * t * p1 \
			+ 3.0 * u * t * t * p2 + t * t * t * p3

	static func _shield_polygon(rect: Rect2) -> PackedVector2Array:
		var p := rect.position
		var w := rect.size.x
		var h := rect.size.y
		var pts := PackedVector2Array()
		# Gentle arched crest top (left shoulder -> slight crown -> right shoulder).
		var top_l := p + Vector2(w * 0.08, h * 0.08)
		var top_r := p + Vector2(w * 0.92, h * 0.08)
		var top_c1 := p + Vector2(w * 0.34, h * 0.01)
		var top_c2 := p + Vector2(w * 0.66, h * 0.01)
		for i in range(0, 11):
			pts.append(_cubic_bezier(top_l, top_c1, top_c2, top_r, float(i) / 10.0))
		# Softly rounded top-right shoulder -> upper-right side.
		var r_side_top := p + Vector2(w * 0.96, h * 0.14)
		var r_side_mid := p + Vector2(w * 0.95, h * 0.44)
		pts.append(_cubic_bezier(top_r, p + Vector2(w * 0.955, h * 0.09),
			p + Vector2(w * 0.96, h * 0.11), r_side_top, 0.5))
		pts.append(r_side_top)
		pts.append(r_side_mid)
		# Right sweeping heraldic curve down to bottom tip.
		var tip := p + Vector2(w * 0.50, h * 0.97)
		var r_c1 := p + Vector2(w * 0.93, h * 0.70)
		var r_c2 := p + Vector2(w * 0.72, h * 0.87)
		for i in range(1, 13):
			pts.append(_cubic_bezier(r_side_mid, r_c1, r_c2, tip, float(i) / 12.0))
		# Left sweeping heraldic curve back up to upper-left side.
		var l_side_mid := p + Vector2(w * 0.05, h * 0.44)
		var l_side_top := p + Vector2(w * 0.04, h * 0.14)
		var l_c1 := p + Vector2(w * 0.28, h * 0.87)
		var l_c2 := p + Vector2(w * 0.07, h * 0.70)
		for i in range(1, 13):
			pts.append(_cubic_bezier(tip, l_c1, l_c2, l_side_mid, float(i) / 12.0))
		pts.append(l_side_top)
		pts.append(_cubic_bezier(l_side_top, p + Vector2(w * 0.04, h * 0.11),
			p + Vector2(w * 0.045, h * 0.09), top_l, 0.5))
		return pts

	func _draw_strength_badge(area: Vector2) -> void:
		var h := clampf(area.y * 0.135, 58.0, 78.0)
		var w := h * 0.84
		var right_pad := clampf(area.x * 0.012, 4.0, 10.0)
		var rect := Rect2(Vector2(area.x - w - right_pad, 10.0), Vector2(w, h))
		var shield := _shield_polygon(rect)
		var shadow := PackedVector2Array()
		for point in shield:
			shadow.append(point + Vector2(0.0, 3.0))
		draw_colored_polygon(shadow, Color(0.016, 0.035, 0.078, 0.42))
		draw_colored_polygon(shield, C_TILE)

		# Clipped navy header band for the OVR label + signature rail accent.
		var header_y := rect.position.y + h * 0.29
		var header_clip := PackedVector2Array([
			rect.position,
			rect.position + Vector2(w, 0.0),
			Vector2(rect.end.x, header_y),
			Vector2(rect.position.x, header_y),
		])
		for piece in Geometry2D.intersect_polygons(shield, header_clip):
			draw_colored_polygon(piece, C_FOCUS_FILL)
		var accent_h := maxf(1.5, h * 0.026)
		var accent_clip := PackedVector2Array([
			Vector2(rect.position.x, header_y),
			Vector2(rect.end.x, header_y),
			Vector2(rect.end.x, header_y + accent_h),
			Vector2(rect.position.x, header_y + accent_h),
		])
		for piece in Geometry2D.intersect_polygons(shield, accent_clip):
			draw_colored_polygon(piece, C_RAIL)

		var closed_shield := _closed(shield)
		var border_w := clampf(h * 0.032, 1.8, 2.4)
		draw_polyline(closed_shield, C_FOCUS_FILL, border_w, true)
		draw_polyline(_closed(_shield_polygon(rect.grow(0.8))),
			Color(1.0, 1.0, 1.0, 0.22), 1.0, true)

		var ovr_size := maxi(11, int(round(h * 0.175)))
		draw_string(UiTheme.barlow(700), Vector2(rect.position.x, rect.position.y + h * 0.245),
			UiText.t("plan.ovr"), HORIZONTAL_ALIGNMENT_CENTER, w, ovr_size, C_FOCUS_INK)

		var delta_text := ""
		if strength_delta > 0:
			delta_text = "+%d" % strength_delta
		elif strength_delta < 0:
			delta_text = "%d" % strength_delta
		if delta_text.is_empty():
			draw_string(UiTheme.barlow(800), Vector2(rect.position.x, rect.position.y + h * 0.72),
				str(strength), HORIZONTAL_ALIGNMENT_CENTER, w,
				maxi(22, int(round(h * 0.43))), C_INK)
		else:
			draw_string(UiTheme.barlow(800), Vector2(rect.position.x, rect.position.y + h * 0.64),
				str(strength), HORIZONTAL_ALIGNMENT_CENTER, w,
				maxi(20, int(round(h * 0.36))), C_INK)
			draw_string(UiTheme.barlow(700), Vector2(rect.position.x, rect.position.y + h * 0.85),
				delta_text, HORIZONTAL_ALIGNMENT_CENTER, w,
				maxi(11, int(round(h * 0.19))),
				C_WIN if strength_delta > 0 else C_LOSS)

	func _draw_ellipse(center: Vector2, rx: float, ry: float, color: Color, width: float) -> void:
		var points := PackedVector2Array()
		for index in 33:
			var angle := TAU * float(index) / 32.0
			points.append(center + Vector2(cos(angle) * rx, sin(angle) * ry))
		draw_polyline(points, color, width)

	func _closed(points: PackedVector2Array) -> PackedVector2Array:
		var result := PackedVector2Array()
		for point in points:
			result.append(point)
		if not points.is_empty():
			result.append(points[0])
		return result

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			var motion := event as InputEventMouseMotion
			var hovered := -1
			for card in cards:
				if (card["rect"] as Rect2).has_point(motion.position):
					hovered = int(card["entry_index"])
					break
			if hovered != _hover_index:
				_hover_index = hovered
				if hovered >= 0:
					card_hovered.emit(panel_index, hovered)
			return
		if not (event is InputEventMouseButton):
			return
		var mouse := event as InputEventMouseButton
		if mouse.button_index != MOUSE_BUTTON_LEFT or not mouse.pressed:
			return
		for card in cards:
			if (card["rect"] as Rect2).has_point(mouse.position):
				card_clicked.emit(panel_index, int(card["entry_index"]))
				accept_event()
				return

	func _notification(what: int) -> void:
		if what == NOTIFICATION_MOUSE_EXIT:
			_hover_index = -1

	func _draw_silhouette(photo: Rect2) -> void:
		UiAssets.draw_player_placeholder(self, photo, C_INK)

	func _draw_kit_thumb(photo: Rect2) -> void:
		if _kit_thumb == null or photo.size.x <= 2.0 or photo.size.y <= 2.0:
			return
		var side := minf(photo.size.x, photo.size.y)
		var fit := Rect2(
			Vector2(photo.position.x + (photo.size.x - side) * 0.5,
				photo.end.y - side),
			Vector2(side, side))
		draw_texture_rect(_kit_thumb, fit, false)

	func _draw_kit_2d(photo: Rect2) -> void:
		if photo.size.x <= 2.0 or photo.size.y <= 2.0:
			return
		var shirt_color := _parse_kit_color(kit.get("shirt"), team_color)
		var shorts_color := _parse_kit_color(kit.get("shorts"), shirt_color)
		var pattern := str(kit.get("pattern", "plain"))
		var pattern_color := _parse_kit_color(kit.get("pattern_color"), shirt_color)
		var scale := minf(photo.size.x / 240.0, photo.size.y / 196.0)
		var draw_size := Vector2(240.0, 196.0) * scale
		var origin := Vector2(photo.position.x + (photo.size.x - draw_size.x) * 0.5,
			photo.end.y - draw_size.y)
		draw_set_transform(origin, 0.0, Vector2(scale, scale))
		draw_colored_polygon(SHIRT_POLY, shirt_color)
		for part in _kit_pattern_parts(pattern):
			for polygon in Geometry2D.intersect_polygons(SHIRT_POLY, part):
				draw_colored_polygon(polygon, pattern_color)
		var outline := SHIRT_POLY.duplicate()
		outline.append(SHIRT_POLY[0])
		draw_polyline(outline, UiTokens.KIT_ART_EDGE, 1.4, true)
		draw_polyline(COLLAR_POLY, shorts_color, 7.0, true)
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)

	static func _kit_pattern_parts(pattern: String) -> Array:
		var parts: Array = []
		match pattern:
			"stripes":
				for index in 8:
					var x := -44.0 + float(index) * 44.0
					parts.append(PackedVector2Array([
						Vector2(x, 0.0), Vector2(x + 22.0, 0.0),
						Vector2(x + 22.0, 196.0), Vector2(x, 196.0),
					]))
			"halves":
				parts.append(PackedVector2Array([
					Vector2(0.0, 0.0), Vector2(120.0, 0.0),
					Vector2(120.0, 196.0), Vector2(0.0, 196.0),
				]))
			"hoops":
				for index in 6:
					var y := float(index) * 34.0
					parts.append(PackedVector2Array([
						Vector2(0.0, y), Vector2(240.0, y),
						Vector2(240.0, y + 17.0), Vector2(0.0, y + 17.0),
					]))
			"sash":
				parts.append(PackedVector2Array([
					Vector2(-36.0, 142.0), Vector2(82.0, 72.0),
					Vector2(284.0, 72.0), Vector2(-36.0, 210.0),
				]))
		return parts

	static func _parse_kit_color(value, fallback: Color) -> Color:
		if value is Color:
			return value
		var text := str(value).strip_edges()
		if text.is_empty():
			return fallback
		if not text.begins_with("#"):
			text = "#" + text
		return Color.from_string(text, fallback)

	func _fatigue_color(percent: int) -> Color:
		if percent >= 90:
			return Color(0.35, 0.78, 1.0)
		if percent >= 70:
			return Color(0.31, 0.86, 0.35)
		if percent >= 50:
			return Color(0.92, 0.86, 0.24)
		if percent >= 30:
			return Color(0.94, 0.59, 0.18)
		return Color(0.88, 0.24, 0.22)

	func _rating_suffix(entry: Dictionary) -> String:
		var rating := int(entry.get("rating", -1))
		return "" if rating < 0 else " %d" % rating

	func _short_name(value: String) -> String:
		return value if value.length() <= 13 else value.substr(0, 12) + "."


class GamePlanHeader extends Control:
	var entry: Dictionary = {}
	var compare: Dictionary = {}
	var team_color := Color(0.2, 0.4, 0.9)

	func set_players(primary: Dictionary, secondary: Dictionary, color: Color) -> void:
		entry = primary
		compare = secondary
		team_color = color
		queue_redraw()

	func _draw() -> void:
		var area := get_size()
		if area.x <= 2.0 or area.y <= 2.0 or entry.is_empty():
			return
		var comparing := not compare.is_empty() \
			and int(compare.get("id", -1)) != int(entry.get("id", -2))
		if comparing:
			var radar_w := clampf(area.x * 0.15, 84.0, 120.0)
			var side_w := (area.x - radar_w - 24.0) * 0.5
			_draw_block(Rect2(Vector2.ZERO, Vector2(side_w, area.y)), entry, false)
			var radar_rect := Rect2(Vector2(side_w + 12.0, area.y * 0.06),
				Vector2(radar_w, area.y * 0.88))
			_draw_radar(radar_rect, radar_values(entry), radar_values(compare))
			_draw_block(Rect2(Vector2(area.x - side_w, 0.0), Vector2(side_w, area.y)),
				compare, true)
		else:
			var radar_w := clampf(area.x * 0.16, 96.0, 150.0)
			_draw_block(Rect2(Vector2.ZERO, Vector2(area.x - radar_w - 12.0, area.y)),
				entry, false)
			var radar_rect := Rect2(Vector2(area.x - radar_w, area.y * 0.06),
				Vector2(radar_w, area.y * 0.88))
			_draw_radar(radar_rect, radar_values(entry), [])

	func _draw_block(rect: Rect2, data: Dictionary, mirrored: bool) -> void:
		if data.is_empty():
			return
		var pad := maxf(8.0, rect.size.y * 0.08)
		var photo_w := clampf(rect.size.x * 0.18, 64.0, 96.0)
		var photo_h := clampf(rect.size.y * 0.68, 76.0, 118.0)
		var bar_h := maxf(8.0, rect.size.y * 0.055)
		var content_h := photo_h + 4.0 + bar_h
		var content_top := rect.position.y + maxf(pad * 0.5, (rect.size.y - content_h) * 0.5)
		var photo_x := rect.end.x - pad - photo_w if mirrored else rect.position.x + pad
		var photo_rect := Rect2(Vector2(photo_x, content_top),
			Vector2(photo_w, photo_h))
		var texture: Texture2D = UiAssets.player_face(int(data.get("tm_id", 0)))
		if texture != null:
			GpfGamePlan._draw_texture_contain(self, texture, photo_rect)
		else:
			_draw_silhouette(photo_rect)
		var bar := Rect2(Vector2(photo_rect.position.x, photo_rect.end.y + 4.0),
			Vector2(photo_w, bar_h))
		var fatigue := clampi(int(data.get("fatigue", 100)), 0, 100)
		GpfGamePlan._draw_fatigue_bar(self, bar, fatigue)

		var text_x := rect.position.x + pad if mirrored else photo_rect.end.x + pad
		var text_w := (photo_rect.position.x - pad - text_x) if mirrored \
			else (rect.end.x - pad - text_x)
		var name := GpfGamePlan._full_player_name(data).to_upper()
		var name_size := maxi(18, int(rect.size.y * 0.22))
		var rating := int(data.get("rating", -1))
		var rating_text := "—" if rating < 0 else str(rating)
		var rating_size := maxi(24, int(rect.size.y * 0.30))
		var align := HORIZONTAL_ALIGNMENT_RIGHT if mirrored else HORIZONTAL_ALIGNMENT_LEFT
		draw_string(UiTheme.barlow(700), Vector2(text_x, content_top + photo_h * 0.36),
			UiText.ltr_isolate(name), align, text_w, name_size, C_FOCUS_INK)
		draw_string(UiTheme.barlow(700), Vector2(text_x, content_top + photo_h * 0.74),
			rating_text, align, text_w, rating_size, C_FOCUS_INK)
		draw_string(UiTheme.inter(500), Vector2(text_x, content_top + photo_h * 0.96),
			UiText.pos(str(data.get("role", ""))), align, text_w,
			maxi(12, int(rect.size.y * 0.14)), C_FOCUS_INK2)

	static func radar_values(data: Dictionary) -> Array:
		var axes := [
			["physical_velocity", "physical_acceleration"],
			["technical_shot", "physical_shotpower", "technical_volley"],
			["technical_shortpass", "technical_highpass", "mental_vision"],
			["technical_ballcontrol", "technical_dribble", "physical_agility"],
			["technical_standingtackle", "technical_slidingtackle", "mental_defensivepositioning"],
			["physical_stamina", "mental_resilience", "physical_reaction"],
		]
		var stats: Dictionary = data.get("stats", {})
		var values: Array = []
		for keys in axes:
			var total := 0.0
			var count := 0
			for key in keys:
				if stats.has(key):
					total += float(stats[key])
					count += 1
			values.append(total / float(count) if count > 0 else 0.0)
		return values

	func _draw_radar(rect: Rect2, values: Array, secondary_values: Array) -> void:
		var center := rect.get_center()
		var radius := minf(rect.size.x, rect.size.y) * 0.38
		var grid_color := Color(C_FOCUS_INK, 0.28)
		for ring in 3:
			var points := PackedVector2Array()
			var scale := float(ring + 1) / 3.0
			for index in RADAR_AXES.size():
				var angle := -PI * 0.5 + TAU * float(index) / float(RADAR_AXES.size())
				points.append(center + Vector2(cos(angle), sin(angle)) * radius * scale)
			points.append(points[0])
			draw_polyline(points, grid_color if ring == 2 else Color(C_FOCUS_INK, 0.14), 1.0)
		for index in RADAR_AXES.size():
			var angle := -PI * 0.5 + TAU * float(index) / float(RADAR_AXES.size())
			draw_line(center, center + Vector2(cos(angle), sin(angle)) * radius,
				Color(C_FOCUS_INK, 0.14), 1.0)
		_draw_radar_polygon(center, radius, values, Color(C_FOCUS_INK, 0.10), C_RAIL, false)
		if not secondary_values.is_empty():
			_draw_radar_polygon(center, radius, secondary_values,
				Color(C_FOCUS_INK, 0.06), C_FOCUS_INK2, true)
		var label_size := maxi(10, int(radius * 0.24))
		for index in RADAR_AXES.size():
			var angle := -PI * 0.5 + TAU * float(index) / float(RADAR_AXES.size())
			var direction := Vector2(cos(angle), sin(angle))
			var label_pos := center + direction * (radius + 9.0)
			draw_string(UiTheme.inter(500), label_pos + Vector2(-30.0, label_size * 0.34),
				UiText.t(str(RADAR_AXES[index]["key"])), HORIZONTAL_ALIGNMENT_CENTER,
				60.0, label_size, C_FOCUS_INK2)

	func _draw_radar_polygon(center: Vector2, radius: float, values: Array,
			fill: Color, stroke: Color, dashed: bool) -> void:
		var polygon := PackedVector2Array()
		for index in RADAR_AXES.size():
			var angle := -PI * 0.5 + TAU * float(index) / float(RADAR_AXES.size())
			var value := clampf(float(values[index]), 0.0, 1.0)
			polygon.append(center + Vector2(cos(angle), sin(angle)) * radius * value)
		if polygon.size() < 3:
			return
		draw_colored_polygon(polygon, fill)
		var closed := PackedVector2Array()
		for point in polygon:
			closed.append(point)
		closed.append(polygon[0])
		if dashed:
			for index in range(0, closed.size() - 1):
				if index % 2 == 0:
					draw_line(closed[index], closed[index + 1], stroke, 1.4)
		else:
			draw_polyline(closed, stroke, 1.6)

	func _draw_silhouette(photo: Rect2) -> void:
		UiAssets.draw_player_placeholder(self, photo, C_INK2)

	func _fatigue_color(percent: int) -> Color:
		return C_WIN if percent >= 50 else C_LOSS


class GamePlanDetails extends Control:
	const PAGES := ["ATTRIBUTES", "STATUS", "STATISTICS", "FINANCE"]
	const PAGE_KEYS := [
		"plan.details.attributes",
		"plan.details.status",
		"plan.details.statistics",
		"plan.details.finance",
	]
	var entry: Dictionary = {}
	var team_color := Color(0.2, 0.4, 0.9)
	var page := 0

	func set_player(data: Dictionary, color: Color) -> void:
		entry = data
		team_color = color
		queue_redraw()

	func set_page(value: int) -> void:
		page = posmod(value, PAGES.size())
		queue_redraw()

	func _draw() -> void:
		var area := get_size()
		if area.x <= 2.0 or area.y <= 2.0 or entry.is_empty():
			return
		draw_rect(Rect2(Vector2(0, 6), area), C_SHADOW, true)
		draw_rect(Rect2(Vector2.ZERO, area), Color(C_TILE.r, C_TILE.g, C_TILE.b, 1.0), true)
		var pad := maxf(12.0, area.y * 0.035)
		var title_h := maxf(24.0, area.y * 0.040)
		draw_string(UiTheme.barlow(700), Vector2(pad, pad + title_h * 0.78),
			"%s  ·  %d/%d" % [UiText.t(PAGE_KEYS[page]), page + 1, PAGES.size()],
			HORIZONTAL_ALIGNMENT_LEFT, area.x - pad * 2.0,
			maxi(16, int(title_h * 0.78)), C_INK)
		var content_top := pad + title_h + 4.0
		var photo_w := clampf(area.x * 0.075, 58.0, 72.0)
		var photo_h := clampf(area.y * 0.20, 66.0, 82.0)
		var photo := Rect2(Vector2(pad, content_top), Vector2(photo_w, photo_h))
		var texture: Texture2D = UiAssets.player_face(int(entry.get("tm_id", 0)))
		if texture != null:
			GpfGamePlan._draw_texture_contain(self, texture, photo)
		else:
			_draw_silhouette(photo)
		var x := photo.end.x + pad
		var rating := int(entry.get("rating", -1))
		draw_string(UiTheme.barlow(700), Vector2(x, content_top + photo_h * 0.55),
			"—" if rating < 0 else str(rating), HORIZONTAL_ALIGNMENT_LEFT,
			area.x - x - pad, maxi(20, int(photo_h * 0.45)), C_INK)
		draw_string(UiTheme.inter(500), Vector2(x, content_top + photo_h * 0.78),
			UiText.pos(str(entry.get("role", ""))), HORIZONTAL_ALIGNMENT_LEFT,
			area.x - x - pad, maxi(10, int(photo_h * 0.20)), C_INK2)
		draw_string(UiTheme.barlow(700), Vector2(x + photo_w * 0.55, content_top + photo_h * 0.55),
			UiText.ltr_isolate(str(entry.get("name", "")).to_upper()), HORIZONTAL_ALIGNMENT_LEFT,
			area.x - x - photo_w * 0.55 - pad, maxi(18, int(photo_h * 0.30)), C_INK)

		var content_y := photo.end.y + pad
		match page:
			0:
				_draw_attributes(area, pad, content_y)
			1:
				_draw_status(area, pad, content_y)
			2:
				_draw_statistics(area, pad, content_y)
			_:
				_draw_finance(area, pad, content_y)
		var dots_w := PAGES.size() * 14.0
		var dots_x := area.x * 0.5 - dots_w * 0.5
		for dot in PAGES.size():
			var dot_rect := Rect2(Vector2(dots_x + dot * 14.0, area.y - 14.0),
				Vector2(8, 8))
			draw_rect(dot_rect, C_INK if dot == page else Color(C_INK, 0.20), true)

	func _draw_attributes(area: Vector2, pad: float, top: float) -> void:
		var stats: Dictionary = entry.get("stats", {})
		var columns := [
			[
				{"label_key": "plan.attr_group.physical", "keys": ["physical_balance", "physical_reaction",
					"physical_acceleration", "physical_velocity", "physical_stamina",
					"physical_agility", "physical_shotpower"]},
				{"label_key": "plan.attr_group.mental", "keys": ["mental_calmness", "mental_workrate",
					"mental_resilience", "mental_defensivepositioning",
					"mental_offensivepositioning", "mental_vision"]},
			],
			[
				{"label_key": "plan.attr_group.technical", "keys": ["technical_standingtackle",
					"technical_slidingtackle", "technical_ballcontrol", "technical_dribble",
					"technical_shortpass", "technical_highpass", "technical_header",
					"technical_shot", "technical_volley"]},
			],
		]
		var col_w := (area.x - pad * 2.0) * 0.5
		var row_h := maxf(12.0, (area.y - top - pad) / 18.0)
		for column in columns.size():
			var y := top
			for group in columns[column]:
				var label := UiText.t(str(group["label_key"]))
				draw_string(UiTheme.inter(500), Vector2(pad + col_w * column, y + row_h * 0.8),
					label, HORIZONTAL_ALIGNMENT_LEFT, col_w - 18.0,
					maxi(9, int(row_h * 0.55)), C_INK2)
				draw_line(Vector2(pad + col_w * column, y + row_h * 0.95),
					Vector2(pad + col_w * (column + 1) - 18.0, y + row_h * 0.95),
					Color(C_INK2, 0.18), 1.0)
				y += row_h * 1.2
				for key in group["keys"]:
					var value := _stat_value(stats.get(str(key), 0.0))
					draw_rect(Rect2(Vector2(pad + col_w * column, y + 1.0),
						Vector2(34.0, row_h * 0.86)), C_TILE_ALT, true)
					draw_string(UiTheme.barlow(700), Vector2(pad + col_w * column, y + row_h * 0.72),
						str(value) if value >= 0 else "—", HORIZONTAL_ALIGNMENT_CENTER, 34.0,
						maxi(8, int(row_h * 0.55)), C_INK)
					draw_string(UiTheme.inter(500), Vector2(pad + col_w * column + 42.0, y + row_h * 0.72),
						GpfGamePlan._stat_label(str(key)), HORIZONTAL_ALIGNMENT_LEFT,
						col_w - 60.0, maxi(8, int(row_h * 0.50)), C_INK2)
					y += row_h
				y += row_h * 0.4

	func _draw_status(area: Vector2, pad: float, top: float) -> void:
		var rows: Array = []
		if entry.get("injury") != null:
			var injury: Dictionary = entry.get("injury", {})
			rows.append([UiText.t("plan.status.injury"), str(injury.get("type", "—"))])
			rows.append([UiText.t("plan.status.return"), str(injury.get("until", "—"))])
		elif entry.get("suspension") != null:
			var suspension: Dictionary = entry.get("suspension", {})
			rows.append([UiText.t("plan.status.suspension"),
				UiText.plural("plan.status.matches", int(suspension.get("matches", 0)))])
		else:
			rows.append([UiText.t("plan.status.label"), UiText.t("plan.status.ready_to_play")])
		rows.append([UiText.t("plan.status.condition"), "%d%%" % int(entry.get("fatigue", 100))])
		rows.append([UiText.t("plan.status.morale"), "%d%%" % int(entry.get("morale", 100))])
		rows.append([UiText.t("plan.status.squad_role"), str(entry.get("squad_role", ""))])
		_draw_rows(area, pad, top, rows)

	func _draw_statistics(area: Vector2, pad: float, top: float) -> void:
		var season: Dictionary = entry.get("season_stats", {})
		_draw_rows(area, pad, top, [
			[UiText.t("plan.stats.apps"), str(int(season.get("apps", 0)))],
			[UiText.t("plan.stats.starts"), str(int(season.get("starts", 0)))],
			[UiText.t("plan.stats.minutes"), str(int(season.get("minutes", 0)))],
			[UiText.t("plan.stats.goals"), str(int(season.get("goals", 0)))],
			[UiText.t("plan.stats.assists"), str(int(season.get("assists", 0)))],
			[UiText.t("plan.stats.yellow"), str(int(season.get("yellow", 0)))],
			[UiText.t("plan.stats.red"), str(int(season.get("red", 0)))],
		])

	func _draw_finance(area: Vector2, pad: float, top: float) -> void:
		var contract: Dictionary = entry.get("contract", {})
		var value := int(entry.get("market_value", 0))
		_draw_rows(area, pad, top, [
			[UiText.t("plan.finance.market_value"), UiText.format_money(value) if value > 0 else "—"],
			[UiText.t("plan.finance.wage"), UiText.format_money(int(contract.get("weekly_wage", 0)), true)],
			[UiText.t("plan.finance.release_clause"), UiText.format_money(int(contract.get("release_clause", 0)))],
			[UiText.t("plan.finance.contract"), UiText.format_years(int(contract.get("years", 1)))],
		])

	func _draw_rows(area: Vector2, pad: float, top: float, rows: Array) -> void:
		var row_h := maxf(20.0, (area.y - top - pad) / 10.0)
		var width := area.x - pad * 2.0
		var y := top
		for row in rows:
			draw_string(UiTheme.inter(500), Vector2(pad, y + row_h * 0.72), str(row[0]),
				HORIZONTAL_ALIGNMENT_LEFT, width * 0.55,
				maxi(10, int(row_h * 0.50)), C_INK2)
			draw_string(UiTheme.barlow(700), Vector2(pad + width * 0.55, y + row_h * 0.72),
				str(row[1]), HORIZONTAL_ALIGNMENT_RIGHT, width * 0.45,
				maxi(11, int(row_h * 0.55)), C_INK)
			y += row_h

	# Career stats are 0..100 already; the game's are 0..1.
	static func _stat_value(value) -> int:
		var raw := float(value)
		return int(round(raw * 100.0)) if raw <= 1.0 else int(round(raw))

	static func _money(value: int) -> String:
		if value >= 1000000:
			return "€%.1fM" % (float(value) / 1000000.0)
		if value >= 1000:
			return "€%dK" % int(round(float(value) / 1000.0))
		return "€%d" % value

	func _draw_silhouette(photo: Rect2) -> void:
		UiAssets.draw_player_placeholder(self, photo, C_INK2)


class BenchCard extends Control:
	# No payload: the connection binds (team_id, entry_index), so a signal
	# argument would shift those bound values.
	signal activated()

	var entry: Dictionary = {}
	var entry_index := 0
	var focused := false
	var anchor := false
	var editable := true

	func setup(data: Dictionary, index: int, can_edit: bool) -> void:
		entry = data
		entry_index = index
		editable = can_edit
		mouse_filter = Control.MOUSE_FILTER_STOP if can_edit else Control.MOUSE_FILTER_IGNORE
		clip_contents = true
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		queue_redraw()

	func set_state(is_focused: bool, is_anchor: bool) -> void:
		focused = is_focused
		anchor = is_anchor
		queue_redraw()

	func _draw() -> void:
		var area := get_size()
		if area.x <= 2.0 or area.y <= 2.0:
			return
		var unavailable := bool(entry.get("left_pitch", false)) \
			or not bool(entry.get("selectable", true)) \
			or not bool(entry.get("available", true))
		var fill := Color(1.0, 1.0, 1.0, 0.32 if unavailable else 0.58)
		if focused and not unavailable:
			fill = C_FOCUS_FILL
		draw_rect(Rect2(Vector2.ZERO, area), fill, true)
		if anchor:
			GpfGamePlan._draw_refresh_icon(self, Vector2(area.x - 10.0, 11.0),
				6.0, C_RAIL)

		var ink := C_INK
		var ink2 := C_INK2
		var mark := C_MARK if focused and not unavailable else C_INK
		if focused and not unavailable:
			ink = C_FOCUS_INK
			ink2 = C_FOCUS_INK2
		if unavailable:
			ink = Color(ink, 0.45)
			ink2 = Color(ink2, 0.45)
			mark = Color(mark, 0.45)

		var pad_l := clampf(area.x * 0.045, 8.0, 14.0)
		var pad_r := clampf(area.x * 0.035, 6.0, 11.0)
		var pad_t := clampf(area.y * 0.07, 5.0, 9.0)
		var pad_b := clampf(area.y * 0.05, 4.0, 7.0)
		var top_h := clampf(area.y * 0.62, 44.0, 68.0)
		var baseline := pad_t + top_h - 5.0

		var role := str(entry.get("role", ""))
		draw_circle(Vector2(pad_l + 5.0, baseline - 4.0), 5.0, _pos_color(role))
		draw_string(UiTheme.inter(500), Vector2(pad_l + 15.0, baseline), UiText.pos(role),
			HORIZONTAL_ALIGNMENT_LEFT, area.x * 0.38,
			maxi(11, int(area.y * 0.14)), ink2)

		var rating := int(entry.get("rating", -1))
		draw_string(UiTheme.barlow(700), Vector2(area.x - pad_r - 48.0, baseline),
			"—" if rating < 0 else str(rating), HORIZONTAL_ALIGNMENT_RIGHT,
			48.0, maxi(17, int(area.y * 0.28)), mark)

		var photo_top := pad_t + maxf(2.0, area.y * 0.025)
		var photo_h := maxf(28.0, top_h - (photo_top - pad_t))
		var photo_w := minf(area.x * 0.46, photo_h * 0.95)
		var photo := Rect2(Vector2(area.x * 0.5 - photo_w * 0.5, photo_top),
			Vector2(photo_w, photo_h))
		var texture: Texture2D = UiAssets.player_face(int(entry.get("tm_id", 0)))
		if texture != null:
			GpfGamePlan._draw_texture_contain(self, texture, photo)
		else:
			_draw_silhouette(photo, ink2)

		var name_size := maxi(14, int(area.y * 0.21))
		var name_baseline := area.y - pad_b - 1.0
		var bar_y := minf(pad_t + top_h + 2.0,
			name_baseline - float(name_size) - 4.0)
		var bar_h := maxf(4.0, area.y * 0.035)
		var bar := Rect2(Vector2(pad_l, bar_y), Vector2(area.x - pad_l - pad_r, bar_h))
		var fatigue := clampi(int(entry.get("fatigue", 100)), 0, 100)
		GpfGamePlan._draw_fatigue_bar(self, bar, fatigue)

		draw_string(UiTheme.barlow(700), Vector2(pad_l, name_baseline),
			UiText.ltr_isolate(_short_name(str(entry.get("name", "")))
				+ GpfGamePlan._pending_suffix(entry)),
			HORIZONTAL_ALIGNMENT_CENTER, area.x - pad_l - pad_r, name_size, mark)
		if unavailable:
			# Already off in the match: keep the row for reference, dim it, and
			# leave it out of navigation/selection.
			draw_rect(Rect2(Vector2.ZERO, area), Color(0.05, 0.05, 0.05, 0.30), true)

	func _draw_silhouette(photo: Rect2, color: Color) -> void:
		UiAssets.draw_player_placeholder(self, photo, color)

	func _gui_input(event: InputEvent) -> void:
		if not editable:
			return
		if event is InputEventMouseButton:
			var mouse := event as InputEventMouseButton
			if mouse.button_index == MOUSE_BUTTON_LEFT and mouse.pressed:
				activated.emit()
				accept_event()

	static func _short_name(value: String) -> String:
		if value.length() <= 15:
			return value
		return value.substr(0, 14) + "."

	static func _short_role(role: String) -> String:
		return role if role.length() <= 3 else role.substr(0, 3)

	static func _pos_color(role: String) -> Color:
		match role:
			"GK":
				return Color(0.95, 0.55, 0.10, 1.0)
			"CB", "LB", "RB", "LWB", "RWB", "SW":
				return Color(0.95, 0.82, 0.16, 1.0)
			"DM", "CM", "LM", "RM", "AM":
				return Color(0.30, 0.78, 0.35, 1.0)
			"CF", "ST", "LW", "RW":
				return Color(0.22, 0.52, 0.95, 1.0)
			_:
				return C_INK2


class SchemeRail extends Control:
	var page := 0
	var page_count := 1

	func _draw() -> void:
		var area := get_size()
		if area.x <= 0.0 or area.y <= 1.0:
			return
		draw_rect(Rect2(Vector2.ZERO, Vector2(7.0, area.y)), Color(C_INK, 0.24), true)
		if page_count <= 1:
			return
		var thumb_h := area.y / float(page_count)
		var thumb_y := thumb_h * float(clampi(page, 0, page_count - 1))
		draw_rect(Rect2(Vector2(0, thumb_y), Vector2(7.0, thumb_h)),
			Color(C_INK, 0.78), true)


class SchemeCard extends Control:
	var index := 0
	var selected := false
	var focused := false
	var scheme_name := ""
	var entries: Array = []

	func setup(scheme_index: int, name_text: String,
			entries_override: Array = []) -> void:
		index = scheme_index
		scheme_name = name_text
		entries = entries_override if not entries_override.is_empty() \
			else TacticalSchemes.SCHEMES[scheme_index]["entries"]
		mouse_filter = Control.MOUSE_FILTER_STOP

	func _draw() -> void:
		var area := get_size()
		if area.x <= 2.0 or area.y <= 2.0:
			return
		var fill := C_TILE_ALT
		var ink := C_INK
		if focused:
			fill = C_FOCUS_FILL
			ink = C_FOCUS_INK
		draw_rect(Rect2(Vector2.ZERO, area), fill, true)
		draw_string(UiTheme.barlow(700), Vector2(8, area.y * 0.15), scheme_name,
			HORIZONTAL_ALIGNMENT_LEFT, area.x - 16.0, maxi(14, int(area.y * 0.16)),
			C_MARK if focused else ink)
		var pitch := Rect2(Vector2(8, area.y * 0.22), Vector2(area.x - 16.0, area.y * 0.66))
		var surface := PackedVector2Array([
			_pitch_point(pitch, 0.0, 0.0),
			_pitch_point(pitch, 1.0, 0.0),
			_pitch_point(pitch, 1.0, 1.0),
			_pitch_point(pitch, 0.0, 1.0),
		])
		draw_colored_polygon(surface, C_PITCH)
		var bands := 8
		for band in bands:
			if band % 2 != 0:
				continue
			var v0 := float(band) / float(bands)
			var v1 := float(band + 1) / float(bands)
			draw_colored_polygon(PackedVector2Array([
				_pitch_point(pitch, 0.0, v0),
				_pitch_point(pitch, 1.0, v0),
				_pitch_point(pitch, 1.0, v1),
				_pitch_point(pitch, 0.0, v1),
			]), C_PITCH_HI)
		var line := Color(1, 1, 1, 0.55)
		draw_polyline(_closed(surface), line, 1.0)
		draw_line(_pitch_point(pitch, 0.0, 0.5), _pitch_point(pitch, 1.0, 0.5), line, 0.8)
		var center := _pitch_point(pitch, 0.5, 0.5)
		var circle := PackedVector2Array()
		for i in 24:
			var angle := TAU * float(i) / 24.0
			circle.append(center + Vector2(cos(angle) * pitch.size.x * 0.11,
				sin(angle) * pitch.size.y * 0.06))
		draw_polyline(circle, line, 0.8)
		for top in [true, false]:
			var goal_v := 0.0 if top else 1.0
			var far_v := 0.16 if top else 0.84
			draw_polyline(PackedVector2Array([
				_pitch_point(pitch, 0.75, goal_v),
				_pitch_point(pitch, 0.75, far_v),
				_pitch_point(pitch, 0.25, far_v),
				_pitch_point(pitch, 0.25, goal_v),
			]), line, 0.8)
			var goal_far_v := 0.06 if top else 0.94
			draw_polyline(PackedVector2Array([
				_pitch_point(pitch, 0.60, goal_v),
				_pitch_point(pitch, 0.60, goal_far_v),
				_pitch_point(pitch, 0.40, goal_far_v),
				_pitch_point(pitch, 0.40, goal_v),
			]), line, 0.8)
		var entries: Array = self.entries
		for entry in entries:
			var pos: Vector2 = entry["position"]
			var role := str(entry["role"])
			var side := clampf(pos.y * 0.5 + 0.5, 0.06, 0.94)
			var depth := clampf(1.0 - (pos.x * 0.5 + 0.5), 0.10, 0.90)
			if role == "GK":
				depth = 0.92
			elif role in ["CB", "LB", "RB", "LWB", "RWB", "SW"]:
				depth = clampf(depth, 0.68, 0.80)
			var point := _pitch_point(pitch, side, depth)
			var dot := Color(1.0, 0.30, 0.43, 1.0) if role == "GK" \
				else Color(0.96, 0.97, 0.99, 1.0)
			var dot_r := clampf(pitch.size.x * 0.018, 2.4, 3.6)
			draw_circle(point + Vector2(0.0, 0.8), dot_r + 0.8, Color(0, 0, 0, 0.28))
			draw_circle(point, dot_r, dot)
		if selected:
			var check := Rect2(Vector2(8, area.y - 24.0), Vector2(18, 18))
			draw_rect(check, C_MARK, true)
			draw_line(check.position + Vector2(4, 9), check.position + Vector2(8, 13),
				C_INK, 2.0)
			draw_line(check.position + Vector2(8, 13), check.position + Vector2(14, 5),
				C_INK, 2.0)

	func _pitch_point(pitch: Rect2, u: float, v: float) -> Vector2:
		var left := lerpf(pitch.position.x + pitch.size.x * 0.08, pitch.position.x, v)
		var right := lerpf(pitch.end.x - pitch.size.x * 0.08, pitch.end.x, v)
		return Vector2(lerpf(left, right, u), lerpf(pitch.position.y, pitch.end.y, v))

	func _closed(points: PackedVector2Array) -> PackedVector2Array:
		var result := PackedVector2Array()
		for point in points:
			result.append(point)
		if not points.is_empty():
			result.append(points[0])
		return result

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton:
			var mouse := event as InputEventMouseButton
			if mouse.button_index == MOUSE_BUTTON_LEFT and mouse.pressed:
				accept_event()


class RoleTile extends Control:
	var index := 0
	var title := ""
	var player_name := "—"
	var focused := false
	var assigned := false

	func _draw() -> void:
		var area := get_size()
		if area.x <= 2.0 or area.y <= 2.0:
			return
		var fill := C_TILE
		var ink := C_INK
		var ink2 := C_INK2
		if focused:
			fill = C_FOCUS_FILL
			ink = C_MARK
			ink2 = C_FOCUS_INK2
		draw_rect(Rect2(Vector2.ZERO, area), fill, true)
		draw_rect(Rect2(Vector2.ZERO, area), Color(C_INK, 0.16), false, 1.0)
		var pad := maxf(6.0, area.y * 0.06)
		draw_string(UiTheme.barlow(800), Vector2(pad, pad + area.y * 0.16), UiText.upper(title),
			HORIZONTAL_ALIGNMENT_CENTER, area.x - pad * 2.0,
			maxi(15, int(area.y * 0.17)), ink)
		var glyph_center := Vector2(area.x * 0.5, area.y * 0.48)
		var glyph := minf(area.x, area.y) * 0.16
		_draw_glyph(glyph_center, glyph, ink2)
		draw_string(UiTheme.barlow(800), Vector2(pad, area.y - pad * 0.7),
			UiText.ltr_isolate(player_name.to_upper()),
			HORIZONTAL_ALIGNMENT_CENTER, area.x - pad * 2.0,
			maxi(15, int(area.y * 0.18)), ink)

	func _draw_glyph(center: Vector2, size: float, color: Color) -> void:
		match index:
			0:
				draw_rect(Rect2(center - Vector2(size * 0.5, size * 0.5),
					Vector2(size, size)), color, false, 2.0)
				draw_string(UiTheme.barlow(800), center + Vector2(-size * 0.5, size * 0.34),
					"C", HORIZONTAL_ALIGNMENT_CENTER, size,
					maxi(12, int(size * 1.1)), color)
			1, 2:
				draw_circle(center + Vector2(-size * 0.10, 0), size * 0.34, color)
				draw_line(center + Vector2(size * 0.12, size * 0.28),
					center + Vector2(size * 0.55, size * 0.55), color, 2.0)
			3:
				draw_circle(center, size * 0.55, color)
				draw_circle(center, size * 0.16, color)
				draw_line(center + Vector2(-size * 0.8, 0), center + Vector2(size * 0.8, 0),
					color, 1.0)
			4, 5:
				draw_line(center + Vector2(-size * 0.4, size * 0.55),
					center + Vector2(-size * 0.4, -size * 0.55), color, 2.0)
				draw_colored_polygon(PackedVector2Array([
					center + Vector2(-size * 0.4, -size * 0.55),
					center + Vector2(size * 0.45, -size * 0.35),
					center + Vector2(-size * 0.4, -size * 0.10),
				]), color)
			_:
				draw_circle(center, size * 0.35, color)


class ReadyOverlay extends Control:
	var crest: Texture2D = null
	var team_name := ""
	var ready_text := "READY!"
	var dim := true
	var watermark := false

	func _draw() -> void:
		var area := get_size()
		if area.x <= 2.0 or area.y <= 2.0:
			return
		if watermark:
			if crest != null:
				var watermark_size := clampf(minf(area.x, area.y) * 0.38, 160.0, 320.0)
				var watermark_rect := Rect2(
					Vector2(area.x * 0.5 - watermark_size * 0.5,
						area.y * 0.5 - watermark_size * 0.5),
					Vector2(watermark_size, watermark_size))
				GpfGamePlan._draw_texture_contain(self, crest, watermark_rect, false,
					Color(1, 1, 1, 0.24))
			return
		if dim:
			draw_rect(Rect2(Vector2.ZERO, area), Color(0.02, 0.05, 0.04, 0.45), true)
		var font := UiTheme.barlow(800)
		var crest_size := clampf(minf(area.x, area.y) * 0.30, 120.0, 220.0)
		var crest_rect := Rect2(
			Vector2(area.x * 0.5 - crest_size * 0.5, area.y * 0.42 - crest_size * 0.5),
			Vector2(crest_size, crest_size))
		if crest != null:
			GpfGamePlan._draw_texture_contain(self, crest, crest_rect, false)
		else:
			draw_circle(crest_rect.get_center(), crest_size * 0.42, Color(0.14, 0.22, 0.38, 0.9))
			draw_string(font, crest_rect.get_center() + Vector2(-crest_size * 0.22, crest_size * 0.08),
				team_name.substr(0, 3).to_upper(), HORIZONTAL_ALIGNMENT_LEFT,
				crest_size * 0.44, maxi(14, int(crest_size * 0.22)), Color(0.86, 0.90, 0.94))
		draw_string(font, Vector2(0, area.y * 0.70), ready_text, HORIZONTAL_ALIGNMENT_CENTER,
			area.x, maxi(28, int(area.y * 0.08)), C_TILE)


var mode := "prematch" # "prematch" | "match" | "demo"
var runtime = null
var network_mode := false
var local_two_player := false
# Career mode: the FORMATIONS drawer lists the career's own formations instead
# of the game's six tactical schemes. Each item is {id, label, entries}.
var formation_source: Array = []
var formation_id := ""

var _lineups: Dictionary = {}
var _demo_teams: Dictionary = {}
var _team_names: Dictionary = {}
var _team_colors: Dictionary = {}
var _team_kits: Dictionary = {}
var _human_teams: Array = []
var _panels: Array = []
var _display_teams: Array = []

var _built := false
var _closing := false
var _scrim := true
var _scrim_tween: Tween
var _background: ColorRect
var _panels_root: Control
var _status: Label
var _status_until_ms := 0
var _move_ms := 0
var _close_at_ms := 0
var _net_view_key := ""
var _net_view_ms := 0
# Mouse position at the last panel rebuild: a card re-created under a stationary
# mouse must not steal the cursor, but a genuine move to another card still may.
var _hover_guard_pos := Vector2(-100000.0, -100000.0)
# Network in-match plan: the plan is a desired lineup, not an op log. `_plan_on`
# is who should be on the pitch; the host gets the net swaps/subs on READY, so
# cycles (A->B, B<->C, C->A) collapse to their net result.
var _plan_on: Dictionary = {}         # team -> {player_id: true} (11 entries)
var _plan_base: Dictionary = {}       # team -> {player_id: {role, position, slot, db}}
var _plan_positions: Dictionary = {}  # team -> {player_id: {role, position}}
var _plan_roles: Dictionary = {}      # team -> {e_TeamRole: player_id}
var _plan_scheme: Dictionary = {}     # team -> scheme index applied this pause
var _plan_place: Dictionary = {}      # team -> {player_id: base slot id}
# Network client only: wait for two identical get_squad polls before editing,
# so a just-committed pending/formation is not missed by the plan.
var _plan_synced := true
var _plan_sync_key := ""
var _plan_sync_stable := 0
var _plan_dirty := false

var _match_bench_ids: Dictionary = {}
var _match_reserve_ids: Dictionary = {}
var _match_players_by_db: Dictionary = {}


func _ready() -> void:
	theme = UiTheme.load_or_build()
	_build_chrome()
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and not ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.connect(_on_locale_changed)
	set_process(true)


func setup_prematch(home_lineup: MatchLineup, away_lineup: MatchLineup,
		human_teams: Array = [0], options: Dictionary = {}) -> void:
	mode = "prematch"
	runtime = null
	network_mode = bool(options.get("network", false))
	local_two_player = bool(options.get("local_two_player", false))
	_lineups = {0: home_lineup, 1: away_lineup}
	_plan_synced = true
	_plan_dirty = false
	_net_view_key = ""
	_net_view_ms = 0
	_human_teams = _unique_teams(human_teams)
	_resolve_teams()
	_rebuild()


func setup_match(runtime_node, human_teams: Array = [0], options: Dictionary = {}) -> void:
	mode = "match"
	runtime = runtime_node
	network_mode = bool(options.get("network", false))
	local_two_player = bool(options.get("local_two_player", false))
	_plan_on.clear()
	_plan_base.clear()
	_plan_positions.clear()
	_plan_roles.clear()
	_plan_scheme.clear()
	_plan_place.clear()
	_plan_synced = not _plan_net_client()
	_plan_sync_key = ""
	_plan_sync_stable = 0
	_plan_dirty = false
	_net_view_key = ""
	_net_view_ms = 0
	_human_teams = _unique_teams(human_teams)
	_resolve_teams()
	_build_match_roster()
	_rebuild()


func setup_demo(home: Dictionary, away: Dictionary, human_teams: Array = [0],
		options: Dictionary = {}) -> void:
	mode = "demo"
	runtime = null
	network_mode = bool(options.get("network", false))
	local_two_player = bool(options.get("local_two_player", false))
	_demo_teams = {0: home, 1: away}
	_plan_synced = true
	_plan_dirty = false
	_human_teams = _unique_teams(human_teams)
	_resolve_teams()
	_rebuild()


func is_open() -> bool:
	return _built and visible


func human_teams() -> Array:
	return _human_teams.duplicate()


# The edited prematch model for one side; the career reads it back on close.
func lineup_model(team_id: int) -> MatchLineup:
	return _lineups.get(team_id)


func set_scrim(enabled: bool) -> void:
	_scrim = enabled
	_apply_scrim()


func _apply_scrim() -> void:
	if _background == null:
		return
	var active := _scrim and formation_source.is_empty()
	_background.visible = active
	_background.color = C_SCRIM if active else Color(0, 0, 0, 0)


func _kill_scrim_tween() -> void:
	if _scrim_tween != null:
		_scrim_tween.kill()
		_scrim_tween = null


func open_plan() -> void:
	if not _built:
		_build_chrome()
	var nav := get_node_or_null("/root/UiNav")
	if nav != null and not nav.device_changed.is_connected(_on_device_changed):
		nav.device_changed.connect(_on_device_changed)
	_closing = false
	# Chrome is built in _ready, before the caller knows the mode: pick the
	# background for this open. Screens mounted over UiStage disable the scrim.
	_apply_scrim()
	visible = true
	_set_music_shortcut(false)
	move_to_front()
	_close_at_ms = 0
	if mode == "match" and _plan_net_client():
		_plan_synced = false
		_plan_sync_key = ""
		_plan_sync_stable = 0
		_plan_dirty = false
		set_status(UiText.t("plan.status.syncing"), 2000)
	for panel in _panels:
		panel["ready"] = false
		panel["held"] = -1
		panel["details_open"] = false
		panel["role_picking"] = false
		panel["strength_initial"] = -1
		_collapse_drawer(panel)
		var hints: UiHintsBar = panel.get("hints", null)
		if hints != null:
			hints.set_status("")
	_rebuild()
	_layout()
	_animate_open()


func close_plan() -> void:
	if not visible or _closing:
		return
	_close_at_ms = 0
	_held_clear()
	_kill_scrim_tween()
	var transition := get_node_or_null("/root/UiTransition")
	if transition == null or bool(transition.get("instant")):
		visible = false
		_set_music_shortcut(true)
		return
	_closing = true
	if _background != null and _background.visible:
		var out_time := float(transition.get("OUT_TIME"))
		if out_time <= 0.0:
			out_time = 0.15
		_scrim_tween = create_tween()
		_scrim_tween.tween_property(_background, "modulate:a", 0.0, out_time) \
			.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	transition.hide_target(_panels_root, _finish_close)


func _finish_close() -> void:
	_kill_scrim_tween()
	_closing = false
	visible = false
	if _background != null:
		_background.modulate.a = 1.0
	_set_music_shortcut(true)


func _set_music_shortcut(enabled: bool) -> void:
	var music := get_node_or_null("/root/UiMusic")
	if music == null:
		return
	if enabled:
		if music.has_method("unblock_shortcuts"):
			music.unblock_shortcuts(self)
	elif music.has_method("block_shortcuts"):
		music.block_shortcuts(self)


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)
	_kill_scrim_tween()
	_set_music_shortcut(true)


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	if not _built or _panels.is_empty():
		return
	var tab_labels := _tab_labels()
	var ready_text := UiText.t("common.ready")
	var role_header_text := UiText.t("plan.set_piece_takers")
	for panel in _panels:
		var tabs: UiTabBar = panel["tabs"]
		if tabs != null:
			tabs.set_labels(tab_labels)
		_update_bench_headers(panel)
		_update_scheme_header(panel)
		var role_header: Label = panel["role_header"]
		if role_header != null:
			role_header.text = role_header_text
		for row_index in (panel["role_tiles"] as Array).size():
			var tile: RoleTile = (panel["role_tiles"] as Array)[row_index]
			tile.title = _role_title(row_index)
			tile.queue_redraw()
		(panel["pitch"] as Control).queue_redraw()
		(panel["header"] as Control).queue_redraw()
		(panel["details"] as Control).queue_redraw()
		var ready_overlay: ReadyOverlay = panel["ready_overlay"]
		ready_overlay.ready_text = ready_text
		ready_overlay.queue_redraw()
		var crest_overlay: ReadyOverlay = panel["crest_overlay"]
		crest_overlay.ready_text = ready_text
		crest_overlay.queue_redraw()
		for card in (panel["bench_cards"] as Dictionary).values():
			if is_instance_valid(card):
				(card as Control).queue_redraw()
		_refresh_hints(panel)


func _animate_open() -> void:
	_kill_scrim_tween()
	var transition := get_node_or_null("/root/UiTransition")
	if transition == null or bool(transition.get("instant")):
		if _background != null:
			_background.modulate.a = 1.0
		_panels_root.modulate.a = 1.0
		_panels_root.scale = Vector2.ONE
		return
	if _background != null and _background.visible:
		var in_time := float(transition.get("IN_TIME"))
		if in_time <= 0.0:
			in_time = 0.24
		_background.modulate.a = 0.0
		_scrim_tween = create_tween()
		_scrim_tween.tween_property(_background, "modulate:a", 1.0, in_time) \
			.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	transition.show_target(_panels_root)


func handle_key(event: InputEventKey) -> bool:
	if not is_open() or not event.pressed or event.echo:
		return false
	var panel_index := _panel_for_keyboard()
	if panel_index < 0:
		return false
	match event.keycode:
		KEY_LEFT:
			return _handle_panel(panel_index, Vector2i(-1, 0), false, false)
		KEY_RIGHT:
			return _handle_panel(panel_index, Vector2i(1, 0), false, false)
		KEY_UP:
			return _handle_panel(panel_index, Vector2i(0, -1), false, false)
		KEY_DOWN:
			return _handle_panel(panel_index, Vector2i(0, 1), false, false)
		KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
			return _handle_panel(panel_index, Vector2i.ZERO, true, false)
		KEY_ESCAPE:
			return _handle_panel(panel_index, Vector2i.ZERO, false, true)
		KEY_Q:
			return _switch_tab(panel_index, -1)
		KEY_E:
			return _switch_tab(panel_index, 1)
		KEY_Y:
			return _toggle_details(panel_index)
		_:
			return false


func handle_joy_button(event: InputEventJoypadButton) -> bool:
	if not is_open() or not event.pressed:
		return false
	var panel_index := _panel_for_device(int(event.device))
	if panel_index < 0:
		return false
	match int(event.button_index):
		JOY_BUTTON_A:
			return _handle_panel(panel_index, Vector2i.ZERO, true, false)
		JOY_BUTTON_B:
			return _handle_panel(panel_index, Vector2i.ZERO, false, true)
		JOY_BUTTON_Y:
			return _toggle_details(panel_index)
		JOY_BUTTON_LEFT_SHOULDER:
			return _switch_tab(panel_index, -1)
		JOY_BUTTON_RIGHT_SHOULDER:
			return _switch_tab(panel_index, 1)
		JOY_BUTTON_DPAD_LEFT:
			return _handle_panel(panel_index, Vector2i(-1, 0), false, false)
		JOY_BUTTON_DPAD_RIGHT:
			return _handle_panel(panel_index, Vector2i(1, 0), false, false)
		JOY_BUTTON_DPAD_UP:
			return _handle_panel(panel_index, Vector2i(0, -1), false, false)
		JOY_BUTTON_DPAD_DOWN:
			return _handle_panel(panel_index, Vector2i(0, 1), false, false)
	return false


func handle_joy_motion(event: InputEventJoypadMotion) -> bool:
	if not is_open():
		return false
	var panel_index := _panel_for_device(int(event.device))
	if panel_index < 0:
		return false
	if absf(event.axis_value) <= 0.55:
		return false
	var now := Time.get_ticks_msec()
	if now - _move_ms < ROW_REPEAT_MS:
		return true
	var axis := int(event.axis)
	var direction := Vector2i.ZERO
	if axis == JOY_AXIS_LEFT_X or axis == JOY_AXIS_RIGHT_X:
		direction = Vector2i(1 if event.axis_value > 0.0 else -1, 0)
	elif axis == JOY_AXIS_LEFT_Y or axis == JOY_AXIS_RIGHT_Y:
		direction = Vector2i(0, 1 if event.axis_value > 0.0 else -1)
	else:
		return false
	_move_ms = now
	return _handle_panel(panel_index, direction, false, false)


func handle_ui_action(action: String, device: int = -1) -> bool:
	if not is_open():
		return false
	var panel_index := _panel_for_device(device) if device >= 0 else _panel_for_keyboard()
	if panel_index < 0:
		return false
	match action:
		"left":
			return _handle_panel(panel_index, Vector2i(-1, 0), false, false)
		"right":
			return _handle_panel(panel_index, Vector2i(1, 0), false, false)
		"up":
			return _handle_panel(panel_index, Vector2i(0, -1), false, false)
		"down":
			return _handle_panel(panel_index, Vector2i(0, 1), false, false)
		"confirm":
			return _handle_panel(panel_index, Vector2i.ZERO, true, false)
		"cancel":
			return _handle_panel(panel_index, Vector2i.ZERO, false, true)
		"tab_prev", "bench":
			return _switch_tab(panel_index, -1)
		"tab_next":
			return _switch_tab(panel_index, 1)
		"details":
			return _toggle_details(panel_index)
	return false


func set_context(network: bool, two_player: bool) -> void:
	network_mode = network
	local_two_player = two_player


func set_status(text: String, duration_ms: int = 4000) -> void:
	if _status != null:
		_status.text = text
		_status_until_ms = Time.get_ticks_msec() + duration_ms
	for panel in _panels:
		var hints: UiHintsBar = panel.get("hints", null)
		if hints != null and bool(panel.get("editable", false)):
			hints.set_status(text)


func _process(_delta: float) -> void:
	if _status != null and Time.get_ticks_msec() > _status_until_ms and not _status.text.is_empty():
		_status.text = ""
		for panel in _panels:
			var hints: UiHintsBar = panel.get("hints", null)
			if hints != null:
				hints.set_status("")
	if _close_at_ms > 0 and Time.get_ticks_msec() >= _close_at_ms:
		_close_at_ms = 0
		close_requested.emit()
	if network_mode and mode == "match" and is_open():
		# Poll the host's squad data (applied subs/roles land there) instead of
		# rebuilding every frame; a timed unconditional rebuild made the bench
		# cards visibly blink. The local plan itself is already on screen.
		var now := Time.get_ticks_msec()
		if now - _net_view_ms >= 100:
			_net_view_ms = now
			var view_key := _squad_key()
			if _plan_net_client() and not _plan_synced:
				# Wait for two identical polls: the host may still be relaying a
				# just-committed pending/formation to this client.
				# shortcut: a stable two-poll gate, not a host revision/ack; on a
				# link slower than ~200 ms the first edits can still start stale.
				if view_key != "" and view_key == _plan_sync_key:
					_plan_sync_stable += 1
					if _plan_sync_stable >= 1:
						_plan_synced = true
						_net_view_key = view_key
						for panel in _panels:
							_refresh_panel(panel, false)
						_layout()
						set_status(UiText.t("plan.status.ready"), 1200)
				else:
					_plan_sync_key = view_key
					_plan_sync_stable = 0
			elif view_key != _net_view_key:
				_net_view_key = view_key
				if _plan_net_client() and not _plan_dirty:
					# A late host state (a prior commit arriving after the sync):
					# re-seed while the user has not touched the plan yet.
					_plan_on.clear()
					_plan_base.clear()
					_plan_positions.clear()
					_plan_place.clear()
				for panel in _panels:
					_refresh_panel(panel, false)
				_layout()


func _squad_key() -> String:
	# Position swaps/roles/queues land on the host and come back through
	# get_squad; refresh only when that data actually changes.
	var team_ids: Array = []
	for panel in _panels:
		team_ids.append(int(panel["team_id"]))
	return GpfSquadKey.build(runtime, team_ids)


# ---------------------------------------------------------------------------
# Chrome / panels
# ---------------------------------------------------------------------------

func _build_chrome() -> void:
	if _built:
		return
	_built = true
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP

	# Keep the scrim outside _panels_root so scale transitions never pull it
	# away from the viewport edges.
	_background = ColorRect.new()
	_background.color = C_SCRIM
	_background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_background)
	_apply_scrim()

	_panels_root = Control.new()
	_panels_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_panels_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_panels_root)

	_status = Label.new()
	_status.visible = false
	_status.text = ""
	add_child(_status)

	resized.connect(_layout)
	_layout()


func _resolve_teams() -> void:
	_team_names.clear()
	_team_colors.clear()
	_team_kits.clear()
	for team_id in [0, 1]:
		_team_colors[team_id] = _shell_color(team_id)
	if mode == "demo":
		for team_id in [0, 1]:
			_team_names[team_id] = str(_demo_teams.get(team_id, {}).get("name",
				UiText.t("match.team_fallback", {"num": team_id + 1})))
			var color = _demo_teams.get(team_id, {}).get("color", null)
			if color is Color:
				_team_colors[team_id] = color
	else:
		for team_id in [0, 1]:
			var lineup: MatchLineup = _lineups.get(team_id)
			var team: Dictionary = ShellState.home_team if team_id == 0 else ShellState.away_team
			var name := str(team.get("name",
				UiText.t("common.home") if team_id == 0 else UiText.t("common.away")))
			if lineup != null and not lineup.team_name.is_empty():
				name = lineup.team_name
			_team_names[team_id] = name
	var kit_catalog: KitCatalog = null
	for team_id in [0, 1]:
		var resolved := _resolve_kit(team_id, kit_catalog)
		if resolved["catalog"] != null:
			kit_catalog = resolved["catalog"]
		_team_kits[team_id] = resolved["kit"]
	_display_teams = [0, 1]


func _resolve_kit(team_id: int, kit_catalog: KitCatalog) -> Dictionary:
	if mode == "demo":
		var col: Color = _team_colors.get(team_id, DEFAULT_COLORS.get(team_id, Color(0.4, 0.4, 0.4)))
		var hex := col.to_html(false)
		return {
			"kit": {"id": "main", "shirt": hex, "shorts": hex, "pattern": "plain", "pattern_color": hex},
			"catalog": kit_catalog,
		}
	var side_key := "home" if team_id == 0 else "away"
	var pkg_team: Dictionary = ShellState.match_package.get(side_key, {}) if ShellState.match_package is Dictionary else {}
	var pkg_kit: Dictionary = pkg_team.get("kit", {}) if pkg_team.get("kit") is Dictionary else {}
	var shell_kit: Dictionary = ShellState.kit_for(team_id)
	var career_mode := not formation_source.is_empty()
	if mode == "match":
		if not pkg_kit.is_empty():
			return {"kit": pkg_kit.duplicate(true), "catalog": kit_catalog}
		if not shell_kit.is_empty():
			return {"kit": shell_kit.duplicate(true), "catalog": kit_catalog}
	elif not career_mode:
		if not shell_kit.is_empty():
			return {"kit": shell_kit.duplicate(true), "catalog": kit_catalog}
		if not pkg_kit.is_empty():
			return {"kit": pkg_kit.duplicate(true), "catalog": kit_catalog}
	var team: Dictionary = ShellState.home_team if team_id == 0 else ShellState.away_team
	if team.is_empty() and not pkg_team.is_empty():
		team = pkg_team
	if not team.is_empty():
		if kit_catalog == null:
			kit_catalog = KitCatalog.new()
			kit_catalog.load_data_root()
		var default_kit: Dictionary = kit_catalog.default_kit(team, team_id)
		if not default_kit.is_empty():
			return {"kit": default_kit, "catalog": kit_catalog}
	var fallback_col: Color = _team_colors.get(team_id, DEFAULT_COLORS.get(team_id, Color(0.4, 0.4, 0.4)))
	var fb_hex := fallback_col.to_html(false)
	return {
		"kit": {"id": "main", "shirt": fb_hex, "shorts": fb_hex, "pattern": "plain", "pattern_color": fb_hex},
		"catalog": kit_catalog,
	}


func _shell_color(team_id: int) -> Color:
	var team: Dictionary = ShellState.home_team if team_id == 0 else ShellState.away_team
	var raw := str(team.get("color1", ""))
	if raw.is_empty():
		return DEFAULT_COLORS.get(team_id, Color(0.4, 0.4, 0.4))
	return Color.from_string(raw, DEFAULT_COLORS.get(team_id, Color(0.4, 0.4, 0.4)))


func _formation_count() -> int:
	return formation_source.size() if not formation_source.is_empty() \
		else TacticalSchemes.count()


func _formation_label(index: int) -> String:
	if not formation_source.is_empty():
		return str((formation_source[index] as Dictionary).get("label", ""))
	return TacticalSchemes.scheme_name(index)


func _formation_entries(index: int) -> Array:
	if not formation_source.is_empty():
		return (formation_source[index] as Dictionary).get("entries", [])
	return TacticalSchemes.SCHEMES[index]["entries"]


func _unique_teams(values: Array) -> Array:
	var result: Array = []
	for value in values:
		var team_id := int(value)
		if team_id >= 0 and team_id <= 1 and not result.has(team_id):
			result.append(team_id)
	if result.is_empty():
		result = [0]
	result.sort()
	return result


func _is_editable(team_id: int) -> bool:
	return _human_teams.has(team_id)


func _show_crest(panel: Dictionary) -> bool:
	return mode != "demo" and not _is_editable(int(panel["team_id"]))


func _rebuild() -> void:
	if not _built or not is_inside_tree():
		return
	_build_panels()
	for panel in _panels:
		var team_id := int(panel["team_id"])
		var pitch: GamePlanPitch = panel["pitch"]
		pitch.team_color = _team_colors.get(team_id, Color(0.3, 0.4, 0.8))
		pitch.set_kit(_team_kits.get(team_id, {}))
	_layout()
	for index in _panels.size():
		_refresh_panel(_panels[index])


func _build_panels() -> void:
	if not _panels.is_empty():
		return
	for team_id in _display_teams:
		_panels.append(_make_panel(team_id))
	_layout()


func _make_panel(team_id: int) -> Dictionary:
	var panel: Dictionary = {
		"team_id": team_id,
		"editable": _is_editable(team_id),
		"control": Control.new(),
		"bg": ColorRect.new(),
		"tabs": UiTabBar.new(),
		"header": GamePlanHeader.new(),
		"pitch": GamePlanPitch.new(),
		"drawer": Control.new(),
		"drawer_bg": Panel.new(),
		"bench_scroll": ScrollContainer.new(),
		"bench_box": VBoxContainer.new(),
		"bench_header": Label.new(),
		"bench_grid": GridContainer.new(),
		"bench_cards": {},
		"reserve_rule": ColorRect.new(),
		"reserve_header": Label.new(),
		"reserve_grid": GridContainer.new(),
		"drawer_open": false,
		"drawer_t": 0.0,
		"drawer_tween": null,
		"scheme_grid": GridContainer.new(),
		"scheme_rail": SchemeRail.new(),
		"scheme_header": Label.new(),
		"scheme_cards": [],
		"scheme_page": 0,
		"role_grid": Control.new(),
		"role_header": Label.new(),
		"role_tiles": [],
		"hints": null,
		"ready_overlay": ReadyOverlay.new(),
		"crest_overlay": ReadyOverlay.new(),
		"details": GamePlanDetails.new(),
		"entries": [],
		"pitch_entries": [],
		"bench_entries": [],
		"reserve_entries": [],
		"entry_points": {},
		"cursor": -1,
		"held": -1,
		"tab": TAB_SQUAD,
		"scheme_cursor": 0,
		"committed_scheme": -1,
		"role_cursor": 0,
		"role_picking": false,
		"role_picking_index": 0,
		"pending": [],
		"bench_order": [],
		"strength_initial": -1,
		"ready": false,
		"details_open": false,
		"details_page": 0,
		"pitch_rect": Rect2(),
		"drawer_rect": Rect2(),
	}
	var control: Control = panel["control"]
	control.mouse_filter = Control.MOUSE_FILTER_PASS
	_panels_root.add_child(control)

	var bg: ColorRect = panel["bg"]
	bg.color = C_PANEL_BG
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	control.add_child(bg)
	control.move_child(bg, 0)

	var tabs: UiTabBar = panel["tabs"]
	tabs.solid_style = true
	tabs.setup(_tab_labels())
	tabs.tab_selected.connect(_on_tab_bar_selected.bind(team_id))
	control.add_child(tabs)

	var header: GamePlanHeader = panel["header"]
	header.mouse_filter = Control.MOUSE_FILTER_IGNORE
	control.add_child(header)

	var pitch: GamePlanPitch = panel["pitch"]
	pitch.panel_index = _panels.size()
	pitch.team_color = _team_colors.get(team_id, Color(0.3, 0.4, 0.8))
	pitch.set_kit(_team_kits.get(team_id, {}))
	pitch.mouse_filter = Control.MOUSE_FILTER_STOP
	pitch.card_clicked.connect(_on_card_clicked)
	pitch.card_hovered.connect(_on_card_hovered)
	control.add_child(pitch)

	var drawer: Control = panel["drawer"]
	drawer.mouse_filter = Control.MOUSE_FILTER_PASS
	control.add_child(drawer)
	var drawer_bg: Panel = panel["drawer_bg"]
	drawer_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	drawer.add_child(drawer_bg)

	var scroll: ScrollContainer = panel["bench_scroll"]
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.get_v_scroll_bar().focus_mode = Control.FOCUS_NONE
	drawer.add_child(scroll)
	var box: VBoxContainer = panel["bench_box"]
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	box.add_theme_constant_override("separation", 4)
	scroll.add_child(box)
	for header_key in ["bench_header", "reserve_header"]:
		var header_label: Label = panel[header_key]
		header_label.add_theme_font_override("font", UiTheme.inter(500))
		header_label.add_theme_color_override("font_color", C_INK2)
		header_label.add_theme_font_size_override("font_size", 18)
	for grid_key in ["bench_grid", "reserve_grid"]:
		var grid: GridContainer = panel[grid_key]
		grid.columns = 4
		grid.add_theme_constant_override("h_separation", 8)
		grid.add_theme_constant_override("v_separation", 8)
		grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	# Header above its own group: BENCH header, bench row, thin rule,
	# RESERVE header, reserve row (the reserve label must not float above
	# the bench).
	var reserve_rule: ColorRect = panel["reserve_rule"]
	reserve_rule.color = Color(C_INK, 0.16)
	reserve_rule.custom_minimum_size = Vector2(0.0, 1.0)
	reserve_rule.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	reserve_rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(panel["bench_header"])
	box.add_child(panel["bench_grid"])
	box.add_child(reserve_rule)
	box.add_child(panel["reserve_header"])
	box.add_child(panel["reserve_grid"])

	var scheme_header: Label = panel["scheme_header"]
	scheme_header.add_theme_font_override("font", UiTheme.inter(500))
	scheme_header.add_theme_color_override("font_color", C_INK2)
	scheme_header.add_theme_font_size_override("font_size", 18)
	scheme_header.text = UiText.t("plan.formation_header", {
		"scheme": UiText.t("plan.formation_custom"),
		"page": 1,
		"total": 2,
	})
	drawer.add_child(scheme_header)
	var scheme_grid: GridContainer = panel["scheme_grid"]
	scheme_grid.columns = 3
	scheme_grid.add_theme_constant_override("h_separation", 8)
	scheme_grid.add_theme_constant_override("v_separation", 8)
	drawer.add_child(scheme_grid)
	var scheme_cards: Array = panel["scheme_cards"]
	for scheme_index in _formation_count():
		var card := SchemeCard.new()
		card.setup(scheme_index, _formation_label(scheme_index),
			_formation_entries(scheme_index))
		card.gui_input.connect(_on_scheme_clicked.bind(team_id, scheme_index))
		card.gui_input.connect(_on_scheme_wheel.bind(team_id, scheme_index))
		card.mouse_entered.connect(_on_scheme_hovered.bind(team_id, scheme_index))
		scheme_grid.add_child(card)
		scheme_cards.append(card)
	var scheme_rail: SchemeRail = panel["scheme_rail"]
	scheme_rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
	drawer.add_child(scheme_rail)

	var role_header: Label = panel["role_header"]
	role_header.add_theme_font_override("font", UiTheme.inter(500))
	role_header.add_theme_color_override("font_color", C_INK2)
	role_header.add_theme_font_size_override("font_size", 18)
	role_header.text = UiText.t("plan.set_piece_takers")
	drawer.add_child(role_header)
	var role_grid: Control = panel["role_grid"]
	drawer.add_child(role_grid)
	var role_tiles: Array = panel["role_tiles"]
	for row_index in TEAM_ROLE_ROWS.size():
		var tile := RoleTile.new()
		tile.index = row_index
		tile.title = _role_title(row_index)
		tile.gui_input.connect(_on_role_clicked.bind(team_id, row_index))
		tile.mouse_entered.connect(_on_role_hovered.bind(team_id, row_index))
		role_grid.add_child(tile)
		role_tiles.append(tile)

	var hints: UiHintsBar = HINTS_SCENE.instantiate() as UiHintsBar
	hints.visible = false
	control.add_child(hints)
	panel["hints"] = hints

	var ready_overlay: ReadyOverlay = panel["ready_overlay"]
	ready_overlay.visible = false
	ready_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	control.add_child(ready_overlay)

	var crest_overlay: ReadyOverlay = panel["crest_overlay"]
	crest_overlay.visible = false
	crest_overlay.dim = true
	crest_overlay.watermark = not formation_source.is_empty()
	crest_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	control.add_child(crest_overlay)

	var details: GamePlanDetails = panel["details"]
	details.visible = false
	details.mouse_filter = Control.MOUSE_FILTER_IGNORE
	control.add_child(details)

	return panel


func _layout() -> void:
	if not _built or _panels.is_empty():
		return
	var area := size
	if area.x < 4.0 or area.y < 4.0:
		return
	var u := area.y / 1080.0
	var pad := maxf(32.0, 96.0 * u)
	var half_w := (area.x - pad * 3.0) * 0.5
	var half_h := minf(area.y - pad * 2.0, 960.0 * u)
	var top := (area.y - half_h) * 0.5
	for panel in _panels:
		var team_id := int(panel["team_id"])
		var rect := Rect2(Vector2(pad, top), Vector2(half_w, half_h))
		if team_id == 1:
			rect.position.x = pad * 2.0 + half_w
		var control: Control = panel["control"]
		control.position = rect.position
		control.size = rect.size
		_layout_panel(panel, rect.size, u)


func _layout_panel(panel: Dictionary, panel_size: Vector2, u: float) -> void:
	var control: Control = panel["control"]
	var team_id := int(panel["team_id"])
	var editable := bool(panel["editable"])
	var crest := _show_crest(panel)
	var read_only_pitch := not editable and not crest

	var tabs_h := UiTokens.TAB_H
	var header_h := maxf(110.0, 150.0 * u)
	var hints_h := maxf(44.0, 60.0 * u)
	var collapsed_h := maxf(104.0, 138.0 * u)
	var max_opened_h := minf(panel_size.y * 0.62, 460.0 * u)
	var opened_h := _drawer_content_height(panel, u)
	var gap := maxf(6.0, 10.0 * u)
	var tab := int(panel["tab"])

	var tabs: UiTabBar = panel["tabs"]
	tabs.visible = editable
	tabs.position = Vector2.ZERO
	var tabs_size := Vector2(panel_size.x, tabs_h)
	if tabs.size != tabs_size:
		tabs.size = tabs_size
		tabs.refresh_layout()

	var header: GamePlanHeader = panel["header"]
	header.visible = editable and tab == TAB_SQUAD
	header.position = Vector2(0, tabs_h + gap)
	header.size = Vector2(panel_size.x, header_h)

	var hints: UiHintsBar = panel["hints"]
	hints.visible = editable and not bool(panel["ready"])
	hints.position = Vector2(0, panel_size.y - hints_h)
	hints.size = Vector2(panel_size.x, hints_h)

	var drawer: Control = panel["drawer"]
	var drawer_h := collapsed_h
	if tab == TAB_FORMATIONS or tab == TAB_ROLES:
		drawer_h = maxf(TAB_DRAWER_MIN_H, TAB_DRAWER_H * u)
	else:
		var open_h := clampf(opened_h, collapsed_h, maxf(collapsed_h, max_opened_h))
		drawer_h = lerpf(collapsed_h, open_h,
			clampf(float(panel["drawer_t"]), 0.0, 1.0))
	drawer.visible = editable and not bool(panel["details_open"])
	drawer.position = Vector2(0, panel_size.y - hints_h - drawer_h)
	drawer.size = Vector2(panel_size.x, drawer_h)

	# The violet plate covers the player-comparison header and the pitch only:
	# tabs sit above it, bench/hints below. The ready/crest panel keeps its own
	# standard ready background.
	var bg: ColorRect = panel["bg"]
	bg.visible = not crest and not bool(panel["ready"])
	if editable:
		var content_top := tabs_h + gap
		var content_bottom := panel_size.y - hints_h - drawer_h
		bg.position = Vector2(0.0, content_top)
		bg.size = Vector2(panel_size.x, maxf(0.0, content_bottom - content_top))
	else:
		bg.position = Vector2.ZERO
		bg.size = panel_size
	var drawer_bg: Panel = panel["drawer_bg"]
	drawer_bg.position = Vector2.ZERO
	drawer_bg.size = drawer.size
	var bg_style := StyleBoxFlat.new()
	bg_style.bg_color = Color(0.941, 0.949, 0.969, 1.0) if tab == TAB_SQUAD else C_TILE
	bg_style.border_width_top = 2
	bg_style.border_color = Color(C_INK, 0.12)
	drawer_bg.add_theme_stylebox_override("panel", bg_style)

	var pitch_bottom_pad := collapsed_h
	if tab == TAB_FORMATIONS or tab == TAB_ROLES:
		pitch_bottom_pad = drawer_h
	var header_span := header_h + gap if tab == TAB_SQUAD else 0.0
	var pitch_rect := Rect2(
		Vector2(0, tabs_h + gap + header_span),
		Vector2(panel_size.x, panel_size.y - tabs_h - header_span - gap * 2 - hints_h
			- pitch_bottom_pad))
	if read_only_pitch:
		pitch_rect = Rect2(Vector2.ZERO, panel_size)
	var pitch: GamePlanPitch = panel["pitch"]
	pitch.visible = not crest
	pitch.position = pitch_rect.position
	pitch.size = pitch_rect.size
	panel["pitch_rect"] = pitch_rect
	panel["drawer_rect"] = Rect2(drawer.position, drawer.size)

	var bench_scroll: ScrollContainer = panel["bench_scroll"]
	var bench_margin := maxf(8.0, 10.0 * u)
	bench_scroll.position = Vector2(bench_margin, bench_margin)
	bench_scroll.size = Vector2(maxf(1.0, drawer.size.x - bench_margin * 2.0),
		maxf(1.0, drawer.size.y - bench_margin * 2.0))

	var scheme_header: Label = panel["scheme_header"]
	scheme_header.position = Vector2(10, 4)
	scheme_header.size = Vector2(drawer.size.x - 20.0, maxf(24.0, 28.0 * u))
	scheme_header.add_theme_font_size_override("font_size", maxi(10, int(13.0 * u)))
	var scheme_grid: GridContainer = panel["scheme_grid"]
	var scheme_w := maxf(200.0, drawer.size.x - 28.0)
	var scheme_content_h := maxf(80.0, drawer.size.y - scheme_header.size.y - 12.0)
	var card_w := (scheme_w - 16.0) / 3.0
	for card in panel["scheme_cards"]:
		card.custom_minimum_size = Vector2(card_w, scheme_content_h)
	scheme_grid.position = Vector2(10, scheme_header.position.y + scheme_header.size.y + 4.0)
	scheme_grid.size = Vector2(scheme_w, scheme_content_h)
	scheme_grid.columns = 3
	var scheme_rail: SchemeRail = panel["scheme_rail"]
	scheme_rail.visible = tab == TAB_FORMATIONS
	scheme_rail.position = Vector2(drawer.size.x - 10.0, scheme_grid.position.y + 4.0)
	scheme_rail.size = Vector2(7.0, maxf(1.0, scheme_content_h - 8.0))

	var role_header: Label = panel["role_header"]
	role_header.position = Vector2(10, 4)
	role_header.size = Vector2(drawer.size.x - 20.0, maxf(24.0, 28.0 * u))
	role_header.add_theme_font_size_override("font_size", maxi(10, int(13.0 * u)))
	var role_grid: Control = panel["role_grid"]
	role_grid.position = Vector2(0, role_header.size.y + 6.0)
	role_grid.size = Vector2(drawer.size.x, drawer.size.y - role_header.size.y - 6.0)
	var role_col_w := role_grid.size.x / 4.0
	var role_row_h := role_grid.size.y / 2.0
	var role_cells := [Vector2i(1, 0), Vector2i(2, 0), Vector2i(3, 0),
		Vector2i(1, 1), Vector2i(2, 1)]
	for index in (panel["role_tiles"] as Array).size():
		var tile: RoleTile = (panel["role_tiles"] as Array)[index]
		if index == 0:
			tile.position = Vector2.ZERO
			tile.size = Vector2(role_col_w, role_row_h * 2.0)
		else:
			var cell: Vector2i = role_cells[index - 1]
			tile.position = Vector2(role_col_w * cell.x, role_row_h * cell.y)
			tile.size = Vector2(role_col_w, role_row_h)

	var details: GamePlanDetails = panel["details"]
	details.visible = bool(panel["details_open"])
	details.position = Vector2(0, tabs_h + gap)
	details.size = Vector2(panel_size.x, panel_size.y - tabs_h - gap - hints_h)
	if bool(panel["details_open"]):
		header.visible = false
		pitch.visible = false
		drawer.visible = false

	var ready_overlay: ReadyOverlay = panel["ready_overlay"]
	ready_overlay.visible = bool(panel["ready"])
	ready_overlay.position = Vector2.ZERO
	ready_overlay.size = panel_size
	ready_overlay.crest = _crest_texture(team_id)
	ready_overlay.team_name = str(_team_names.get(team_id, ""))
	ready_overlay.ready_text = UiText.t("common.ready")
	ready_overlay.queue_redraw()

	var crest_overlay: ReadyOverlay = panel["crest_overlay"]
	crest_overlay.visible = crest and not bool(panel["ready"])
	crest_overlay.position = Vector2.ZERO
	crest_overlay.size = panel_size
	crest_overlay.crest = _crest_texture(team_id)
	crest_overlay.team_name = str(_team_names.get(team_id, ""))
	crest_overlay.ready_text = UiText.t("common.ready")
	crest_overlay.dim = true
	crest_overlay.watermark = not formation_source.is_empty()
	crest_overlay.queue_redraw()

	if bool(panel["ready"]):
		tabs.visible = false
		header.visible = false
		hints.visible = false
		drawer.visible = false
		pitch.visible = false
		details.visible = false
	elif crest:
		tabs.visible = false
		header.visible = false
		hints.visible = false
		drawer.visible = false
		pitch.visible = false
	elif read_only_pitch:
		tabs.visible = false
		header.visible = false
		hints.visible = false
		drawer.visible = false
	if not crest and not read_only_pitch and not bool(panel["ready"]):
		_update_entry_points(panel)


func _update_entry_points(panel: Dictionary) -> void:
	var tab := int(panel["tab"])
	var preview := _scheme_preview(panel) if tab == TAB_FORMATIONS else {}
	panel["entry_points"] = {}
	var cards := _build_cards(panel, panel["pitch_entries"], preview)
	(panel["pitch"] as GamePlanPitch).set_cards(cards)
	var points: Dictionary = panel["entry_points"]
	var drawer_rect: Rect2 = panel["drawer_rect"]
	var margin := maxf(8.0, 10.0 * size.y / 1080.0)
	var origin := drawer_rect.position + Vector2(margin, margin)
	var usable_w := maxf(1.0, drawer_rect.size.x - margin * 2.0)
	var open := bool(panel["drawer_open"])
	var card_h := clampf(size.y * 0.086, 64.0, 94.0)
	var header_h := maxf(18.0, size.y * 0.020)
	var bench_entries: Array = panel["bench_entries"]
	var visible_bench: Array = bench_entries
	if not open and visible_bench.size() > 4:
		visible_bench = visible_bench.slice(0, 4)
	for row in visible_bench.size():
		var index := int(visible_bench[row])
		var col := row % 4
		var grid_row := row / 4
		points[index] = origin + Vector2(
			usable_w * 0.125 + usable_w * 0.25 * col,
			(header_h if open else 0.0) + card_h * float(grid_row) + card_h * 0.5)
	if open and mode != "match":
		var reserve_entries: Array = panel["reserve_entries"]
		for row in reserve_entries.size():
			var index := int(reserve_entries[row])
			var col := row % 4
			var grid_row := row / 4
			var reserve_y: float = header_h * 2.0 \
				+ card_h * ceil(float(bench_entries.size()) / 4.0) + card_h * 0.5 \
				+ card_h * float(grid_row)
			points[index] = origin + Vector2(
				usable_w * 0.125 + usable_w * 0.25 * col, reserve_y)
	panel["entry_points"] = points

func _team_data(team_id: int) -> Dictionary:
	if mode == "match" and runtime != null:
		var data: Dictionary = runtime.get_squad(team_id)
		if data.is_empty():
			return {"name": _team_names.get(team_id, ""), "players": [], "roles": []}
		return data
	if mode == "demo":
		return _demo_teams.get(team_id, {"name": _team_names.get(team_id, ""), "players": [], "roles": []})
	return {"name": _team_names.get(team_id, ""), "players": [], "roles": []}


func _build_match_roster() -> void:
	_match_bench_ids.clear()
	_match_reserve_ids.clear()
	_match_players_by_db.clear()
	var package: Dictionary = ShellState.match_package
	if package.is_empty():
		return
	for team_id in [0, 1]:
		var side := "home" if team_id == 0 else "away"
		var team: Dictionary = package.get(side, {})
		var players: Array = team.get("players", [])
		var bench_ids := {}
		var reserve_ids := {}
		for index in players.size():
			if typeof(players[index]) != TYPE_DICTIONARY:
				continue
			var player: Dictionary = players[index]
			var db := int(player.get("database_id", -1))
			if db <= 0:
				continue
			_match_players_by_db[db] = player
			if bool(player.get("blocked", false)):
				reserve_ids[db] = true
			elif index >= Formation.SLOT_COUNT and index < Formation.SLOT_COUNT + BENCH_SIZE:
				bench_ids[db] = true
			elif index >= Formation.SLOT_COUNT + BENCH_SIZE:
				reserve_ids[db] = true
		_match_bench_ids[team_id] = bench_ids
		_match_reserve_ids[team_id] = reserve_ids


func _entries_for(team_id: int, team_data: Dictionary) -> Array:
	if mode == "match":
		return _match_entries(team_id, team_data)
	return _lineup_entries(team_id)


func _lineup_entries(team_id: int) -> Array:
	var result: Array = []
	if mode == "demo":
		var team_data: Dictionary = _demo_teams.get(team_id, {})
		var players: Array = team_data.get("players", [])
		for index in players.size():
			if typeof(players[index]) != TYPE_DICTIONARY:
				continue
			var entry: Dictionary = (players[index] as Dictionary).duplicate(true)
			entry["entry_group"] = "pitch" if bool(entry.get("active", false)) else "bench"
			result.append(entry)
		return result
	var lineup: MatchLineup = _lineups.get(team_id)
	if lineup == null:
		return result
	var formation: Array = lineup.formation
	for slot in mini(Formation.SLOT_COUNT, lineup.lineup.size()):
		var player_id := int(lineup.lineup[slot])
		var player := lineup.player_by_id(player_id)
		if player.is_empty():
			continue
		var role := "CM"
		var position := Vector2.ZERO
		if slot < formation.size():
			role = str(formation[slot].get("role", "CM"))
			position = formation[slot].get("database_position",
				formation[slot].get("position", Vector2.ZERO))
		result.append(_entry_from_player(player_id, slot, player, role, position, true, "pitch"))
	for index in lineup.bench.size():
		var player_id := int(lineup.bench[index])
		var player := lineup.player_by_id(player_id)
		if player.is_empty():
			continue
		result.append(_entry_from_player(player_id, index, player, _natural_role(player),
			Vector2.ZERO, false, "bench"))
	for index in lineup.reserve.size():
		var player_id := int(lineup.reserve[index])
		var player := lineup.player_by_id(player_id)
		if player.is_empty():
			continue
		result.append(_entry_from_player(player_id, index, player, _natural_role(player),
			Vector2.ZERO, false, "reserve"))
	return result


func _match_entries(team_id: int, team_data: Dictionary) -> Array:
	var result: Array = []
	var bench_ids: Dictionary = _match_bench_ids.get(team_id, {})
	var reserve_ids: Dictionary = _match_reserve_ids.get(team_id, {})
	var fallback_bench := 0
	for raw in team_data.get("players", []):
		if typeof(raw) != TYPE_DICTIONARY:
			continue
		var entry: Dictionary = (raw as Dictionary).duplicate(true)
		# True before any pending-substitution regrouping: in-match plan gates
		# must mirror the host's active/pending checks, not the optimistic view.
		entry["base_active"] = bool(entry.get("active", false))
		var db := int(entry.get("database_id", -1))
		var package_player: Dictionary = _match_players_by_db.get(db, {})
		if not package_player.is_empty():
			entry["tm_id"] = int(package_player.get("tm_id", entry.get("tm_id", 0)))
			entry["stats"] = (package_player.get("stats", {}) as Dictionary).duplicate(true)
			# The bridge's get_squad rating is -1 in matches (raw baseStat is not
			# exported); the package carries it now, so the cards match prematch.
			var rating := int(round(float(package_player.get("base_stat", 0.0)) * 100.0))
			if rating <= 0:
				var stats: Dictionary = package_player.get("stats", {})
				if not stats.is_empty():
					rating = int(round(PlayerStats.average(stats) * 100.0))
			if rating > 0:
				entry["rating"] = rating
		if str(entry.get("name", "")).strip_edges().is_empty():
			entry["name"] = str(entry.get("first_name", "?"))
		if bool(entry.get("left_pitch", false)):
			# The original keeps a substituted-out player in the bench list,
			# disabled, instead of dropping them from the plan.
			entry["entry_group"] = "bench"
			entry["selectable"] = false
			result.append(entry)
			continue
		if bool(entry.get("active", false)):
			entry["entry_group"] = "pitch"
			result.append(entry)
			continue
		if bool(package_player.get("blocked", false)):
			continue
		if not reserve_ids.is_empty() or not bench_ids.is_empty():
			if reserve_ids.has(db):
				continue
			entry["entry_group"] = "bench" if bench_ids.has(db) else "reserve"
			if entry["entry_group"] == "reserve":
				continue
		else:
			if fallback_bench >= BENCH_SIZE:
				continue
			fallback_bench += 1
			entry["entry_group"] = "bench"
		result.append(entry)
	# The plan decides who is on; the match gets the net result on READY, so
	# cycles never need an ordered pair history (local and network alike).
	# A network client first waits for two identical polls so the plan cannot
	# start from a just-committed state it has not received yet.
	if _plan_net_client() and not _plan_synced:
		return result
	_ensure_plan_on(team_id, result)
	_apply_plan_positions(team_id, result)
	_apply_plan_on(team_id, result)
	return result


func _ensure_plan_on(team_id: int, entries: Array) -> void:
	if _plan_on.has(team_id):
		return
	var on: Dictionary = {}
	var base: Dictionary = {}
	var places: Dictionary = {}
	var by_id: Dictionary = {}
	for entry in entries:
		var id := int(entry.get("id", -1))
		by_id[id] = entry
		if bool(entry.get("left_pitch", false)):
			continue
		if bool(entry.get("base_active", false)):
			on[id] = true
			places[id] = id
			base[id] = {
				"role": str(entry.get("role", "CM")),
				"position": entry.get("position", Vector2.ZERO),
				"slot": int(entry.get("slot", -1)),
				"db": int(entry.get("database_id", -1)),
			}
	var overrides: Dictionary = (_plan_positions.get(team_id, {}) as Dictionary).duplicate()
	for pair in _authoritative_pending(team_id):
		var out_id := int(pair.get("out_id", -1))
		var in_id := int(pair.get("in_id", -1))
		on.erase(out_id)
		on[in_id] = true
		places[in_id] = int(places.get(out_id, out_id))
		places.erase(out_id)
		if not overrides.has(in_id) and by_id.has(out_id):
			var out_entry: Dictionary = by_id[out_id]
			overrides[in_id] = {
				"role": str(out_entry.get("role", "CM")),
				"position": out_entry.get("position", Vector2.ZERO),
			}
	_plan_on[team_id] = on
	_plan_base[team_id] = base
	_plan_place[team_id] = places
	if not overrides.is_empty():
		_plan_positions[team_id] = overrides


func _apply_plan_on(team_id: int, entries: Array) -> void:
	var on: Dictionary = _plan_on.get(team_id, {})
	for entry in entries:
		var id := int(entry.get("id", -1))
		var left := bool(entry.get("left_pitch", false))
		var is_on := on.has(id) and not left
		entry["active"] = is_on
		entry["pending_in"] = is_on and not bool(entry.get("base_active", false))
		entry["pending_out"] = not is_on and bool(entry.get("base_active", false)) and not left
		entry["entry_group"] = "pitch" if is_on else "bench"
		if left:
			entry["selectable"] = false


func _apply_plan_positions(team_id: int, entries: Array) -> void:
	var overrides: Dictionary = _plan_positions.get(team_id, {})
	if overrides.is_empty():
		return
	for entry in entries:
		var values: Dictionary = overrides.get(int(entry.get("id", -1)), {})
		if values.is_empty():
			continue
		entry["role"] = str(values.get("role", entry.get("role", "CM")))
		entry["position"] = values.get("position", entry.get("position", Vector2.ZERO))


func _entry_from_player(player_id: int, slot: int, player: Dictionary, role: String,
		position: Vector2, active: bool, group: String) -> Dictionary:
	var rating := _rating_for_player(player)
	return {
		"id": player_id,
		"database_id": player_id,
		"tm_id": int(player.get("tm_id", 0)),
		"slot": slot,
		"name": _player_display_name(player),
		"first_name": str(player.get("firstname", player.get("first_name", ""))).strip_edges(),
		"last_name": str(player.get("lastname", player.get("last_name", ""))).strip_edges(),
		"role": role,
		"position": position,
		"active": active,
		"entry_group": group,
		"left_pitch": false,
		"pending_out": false,
		"pending_in": false,
		"rating": rating,
		"fatigue": int(player.get("fatigue", 100)),
		"available": bool(player.get("available", true)),
		"injury": player.get("injury", null),
		"suspension": player.get("suspension", null),
		"season_stats": (player.get("season_stats", {}) as Dictionary).duplicate(true),
		"contract": (player.get("contract", {}) as Dictionary).duplicate(true),
		"market_value": int(player.get("market_value", 0)),
		"morale": int(player.get("morale", 100)),
		"stats": (player.get("stats", {}) as Dictionary).duplicate(true),
	}


func _rating_for_player(player: Dictionary) -> int:
	var overall := float(player.get("overall", 0.0))
	if overall > 0.0:
		return int(round(overall))
	var base_stat := float(player.get("base_stat", 0.0))
	if base_stat > 0.0:
		return int(round(base_stat * 100.0))
	var average := float(player.get("average", 0.0))
	if average > 0.0:
		return int(round(average * 100.0))
	return -1


func _natural_role(player: Dictionary) -> String:
	var roles := str(player.get("role", "CM")).to_upper().replace(",", " ")
	for token in roles.split(" ", false):
		if Formation.VALID_ROLES.has(token):
			return token
	return "CM"


func _refresh_panel(panel: Dictionary, update_hints: bool = true) -> void:
	var team_id := int(panel["team_id"])
	var editable := _is_editable(team_id)
	panel["editable"] = editable
	var team_data := _team_data(team_id)
	panel["team_data"] = team_data
	panel["team_name"] = str(team_data.get("name", _team_names.get(team_id, "")))
	var entries := _entries_for(team_id, team_data)
	panel["entries"] = entries
	panel["pending"] = _plan_departures(panel)

	var pitch_entries: Array = []
	var bench_entries: Array = []
	var reserve_entries: Array = []
	for index in entries.size():
		var group := str(entries[index].get("entry_group", "pitch"))
		if group == "pitch":
			pitch_entries.append(index)
		elif group == "bench":
			bench_entries.append(index)
		elif group == "reserve":
			reserve_entries.append(index)
	if mode == "match":
		reserve_entries.clear()
	if not (panel["bench_order"] as Array).is_empty():
		var rank: Dictionary = {}
		var order: Array = panel["bench_order"]
		for position in order.size():
			rank[int(order[position])] = position
		bench_entries.sort_custom(func(a: int, b: int) -> bool:
			return int(rank.get(int(entries[a].get("id", -1)), 10000 + a)) \
				< int(rank.get(int(entries[b].get("id", -1)), 10000 + b)))
	# Players who cannot be selected (already substituted out / sent off) go to
	# the end, so the cursor never lands between them and the grid stays reachable.
	var selectable_bench: Array = []
	var unavailable_bench: Array = []
	for index in bench_entries:
		if _entry_selectable(entries[index]):
			selectable_bench.append(index)
		else:
			unavailable_bench.append(index)
	bench_entries = selectable_bench + unavailable_bench
	panel["pitch_entries"] = pitch_entries
	panel["bench_entries"] = bench_entries
	panel["reserve_entries"] = reserve_entries

	# An action asked to keep the pointer on a player by id (the pair's first
	# pick) after the rebuilt list; resolve it before the drawer decision so the
	# drawer animates once instead of closing then reopening.
	var cursor_id := int(panel.get("cursor_id", -1))
	panel["cursor_id"] = -1
	if cursor_id >= 0:
		var cursor_index := _find_entry_by_id(panel, cursor_id)
		if cursor_index >= 0:
			panel["cursor"] = cursor_index

	if int(panel["cursor"]) < 0 or int(panel["cursor"]) >= entries.size():
		panel["cursor"] = int(pitch_entries[0]) if not pitch_entries.is_empty() else -1
		if panel["cursor"] < 0 and not bench_entries.is_empty():
			panel["cursor"] = int(bench_entries[0])
	if int(panel["cursor"]) >= 0 and int(panel["cursor"]) < entries.size() \
			and not _entry_selectable(entries[int(panel["cursor"])]):
		panel["cursor"] = _first_selectable_entry(panel)
		if int(panel["cursor"]) < 0 and not pitch_entries.is_empty():
			panel["cursor"] = int(pitch_entries[0])
	var was_drawer_open := bool(panel["drawer_open"])
	if int(panel["cursor"]) >= 0:
		panel["drawer_open"] = not bool(entries[int(panel["cursor"])].get("active", false))
	if was_drawer_open != bool(panel["drawer_open"]):
		_animate_drawer(panel, bool(panel["drawer_open"]))

	panel["entry_points"] = {}
	var preview := _scheme_preview(panel) if int(panel["tab"]) == TAB_FORMATIONS else {}
	var cards := _build_cards(panel, pitch_entries, preview)
	var pitch: GamePlanPitch = panel["pitch"]
	pitch.team_color = _team_colors.get(team_id, Color(0.3, 0.4, 0.8))
	pitch.set_cards(cards)
	var show_cursor := editable and not bool(panel["details_open"]) \
		and (int(panel["tab"]) == TAB_SQUAD
			or (int(panel["tab"]) == TAB_ROLES and bool(panel["role_picking"])))
	pitch.set_markers(int(panel["cursor"]), int(panel["held"]), show_cursor)
	panel["strength_current"] = _team_strength(entries, pitch_entries)
	if int(panel["strength_initial"]) < 0:
		panel["strength_initial"] = int(panel["strength_current"])
	pitch.set_strength(int(panel["strength_current"]),
		int(panel["strength_current"]) - int(panel["strength_initial"]))

	_refresh_header(panel)
	_rebuild_drawer(panel)
	_refresh_tabs(panel)
	_refresh_ready(panel)
	if update_hints:
		_refresh_hints(panel)
	_hover_guard_pos = get_global_mouse_position()
	var cursor := int(panel["cursor"])
	if cursor >= 0 and cursor < entries.size() \
			and not bool(entries[cursor].get("active", false)):
		call_deferred("_ensure_cursor_visible", team_id)


func _ensure_cursor_visible(team_id: int) -> void:
	await get_tree().process_frame
	var panel_index := _panel_index_for_team(team_id)
	if panel_index < 0:
		return
	var panel: Dictionary = _panels[panel_index]
	var cursor := int(panel["cursor"])
	var card: BenchCard = panel["bench_cards"].get(cursor, null)
	if card == null or not is_instance_valid(card):
		return
	var scroll: ScrollContainer = panel["bench_scroll"]
	if scroll != null:
		scroll.ensure_control_visible(card)
		# The group label lives inside the scroll box; landing on the first
		# row must also reveal it, otherwise the header stays scrolled away.
		var header: Control = _group_header_for(panel, cursor)
		if header != null and header.visible:
			scroll.ensure_control_visible(header)


func _group_header_for(panel: Dictionary, cursor: int) -> Control:
	var entries: Array = panel["entries"]
	if cursor < 0 or cursor >= entries.size():
		return null
	var group := str(entries[cursor].get("entry_group", "pitch"))
	var list: Array = []
	var header_key := ""
	if group == "bench":
		list = panel["bench_entries"]
		header_key = "bench_header"
	elif group == "reserve":
		list = panel["reserve_entries"]
		header_key = "reserve_header"
	else:
		return null
	var position := list.find(cursor)
	if position < 0 or position >= 4:
		return null
	return panel[header_key]


func _collapse_drawer(panel: Dictionary) -> void:
	var active_tween: Tween = panel.get("drawer_tween", null)
	if active_tween != null and active_tween.is_valid():
		active_tween.kill()
	panel["drawer_t"] = 0.0
	panel["drawer_open"] = false
	var scroll: ScrollContainer = panel["bench_scroll"]
	if scroll != null:
		scroll.scroll_vertical = 0
	# The drawer opens whenever the cursor sits on a bench player, so returning
	# to SQUAD must put the cursor back on the pitch to keep it collapsed.
	var entries: Array = panel["entries"]
	var cursor := int(panel["cursor"])
	if cursor >= 0 and cursor < entries.size() \
			and not bool(entries[cursor].get("active", false)):
		var pitch_entries: Array = panel["pitch_entries"]
		if not pitch_entries.is_empty():
			panel["cursor"] = int(pitch_entries[0])


func _animate_drawer(panel: Dictionary, open: bool) -> void:
	var active_tween: Tween = panel.get("drawer_tween", null)
	if active_tween != null and active_tween.is_valid():
		active_tween.kill()
	var target := 1.0 if open else 0.0
	var current := clampf(float(panel["drawer_t"]), 0.0, 1.0)
	if is_equal_approx(current, target):
		panel["drawer_t"] = target
		_layout()
		return
	var tween := create_tween()
	panel["drawer_tween"] = tween
	tween.tween_method(_set_drawer_t.bind(int(panel["team_id"])),
		current, target, 0.24).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


func _set_drawer_t(value: float, team_id: int) -> void:
	var panel_index := _panel_index_for_team(team_id)
	if panel_index < 0:
		return
	_panels[panel_index]["drawer_t"] = clampf(value, 0.0, 1.0)
	_layout()


func _refresh_header(panel: Dictionary) -> void:
	var header: GamePlanHeader = panel["header"]
	var entries: Array = panel["entries"]
	var cursor := int(panel["cursor"])
	var held := int(panel["held"])
	var primary: Dictionary = {}
	var secondary: Dictionary = {}
	if cursor >= 0 and cursor < entries.size():
		primary = entries[cursor]
	if held >= 0 and held < entries.size() and held != cursor:
		secondary = entries[held]
	header.set_players(primary, secondary, _team_colors.get(int(panel["team_id"]), Color(0.3, 0.4, 0.8)))
	var details: GamePlanDetails = panel["details"]
	details.set_player(primary, _team_colors.get(int(panel["team_id"]), Color(0.3, 0.4, 0.8)))
	details.set_page(int(panel.get("details_page", 0)))
	details.queue_redraw()


func _build_cards(panel: Dictionary, pitch_entries: Array, preview: Dictionary = {}) -> Array:
	var pitch_rect: Rect2 = panel["pitch_rect"]
	var entries: Array = panel["entries"]
	if pitch_rect.size.x <= 2.0 or pitch_rect.size.y <= 2.0:
		return []
	var card_w := clampf(pitch_rect.size.x * 0.10, 54.0, 86.0)
	var photo_h := clampf(card_w * 0.62, 34.0, 52.0)
	var badge_h := maxf(14.0, card_w * 0.24)
	var name_h := maxf(16.0, card_w * 0.24)
	var bar_h := clampf(card_w * 0.07, 4.0, 6.0)
	var gap := 1.0
	var card_h := photo_h + badge_h + name_h + bar_h + gap * 3.0
	var cards: Array = []
	var points: Dictionary = panel["entry_points"]
	for index in pitch_entries:
		var entry: Dictionary = entries[index]
		var display: Dictionary = preview.get(index, {})
		var role := str(display.get("role", entry.get("role", "CM")))
		var position: Vector2 = display.get("database_position", entry.get("position", Vector2.ZERO))
		var shown := position
		if role == "GK":
			shown.x = -0.74
			shown.y = 0.0
		else:
			if role in ["CB", "LB", "RB", "LWB", "RWB", "SW"]:
				shown.x = -0.40
			else:
				shown.x *= 0.82 if shown.x < 0.0 else 0.68
			shown.y = clampf(shown.y * 0.80, -0.68, 0.68)
		var depth := shown.x * 0.5 + 0.5
		var side := shown.y * 0.5 + 0.5
		var anchor := Vector2((1.0 - side) * pitch_rect.size.x, (1.0 - depth) * pitch_rect.size.y)
		var x := clampf(anchor.x - card_w * 0.5, 0.0, pitch_rect.size.x - card_w)
		var y := clampf(anchor.y - card_h * 0.5, 0.0, pitch_rect.size.y - card_h)
		var rect := Rect2(Vector2(x, y), Vector2(card_w, card_h))
		var photo := Rect2(Vector2(x, y), Vector2(card_w, photo_h))
		var plate_w := clampf(card_w * 0.78, 44.0, 68.0)
		var role_rect := Rect2(Vector2(x + (card_w - plate_w) * 0.5, y + photo_h + gap),
			Vector2(plate_w, badge_h))
		var name_rect := Rect2(Vector2(x, role_rect.end.y + gap), Vector2(card_w, name_h))
		var bar_rect := Rect2(Vector2(x, name_rect.end.y + gap), Vector2(card_w, bar_h))
		cards.append({
			"entry_index": index,
			"entry": entry,
			"display_role": role,
			"rect": rect,
			"photo": photo,
			"role": role_rect,
			"name": name_rect,
			"bar": bar_rect,
			"photo_texture": UiAssets.player_face(int(entry.get("tm_id", 0))),
		})
		points[index] = pitch_rect.position + rect.get_center()
	panel["entry_points"] = points
	return cards


func _scheme_preview(panel: Dictionary) -> Dictionary:
	var pitch_entries: Array = panel["pitch_entries"]
	if pitch_entries.is_empty():
		return {}
	var entries: Array = panel["entries"]
	var scheme_cursor := int(panel["scheme_cursor"])
	if not formation_source.is_empty():
		var source: Dictionary = formation_source[clampi(scheme_cursor, 0,
			formation_source.size() - 1)]
		var layout: Array = source.get("entries", [])
		var career_preview: Dictionary = {}
		for offset in mini(layout.size(), pitch_entries.size()):
			var position: Vector2 = (layout[offset] as Dictionary).get("position",
				Vector2.ZERO)
			career_preview[int(pitch_entries[offset])] = {
				"role": str((layout[offset] as Dictionary).get("role", "CM")),
				"position": position,
				"database_position": position,
			}
		return career_preview
	var candidates: Array = []
	for index in pitch_entries:
		var entry: Dictionary = entries[index]
		candidates.append({
			"slot": index,
			"role": str(entry.get("role", "CM")),
			"position": entry.get("position", Vector2.ZERO),
		})
	var assignment := TacticalSchemes.assign(candidates, scheme_cursor)
	var preview: Dictionary = {}
	for offset in mini(assignment.size(), candidates.size()):
		preview[int(candidates[offset]["slot"])] = assignment[offset]
	return preview


func _team_strength(entries: Array, pitch_entries: Array) -> int:
	var total := 0
	var count := 0
	for index in pitch_entries:
		var rating := int(entries[index].get("rating", -1))
		if rating < 0:
			continue
		total += rating
		count += 1
	if count <= 0:
		return -1
	return int(round(float(total) / float(count)))


func _drawer_content_height(panel: Dictionary, u: float) -> float:
	var card_h := clampf(size.y * 0.086, 64.0, 94.0)
	var header_h := maxf(18.0, size.y * 0.020)
	var margin := maxf(8.0, 10.0 * u)
	var bench_rows := int(ceil(float((panel["bench_entries"] as Array).size()) / 4.0))
	var content := margin * 2.0 + header_h + 4.0
	if bench_rows > 0:
		content += card_h * float(bench_rows) + 8.0 * float(bench_rows - 1)
	if mode != "match":
		var reserve_rows := int(ceil(float((panel["reserve_entries"] as Array).size()) / 4.0))
		if reserve_rows > 0:
			content += 5.0 + 4.0 + header_h + 4.0 + card_h * float(reserve_rows) \
				+ 8.0 * float(reserve_rows - 1)
	return content


func _rebuild_drawer(panel: Dictionary) -> void:
	var tab := int(panel["tab"])
	var bench_scroll: ScrollContainer = panel["bench_scroll"]
	var scheme_grid: GridContainer = panel["scheme_grid"]
	var role_grid: Control = panel["role_grid"]
	bench_scroll.visible = tab == TAB_SQUAD
	scheme_grid.visible = tab == TAB_FORMATIONS
	role_grid.visible = tab == TAB_ROLES
	(panel["scheme_header"] as Control).visible = tab == TAB_FORMATIONS
	(panel["role_header"] as Control).visible = tab == TAB_ROLES
	if tab == TAB_SQUAD:
		_rebuild_bench(panel)
	elif tab == TAB_FORMATIONS:
		_refresh_scheme_cards(panel)
	else:
		_refresh_role_tiles(panel)


func _rebuild_bench(panel: Dictionary) -> void:
	var entries: Array = panel["entries"]
	var bench_entries: Array = panel["bench_entries"]
	var reserve_entries: Array = panel["reserve_entries"]
	var points: Dictionary = panel["entry_points"]
	var drawer_rect: Rect2 = panel["drawer_rect"]
	var open := bool(panel["drawer_open"])
	var team_id := int(panel["team_id"])
	var cursor := int(panel["cursor"])
	var held := int(panel["held"])
	var bench_header: Label = panel["bench_header"]
	var reserve_header: Label = panel["reserve_header"]
	var bench_grid: GridContainer = panel["bench_grid"]
	var reserve_grid: GridContainer = panel["reserve_grid"]
	for grid in [bench_grid, reserve_grid]:
		for child in grid.get_children():
			child.queue_free()
	panel["bench_cards"] = {}

	_update_bench_headers(panel)
	bench_header.visible = true
	reserve_header.visible = open and mode != "match" and not reserve_entries.is_empty()
	var reserve_rule: Control = panel["reserve_rule"]
	reserve_rule.visible = reserve_header.visible

	var card_h := clampf(size.y * 0.086, 64.0, 94.0)
	var header_h := maxf(18.0, size.y * 0.020)
	var visible_bench: Array = bench_entries
	if not open and visible_bench.size() > 4:
		visible_bench = visible_bench.slice(0, 4)
	for row in visible_bench.size():
		var index := int(visible_bench[row])
		var entry: Dictionary = entries[index]
		var card := BenchCard.new()
		card.custom_minimum_size = Vector2(40, card_h)
		card.setup(entry, index, bool(panel["editable"]) and _entry_selectable(entry))
		card.set_state(cursor == index, held == index)
		card.activated.connect(_on_entry_pressed.bind(team_id, index))
		card.mouse_entered.connect(_on_entry_mouse_entered.bind(team_id, index))
		bench_grid.add_child(card)
		(panel["bench_cards"] as Dictionary)[index] = card
		var col := row % 4
		var grid_row := row / 4
		points[index] = drawer_rect.position + Vector2(
			drawer_rect.size.x * 0.125 + drawer_rect.size.x * 0.25 * col,
			header_h + card_h * float(grid_row) + card_h * 0.5)
	if open and mode != "match":
		for row in reserve_entries.size():
			var index := int(reserve_entries[row])
			var entry: Dictionary = entries[index]
			var card := BenchCard.new()
			card.custom_minimum_size = Vector2(40, card_h)
			card.setup(entry, index, bool(panel["editable"]) and _entry_selectable(entry))
			card.set_state(cursor == index, held == index)
			card.activated.connect(_on_entry_pressed.bind(team_id, index))
			card.mouse_entered.connect(_on_entry_mouse_entered.bind(team_id, index))
			reserve_grid.add_child(card)
			(panel["bench_cards"] as Dictionary)[index] = card
			var col := row % 4
			var grid_row := row / 4
			var reserve_y: float = header_h * 2.0 \
				+ card_h * ceil(float(bench_entries.size()) / 4.0) + card_h * 0.5 \
				+ card_h * float(grid_row)
			points[index] = drawer_rect.position + Vector2(
				drawer_rect.size.x * 0.125 + drawer_rect.size.x * 0.25 * col, reserve_y)
	panel["entry_points"] = points


func _update_bench_headers(panel: Dictionary) -> void:
	var bench_entries: Array = panel["bench_entries"]
	var reserve_entries: Array = panel["reserve_entries"]
	var bench_header: Label = panel["bench_header"]
	var reserve_header: Label = panel["reserve_header"]
	if mode == "match":
		var team_data: Dictionary = panel.get("team_data", {})
		var pending_count := (panel.get("pending", []) as Array).size()
		bench_header.text = UiText.t("plan.bench_header_subs", {
			"count": bench_entries.size(),
			"used": int(team_data.get("substitutions", 0)) + pending_count,
			"max": int(team_data.get("max_substitutions", 5)),
		})
	else:
		bench_header.text = UiText.t("plan.bench_header", {"count": bench_entries.size()})
	reserve_header.text = UiText.t("plan.reserve_header", {"count": reserve_entries.size()})


func _update_scheme_header(panel: Dictionary) -> void:
	var committed := int(panel["committed_scheme"])
	var page := int(panel["scheme_page"])
	var page_count := maxi(1, int(ceil(float(_formation_count()) / 3.0)))
	var scheme_label := UiText.t("plan.formation_custom")
	if committed >= 0:
		scheme_label = _formation_label(committed)
	(panel["scheme_header"] as Label).text = UiText.t("plan.formation_header", {
		"scheme": scheme_label,
		"page": page + 1,
		"total": page_count,
	})


func _refresh_scheme_cards(panel: Dictionary) -> void:
	var committed := _detect_committed_scheme(panel)
	panel["committed_scheme"] = committed
	var focused := int(panel["tab"]) == TAB_FORMATIONS
	var cursor := int(panel["scheme_cursor"])
	var page := cursor / 3
	panel["scheme_page"] = page
	var page_count := maxi(1, int(ceil(float(_formation_count()) / 3.0)))
	var rail: SchemeRail = panel["scheme_rail"]
	rail.page = page
	rail.page_count = page_count
	rail.queue_redraw()
	_update_scheme_header(panel)
	for index in (panel["scheme_cards"] as Array).size():
		var card: SchemeCard = (panel["scheme_cards"] as Array)[index]
		card.visible = index / 3 == page
		card.selected = index == committed
		card.focused = focused and index == cursor
		card.queue_redraw()


func _detect_committed_scheme(panel: Dictionary) -> int:
	if not formation_source.is_empty():
		for index in formation_source.size():
			if str((formation_source[index] as Dictionary).get("id", "")) == formation_id:
				return index
		return -1
	var entries: Array = panel["entries"]
	var formation: Array = []
	for entry in entries:
		if not bool(entry.get("active", false)):
			continue
		formation.append({
			"role": str(entry.get("role", "CM")),
			"position": entry.get("position", Vector2.ZERO),
		})
	if formation.size() != Formation.SLOT_COUNT:
		return -1
	return TacticalSchemes.match_scheme(formation)


func _refresh_role_tiles(panel: Dictionary) -> void:
	for row_index in (panel["role_tiles"] as Array).size():
		var tile: RoleTile = (panel["role_tiles"] as Array)[row_index]
		var role := int(TEAM_ROLE_ROWS[row_index]["role"])
		tile.title = _role_title(row_index)
		tile.player_name = _role_player_name(panel, role)
		tile.assigned = _role_player_name(panel, role) != "-"
		tile.focused = int(panel["tab"]) == TAB_ROLES and not bool(panel["role_picking"]) \
			and row_index == int(panel["role_cursor"])
		tile.queue_redraw()


func _role_player_name(panel: Dictionary, role: int) -> String:
	var team_id := int(panel["team_id"])
	var team_data: Dictionary = panel.get("team_data", {})
	if mode == "match":
		var local_roles: Dictionary = _plan_roles.get(team_id, {})
		if local_roles.has(role):
			var local_index := _find_entry_by_id(panel, int(local_roles[role]))
			if local_index >= 0:
				return str((panel["entries"] as Array)[local_index].get("name", ""))
		for entry in team_data.get("roles", []):
			if int(entry.get("role", -1)) == role:
				var name := str(entry.get("name", ""))
				return name if not name.is_empty() else "-"
	elif mode == "demo":
		var roles: Array = team_data.get("roles", [])
		if role >= 0 and role < roles.size():
			var slot := int(roles[role])
			var players: Array = team_data.get("players", [])
			if slot >= 0 and slot < players.size():
				return str(players[slot].get("name", "-"))
	else:
		var lineup: MatchLineup = _lineups.get(team_id)
		if lineup != null:
			var slot := lineup.role_slot(role)
			if slot >= 0 and slot < lineup.lineup.size():
				var player := lineup.player_by_id(lineup.lineup[slot])
				if not player.is_empty():
					var last := str(player.get("lastname", "")).strip_edges()
					if last.is_empty():
						last = str(player.get("name", "-"))
					return last
	return "-"


func _authoritative_pending(team_id: int) -> Array:
	var result: Array = []
	if mode != "match" or runtime == null:
		return result
	if runtime.has_method("get_pending_substitutions"):
		for pair in runtime.get_pending_substitutions():
			if typeof(pair) == TYPE_DICTIONARY and int(pair.get("team", -1)) == team_id:
				result.append(pair)
	return result


func _refresh_tabs(panel: Dictionary) -> void:
	var tabs: UiTabBar = panel["tabs"]
	if tabs != null:
		tabs.select_tab(int(panel["tab"]), false)


func _on_tab_bar_selected(tab: int, team_id: int) -> void:
	_on_tab_pressed(team_id, tab)


func _refresh_hints(panel: Dictionary) -> void:
	var hints: UiHintsBar = panel["hints"]
	if hints == null:
		return
	hints.visible = bool(panel["editable"]) and not bool(panel["ready"])
	if not hints.visible:
		return
	hints.setup(_hints_for(panel))
	var panel_control: Control = panel["control"]
	hints.size = Vector2(panel_control.size.x, hints.size.y)


func _hints_for(panel: Dictionary) -> Array:
	var tab := int(panel["tab"])
	var gamepad := _gamepad_hints_active()
	var back_label := UiText.t("plan.hint.close") if not formation_source.is_empty() \
		else UiText.t("plan.hint.ready")
	var tabs: Array = ["LB", "RB"] if gamepad else ["Q", "E"]
	var accept: Array = ["A"] if gamepad else ["ENTER"]
	var details: Array = ["Y"] if gamepad else ["R"]
	var back: Array = ["B"] if gamepad else ["ESC"]
	if bool(panel["details_open"]):
		return [
			{"keys": tabs, "label": UiText.t("plan.hint.page")},
			{"keys": back, "label": UiText.t("hints.back")},
		]
	if tab == TAB_FORMATIONS:
		return [
			{"keys": tabs, "label": UiText.t("hints.tabs")},
			{"keys": accept, "label": UiText.t("plan.hint.apply")},
			{"keys": back, "label": back_label},
		]
	if tab == TAB_ROLES:
		return [
			{"keys": tabs, "label": UiText.t("hints.tabs")},
			{"keys": accept, "label": UiText.t("plan.hint.pick")},
			{"keys": back, "label": back_label},
		]
	return [
		{"keys": tabs, "label": UiText.t("hints.tabs")},
		{"keys": accept, "label": UiText.t("hints.select")},
		{"keys": details, "label": UiText.t("plan.hint.details")},
		{"keys": back, "label": back_label},
	]


func _gamepad_hints_active() -> bool:
	var nav := get_node_or_null("/root/UiNav")
	return nav != null and bool(nav.using_gamepad())


func _on_device_changed(_gamepad: bool) -> void:
	if not is_open():
		return
	refresh_hints()


func refresh_hints() -> void:
	for panel in _panels:
		_refresh_hints(panel)


func _refresh_ready(panel: Dictionary) -> void:
	var overlay: ReadyOverlay = panel["ready_overlay"]
	overlay.visible = bool(panel["ready"])
	overlay.queue_redraw()
	var crest: ReadyOverlay = panel["crest_overlay"]
	crest.visible = _show_crest(panel) and not bool(panel["ready"])
	crest.queue_redraw()
	var hints: UiHintsBar = panel["hints"]
	hints.visible = bool(panel["editable"]) and not bool(panel["ready"])


func _crest_texture(team_id: int) -> Texture2D:
	if mode == "demo":
		return null
	var team: Dictionary = ShellState.home_team if team_id == 0 else ShellState.away_team
	if team.is_empty():
		var package: Dictionary = ShellState.match_package
		team = package.get("home" if team_id == 0 else "away", {})
		if team.is_empty():
			return null
		return UiAssets.package_crest(team)
	return UiAssets.usable_texture(UiAssets.team_logo(team))


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------

func _panel_for_keyboard() -> int:
	for panel in _panels:
		var team_id := int(panel["team_id"])
		for controller in ShellState.controllers:
			if not (controller is Dictionary):
				continue
			if str(controller.get("kind", "keyboard")) == "keyboard" \
					and _side_team(controller) == team_id:
				return _panels.find(panel)
	if _human_teams.size() == 1:
		return _panel_index_for_team(int(_human_teams[0]))
	return -1


func _panel_for_device(device: int) -> int:
	for panel in _panels:
		var team_id := int(panel["team_id"])
		for controller in ShellState.controllers:
			if not (controller is Dictionary):
				continue
			if str(controller.get("kind", "")) == "gamepad" \
					and int(controller.get("device", -1)) == device \
					and _side_team(controller) == team_id:
				return _panels.find(panel)
	if _human_teams.size() == 1:
		return _panel_index_for_team(int(_human_teams[0]))
	return -1


func _side_team(controller: Dictionary) -> int:
	return 1 if str(controller.get("side", "home")) == "away" else 0


func _handle_panel(panel_index: int, direction: Vector2i, accept: bool, back: bool) -> bool:
	if not _plan_synced:
		return false
	if panel_index < 0 or panel_index >= _panels.size():
		return false
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]):
		return false
	if bool(panel["ready"]):
		if back and local_two_player:
			_unready_panel(panel)
			return true
		return true
	if bool(panel["details_open"]):
		if back or accept:
			_toggle_details(panel_index)
			return true
		return true

	var tab := int(panel["tab"])
	var career := not formation_source.is_empty()
	if tab == TAB_SQUAD:
		if back:
			if int(panel["held"]) != -1:
				panel["held"] = -1
				_refresh_panel(panel)
				set_status(UiText.t("plan.status.selection_cleared"), 1500)
				return true
			if career:
				close_requested.emit()
				return true
			_ready_panel(panel)
			return true
		if accept:
			if int(panel["cursor"]) >= 0:
				_press_entry(panel_index, int(panel["cursor"]))
			return true
		if direction != Vector2i.ZERO:
			var next := _navigate_entry(panel, direction)
			if next >= 0:
				panel["cursor"] = next
				_refresh_panel(panel)
				_layout()
				return true
		return false

	if tab == TAB_FORMATIONS:
		if back:
			if career:
				close_requested.emit()
				return true
			_ready_panel(panel)
			return true
		if accept:
			_commit_scheme(panel)
			return true
		if direction != Vector2i.ZERO:
			_move_scheme_cursor(panel, direction)
			return true
		return true

	if tab == TAB_ROLES:
		if bool(panel["role_picking"]):
			if back:
				panel["role_picking"] = false
				_refresh_panel(panel)
				return true
			if accept:
				_confirm_role_pick(panel)
				return true
			if direction != Vector2i.ZERO:
				var next := _find_next_entry(panel, int(panel["cursor"]), direction, true)
				if next >= 0:
					panel["cursor"] = next
					_refresh_panel(panel)
				return true
			return true
		if back:
			if career:
				close_requested.emit()
				return true
			_ready_panel(panel)
			return true
		if accept:
			_start_role_picking(panel)
			return true
		if direction != Vector2i.ZERO:
			_move_role_cursor(panel, direction)
			return true
		return true
	return false


func _set_section(panel: Dictionary, section: int) -> void:
	# Compatibility hook for the UI lab, which still speaks the old section ids.
	match section:
		0:
			panel["tab"] = TAB_FORMATIONS
		2:
			panel["tab"] = TAB_ROLES
		_:
			panel["tab"] = TAB_SQUAD
	panel["held"] = -1
	panel["role_picking"] = false
	if int(panel["tab"]) == TAB_SQUAD:
		_collapse_drawer(panel)
	_refresh_panel(panel)
	_layout()


func _switch_tab(panel_index: int, delta: int) -> bool:
	if panel_index < 0 or panel_index >= _panels.size():
		return false
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]):
		return false
	if bool(panel["details_open"]):
		panel["details_page"] = posmod(int(panel.get("details_page", 0)) + delta,
			GamePlanDetails.PAGES.size())
		_refresh_panel(panel)
		return true
	var next := wrapi(int(panel["tab"]) + delta, 0, TAB_NAMES.size())
	panel["tab"] = next
	panel["held"] = -1
	panel["role_picking"] = false
	if next == TAB_FORMATIONS:
		var committed := int(panel["committed_scheme"])
		panel["scheme_cursor"] = committed if committed >= 0 else 0
	elif next == TAB_ROLES:
		panel["role_cursor"] = clampi(int(panel["role_cursor"]), 0, TEAM_ROLE_ROWS.size() - 1)
	else:
		_collapse_drawer(panel)
	_refresh_panel(panel)
	_layout()
	return true


func _toggle_details(panel_index: int) -> bool:
	if panel_index < 0 or panel_index >= _panels.size():
		return false
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]):
		return false
	if int(panel["tab"]) != TAB_SQUAD and not bool(panel["details_open"]):
		return false
	var details: GamePlanDetails = panel["details"]
	if bool(panel["details_open"]):
		panel["details_open"] = false
		_refresh_panel(panel)
		_layout()
		details.visible = true
		_animate_details(details, false)
	else:
		panel["details_page"] = 0
		panel["details_open"] = true
		_refresh_panel(panel)
		_layout()
		_animate_details(details, true)
	return true


func _animate_details(details: GamePlanDetails, opening: bool) -> void:
	details.pivot_offset = details.size * 0.5
	var transition := get_node_or_null("/root/UiTransition")
	if transition == null or bool(transition.get("instant")):
		details.modulate.a = 1.0
		details.scale = Vector2.ONE
		details.visible = opening
		return
	if opening:
		details.modulate.a = 0.0
		details.scale = Vector2.ONE * 0.97
		var tween := create_tween().set_parallel(true)
		tween.tween_property(details, "modulate:a", 1.0, 0.18)
		tween.tween_property(details, "scale", Vector2.ONE, 0.18) \
			.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		return
	var tween := create_tween().set_parallel(true)
	tween.tween_property(details, "modulate:a", 0.0, 0.14)
	tween.tween_property(details, "scale", Vector2.ONE * 0.97, 0.14)
	await tween.finished
	if is_inside_tree() and not _details_open_for(details):
		details.visible = false
	details.modulate.a = 1.0
	details.scale = Vector2.ONE


func _details_open_for(details: Control) -> bool:
	for panel in _panels:
		if panel["details"] == details:
			return bool(panel["details_open"])
	return false


func _on_tab_pressed(team_id: int, tab: int) -> void:
	var panel_index := _panel_index_for_team(team_id)
	if panel_index < 0:
		return
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]):
		return
	panel["tab"] = tab
	panel["held"] = -1
	panel["role_picking"] = false
	if tab == TAB_FORMATIONS:
		var committed := _detect_committed_scheme(panel)
		panel["scheme_cursor"] = committed if committed >= 0 else 0
	elif tab == TAB_SQUAD:
		_collapse_drawer(panel)
	_refresh_panel(panel)
	_layout()


func _on_card_clicked(panel_index: int, entry_index: int) -> void:
	if panel_index < 0 or panel_index >= _panels.size():
		return
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]):
		return
	if int(panel["tab"]) == TAB_ROLES:
		if not bool(panel["role_picking"]):
			return
		panel["cursor"] = entry_index
		_confirm_role_pick(panel)
		return
	if int(panel["tab"]) != TAB_SQUAD:
		return
	panel["cursor"] = entry_index
	_press_entry(panel_index, entry_index)


func _on_entry_pressed(team_id: int, entry_index: int) -> void:
	var panel_index := _panel_index_for_team(team_id)
	if panel_index < 0:
		return
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]):
		return
	panel["cursor"] = entry_index
	_press_entry(panel_index, entry_index)


func _on_scheme_clicked(event: InputEvent, team_id: int, scheme_index: int) -> void:
	if not (event is InputEventMouseButton):
		return
	var mouse := event as InputEventMouseButton
	if mouse.button_index != MOUSE_BUTTON_LEFT or not mouse.pressed:
		return
	var panel_index := _panel_index_for_team(team_id)
	if panel_index < 0:
		return
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]):
		return
	panel["scheme_cursor"] = scheme_index
	_commit_scheme(panel)


# Wheel over the formation cards pages them like the rail does.
func _on_scheme_wheel(event: InputEvent, team_id: int, scheme_index: int) -> void:
	if not (event is InputEventMouseButton):
		return
	var mouse := event as InputEventMouseButton
	if not mouse.pressed:
		return
	var delta := 0
	if mouse.button_index == MOUSE_BUTTON_WHEEL_UP:
		delta = -3
	elif mouse.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		delta = 3
	if delta == 0:
		return
	var panel_index := _panel_index_for_team(team_id)
	if panel_index < 0:
		return
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]):
		return
	panel["scheme_cursor"] = clampi(scheme_index + delta, 0, _formation_count() - 1)
	_refresh_panel(panel)
	mouse.accept_event()


func _on_role_clicked(event: InputEvent, team_id: int, row_index: int) -> void:
	if not (event is InputEventMouseButton):
		return
	var mouse := event as InputEventMouseButton
	if mouse.button_index != MOUSE_BUTTON_LEFT or not mouse.pressed:
		return
	var panel_index := _panel_index_for_team(team_id)
	if panel_index < 0:
		return
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]):
		return
	panel["role_cursor"] = row_index
	_start_role_picking(panel)


func _on_card_hovered(panel_index: int, entry_index: int) -> void:
	_hover_entry(panel_index, entry_index)


func _on_entry_hovered(team_id: int, entry_index: int) -> void:
	_hover_entry(_panel_index_for_team(team_id), entry_index)


func _on_entry_mouse_entered(team_id: int, entry_index: int) -> void:
	# A rebuilt card re-emits mouse_entered under a stationary mouse; ignore that
	# but keep hover working once the pointer actually moved to another card.
	if get_global_mouse_position() == _hover_guard_pos:
		return
	_on_entry_hovered(team_id, entry_index)


func _hover_entry(panel_index: int, entry_index: int) -> void:
	if not _plan_synced:
		return
	if panel_index < 0 or panel_index >= _panels.size():
		return
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]) or bool(panel["details_open"]):
		return
	var entries: Array = panel["entries"]
	if entry_index < 0 or entry_index >= entries.size() \
			or not _entry_selectable(entries[entry_index]):
		return
	var tab := int(panel["tab"])
	if tab != TAB_SQUAD and not (tab == TAB_ROLES and bool(panel["role_picking"])):
		return
	if int(panel["cursor"]) == entry_index:
		return
	panel["cursor"] = entry_index
	_refresh_panel(panel)
	_layout()


func _on_scheme_hovered(team_id: int, scheme_index: int) -> void:
	var panel_index := _panel_index_for_team(team_id)
	if panel_index < 0:
		return
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]) or bool(panel["details_open"]):
		return
	if int(panel["tab"]) != TAB_FORMATIONS or int(panel["scheme_cursor"]) == scheme_index:
		return
	panel["scheme_cursor"] = scheme_index
	_refresh_panel(panel)


func _on_role_hovered(team_id: int, row_index: int) -> void:
	var panel_index := _panel_index_for_team(team_id)
	if panel_index < 0:
		return
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]) or bool(panel["details_open"]):
		return
	if int(panel["tab"]) != TAB_ROLES or bool(panel["role_picking"]):
		return
	panel["role_cursor"] = row_index
	var role := int(TEAM_ROLE_ROWS[row_index]["role"])
	var lineup: MatchLineup = _lineups.get(team_id)
	if lineup != null:
		var slot := lineup.role_slot(role)
		if slot >= 0 and slot < lineup.lineup.size():
			var index := _find_entry_by_id(panel, int(lineup.lineup[slot]))
			if index >= 0:
				panel["cursor"] = index
	_refresh_panel(panel)


func _press_entry(panel_index: int, entry_index: int) -> void:
	if not _plan_synced:
		return
	var panel: Dictionary = _panels[panel_index]
	if not bool(panel["editable"]) or bool(panel["ready"]):
		return
	var entries: Array = panel["entries"]
	if entry_index < 0 or entry_index >= entries.size():
		return
	var entry: Dictionary = entries[entry_index]
	if not _entry_selectable(entry):
		if bool(entry.get("left_pitch", false)):
			set_status(UiText.t("plan.status.left_pitch",
				{"player": UiText.ltr_isolate(str(entry.get("name", "")))}))
		else:
			set_status(UiText.t("plan.status.player_unavailable"))
		return
	if not bool(entry.get("available", true)):
		set_status(UiText.t("plan.status.named_unavailable",
			{"player": UiText.ltr_isolate(str(entry.get("name", "")))}), 3000)
		return
	if int(panel["held"]) == -1:
		panel["held"] = entry_index
		_refresh_panel(panel)
		set_status(UiText.t("plan.status.selected_player",
			{"player": UiText.ltr_isolate(str(entry.get("name", "")))}), 60000)
		return
	if int(panel["held"]) == entry_index:
		panel["held"] = -1
		_refresh_panel(panel)
		set_status(UiText.t("plan.status.selection_cleared"), 1500)
		return
	var first_index := int(panel["held"])
	var first: Dictionary = entries[first_index]
	panel["held"] = -1
	# After the pair action the pointer must stay on the player picked first.
	panel["cursor_id"] = int(first.get("id", -1))
	if mode == "match":
		_match_pair(panel, first, entry)
	else:
		_lineup_swap(panel, first, entry)
	# The action branches refresh the panel; only a refused/no-op path leaves the
	# pending cursor id for us to apply here.
	if int(panel.get("cursor_id", -1)) >= 0:
		_refresh_panel(panel)


func _plan_net_client() -> bool:
	return mode == "match" and runtime != null \
		and runtime.has_method("is_net_client") and bool(runtime.is_net_client())


func _plan_mark_edited() -> void:
	_plan_dirty = true


func _match_pair(panel: Dictionary, first: Dictionary, second: Dictionary) -> void:
	if not _plan_synced:
		return
	var team_id := int(panel["team_id"])
	var on: Dictionary = _plan_on.get(team_id, {})
	var first_on := on.has(int(first.get("id", -1))) \
		and not bool(first.get("left_pitch", false))
	var second_on := on.has(int(second.get("id", -1))) \
		and not bool(second.get("left_pitch", false))
	if first_on and second_on:
		_plan_swap_entries(panel, first, second)
		return
	if first_on != second_on:
		_plan_substitute_entry(panel, first if first_on else second,
			second if first_on else first)
		return
	_swap_bench_order(panel, first, second)


func _plan_swap_entries(panel: Dictionary, first: Dictionary, second: Dictionary) -> void:
	var team_id := int(panel["team_id"])
	var overrides: Dictionary = (_plan_positions.get(team_id, {}) as Dictionary).duplicate()
	overrides[int(second.get("id", -1))] = {
		"role": str(first.get("role", "CM")),
		"position": first.get("position", Vector2.ZERO),
	}
	overrides[int(first.get("id", -1))] = {
		"role": str(second.get("role", "CM")),
		"position": second.get("position", Vector2.ZERO),
	}
	_plan_positions[team_id] = overrides
	var places: Dictionary = (_plan_place.get(team_id, {}) as Dictionary).duplicate()
	var first_id := int(first.get("id", -1))
	var second_id := int(second.get("id", -1))
	var first_place := int(places.get(first_id, first_id))
	places[first_id] = int(places.get(second_id, second_id))
	places[second_id] = first_place
	_plan_place[team_id] = places
	_plan_mark_edited()
	set_status(UiText.t("plan.status.swapped_positions", {
		"a": UiText.ltr_isolate(str(first.get("name", ""))),
		"b": UiText.ltr_isolate(str(second.get("name", ""))),
	}), 4000)
	_refresh_panel(panel)


func _plan_departures(panel: Dictionary) -> Array:
	var result: Array = []
	if not _plan_on.has(int(panel["team_id"])):
		return result
	var on: Dictionary = _plan_on[int(panel["team_id"])]
	for entry in panel["entries"]:
		if bool(entry.get("left_pitch", false)):
			continue
		if bool(entry.get("base_active", false)) \
				and not on.has(int(entry.get("id", -1))):
			result.append(entry)
	return result


func _plan_arrivals(panel: Dictionary) -> Array:
	var result: Array = []
	if not _plan_on.has(int(panel["team_id"])):
		return result
	var on: Dictionary = _plan_on[int(panel["team_id"])]
	for entry in panel["entries"]:
		if bool(entry.get("left_pitch", false)):
			continue
		if not bool(entry.get("base_active", false)) \
				and on.has(int(entry.get("id", -1))):
			result.append(entry)
	return result


func _plan_sub_would_exceed(panel: Dictionary, out: Dictionary,
		incoming: Dictionary) -> bool:
	# How many players are expected to leave the pitch after this click:
	# a starter going off adds one, a starter coming back removes one. A chain
	# (another bench player for a shown substitute) changes neither, so it is
	# allowed at the limit; the limit only blocks a new departing player.
	var team_data: Dictionary = panel.get("team_data", {})
	var applied := int(team_data.get("substitutions", 0))
	var limit := int(team_data.get("max_substitutions", 5))
	var planned := _plan_departures(panel).size()
	var delta := 0
	if bool(out.get("base_active", false)):
		delta += 1
	if bool(incoming.get("base_active", false)):
		delta -= 1
	return applied + planned + delta > limit


func _plan_substitute_entry(panel: Dictionary, out: Dictionary, incoming: Dictionary) -> void:
	if bool(incoming.get("left_pitch", false)):
		set_status(UiText.t("plan.status.left_pitch",
			{"player": UiText.ltr_isolate(str(incoming.get("name", "")))}))
		_refresh_panel(panel)
		return
	if _plan_sub_would_exceed(panel, out, incoming):
		var team_data: Dictionary = panel.get("team_data", {})
		set_status(UiText.t("plan.status.sub_limit", {
			"used": int(team_data.get("substitutions", 0))
				+ (panel.get("pending", []) as Array).size(),
			"max": int(team_data.get("max_substitutions", 5)),
		}))
		_refresh_panel(panel)
		return
	var team_id := int(panel["team_id"])
	var overrides: Dictionary = (_plan_positions.get(team_id, {}) as Dictionary).duplicate()
	overrides[int(incoming.get("id", -1))] = {
		"role": str(out.get("role", "CM")),
		"position": out.get("position", Vector2.ZERO),
	}
	_plan_positions[team_id] = overrides
	var on: Dictionary = (_plan_on.get(team_id, {}) as Dictionary).duplicate()
	on.erase(int(out.get("id", -1)))
	on[int(incoming.get("id", -1))] = true
	_plan_on[team_id] = on
	var places: Dictionary = (_plan_place.get(team_id, {}) as Dictionary).duplicate()
	var out_id := int(out.get("id", -1))
	var in_id := int(incoming.get("id", -1))
	places[in_id] = int(places.get(out_id, out_id))
	places.erase(out_id)
	_plan_place[team_id] = places
	_plan_mark_edited()
	# The player going off takes the bench row the incoming player just left,
	# not the top of the drawer (its TeamData index would put it first).
	_plan_bench_place(panel, incoming, out)
	set_status(UiText.t("plan.status.planned_sub", {
		"out": UiText.ltr_isolate(str(out.get("name", ""))),
		"in": UiText.ltr_isolate(str(incoming.get("name", ""))),
	}), 4000)
	_refresh_panel(panel)


func _plan_bench_place(panel: Dictionary, incoming: Dictionary,
		outgoing: Dictionary) -> void:
	var entries: Array = panel["entries"]
	var order: Array = panel["bench_order"]
	var incoming_id := int(incoming.get("id", -1))
	var outgoing_id := int(outgoing.get("id", -1))
	var position := order.find(incoming_id) if not order.is_empty() else -1
	if position < 0:
		order = []
		for index in panel["bench_entries"]:
			order.append(int(entries[int(index)].get("id", -1)))
		position = order.find(incoming_id)
	var stale := order.find(outgoing_id)
	if stale >= 0 and stale != position:
		order.remove_at(stale)
		if stale < position:
			position -= 1
	if position >= 0:
		order[position] = outgoing_id
	else:
		order.append(outgoing_id)
	panel["bench_order"] = order


func _plan_scheme_entries(team_id: int, scheme: int) -> Dictionary:
	var base: Dictionary = _plan_base.get(team_id, {})
	var candidates: Array = []
	for id in base:
		candidates.append({
			"slot": int(base[id].get("slot", -1)),
			"role": str(base[id].get("role", "CM")),
			"position": base[id].get("position", Vector2.ZERO),
		})
	var assignment := TacticalSchemes.assign(candidates, scheme)
	var result: Dictionary = {}
	var index := 0
	for id in base:
		if index < assignment.size():
			result[int(id)] = {
				"role": str(assignment[index].get("role", "CM")),
				"position": assignment[index].get("database_position", Vector2.ZERO),
			}
		index += 1
	return result


func _plan_apply_scheme(panel: Dictionary, scheme_index: int) -> void:
	var team_id := int(panel["team_id"])
	var by_base := _plan_scheme_entries(team_id, scheme_index)
	if by_base.is_empty():
		return
	var overrides: Dictionary = (_plan_positions.get(team_id, {}) as Dictionary).duplicate()
	var on: Dictionary = _plan_on.get(team_id, {})
	var places: Dictionary = _plan_place.get(team_id, {})
	for id in on:
		var place := int(places.get(int(id), int(id)))
		var values: Dictionary = by_base.get(place, {})
		if values.is_empty() and by_base.has(int(id)):
			values = by_base[int(id)]
		if values.is_empty():
			continue
		overrides[int(id)] = {
			"role": str(values.get("role", "CM")),
			"position": values.get("position", Vector2.ZERO),
		}
	_plan_positions[team_id] = overrides
	_plan_scheme[team_id] = scheme_index
	_plan_mark_edited()
	set_status(UiText.t("plan.status.scheme_applied"))
	_refresh_panel(panel)


func _plan_assign_role(panel: Dictionary, role: int, player_id: int) -> void:
	var team_id := int(panel["team_id"])
	var roles: Dictionary = (_plan_roles.get(team_id, {}) as Dictionary).duplicate()
	roles[role] = player_id
	_plan_roles[team_id] = roles
	_plan_mark_edited()
	set_status(UiText.t("plan.status.role_assigned"))
	_refresh_panel(panel)


func _plan_ops_append(ops: PackedInt32Array, type: int, a: int, b: int) -> void:
	ops.append(type)
	ops.append(a)
	ops.append(b)


func _plan_player_at(pos: Dictionary, position: Vector2) -> int:
	for id in pos:
		if pos[id].get("position", Vector2.ZERO) == position:
			return int(id)
	return -1


func _flush_plan_commit(team_id: int) -> bool:
	if runtime == null or not runtime.has_method("net_commit_plan"):
		set_status(UiText.t("plan.status.commit_failed"))
		return false
	var panel: Dictionary = {}
	for candidate in _panels:
		if int(candidate["team_id"]) == team_id:
			panel = candidate
			break
	if panel.is_empty():
		return false
	var entries: Array = panel["entries"]
	var by_id: Dictionary = {}
	for entry in entries:
		by_id[int(entry.get("id", -1))] = entry
	var on: Dictionary = _plan_on.get(team_id, {})
	var leaving: Array = _plan_departures(panel)
	var arriving: Array = _plan_arrivals(panel)
	if leaving.size() != arriving.size():
		set_status(UiText.t("plan.status.commit_failed"))
		return false
	var team_data: Dictionary = panel.get("team_data", {})
	var applied := int(team_data.get("substitutions", 0))
	var limit := int(team_data.get("max_substitutions", 5))
	if applied + leaving.size() > limit:
		set_status(UiText.t("plan.status.too_many_subs",
			{"used": applied + leaving.size(), "max": limit}))
		return false
	var ops: PackedInt32Array = PackedInt32Array()
	# Cancel the host's queued subs; the net result is queued again below.
	for pair in _authoritative_pending(team_id):
		var out_slot := int(pair.get("out_slot", -1))
		if out_slot >= 0:
			_plan_ops_append(ops, 4, out_slot, 0)
	# The host formation after this commit's scheme (or its current one).
	var base: Dictionary = _plan_base.get(team_id, {})
	var pos: Dictionary = {}
	var scheme := int(_plan_scheme.get(team_id, -1))
	if scheme >= 0 and not base.is_empty():
		var by_base := _plan_scheme_entries(team_id, scheme)
		for id in by_base:
			pos[int(id)] = by_base[id]
		_plan_ops_append(ops, 1, scheme, 0)
	else:
		for id in base:
			pos[int(id)] = {
				"role": str(base[id].get("role", "CM")),
				"position": base[id].get("position", Vector2.ZERO),
			}
	for role in _plan_roles.get(team_id, {}):
		var player_id := int((_plan_roles[team_id] as Dictionary)[role])
		if by_id.has(player_id):
			_plan_ops_append(ops, 2, int(role), int(by_id[player_id].get("slot", -1)))
	var overrides: Dictionary = _plan_positions.get(team_id, {})
	var desired: Dictionary = {}
	for entry in entries:
		var id := int(entry.get("id", -1))
		if not on.has(id) or bool(entry.get("left_pitch", false)):
			continue
		if overrides.has(id):
			desired[id] = {
				"role": str(overrides[id].get("role", "CM")),
				"position": overrides[id].get("position", Vector2.ZERO),
			}
		elif pos.has(id):
			desired[id] = pos[id]
		else:
			desired[id] = {
				"role": str(entry.get("role", "CM")),
				"position": entry.get("position", Vector2.ZERO),
			}
	# A sub copies the outgoing's formation at the restart, so move the outgoing
	# to the incoming's desired spot first, then queue the sub.
	for index in arriving.size():
		var incoming: Dictionary = arriving[index]
		var outgoing: Dictionary = leaving[index]
		var in_id := int(incoming.get("id", -1))
		var out_id := int(outgoing.get("id", -1))
		if not pos.has(out_id):
			continue
		var target: Dictionary = desired[in_id]
		var target_position: Vector2 = target.get("position", Vector2.ZERO)
		if pos[out_id].get("position", Vector2.ZERO) != target_position:
			var holder := _plan_player_at(pos, target_position)
			if holder >= 0 and holder != out_id and by_id.has(holder):
				_plan_ops_append(ops, 0, int(outgoing.get("database_id", -1)),
					int(by_id[holder].get("database_id", -1)))
				var held: Dictionary = pos[holder]
				pos[holder] = pos[out_id]
				pos[out_id] = held
		_plan_ops_append(ops, 3, int(outgoing.get("slot", -1)),
			int(incoming.get("slot", -1)))
		pos[in_id] = desired[in_id]
		pos.erase(out_id)
	# Finally permute the staying starters into their desired spots.
	for entry in entries:
		var id := int(entry.get("id", -1))
		if not on.has(id) or bool(entry.get("left_pitch", false)):
			continue
		if not pos.has(id):
			continue
		var target: Dictionary = desired.get(id, pos[id])
		var target_position: Vector2 = target.get("position", Vector2.ZERO)
		if pos[id].get("position", Vector2.ZERO) == target_position:
			continue
		var holder := _plan_player_at(pos, target_position)
		if holder < 0 or holder == id or not by_id.has(holder):
			continue
		_plan_ops_append(ops, 0, int(entry.get("database_id", -1)),
			int(by_id[holder].get("database_id", -1)))
		var held: Dictionary = pos[holder]
		pos[holder] = pos[id]
		pos[id] = held
	if ops.is_empty():
		return true
	if ops.size() / 3 > 256:
		set_status(UiText.t("plan.status.plan_too_large"))
		return false
	if not bool(runtime.net_commit_plan(team_id, ops)):
		set_status(UiText.t("plan.status.commit_failed"))
		return false
	return true


func _swap_bench_order(panel: Dictionary, first: Dictionary, second: Dictionary) -> void:
	var order: Array = panel["bench_order"]
	if order.is_empty():
		for index in panel["bench_entries"]:
			var entry: Dictionary = (panel["entries"] as Array)[index]
			order.append(int(entry.get("id", -1)))
	var first_position := order.find(int(first.get("id", -1)))
	var second_position := order.find(int(second.get("id", -1)))
	if first_position < 0 or second_position < 0:
		return
	var swap: int = int(order[first_position])
	order[first_position] = order[second_position]
	order[second_position] = swap
	panel["bench_order"] = order
	_plan_mark_edited()
	set_status(UiText.t("plan.status.bench_order", {
		"a": UiText.ltr_isolate(str(first.get("name", ""))),
		"b": UiText.ltr_isolate(str(second.get("name", ""))),
	}), 4000)
	_refresh_panel(panel)


func _lineup_swap(panel: Dictionary, first: Dictionary, second: Dictionary) -> void:
	var team_id := int(panel["team_id"])
	var lineup: MatchLineup = _lineups.get(team_id)
	if lineup == null:
		return
	var first_id := int(first.get("id", -1))
	var second_id := int(second.get("id", -1))
	if lineup.swap_players(first_id, second_id):
		if network_mode:
			var net = _network_runtime()
			if net != null:
				net.net_action("planswap", team_id, first_id, second_id)
		lineup_changed.emit()
		_refresh_panel(panel)
		set_status(UiText.t("plan.status.lineup_updated"))
	else:
		set_status(lineup.error if not lineup.error.is_empty() else UiText.t("plan.status.swap_failed"))
		_refresh_panel(panel)


func _commit_scheme(panel: Dictionary) -> void:
	if not _plan_synced:
		return
	var team_id := int(panel["team_id"])
	var scheme_index := int(panel["scheme_cursor"])
	if scheme_index < 0 or scheme_index >= _formation_count():
		return
	if not formation_source.is_empty():
		var lineup: MatchLineup = _lineups.get(team_id)
		var item: Dictionary = formation_source[scheme_index]
		if lineup == null:
			return
		var entries: Array = item.get("entries", [])
		for slot in mini(entries.size(), lineup.formation.size()):
			var source: Dictionary = entries[slot]
			lineup.formation[slot]["role"] = str(source.get("role", "CM"))
			lineup.formation[slot]["position"] = source.get("position", Vector2.ZERO)
			lineup.formation[slot]["database_position"] = source.get("position", Vector2.ZERO)
		formation_id = str(item.get("id", ""))
		panel["committed_scheme"] = scheme_index
		lineup_changed.emit()
		set_status(UiText.t("plan.status.formation_applied", {"name": _formation_label(scheme_index)}), 3000)
		_refresh_panel(panel)
		return
	if mode == "prematch":
		var lineup: MatchLineup = _lineups.get(team_id)
		if lineup == null or not lineup.apply_scheme(scheme_index):
			set_status(UiText.t("plan.status.scheme_failed"))
			return
		if network_mode:
			var net = _network_runtime()
			if net != null:
				net.net_action("planscheme", team_id, scheme_index, 0)
		lineup_changed.emit()
	elif mode == "match":
		if runtime == null:
			return
		_plan_apply_scheme(panel, scheme_index)
	else:
		_apply_demo_scheme(team_id, scheme_index)
	panel["committed_scheme"] = scheme_index
	set_status(UiText.t("plan.status.formation_applied",
		{"name": TacticalSchemes.scheme_name(scheme_index)}), 3000)
	_refresh_panel(panel)


func _apply_demo_scheme(team_id: int, scheme_index: int) -> void:
	var team_data: Dictionary = _demo_teams.get(team_id, {})
	var players: Array = team_data.get("players", [])
	var active: Array = []
	for index in players.size():
		if bool(players[index].get("active", false)):
			active.append(index)
	var candidates: Array = []
	for index in active:
		candidates.append({
			"slot": index,
			"role": str(players[index].get("role", "CM")),
			"position": players[index].get("position", Vector2.ZERO),
		})
	var assignment := TacticalSchemes.assign(candidates, scheme_index)
	for offset in mini(assignment.size(), candidates.size()):
		var index := int(candidates[offset]["slot"])
		players[index]["role"] = str(assignment[offset]["role"])
		players[index]["position"] = assignment[offset]["database_position"]


func _move_scheme_cursor(panel: Dictionary, direction: Vector2i) -> void:
	var count := _formation_count()
	if count <= 0:
		return
	var cursor := int(panel["scheme_cursor"])
	var columns := 3
	var next := cursor
	if direction.x != 0:
		next = clampi(cursor + direction.x, 0, count - 1)
	elif direction.y > 0:
		next = clampi(cursor + columns, 0, count - 1)
	elif direction.y < 0:
		next = clampi(cursor - columns, 0, count - 1)
	if next == cursor:
		return
	panel["scheme_cursor"] = next
	_refresh_panel(panel)


func _move_role_cursor(panel: Dictionary, direction: Vector2i) -> void:
	var count := TEAM_ROLE_ROWS.size()
	var cursor := int(panel["role_cursor"])
	var columns := 3
	var next := cursor
	if direction.x != 0:
		next = clampi(cursor + direction.x, 0, count - 1)
	elif direction.y > 0:
		next = clampi(cursor + columns, 0, count - 1)
	elif direction.y < 0:
		next = clampi(cursor - columns, 0, count - 1)
	if next == cursor:
		return
	panel["role_cursor"] = next
	_refresh_panel(panel)


func _start_role_picking(panel: Dictionary) -> void:
	panel["role_picking"] = true
	panel["role_picking_index"] = int(panel["role_cursor"])
	var role := int(TEAM_ROLE_ROWS[int(panel["role_picking_index"])]["role"])
	var player_id := _role_player_id(panel, role)
	var target := _find_entry_by_id(panel, player_id)
	if target < 0:
		var pitch_entries: Array = panel["pitch_entries"]
		target = int(pitch_entries[0]) if not pitch_entries.is_empty() else -1
	panel["cursor"] = target
	_refresh_panel(panel)
	set_status(UiText.t("plan.status.pick_role", {"role": _role_title(int(panel["role_cursor"]))}))


func _confirm_role_pick(panel: Dictionary) -> void:
	if not _plan_synced:
		return
	if not bool(panel["role_picking"]):
		return
	var entries: Array = panel["entries"]
	var cursor := int(panel["cursor"])
	if cursor < 0 or cursor >= entries.size() or not bool(entries[cursor].get("active", false)):
		set_status(UiText.t("plan.status.pick_on_pitch"))
		return
	var role := int(TEAM_ROLE_ROWS[int(panel["role_picking_index"])]["role"])
	var entry: Dictionary = entries[cursor]
	var team_id := int(panel["team_id"])
	if mode == "prematch":
		var lineup: MatchLineup = _lineups.get(team_id)
		if lineup == null:
			return
		var slot := lineup.slot_for_player(int(entry.get("id", -1)))
		if slot < 0 or not lineup.set_role(role, slot):
			set_status(UiText.t("plan.status.role_failed"))
			return
		if network_mode:
			var net = _network_runtime()
			if net != null:
				net.net_action("planrole", team_id, role, slot)
		lineup_changed.emit()
	elif mode == "match":
		if runtime == null:
			return
		_plan_assign_role(panel, role, int(entry.get("id", -1)))
	else:
		var team_data: Dictionary = _demo_teams.get(team_id, {})
		var roles: Array = team_data.get("roles", [])
		if role >= 0 and role < roles.size():
			roles[role] = int(entry.get("slot", 0))
	panel["role_picking"] = false
	set_status(UiText.t("plan.status.role_set", {
		"role": _role_title(int(panel["role_picking_index"])),
		"player": UiText.ltr_isolate(str(entry.get("name", ""))),
	}), 3500)
	_refresh_panel(panel)


func _role_player_id(panel: Dictionary, role: int) -> int:
	var team_id := int(panel["team_id"])
	var team_data: Dictionary = panel.get("team_data", {})
	if mode == "match":
		var local_roles: Dictionary = _plan_roles.get(team_id, {})
		if local_roles.has(role):
			return int(local_roles[role])
		for entry in team_data.get("roles", []):
			if int(entry.get("role", -1)) == role:
				return int(entry.get("player_id", -1))
	elif mode == "demo":
		var roles: Array = team_data.get("roles", [])
		if role >= 0 and role < roles.size():
			var slot := int(roles[role])
			var players: Array = team_data.get("players", [])
			if slot >= 0 and slot < players.size():
				return int(players[slot].get("id", -1))
	else:
		var lineup: MatchLineup = _lineups.get(team_id)
		if lineup != null:
			var slot := lineup.role_slot(role)
			if slot >= 0 and slot < lineup.lineup.size():
				return int(lineup.lineup[slot])
	return -1


# ---------------------------------------------------------------------------
# Ready / close
# ---------------------------------------------------------------------------

func _ready_panel(panel: Dictionary) -> void:
	if not _plan_synced:
		set_status(UiText.t("plan.status.syncing"))
		return
	if not bool(panel["editable"]) or bool(panel["ready"]):
		return
	if mode == "match":
		# READY is the commit point: validate the desired lineup and send its
		# net swaps/subs. A failed check leaves the plan open for editing.
		if not _flush_plan_commit(int(panel["team_id"])):
			return
	panel["ready"] = true
	panel["details_open"] = false
	panel["held"] = -1
	ready_changed.emit(int(panel["team_id"]), true)
	_refresh_panel(panel)
	_layout()
	if local_two_player:
		if _all_editable_ready():
			_schedule_close()
	else:
		_schedule_close()


func planned_lineup(team_id: int) -> Array:
	# After READY the pause preview shows this local XI immediately, without
	# waiting for the host's relays (the client's own match can lag a frame or
	# two while paused). Empty means "not committed": use the live squad.
	for panel in _panels:
		if int(panel.get("team_id", -1)) != team_id:
			continue
		if not bool(panel.get("ready", false)):
			return []
		var entries: Array = panel.get("entries", [])
		var result: Array = []
		for index in panel.get("pitch_entries", []):
			var entry: Dictionary = entries[int(index)]
			result.append({
				"name": str(entry.get("name", "")),
				"role": str(entry.get("role", "CM")),
				"position": entry.get("position", Vector2.ZERO),
				"rating": int(entry.get("rating", -1)),
			})
		return result
	return []


func _unready_panel(panel: Dictionary) -> void:
	if not bool(panel["editable"]) or not bool(panel["ready"]):
		return
	panel["ready"] = false
	ready_changed.emit(int(panel["team_id"]), false)
	_refresh_panel(panel)
	_layout()


func _all_editable_ready() -> bool:
	for panel in _panels:
		if bool(panel["editable"]) and not bool(panel["ready"]):
			return false
	return true


func _schedule_close() -> void:
	_close_at_ms = Time.get_ticks_msec() + READY_HOLD_MS


# ---------------------------------------------------------------------------
# Navigation helpers
# ---------------------------------------------------------------------------

func _entry_selectable(entry: Dictionary) -> bool:
	return bool(entry.get("selectable", true)) and not bool(entry.get("left_pitch", false))


func _first_selectable_entry(panel: Dictionary) -> int:
	var entries: Array = panel["entries"]
	for index in panel["pitch_entries"]:
		if _entry_selectable(entries[int(index)]):
			return int(index)
	for index in panel["bench_entries"]:
		if _entry_selectable(entries[int(index)]):
			return int(index)
	return -1


func _navigate_entry(panel: Dictionary, direction: Vector2i) -> int:
	# Disabled bench rows (players who already left) are kept visible but the
	# cursor must step over them.
	var entries: Array = panel["entries"]
	var next := _navigate_entry_raw(panel, direction)
	var guard := 0
	while next >= 0 and guard < entries.size() and not _entry_selectable(entries[next]):
		var previous := int(panel["cursor"])
		panel["cursor"] = next
		var further := _navigate_entry_raw(panel, direction)
		panel["cursor"] = previous
		if further == next:
			break
		next = further
		guard += 1
	if next >= 0 and next < entries.size() and not _entry_selectable(entries[next]):
		return -1
	return next


func _navigate_entry_raw(panel: Dictionary, direction: Vector2i) -> int:
	var entries: Array = panel["entries"]
	var cursor := int(panel["cursor"])
	if cursor < 0 or cursor >= entries.size():
		return -1
	var entry: Dictionary = entries[cursor]
	var group := "pitch" if bool(entry.get("active", false)) \
		else str(entry.get("entry_group", "bench"))
	if group == "pitch":
		if direction.y > 0:
			var role := str(entry.get("role", ""))
			if role in ["CB", "LB", "RB", "LWB", "RWB", "SW"]:
				for index in panel["pitch_entries"]:
					var other: Dictionary = entries[int(index)]
					if str(other.get("role", "")) == "GK":
						var from_point := _entry_point(panel, cursor)
						if _entry_point(panel, int(index)).y > from_point.y + 10.0:
							return int(index)
			var below := _forward_entry(panel, cursor, direction, true)
			if below >= 0:
				return below
			var bench_entries: Array = panel["bench_entries"]
			if not bench_entries.is_empty():
				return int(bench_entries[0])
			return -1
		if str(entry.get("role", "")) == "GK" and direction.y < 0:
			var cb := _nearest_role_entry(panel, cursor, ["CB", "SW"])
			if cb >= 0:
				return cb
		return _forward_entry(panel, cursor, direction, true)

	var list: Array = (panel["bench_entries"] as Array).duplicate()
	if bool(panel["drawer_open"]) and mode != "match":
		list.append_array(panel["reserve_entries"])
	var position := list.find(cursor)
	if position < 0:
		return -1
	var columns := 4
	if direction.x != 0:
		var next_column := position + direction.x
		return int(list[next_column]) if next_column >= 0 and next_column < list.size() else -1
	if direction.y > 0:
		var below := position + columns
		return int(list[below]) if below < list.size() else -1
	if position >= columns:
		return int(list[position - columns])
	var gk := _gk_entry(panel)
	return gk if gk >= 0 else _forward_entry(panel, cursor, direction, true)


func _nearest_role_entry(panel: Dictionary, from_index: int, roles: Array) -> int:
	var entries: Array = panel["entries"]
	var points: Dictionary = panel["entry_points"]
	if not points.has(from_index):
		return -1
	var from_point: Vector2 = points[from_index]
	var best := -1
	var best_score := 1e9
	for index in panel["pitch_entries"]:
		var candidate: Dictionary = entries[int(index)]
		if not roles.has(str(candidate.get("role", ""))):
			continue
		var point: Vector2 = points.get(int(index), Vector2.ZERO)
		var score := absf(point.x - from_point.x) + absf(point.y - from_point.y) * 0.25
		if score < best_score:
			best_score = score
			best = int(index)
	return best


func _gk_entry(panel: Dictionary) -> int:
	var entries: Array = panel["entries"]
	for index in panel["pitch_entries"]:
		if str(entries[int(index)].get("role", "")) == "GK":
			return int(index)
	return -1


func _forward_entry(panel: Dictionary, from_index: int, direction: Vector2i,
		pitch_only: bool) -> int:
	var entries: Array = panel["entries"]
	var points: Dictionary = panel["entry_points"]
	if not points.has(from_index) or direction == Vector2i.ZERO:
		return -1
	var from_point: Vector2 = points[from_index]
	var bench_entries: Array = panel["bench_entries"]
	var reserve_entries: Array = panel["reserve_entries"]
	var open := bool(panel["drawer_open"])
	var visible_bench: Array = bench_entries
	if not open and visible_bench.size() > 4:
		visible_bench = visible_bench.slice(0, 4)
	var best := -1
	var best_score := 1e9
	for index in entries.size():
		if index == from_index:
			continue
		var candidate: Dictionary = entries[index]
		if bool(candidate.get("left_pitch", false)):
			continue
		if pitch_only and not bool(candidate.get("active", false)):
			continue
		if not pitch_only and not bool(candidate.get("active", false)):
			if not visible_bench.has(index):
				if not (open and mode != "match" and reserve_entries.has(index)):
					continue
		if not points.has(index):
			continue
		var point: Vector2 = points[index]
		var delta := point - from_point
		var forward := 0.0
		var sideways := 0.0
		if direction.x > 0:
			forward = delta.x
			sideways = absf(delta.y)
		elif direction.x < 0:
			forward = -delta.x
			sideways = absf(delta.y)
		elif direction.y > 0:
			forward = delta.y
			sideways = absf(delta.x)
		else:
			forward = -delta.y
			sideways = absf(delta.x)
		if forward <= 8.0:
			continue
		var weight := 4.0 if direction.x != 0 else 1.8
		var score := forward + sideways * weight
		if score < best_score:
			best_score = score
			best = index
	return best


func _entry_point(panel: Dictionary, index: int) -> Vector2:
	return (panel["entry_points"] as Dictionary).get(index, Vector2.ZERO)


func _find_next_entry(panel: Dictionary, from_index: int, direction: Vector2i,
		pitch_only: bool = false) -> int:
	var entries: Array = panel["entries"]
	if from_index < 0 or from_index >= entries.size() or entries.is_empty():
		return -1
	var points: Dictionary = panel["entry_points"]
	var from_point: Vector2 = points.get(from_index, Vector2.ZERO)
	var dir := Vector2(direction.x, direction.y)
	var best := -1
	var best_score := 1e9
	for index in entries.size():
		if index == from_index:
			continue
		var entry: Dictionary = entries[index]
		if bool(entry.get("left_pitch", false)):
			continue
		if pitch_only and not bool(entry.get("active", false)):
			continue
		var point: Vector2 = points.get(index, Vector2.ZERO)
		var delta := point - from_point
		var along := delta.dot(dir)
		if along <= 1.0:
			continue
		var perp := absf(delta.x * -dir.y + delta.y * dir.x)
		if perp > along * 1.1 + 48.0:
			continue
		var score := along + perp * 0.75
		if score < best_score:
			best_score = score
			best = index
	return best


func _find_entry_by_id(panel: Dictionary, player_id: int) -> int:
	if player_id < 0:
		return -1
	var entries: Array = panel["entries"]
	for index in entries.size():
		if int(entries[index].get("id", -1)) == player_id:
			return index
	return -1


func _panel_index_for_team(team_id: int) -> int:
	for index in _panels.size():
		if int(_panels[index]["team_id"]) == team_id:
			return index
	return -1


func _held_clear() -> void:
	for panel in _panels:
		panel["held"] = -1


func clear_local_orders() -> void:
	for panel in _panels:
		panel["bench_order"] = []


# ---------------------------------------------------------------------------
# Radar / small helpers
# ---------------------------------------------------------------------------

func _radar_values(data: Dictionary) -> Array:
	var stats: Dictionary = data.get("stats", {})
	var values: Array = []
	for axis in RADAR_AXES:
		var keys: Array = axis["keys"]
		var total := 0.0
		var count := 0
		for key in keys:
			if stats.has(key):
				total += float(stats[key])
				count += 1
		values.append(total / float(count) if count > 0 else 0.0)
	return values


func _network_runtime():
	if runtime != null:
		return runtime
	if is_inside_tree():
		return NetShell.runtime(get_tree())
	return null


func _player_display_name(player: Dictionary) -> String:
	var last := str(player.get("lastname", "")).strip_edges()
	if not last.is_empty():
		return last
	var full := str(player.get("name", "")).strip_edges()
	if not full.is_empty():
		return full
	var first := str(player.get("firstname", "")).strip_edges()
	return first if not first.is_empty() else "?"


static func _full_player_name(data: Dictionary) -> String:
	var first := str(data.get("first_name", data.get("firstname", ""))).strip_edges()
	var last := str(data.get("last_name", data.get("lastname", ""))).strip_edges()
	if last.is_empty():
		last = str(data.get("name", "")).strip_edges()
	if first.is_empty():
		return last
	if last.is_empty():
		return first
	if first.to_lower() == last.to_lower():
		return last
	return "%s %s" % [first, last]


func _short_name(value: String) -> String:
	if value.length() <= 15:
		return value
	return value.substr(0, 14) + "."


# Dev/test hook.
func debug_state() -> Dictionary:
	var result: Array = []
	for panel in _panels:
		var entries: Array = panel["entries"]
		var cursor := int(panel["cursor"])
		var held := int(panel["held"])
		result.append({
			"team": int(panel["team_id"]),
			"editable": bool(panel["editable"]),
			"ready": bool(panel["ready"]),
			"tab": int(panel["tab"]),
			"cursor": cursor,
			"cursor_id": int(entries[cursor].get("id", -1)) if cursor >= 0 and cursor < entries.size() else -1,
			"held": held,
			"held_id": int(entries[held].get("id", -1)) if held >= 0 and held < entries.size() else -1,
			"details": bool(panel["details_open"]),
			"bench_entries": (panel["bench_entries"] as Array).size(),
			"reserve_entries": (panel["reserve_entries"] as Array).size(),
		})
	return {"open": is_open(), "panels": result}
