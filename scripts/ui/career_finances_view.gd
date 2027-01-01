class_name CareerFinancesView
extends Control
# OFFICE > FINANCES sub-screen: OVERVIEW (Profit / Revenue / Expenses cards +
# donut breakdown + Club Worth & Forecast), TRANSACTIONS (ALL / TRANSFERS /
# CLUB OPS filters, scrollable list + right detail panel), and BUDGET (Transfer
# & Wage summary + interactive 52:1 slider with explicit APPLY confirmation).

signal closed
signal changed
signal state_changed

const TABS: Array[String] = ["OVERVIEW", "TRANSACTIONS", "BUDGET"]
const TAB_IDS: Array[String] = ["overview", "transactions", "budget"]
const TX_FILTERS: Array[String] = ["all", "transfers", "club_ops"]
const TX_FILTER_LABELS: Array[String] = ["ALL", "TRANSFERS", "CLUB OPS"]
const GAP := 10.0
const TAB_H := 48.0
const ROW_H := 52.0

const COL_POS := UiTokens.MARK_WIN
const COL_NEG := UiTokens.MARK_LOSS
const COL_ACCENT := UiTokens.FOCUS_FILL
const COL_AMBER := UiTokens.INK_2
const COL_PURPLE := UiTokens.RAIL
const COL_SLATE := UiTokens.INK_2
const COL_DARK := UiTokens.FOCUS_FILL
const COL_CARD := Color(0.113725, 0.129412, 0.219608, 0.055)
const COL_PANEL := UiTokens.TILE

var _career: Career
var _catalog: TeamCatalog
var _open := false
var _tab := 0
var _overview_card := 0 # 0=PROFIT, 1=REVENUE, 2=EXPENSES
var _tx_filter := 0
var _tx_index := 0
var _tx_scroll := 0
var _draft_ratio := 0.80
var _slider_dragging := false
var _budget_focus := 0 # 0=slider, 1=apply button
var _status := ""
var _status_error := false
var _snap: Dictionary = {}

var _tab_bar: UiTabBar
var _content_rect := Rect2()
var _overview_rects: Array[Rect2] = []
var _filter_rects: Array[Rect2] = []
var _tx_row_rects: Array[Rect2] = []
var _slider_rect := Rect2()
var _apply_rect := Rect2()


func _tab_labels() -> Array[String]:
	return [
		UiText.t("career.finances.tab.overview"),
		UiText.t("career.finances.tab.transactions"),
		UiText.t("career.finances.tab.budget"),
	]


func _tx_filter_label(index: int) -> String:
	var keys := [
		"career.finances.filter.all",
		"career.finances.filter.transfers",
		"career.finances.filter.club_ops",
	]
	return UiText.t(keys[clampi(index, 0, keys.size() - 1)])


func _apply_locale() -> void:
	if _tab_bar != null:
		_tab_bar.set_labels(_tab_labels())
		_tab_bar.fit_width()
	queue_redraw()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	_tab_bar = UiTabBar.new()
	_tab_bar.name = "FinancesTabs"
	_tab_bar.setup(_tab_labels())
	_tab_bar.tab_selected.connect(_on_tab_selected)
	add_child(_tab_bar)
	_connect_nav()
	resized.connect(_layout)
	call_deferred("_layout")


func open(career: Career, catalog: TeamCatalog, payload: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	_open = true
	visible = true
	_status = ""
	_status_error = false
	var sub := str(payload.get("subtab", "overview")).to_lower()
	var idx := TAB_IDS.find(sub)
	_tab = idx if idx >= 0 else 0
	_tab_bar.select_tab(_tab, false)
	_overview_card = 0
	_tx_filter = 0
	_tx_index = 0
	_tx_scroll = 0
	_budget_focus = 0
	refresh()
	_sync_draft_from_career()
	_layout()
	queue_redraw()
	state_changed.emit()


func close() -> void:
	_open = false
	_slider_dragging = false
	visible = false


func refresh() -> void:
	if _career == null:
		return
	_snap = CareerFinances.snapshot(_career, _catalog, TX_FILTERS[_tx_filter])
	var txs: Array = _snap.get("transactions", [])
	_tx_index = clampi(_tx_index, 0, maxi(0, txs.size() - 1))
	queue_redraw()


func focus_initial() -> void:
	if get_viewport() != null:
		get_viewport().gui_release_focus()
	queue_redraw()


func active_tab() -> String:
	return TAB_IDS[_tab]


func switch_tab(tab_name: String) -> void:
	var idx := TAB_IDS.find(tab_name.to_lower())
	if idx >= 0:
		_on_tab_selected(idx)


func tx_filter() -> String:
	return TX_FILTERS[_tx_filter]


func set_tx_filter(f: String) -> void:
	var idx := TX_FILTERS.find(f.to_lower())
	if idx >= 0:
		_tx_filter = idx
		_tx_index = 0
		_tx_scroll = 0
		refresh()
		state_changed.emit()


func slider_ratio() -> float:
	return _draft_ratio


func set_slider_ratio(ratio: float) -> void:
	_draft_ratio = clampf(roundf(ratio * 100.0) / 100.0, 0.0, 1.0)
	queue_redraw()


func apply_allocation() -> bool:
	if _career == null:
		return false
	CareerFinances.allocate(_career, _draft_ratio)
	refresh()
	_sync_draft_from_career()
	_status = UiText.t("career.finances.status.allocation_saved")
	_status_error = false
	changed.emit()
	state_changed.emit()
	queue_redraw()
	return true


func status() -> String:
	return _status


func status_error() -> bool:
	return _status_error


func hints() -> Array:
	var nav := _ui_nav()
	var gp: bool = nav != null and bool(nav.call("using_gamepad"))
	var out: Array = [
		{"keys": ["LB", "RB"] if gp else ["Q", "E"], "label": UiText.t("career.finances.hint.sections")},
	]
	if _tab == 1:
		out.append({"keys": ["Z", "X"] if not gp else ["LT", "RT"], "label": UiText.t("career.finances.hint.filter")})
		out.append({"keys": ["↑", "↓"], "label": UiText.t("career.finances.hint.browse")})
	elif _tab == 2:
		out.append({"keys": ["←", "→"], "label": UiText.t("career.finances.hint.adjust")})
		out.append({"keys": ["A"] if gp else ["ENTER"], "label": UiText.t("career.finances.hint.apply")})
	else:
		out.append({"keys": ["↑", "↓"], "label": UiText.t("career.finances.hint.breakdown")})
	out.append({"keys": ["B"] if gp else ["ESC"], "label": UiText.t("career.board.hint.office")})
	return out


func _sync_draft_from_career() -> void:
	var pool := int(_snap.get("pool", 0))
	var tb := int(_snap.get("transfer_budget", 0))
	_draft_ratio = clampf(roundf(float(tb) / float(pool) * 100.0) / 100.0, 0.0, 1.0) if pool > 0 else 0.80


func _layout() -> void:
	if size.x <= 0.0 or size.y <= 0.0:
		return
	if _tab_bar != null:
		_tab_bar.position = Vector2.ZERO
		_tab_bar.fit_width()
	_content_rect = Rect2(0.0, TAB_H + GAP, size.x, maxf(100.0, size.y - TAB_H - GAP))
	queue_redraw()


func _on_tab_selected(index: int) -> void:
	_tab = clampi(index, 0, TABS.size() - 1)
	_tab_bar.select_tab(_tab, false)
	if _tab == 2:
		_sync_draft_from_career()
	refresh()
	state_changed.emit()


# Input ----------------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _ui_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.confirmed.connect(_on_nav_confirmed)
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
			elif _tab == 1 and (ke.keycode == KEY_Z or ke.keycode == KEY_X):
				get_viewport().set_input_as_handled()
				var d := -1 if ke.keycode == KEY_Z else 1
				set_tx_filter(TX_FILTERS[posmod(_tx_filter + d, TX_FILTERS.size())])


func _gui_input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree():
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				_handle_click(mb.position)
			else:
				_slider_dragging = false
		elif _tab == 1 and mb.pressed:
			if mb.button_index == MOUSE_BUTTON_WHEEL_UP:
				_move_tx(-1)
			elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				_move_tx(1)
	elif event is InputEventMouseMotion and _slider_dragging and _tab == 2:
		_set_slider_from_x((event as InputEventMouseMotion).position.x)


func _handle_click(pos: Vector2) -> void:
	if _tab == 0:
		for i in range(_overview_rects.size()):
			if _overview_rects[i].has_point(pos):
				_overview_card = i
				queue_redraw()
				return
	elif _tab == 1:
		for i in range(_filter_rects.size()):
			if _filter_rects[i].has_point(pos):
				set_tx_filter(TX_FILTERS[i])
				return
		for i in range(_tx_row_rects.size()):
			if _tx_row_rects[i].has_point(pos):
				_tx_index = _tx_scroll + i
				queue_redraw()
				return
	elif _tab == 2:
		if _slider_rect.grow(10.0).has_point(pos):
			_budget_focus = 0
			_slider_dragging = true
			_set_slider_from_x(pos.x)
			return
		if _apply_rect.has_point(pos):
			_budget_focus = 1
			apply_allocation()
			return


func _set_slider_from_x(x: float) -> void:
	if _slider_rect.size.x <= 0.0:
		return
	var r := clampf((x - _slider_rect.position.x) / _slider_rect.size.x, 0.0, 1.0)
	set_slider_ratio(r)


func _on_nav_tab_prev() -> void:
	if not _open or not is_visible_in_tree():
		return
	_on_tab_selected(posmod(_tab - 1, TABS.size()))


func _on_nav_tab_next() -> void:
	if not _open or not is_visible_in_tree():
		return
	_on_tab_selected(posmod(_tab + 1, TABS.size()))


func _on_nav_moved(dir: Vector2i) -> void:
	if not _open or not is_visible_in_tree():
		return
	if _tab == 0:
		if dir == Vector2i.UP:
			_overview_card = posmod(_overview_card - 1, 3)
			queue_redraw()
		elif dir == Vector2i.DOWN:
			_overview_card = posmod(_overview_card + 1, 3)
			queue_redraw()
	elif _tab == 1:
		if dir == Vector2i.LEFT:
			set_tx_filter(TX_FILTERS[posmod(_tx_filter - 1, TX_FILTERS.size())])
		elif dir == Vector2i.RIGHT:
			set_tx_filter(TX_FILTERS[posmod(_tx_filter + 1, TX_FILTERS.size())])
		elif dir == Vector2i.UP:
			_move_tx(-1)
		elif dir == Vector2i.DOWN:
			_move_tx(1)
	elif _tab == 2:
		if dir == Vector2i.UP or dir == Vector2i.DOWN:
			_budget_focus = 1 - _budget_focus
			queue_redraw()
		elif dir == Vector2i.LEFT or dir == Vector2i.RIGHT:
			var step := 0.05 if Input.is_key_pressed(KEY_SHIFT) else 0.01
			set_slider_ratio(_draft_ratio + (step if dir == Vector2i.RIGHT else -step))


func _on_nav_confirmed() -> void:
	if not _open or not is_visible_in_tree():
		return
	if _tab == 2:
		apply_allocation()


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree():
		return
	# Leaving without Apply discards uncommitted slider draft.
	closed.emit()


func _move_tx(delta: int) -> void:
	var txs: Array = _snap.get("transactions", [])
	if txs.is_empty():
		return
	_tx_index = clampi(_tx_index + delta, 0, txs.size() - 1)
	var visible_rows := maxi(1, int(floor((_content_rect.size.y - 58.0) / ROW_H)))
	if _tx_index < _tx_scroll:
		_tx_scroll = _tx_index
	elif _tx_index >= _tx_scroll + visible_rows:
		_tx_scroll = _tx_index - visible_rows + 1
	queue_redraw()


# Drawing --------------------------------------------------------------------

func _draw() -> void:
	if not visible or _content_rect.size.x <= 0.0 or _content_rect.size.y <= 0.0:
		return
	if _tab == 0:
		_draw_overview(_content_rect)
	elif _tab == 1:
		_draw_transactions(_content_rect)
	else:
		_draw_budget(_content_rect)


func _draw_overview(area: Rect2) -> void:
	_overview_rects.clear()
	var left_w := floorf(area.size.x * 0.44)
	var right_x := area.position.x + left_w + GAP
	var right_w := area.size.x - left_w - GAP
	var card_h := (area.size.y - GAP * 2.0) / 3.0

	var profit := int(_snap.get("profit", 0))
	var rev := int(_snap.get("revenue", 0))
	var exp := int(_snap.get("expenses", 0))
	var cards := [
		{
			"title": UiText.t("career.finances.card.profit"),
			"value": ("%s%s" % ["+" if profit >= 0 else "−", _money(abs(profit))]),
			"sub": UiText.t("career.finances.card.profit_sub", {"rev": _money(rev), "exp": _money(exp)}),
			"accent": COL_POS if profit >= 0 else COL_NEG,
		},
		{
			"title": UiText.t("career.finances.card.revenue"),
			"value": _money(rev),
			"sub": UiText.t("career.finances.card.revenue_sub"),
			"accent": COL_POS,
		},
		{
			"title": UiText.t("career.finances.card.expenses"),
			"value": _money(exp),
			"sub": UiText.t("career.finances.card.expenses_sub"),
			"accent": COL_NEG,
		},
	]
	for i in range(3):
		var r := Rect2(area.position.x, area.position.y + i * (card_h + GAP), left_w, card_h)
		_overview_rects.append(r)
		var sel := _overview_card == i
		draw_rect(r, COL_DARK if sel else COL_PANEL, true)
		draw_rect(Rect2(r.position.x, r.position.y, 4.0, r.size.y),
			UiTokens.FOCUS_MARK if sel else UiTokens.RAIL, true)
		if not sel:
			draw_rect(r, UiTokens.TABLE_DIVIDER, false, 1.0)
		var ink_main := UiTokens.FOCUS_MARK if sel else UiTokens.INK
		var ink_sub := UiTokens.FOCUS_INK_2 if sel else UiTokens.INK_2
		draw_string(UiTheme.inter(600), Vector2(r.position.x + 24.0, r.position.y + 34.0),
			str(cards[i]["title"]), HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 40.0, 15, ink_sub)
		draw_string(UiTheme.barlow(700), Vector2(r.position.x + 24.0, r.position.y + 84.0),
			str(cards[i]["value"]), HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 40.0, 42, ink_main)
		draw_string(UiTheme.inter(500), Vector2(r.position.x + 24.0, r.end.y - 24.0),
			str(cards[i]["sub"]), HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 40.0, 15, ink_sub)

	# Right top: Donut breakdown panel
	var kpi_h := 132.0
	var chart_h := area.size.y - kpi_h - GAP
	var chart_rect := Rect2(right_x, area.position.y, right_w, chart_h)
	draw_rect(chart_rect, COL_PANEL, true)
	draw_rect(chart_rect, Color(0.0, 0.0, 0.0, 0.08), false, 1.0)
	_draw_breakdown_panel(chart_rect)

	# Right bottom: CLUB WORTH & FORECAST plates
	var kpi_y := chart_rect.end.y + GAP
	var kpi_w := (right_w - GAP) * 0.5
	var worth := int(_snap.get("club_worth", 0))
	var forecast := int(_snap.get("club_worth_forecast", worth))
	var diff := forecast - worth
	_draw_kpi_plate(Rect2(right_x, kpi_y, kpi_w, kpi_h),
		UiText.t("career.finances.kpi.club_worth"), _money(worth),
		UiText.t("career.finances.kpi.club_worth_sub"), UiTokens.INK_2)
	_draw_kpi_plate(Rect2(right_x + kpi_w + GAP, kpi_y, right_w - kpi_w - GAP, kpi_h),
		UiText.t("career.finances.kpi.forecast"), _money(forecast),
		UiText.t("career.finances.kpi.forecast_sub", {
			"arrow": "▲" if diff >= 0 else "▼",
			"amount": _money(abs(diff)),
		}),
		COL_POS if diff >= 0 else COL_NEG)


func _draw_breakdown_panel(rect: Rect2) -> void:
	var segments: Array = []
	var title := ""
	var center_val := ""
	if _overview_card == 0:
		title = UiText.t("career.finances.chart.rev_vs_exp")
		var rev := maxi(0, int(_snap.get("revenue", 0)))
		var exp := maxi(0, int(_snap.get("expenses", 0)))
		var net := rev - exp
		center_val = "%s%s" % ["+" if net >= 0 else "−", _money(abs(net))]
		segments = [
			{"label": UiText.t("career.finances.seg.revenue"), "value": rev, "color": COL_POS},
			{"label": UiText.t("career.finances.seg.expenses"), "value": exp, "color": COL_NEG},
		]
	elif _overview_card == 1:
		title = UiText.t("career.finances.chart.rev_breakdown")
		var rb: Dictionary = _snap.get("revenue_breakdown", {})
		center_val = _money(int(_snap.get("revenue", 0)))
		segments = [
			{"label": UiText.t("career.finances.seg.transfers"), "value": int(rb.get("transfers", 0)), "color": COL_ACCENT},
			{"label": UiText.t("career.finances.seg.gate"), "value": int(rb.get("gate", 0)), "color": COL_POS},
			{"label": UiText.t("career.finances.seg.tv"), "value": int(rb.get("tv", 0)), "color": COL_PURPLE},
			{"label": UiText.t("career.finances.seg.prizes"), "value": int(rb.get("prizes", 0)), "color": COL_AMBER},
		]
	else:
		title = UiText.t("career.finances.chart.exp_breakdown")
		var eb: Dictionary = _snap.get("expenses_breakdown", {})
		center_val = _money(int(_snap.get("expenses", 0)))
		segments = [
			{"label": UiText.t("career.finances.seg.transfers"), "value": int(eb.get("transfers", 0)), "color": COL_NEG},
			{"label": UiText.t("career.finances.seg.wages"), "value": int(eb.get("wages", 0)), "color": COL_AMBER},
			{"label": UiText.t("career.finances.seg.scouting"), "value": int(eb.get("scouts", 0)), "color": COL_PURPLE},
		]

	draw_string(UiTheme.inter(700), Vector2(rect.position.x + 26.0, rect.position.y + 34.0),
		title, HORIZONTAL_ALIGNMENT_LEFT, rect.size.x - 52.0, 16, UiTokens.INK_2)

	var total := 0
	for s in segments:
		total += maxi(0, int(s["value"]))
	var cx := rect.position.x + 175.0
	var cy := rect.position.y + rect.size.y * 0.56
	var radius := minf(112.0, rect.size.y * 0.34)
	var thickness := 26.0

	if total <= 0:
		draw_arc(Vector2(cx, cy), radius, 0.0, TAU, 48, Color(0.0, 0.0, 0.0, 0.12), thickness, true)
	else:
		var start_a := -PI * 0.5
		for s in segments:
			var v := maxi(0, int(s["value"]))
			if v <= 0:
				continue
			var sweep := TAU * float(v) / float(total)
			draw_arc(Vector2(cx, cy), radius, start_a, start_a + sweep,
				maxi(6, int(sweep * 14.0)), s["color"], thickness, true)
			start_a += sweep

	draw_string(UiTheme.barlow(700), Vector2(cx - 88.0, cy + 10.0), center_val,
		HORIZONTAL_ALIGNMENT_CENTER, 176.0, 28, UiTokens.INK)

	# Legend on the right of donut
	var lx := cx + radius + 54.0
	var ly := rect.position.y + 84.0
	var lw := maxf(160.0, rect.end.x - lx - 26.0)
	for s in segments:
		var v := maxi(0, int(s["value"]))
		var pct := int(roundf(float(v) / float(total) * 100.0)) if total > 0 else 0
		draw_rect(Rect2(lx, ly - 13.0, 14.0, 14.0), s["color"], true)
		draw_string(UiTheme.inter(600), Vector2(lx + 24.0, ly),
			str(s["label"]), HORIZONTAL_ALIGNMENT_LEFT, lw - 120.0, 16, UiTokens.INK)
		draw_string(UiTheme.barlow(700), Vector2(lx + 24.0, ly),
			"%s (%d%%)" % [_money(v), pct], HORIZONTAL_ALIGNMENT_RIGHT, lw - 24.0, 18, UiTokens.INK)
		ly += 44.0


func _draw_kpi_plate(rect: Rect2, caption: String, val: String, sub: String,
		sub_col: Color) -> void:
	draw_rect(rect, COL_PANEL, true)
	draw_rect(rect, UiTokens.TABLE_DIVIDER, false, 1.0)
	draw_string(UiTheme.inter(600), Vector2(rect.position.x + 22.0, rect.position.y + 32.0),
		caption, HORIZONTAL_ALIGNMENT_LEFT, rect.size.x - 44.0, 14, UiTokens.INK_2)
	draw_string(UiTheme.barlow(700), Vector2(rect.position.x + 22.0, rect.position.y + 78.0),
		val, HORIZONTAL_ALIGNMENT_LEFT, rect.size.x - 44.0, 36, UiTokens.INK)
	draw_string(UiTheme.inter(500), Vector2(rect.position.x + 22.0, rect.end.y - 18.0),
		sub, HORIZONTAL_ALIGNMENT_LEFT, rect.size.x - 44.0, 14, sub_col)


func _draw_transactions(area: Rect2) -> void:
	_filter_rects.clear()
	_tx_row_rects.clear()

	# Filter pills
	var fx := area.position.x
	var fy := area.position.y
	for i in range(TX_FILTER_LABELS.size()):
		var r := Rect2(fx, fy, 152.0, 38.0)
		_filter_rects.append(r)
		var active := _tx_filter == i
		draw_rect(r, COL_DARK if active else COL_PANEL, true)
		if not active:
			draw_rect(r, Color(0.0, 0.0, 0.0, 0.12), false, 1.0)
		draw_string(UiTheme.inter(700), Vector2(r.position.x, r.position.y + 25.0),
			_tx_filter_label(i), HORIZONTAL_ALIGNMENT_CENTER, r.size.x, 14,
			UiTokens.FOCUS_MARK if active else UiTokens.INK)
		fx += 162.0

	var list_y := fy + 50.0
	var list_h := area.size.y - 50.0
	var list_w := floorf(area.size.x * 0.58)
	var detail_x := area.position.x + list_w + GAP
	var detail_w := area.size.x - list_w - GAP

	draw_rect(Rect2(area.position.x, list_y, list_w, list_h), COL_PANEL, true)
	draw_rect(Rect2(detail_x, list_y, detail_w, list_h), COL_PANEL, true)

	var txs: Array = _snap.get("transactions", [])
	if txs.is_empty():
		draw_string(UiTheme.inter(500), Vector2(area.position.x + 24.0, list_y + 44.0),
			UiText.t("career.finances.tx.empty"),
			HORIZONTAL_ALIGNMENT_LEFT, list_w - 48.0, 16, UiTokens.INK_2)
		return

	var max_rows := maxi(1, int(floor(list_h / ROW_H)))
	for i in range(mini(max_rows, txs.size() - _tx_scroll)):
		var idx := _tx_scroll + i
		var tx: Dictionary = txs[idx]
		var r := Rect2(area.position.x, list_y + i * ROW_H, list_w, ROW_H - 2.0)
		_tx_row_rects.append(r)
		var sel := idx == _tx_index
		draw_rect(r, COL_DARK if sel else (COL_CARD if i % 2 == 1 else COL_PANEL), true)
		var amt := int(tx.get("amount", 0))
		var ink := Color.WHITE if sel else UiTokens.INK
		var sub := Color("94a3b8") if sel else UiTokens.INK_2
		var date_str := str(tx.get("month", tx.get("date", "")))
		draw_string(UiTheme.inter(600), Vector2(r.position.x + 16.0, r.position.y + 32.0),
			date_str, HORIZONTAL_ALIGNMENT_LEFT, 108.0, 14, sub)
		draw_string(UiTheme.inter(600), Vector2(r.position.x + 130.0, r.position.y + 32.0),
			UiText.resolve_record(tx, "label"), HORIZONTAL_ALIGNMENT_LEFT, list_w - 290.0, 16, ink)
		var amt_str := "%s%s" % ["+" if amt >= 0 else "−", _money(abs(amt))]
		draw_string(UiTheme.barlow(700), Vector2(r.end.x - 154.0, r.position.y + 33.0),
			amt_str, HORIZONTAL_ALIGNMENT_RIGHT, 138.0, 20, COL_POS if amt >= 0 else COL_NEG)

	# Detail panel on right
	var sel_tx: Dictionary = txs[clampi(_tx_index, 0, txs.size() - 1)]
	var dx := detail_x + 28.0
	var dy := list_y + 36.0
	var dw := detail_w - 56.0
	var samt := int(sel_tx.get("amount", 0))
	var cat_label := UiText.t("career.finances.filter.transfers") if str(sel_tx.get("category", "")) == "transfers" \
		else UiText.t("career.finances.tx.club_operations")
	draw_string(UiTheme.inter(700), Vector2(dx, dy), cat_label,
		HORIZONTAL_ALIGNMENT_LEFT, dw, 14, UiTokens.INK_2)
	draw_string(UiTheme.barlow(700), Vector2(dx, dy + 42.0),
		UiText.resolve_record(sel_tx, "label"), HORIZONTAL_ALIGNMENT_LEFT, dw, 30, UiTokens.INK)
	draw_string(UiTheme.barlow(700), Vector2(dx, dy + 96.0),
		"%s%s" % ["+" if samt >= 0 else "−", _money(abs(samt))],
		HORIZONTAL_ALIGNMENT_LEFT, dw, 42, COL_POS if samt >= 0 else COL_NEG)

	var kind_id := str(sel_tx.get("kind", ""))
	var kind_text := UiText.upper(kind_id.replace("_", " "))
	if not kind_id.is_empty():
		var kind_key := "career.finances.kind." + kind_id
		var kind_lut := UiText._lookup(UiText.locale(), kind_key)
		if kind_lut.is_empty():
			kind_lut = UiText._lookup(UiText.FALLBACK, kind_key)
		if not kind_lut.is_empty():
			kind_text = kind_lut
	var detail_rows: Array = [
		[UiText.t("career.inbox.meta.date"), str(sel_tx.get("month", sel_tx.get("date", "—")))],
		[UiText.t("career.finances.tx.type"), kind_text],
	]
	if int(sel_tx.get("weekly_wage", 0)) > 0:
		detail_rows.append([UiText.t("career.release.weekly_wage"), UiText.format_money(int(sel_tx["weekly_wage"]), true)])
	if int(sel_tx.get("count", 0)) > 0:
		detail_rows.append([UiText.t("career.finances.tx.entries_aggregated"), str(int(sel_tx["count"]))])
	var denom := int(_snap.get("revenue", 0)) if samt >= 0 else int(_snap.get("expenses", 0))
	if denom > 0:
		var share := clampf(float(abs(samt)) / float(denom) * 100.0, 0.0, 100.0)
		detail_rows.append([
			UiText.t("career.finances.tx.share_rev") if samt >= 0 else UiText.t("career.finances.tx.share_exp"),
			"%.1f%%" % share,
		])

	var ry := dy + 144.0
	for pair in detail_rows:
		draw_rect(Rect2(dx, ry - 22.0, dw, 40.0), COL_CARD, true)
		draw_string(UiTheme.inter(600), Vector2(dx + 14.0, ry + 4.0),
			str(pair[0]), HORIZONTAL_ALIGNMENT_LEFT, dw * 0.58, 14, UiTokens.INK_2)
		draw_string(UiTheme.barlow(700), Vector2(dx + 14.0, ry + 5.0),
			str(pair[1]), HORIZONTAL_ALIGNMENT_RIGHT, dw - 28.0, 18, UiTokens.INK)
		ry += 48.0


func _draw_budget(area: Rect2) -> void:
	var top_h := 240.0
	var half_w := (area.size.x - GAP) * 0.5
	var pool := int(_snap.get("pool", 0))
	var preview := CareerFinances.preview_allocate(pool, _draft_ratio)
	var new_tb := int(preview["transfer_budget"])
	var new_wb := int(preview["wage_budget"])
	var start_tb := int(_snap.get("starting_transfer_budget", 0))
	var start_wb := int(_snap.get("starting_wage_budget", 0))
	var weekly_bill := int(_snap.get("weekly_wage_bill", 0))
	var spent := int(_snap.get("transfer_spent", 0))
	var earned := int(_snap.get("transfer_earned", 0))

	# Left summary: TRANSFER BUDGET
	var left_r := Rect2(area.position.x, area.position.y, half_w, top_h)
	draw_rect(left_r, COL_PANEL, true)
	draw_rect(Rect2(left_r.position.x, left_r.position.y, 4.0, left_r.size.y), UiTokens.FOCUS_FILL, true)
	draw_string(UiTheme.inter(700), Vector2(left_r.position.x + 26.0, left_r.position.y + 34.0),
		UiText.t("career.squad.finance.transfer_budget"), HORIZONTAL_ALIGNMENT_LEFT, half_w - 52.0, 15, UiTokens.INK_2)
	draw_string(UiTheme.barlow(700), Vector2(left_r.position.x + 26.0, left_r.position.y + 88.0),
		_money(new_tb), HORIZONTAL_ALIGNMENT_LEFT, half_w - 52.0, 46, UiTokens.INK)
	_draw_budget_row(left_r, 128.0, UiText.t("career.finances.budget.starting"), _money(start_tb))
	_draw_budget_row(left_r, 166.0, UiText.t("career.finances.budget.spent_earned"), "%s / %s" % [_money(spent), _money(earned)])
	_draw_budget_row(left_r, 204.0, UiText.t("career.finances.budget.current_saved"), _money(int(_snap.get("transfer_budget", 0))))

	# Right summary: WAGE BUDGET
	var right_r := Rect2(area.position.x + half_w + GAP, area.position.y, area.size.x - half_w - GAP, top_h)
	draw_rect(right_r, COL_PANEL, true)
	draw_rect(Rect2(right_r.position.x, right_r.position.y, 4.0, right_r.size.y), UiTokens.RAIL, true)
	draw_string(UiTheme.inter(700), Vector2(right_r.position.x + 26.0, right_r.position.y + 34.0),
		UiText.t("career.finances.budget.wage_free"), HORIZONTAL_ALIGNMENT_LEFT, right_r.size.x - 52.0, 15, UiTokens.INK_2)
	draw_string(UiTheme.barlow(700), Vector2(right_r.position.x + 26.0, right_r.position.y + 88.0),
		UiText.format_money(new_wb, true), HORIZONTAL_ALIGNMENT_LEFT, right_r.size.x - 52.0, 46, UiTokens.INK)
	_draw_budget_row(right_r, 128.0, UiText.t("career.finances.budget.starting_wage"), UiText.format_money(start_wb, true))
	_draw_budget_row(right_r, 166.0, UiText.t("career.finances.budget.weekly_bill"), UiText.format_money(weekly_bill, true))
	_draw_budget_row(right_r, 204.0, UiText.t("career.finances.budget.saved_free"), UiText.format_money(int(_snap.get("wage_budget", 0)), true))

	# Bottom panel: 52:1 Interactive Slider + Apply button
	var bot_y := area.position.y + top_h + GAP
	var bot_h := maxf(180.0, area.size.y - top_h - GAP)
	var bot_r := Rect2(area.position.x, bot_y, area.size.x, bot_h)
	draw_rect(bot_r, COL_PANEL, true)
	draw_rect(bot_r, UiTokens.TABLE_DIVIDER, false, 1.0)

	var tr_pct := int(roundf(_draft_ratio * 100.0))
	var wg_pct := 100 - tr_pct
	draw_string(UiTheme.inter(700), Vector2(bot_r.position.x + 28.0, bot_r.position.y + 36.0),
		UiText.t("career.finances.budget.slider_title"),
		HORIZONTAL_ALIGNMENT_LEFT, bot_r.size.x - 280.0, 15, UiTokens.INK_2)
	draw_string(UiTheme.barlow(700), Vector2(bot_r.position.x + 28.0, bot_r.position.y + 38.0),
		UiText.t("career.finances.budget.split", {"transfer": tr_pct, "wage": wg_pct}),
		HORIZONTAL_ALIGNMENT_RIGHT, bot_r.size.x - 56.0, 24, UiTokens.INK)

	_slider_rect = Rect2(bot_r.position.x + 36.0, bot_r.position.y + 84.0, bot_r.size.x - 72.0, 18.0)
	draw_rect(_slider_rect, Color(UiTokens.INK, 0.14), true)
	draw_rect(Rect2(_slider_rect.position.x, _slider_rect.position.y,
		_slider_rect.size.x * _draft_ratio, _slider_rect.size.y), UiTokens.FOCUS_FILL, true)
	if _budget_focus == 0:
		draw_rect(_slider_rect.grow(3.0), UiTokens.FOCUS_FILL, false, 2.0)
	var knob_x := _slider_rect.position.x + _slider_rect.size.x * _draft_ratio
	draw_rect(Rect2(knob_x - 7.0, _slider_rect.position.y - 7.0, 14.0, _slider_rect.size.y + 14.0),
		UiTokens.RAIL, true)

	_apply_rect = Rect2(bot_r.end.x - 286.0, bot_r.end.y - 68.0, 254.0, 48.0)
	draw_rect(_apply_rect, UiTokens.FOCUS_FILL, true)
	draw_string(UiTheme.barlow(700), Vector2(_apply_rect.position.x, _apply_rect.position.y + 32.0),
		UiText.t("career.finances.budget.apply"), HORIZONTAL_ALIGNMENT_CENTER, _apply_rect.size.x, 20,
		UiTokens.FOCUS_MARK if _budget_focus == 1 else UiTokens.FOCUS_INK)
	draw_string(UiTheme.inter(500), Vector2(bot_r.position.x + 36.0, bot_r.end.y - 38.0),
		UiText.t("career.finances.budget.footer_hint"),
		HORIZONTAL_ALIGNMENT_LEFT, bot_r.size.x - 360.0, 15, UiTokens.INK_2)


func _draw_budget_row(panel: Rect2, y_off: float, label: String, val: String) -> void:
	draw_string(UiTheme.inter(600), Vector2(panel.position.x + 26.0, panel.position.y + y_off),
		label, HORIZONTAL_ALIGNMENT_LEFT, panel.size.x * 0.55, 14, UiTokens.INK_2)
	draw_string(UiTheme.barlow(700), Vector2(panel.position.x + 26.0, panel.position.y + y_off + 1.0),
		val, HORIZONTAL_ALIGNMENT_RIGHT, panel.size.x - 52.0, 18, UiTokens.INK)


func _ui_nav() -> Node:
	return get_node_or_null("/root/UiNav")


static func _money(amount: int) -> String:
	return UiText.format_money(amount)
