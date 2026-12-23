class_name UiTheme
extends RefCounted

# Builds the UI Theme from UiTokens. The .tres is a generated artifact; keep
# this file as the editable source and re-run tools/build_ui_theme.gd after
# changing values.

const THEME_PATH := "res://assets/ui/theme/ui_theme.tres"

const DISPLAY_FONT_PATH := "res://assets/ui/fonts/SofiaSansCondensed-Variable.ttf"

const BARLOW_PATHS := {
	600: "res://assets/ui/fonts/BarlowCondensed-SemiBold.ttf",
	700: "res://assets/ui/fonts/BarlowCondensed-Bold.ttf",
	800: "res://assets/ui/fonts/BarlowCondensed-ExtraBold.ttf",
}

const CJK_FONT_NAMES := [
	"Microsoft YaHei UI",
	"Yu Gothic UI",
	"Malgun Gothic",
	"PingFang SC",
	"Hiragino Sans",
	"Apple SD Gothic Neo",
	"Noto Sans CJK SC",
	"Noto Sans CJK JP",
	"Noto Sans CJK KR",
	"Droid Sans Fallback",
	"sans-serif",
]

static var _fonts: Dictionary = {}
static var _fallback_fonts: Dictionary = {}
static var _cjk_fonts: Dictionary = {}
static var _cjk_attached_ids: Dictionary = {}


static func load_or_build() -> Theme:
	if ResourceLoader.exists(THEME_PATH):
		var theme := load(THEME_PATH) as Theme
		if theme != null:
			_attach_cjk_fallbacks(theme)
			return theme
	return build(true)


static func barlow(weight: int) -> Font:
	return _make_barlow(weight, true)


static func inter(weight: int) -> Font:
	return _make_inter(weight, true)


static func cjk_system_font(weight: int) -> SystemFont:
	if _cjk_fonts.has(weight):
		return _cjk_fonts[weight]
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(CJK_FONT_NAMES)
	sf.font_weight = weight
	sf.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
	_cjk_fonts[weight] = sf
	return sf


static func _variable_fallback(path: String, weight: int) -> FontVariation:
	var key := "%s:%d" % [path, weight]
	if _fallback_fonts.has(key):
		return _fallback_fonts[key]
	var base := load(path) as FontFile
	var variation := FontVariation.new()
	variation.base_font = base
	variation.variation_opentype = {"wght": weight}
	_fallback_fonts[key] = variation
	return variation


static func _make_barlow(weight: int, include_cjk: bool) -> FontVariation:
	var key := "b%d_%d" % [weight, 1 if include_cjk else 0]
	if _fonts.has(key):
		return _fonts[key]
	var base := load(DISPLAY_FONT_PATH) as FontFile
	var variation := FontVariation.new()
	variation.base_font = base
	variation.variation_opentype = {"wght": weight}
	var vi_fallback := load(String(BARLOW_PATHS.get(weight, BARLOW_PATHS[700]))) as FontFile
	var fallbacks: Array[Font] = [
		vi_fallback,
		_variable_fallback(UiTokens.FONT_ARABIC, weight),
		_variable_fallback(UiTokens.FONT_DEVANAGARI, weight),
		_variable_fallback(UiTokens.FONT_BENGALI, weight),
	]
	if include_cjk:
		fallbacks.append(cjk_system_font(weight))
	variation.fallbacks = fallbacks
	_fonts[key] = variation
	return variation


static func _make_inter(weight: int, include_cjk: bool) -> FontVariation:
	var key := "i%d_%d" % [weight, 1 if include_cjk else 0]
	if _fonts.has(key):
		return _fonts[key]
	var base := load(UiTokens.FONT_INTER) as FontFile
	var variation := FontVariation.new()
	variation.base_font = base
	variation.variation_opentype = {"wght": weight}
	var fallbacks: Array[Font] = [
		_variable_fallback(UiTokens.FONT_ARABIC, weight),
		_variable_fallback(UiTokens.FONT_DEVANAGARI, weight),
		_variable_fallback(UiTokens.FONT_BENGALI, weight),
	]
	if include_cjk:
		fallbacks.append(cjk_system_font(weight))
	variation.fallbacks = fallbacks
	_fonts[key] = variation
	return variation


static func _attach_cjk_fallbacks(theme: Theme) -> void:
	if theme == null:
		return
	var theme_id := theme.get_instance_id()
	if _cjk_attached_ids.has(theme_id):
		return
	_cjk_attached_ids[theme_id] = true

	var fonts: Array[Font] = []
	if theme.default_font != null:
		fonts.append(theme.default_font)
	for type_name in theme.get_font_type_list():
		for font_name in theme.get_font_list(type_name):
			var f := theme.get_font(font_name, type_name)
			if f != null:
				fonts.append(f)

	var seen: Dictionary = {}
	for font in fonts:
		var cur: Font = font
		while cur is FontVariation and (cur as FontVariation).base_font is FontVariation:
			cur = (cur as FontVariation).base_font
		if not (cur is FontVariation):
			continue
		var cur_id := cur.get_instance_id()
		if seen.has(cur_id):
			continue
		seen[cur_id] = true
		var fv := cur as FontVariation
		var has_system := false
		for fb in fv.fallbacks:
			if fb is SystemFont:
				has_system = true
				break
		if has_system:
			continue
		var weight := _detect_variation_weight(fv)
		var updated: Array[Font] = fv.fallbacks.duplicate()
		updated.append(cjk_system_font(weight))
		fv.fallbacks = updated


static func _detect_variation_weight(fv: FontVariation) -> int:
	var ot: Dictionary = fv.variation_opentype
	if ot.has("wght"):
		var w := int(ot["wght"])
		if w > 0:
			return w
	for k in ot.keys():
		if str(k) == "wght":
			var w := int(ot[k])
			if w > 0:
				return w
	var base_path := ""
	if fv.base_font != null:
		base_path = fv.base_font.resource_path
	if base_path.find("ExtraBold") >= 0:
		return 800
	if base_path.find("SemiBold") >= 0:
		return 600
	if base_path.find("Bold") >= 0:
		return 700
	return 500


static func build(include_system_fonts := false) -> Theme:
	var theme := Theme.new()
	theme.default_font = _make_inter(400, include_system_fonts)
	theme.default_font_size = UiTokens.SIZE_PANEL_NOTE

	_label(theme, &"HeroTitle", _make_barlow(800, include_system_fonts), UiTokens.SIZE_HERO_TITLE, UiTokens.INK)
	_label(theme, &"WideTitle", _make_barlow(700, include_system_fonts), UiTokens.SIZE_WIDE_TITLE, UiTokens.INK)
	_label(theme, &"TileTitle", _make_barlow(700, include_system_fonts), UiTokens.SIZE_TILE_TITLE, UiTokens.INK)
	_label(theme, &"TileSub", _make_inter(500, include_system_fonts), UiTokens.SIZE_TILE_SUB, UiTokens.INK_2)
	_label(theme, &"TileSubWide", _make_inter(500, include_system_fonts), UiTokens.SIZE_TILE_SUB_WIDE, UiTokens.INK_2)
	_label(theme, &"TileMeta", _make_inter(600, include_system_fonts), UiTokens.SIZE_META, UiTokens.INK_2)
	_label(theme, &"MatchValue", _make_barlow(700, include_system_fonts), UiTokens.SIZE_MATCH_VALUE, UiTokens.INK_2)
	_label(theme, &"LegendLabel", _make_inter(500, include_system_fonts), UiTokens.SIZE_LEGEND, UiTokens.LEGEND_INK)
	_label(theme, &"Kbd", _make_inter(600, include_system_fonts), UiTokens.SIZE_KBD, UiTokens.FOCUS_INK)
	_label(theme, &"Brand", _brand_font(include_system_fonts), UiTokens.SIZE_BRAND, UiTokens.FOCUS_INK)
	_label(theme, &"BrandAccent", _brand_font(include_system_fonts), UiTokens.SIZE_BRAND, UiTokens.FOCUS_MARK)
	_label(theme, &"RowTitle", _make_barlow(700, include_system_fonts), UiTokens.SIZE_ROW_TITLE, UiTokens.INK)
	_label(theme, &"RowSub", _make_inter(500, include_system_fonts), UiTokens.SIZE_ROW_SUB, UiTokens.INK_2)
	_label(theme, &"PanelNote", _make_inter(400, include_system_fonts), UiTokens.SIZE_PANEL_NOTE, UiTokens.INK_2)
	_label(theme, &"Crumbs", _make_barlow(600, include_system_fonts), UiTokens.SIZE_CRUMBS, Color(UiTokens.INK, 0.5))
	_label(theme, &"CrumbsCurrent", _make_barlow(800, include_system_fonts), UiTokens.SIZE_CRUMBS, UiTokens.INK)
	_label(theme, &"SoonChipLabel", _make_inter(600, include_system_fonts), UiTokens.SIZE_KBD, UiTokens.INK_2)
	_label(theme, &"SideTitle", _spaced_barlow(700, 3, include_system_fonts), UiTokens.SIZE_SIDE_TITLE,
		UiTokens.SIDE_HEAD_INK)
	_label(theme, &"SideName", _spaced_barlow(800, 4, include_system_fonts), UiTokens.SIZE_SIDE_NAME,
		UiTokens.SIDE_LABEL)
	_label(theme, &"SidePlayerName", _make_inter(500, include_system_fonts), UiTokens.SIZE_SIDE_PLAYER, UiTokens.INK_2)
	theme.set_color(&"font_outline_color", &"SidePlayerName", UiTokens.FOCUS_INK)
	theme.set_constant(&"outline_size", &"SidePlayerName", UiTokens.SIDE_NAME_OUTLINE)
	_label(theme, &"SideStatus", _make_inter(500, include_system_fonts), UiTokens.SIZE_SIDE_STATUS, UiTokens.LEGEND_INK)
	_label(theme, &"SideStatusError", _make_inter(500, include_system_fonts), UiTokens.SIZE_SIDE_STATUS,
		UiTokens.ERROR_PINK)
	_label(theme, &"TeamCountry", _make_barlow(700, include_system_fonts), UiTokens.SIZE_TEAM_COUNTRY, UiTokens.INK)
	_label(theme, &"TeamClub", _make_barlow(800, include_system_fonts), UiTokens.SIZE_TEAM_CLUB, UiTokens.INK)
	_label(theme, &"TeamCompetition", _make_barlow(700, include_system_fonts), UiTokens.SIZE_TEAM_COMPETITION,
		UiTokens.INK)
	_label(theme, &"TeamMark", _spaced_barlow(700, 2, include_system_fonts), UiTokens.SIZE_TEAM_MARK,
		UiTokens.FOCUS_INK)
	_label(theme, &"TeamMarkReady", _spaced_barlow(800, 3, include_system_fonts), UiTokens.SIZE_TEAM_MARK_READY,
		UiTokens.FOCUS_INK)
	_label(theme, &"TeamOwner", _make_inter(500, include_system_fonts), UiTokens.SIZE_TEAM_OWNER, UiTokens.INK_2)
	_label(theme, &"TeamStatLabel", _make_inter(600, include_system_fonts), UiTokens.SIZE_TEAM_STAT_LABEL,
		UiTokens.INK_2)
	_label(theme, &"TeamStatValue", _make_barlow(700, include_system_fonts), UiTokens.SIZE_TEAM_STAT_VALUE,
		UiTokens.INK)
	_label(theme, &"KitTeam", _spaced_inter(600, 1, include_system_fonts), UiTokens.SIZE_KIT_TEAM, UiTokens.INK_2)
	_label(theme, &"KitCount", _spaced_barlow(600, 1, include_system_fonts), UiTokens.SIZE_KIT_COUNT,
		UiTokens.INK_2)
	_label(theme, &"KitName", _make_barlow(800, include_system_fonts), UiTokens.SIZE_KIT_NAME, UiTokens.INK)
	_label(theme, &"KitReady", _spaced_barlow(800, 2, include_system_fonts), UiTokens.SIZE_KIT_READY,
		UiTokens.FOCUS_INK)
	_label(theme, &"KitPreviewTitle", _spaced_barlow(700, 2, include_system_fonts),
		UiTokens.SIZE_KIT_PREVIEW_TITLE, UiTokens.INK)
	_label(theme, &"KitPreviewSub", _spaced_inter(600, 1, include_system_fonts), UiTokens.SIZE_KIT_PREVIEW_SUB,
		UiTokens.INK_2)
	_label(theme, &"KitPreviewTeam", _spaced_barlow(700, 1, include_system_fonts),
		UiTokens.SIZE_KIT_PREVIEW_TEAM, UiTokens.INK)
	_label(theme, &"KitPreviewVs", _spaced_inter(600, 2, include_system_fonts), UiTokens.SIZE_KIT_PREVIEW_VS,
		UiTokens.INK_2)
	_label(theme, &"HubMeta", _make_inter(600, include_system_fonts), UiTokens.SIZE_HUB_META, UiTokens.FOCUS_INK_2)
	_label(theme, &"HubMetaStrong", _make_inter(700, include_system_fonts), UiTokens.SIZE_HUB_META,
		UiTokens.FOCUS_INK)
	_label(theme, &"HubVenue", _spaced_barlow(700, 2, include_system_fonts), UiTokens.SIZE_HUB_VENUE,
		UiTokens.FOCUS_INK_2)
	_label(theme, &"HubTeamName", _make_barlow(800, include_system_fonts), UiTokens.SIZE_HUB_TEAM, UiTokens.FOCUS_INK)
	_label(theme, &"HubLineupNum", _make_barlow(700, include_system_fonts), UiTokens.SIZE_HUB_LINEUP_NUM,
		UiTokens.FOCUS_INK_2)
	_label(theme, &"HubLineupName", _make_barlow(700, include_system_fonts), UiTokens.SIZE_HUB_LINEUP_NAME,
		UiTokens.FOCUS_INK)
	_label(theme, &"HubLineupRole", _spaced_inter(700, 1, include_system_fonts),
		UiTokens.SIZE_HUB_LINEUP_ROLE, UiTokens.FOCUS_INK_2)
	_label(theme, &"HubCommandLabel", _make_barlow(700, include_system_fonts), UiTokens.SIZE_HUB_COMMAND,
		UiTokens.INK)
	_label(theme, &"HubStatLabel", _make_inter(600, include_system_fonts), UiTokens.SIZE_TEAM_STAT_LABEL,
		UiTokens.FOCUS_INK_2)
	_label(theme, &"HubStatValue", _make_barlow(700, include_system_fonts), UiTokens.SIZE_TEAM_STAT_VALUE,
		UiTokens.FOCUS_INK)
	_label(theme, &"HubOptionLabel", _make_inter(500, include_system_fonts), UiTokens.SIZE_HUB_OPTION,
		UiTokens.FOCUS_INK)
	_label(theme, &"HubOptionValue", _make_barlow(700, include_system_fonts), UiTokens.SIZE_HUB_OPTION_VALUE,
		UiTokens.FOCUS_MARK)
	_label(theme, &"HubOptionStub", _make_inter(500, include_system_fonts), UiTokens.SIZE_HUB_OPTION,
		UiTokens.HUB_OPTION_STUB)
	_label(theme, &"HubOptionTitle", _make_barlow(800, include_system_fonts), UiTokens.SIZE_HUB_OPTION_TITLE,
		UiTokens.FOCUS_INK)
	_label(theme, &"FormTitle", _make_barlow(800, include_system_fonts), UiTokens.SIZE_FORM_TITLE, UiTokens.INK)
	_label(theme, &"FormEyebrow", _spaced_inter(600, 2, include_system_fonts), UiTokens.SIZE_FORM_EYEBROW,
		UiTokens.INK_2)
	_label(theme, &"FormLabel", _make_barlow(700, include_system_fonts), UiTokens.SIZE_FORM_LABEL, UiTokens.INK)
	_label(theme, &"FormValue", _make_inter(500, include_system_fonts), UiTokens.SIZE_FORM_VALUE, UiTokens.INK)
	_label(theme, &"FormHint", _make_inter(500, include_system_fonts), UiTokens.SIZE_FORM_HINT, UiTokens.FORM_HINT)
	_label(theme, &"FormError", _make_inter(500, include_system_fonts), UiTokens.SIZE_FORM_ERROR, UiTokens.ERROR_PINK)
	_label(theme, &"OskEyebrow", _spaced_inter(600, 2, include_system_fonts), UiTokens.SIZE_OSK_EYEBROW,
		UiTokens.INK_2)
	_label(theme, &"OskDisplayText", _spaced_barlow(700, 1, include_system_fonts), UiTokens.SIZE_OSK_DISPLAY,
		UiTokens.INK)

	_button(theme, &"TabButton", _make_barlow(700, include_system_fonts), UiTokens.SIZE_TAB)
	_button(theme, &"OskKey", _make_barlow(700, include_system_fonts), UiTokens.SIZE_OSK_KEY)
	theme.set_color(&"font_color", &"OskKey", UiTokens.OSK_KEY_INK)
	theme.set_color(&"font_hover_color", &"OskKey", UiTokens.OSK_KEY_INK)
	theme.set_color(&"font_pressed_color", &"OskKey", UiTokens.OSK_KEY_INK)
	theme.set_color(&"font_focus_color", &"OskKey", UiTokens.OSK_KEY_INK_FOCUS)
	_button(theme, &"OskAction", _make_inter(600, include_system_fonts), UiTokens.SIZE_OSK_ACTION)
	theme.set_color(&"font_color", &"OskAction", UiTokens.INK)
	theme.set_color(&"font_hover_color", &"OskAction", UiTokens.INK)
	theme.set_color(&"font_pressed_color", &"OskAction", UiTokens.INK)
	theme.set_color(&"font_focus_color", &"OskAction", UiTokens.FOCUS_MARK)

	_panel(theme, &"KbdBox", _kbd_box())
	_panel(theme, &"SoonChip", _chip_box())
	_panel(theme, &"PanelNoteBox", _note_box())
	_panel(theme, &"SideHead", _side_head_box())
	_panel(theme, &"FormPanel", _form_panel_box())
	_panel(theme, &"OskDisplayBox", _osk_display_box())

	return theme


static func _label(theme: Theme, type: StringName, font: Font, size: int, color: Color) -> void:
	theme.set_type_variation(type, &"Label")
	theme.set_font(&"font", type, font)
	theme.set_font_size(&"font_size", type, size)
	theme.set_color(&"font_color", type, color)


static func _button(theme: Theme, type: StringName, font: Font, size: int) -> void:
	theme.set_type_variation(type, &"Button")
	theme.set_font(&"font", type, font)
	theme.set_font_size(&"font_size", type, size)


static func _panel(theme: Theme, type: StringName, box: StyleBox) -> void:
	theme.set_type_variation(type, &"PanelContainer")
	theme.set_stylebox(&"panel", type, box)


static func _brand_font(include_cjk := false) -> FontVariation:
	return _spaced_barlow(800, 3, include_cjk)


static func _spaced_barlow(weight: int, spacing: int, include_cjk := false) -> FontVariation:
	var variation := FontVariation.new()
	variation.base_font = _make_barlow(weight, include_cjk)
	variation.spacing_glyph = spacing
	return variation


static func _spaced_inter(weight: int, spacing: int, include_cjk := false) -> FontVariation:
	var variation := FontVariation.new()
	variation.base_font = _make_inter(weight, include_cjk)
	variation.spacing_glyph = spacing
	return variation


static func _kbd_box() -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.KBD_FILL
	box.border_color = UiTokens.KBD_BORDER
	box.set_border_width_all(1)
	box.content_margin_left = 8.0
	box.content_margin_right = 8.0
	box.content_margin_top = 2.0
	box.content_margin_bottom = 2.0
	return box


static func _chip_box() -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.CHIP_FILL
	box.content_margin_left = 8.0
	box.content_margin_right = 8.0
	box.content_margin_top = 3.0
	box.content_margin_bottom = 3.0
	return box


static func _note_box() -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.PANEL_NOTE
	box.content_margin_left = 24.0
	box.content_margin_right = 24.0
	box.content_margin_top = 12.0
	box.content_margin_bottom = 12.0
	return box


static func _side_head_box() -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.SIDE_HEAD
	box.shadow_color = UiTokens.SHADOW
	box.shadow_size = 22
	box.shadow_offset = Vector2(0.0, 18.0)
	return box


static func _form_panel_box() -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.FORM_PANEL
	box.shadow_color = UiTokens.SHADOW
	box.shadow_size = 32
	box.shadow_offset = Vector2(0.0, 24.0)
	box.content_margin_left = UiTokens.FORM_PAD
	box.content_margin_right = UiTokens.FORM_PAD
	box.content_margin_top = UiTokens.FORM_PAD
	box.content_margin_bottom = UiTokens.FORM_PAD
	return box


static func _osk_display_box() -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.OSK_DISPLAY
	box.content_margin_left = 14.0
	box.content_margin_right = 14.0
	box.content_margin_top = 8.0
	box.content_margin_bottom = 8.0
	return box
