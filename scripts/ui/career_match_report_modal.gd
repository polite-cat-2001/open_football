class_name CareerMatchReportModal
extends UiModalShell
# Shared match report modal (960 x 620) used by CALENDAR, FIXTURES and OTHER
# LEAGUES. Shows competition scoreboard (AET / PENS), 2-column Home/Away event
# timeline (goals + assists + cards), plus subs, injuries and LINEUPS tab when
# events["own"] == true. Captures input via UiNav.push_modal().

signal closed

const CARD_W := 960.0
const CARD_H := 620.0
const HEADER_H := 152.0
const TABS_H := 42.0
const FOOTER_H := 44.0

const COL_YELLOW := Color("d49a1a")
const COL_RED := Color("c0392b")
const COL_SUB := Color("1f7a44")
const COL_INJ := Color("b23a48")

var _scrim: ColorRect
var _card: Panel
var _header_bg: Panel
var _comp_logo: TextureRect
var _comp_meta: Label
var _home_logo: TextureRect
var _home_name: Label
var _away_logo: TextureRect
var _away_name: Label
var _score_label: Label
var _score_sub: Label
var _tab_bar: HBoxContainer
var _events_btn: Button
var _lineups_btn: Button
var _scroll: ScrollContainer
var _content: VBoxContainer
var _footer: Control
var _footer_hint: Label
var _close_btn: Button

var _open := false
var _tab := "events"
var _career: Career
var _catalog: TeamCatalog
var _fixture: Dictionary = {}
var _score: Dictionary = {}
var _events: Dictionary = {}
var _has_lineups := false


func _ready() -> void:
	visible = false
	z_index = 120
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build()
	_connect_nav()
	resized.connect(_layout)


func open(career: Career, catalog: TeamCatalog, fixture: Dictionary,
		score: Dictionary, events: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	_fixture = fixture.duplicate(true)
	_score = score.duplicate(true)
	_events = events.duplicate(true)
	_has_lineups = bool(_events.get("own", false)) \
		and (_events.get("lineups") is Dictionary) \
		and not (_events.get("lineups") as Dictionary).is_empty()
	_tab = "events"
	UiModalShell.host_overlay(self)
	_open = true
	visible = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	var nav := _safe_nav()
	if nav != null:
		nav.call("push_modal", self)
	_populate_header()
	_rebuild_body()
	_layout()
	present(_card, _scrim)


func close() -> void:
	if not _open:
		return
	_open = false
	var nav := _safe_nav()
	if nav != null:
		nav.call("pop_modal", self)
	closed.emit()
	dismiss_modal(_card, _scrim, func() -> void:
		visible = false
		mouse_filter = Control.MOUSE_FILTER_IGNORE)


func is_open() -> bool:
	return _open


func active_tab() -> String:
	return _tab


func has_lineups() -> bool:
	return _has_lineups


func switch_tab(tab_name: String) -> void:
	if tab_name == "lineups" and not _has_lineups:
		return
	if tab_name != "events" and tab_name != "lineups":
		return
	if _tab == tab_name:
		return
	_tab = tab_name
	_update_tab_styles()
	_rebuild_body()


func score_text() -> String:
	return _score_label.text if _score_label != null else ""


func score_sub_text() -> String:
	return _score_sub.text if _score_sub != null else ""


func content_node() -> VBoxContainer:
	return _content


func _apply_locale() -> void:
	if _events_btn != null:
		_events_btn.text = UiText.t("career.match_report.tab.events")
	if _lineups_btn != null:
		_lineups_btn.text = UiText.t("career.match_report.tab.lineups")
	if _close_btn != null:
		_close_btn.text = UiText.upper(UiText.t("hints.close"))
	if _open:
		_populate_header()
		_rebuild_body()


# Build ----------------------------------------------------------------------

func _build() -> void:
	_scrim = ColorRect.new()
	_scrim.color = UiModalShell.SHELL_SCRIM
	_scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	_scrim.gui_input.connect(_on_scrim_input)
	add_child(_scrim)

	_card = Panel.new()
	_card.name = "ReportCard"
	var card_box := StyleBoxFlat.new()
	card_box.bg_color = Color(UiTokens.TILE, 1.0)
	card_box.shadow_color = Color(0.0, 0.0, 0.0, 0.45)
	card_box.shadow_size = 32
	card_box.shadow_offset = Vector2(0.0, 16.0)
	_card.add_theme_stylebox_override(&"panel", card_box)
	add_child(_card)

	_header_bg = Panel.new()
	var hdr_box := StyleBoxFlat.new()
	hdr_box.bg_color = UiTokens.FOCUS_FILL
	_header_bg.add_theme_stylebox_override(&"panel", hdr_box)
	_card.add_child(_header_bg)

	_comp_logo = _tex_rect()
	_header_bg.add_child(_comp_logo)
	_comp_meta = _label(13, UiTheme.inter(600), UiTokens.FOCUS_INK_2)
	_comp_meta.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_header_bg.add_child(_comp_meta)

	_home_logo = _tex_rect()
	_header_bg.add_child(_home_logo)
	_home_name = _label(20, UiTheme.barlow(700), UiTokens.FOCUS_INK)
	_home_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_home_name.clip_text = true
	_header_bg.add_child(_home_name)

	_away_logo = _tex_rect()
	_header_bg.add_child(_away_logo)
	_away_name = _label(20, UiTheme.barlow(700), UiTokens.FOCUS_INK)
	_away_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_away_name.clip_text = true
	_header_bg.add_child(_away_name)

	_score_label = _label(44, UiTheme.barlow(700), UiTokens.FOCUS_MARK)
	_score_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_header_bg.add_child(_score_label)

	_score_sub = _label(13, UiTheme.inter(700), UiTokens.FOCUS_INK_2)
	_score_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_header_bg.add_child(_score_sub)

	_tab_bar = HBoxContainer.new()
	_tab_bar.add_theme_constant_override(&"separation", 8)
	_card.add_child(_tab_bar)
	_events_btn = _make_tab_button(UiText.t("career.match_report.tab.events"), func() -> void: switch_tab("events"))
	_lineups_btn = _make_tab_button(UiText.t("career.match_report.tab.lineups"), func() -> void: switch_tab("lineups"))
	_tab_bar.add_child(_events_btn)
	_tab_bar.add_child(_lineups_btn)

	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_card.add_child(_scroll)
	_content = VBoxContainer.new()
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content.add_theme_constant_override(&"separation", 8)
	_scroll.add_child(_content)

	_footer = Control.new()
	_card.add_child(_footer)
	var foot_div := ColorRect.new()
	foot_div.name = "Divider"
	foot_div.color = Color(UiTokens.INK, 0.12)
	foot_div.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	foot_div.offset_bottom = 1.0
	_footer.add_child(foot_div)

	_footer_hint = _label(13, UiTheme.inter(600), UiTokens.INK_2)
	_footer.add_child(_footer_hint)

	_close_btn = Button.new()
	_close_btn.text = UiText.upper(UiText.t("hints.close"))
	_close_btn.focus_mode = Control.FOCUS_NONE
	_close_btn.add_theme_font_override(&"font", UiTheme.inter(700))
	_close_btn.add_theme_font_size_override(&"font_size", 13)
	_close_btn.add_theme_color_override(&"font_color", UiTokens.FOCUS_MARK)
	var btn_box := StyleBoxFlat.new()
	btn_box.bg_color = UiTokens.FOCUS_FILL
	btn_box.content_margin_left = 14
	btn_box.content_margin_right = 14
	btn_box.content_margin_top = 4
	btn_box.content_margin_bottom = 4
	for st in [&"normal", &"hover", &"pressed", &"focus"]:
		_close_btn.add_theme_stylebox_override(st, btn_box)
	_close_btn.pressed.connect(close)
	_footer.add_child(_close_btn)


func _make_tab_button(txt: String, cb: Callable) -> Button:
	var btn := Button.new()
	btn.text = txt
	btn.focus_mode = Control.FOCUS_NONE
	btn.custom_minimum_size = Vector2(130.0, 32.0)
	btn.add_theme_font_override(&"font", UiTheme.inter(700))
	btn.add_theme_font_size_override(&"font_size", 13)
	btn.pressed.connect(cb)
	return btn


func _layout() -> void:
	if _card == null or size.x <= 0.0 or size.y <= 0.0:
		return
	_scrim.position = Vector2.ZERO
	_scrim.size = size
	var cw := minf(CARD_W, size.x - 40.0)
	var ch := minf(CARD_H, size.y - 40.0)
	_card.position = Vector2((size.x - cw) * 0.5, (size.y - ch) * 0.5)
	_card.size = Vector2(cw, ch)
	_card.pivot_offset = _card.size * 0.5

	_header_bg.position = Vector2.ZERO
	_header_bg.size = Vector2(cw, HEADER_H)
	_comp_logo.position = Vector2(24.0, 14.0)
	_comp_logo.size = Vector2(26.0, 26.0)
	_comp_meta.position = Vector2(60.0, 14.0)
	_comp_meta.size = Vector2(cw - 120.0, 26.0)

	var center_x := cw * 0.5
	var score_w := 170.0
	_score_label.position = Vector2(center_x - score_w * 0.5, 52.0)
	_score_label.size = Vector2(score_w, 52.0)
	_score_sub.position = Vector2(center_x - 130.0, 108.0)
	_score_sub.size = Vector2(260.0, 22.0)

	var crest_sz := 56.0
	_home_logo.position = Vector2(center_x - score_w * 0.5 - crest_sz - 14.0, 58.0)
	_home_logo.size = Vector2(crest_sz, crest_sz)
	_home_name.position = Vector2(24.0, 66.0)
	_home_name.size = Vector2(_home_logo.position.x - 36.0, 40.0)

	_away_logo.position = Vector2(center_x + score_w * 0.5 + 14.0, 58.0)
	_away_logo.size = Vector2(crest_sz, crest_sz)
	_away_name.position = Vector2(_away_logo.position.x + crest_sz + 12.0, 66.0)
	_away_name.size = Vector2(cw - (_away_logo.position.x + crest_sz + 36.0), 40.0)

	var body_top := HEADER_H + 10.0
	_tab_bar.visible = _has_lineups
	if _has_lineups:
		_tab_bar.position = Vector2(24.0, HEADER_H + 6.0)
		_tab_bar.size = Vector2(cw - 48.0, TABS_H - 6.0)
		body_top = HEADER_H + TABS_H + 6.0
	var body_h := maxf(80.0, ch - body_top - FOOTER_H - 8.0)
	_scroll.position = Vector2(24.0, body_top)
	_scroll.size = Vector2(cw - 48.0, body_h)
	_content.custom_minimum_size = Vector2(cw - 64.0, 0.0)

	_footer.position = Vector2(0.0, ch - FOOTER_H)
	_footer.size = Vector2(cw, FOOTER_H)
	_footer_hint.position = Vector2(24.0, 8.0)
	_footer_hint.size = Vector2(cw - 160.0, 28.0)
	_close_btn.position = Vector2(cw - 110.0, 7.0)
	_close_btn.size = Vector2(86.0, 30.0)


func _populate_header() -> void:
	var comp_id := str(_fixture.get("competition", _career.league_id if _career != null else ""))
	var comp_name := _competition_label(comp_id)
	var round_no := int(_fixture.get("round", 0))
	var stage := str(_fixture.get("stage", ""))
	var round_txt := UiText.t("career.match.round_num", {"round": round_no}) if round_no > 0 \
		else UiText.upper(stage.replace("_", " "))
	var date_txt := _date_long(str(_fixture.get("date", "")))
	var meta_parts: Array[String] = []
	if not comp_name.is_empty():
		meta_parts.append(UiText.ltr_isolate(UiText.upper(comp_name)))
	if not round_txt.is_empty():
		meta_parts.append(round_txt)
	if not date_txt.is_empty():
		meta_parts.append(date_txt)
	_comp_meta.text = "  ·  ".join(meta_parts)
	_comp_logo.texture = _league_logo(comp_id)

	var h_id := str(_fixture.get("home", ""))
	var a_id := str(_fixture.get("away", ""))
	var h_club := _club_info(h_id)
	var a_club := _club_info(a_id)
	_home_name.text = str(h_club.get("name", h_id))
	_away_name.text = str(a_club.get("name", a_id))
	_home_logo.texture = _club_logo(h_club)
	_away_logo.texture = _club_logo(a_club)

	var hg := int(_score.get("home", 0))
	var ag := int(_score.get("away", 0))
	_score_label.text = UiText.ltr_isolate("%d – %d" % [hg, ag])

	var sub_parts: Array[String] = []
	var et = _score.get("et", _events.get("et"))
	var pens = _score.get("pens", _events.get("pens"))
	var decided_by := str(_score.get("decided_by", _events.get("decided_by", "")))
	if et is Dictionary or decided_by == "et":
		sub_parts.append(UiText.t("career.fixtures.aet_short"))
	if pens is Dictionary:
		sub_parts.append(UiText.t("career.match_report.pens_score", {
			"score": UiText.ltr_isolate("%d–%d" % [
				int((pens as Dictionary).get("home", 0)),
				int((pens as Dictionary).get("away", 0)),
			]),
		}))
	_score_sub.text = "  ·  ".join(sub_parts)
	_update_tab_styles()
	_footer_hint.text = UiText.t("career.match_report.hint_with_lineups" if _has_lineups else "career.match_report.hint_events_only")


func _update_tab_styles() -> void:
	_style_tab_btn(_events_btn, _tab == "events")
	_style_tab_btn(_lineups_btn, _tab == "lineups")


func _style_tab_btn(btn: Button, active: bool) -> void:
	if btn == null:
		return
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.FOCUS_FILL if active else Color(UiTokens.INK, 0.08)
	box.content_margin_left = 14
	box.content_margin_right = 14
	for st in [&"normal", &"hover", &"pressed", &"focus"]:
		btn.add_theme_stylebox_override(st, box)
	btn.add_theme_color_override(&"font_color", UiTokens.FOCUS_MARK if active else UiTokens.INK_2)


func _rebuild_body() -> void:
	for child in _content.get_children():
		child.queue_free()
	_scroll.scroll_vertical = 0
	if _tab == "lineups" and _has_lineups:
		_build_lineups_body()
	else:
		_build_events_body()


func _build_events_body() -> void:
	var home_items: Array = []
	var away_items: Array = []

	for g in _events.get("goals", []):
		if not (g is Dictionary):
			continue
		var item := {
			"m": int(g.get("m", 0)),
			"kind": "goal",
			"p": str(g.get("p", "")),
			"a": str(g.get("a", "")),
			"pen": bool(g.get("pen", false)),
			"og": bool(g.get("og", false)),
		}
		if str(g.get("t", "h")) == "h":
			home_items.append(item)
		else:
			away_items.append(item)

	for c in _events.get("cards", []):
		if not (c is Dictionary):
			continue
		var item := {
			"m": int(c.get("m", 0)),
			"kind": "card",
			"p": str(c.get("p", "")),
			"card": str(c.get("k", "y")),
		}
		if str(c.get("t", "h")) == "h":
			home_items.append(item)
		else:
			away_items.append(item)

	home_items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["m"]) < int(b["m"]))
	away_items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["m"]) < int(b["m"]))

	if home_items.is_empty() and away_items.is_empty():
		var empty_lbl := _label(15, UiTheme.inter(500), UiTokens.INK_2)
		empty_lbl.text = UiText.t("career.match_report.empty_events")
		empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty_lbl.custom_minimum_size = Vector2(0.0, 60.0)
		_content.add_child(empty_lbl)
	else:
		var cols := HBoxContainer.new()
		cols.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cols.add_theme_constant_override(&"separation", 24)
		_content.add_child(cols)

		var left_col := VBoxContainer.new()
		left_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		left_col.add_theme_constant_override(&"separation", 6)
		cols.add_child(left_col)

		var div := ColorRect.new()
		div.color = Color(UiTokens.INK, 0.12)
		div.custom_minimum_size = Vector2(1.0, 40.0)
		cols.add_child(div)

		var right_col := VBoxContainer.new()
		right_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		right_col.add_theme_constant_override(&"separation", 6)
		cols.add_child(right_col)

		for it in home_items:
			left_col.add_child(_make_event_row(it, true))
		for it in away_items:
			right_col.add_child(_make_event_row(it, false))

	# Own match extra sections: substitutions & injuries
	if bool(_events.get("own", false)):
		var subs: Array = _events.get("subs", []) if _events.get("subs") is Array else []
		if not subs.is_empty():
			_content.add_child(_section_header(UiText.t("career.match_report.substitutions")))
			var sub_cols := HBoxContainer.new()
			sub_cols.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			sub_cols.add_theme_constant_override(&"separation", 24)
			_content.add_child(sub_cols)
			var h_box := VBoxContainer.new()
			h_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var a_box := VBoxContainer.new()
			a_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			sub_cols.add_child(h_box)
			sub_cols.add_child(a_box)
			for s in subs:
				if not (s is Dictionary):
					continue
				var lbl := _label(13, UiTheme.inter(500), UiTokens.INK)
				var in_name := UiText.ltr_isolate(_player_name(str(s.get("in", ""))))
				var out_name := UiText.ltr_isolate(_player_name(str(s.get("out", ""))))
				lbl.text = "%d'  ↑ %s  /  ↓ %s" % [int(s.get("m", 0)), in_name, out_name]
				if str(s.get("t", "h")) == "h":
					h_box.add_child(lbl)
				else:
					a_box.add_child(lbl)

		var injuries: Array = _events.get("injuries", []) if _events.get("injuries") is Array else []
		if not injuries.is_empty():
			_content.add_child(_section_header(UiText.t("career.match_report.injuries")))
			for inj in injuries:
				if not (inj is Dictionary):
					continue
				var ilbl := _label(13, UiTheme.inter(600), COL_INJ)
				var side_txt := UiText.t("common.home" if str(inj.get("t", "h")) == "h" else "common.away")
				var kind_txt := UiText.resolve_record(inj, "kind")
				if kind_txt.is_empty():
					kind_txt = UiText.t("career.match_report.injury_default")
				ilbl.text = "%d'  [%s]  %s — %s" % [
					int(inj.get("m", 0)),
					side_txt,
					UiText.ltr_isolate(_player_name(str(inj.get("p", "")))),
					kind_txt,
				]
				_content.add_child(ilbl)


func _make_event_row(item: Dictionary, is_home: bool) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override(&"separation", 1)
	var line := HBoxContainer.new()
	line.add_theme_constant_override(&"separation", 8)
	box.add_child(line)

	var minute_lbl := _label(14, UiTheme.inter(700), UiTokens.INK_2)
	minute_lbl.text = "%d'" % int(item.get("m", 0))
	minute_lbl.custom_minimum_size = Vector2(36.0, 0.0)

	var badge_lbl := _label(12, UiTheme.inter(700), Color.WHITE)
	var badge_panel := PanelContainer.new()
	var bp_style := StyleBoxFlat.new()
	bp_style.content_margin_left = 6
	bp_style.content_margin_right = 6
	bp_style.content_margin_top = 1
	bp_style.content_margin_bottom = 1

	var pname := _player_name(str(item.get("p", "")))
	var main_lbl := _label(14, UiTheme.inter(600), UiTokens.INK)

	if str(item.get("kind", "")) == "goal":
		var is_og := bool(item.get("og", false))
		var is_pen := bool(item.get("pen", false))
		bp_style.bg_color = UiTokens.FOCUS_FILL
		badge_lbl.text = UiText.t(
			"career.match_report.badge.og" if is_og else (
				"career.match_report.badge.pen" if is_pen else "career.match_report.badge.goal"
			)
		)
		badge_lbl.add_theme_color_override(&"font_color", UiTokens.FOCUS_MARK)
		var goal_suffix := " " + UiText.t("career.match_report.og_tag") if is_og else (
			" " + UiText.t("career.match_report.pen_tag") if is_pen else ""
		)
		main_lbl.text = UiText.ltr_isolate(pname) + goal_suffix
	else:
		var ck := str(item.get("card", "y"))
		if ck == "y":
			bp_style.bg_color = COL_YELLOW
			badge_lbl.text = UiText.t("career.match_report.badge.yellow")
		elif ck == "yr":
			bp_style.bg_color = COL_RED
			badge_lbl.text = UiText.t("career.match_report.badge.second_yellow")
		else:
			bp_style.bg_color = COL_RED
			badge_lbl.text = UiText.t("career.match_report.badge.red")
		main_lbl.text = pname

	badge_panel.add_theme_stylebox_override(&"panel", bp_style)
	badge_panel.add_child(badge_lbl)

	if is_home:
		line.alignment = BoxContainer.ALIGNMENT_END
		line.add_child(main_lbl)
		line.add_child(badge_panel)
		line.add_child(minute_lbl)
	else:
		line.alignment = BoxContainer.ALIGNMENT_BEGIN
		line.add_child(minute_lbl)
		line.add_child(badge_panel)
		line.add_child(main_lbl)

	var ast_id := str(item.get("a", ""))
	if str(item.get("kind", "")) == "goal" and not ast_id.is_empty():
		var ast_lbl := _label(12, UiTheme.inter(500), UiTokens.INK_2)
		ast_lbl.text = UiText.t("career.match_report.assist", {"player": UiText.ltr_isolate(_player_name(ast_id))})
		ast_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT if is_home else HORIZONTAL_ALIGNMENT_LEFT
		box.add_child(ast_lbl)
	return box


func _build_lineups_body() -> void:
	var lineups: Dictionary = _events.get("lineups", {})
	var h_lu: Dictionary = lineups.get("h", {}) if lineups.get("h") is Dictionary else {}
	var a_lu: Dictionary = lineups.get("a", {}) if lineups.get("a") is Dictionary else {}

	var cols := HBoxContainer.new()
	cols.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cols.add_theme_constant_override(&"separation", 28)
	_content.add_child(cols)

	cols.add_child(_build_xi_column(_home_name.text, h_lu))
	var div := ColorRect.new()
	div.color = Color(UiTokens.INK, 0.12)
	div.custom_minimum_size = Vector2(1.0, 200.0)
	cols.add_child(div)
	cols.add_child(_build_xi_column(_away_name.text, a_lu))


func _build_xi_column(team_name: String, lu: Dictionary) -> VBoxContainer:
	var col := VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.add_theme_constant_override(&"separation", 5)

	var form := str(lu.get("formation", ""))
	var hdr := _label(15, UiTheme.barlow(700), UiTokens.INK)
	hdr.text = "%s  (%s)" % [UiText.upper(team_name), form] if not form.is_empty() else UiText.upper(team_name)
	col.add_child(hdr)

	var xi: Array = lu.get("xi", []) if lu.get("xi") is Array else []
	for i in range(xi.size()):
		var pid := str(xi[i])
		var pinfo := _player_info(pid)
		var row := HBoxContainer.new()
		row.add_theme_constant_override(&"separation", 8)
		var role_lbl := _label(12, UiTheme.inter(700), UiTokens.INK_2)
		role_lbl.text = UiText.pos(str(pinfo.get("role", "")))
		role_lbl.custom_minimum_size = Vector2(36.0, 0.0)
		var name_lbl := _label(14, UiTheme.inter(500), UiTokens.INK)
		name_lbl.text = str(pinfo.get("name", pid))
		row.add_child(role_lbl)
		row.add_child(name_lbl)
		col.add_child(row)
	return col


func _section_header(title_text: String) -> Label:
	var lbl := _label(13, UiTheme.barlow(700), UiTokens.INK_2)
	lbl.text = title_text
	return lbl


# Input ----------------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _safe_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.cancelled.connect(_on_nav_cancelled)
	nav.tab_previous.connect(_on_nav_tab)
	nav.tab_next.connect(_on_nav_tab)


func _on_nav_moved(direction: Vector2i) -> void:
	if not _open or not _is_top_modal():
		return
	if direction == Vector2i.UP:
		_scroll.scroll_vertical = maxi(0, _scroll.scroll_vertical - 48)
	elif direction == Vector2i.DOWN:
		_scroll.scroll_vertical += 48
	elif direction == Vector2i.LEFT and _has_lineups:
		switch_tab("events")
	elif direction == Vector2i.RIGHT and _has_lineups:
		switch_tab("lineups")


func _on_nav_tab() -> void:
	if not _open or not _is_top_modal() or not _has_lineups:
		return
	switch_tab("lineups" if _tab == "events" else "events")


func _on_nav_cancelled() -> void:
	if not _open or not _is_top_modal():
		return
	close()


func _input(event: InputEvent) -> void:
	if not _open or not _is_top_modal():
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if _has_lineups and (ke.keycode == KEY_Q or ke.physical_keycode == KEY_Q
					or ke.keycode == KEY_E or ke.physical_keycode == KEY_E):
				get_viewport().set_input_as_handled()
				switch_tab("lineups" if _tab == "events" else "events")


func _on_scrim_input(event: InputEvent) -> void:
	if not _open:
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			if not _card.get_rect().has_point(mb.position):
				close()


func _is_top_modal() -> bool:
	var nav := _safe_nav()
	if nav == null:
		return _open
	return nav.call("modal_owner") == self


func _safe_nav() -> Node:
	if not is_inside_tree():
		return null
	return get_node_or_null("/root/UiNav")


# Data helpers ---------------------------------------------------------------

func _club_info(club_id: String) -> Dictionary:
	if _catalog == null or not club_id.is_valid_int():
		return {}
	return _catalog.career_club(int(club_id))


func _player_info(pid: String) -> Dictionary:
	if _career != null and _catalog != null:
		var p := CareerPlayers.by_id(_career, _catalog, pid)
		if not p.is_empty():
			return p
	if _catalog != null and pid.is_valid_int():
		return _catalog.career_player(int(pid))
	return {}


func _player_name(pid: String) -> String:
	if pid.is_empty():
		return ""
	var info := _player_info(pid)
	return str(info.get("name", pid))


func _competition_label(comp_id: String) -> String:
	if _catalog == null or comp_id.is_empty():
		return comp_id
	var lg := _catalog.league_by_id(comp_id)
	if not lg.is_empty():
		return str(lg.get("name", comp_id))
	return comp_id


func _league_logo(comp_id: String) -> Texture2D:
	if _catalog == null or comp_id.is_empty():
		return null
	var lg := _catalog.league_by_id(comp_id)
	var path := str(lg.get("logo", ""))
	if path.is_empty():
		return null
	return UiAssets.usable_texture(UiAssets.load_texture_mipmapped(path.trim_prefix("/")))


func _club_logo(club: Dictionary) -> Texture2D:
	var path := str(club.get("career_logo", club.get("logo", "")))
	if path.is_empty():
		return null
	return UiAssets.usable_texture(UiAssets.load_texture_mipmapped(path.trim_prefix("/")))


static func _date_long(iso: String) -> String:
	if iso.length() < 10:
		return iso
	return UiText.format_date(int(iso.substr(0, 4)), int(iso.substr(5, 2)), int(iso.substr(8, 2)), true)


func _tex_rect() -> TextureRect:
	var tr := TextureRect.new()
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	tr.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return tr


func _label(px: int, font: Font, col: Color) -> Label:
	var l := Label.new()
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_override(&"font", font)
	l.add_theme_font_size_override(&"font_size", px)
	l.add_theme_color_override(&"font_color", col)
	return l
