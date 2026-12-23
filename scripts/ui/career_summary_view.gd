class_name CareerSummaryView
extends Control
# OFFICE > MY CAREER sub-screen: couch-readable manager card, OVERALL vs
# BY SEASON toggle (with season picker), trophy KPI cards, W/D/L & goals strip,
# biggest win/defeat, transfer records, and career club timeline.

signal closed
signal changed
signal state_changed

const MODES: Array[String] = ["OVERALL", "BY SEASON"]
const MODE_IDS: Array[String] = ["overall", "by_season"]
const GAP := 10.0
const TOP_CARD_H := 104.0
const TAB_H := 46.0

const COL_DARK := UiTokens.FOCUS_FILL
const COL_PANEL := UiTokens.TILE
const COL_CARD := Color(0.113725, 0.129412, 0.219608, 0.055)
const COL_POS := UiTokens.MARK_WIN
const COL_NEG := UiTokens.MARK_LOSS
const COL_ACCENT := UiTokens.RAIL
const COL_AMBER := UiTokens.INK
const COL_SLATE := UiTokens.INK_2

var _career: Career
var _catalog: TeamCatalog
var _open := false
var _mode := 0 # 0=overall, 1=by_season
var _season_idx := 0
var _overall: Dictionary = {}
var _seasons: Array = []
var _club_logo: Texture2D
var _tab_bar: UiTabBar

var _prev_season_rect := Rect2()
var _next_season_rect := Rect2()


func _mode_labels() -> Array[String]:
	return [
		UiText.t("career.summary.mode.overall"),
		UiText.t("career.summary.mode.by_season"),
	]


func _apply_locale() -> void:
	if _tab_bar != null:
		_tab_bar.set_labels(_mode_labels())
		_tab_bar.fit_width()
	queue_redraw()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	_tab_bar = UiTabBar.new()
	_tab_bar.name = "SummaryTabs"
	_tab_bar.setup(_mode_labels())
	_tab_bar.tab_selected.connect(_on_mode_selected)
	add_child(_tab_bar)
	_connect_nav()
	resized.connect(_layout)
	call_deferred("_layout")


func open(career: Career, catalog: TeamCatalog, payload: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	_open = true
	visible = true
	var sub := str(payload.get("subtab", "overall")).to_lower()
	var idx := MODE_IDS.find(sub)
	_mode = idx if idx >= 0 else 0
	_season_idx = 0
	_tab_bar.select_tab(_mode, false)
	refresh()
	_layout()
	state_changed.emit()


func close() -> void:
	_open = false
	visible = false


func refresh() -> void:
	if _career == null:
		return
	_overall = CareerSummary.overall_view(_career, _catalog)
	_seasons = CareerSummary.season_views(_career, _catalog)
	_season_idx = clampi(_season_idx, 0, maxi(0, _seasons.size() - 1))
	_club_logo = null
	if _catalog != null and not CareerJobs.is_unemployed(_career) and _career.club_id.is_valid_int():
		var club := _catalog.career_club(int(_career.club_id))
		var path := str(club.get("career_logo", club.get("logo", "")))
		if not path.is_empty():
			_club_logo = UiAssets.usable_texture(UiAssets.load_texture_mipmapped(path.trim_prefix("/")))
	queue_redraw()


func focus_initial() -> void:
	if get_viewport() != null:
		get_viewport().gui_release_focus()
	queue_redraw()


func active_mode() -> String:
	return MODE_IDS[_mode]


func switch_mode(mode_id: String) -> void:
	var idx := MODE_IDS.find(mode_id.to_lower())
	if idx >= 0:
		_on_mode_selected(idx)


func season_count() -> int:
	return _seasons.size()


func selected_season_index() -> int:
	return _season_idx


func selected_season() -> Dictionary:
	if _seasons.is_empty():
		return {}
	return _seasons[clampi(_season_idx, 0, _seasons.size() - 1)]


func select_season(index: int) -> void:
	if _seasons.is_empty():
		return
	_season_idx = clampi(index, 0, _seasons.size() - 1)
	queue_redraw()
	state_changed.emit()


func status() -> String:
	return ""


func status_error() -> bool:
	return false


func hints() -> Array:
	var nav := _ui_nav()
	var gp: bool = nav != null and bool(nav.call("using_gamepad"))
	var out: Array = [
		{"keys": ["LB", "RB"] if gp else ["Q", "E"], "label": UiText.t("career.summary.hint.mode")},
	]
	if _mode == 1 and _seasons.size() > 1:
		out.append({"keys": ["←", "→"], "label": UiText.t("career.summary.hint.season")})
	out.append({"keys": ["B"] if gp else ["ESC"], "label": UiText.t("career.board.hint.office")})
	return out


func _layout() -> void:
	if _tab_bar != null:
		_tab_bar.position = Vector2(0.0, TOP_CARD_H + GAP)
		_tab_bar.fit_width()
	queue_redraw()


func _on_mode_selected(index: int) -> void:
	_mode = clampi(index, 0, MODES.size() - 1)
	_tab_bar.select_tab(_mode, false)
	queue_redraw()
	state_changed.emit()


# Input ----------------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _ui_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.cancelled.connect(_on_nav_cancelled)
	nav.tab_previous.connect(_on_nav_tab_prev)
	nav.tab_next.connect(_on_nav_tab_next)


func _input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree():
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_Q:
				get_viewport().set_input_as_handled()
				_on_nav_tab_prev()
			elif ke.keycode == KEY_E:
				get_viewport().set_input_as_handled()
				_on_nav_tab_next()


func _gui_input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree():
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT and _mode == 1 and _seasons.size() > 1:
			if _prev_season_rect.has_point(mb.position):
				_step_season(-1)
			elif _next_season_rect.has_point(mb.position):
				_step_season(1)


func _on_nav_tab_prev() -> void:
	if not _open or not is_visible_in_tree():
		return
	_on_mode_selected(posmod(_mode - 1, MODES.size()))


func _on_nav_tab_next() -> void:
	if not _open or not is_visible_in_tree():
		return
	_on_mode_selected(posmod(_mode + 1, MODES.size()))


func _on_nav_moved(dir: Vector2i) -> void:
	if not _open or not is_visible_in_tree():
		return
	if _mode == 1 and _seasons.size() > 1:
		if dir == Vector2i.LEFT:
			_step_season(-1)
		elif dir == Vector2i.RIGHT:
			_step_season(1)


func _step_season(delta: int) -> void:
	if _seasons.is_empty():
		return
	_season_idx = posmod(_season_idx + delta, _seasons.size())
	queue_redraw()
	state_changed.emit()


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree():
		return
	closed.emit()


# Drawing --------------------------------------------------------------------

func _draw() -> void:
	if not visible or size.x <= 0.0 or size.y <= 0.0 or _career == null:
		return
	_prev_season_rect = Rect2()
	_next_season_rect = Rect2()

	# 1. Top Manager Card
	_draw_manager_card(Rect2(0.0, 0.0, size.x, TOP_CARD_H))

	# 2. Season selector pill on the right of the tab bar when BY SEASON is active
	var tab_y := TOP_CARD_H + GAP
	if _mode == 1:
		_draw_season_picker(Rect2(360.0, tab_y, size.x - 360.0, TAB_H))

	# 3. Active stats view (OVERALL or selected season)
	var body_y := tab_y + TAB_H + GAP
	var body_h := maxf(180.0, size.y - body_y)
	var data: Dictionary = _overall if _mode == 0 else selected_season()
	if data.is_empty():
		var empty_r := Rect2(0.0, body_y, size.x, body_h)
		draw_rect(empty_r, COL_PANEL, true)
		draw_string(UiTheme.inter(600), Vector2(28.0, body_y + 48.0),
			UiText.t("career.summary.empty"),
			HORIZONTAL_ALIGNMENT_LEFT, size.x - 56.0, 18, UiTokens.INK_2)
		return

	# KPI Trophy Strip (4 cards)
	var kpi_h := 104.0
	var kpi_w := (size.x - GAP * 3.0) / 4.0
	var kpis := [
		{"cap": UiText.t("career.summary.kpi.league_titles"), "val": str(int(data.get("league_titles", 0))), "col": COL_AMBER},
		{"cap": UiText.t("career.summary.kpi.domestic_cups"), "val": str(int(data.get("domestic_cups", 0))), "col": COL_ACCENT},
		{"cap": UiText.t("career.summary.kpi.continental_cups"), "val": str(int(data.get("continental_cups", 0))), "col": COL_POS},
		{"cap": UiText.t("career.summary.kpi.win_rate"), "val": "%.1f%%" % float(data.get("win_rate", 0.0)), "col": COL_DARK},
	]
	for i in range(4):
		var kr := Rect2(i * (kpi_w + GAP), body_y, kpi_w, kpi_h)
		draw_rect(kr, COL_PANEL, true)
		draw_rect(Rect2(kr.position.x, kr.position.y, 4.0, kr.size.y), UiTokens.RAIL if i == 3 else Color(UiTokens.INK, 0.16), true)
		draw_rect(kr, UiTokens.TABLE_DIVIDER, false, 1.0)
		draw_string(UiTheme.inter(700), Vector2(kr.position.x + 20.0, kr.position.y + 30.0),
			str(kpis[i]["cap"]), HORIZONTAL_ALIGNMENT_LEFT, kr.size.x - 40.0, 14, UiTokens.INK_2)
		draw_string(UiTheme.barlow(700), Vector2(kr.position.x + 20.0, kr.position.y + 82.0),
			str(kpis[i]["val"]), HORIZONTAL_ALIGNMENT_LEFT, kr.size.x - 40.0, 42, UiTokens.INK)

	# Bottom split: Left (Record + Biggest Win/Defeat) | Right (Transfers + Career Timeline)
	var split_y := body_y + kpi_h + GAP
	var split_h := maxf(160.0, size.y - split_y)
	var left_w := floorf((size.x - GAP) * 0.52)
	var right_x := left_w + GAP
	var right_w := size.x - right_x

	_draw_record_column(Rect2(0.0, split_y, left_w, split_h), data)
	_draw_transfers_timeline_column(Rect2(right_x, split_y, right_w, split_h), data)


func _draw_manager_card(r: Rect2) -> void:
	draw_rect(r, COL_DARK, true)
	var unemployed := CareerJobs.is_unemployed(_career)

	# Crest / free-agent emblem
	var icon_r := Rect2(r.position.x + 22.0, r.position.y + 20.0, 64.0, 64.0)
	if _club_logo != null:
		draw_texture_rect(_club_logo, icon_r, false)
	else:
		draw_rect(icon_r, Color(1.0, 1.0, 1.0, 0.10), true)
		var fallback := UiIcon.texture("layers")
		if fallback != null:
			draw_texture_rect(fallback, icon_r.grow(-14.0), false, Color(1.0, 1.0, 1.0, 0.8))

	var mgr := _career.manager
	var tx := icon_r.end.x + 22.0
	draw_string(UiTheme.barlow(700), Vector2(tx, r.position.y + 46.0),
		UiText.upper(mgr.name), HORIZONTAL_ALIGNMENT_LEFT, 560.0, 32, Color.WHITE)

	var nat_name := mgr.nationality
	if nat_name.is_empty() and _catalog != null and mgr.nationality_id.is_valid_int():
		nat_name = str(_catalog.country_by_id(int(mgr.nationality_id)).get("name", ""))
	var nat_display := UiText.country(nat_name) if not nat_name.is_empty() else ""
	var club_line := UiText.t("career.summary.free_agent_unemployed")
	if not unemployed and _catalog != null and _career.club_id.is_valid_int():
		var club := _catalog.career_club(int(_career.club_id))
		club_line = "%s · %s" % [str(club.get("name", "")), str(club.get("league_name", ""))]
	var subtitle := ("%s  ·  %s" % [nat_display, club_line]) if not nat_display.is_empty() else club_line
	draw_string(UiTheme.inter(500), Vector2(tx, r.position.y + 78.0),
		subtitle, HORIZONTAL_ALIGNMENT_LEFT, 600.0, 16, Color("cbd5e1"))

	# Right KPI pills: WEEKLY SALARY · AUTH · CLUBS MANAGED
	var sal := int(_overall.get("manager_salary", 0))
	var auth := CareerBoard.authority(_career, _catalog)
	var clubs_n := int(_overall.get("clubs_count", 0))
	var pills := [
		{"cap": UiText.t("career.summary.weekly_salary"), "val": UiText.t("career.hub.free_agent") if unemployed or sal <= 0 else UiText.format_money(sal, true), "col": COL_POS},
		{"cap": UiText.t("career.summary.authority"), "val": "%d / 100" % auth, "col": COL_ACCENT},
		{"cap": UiText.t("career.summary.clubs_managed"), "val": str(clubs_n), "col": COL_AMBER},
	]
	var pill_w := 184.0
	var px := r.end.x - 20.0 - float(pills.size()) * (pill_w + 10.0) + 10.0
	for p in pills:
		var pr := Rect2(px, r.position.y + 18.0, pill_w, r.size.y - 36.0)
		draw_rect(pr, Color(1.0, 1.0, 1.0, 0.07), true)
		draw_rect(Rect2(pr.position.x, pr.position.y, 3.0, pr.size.y), UiTokens.RAIL, true)
		draw_string(UiTheme.inter(600), Vector2(pr.position.x + 14.0, pr.position.y + 24.0),
			str(p["cap"]), HORIZONTAL_ALIGNMENT_LEFT, pr.size.x - 22.0, 14, UiTokens.FOCUS_INK_2)
		draw_string(UiTheme.barlow(700), Vector2(pr.position.x + 14.0, pr.position.y + 56.0),
			str(p["val"]), HORIZONTAL_ALIGNMENT_LEFT, pr.size.x - 22.0, 24, UiTokens.FOCUS_INK)
		px += pill_w + 10.0


func _draw_season_picker(r: Rect2) -> void:
	draw_rect(r, COL_PANEL, true)
	draw_rect(r, Color(0.0, 0.0, 0.0, 0.08), false, 1.0)
	if _seasons.is_empty():
		draw_string(UiTheme.inter(600), Vector2(r.position.x + 18.0, r.position.y + 30.0),
			UiText.t("career.summary.no_seasons"), HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 36.0, 15, UiTokens.INK_2)
		return
	var s := selected_season()
	var pos := int(s.get("final_position", 0))
	var pos_str := "#%d" % pos if pos > 0 else UiText.t("career.summary.in_progress")
	var text := "%s  ·  %s  (%s)  ·  %s" % [
		str(s.get("season_label", "")),
		str(s.get("club_name", "")),
		str(s.get("league_name", "")),
		pos_str,
	]
	if _seasons.size() > 1:
		_prev_season_rect = Rect2(r.position.x + 8.0, r.position.y + 6.0, 42.0, r.size.y - 12.0)
		_next_season_rect = Rect2(r.end.x - 50.0, r.position.y + 6.0, 42.0, r.size.y - 12.0)
		draw_rect(_prev_season_rect, COL_CARD, true)
		draw_rect(_next_season_rect, COL_CARD, true)
		draw_string(UiTheme.barlow(700), Vector2(_prev_season_rect.position.x, _prev_season_rect.position.y + 24.0),
			"<", HORIZONTAL_ALIGNMENT_CENTER, _prev_season_rect.size.x, 22, UiTokens.INK)
		draw_string(UiTheme.barlow(700), Vector2(_next_season_rect.position.x, _next_season_rect.position.y + 24.0),
			">", HORIZONTAL_ALIGNMENT_CENTER, _next_season_rect.size.x, 22, UiTokens.INK)
	draw_string(UiTheme.barlow(700), Vector2(r.position.x + 60.0, r.position.y + 30.0),
		text, HORIZONTAL_ALIGNMENT_CENTER, r.size.x - 120.0, 20, UiTokens.INK)


func _draw_record_column(r: Rect2, data: Dictionary) -> void:
	var strip_h := 132.0
	var strip_r := Rect2(r.position.x, r.position.y, r.size.x, strip_h)
	draw_rect(strip_r, COL_PANEL, true)
	draw_rect(strip_r, Color(0.0, 0.0, 0.0, 0.08), false, 1.0)
	draw_string(UiTheme.inter(700), Vector2(strip_r.position.x + 22.0, strip_r.position.y + 30.0),
		UiText.t("career.summary.match_record"), HORIZONTAL_ALIGNMENT_LEFT, strip_r.size.x - 44.0, 14, UiTokens.INK_2)

	var gd := int(data.get("gd", 0))
	var cols := [
		[UiText.t("table.col.p"), str(int(data.get("played", 0))), UiTokens.INK],
		[UiText.t("table.col.w"), str(int(data.get("won", 0))), COL_POS],
		[UiText.t("table.col.d"), str(int(data.get("drawn", 0))), COL_SLATE],
		[UiText.t("table.col.l"), str(int(data.get("lost", 0))), COL_NEG],
		[UiText.t("table.col.gf"), str(int(data.get("gf", 0))), UiTokens.INK],
		[UiText.t("table.col.ga"), str(int(data.get("ga", 0))), UiTokens.INK],
		[UiText.t("table.col.gd"), "%+d" % gd, COL_POS if gd >= 0 else COL_NEG],
	]
	var cw := (strip_r.size.x - 44.0) / float(cols.size())
	for i in range(cols.size()):
		var cx := strip_r.position.x + 22.0 + float(i) * cw
		draw_string(UiTheme.inter(700), Vector2(cx, strip_r.position.y + 62.0),
			str(cols[i][0]), HORIZONTAL_ALIGNMENT_CENTER, cw, 15, UiTokens.INK_2)
		draw_string(UiTheme.barlow(700), Vector2(cx, strip_r.position.y + 108.0),
			str(cols[i][1]), HORIZONTAL_ALIGNMENT_CENTER, cw, 34, cols[i][2])

	# Biggest Win & Biggest Defeat cards
	var bot_y := strip_r.end.y + GAP
	var bot_h := maxf(110.0, r.end.y - bot_y)
	var half_w := (r.size.x - GAP) * 0.5
	_draw_match_highlight(Rect2(r.position.x, bot_y, half_w, bot_h),
		UiText.t("career.summary.biggest_win"), data.get("biggest_win"), COL_POS)
	_draw_match_highlight(Rect2(r.position.x + half_w + GAP, bot_y, r.size.x - half_w - GAP, bot_h),
		UiText.t("career.summary.biggest_defeat"), data.get("biggest_defeat"), COL_NEG)


func _draw_match_highlight(r: Rect2, title: String, rec, accent: Color) -> void:
	draw_rect(r, COL_PANEL, true)
	draw_rect(Rect2(r.position.x, r.position.y, 5.0, r.size.y), accent, true)
	draw_rect(r, Color(0.0, 0.0, 0.0, 0.08), false, 1.0)
	draw_string(UiTheme.inter(700), Vector2(r.position.x + 20.0, r.position.y + 32.0),
		title, HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 36.0, 14, UiTokens.INK_2)
	if rec is Dictionary:
		var score := "%d – %d" % [int(rec.get("gf", 0)), int(rec.get("ga", 0))]
		draw_string(UiTheme.barlow(700), Vector2(r.position.x + 20.0, r.position.y + 82.0),
			score, HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 36.0, 38, accent)
		var opp := str(rec.get("opponent", rec.get("opponent_name", "")))
		draw_string(UiTheme.inter(600), Vector2(r.position.x + 20.0, r.position.y + 114.0),
			UiText.t("career.hub.match.vs_opponent", {"club": UiText.ltr_isolate(opp)}) if not opp.is_empty() else "",
			HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 36.0, 16, UiTokens.INK)
		draw_string(UiTheme.inter(500), Vector2(r.position.x + 20.0, r.end.y - 18.0),
			str(rec.get("date", "")), HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 36.0, 14, UiTokens.INK_2)
	else:
		draw_string(UiTheme.barlow(700), Vector2(r.position.x + 20.0, r.position.y + 82.0),
			"—", HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 36.0, 36, UiTokens.INK_2)


func _draw_transfers_timeline_column(r: Rect2, data: Dictionary) -> void:
	var tr_h := 132.0
	var tr_r := Rect2(r.position.x, r.position.y, r.size.x, tr_h)
	draw_rect(tr_r, COL_PANEL, true)
	draw_rect(tr_r, Color(0.0, 0.0, 0.0, 0.08), false, 1.0)
	draw_string(UiTheme.inter(700), Vector2(tr_r.position.x + 22.0, tr_r.position.y + 30.0),
		UiText.t("career.summary.transfer_record"), HORIZONTAL_ALIGNMENT_LEFT, tr_r.size.x - 44.0, 14, UiTokens.INK_2)

	var rec_tr = data.get("record_transfer")
	var rec_val := "—"
	var rec_sub := UiText.t("career.summary.no_record_transfer")
	if rec_tr is Dictionary and int(rec_tr.get("amount", 0)) > 0:
		rec_val = UiText.format_money(int(rec_tr.get("amount", 0)))
		rec_sub = str(rec_tr.get("player_name", ""))
	var earned := UiText.format_money(int(data.get("total_earned", 0)))
	var spent := UiText.format_money(int(data.get("total_spent", 0)))

	var cw := (tr_r.size.x - 44.0) / 3.0
	var items := [
		[UiText.t("career.summary.record_transfer"), rec_val, rec_sub, UiTokens.INK],
		[UiText.t("career.summary.total_earned"), earned, UiText.t("career.summary.transfer_sales"), UiTokens.INK],
		[UiText.t("career.summary.total_spent"), spent, UiText.t("career.summary.transfer_signings"), UiTokens.INK],
	]
	for i in range(3):
		var ix := tr_r.position.x + 22.0 + float(i) * cw
		draw_string(UiTheme.inter(600), Vector2(ix, tr_r.position.y + 56.0),
			str(items[i][0]), HORIZONTAL_ALIGNMENT_LEFT, cw - 12.0, 14, UiTokens.INK_2)
		draw_string(UiTheme.barlow(700), Vector2(ix, tr_r.position.y + 92.0),
			str(items[i][1]), HORIZONTAL_ALIGNMENT_LEFT, cw - 12.0, 28, items[i][3])
		draw_string(UiTheme.inter(500), Vector2(ix, tr_r.end.y - 14.0),
			str(items[i][2]), HORIZONTAL_ALIGNMENT_LEFT, cw - 12.0, 14, UiTokens.INK_2)

	# Career Timeline
	var tl_y := tr_r.end.y + GAP
	var tl_r := Rect2(r.position.x, tl_y, r.size.x, maxf(110.0, r.end.y - tl_y))
	draw_rect(tl_r, COL_PANEL, true)
	draw_rect(tl_r, Color(0.0, 0.0, 0.0, 0.08), false, 1.0)
	draw_string(UiTheme.inter(700), Vector2(tl_r.position.x + 22.0, tl_r.position.y + 30.0),
		UiText.t("career.summary.timeline"), HORIZONTAL_ALIGNMENT_LEFT, tl_r.size.x - 44.0, 14, UiTokens.INK_2)

	var clubs: Array = _overall.get("clubs", [])
	if clubs.is_empty():
		draw_string(UiTheme.inter(500), Vector2(tl_r.position.x + 22.0, tl_r.position.y + 66.0),
			UiText.t("career.summary.no_club_history"), HORIZONTAL_ALIGNMENT_LEFT, tl_r.size.x - 44.0, 15, UiTokens.INK_2)
		return
	var ry := tl_r.position.y + 44.0
	for i in range(clubs.size() - 1, -1, -1):
		if ry + 34.0 > tl_r.end.y - 8.0:
			break
		var stint = clubs[i]
		if not (stint is Dictionary):
			continue
		var from_d := str(stint.get("from_date", "")).substr(0, 7)
		var to_d := str(stint.get("to_date", "")).substr(0, 7)
		var span := "%s – %s" % [from_d, to_d if not to_d.is_empty() else UiText.t("career.summary.present")]
		var raw_reason := str(stint.get("exit_reason", "")).to_lower()
		var reason := UiText.t("career.summary.current")
		if not raw_reason.is_empty():
			var rk := "career.summary.exit." + raw_reason
			var r_txt := UiText._lookup(UiText.locale(), rk)
			if r_txt.is_empty():
				r_txt = UiText._lookup(UiText.FALLBACK, rk)
			reason = r_txt if not r_txt.is_empty() else UiText.upper(raw_reason)
		draw_rect(Rect2(tl_r.position.x + 22.0, ry, tl_r.size.x - 44.0, 32.0), COL_CARD, true)
		draw_string(UiTheme.barlow(700), Vector2(tl_r.position.x + 32.0, ry + 23.0),
			str(stint.get("club_name", "")), HORIZONTAL_ALIGNMENT_LEFT, tl_r.size.x * 0.44, 18, UiTokens.INK)
		draw_string(UiTheme.inter(600), Vector2(tl_r.position.x + 32.0, ry + 22.0),
			"%s  ·  %s" % [span, reason], HORIZONTAL_ALIGNMENT_RIGHT, tl_r.size.x - 64.0, 14, UiTokens.INK_2)
		ry += 38.0


func _ui_nav() -> Node:
	return get_node_or_null("/root/UiNav")
