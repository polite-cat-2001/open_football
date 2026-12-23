class_name CareerHeaderBar
extends Control
# Compact FIFA 18-inspired manager rating plate above CareerHub's TabBar:
# light bevelled left plate (club crest + manager name + club) flush with
# angled slate TRUST and AUTH rating blocks. Non-focusable, auto-sized.

const HEADER_H := 58.0
const HEADER_GAP := 16.0

const LEFT_BEVEL := 12.0
const RIGHT_SLANT := 30.0
const PLATE_LIGHT := UiTokens.TILE
const PLATE_TRUST := Color(0.475, 0.495, 0.545, 0.95)
const PLATE_AUTH := Color(0.365, 0.388, 0.445, 0.95)
const SHADOW_COL := Color(0.015, 0.035, 0.078, 0.24)

var _manager_name := ""
var _club_line := ""
var _unemployed := false
var _trust := 75
var _auth := 50
var _crest_tex: Texture2D
var _crest_path := ""


func _ready() -> void:
	focus_mode = Control.FOCUS_NONE
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size = Vector2(0.0, HEADER_H)


func refresh(career: Career, catalog: TeamCatalog, snapshot: Dictionary = {}) -> void:
	if career == null:
		return
	_unemployed = CareerJobs.is_unemployed(career)
	_manager_name = career.manager.name
	_auth = CareerBoard.authority(career, catalog)
	if _unemployed:
		_club_line = UiText.t("career.header.unemployed")
		_trust = 0
		_crest_path = ""
		_crest_tex = UiIcon.texture("globe")
	else:
		_trust = CareerBoard.trust(career, catalog)
		var club: Dictionary = snapshot.get("club", {}) if snapshot.get("club") is Dictionary else {}
		if club.is_empty() and catalog != null and career.club_id.is_valid_int():
			club = catalog.career_club(int(career.club_id))
		var cname := str(club.get("name", career.club_id))
		_club_line = cname
		var logo := str(club.get("career_logo", club.get("logo", "")))
		if logo != _crest_path:
			_crest_path = logo
			_crest_tex = _load_crest(logo)
	queue_redraw()


func _apply_locale(_lang_id := "") -> void:
	if _unemployed:
		_club_line = UiText.t("career.header.unemployed")
	queue_redraw()


func trust_visible() -> bool:
	return not _unemployed


func manager_text() -> String:
	return _manager_name


func club_text() -> String:
	return _club_line


func trust_value() -> int:
	return _trust


func auth_value() -> int:
	return _auth


func _draw() -> void:
	if size.x <= 0.0 or size.y <= 0.0:
		return
	var h := size.y
	var font_name := UiTheme.inter(700)
	var font_club := UiTheme.inter(500)
	var font_num := UiTheme.barlow(700)
	var font_cap := UiTheme.inter(700)

	var name_w := font_name.get_string_size(_manager_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 22).x
	var club_w := font_club.get_string_size(_club_line, HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x
	var text_x := 68.0
	var left_w := clampf(text_x + maxf(name_w, club_w) + 24.0, 240.0, 440.0)
	var trust_w := 78.0 if not _unemployed else 0.0
	var auth_w := 76.0
	var right_top := left_w + trust_w + auth_w + RIGHT_SLANT
	var right_bot := left_w + trust_w + auth_w

	# Soft drop shadow under the compact silhouette
	var shadow_poly := PackedVector2Array([
		Vector2(LEFT_BEVEL, 4.0),
		Vector2(right_top + 2.0, 4.0),
		Vector2(right_bot + 2.0, h + 4.0),
		Vector2(0.0, h + 4.0),
		Vector2(0.0, LEFT_BEVEL + 4.0),
	])
	draw_colored_polygon(shadow_poly, SHADOW_COL)

	# 1. Light left plate with subtle top-left bevel
	var left_poly := PackedVector2Array([
		Vector2(LEFT_BEVEL, 0.0),
		Vector2(left_w, 0.0),
		Vector2(left_w, h),
		Vector2(0.0, h),
		Vector2(0.0, LEFT_BEVEL),
	])
	draw_colored_polygon(left_poly, PLATE_LIGHT)

	# Crest (40x40)
	var crest_rect := Rect2(18.0, (h - 40.0) * 0.5, 40.0, 40.0)
	if _crest_tex != null:
		draw_texture_rect(_crest_tex, crest_rect, false,
			UiTokens.INK_2 if _unemployed else Color.WHITE)

	# Manager name + Club
	var max_tw := left_w - text_x - 16.0
	draw_string(font_name, Vector2(text_x, 28.0), _manager_name,
		HORIZONTAL_ALIGNMENT_LEFT, max_tw, 22, UiTokens.INK)
	draw_string(font_club, Vector2(text_x, 48.0), _club_line,
		HORIZONTAL_ALIGNMENT_LEFT, max_tw, 15, UiTokens.INK_2)

	# 2. TRUST rating block (when employed) — clean FIFA monochrome slate
	var cur_x := left_w
	if not _unemployed:
		draw_rect(Rect2(cur_x, 0.0, trust_w, h), PLATE_TRUST, true)
		draw_string(font_cap, Vector2(cur_x, 16.0), UiText.t("career.header.trust"),
			HORIZONTAL_ALIGNMENT_CENTER, trust_w, 11, Color(1.0, 1.0, 1.0, 0.74))
		draw_string(font_num, Vector2(cur_x, 48.0), str(_trust),
			HORIZONTAL_ALIGNMENT_CENTER, trust_w, 34, Color.WHITE)
		cur_x += trust_w

	# 3. AUTH angled block with signature FIFA-style diagonal right edge
	var auth_poly := PackedVector2Array([
		Vector2(cur_x, 0.0),
		Vector2(cur_x + auth_w + RIGHT_SLANT, 0.0),
		Vector2(cur_x + auth_w, h),
		Vector2(cur_x, h),
	])
	draw_colored_polygon(auth_poly, PLATE_AUTH)
	if not _unemployed:
		draw_line(Vector2(cur_x, 0.0), Vector2(cur_x, h), Color(1.0, 1.0, 1.0, 0.16), 1.0)
	draw_string(font_cap, Vector2(cur_x + 4.0, 16.0), UiText.t("career.header.auth"),
		HORIZONTAL_ALIGNMENT_CENTER, auth_w - 4.0, 11, Color(1.0, 1.0, 1.0, 0.74))
	draw_string(font_num, Vector2(cur_x + 4.0, 48.0), str(_auth),
		HORIZONTAL_ALIGNMENT_CENTER, auth_w - 4.0, 34, Color.WHITE)


func _load_crest(path: String) -> Texture2D:
	if path.is_empty():
		return null
	var tex := UiAssets.usable_texture(
		UiAssets.load_texture_mipmapped(path.trim_prefix("/")))
	if tex != null:
		return tex
	if ResourceLoader.exists(path):
		return load(path) as Texture2D
	return null
