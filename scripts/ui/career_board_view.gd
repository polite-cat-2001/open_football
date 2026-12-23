class_name CareerBoardView
extends Control
# OFFICE > BOARD EXPECTATIONS sub-screen: left category cards (OVERVIEW +
# active categories with priority chips, hiding CONTINENTAL when absent) and
# right detail panel (TRUST/AUTH/prestige overview or live objective progress).

signal closed
signal changed
signal state_changed

const GAP := 10.0
const COL_DARK := UiTokens.FOCUS_FILL
const COL_PANEL := UiTokens.TILE
const COL_CARD := Color(0.113725, 0.129412, 0.219608, 0.055)
const COL_POS := UiTokens.MARK_WIN
const COL_AMBER := UiTokens.MARK_WARN
const COL_NEG := UiTokens.MARK_LOSS
const COL_BLUE := UiTokens.FOCUS_FILL
const COL_SLATE := UiTokens.INK_2

var _career: Career
var _catalog: TeamCatalog
var _open := false
var _snap: Dictionary = {}
var _items: Array = [] # [{"id": "overview", ...}, {"id": "domestic", ...}, ...]
var _selected := 0
var _card_rects: Array[Rect2] = []


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	_connect_nav()
	resized.connect(queue_redraw)


func open(career: Career, catalog: TeamCatalog, _payload: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	_open = true
	visible = true
	_selected = 0
	refresh()
	state_changed.emit()


func close() -> void:
	_open = false
	visible = false


func refresh() -> void:
	if _career == null:
		return
	_snap = CareerBoard.snapshot(_career, _catalog)
	var verdict := UiText.resolve_record(_snap, "verdict")
	if verdict.is_empty():
		verdict = UiText.t("career.board.verdict.on_track")
	_items = [{"id": "overview", "label": UiText.t("career.board.overview"), "priority": "",
		"priority_label": UiText.t("career.board.summary"), "status": verdict, "_is_overview": true}]
	for cat in _snap.get("categories", []):
		if cat is Dictionary:
			_items.append(cat)
	_selected = clampi(_selected, 0, maxi(0, _items.size() - 1))
	queue_redraw()


func _apply_locale() -> void:
	if _career != null:
		refresh()
	else:
		queue_redraw()


static func _try_t(k: String, fallback: String) -> String:
	var txt := UiText._lookup(UiText.locale(), k)
	if txt.is_empty():
		txt = UiText._lookup(UiText.FALLBACK, k)
	return txt if not txt.is_empty() else fallback


func _status_label(st: String) -> String:
	return _try_t("career.board.status." + st, UiText.upper(st.replace("_", " ")))


func _priority_label(prio: String, fallback: String) -> String:
	if prio.is_empty():
		return fallback
	return _try_t("career.board.priority." + prio.to_lower(), fallback)


func _category_label(cat: Dictionary) -> String:
	if bool(cat.get("_is_overview", false)):
		return UiText.t("career.board.overview")
	var resolved := UiText.resolve_record(cat, "label")
	if not resolved.is_empty():
		return resolved
	return _try_t("career.board.cat." + str(cat.get("id", "")), str(cat.get("label", "")))


func focus_initial() -> void:
	if get_viewport() != null:
		get_viewport().gui_release_focus()
	queue_redraw()


func selected_category() -> String:
	if _items.is_empty():
		return "overview"
	return str((_items[_selected] as Dictionary).get("id", "overview"))


func select_category(id: String) -> void:
	for i in range(_items.size()):
		if str((_items[i] as Dictionary).get("id", "")) == id:
			_selected = i
			queue_redraw()
			state_changed.emit()
			return


func category_ids() -> Array:
	var out: Array = []
	for it in _items:
		out.append(str((it as Dictionary).get("id", "")))
	return out


func status() -> String:
	return ""


func status_error() -> bool:
	return false


func hints() -> Array:
	var nav := _ui_nav()
	var gp: bool = nav != null and bool(nav.call("using_gamepad"))
	return [
		{"keys": ["↑", "↓"], "label": UiText.t("career.board.hint.category")},
		{"keys": ["B"] if gp else ["ESC"], "label": UiText.t("career.board.hint.office")},
	]


# Input ----------------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _ui_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.cancelled.connect(_on_nav_cancelled)


func _on_nav_moved(dir: Vector2i) -> void:
	if not _open or not is_visible_in_tree() or _items.is_empty():
		return
	if dir == Vector2i.UP:
		_selected = posmod(_selected - 1, _items.size())
		queue_redraw()
		state_changed.emit()
	elif dir == Vector2i.DOWN:
		_selected = posmod(_selected + 1, _items.size())
		queue_redraw()
		state_changed.emit()


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree():
		return
	closed.emit()


func _gui_input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree():
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			for i in range(_card_rects.size()):
				if _card_rects[i].has_point(mb.position):
					_selected = i
					queue_redraw()
					state_changed.emit()
					return


# Drawing --------------------------------------------------------------------

func _draw() -> void:
	if not visible or size.x <= 0.0 or size.y <= 0.0 or _items.is_empty():
		return
	_card_rects.clear()
	var left_w := floorf(size.x * 0.34)
	var right_x := left_w + GAP
	var right_w := size.x - left_w - GAP
	var count := _items.size()
	var card_h := minf(92.0, (size.y - GAP * float(maxi(0, count - 1))) / float(maxi(1, count)))

	for i in range(count):
		var item: Dictionary = _items[i]
		var r := Rect2(0.0, i * (card_h + GAP), left_w, card_h)
		_card_rects.append(r)
		var sel := i == _selected
		var prio := str(item.get("priority", ""))
		draw_rect(r, COL_DARK if sel else COL_PANEL, true)
		var rail_col := UiTokens.FOCUS_MARK if sel else (UiTokens.RAIL if prio == "critical" else Color(UiTokens.INK, 0.18))
		draw_rect(Rect2(r.position.x, r.position.y, 4.0, r.size.y), rail_col, true)
		if not sel:
			draw_rect(r, UiTokens.TABLE_DIVIDER, false, 1.0)
		var ink := UiTokens.FOCUS_MARK if sel else UiTokens.INK
		var sub := UiTokens.FOCUS_INK_2 if sel else UiTokens.INK_2
		draw_string(UiTheme.barlow(700), Vector2(r.position.x + 20.0, r.position.y + 38.0),
			_category_label(item), HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 150.0, 22, ink)
		# Priority chip — restrained design-system pill
		var chip_text := UiText.t("career.board.summary") if bool(item.get("_is_overview", false)) \
			else _priority_label(prio, str(item.get("priority_label", "")))
		if not chip_text.is_empty():
			var chip_r := Rect2(r.end.x - 128.0, r.position.y + 16.0, 114.0, 26.0)
			var chip_bg := Color(1.0, 1.0, 1.0, 0.12) if sel else (
				Color(UiTokens.RAIL, 0.12) if prio == "critical" else Color(UiTokens.INK, 0.07))
			var chip_ink := UiTokens.FOCUS_INK if sel else (
				UiTokens.RAIL if prio == "critical" else UiTokens.INK_2)
			draw_rect(chip_r, chip_bg, true)
			draw_string(UiTheme.inter(700), Vector2(chip_r.position.x, chip_r.position.y + 19.0),
				chip_text, HORIZONTAL_ALIGNMENT_CENTER, chip_r.size.x, 14, chip_ink)
		var st_text := str(item.get("status", "")) if bool(item.get("_is_overview", false)) \
			else _status_label(str(item.get("status", "")))
		draw_string(UiTheme.inter(600), Vector2(r.position.x + 20.0, r.end.y - 18.0),
			st_text, HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 40.0, 14, sub)

	var detail := Rect2(right_x, 0.0, right_w, size.y)
	draw_rect(detail, COL_PANEL, true)
	draw_rect(detail, Color(0.0, 0.0, 0.0, 0.08), false, 1.0)
	if _selected == 0:
		_draw_overview_detail(detail)
	else:
		_draw_category_detail(detail, _items[_selected])


func _draw_overview_detail(rect: Rect2) -> void:
	var trust_val := int(_snap.get("trust", 75))
	var auth_val := int(_snap.get("authority", 50))
	var prestige_val := int(_snap.get("club_prestige", 60))
	var verdict := UiText.resolve_record(_snap, "verdict")
	if verdict.is_empty():
		verdict = UiText.t("career.board.verdict.on_track")
	var t_col := COL_NEG if trust_val < 50 else UiTokens.FOCUS_FILL

	var pad := 30.0
	var inner_w := rect.size.x - pad * 2.0
	var card_w := (inner_w - GAP * 2.0) / 3.0
	var kpi_y := rect.position.y + pad
	var kpi_h := 144.0

	_draw_metric_box(Rect2(rect.position.x + pad, kpi_y, card_w, kpi_h),
		UiText.t("career.board.kpi.trust"), "%d / 100" % trust_val, verdict,
		COL_NEG if trust_val < 50 else UiTokens.INK_2)
	_draw_metric_box(Rect2(rect.position.x + pad + card_w + GAP, kpi_y, card_w, kpi_h),
		UiText.t("career.board.kpi.authority"), "%d / 100" % auth_val,
		UiText.t("career.board.kpi.authority_sub"), UiTokens.INK_2)
	_draw_metric_box(Rect2(rect.position.x + pad + (card_w + GAP) * 2.0, kpi_y,
		inner_w - (card_w + GAP) * 2.0, kpi_h),
		UiText.t("career.board.kpi.prestige"), "%d / 100" % prestige_val,
		UiText.t("career.board.kpi.prestige_sub"), UiTokens.INK_2)

	# Trust progress bar
	var bar_y := kpi_y + kpi_h + 22.0
	var bar_r := Rect2(rect.position.x + pad, bar_y, inner_w, 12.0)
	draw_rect(bar_r, Color(UiTokens.INK, 0.10), true)
	draw_rect(Rect2(bar_r.position.x, bar_r.position.y,
		bar_r.size.x * clampf(float(trust_val) / 100.0, 0.0, 1.0), bar_r.size.y), t_col, true)

	# Top featured objectives
	var obj_y := bar_y + 44.0
	draw_string(UiTheme.inter(700), Vector2(rect.position.x + pad, obj_y),
		UiText.t("career.board.key_objectives"), HORIZONTAL_ALIGNMENT_LEFT, inner_w, 15, UiTokens.INK_2)
	obj_y += 20.0
	var featured: Array = _snap.get("featured_objectives", [])
	for obj in featured:
		if obj_y + 84.0 > rect.end.y - 16.0:
			break
		_draw_objective_row(Rect2(rect.position.x + pad, obj_y, inner_w, 82.0), obj)
		obj_y += 92.0


func _draw_category_detail(rect: Rect2, cat: Dictionary) -> void:
	var pad := 30.0
	var inner_w := rect.size.x - pad * 2.0
	var prio := str(cat.get("priority", "medium"))
	var accent := _priority_color(prio)

	draw_string(UiTheme.inter(700), Vector2(rect.position.x + pad, rect.position.y + 38.0),
		UiText.t("career.board.priority_line", {
			"priority": _priority_label(prio, str(cat.get("priority_label", UiText.upper(prio)))),
		}),
		HORIZONTAL_ALIGNMENT_LEFT, inner_w, 15, accent)
	draw_string(UiTheme.barlow(700), Vector2(rect.position.x + pad, rect.position.y + 78.0),
		_category_label(cat), HORIZONTAL_ALIGNMENT_LEFT, inner_w, 34, UiTokens.INK)

	var y := rect.position.y + 106.0
	var objs: Array = cat.get("objectives", [])
	for obj in objs:
		if y + 96.0 > rect.end.y - 16.0:
			break
		_draw_objective_row(Rect2(rect.position.x + pad, y, inner_w, 96.0), obj)
		y += 108.0


func _draw_objective_row(r: Rect2, obj: Dictionary) -> void:
	draw_rect(r, COL_CARD, true)
	var st := str(obj.get("status", "on_track"))
	var st_col := _status_color(st)
	draw_rect(Rect2(r.position.x, r.position.y, 4.0, r.size.y), st_col, true)
	draw_string(UiTheme.barlow(700), Vector2(r.position.x + 18.0, r.position.y + 30.0),
		UiText.resolve_record(obj, "title"), HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 160.0, 22, UiTokens.INK)
	var badge := _status_label(st)
	draw_string(UiTheme.inter(700), Vector2(r.end.x - 140.0, r.position.y + 28.0),
		badge, HORIZONTAL_ALIGNMENT_RIGHT, 124.0, 14, st_col)

	var progress_text := _objective_progress_text(obj)
	draw_string(UiTheme.inter(500), Vector2(r.position.x + 18.0, r.position.y + 54.0),
		progress_text, HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 36.0, 15, UiTokens.INK_2)

	var frac := _objective_progress_frac(obj)
	var pb := Rect2(r.position.x + 18.0, r.end.y - 18.0, r.size.x - 36.0, 8.0)
	draw_rect(pb, Color(0.0, 0.0, 0.0, 0.10), true)
	draw_rect(Rect2(pb.position.x, pb.position.y, pb.size.x * frac, pb.size.y), st_col, true)


func _draw_metric_box(r: Rect2, caption: String, val: String, sub: String,
		sub_color: Color) -> void:
	draw_rect(r, COL_CARD, true)
	draw_string(UiTheme.inter(600), Vector2(r.position.x + 18.0, r.position.y + 32.0),
		caption, HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 36.0, 14, UiTokens.INK_2)
	draw_string(UiTheme.barlow(700), Vector2(r.position.x + 18.0, r.position.y + 84.0),
		val, HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 36.0, 40, UiTokens.INK)
	draw_string(UiTheme.inter(700), Vector2(r.position.x + 18.0, r.end.y - 18.0),
		sub, HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 36.0, 14, sub_color)


func _objective_progress_text(obj: Dictionary) -> String:
	var kind := str(obj.get("kind", ""))
	var p := int(obj.get("progress", 0))
	var t := int(obj.get("target", 1))
	match kind:
		"win_league", "top_four", "top_half", "avoid_relegation", "gain_promotion":
			return UiText.t("career.board.prog.league_pos", {"pos": p, "target": t}) if p > 0 \
				else UiText.t("career.board.prog.league_underway", {"target": t})
		"finish_profit":
			return UiText.t("career.board.prog.profit", {
				"current": UiText.format_money(p),
				"target": UiText.format_money(t),
			})
		"wage_growth_cap":
			return UiText.t("career.board.prog.wage_growth", {
				"current": "%+d" % p,
				"cap": t,
			})
		"sign_star":
			return UiText.t("career.board.prog.star_done") if p > 0 \
				else UiText.t("career.board.prog.star_target", {"ovr": t})
		_:
			return UiText.t("career.board.prog.generic", {"current": p, "target": t})


func _objective_progress_frac(obj: Dictionary) -> float:
	var st := str(obj.get("status", "on_track"))
	if st in ["completed", "exceeded"]:
		return 1.0
	var kind := str(obj.get("kind", ""))
	var p := int(obj.get("progress", 0))
	var t := maxi(1, int(obj.get("target", 1)))
	if kind in ["win_league", "top_four", "top_half", "avoid_relegation", "gain_promotion"]:
		if p <= 0:
			return 0.5
		return clampf(float(t) / float(maxi(1, p)), 0.1, 1.0)
	if kind == "wage_growth_cap":
		return 1.0 if p <= t else clampf(1.0 - float(p - t) / 30.0, 0.1, 1.0)
	if kind == "finish_profit":
		return clampf(float(p) / float(t), 0.0, 1.0)
	return clampf(float(p) / float(t), 0.0, 1.0)


func _priority_color(prio: String) -> Color:
	match prio:
		"critical": return UiTokens.RAIL
		_: return UiTokens.INK_2


func _status_color(st: String) -> Color:
	match st:
		"completed", "exceeded": return COL_POS
		"at_risk", "partial": return COL_AMBER
		"failed": return COL_NEG
		_: return UiTokens.FOCUS_FILL


func _ui_nav() -> Node:
	return get_node_or_null("/root/UiNav")
