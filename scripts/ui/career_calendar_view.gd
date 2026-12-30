class_name CareerCalendarView
extends Control
# Monthly calendar screen (1480 x 626.4) for SEASON > CALENDAR.
# Left panel (~1020x626, light): 6x7 day grid ordered by UiCalendarLocale,
# transfer window marker, competition color bars, opponent crests, and W/D/L
# score pills on played match cells.
# Right panel (~450x626, dark): selected day details, simulation progress,
# and 5-item legend. Smooth non-stop day-by-day simulation over
# CareerCalendarSim.step_day with immediate per-day cell updates and
# Simulation Summary modal.

signal closed
signal changed
signal state_changed
signal inbox_requested
signal sim_day_applied(date: String, step_result: Dictionary)

const LEFT_W := 1020.0
const PANEL_GAP := 10.0
const HEADER_H := 52.0
const WEEK_H := 28.0
const CELL_GAP := 3.0
const DAY_TICK := 0.20
const MATCH_PAUSE := 0.85

const MONTHS_FULL := [
	"JANUARY", "FEBRUARY", "MARCH", "APRIL", "MAY", "JUNE",
	"JULY", "AUGUST", "SEPTEMBER", "OCTOBER", "NOVEMBER", "DECEMBER",
]

const COL_LEAGUE := Color("d49a1a")
const COL_CUP := Color("7e4bc4")
const COL_CONTINENTAL := Color("2b66d9")
const COL_SUPERCUP := Color("149999")
const COL_WINDOW := Color("2f7d4f")
const COL_WIN := Color("1f7a44")
const COL_DRAW := Color("b07a12")
const COL_LOSS := Color("b23a48")

var _career: Career
var _catalog: TeamCatalog
var _open := false
var _locale_override := ""

var _view_year := 2026
var _view_month := 7
var _min_date := ""
var _max_date := ""
var _min_ym := 0
var _max_ym := 0
var _selected_date := ""
var _own_by_date: Dictionary = {}

# Simulation state
var _simulating := false
var _cancel_sim := false
var _sim_target := ""
var _sim_total_days := 0
var _sim_done_days := 0
var _sim_wins := 0
var _sim_draws := 0
var _sim_losses := 0

# Nodes
var _left_panel: Panel
var _month_title: Label
var _today_badge: Label
var _weekday_labels: Array[Label] = []
var _cells: Array[_DayCell] = []
var _cells_by_date: Dictionary = {}

var _right_panel: Panel
var _info_comp: Label
var _info_date: Label
var _info_window: Label
var _info_body: Control
var _info_sim_box: VBoxContainer
var _sim_title_lbl: Label
var _sim_date_lbl: Label
var _sim_bar_bg: ColorRect
var _sim_bar_fill: ColorRect
var _sim_progress_lbl: Label
var _sim_wdl_lbl: Label
var _sim_stop_lbl: Label
var _info_match_box: VBoxContainer
var _info_empty_box: VBoxContainer
var _legend_box: Control

var _report_modal: CareerMatchReportModal
var _confirm_modal: UiModal
var _confirm_target := ""
var _summary_modal: _SimulationSummaryModal
var _modal_just_closed := false


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	_build()
	_connect_nav()
	resized.connect(_layout)
	call_deferred("_layout")


func open(career: Career, catalog: TeamCatalog, payload: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	_open = true
	visible = true
	_locale_override = str(payload.get("locale", ""))
	_compute_bounds()
	_index_own_fixtures()
	var focus_date := str(payload.get("date", _career.date))
	if focus_date.length() < 10:
		focus_date = _career.date
	_selected_date = focus_date
	_set_view_month(int(focus_date.substr(0, 4)), int(focus_date.substr(5, 2)), false)
	_refresh_weekdays()
	_rebuild_grid()
	_refresh_right_panel()
	_layout()
	call_deferred("focus_initial")


func close() -> void:
	_cancel_sim = true
	_simulating = false
	_open = false
	visible = false
	if _report_modal != null and _report_modal.is_open():
		_report_modal.close()
	if _confirm_modal != null and _confirm_modal.is_open():
		_close_confirm_modal()
	if _summary_modal != null and _summary_modal.is_open():
		_summary_modal.close()


func refresh() -> void:
	if not _open or _career == null:
		return
	_compute_bounds()
	_index_own_fixtures()
	_rebuild_grid()
	_refresh_right_panel()


func _apply_locale() -> void:
	if _month_title != null:
		_month_title.text = "%s %04d" % [UiText.upper(UiText.format_month(_view_month, false)), _view_year]
	if _sim_title_lbl != null:
		_sim_title_lbl.text = UiText.t("career.calendar.simulating")
	if _sim_stop_lbl != null:
		_sim_stop_lbl.text = UiText.t("career.calendar.sim_stop_hint")
	_refresh_weekdays()
	if _legend_box != null:
		_legend_box.queue_redraw()
	if _career != null:
		_today_badge.text = UiText.t("career.calendar.today_badge", {"date": CareerHubModel.short_date(_career.date)})
		for c in _cells:
			c.queue_redraw()
		_refresh_right_panel()
	if _report_modal != null and _report_modal.has_method("_apply_locale"):
		_report_modal.call("_apply_locale")
	if _summary_modal != null:
		_summary_modal._apply_locale()
	if _confirm_modal != null and _confirm_modal.is_open() and not _confirm_target.is_empty():
		var target := _confirm_target
		_confirm_modal.close()
		_open_confirm_modal(target)


func focus_initial() -> void:
	if not _open or not is_inside_tree():
		return
	var cell := _cells_by_date.get(_selected_date) as _DayCell
	if cell == null or cell.disabled:
		cell = _cells_by_date.get(_career.date) as _DayCell
	if cell == null or cell.disabled:
		for c in _cells:
			if c.in_month and not c.disabled:
				cell = c
				break
	if cell != null:
		_selected_date = cell.date
		cell.grab_focus()
		_refresh_right_panel()


func hints() -> Array:
	var nav := _safe_nav()
	var gp: bool = nav != null and bool(nav.call("using_gamepad"))
	if _simulating:
		return [{"keys": ["B"] if gp else ["ESC"], "label": UiText.t("career.calendar.hint.stop_sim")}]
	var out: Array = [
		{"keys": ["LB", "RB"] if gp else ["Q", "E"], "label": UiText.t("career.calendar.hint.month")},
	]
	if _career != null and _selected_date > _career.date and _date_in_range(_selected_date):
		out.append({"keys": ["A"] if gp else ["ENTER"], "label": UiText.t("career.calendar.hint.sim_to_date")})
	out.append({"keys": ["B"] if gp else ["ESC"], "label": UiText.t("career.hint.back")})
	return out


func status() -> String:
	return ""


func status_error() -> bool:
	return false


# Test/inspection helpers ----------------------------------------------------

func weekday_headers() -> Array[String]:
	var out: Array[String] = []
	for lbl in _weekday_labels:
		out.append(lbl.text)
	return out


func current_month_label() -> String:
	return _month_title.text if _month_title != null else ""


func selected_date() -> String:
	return _selected_date


func cell_for_date(date: String) -> Control:
	return _cells_by_date.get(date) as Control


func is_simulating() -> bool:
	return _simulating


func report_modal() -> CareerMatchReportModal:
	return _report_modal


func confirm_modal() -> UiModal:
	return _confirm_modal


func summary_modal() -> Control:
	return _summary_modal


func select_date(date: String) -> void:
	if date.length() < 10:
		return
	var y := int(date.substr(0, 4))
	var m := int(date.substr(5, 2))
	if y != _view_year or m != _view_month:
		_set_view_month(y, m, true)
	_selected_date = date
	var cell := _cells_by_date.get(date) as _DayCell
	if cell != null and not cell.disabled and is_inside_tree():
		cell.grab_focus()
	_refresh_right_panel()
	state_changed.emit()


func change_month(delta: int) -> void:
	if _simulating or delta == 0:
		return
	var cur := _view_year * 12 + (_view_month - 1)
	var nxt := clampi(cur + delta, _min_ym, _max_ym)
	if nxt == cur:
		return
	var ny := int(nxt / 12)
	var nm := (nxt % 12) + 1
	_set_view_month(ny, nm, true)
	# Focus first valid day in new month (prefer TODAY if in this month)
	var picked: _DayCell = null
	if _career != null:
		var today_c := _cells_by_date.get(_career.date) as _DayCell
		if today_c != null and today_c.in_month and not today_c.disabled:
			picked = today_c
	if picked == null:
		for c in _cells:
			if c.in_month and not c.disabled:
				picked = c
				break
	if picked != null:
		_selected_date = picked.date
		if is_inside_tree():
			picked.grab_focus()
	else:
		if is_inside_tree():
			var owner := get_viewport().gui_get_focus_owner()
			if owner is _DayCell:
				owner.release_focus()
		if _career != null:
			_selected_date = _career.date
	_refresh_right_panel()
	state_changed.emit()


func set_locale_override(loc: String) -> void:
	_locale_override = loc
	_refresh_weekdays()
	_rebuild_grid()


func request_cancel_simulation() -> void:
	if _simulating:
		_cancel_sim = true


# Build ----------------------------------------------------------------------

func _build() -> void:
	_left_panel = Panel.new()
	_left_panel.name = "LeftPanel"
	var lbox := StyleBoxFlat.new()
	lbox.bg_color = Color(UiTokens.TILE, 1.0)
	_left_panel.add_theme_stylebox_override(&"panel", lbox)
	add_child(_left_panel)

	_month_title = _label(26, UiTheme.barlow(700), UiTokens.INK)
	_month_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_left_panel.add_child(_month_title)

	_today_badge = _label(13, UiTheme.inter(700), UiTokens.FOCUS_INK)
	_today_badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var tbg := StyleBoxFlat.new()
	tbg.bg_color = UiTokens.FOCUS_FILL
	tbg.content_margin_left = 10
	tbg.content_margin_right = 10
	_today_badge.add_theme_stylebox_override(&"normal", tbg)
	_left_panel.add_child(_today_badge)

	for i in range(7):
		var wl := _label(12, UiTheme.inter(700), UiTokens.INK_2)
		wl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_left_panel.add_child(wl)
		_weekday_labels.append(wl)

	for i in range(42):
		var cell := _DayCell.new()
		cell.name = "DayCell_%02d" % i
		cell.grid_index = i
		cell.focus_entered.connect(_on_cell_focused.bind(cell))
		cell.pressed.connect(_on_cell_activated.bind(cell))
		_left_panel.add_child(cell)
		_cells.append(cell)

	# Right dark info panel
	_right_panel = Panel.new()
	_right_panel.name = "RightPanel"
	var rbox := StyleBoxFlat.new()
	rbox.bg_color = UiTokens.FOCUS_FILL
	_right_panel.add_theme_stylebox_override(&"panel", rbox)
	add_child(_right_panel)

	_info_comp = _label(13, UiTheme.inter(700), UiTokens.FOCUS_MARK)
	_right_panel.add_child(_info_comp)
	_info_date = _label(28, UiTheme.barlow(700), UiTokens.FOCUS_INK)
	_right_panel.add_child(_info_date)
	_info_window = _label(12, UiTheme.inter(700), Color("88e0a8"))
	_right_panel.add_child(_info_window)

	_info_body = Control.new()
	_info_body.name = "InfoBody"
	_right_panel.add_child(_info_body)

	# Simulating block
	_info_sim_box = VBoxContainer.new()
	_info_sim_box.visible = false
	_info_sim_box.add_theme_constant_override(&"separation", 10)
	_info_body.add_child(_info_sim_box)
	_sim_title_lbl = _label(22, UiTheme.barlow(700), UiTokens.FOCUS_MARK)
	_sim_title_lbl.text = UiText.t("career.calendar.simulating")
	_info_sim_box.add_child(_sim_title_lbl)
	_sim_date_lbl = _label(18, UiTheme.inter(600), UiTokens.FOCUS_INK)
	_info_sim_box.add_child(_sim_date_lbl)
	var bar_wrap := Control.new()
	bar_wrap.custom_minimum_size = Vector2(0.0, 12.0)
	_sim_bar_bg = ColorRect.new()
	_sim_bar_bg.color = Color(1.0, 1.0, 1.0, 0.16)
	_sim_bar_bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bar_wrap.add_child(_sim_bar_bg)
	_sim_bar_fill = ColorRect.new()
	_sim_bar_fill.color = UiTokens.FOCUS_MARK
	_sim_bar_fill.position = Vector2.ZERO
	_sim_bar_fill.size = Vector2(0.0, 12.0)
	bar_wrap.add_child(_sim_bar_fill)
	_info_sim_box.add_child(bar_wrap)
	_sim_progress_lbl = _label(14, UiTheme.inter(600), UiTokens.FOCUS_INK_2)
	_info_sim_box.add_child(_sim_progress_lbl)
	_sim_wdl_lbl = _label(16, UiTheme.inter(700), UiTokens.FOCUS_INK)
	_info_sim_box.add_child(_sim_wdl_lbl)
	_sim_stop_lbl = _label(13, UiTheme.inter(600), UiTokens.FOCUS_INK_2)
	_sim_stop_lbl.text = UiText.t("career.calendar.sim_stop_hint")
	_info_sim_box.add_child(_sim_stop_lbl)

	# Match details block
	_info_match_box = VBoxContainer.new()
	_info_match_box.visible = false
	_info_match_box.add_theme_constant_override(&"separation", 8)
	_info_body.add_child(_info_match_box)

	# Empty day block
	_info_empty_box = VBoxContainer.new()
	_info_empty_box.visible = false
	_info_empty_box.add_theme_constant_override(&"separation", 10)
	_info_body.add_child(_info_empty_box)

	# Bottom 5-item legend
	_legend_box = _LegendStrip.new()
	_legend_box.name = "Legend"
	_right_panel.add_child(_legend_box)

	# Modals
	_report_modal = CareerMatchReportModal.new()
	_report_modal.name = "MatchReportModal"
	_report_modal.closed.connect(func() -> void:
		_arm_modal_guard()
		state_changed.emit()
		call_deferred("focus_initial"))
	add_child(_report_modal)

	_confirm_modal = UiModal.new()
	_confirm_modal.name = "SimulateConfirmModal"
	_confirm_modal.action_chosen.connect(_on_confirm_action)
	_confirm_modal.closed.connect(_on_confirm_closed)
	add_child(_confirm_modal)

	_summary_modal = _SimulationSummaryModal.new()
	_summary_modal.name = "SimulationSummaryModal"
	_summary_modal.open_inbox_requested.connect(func() -> void: inbox_requested.emit())
	_summary_modal.closed.connect(func() -> void:
		_arm_modal_guard()
		_refresh_right_panel()
		state_changed.emit()
		call_deferred("focus_initial"))
	add_child(_summary_modal)


func _layout() -> void:
	if _left_panel == null or size.x <= 0.0 or size.y <= 0.0:
		return
	var lw := minf(LEFT_W, floorf(size.x * 0.69))
	var rw := size.x - lw - PANEL_GAP
	_left_panel.position = Vector2.ZERO
	_left_panel.size = Vector2(lw, size.y)

	_month_title.position = Vector2(160.0, 8.0)
	_month_title.size = Vector2(lw - 320.0, 36.0)
	_today_badge.position = Vector2(lw - 160.0, 12.0)
	_today_badge.size = Vector2(146.0, 28.0)

	var pad_x := 10.0
	var grid_w := lw - pad_x * 2.0
	var cell_w := floorf((grid_w - CELL_GAP * 6.0) / 7.0)
	for i in range(7):
		_weekday_labels[i].position = Vector2(pad_x + float(i) * (cell_w + CELL_GAP), HEADER_H)
		_weekday_labels[i].size = Vector2(cell_w, WEEK_H)

	var grid_top := HEADER_H + WEEK_H + 2.0
	var grid_h := size.y - grid_top - 10.0
	var cell_h := floorf((grid_h - CELL_GAP * 5.0) / 6.0)
	for idx in range(42):
		var row := int(idx / 7)
		var col := idx % 7
		var cell := _cells[idx]
		cell.position = Vector2(
			pad_x + float(col) * (cell_w + CELL_GAP),
			grid_top + float(row) * (cell_h + CELL_GAP))
		cell.size = Vector2(cell_w, cell_h)

	# Right panel
	_right_panel.position = Vector2(lw + PANEL_GAP, 0.0)
	_right_panel.size = Vector2(rw, size.y)
	var rpad := 20.0
	var rinner := rw - rpad * 2.0
	_info_comp.position = Vector2(rpad, 18.0)
	_info_comp.size = Vector2(rinner, 20.0)
	_info_date.position = Vector2(rpad, 40.0)
	_info_date.size = Vector2(rinner, 36.0)
	_info_window.position = Vector2(rpad, 78.0)
	_info_window.size = Vector2(rinner, 20.0)

	var legend_h := 94.0
	var body_top := 106.0
	var body_h := maxf(120.0, size.y - body_top - legend_h - 14.0)
	_info_body.position = Vector2(rpad, body_top)
	_info_body.size = Vector2(rinner, body_h)
	for box in [_info_sim_box, _info_match_box, _info_empty_box]:
		box.position = Vector2.ZERO
		box.size = Vector2(rinner, body_h)

	_legend_box.position = Vector2(rpad, size.y - legend_h - 8.0)
	_legend_box.size = Vector2(rinner, legend_h)


# Bounds & grid population ---------------------------------------------------

func _compute_bounds() -> void:
	if _career == null:
		return
	if CareerJobs.is_unemployed(_career):
		var cy := int(_career.date.substr(0, 4))
		var cm := int(_career.date.substr(5, 2))
		_min_ym = cy * 12 + (cm - 1)
		_max_ym = _min_ym + 11
		_min_date = "%04d-%02d-01" % [cy, cm]
		var ey := int(_max_ym / 12)
		var em := (_max_ym % 12) + 1
		_max_date = "%04d-%02d-%02d" % [ey, em, _days_in_month(ey, em)]
		return
	_min_date = _career.season_start
	_max_date = CareerSeason.season_end(_career)
	if _min_date.length() < 10:
		_min_date = _career.date
	if _max_date.length() < 10 or _max_date < _min_date:
		_max_date = CareerSeason.add_days(_min_date, 364)
	_min_ym = int(_min_date.substr(0, 4)) * 12 + (int(_min_date.substr(5, 2)) - 1)
	_max_ym = int(_max_date.substr(0, 4)) * 12 + (int(_max_date.substr(5, 2)) - 1)


func _date_in_range(date: String) -> bool:
	return not date.is_empty() and date >= _min_date and date <= _max_date


func _index_own_fixtures() -> void:
	_own_by_date.clear()
	if _career == null or CareerJobs.is_unemployed(_career):
		return
	for f in _career.schedule:
		if not (f is Dictionary):
			continue
		if str(f.get("home", "")) == _career.club_id or str(f.get("away", "")) == _career.club_id:
			_own_by_date[str(f.get("date", ""))] = f


func _set_view_month(y: int, m: int, rebuild: bool) -> void:
	var ym := clampi(y * 12 + (m - 1), _min_ym, _max_ym)
	_view_year = int(ym / 12)
	_view_month = (ym % 12) + 1
	_month_title.text = "%s %04d" % [UiText.upper(UiText.format_month(_view_month, false)), _view_year]
	if rebuild:
		_rebuild_grid()


func _refresh_weekdays() -> void:
	var labels := UiCalendarLocale.weekday_labels(_locale_override)
	for i in range(mini(7, labels.size())):
		_weekday_labels[i].text = labels[i]


func _rebuild_grid() -> void:
	_cells_by_date.clear()
	if _career == null:
		return
	_today_badge.text = UiText.t("career.calendar.today_badge", {"date": CareerHubModel.short_date(_career.date)})
	var first_day := "%04d-%02d-01" % [_view_year, _view_month]
	var first_wd := _weekday_of(first_day)
	var order := UiCalendarLocale.weekday_order(_locale_override)
	var lead := order.find(first_wd)
	if lead < 0:
		lead = 0
	var start_date := CareerSeason.add_days(first_day, -lead)
	for i in range(42):
		var d := CareerSeason.add_days(start_date, i)
		var in_month := int(d.substr(0, 4)) == _view_year and int(d.substr(5, 2)) == _view_month
		var in_range := in_month and _date_in_range(d)
		var cell := _cells[i]
		_apply_cell_data(cell, d, in_month, in_range)
		if in_month:
			_cells_by_date[d] = cell


func _apply_cell_data(cell: _DayCell, date: String, in_month: bool, in_range: bool) -> void:
	var f: Dictionary = _own_by_date.get(date, {}) if in_month else {}
	var score: Dictionary = {}
	if not f.is_empty() and _career != null:
		var res = _career.results.get(str(f.get("id", "")))
		if res is Dictionary:
			score = res
	var is_home := not f.is_empty() and str(f.get("home", "")) == _career.club_id
	var opp_logo: Texture2D = null
	var comp_kind := ""
	if not f.is_empty():
		var opp_id := str(f.get("away", "")) if is_home else str(f.get("home", ""))
		if _catalog != null and opp_id.is_valid_int():
			var opp := _catalog.career_club(int(opp_id))
			var lp := str(opp.get("career_logo", opp.get("logo", "")))
			if not lp.is_empty():
				opp_logo = UiAssets.usable_texture(UiAssets.load_texture_mipmapped(lp.trim_prefix("/")))
		comp_kind = _competition_kind(str(f.get("competition", _career.league_id)))
	var outcome := ""
	var score_txt := ""
	if not score.is_empty():
		var hg := int(score.get("home", 0))
		var ag := int(score.get("away", 0))
		var our_g := hg if is_home else ag
		var opp_g := ag if is_home else hg
		outcome = "W" if our_g > opp_g else ("D" if our_g == opp_g else "L")
		if outcome == "D" and score.get("pens") is Dictionary:
			var ph := int((score["pens"] as Dictionary).get("home", 0))
			var pa := int((score["pens"] as Dictionary).get("away", 0))
			var our_p := ph if is_home else pa
			var opp_p := pa if is_home else ph
			if our_p > opp_p:
				outcome = "W"
			elif our_p < opp_p:
				outcome = "L"
		score_txt = "%d – %d %s" % [hg, ag, UiText.t("career.fixtures.pens_short")] if score.get("pens") is Dictionary else "%d – %d" % [hg, ag]

	cell.setup({
		"date": date,
		"day_num": int(date.substr(8, 2)),
		"in_month": in_month,
		"in_range": in_range,
		"is_today": date == _career.date,
		"is_past": date < _career.date,
		"window_open": in_month and CareerTransferContracts.window_open(date),
		"has_match": not f.is_empty(),
		"is_home": is_home,
		"comp_kind": comp_kind,
		"opponent_logo": opp_logo,
		"outcome": outcome,
		"score_text": score_txt,
	})


func _refresh_cell(date: String) -> void:
	var cell := _cells_by_date.get(date) as _DayCell
	if cell == null:
		return
	_apply_cell_data(cell, date, cell.in_month, cell.in_range)


# Right info panel -----------------------------------------------------------

func _refresh_right_panel() -> void:
	if _career == null or _info_date == null:
		return
	var d := _career.date if _simulating else _selected_date
	if d.length() < 10:
		d = _career.date
	_info_date.text = CareerMatchReportModal._date_long(d)
	var win_open := CareerTransferContracts.window_open(d)
	_info_window.text = UiText.t("career.calendar.window_open") if win_open else ""
	_info_window.visible = win_open

	if _simulating:
		_info_comp.text = UiText.t("career.calendar.sim_eyebrow")
		_info_sim_box.visible = true
		_info_match_box.visible = false
		_info_empty_box.visible = false
		_sim_date_lbl.text = CareerMatchReportModal._date_long(_career.date)
		var pct := float(_sim_done_days) / maxf(1.0, float(_sim_total_days))
		_sim_bar_fill.size = Vector2(_sim_bar_bg.size.x * clampf(pct, 0.0, 1.0), 12.0)
		_sim_progress_lbl.text = UiText.t("career.calendar.sim_progress", {"done": _sim_done_days, "total": _sim_total_days})
		_sim_wdl_lbl.text = UiText.t("career.calendar.sim_record", {
			"wins": _sim_wins, "draws": _sim_draws, "losses": _sim_losses,
		})
		return

	_info_sim_box.visible = false
	var f: Dictionary = _own_by_date.get(d, {})
	if not f.is_empty():
		_info_match_box.visible = true
		_info_empty_box.visible = false
		_populate_match_info(f)
	else:
		_info_match_box.visible = false
		_info_empty_box.visible = true
		_populate_empty_info(d)


func _populate_match_info(f: Dictionary) -> void:
	for c in _info_match_box.get_children():
		c.queue_free()
	var comp_id := str(f.get("competition", _career.league_id))
	_info_comp.text = UiText.upper(_competition_label(comp_id))
	var fid := str(f.get("id", ""))
	var is_home := str(f.get("home", "")) == _career.club_id
	var h_id := str(f.get("home", ""))
	var a_id := str(f.get("away", ""))
	var h_club := _catalog.career_club(int(h_id)) if _catalog != null and h_id.is_valid_int() else {}
	var a_club := _catalog.career_club(int(a_id)) if _catalog != null and a_id.is_valid_int() else {}

	var round_no := int(f.get("round", 0))
	var meta_lbl := _label(13, UiTheme.inter(600), UiTokens.FOCUS_INK_2)
	var round_part := UiText.t("career.match.round_num", {"round": round_no}) if round_no > 0 \
		else UiText.upper(str(f.get("stage", "")).replace("_", " "))
	meta_lbl.text = "%s  ·  %s" % [
		UiText.t("common.home" if is_home else "common.away"),
		round_part,
	]
	_info_match_box.add_child(meta_lbl)

	var teams_lbl := _label(18, UiTheme.barlow(700), UiTokens.FOCUS_INK)
	teams_lbl.text = UiText.t("career.calendar.fixture_vs", {
		"home": UiText.ltr_isolate(str(h_club.get("name", h_id))),
		"away": UiText.ltr_isolate(str(a_club.get("name", a_id))),
	})
	teams_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info_match_box.add_child(teams_lbl)

	var score = _career.results.get(fid)
	if score is Dictionary:
		var hg := int((score as Dictionary).get("home", 0))
		var ag := int((score as Dictionary).get("away", 0))
		var our_g := hg if is_home else ag
		var opp_g := ag if is_home else hg
		var wdl := "WIN" if our_g > opp_g else ("DRAW" if our_g == opp_g else "LOSS")
		var wdl_col := COL_WIN if wdl == "WIN" else (COL_DRAW if wdl == "DRAW" else COL_LOSS)
		var wdl_key := "career.calendar.result.win" if wdl == "WIN" \
			else ("career.calendar.result.draw" if wdl == "DRAW" else "career.calendar.result.loss")
		var sc_lbl := _label(36, UiTheme.barlow(700), UiTokens.FOCUS_MARK)
		sc_lbl.text = UiText.ltr_isolate("%d – %d" % [hg, ag])
		_info_match_box.add_child(sc_lbl)
		var badge := _label(14, UiTheme.inter(700), wdl_col)
		var wdl_txt := UiText.t(wdl_key)
		badge.text = UiText.t("career.calendar.result.with_pens", {"result": wdl_txt}) \
			if (score as Dictionary).get("pens") is Dictionary else wdl_txt
		_info_match_box.add_child(badge)

		# Up to 6 key events (goals + red cards)
		var evs = _career.data.get("match_events", {}).get(fid, {})
		if evs is Dictionary:
			var lines: Array[String] = []
			for g in (evs as Dictionary).get("goals", []):
				if g is Dictionary:
					var pn := UiText.ltr_isolate(_player_name(str(g.get("p", ""))))
					var suffix := " " + UiText.t("career.match_report.og_tag") if bool(g.get("og", false)) \
						else (" " + UiText.t("career.match_report.pen_tag") if bool(g.get("pen", false)) else "")
					lines.append("%d'  ⚽ %s%s" % [int(g.get("m", 0)), pn, suffix])
			for c in (evs as Dictionary).get("cards", []):
				if c is Dictionary and str(c.get("k", "y")) != "y":
					lines.append("%d'  🟥 %s" % [int(c.get("m", 0)), UiText.ltr_isolate(_player_name(str(c.get("p", ""))))])
			for i in range(mini(6, lines.size())):
				var el := _label(13, UiTheme.inter(500), UiTokens.FOCUS_INK_2)
				el.text = lines[i]
				_info_match_box.add_child(el)
		var hint_lbl := _label(13, UiTheme.inter(700), UiTokens.FOCUS_MARK)
		hint_lbl.text = UiText.t("career.calendar.enter_full_report")
		_info_match_box.add_child(hint_lbl)
	else:
		var d := str(f.get("date", ""))
		if d > _career.date and _date_in_range(d):
			var days := CareerHubModel.days_between(_career.date, d)
			var matches_cnt := _count_matches_to(d)
			var sim_hint := _label(14, UiTheme.inter(700), UiTokens.FOCUS_MARK)
			sim_hint.text = UiText.t("career.calendar.enter_sim_to", {"date": CareerHubModel.short_date(d)})
			sim_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_info_match_box.add_child(sim_hint)
			var sub := _label(13, UiTheme.inter(500), UiTokens.FOCUS_INK_2)
			sub.text = "%s  ·  %s" % [
				UiText.plural("career.calendar.days_count", days),
				UiText.plural("career.calendar.club_matches_on_way", matches_cnt),
			]
			_info_match_box.add_child(sub)
		else:
			var today_lbl := _label(14, UiTheme.inter(600), UiTokens.FOCUS_INK_2)
			today_lbl.text = UiText.t("career.calendar.match_day_prompt")
			today_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_info_match_box.add_child(today_lbl)


func _populate_empty_info(date: String) -> void:
	for c in _info_empty_box.get_children():
		c.queue_free()
	_info_comp.text = UiText.t("career.header.free_agent" if CareerJobs.is_unemployed(_career) else "career.calendar.no_match")
	var title := _label(20, UiTheme.barlow(700), UiTokens.FOCUS_INK)
	title.text = UiText.t("career.calendar.no_match_scheduled")
	_info_empty_box.add_child(title)
	if date > _career.date and _date_in_range(date):
		var days := CareerHubModel.days_between(_career.date, date)
		var matches_cnt := _count_matches_to(date)
		var sim_hint := _label(14, UiTheme.inter(700), UiTokens.FOCUS_MARK)
		sim_hint.text = UiText.t("career.calendar.enter_sim_to", {"date": CareerHubModel.short_date(date)})
		sim_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_info_empty_box.add_child(sim_hint)
		var sub := _label(13, UiTheme.inter(500), UiTokens.FOCUS_INK_2)
		sub.text = "%s  ·  %s" % [
			UiText.plural("career.calendar.days_count", days),
			UiText.plural("career.calendar.club_matches_on_way", matches_cnt),
		]
		_info_empty_box.add_child(sub)
	elif date == _career.date:
		var lbl := _label(13, UiTheme.inter(500), UiTokens.FOCUS_INK_2)
		lbl.text = UiText.t("career.calendar.select_future_hint")
		lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_info_empty_box.add_child(lbl)


func _count_matches_to(target_date: String) -> int:
	if _career == null or CareerJobs.is_unemployed(_career):
		return 0
	var n := 0
	for d in _own_by_date:
		var ds := str(d)
		# Matches on target_date itself are left unplayed so the manager can play them.
		if ds >= _career.date and ds < target_date:
			var f: Dictionary = _own_by_date[d]
			if not _career.results.has(str(f.get("id", ""))):
				n += 1
	return n


# Cell interaction & confirmation --------------------------------------------

func _on_cell_focused(cell: _DayCell) -> void:
	if _simulating or not cell.in_month:
		return
	_selected_date = cell.date
	_refresh_right_panel()
	state_changed.emit()


func _on_cell_activated(cell: _DayCell) -> void:
	if _simulating or not _open or not cell.in_month or cell.disabled or cell.is_past:
		return
	_selected_date = cell.date
	if cell.date > _career.date and _date_in_range(cell.date):
		_open_confirm_modal(cell.date)
		return
	# Today -> no-op.


func _open_confirm_modal(target_date: String) -> void:
	if _confirm_modal == null or _confirm_modal.is_open():
		return
	_confirm_target = target_date
	UiModalShell.host_overlay(_confirm_modal)
	var nav := _safe_nav()
	if nav != null:
		nav.call("push_modal", _confirm_modal)
	var gp: bool = nav != null and bool(nav.call("using_gamepad"))
	var days := CareerHubModel.days_between(_career.date, target_date)
	var matches_cnt := _count_matches_to(target_date)
	var msg := UiText.t("career.calendar.confirm_sim", {
		"date": CareerMatchReportModal._date_long(target_date),
		"days": days,
		"matches": matches_cnt,
	})
	_confirm_modal.open(msg, [
		{"id": "simulate", "label": UiText.t("career.calendar.btn.simulate"), "key": "A" if gp else "ENTER"},
		{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": "B" if gp else "ESC"},
	])


func _close_confirm_modal() -> void:
	if _confirm_modal != null and _confirm_modal.is_open():
		_confirm_modal.close()


func _on_confirm_action(action_id: String) -> void:
	var target := _confirm_target
	_close_confirm_modal()
	if action_id == "simulate" and not target.is_empty():
		_start_simulation(target)


func _on_confirm_closed() -> void:
	_confirm_target = ""
	_arm_modal_guard()
	var nav := _safe_nav()
	if nav != null:
		nav.call("pop_modal", _confirm_modal)


func _arm_modal_guard() -> void:
	_modal_just_closed = true
	call_deferred("_clear_modal_guard")


func _clear_modal_guard() -> void:
	_modal_just_closed = false


# Smooth non-stop simulation loop --------------------------------------------

func _start_simulation(target_date: String) -> void:
	if _simulating or _career == null or _catalog == null:
		return
	_simulating = true
	_cancel_sim = false
	_sim_target = target_date
	_sim_total_days = maxi(1, CareerHubModel.days_between(_career.date, target_date))
	_sim_done_days = 0
	_sim_wins = 0
	_sim_draws = 0
	_sim_losses = 0
	state_changed.emit()
	_refresh_right_panel()
	_run_simulation_loop(target_date)


func _run_simulation_loop(target_date: String) -> void:
	var start_date := _career.date
	var roster_cache := {}
	var strength_cache := {}
	var played_matches: Array = []
	var all_injuries: Array = []
	var new_messages := 0
	var dismissed := false
	var season_ended := false
	var instant := _is_instant()

	# Main loop: leaving a match day (prev_d -> next_d) simulates prev_d's match;
	# arriving on a match day pauses without simulating so the player can stop & play it.
	while _simulating and not _cancel_sim and _career.date < target_date:
		var prev_d := _career.date
		var next_d := CareerSeason.add_days(prev_d, 1)
		if next_d > target_date:
			next_d = target_date

		# 1. If leaving a day with an unplayed own match, simulate that match now.
		if not CareerJobs.is_unemployed(_career):
			var prev_f: Dictionary = _own_by_date.get(prev_d, {})
			if not prev_f.is_empty() and not _career.results.has(str(prev_f.get("id", ""))):
				var r_match := CareerCalendarSim.step_day(
					_career, _catalog, prev_d, true, roster_cache, strength_cache, true)
				_absorb_step(r_match, played_matches, all_injuries)
				new_messages += int(r_match.get("new_messages", 0))
				dismissed = bool(r_match.get("dismissed", false))
				season_ended = bool(r_match.get("season_ended", false))
				_index_own_fixtures()
				_refresh_cell(prev_d)
				_refresh_right_panel()
				sim_day_applied.emit(prev_d, r_match)
				changed.emit()
				if not is_inside_tree() or not _open:
					_simulating = false
					return
				if dismissed or season_ended or _cancel_sim:
					break

		# 2. Step into next_d WITHOUT simulating next_d's own match yet.
		var prev_ym := _view_year * 12 + (_view_month - 1)
		var next_y := int(next_d.substr(0, 4))
		var next_m := int(next_d.substr(5, 2))
		var next_ym := next_y * 12 + (next_m - 1)

		var r := CareerCalendarSim.step_day(
			_career, _catalog, next_d, false, roster_cache, strength_cache, false)
		_sim_done_days += 1
		_absorb_step(r, played_matches, all_injuries)
		new_messages += int(r.get("new_messages", 0))
		dismissed = bool(r.get("dismissed", false))
		season_ended = bool(r.get("season_ended", false))

		_index_own_fixtures()
		if next_ym != prev_ym:
			_compute_bounds()
			_set_view_month(next_y, next_m, true)
		else:
			_today_badge.text = UiText.t("career.calendar.today_badge", {"date": CareerHubModel.short_date(_career.date)})
			_refresh_cell(prev_d)
			_refresh_cell(next_d)
		_selected_date = _career.date
		_refresh_right_panel()
		sim_day_applied.emit(_career.date, r)
		changed.emit()

		if dismissed or season_ended or _cancel_sim or _career.date >= target_date:
			break

		var arrived_on_match := bool(r.get("has_unplayed_own_match", false))
		var delay := MATCH_PAUSE if arrived_on_match else DAY_TICK
		if not instant and is_inside_tree():
			await get_tree().create_timer(delay).timeout
		if not is_inside_tree() or not _open:
			_simulating = false
			return

	_finish_simulation(start_date, played_matches, all_injuries,
		new_messages, dismissed, season_ended)


func _absorb_step(r: Dictionary, played_matches: Array, all_injuries: Array) -> void:
	if bool(r.get("played_match", false)):
		var ms: Dictionary = r.get("match_summary", {})
		played_matches.append(ms)
		var oc := str(ms.get("outcome", ""))
		if oc == "W":
			_sim_wins += 1
		elif oc == "D":
			_sim_draws += 1
		elif oc == "L":
			_sim_losses += 1
	for inj in r.get("injuries", []):
		all_injuries.append(inj)


func _finish_simulation(_start_date: String, _played_matches: Array, _all_injuries: Array,
		_new_messages: int, _dismissed: bool, _season_ended: bool) -> void:
	_simulating = false
	_cancel_sim = false
	_compute_bounds()
	_index_own_fixtures()
	_selected_date = _career.date
	_set_view_month(int(_career.date.substr(0, 4)), int(_career.date.substr(5, 2)), true)
	_refresh_right_panel()
	state_changed.emit()
	if is_inside_tree() and _open:
		call_deferred("focus_initial")


# Input navigation -----------------------------------------------------------

func _connect_nav() -> void:
	var nav := _safe_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.confirmed.connect(_on_nav_confirmed)
	nav.cancelled.connect(_on_nav_cancelled)
	nav.tab_previous.connect(_on_nav_tab_prev)
	nav.tab_next.connect(_on_nav_tab_next)


func _on_nav_moved(direction: Vector2i) -> void:
	if not _open or not is_visible_in_tree():
		return
	if _confirm_modal != null and _confirm_modal.is_open():
		_confirm_modal.move_focus(direction)
		return
	if _any_modal_open() or _simulating:
		return
	var owner := get_viewport().gui_get_focus_owner()
	if not (owner is _DayCell):
		focus_initial()
		return
	var cur_cell := owner as _DayCell
	var step := 0
	if direction == Vector2i.LEFT:
		step = -1
	elif direction == Vector2i.RIGHT:
		step = 1
	elif direction == Vector2i.UP:
		step = -7
	elif direction == Vector2i.DOWN:
		step = 7
	if step == 0 or cur_cell.date.length() < 10 or _career == null:
		return
	var next_date := CareerSeason.add_days(cur_cell.date, step)
	# Never step into past days (< TODAY); if stepping back crosses TODAY, land on TODAY.
	if next_date < _career.date:
		if cur_cell.date > _career.date and _date_in_range(_career.date):
			next_date = _career.date
		else:
			return
	if not _date_in_range(next_date):
		return
	var same_month_cell := _cells_by_date.get(next_date) as _DayCell
	if same_month_cell != null and same_month_cell.in_month and not same_month_cell.disabled:
		same_month_cell.grab_focus()
		return
	select_date(next_date)


func _on_nav_confirmed() -> void:
	if not _open or not is_visible_in_tree():
		return
	if _confirm_modal != null and _confirm_modal.is_open():
		_confirm_modal.activate_focused()
		return
	if _any_modal_open() or _simulating:
		return
	var owner := get_viewport().gui_get_focus_owner()
	if owner is _DayCell and not (owner as _DayCell).disabled:
		_on_cell_activated(owner as _DayCell)


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree():
		return
	if _confirm_modal != null and _confirm_modal.is_open():
		_close_confirm_modal()
		return
	if _any_modal_open():
		return
	if _simulating:
		_cancel_sim = true
		return
	closed.emit()


func _on_nav_tab_prev() -> void:
	if not _open or not is_visible_in_tree() or _any_modal_open() or _simulating:
		return
	change_month(-1)


func _on_nav_tab_next() -> void:
	if not _open or not is_visible_in_tree() or _any_modal_open() or _simulating:
		return
	change_month(1)


func _input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree() or _any_modal_open() or _simulating:
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_Q or ke.physical_keycode == KEY_Q:
				get_viewport().set_input_as_handled()
				change_month(-1)
			elif ke.keycode == KEY_E or ke.physical_keycode == KEY_E:
				get_viewport().set_input_as_handled()
				change_month(1)


func _any_modal_open() -> bool:
	var nav := _safe_nav()
	var nav_modal := nav != null and (bool(nav.call("is_modal")) or bool(nav.call("event_was_modal")))
	return _modal_just_closed or nav_modal \
		or (_report_modal != null and _report_modal.is_open()) \
		or (_confirm_modal != null and _confirm_modal.is_open()) \
		or (_summary_modal != null and _summary_modal.is_open())


# Helpers --------------------------------------------------------------------

func _safe_nav() -> Node:
	if not is_inside_tree():
		return null
	return get_node_or_null("/root/UiNav")


func _is_instant() -> bool:
	if not is_inside_tree():
		return true
	var tr := get_node_or_null("/root/UiTransition")
	return tr != null and bool(tr.get("instant"))


func _competition_kind(comp_id: String) -> String:
	if _career != null and comp_id == _career.league_id:
		return "league"
	var u := comp_id.to_upper()
	if u.find("SUP") >= 0 or u == "CS" or u == "DFL" or u == "TDC":
		return "supercup"
	if u in ["UCL", "UEL", "UECL", "LIB", "SUD", "ACL", "CL", "CONCACAF", "CAF", "OFC"] \
			or u.begins_with("EUR_") or u.begins_with("CONF_"):
		return "continental"
	return "cup"


func _competition_label(comp_id: String) -> String:
	if comp_id.is_empty():
		return comp_id
	var fallback := comp_id
	if _career != null:
		for entry in _career.data.get("competitions", []):
			if entry is Dictionary and str((entry as Dictionary).get("id", "")) == comp_id:
				fallback = str((entry as Dictionary).get("label", comp_id))
				break
	if fallback == comp_id and _catalog != null:
		var lg := _catalog.league_by_id(comp_id)
		if not lg.is_empty():
			fallback = str(lg.get("name", comp_id))
	return TournamentNames.label(comp_id, fallback)


func _player_name(pid: String) -> String:
	if pid.is_empty():
		return ""
	if _career != null and _catalog != null:
		var p := CareerPlayers.by_id(_career, _catalog, pid)
		if not p.is_empty():
			return str(p.get("name", pid))
	return pid


static func _weekday_of(iso: String) -> int:
	var unix := Time.get_unix_time_from_datetime_string(iso + "T00:00:00")
	var dt := Time.get_datetime_dict_from_unix_time(int(unix))
	return int(dt.get("weekday", 1))


static func _days_in_month(y: int, m: int) -> int:
	if m in [1, 3, 5, 7, 8, 10, 12]:
		return 31
	if m in [4, 6, 9, 11]:
		return 30
	var leap := (y % 4 == 0 and y % 100 != 0) or (y % 400 == 0)
	return 29 if leap else 28


func _label(px: int, font: Font, col: Color) -> Label:
	var l := Label.new()
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_override(&"font", font)
	l.add_theme_font_size_override(&"font_size", px)
	l.add_theme_color_override(&"font_color", col)
	return l


# Inner classes --------------------------------------------------------------

class _DayCell extends Button:
	var grid_index := 0
	var date := ""
	var day_num := 0
	var in_month := false
	var in_range := false
	var is_today := false
	var is_past := false
	var window_open := false
	var has_match := false
	var is_home := true
	var comp_kind := ""
	var opponent_logo: Texture2D
	var outcome := ""
	var score_text := ""

	var _crest: TextureRect

	func _ready() -> void:
		flat = true
		text = ""
		for st in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
			add_theme_stylebox_override(st, StyleBoxEmpty.new())
		_crest = TextureRect.new()
		_crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_crest.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		add_child(_crest)
		focus_entered.connect(queue_redraw)
		focus_exited.connect(queue_redraw)
		mouse_entered.connect(func() -> void:
			if not disabled and focus_mode != Control.FOCUS_NONE:
				grab_focus())
		resized.connect(_layout_crest)

	func setup(d: Dictionary) -> void:
		date = str(d.get("date", ""))
		day_num = int(d.get("day_num", 0))
		in_month = bool(d.get("in_month", false))
		in_range = bool(d.get("in_range", false))
		is_today = bool(d.get("is_today", false))
		is_past = bool(d.get("is_past", false))
		window_open = bool(d.get("window_open", false))
		has_match = bool(d.get("has_match", false))
		is_home = bool(d.get("is_home", true))
		comp_kind = str(d.get("comp_kind", ""))
		opponent_logo = d.get("opponent_logo") as Texture2D
		outcome = str(d.get("outcome", ""))
		score_text = str(d.get("score_text", ""))
		var selectable := in_range and not is_past
		disabled = not selectable
		focus_mode = Control.FOCUS_ALL if selectable else Control.FOCUS_NONE
		mouse_filter = Control.MOUSE_FILTER_STOP if selectable else Control.MOUSE_FILTER_IGNORE
		if _crest != null:
			_crest.texture = opponent_logo
			_crest.visible = has_match and opponent_logo != null
			_crest.modulate = Color(1.0, 1.0, 1.0, 0.55 if is_past else 1.0)
			_layout_crest()
		queue_redraw()

	func _layout_crest() -> void:
		if _crest == null:
			return
		var sz := 34.0
		var y := 22.0 if score_text.is_empty() else 18.0
		_crest.position = Vector2((size.x - sz) * 0.5, y)
		_crest.size = Vector2(sz, sz)

	func _draw() -> void:
		if size.x <= 0.0 or size.y <= 0.0:
			return
		var focused := has_focus() and not disabled
		var bg := Color("f7f8fb")
		if not in_month or not in_range:
			bg = Color("e3e7ef", 0.45)
		elif is_past:
			bg = Color("cfd5df", 0.88)
		elif focused:
			bg = UiTokens.FOCUS_FILL
		elif is_today:
			bg = Color.WHITE
		draw_rect(Rect2(Vector2.ZERO, size), bg, true)

		# Subtle neutral border (no magenta ring conflicting with competition bar)
		var border := Color(UiTokens.INK, 0.07 if is_past else (0.28 if is_today else 0.10))
		var bw := 1.5 if (is_today and not focused) else 1.0
		draw_rect(Rect2(Vector2.ZERO, size), border, false, bw)

		# Competition color bar on left edge (drawn cleanly above border)
		if has_match and in_month:
			var ccol := COL_LEAGUE
			if comp_kind == "cup":
				ccol = COL_CUP
			elif comp_kind == "continental":
				ccol = COL_CONTINENTAL
			elif comp_kind == "supercup":
				ccol = COL_SUPERCUP
			if is_past:
				ccol = Color(ccol.r, ccol.g, ccol.b, 0.42)
			draw_rect(Rect2(0.0, 0.0, 4.0, size.y), ccol, true)

		var ink := UiTokens.FOCUS_INK if focused else (
			Color(UiTokens.INK_2, 0.48) if (is_past or not in_range) else UiTokens.INK)
		var font_b := UiTheme.inter(700)
		draw_string(font_b, Vector2(9.0, 17.0), str(day_num), HORIZONTAL_ALIGNMENT_LEFT, 30.0, 13, ink)

		if is_today and in_month:
			var badge_rect := Rect2(29.0, 5.0, 44.0, 14.0)
			var badge_bg := UiTokens.FOCUS_MARK if focused else UiTokens.FOCUS_FILL
			var badge_fg := UiTokens.FOCUS_FILL if focused else UiTokens.FOCUS_MARK
			draw_rect(badge_rect, badge_bg, true)
			draw_string(font_b, Vector2(badge_rect.position.x, badge_rect.position.y + 10.5),
				UiText.t("career.calendar.today_short"), HORIZONTAL_ALIGNMENT_CENTER, badge_rect.size.x, 9, badge_fg)

		if window_open and in_month:
			var wcol := Color("88e0a8") if focused else (
				Color(COL_WINDOW.r, COL_WINDOW.g, COL_WINDOW.b, 0.35) if is_past else COL_WINDOW)
			draw_string(font_b, Vector2(size.x - 22.0, 17.0), "⇄", HORIZONTAL_ALIGNMENT_RIGHT, 18.0, 13, wcol)

		if has_match and in_month:
			var ha := UiText.t("career.calendar.home_short" if is_home else "career.calendar.away_short")
			var ha_col := UiTokens.FOCUS_INK_2 if focused else (
				Color(UiTokens.INK_2, 0.42) if is_past else UiTokens.INK_2)
			draw_string(font_b, Vector2(size.x - 22.0, 38.0), ha, HORIZONTAL_ALIGNMENT_RIGHT, 16.0, 11, ha_col)

		if not score_text.is_empty() and in_month:
			var pill_col := COL_WIN if outcome == "W" else (COL_DRAW if outcome == "D" else COL_LOSS)
			if is_past:
				pill_col = Color(pill_col.r, pill_col.g, pill_col.b, 0.80)
			var pr := Rect2(8.0, size.y - 23.0, size.x - 16.0, 18.0)
			draw_rect(pr, pill_col, true)
			draw_string(font_b, Vector2(pr.position.x, pr.position.y + 13.0),
				score_text, HORIZONTAL_ALIGNMENT_CENTER, pr.size.x, 12, Color.WHITE)


class _LegendStrip extends Control:
	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		if size.x <= 0.0 or size.y <= 0.0:
			return
		draw_line(Vector2(0.0, 0.0), Vector2(size.x, 0.0), Color(1.0, 1.0, 1.0, 0.14), 1.0)
		var font := UiTheme.inter(600)
		var items := [
			{"label": UiText.t("career.calendar.legend.league"), "col": COL_LEAGUE, "sym": ""},
			{"label": UiText.t("career.calendar.legend.cup"), "col": COL_CUP, "sym": ""},
			{"label": UiText.t("career.calendar.legend.supercup"), "col": COL_SUPERCUP, "sym": ""},
			{"label": UiText.t("career.calendar.legend.continental"), "col": COL_CONTINENTAL, "sym": ""},
			{"label": UiText.t("career.calendar.legend.window"), "col": COL_WINDOW, "sym": "⇄"},
		]
		var col_w := size.x * 0.5
		for i in range(items.size()):
			var it: Dictionary = items[i]
			var cx := 0.0 if (i % 2 == 0) else col_w
			var cy := 18.0 + float(int(i / 2)) * 24.0
			var sym := str(it["sym"])
			if sym.is_empty():
				draw_rect(Rect2(cx, cy - 8.0, 10.0, 10.0), it["col"], true)
			else:
				draw_string(font, Vector2(cx - 1.0, cy + 2.0), sym, HORIZONTAL_ALIGNMENT_LEFT, 16.0, 12, Color("88e0a8"))
			draw_string(font, Vector2(cx + 16.0, cy + 1.0), str(it["label"]),
				HORIZONTAL_ALIGNMENT_LEFT, col_w - 20.0, 12, UiTokens.FOCUS_INK_2)


class _SimulationSummaryModal extends UiModalShell:
	signal open_inbox_requested
	signal closed

	const CARD_W := 760.0
	const CARD_H := 540.0

	var _scrim: ColorRect
	var _card: Panel
	var _title: Label
	var _range_lbl: Label
	var _banner: Label
	var _wdl_lbl: Label
	var _scroll: ScrollContainer
	var _list: VBoxContainer
	var _msgs_lbl: Label
	var _inbox_btn: Button
	var _close_btn: Button
	var _actions: Array[Button] = []
	var _focus_idx := 0
	var _open := false
	var _has_inbox := false
	var _last_summary: Dictionary = {}

	func _ready() -> void:
		visible = false
		z_index = 125
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		_build()
		_connect_nav()
		resized.connect(_layout)

	func open(summary: Dictionary) -> void:
		_last_summary = summary.duplicate(true)
		UiModalShell.host_overlay(self)
		_open = true
		visible = true
		mouse_filter = Control.MOUSE_FILTER_STOP
		var nav := _safe_nav()
		if nav != null:
			nav.call("push_modal", self)
		_populate(summary)
		_layout()
		present(_card, _scrim)

	func _apply_locale() -> void:
		if _title != null:
			_title.text = UiText.t("career.calendar.summary.title")
		if _inbox_btn != null:
			_inbox_btn.text = UiText.t("career.calendar.summary.open_inbox")
		if _close_btn != null:
			_close_btn.text = UiText.upper(UiText.t("hints.close"))
		if _open and not _last_summary.is_empty():
			_populate(_last_summary)
			_layout()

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

	func has_inbox_button() -> bool:
		return _has_inbox and _inbox_btn != null and _inbox_btn.visible

	func banner_text() -> String:
		return _banner.text if (_banner != null and _banner.visible) else ""

	func wdl_text() -> String:
		return _wdl_lbl.text if _wdl_lbl != null else ""

	func activate_inbox() -> void:
		if _open and _has_inbox:
			close()
			open_inbox_requested.emit()

	func _build() -> void:
		_scrim = ColorRect.new()
		_scrim.color = UiModalShell.SHELL_SCRIM
		_scrim.mouse_filter = Control.MOUSE_FILTER_STOP
		add_child(_scrim)

		_card = Panel.new()
		var box := StyleBoxFlat.new()
		box.bg_color = Color(UiTokens.TILE, 1.0)
		box.shadow_color = Color(0.0, 0.0, 0.0, 0.45)
		box.shadow_size = 32
		box.shadow_offset = Vector2(0.0, 16.0)
		_card.add_theme_stylebox_override(&"panel", box)
		add_child(_card)

		_title = _lbl(28, UiTheme.barlow(700), UiTokens.INK)
		_title.text = UiText.t("career.calendar.summary.title")
		_card.add_child(_title)
		_range_lbl = _lbl(14, UiTheme.inter(600), UiTokens.INK_2)
		_card.add_child(_range_lbl)
		_banner = _lbl(14, UiTheme.inter(700), Color.WHITE)
		_banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_banner.visible = false
		_card.add_child(_banner)
		_wdl_lbl = _lbl(16, UiTheme.barlow(700), UiTokens.INK)
		_card.add_child(_wdl_lbl)

		_scroll = ScrollContainer.new()
		_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		_card.add_child(_scroll)
		_list = VBoxContainer.new()
		_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_list.add_theme_constant_override(&"separation", 5)
		_scroll.add_child(_list)

		_msgs_lbl = _lbl(14, UiTheme.inter(700), UiTokens.INK)
		_card.add_child(_msgs_lbl)

		_inbox_btn = _act_btn(UiText.t("career.calendar.summary.open_inbox"), func() -> void:
			close()
			open_inbox_requested.emit())
		_close_btn = _act_btn(UiText.upper(UiText.t("hints.close")), close)
		_card.add_child(_inbox_btn)
		_card.add_child(_close_btn)

	func _populate(s: Dictionary) -> void:
		var start_d := CareerMatchReportModal._date_long(str(s.get("start_date", "")))
		var end_d := CareerMatchReportModal._date_long(str(s.get("end_date", "")))
		var days := int(s.get("days", 0))
		_range_lbl.text = "%s  →  %s  ·  %s" % [
			start_d, end_d, UiText.upper(UiText.plural("career.calendar.days_count", days)),
		]

		var dismissed := bool(s.get("dismissed", false))
		var season_ended := bool(s.get("season_ended", false))
		if dismissed:
			_banner.text = UiText.t("career.calendar.summary.dismissed")
			var bstyle := StyleBoxFlat.new()
			bstyle.bg_color = COL_LOSS
			bstyle.content_margin_top = 6
			bstyle.content_margin_bottom = 6
			_banner.add_theme_stylebox_override(&"normal", bstyle)
			_banner.visible = true
		elif season_ended:
			_banner.text = UiText.t("career.calendar.summary.season_complete")
			var bstyle := StyleBoxFlat.new()
			bstyle.bg_color = UiTokens.FOCUS_FILL
			bstyle.content_margin_top = 6
			bstyle.content_margin_bottom = 6
			_banner.add_theme_stylebox_override(&"normal", bstyle)
			_banner.visible = true
		else:
			_banner.visible = false

		var matches: Array = s.get("matches", [])
		if matches.is_empty():
			_wdl_lbl.text = UiText.t("career.calendar.summary.no_matches")
		else:
			_wdl_lbl.text = UiText.t("career.calendar.summary.club_record", {
				"wins": int(s.get("wins", 0)),
				"draws": int(s.get("draws", 0)),
				"losses": int(s.get("losses", 0)),
				"matches": UiText.upper(UiText.plural("career.calendar.matches_count", matches.size())),
			})

		for ch in _list.get_children():
			ch.queue_free()
		for m in matches:
			if not (m is Dictionary):
				continue
			var oc := str(m.get("outcome", "D"))
			var col := COL_WIN if oc == "W" else (COL_DRAW if oc == "D" else COL_LOSS)
			var oc_lbl := UiText.t("table.col.w" if oc == "W" else ("table.col.d" if oc == "D" else "table.col.l"))
			var row := _lbl(14, UiTheme.inter(600), col)
			var ha := UiText.t("career.calendar.home_short" if bool(m.get("home", true)) else "career.calendar.away_short")
			row.text = "%s  ·  %s  ·  %s (%s)  %s  [%s]" % [
				CareerHubModel.short_date(str(m.get("date", ""))),
				UiText.ltr_isolate(str(m.get("competition_label", ""))),
				UiText.ltr_isolate(str(m.get("opponent_name", ""))),
				ha,
				UiText.ltr_isolate("%d–%d" % [int(m.get("home_goals", 0)), int(m.get("away_goals", 0))]),
				oc_lbl,
			]
			_list.add_child(row)

		var injuries: Array = s.get("injuries", [])
		if not injuries.is_empty():
			var ih := _lbl(13, UiTheme.barlow(700), COL_LOSS)
			ih.text = UiText.t("career.calendar.summary.injuries_header")
			_list.add_child(ih)
			for inj in injuries:
				if not (inj is Dictionary):
					continue
				var il := _lbl(13, UiTheme.inter(500), UiTokens.INK)
				var inj_msg := UiText.resolve_record(inj, "message")
				if inj_msg.is_empty():
					inj_msg = str(inj.get("player_name", UiText.t("career.calendar.squad_incident")))
				il.text = inj_msg
				_list.add_child(il)

		var new_msgs := int(s.get("new_messages", 0))
		_msgs_lbl.text = UiText.plural("career.calendar.summary.new_messages", new_msgs)
		_has_inbox = new_msgs > 0
		_inbox_btn.visible = _has_inbox
		_actions.clear()
		if _has_inbox:
			_actions.append(_inbox_btn)
		_actions.append(_close_btn)
		_focus_idx = 0 if _has_inbox else 0
		_apply_action_styles()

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
		var pad := 28.0
		var y := 22.0
		_title.position = Vector2(pad, y)
		_title.size = Vector2(cw - pad * 2.0, 34.0)
		y += 34.0
		_range_lbl.position = Vector2(pad, y)
		_range_lbl.size = Vector2(cw - pad * 2.0, 22.0)
		y += 28.0
		if _banner.visible:
			_banner.position = Vector2(pad, y)
			_banner.size = Vector2(cw - pad * 2.0, 32.0)
			y += 40.0
		_wdl_lbl.position = Vector2(pad, y)
		_wdl_lbl.size = Vector2(cw - pad * 2.0, 24.0)
		y += 30.0
		var foot_h := 92.0
		_scroll.position = Vector2(pad, y)
		_scroll.size = Vector2(cw - pad * 2.0, maxf(80.0, ch - y - foot_h))
		_list.custom_minimum_size = Vector2(cw - pad * 2.0 - 16.0, 0.0)

		_msgs_lbl.position = Vector2(pad, ch - 84.0)
		_msgs_lbl.size = Vector2(cw - pad * 2.0, 22.0)

		var btn_y := ch - 52.0
		var btn_h := 36.0
		if _has_inbox:
			var bw := (cw - pad * 2.0 - 12.0) * 0.5
			_inbox_btn.position = Vector2(pad, btn_y)
			_inbox_btn.size = Vector2(bw, btn_h)
			_close_btn.position = Vector2(pad + bw + 12.0, btn_y)
			_close_btn.size = Vector2(bw, btn_h)
		else:
			_close_btn.position = Vector2(pad, btn_y)
			_close_btn.size = Vector2(cw - pad * 2.0, btn_h)

	func _apply_action_styles() -> void:
		for i in range(_actions.size()):
			var b := _actions[i]
			var focused := i == _focus_idx
			var sb := StyleBoxFlat.new()
			sb.bg_color = UiTokens.FOCUS_FILL if focused else Color(UiTokens.INK, 0.08)
			for st in [&"normal", &"hover", &"pressed", &"focus"]:
				b.add_theme_stylebox_override(st, sb)
			b.add_theme_color_override(&"font_color", UiTokens.FOCUS_MARK if focused else UiTokens.INK)

	func _act_btn(txt: String, cb: Callable) -> Button:
		var b := Button.new()
		b.text = txt
		b.focus_mode = Control.FOCUS_NONE
		b.add_theme_font_override(&"font", UiTheme.inter(700))
		b.add_theme_font_size_override(&"font_size", 14)
		b.pressed.connect(cb)
		return b

	func _lbl(px: int, font: Font, col: Color) -> Label:
		var l := Label.new()
		l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		l.add_theme_font_override(&"font", font)
		l.add_theme_font_size_override(&"font_size", px)
		l.add_theme_color_override(&"font_color", col)
		return l

	func _connect_nav() -> void:
		var nav := _safe_nav()
		if nav == null:
			return
		nav.moved.connect(_on_nav_moved)
		nav.confirmed.connect(_on_nav_confirmed)
		nav.cancelled.connect(_on_nav_cancelled)

	func _on_nav_moved(dir: Vector2i) -> void:
		if not _open or not _is_top():
			return
		if dir == Vector2i.LEFT or dir == Vector2i.RIGHT:
			if _actions.size() > 1:
				_focus_idx = posmod(_focus_idx + dir.x, _actions.size())
				_apply_action_styles()
		elif dir == Vector2i.UP:
			_scroll.scroll_vertical = maxi(0, _scroll.scroll_vertical - 40)
		elif dir == Vector2i.DOWN:
			_scroll.scroll_vertical += 40

	func _on_nav_confirmed() -> void:
		if not _open or not _is_top():
			return
		if _focus_idx >= 0 and _focus_idx < _actions.size():
			_actions[_focus_idx].pressed.emit()

	func _on_nav_cancelled() -> void:
		if not _open or not _is_top():
			return
		close()

	func _is_top() -> bool:
		var nav := _safe_nav()
		return nav == null or nav.call("modal_owner") == self

	func _safe_nav() -> Node:
		if not is_inside_tree():
			return null
		return get_node_or_null("/root/UiNav")
