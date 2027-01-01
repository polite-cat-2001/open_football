class_name CareerOfficeView
extends Control
# OFFICE tab host: 5-tile asymmetric bento grid (BOARD EXPECTATIONS, FINANCES,
# toggleable YOUTH ACADEMY / YOUTH SCOUTS, MY CAREER, BROWSE JOBS) plus smooth
# fade+scale sub-screens for all Office views and embedded Youth views.

signal changed
signal view_changed
signal view_opening(view: String)
signal exit_requested
signal tab_requested(delta: int)
signal edge_requested(direction: Vector2i)
signal club_switched
signal retention_requested(context: Dictionary)

const GAP := 10.0
const TOP_ROW_H := 348.0
const FocusGrid := preload("res://scripts/ui/ui_focus_grid.gd")
const CRUMBS := {
	"board": "BOARD EXPECTATIONS",
	"finances": "FINANCES",
	"youth_roster": "YOUTH ACADEMY",
	"youth_scouts": "YOUTH SCOUTS",
	"summary": "MY CAREER",
	"jobs": "BROWSE JOBS",
}
const YOUTH_MODES := ["academy", "scouts"]

var _career: Career
var _catalog: TeamCatalog
var _current := "hub"
var _open := false
var _busy := false
var _shell_focused := false
var _suppress_next := false
var _landing_dirty := true
var _fade_token := 0

var _youth_mode := 0 # 0 = YOUTH ACADEMY, 1 = YOUTH SCOUTS
var _rstick_latched := false

var _landing: Control
var _board_tile: BentoTile
var _finances_tile: BentoTile
var _youth_tile: BentoTile
var _youth_switcher: Control
var _summary_tile: BentoTile
var _jobs_tile: BentoTile

var _roster_view: CareerYouthRosterView
var _scouts_view: CareerYouthScoutsView
var _finances_view: Control
var _board_view: Control
var _summary_view: Control
var _jobs_view: Control
var _placeholder: UiMenuPanel


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS
	_connect_nav()
	_build()
	resized.connect(_layout)
	call_deferred("_layout")


func open(career: Career, catalog: TeamCatalog, start := "hub",
		payload: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	_open = true
	_landing_dirty = true
	visible = true
	suppress_event()
	_show(_normalize_view(start), payload)


func open_route(career: Career, catalog: TeamCatalog, route: Dictionary) -> void:
	var view := _normalize_view(str(route.get("view", "hub")))
	open(career, catalog, view, route)


func close() -> void:
	_open = false
	_busy = false
	_fade_token += 1
	_cancel_crossfade()
	_freeze_landing(false)
	visible = false
	for node in _all_screens():
		if node != null:
			node.modulate.a = 1.0
			node.scale = Vector2.ONE
			node.z_index = 0
			if node != _landing and node.has_method("close"):
				node.call("close")
			elif node != _landing:
				node.visible = false


func _exit_tree() -> void:
	_fade_token += 1
	_cancel_crossfade()


func current_view() -> String:
	return _current


func is_overlay() -> bool:
	return _current != "hub"


func set_shell_focused(value: bool) -> void:
	if value:
		_shell_focused = true
		return
	set_deferred("_shell_focused", false)


func suppress_event() -> void:
	_suppress_next = true
	call_deferred("_clear_suppress")


func focus_initial() -> void:
	if not _open or not is_inside_tree():
		return
	if _current == "hub":
		var unemployed := CareerJobs.is_unemployed(_career)
		if unemployed and _jobs_tile != null:
			_jobs_tile.grab_focus()
		elif _board_tile != null and not _board_tile.disabled:
			_board_tile.grab_focus()
		elif _jobs_tile != null:
			_jobs_tile.grab_focus()
		return
	var active := _screen_for(_current)
	if active != null and active.has_method("focus_initial"):
		active.call("focus_initial")


func _crumb_label(view: String) -> String:
	match view:
		"board":
			return UiText.t("career.office.board.title")
		"finances":
			return UiText.t("career.office.finances.title")
		"youth_roster":
			return UiText.t("career.office.youth_academy.title")
		"youth_scouts":
			return UiText.t("career.office.youth_scouts.title")
		"summary":
			return UiText.t("career.office.my_career.title")
		"jobs":
			return UiText.t("career.hub.jobs.title")
	return str(CRUMBS.get(view, UiText.upper(view)))


func _obj_status_label(st: String) -> String:
	var k := "career.board.status." + st
	var txt := UiText._lookup(UiText.locale(), k)
	if txt.is_empty():
		txt = UiText._lookup(UiText.FALLBACK, k)
	return txt if not txt.is_empty() else UiText.upper(st.replace("_", " "))


func _apply_locale() -> void:
	_refresh_landing()
	for node in _all_screens():
		if node != null and node != _landing and node.has_method("_apply_locale"):
			node.call("_apply_locale")
	if _placeholder != null and _placeholder.visible:
		_placeholder.setup(_crumb_label(_current), [])
	view_changed.emit()


func breadcrumb(view := _current) -> Array[String]:
	var norm := _normalize_view(view)
	if norm == "hub":
		return []
	return [UiText.t("menu.career"), UiText.t("career.hub.tab.office"), _crumb_label(norm)]


func hints() -> Array:
	var active := _screen_for(_current)
	if _current != "hub" and active != null and active.has_method("hints"):
		return active.call("hints")
	var nav := _ui_nav()
	var gamepad: bool = nav != null and bool(nav.call("using_gamepad"))
	var out: Array = [
		{"keys": ["LB", "RB"] if gamepad else ["Q", "E"], "label": UiText.t("hints.tabs")},
		{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("hints.open")},
	]
	if get_viewport() != null and get_viewport().gui_get_focus_owner() == _youth_tile:
		out.append({"keys": ["RS"] if gamepad else ["Z", "X"], "label": UiText.t("career.office.hint.switch_youth")})
	out.append({"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("career.hub.hint.centre")})
	return out


func status() -> String:
	var active := _screen_for(_current)
	if _current != "hub" and active != null and active.has_method("status"):
		return str(active.call("status"))
	return ""


func status_error() -> bool:
	var active := _screen_for(_current)
	if _current != "hub" and active != null and active.has_method("status_error"):
		return bool(active.call("status_error"))
	return false


func refresh() -> void:
	_refresh_landing()
	if _current != "hub":
		var active := _screen_for(_current)
		if active != null and active.has_method("refresh"):
			active.call("refresh")


func youth_mode() -> String:
	return YOUTH_MODES[_youth_mode]


func toggle_youth_mode(delta := 1) -> void:
	if _career != null and CareerJobs.is_unemployed(_career):
		return
	_youth_mode = posmod(_youth_mode + delta, YOUTH_MODES.size())
	_refresh_youth_tile()
	view_changed.emit()


func board_tile() -> BentoTile:
	return _board_tile


func finances_tile() -> BentoTile:
	return _finances_tile


func youth_tile() -> BentoTile:
	return _youth_tile


func summary_tile() -> BentoTile:
	return _summary_tile


func jobs_tile() -> BentoTile:
	return _jobs_tile


func roster_view() -> CareerYouthRosterView:
	return _ensure_subview("youth_roster") as CareerYouthRosterView


func scouts_view() -> CareerYouthScoutsView:
	return _ensure_subview("youth_scouts") as CareerYouthScoutsView


func subview(id: String) -> Control:
	return _ensure_subview(id)


# Build ----------------------------------------------------------------------

func _build() -> void:
	_landing = Control.new()
	_landing.name = "Hub"
	_landing.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_landing)

	_board_tile = BentoTile.new()
	_board_tile.name = "BoardTile"
	_board_tile.title = UiText.t("career.office.board.title")
	_board_tile.subtitle = UiText.t("career.office.board.sub")
	_board_tile.glyph_name = "tactics"
	_board_tile.hero = true
	_board_tile.wide = true
	_board_tile.pressed.connect(func() -> void: _show("board", {}))
	_board_tile.focus_entered.connect(_on_tile_focused)
	_landing.add_child(_board_tile)

	_finances_tile = BentoTile.new()
	_finances_tile.name = "FinancesTile"
	_finances_tile.title = UiText.t("career.office.finances.title")
	_finances_tile.subtitle = UiText.t("career.office.finances.sub")
	_finances_tile.glyph_name = "sliders"
	_finances_tile.wide = true
	_finances_tile.pressed.connect(func() -> void: _show("finances", {}))
	_finances_tile.focus_entered.connect(_on_tile_focused)
	_landing.add_child(_finances_tile)

	_youth_tile = BentoTile.new()
	_youth_tile.name = "YouthTile"
	_youth_tile.title = UiText.t("career.office.youth_academy.title")
	_youth_tile.subtitle = UiText.t("career.office.youth_academy.sub")
	_youth_tile.glyph_name = "layers"
	_youth_tile.pressed.connect(_open_active_youth_mode)
	_youth_tile.focus_entered.connect(_on_tile_focused)
	_youth_tile.gui_input.connect(_on_youth_tile_gui_input)
	_landing.add_child(_youth_tile)

	_youth_switcher = _YouthModeBar.new()
	_youth_switcher.name = "YouthModeBar"
	_youth_switcher.switched.connect(toggle_youth_mode)
	_youth_tile.add_child(_youth_switcher)

	_summary_tile = BentoTile.new()
	_summary_tile.name = "MyCareerTile"
	_summary_tile.title = UiText.t("career.office.my_career.title")
	_summary_tile.subtitle = UiText.t("career.office.my_career.sub")
	_summary_tile.glyph_name = "trophy"
	_summary_tile.pressed.connect(func() -> void: _show("summary", {}))
	_summary_tile.focus_entered.connect(_on_tile_focused)
	_landing.add_child(_summary_tile)

	_jobs_tile = BentoTile.new()
	_jobs_tile.name = "BrowseJobsTile"
	_jobs_tile.title = UiText.t("career.hub.jobs.title")
	_jobs_tile.subtitle = UiText.t("career.office.jobs.sub")
	_jobs_tile.glyph_name = "globe"
	_jobs_tile.pressed.connect(func() -> void: _show("jobs", {}))
	_jobs_tile.focus_entered.connect(_on_tile_focused)
	_landing.add_child(_jobs_tile)

	_placeholder = UiMenuPanel.new()
	_placeholder.name = "OfficePlaceholder"
	_placeholder.visible = false
	add_child(_placeholder)


func _ensure_subview(id: String) -> Control:
	var norm := _normalize_view(id)
	match norm:
		"youth_roster":
			if _roster_view == null:
				_roster_view = CareerYouthRosterView.new()
				_roster_view.name = "YouthRosterView"
				_roster_view.visible = false
				_roster_view.position = Vector2.ZERO
				_roster_view.size = size
				_roster_view.closed.connect(_on_sub_closed)
				_roster_view.changed.connect(_on_sub_changed)
				_roster_view.state_changed.connect(func() -> void: view_changed.emit())
				add_child(_roster_view)
			return _roster_view
		"youth_scouts":
			if _scouts_view == null:
				_scouts_view = CareerYouthScoutsView.new()
				_scouts_view.name = "YouthScoutsView"
				_scouts_view.visible = false
				_scouts_view.position = Vector2.ZERO
				_scouts_view.size = size
				_scouts_view.closed.connect(_on_sub_closed)
				_scouts_view.changed.connect(_on_sub_changed)
				_scouts_view.state_changed.connect(func() -> void: view_changed.emit())
				add_child(_scouts_view)
			return _scouts_view
		"finances":
			if _finances_view == null:
				_finances_view = _try_build_subview(
					"res://scripts/ui/career_finances_view.gd", "FinancesView")
			return _finances_view if _finances_view != null else _placeholder
		"board":
			if _board_view == null:
				_board_view = _try_build_subview(
					"res://scripts/ui/career_board_view.gd", "BoardView")
			return _board_view if _board_view != null else _placeholder
		"summary":
			if _summary_view == null:
				_summary_view = _try_build_subview(
					"res://scripts/ui/career_summary_view.gd", "SummaryView")
			return _summary_view if _summary_view != null else _placeholder
		"jobs":
			if _jobs_view == null:
				_jobs_view = _try_build_subview(
					"res://scripts/ui/career_jobs_view.gd", "JobsView")
			return _jobs_view if _jobs_view != null else _placeholder
	return _landing


func _try_build_subview(path: String, node_name: String) -> Control:
	if not ResourceLoader.exists(path):
		return null
	var script := load(path) as Script
	if script == null:
		return null
	var inst := script.new() as Control
	if inst == null:
		return null
	inst.name = node_name
	inst.visible = false
	inst.position = Vector2.ZERO
	inst.size = size
	if inst.has_signal("closed"):
		inst.connect("closed", _on_sub_closed)
	if inst.has_signal("changed"):
		inst.connect("changed", _on_sub_changed)
	if inst.has_signal("state_changed"):
		inst.connect("state_changed", func() -> void: view_changed.emit())
	if inst.has_signal("club_switched"):
		inst.connect("club_switched", func() -> void:
			_refresh_landing()
			club_switched.emit())
	if inst.has_signal("retention_requested"):
		inst.connect("retention_requested", func(ctx: Dictionary) -> void:
			retention_requested.emit(ctx))
	add_child(inst)
	return inst


func _layout() -> void:
	if _landing == null or size.x <= 0.0 or size.y <= 0.0:
		return
	_landing.position = Vector2.ZERO
	_landing.size = size

	var top_h := clampf(TOP_ROW_H, 200.0, size.y * 0.56)
	var bot_y := top_h + GAP
	var bot_h := maxf(160.0, size.y - bot_y)

	# Top row: BOARD EXPECTATIONS (~880) + FINANCES (~590)
	var board_w := floorf((size.x - GAP) * (880.0 / 1470.0))
	var fin_w := size.x - board_w - GAP
	_board_tile.set_base_rect(Rect2(0.0, 0.0, board_w, top_h), Vector2(0.0, -UiTokens.SELECTED_PUSH))
	_finances_tile.set_base_rect(Rect2(board_w + GAP, 0.0, fin_w, top_h), Vector2(0.0, -UiTokens.SELECTED_PUSH))

	# Bottom row: YOUTH (~580) + MY CAREER (~440) + BROWSE JOBS (~440)
	var youth_w := floorf((size.x - GAP * 2.0) * (580.0 / 1460.0))
	var side_w := floorf((size.x - GAP * 2.0 - youth_w) * 0.5)
	var jobs_w := size.x - GAP * 2.0 - youth_w - side_w
	_youth_tile.set_base_rect(Rect2(0.0, bot_y, youth_w, bot_h), Vector2(0.0, UiTokens.SELECTED_PUSH))
	_summary_tile.set_base_rect(Rect2(youth_w + GAP, bot_y, side_w, bot_h), Vector2(0.0, UiTokens.SELECTED_PUSH))
	_jobs_tile.set_base_rect(Rect2(youth_w + GAP + side_w + GAP, bot_y, jobs_w, bot_h), Vector2(0.0, UiTokens.SELECTED_PUSH))

	if _youth_switcher != null:
		var sw_w := 148.0
		var sw_h := 30.0
		_youth_switcher.position = Vector2(_youth_tile.size.x - sw_w - 16.0, _youth_tile.size.y - sw_h - 14.0)
		_youth_switcher.size = Vector2(sw_w, sw_h)

	for node in _all_screens():
		if node != null and node != _landing:
			node.position = Vector2.ZERO
			node.size = size


func _refresh_landing() -> void:
	if _career == null or _catalog == null or _board_tile == null:
		return
	_landing_dirty = false
	var unemployed := CareerJobs.is_unemployed(_career)

	# 1. Board Expectations tile
	if unemployed:
		_board_tile.set_copy(UiText.t("career.office.board.title"),
			UiText.t("career.office.unemployed_unavailable"),
			UiText.t("career.office.board.unemployed_meta"))
		_board_tile.set_badge("")
		_board_tile.set_tile_disabled(true)
	else:
		_board_tile.set_tile_disabled(false)
		var bsnap := CareerBoard.snapshot(_career, _catalog)
		var t := int(bsnap.get("trust", 75))
		var verdict := UiText.resolve_record(bsnap, "verdict")
		if verdict.is_empty():
			verdict = UiText.t("career.board.verdict.on_track")
		var featured: Array = bsnap.get("featured_objectives", [])
		var lines: Array[String] = []
		for i in range(mini(2, featured.size())):
			var obj: Dictionary = featured[i]
			lines.append("%s [%s]" % [UiText.resolve_record(obj, "title"),
				_obj_status_label(str(obj.get("status", "on_track")))])
		_board_tile.set_copy(UiText.t("career.office.board.title"),
			UiText.t("career.office.board.trust_verdict", {"trust": t, "verdict": verdict}),
			"  ·  ".join(lines) if not lines.is_empty() else UiText.t("career.office.board.review_targets"))
		_board_tile.set_badge(verdict)

	# 2. Finances tile
	if unemployed:
		_finances_tile.set_copy(UiText.t("career.office.finances.title"),
			UiText.t("career.office.unemployed_unavailable"),
			UiText.t("career.office.finances.unemployed_meta"))
		_finances_tile.set_badge("")
		_finances_tile.set_tile_disabled(true)
	else:
		_finances_tile.set_tile_disabled(false)
		var fsnap := CareerFinances.snapshot(_career, _catalog)
		var profit := int(fsnap.get("profit", 0))
		var arrow := "▲" if profit >= 0 else "▼"
		var tb := int(fsnap.get("transfer_budget", 0))
		var wb := int(fsnap.get("wage_budget", 0))
		_finances_tile.set_copy(UiText.t("career.office.finances.title"),
			UiText.t("career.office.finances.profit_line", {"arrow": arrow, "amount": _money(abs(profit))}),
			UiText.t("career.office.finances.budget_line", {
				"transfer": _money(tb),
				"wage": UiText.format_money(wb, true),
			}))
		_finances_tile.set_badge(UiText.t("career.office.finances.badge_profit") if profit >= 0 \
			else UiText.t("career.office.finances.badge_deficit"))

	# 3. Youth toggle tile
	_refresh_youth_tile()

	# 4. My Career tile (always active)
	var ov := CareerSummary.overall_view(_career, _catalog)
	var sal := int(ov.get("manager_salary", 0))
	var sal_text := UiText.format_money(sal, true) if sal > 0 else UiText.t("career.hub.free_agent")
	_summary_tile.set_tile_disabled(false)
	_summary_tile.set_copy(UiText.t("career.office.my_career.title"),
		UiText.t("career.office.my_career.clubs_trophies", {
			"clubs": int(ov.get("clubs_count", 0)),
			"trophies": int(ov.get("total_trophies", 0)),
		}),
		UiText.t("career.office.my_career.salary_auth", {
			"salary": sal_text,
			"auth": int(ov.get("authority", 50)),
		}))
	_summary_tile.set_badge("")

	# 5. Browse Jobs tile (always active)
	var jsnap := CareerJobs.snapshot(_career, _catalog)
	var off_cnt := int(jsnap.get("offers_count", 0))
	var app_cnt := int(jsnap.get("applications_count", 0))
	_jobs_tile.set_tile_disabled(false)
	var j_sub := UiText.plural("career.office.jobs.incoming_offers", off_cnt) if off_cnt > 0 \
		else (UiText.t("career.office.jobs.free_agent_apply") if unemployed else UiText.t("career.office.jobs.apply_worldwide"))
	var j_meta := UiText.plural("career.office.jobs.pending_apps", app_cnt) if app_cnt > 0 \
		else (UiText.t("career.office.jobs.next_offers", {"date": str(jsnap.get("next_window_date", ""))}) if unemployed else UiText.t("career.office.jobs.no_apps"))
	_jobs_tile.set_copy(UiText.t("career.hub.jobs.title"), j_sub, j_meta)
	_jobs_tile.set_badge(UiText.t("career.hub.jobs.badge", {"count": off_cnt}) if off_cnt > 0 \
		else (UiText.t("career.office.jobs.badge_pending", {"count": app_cnt}) if app_cnt > 0 else ""))


func _refresh_youth_tile() -> void:
	if _youth_tile == null or _career == null or _catalog == null:
		return
	var unemployed := CareerJobs.is_unemployed(_career)
	if unemployed:
		_youth_tile.set_copy(UiText.t("career.office.youth_academy.title"),
			UiText.t("career.office.unemployed_unavailable"),
			UiText.t("career.office.youth.unemployed_meta"))
		_youth_tile.set_badge("")
		_youth_tile.set_tile_disabled(true)
		if _youth_switcher != null:
			_youth_switcher.visible = false
		return
	_youth_tile.set_tile_disabled(false)
	if _youth_switcher != null:
		_youth_switcher.visible = true
		var nav := _ui_nav()
		var gp := nav != null and bool(nav.call("using_gamepad"))
		_youth_switcher.call("setup", _youth_mode, 2, "RS" if gp else "Z / X")
	if _youth_mode == 0:
		var ya := CareerYouthAcademy.summary(_career, _catalog)
		var ready := int(ya.get("ready", 0))
		_youth_tile.set_copy(UiText.t("career.office.youth_academy.title"),
			UiText.t("career.office.youth.players_count", {
				"count": int(ya.get("count", 0)),
				"max": int(ya.get("max", 16)),
			}),
			UiText.t("career.office.youth.ready_promote", {"count": ready}) if ready > 0 \
				else UiText.t("career.office.youth.promote_at_16"))
		_youth_tile.set_badge(UiText.t("career.office.youth.ultimatum") if bool(ya.get("has_ultimatum", false)) else "")
	else:
		var ys := CareerYouthScouting.summary(_career)
		var active := int(ys.get("active_missions", 0))
		var unread := int(ys.get("unread", 0))
		_youth_tile.set_copy(UiText.t("career.office.youth_scouts.title"),
			UiText.t("career.office.youth.scouts_count", {
				"count": int(ys.get("scouts", 0)),
				"max": int(ys.get("max_scouts", 3)),
			}),
			UiText.plural("career.office.youth.active_missions", active) if active > 0 \
				else UiText.t("career.office.youth.send_worldwide"))
		_youth_tile.set_badge(UiText.t("career.hub.badge.new", {"count": unread}) if unread > 0 else "")


func _open_active_youth_mode() -> void:
	if _career != null and CareerJobs.is_unemployed(_career):
		return
	_show("youth_roster" if _youth_mode == 0 else "youth_scouts", {})


func _normalize_view(view: String) -> String:
	match view:
		"roster", "youth_roster", "academy":
			return "youth_roster"
		"scouts", "youth_scouts":
			return "youth_scouts"
		"board", "finances", "summary", "jobs":
			return view
	return "hub"


func _all_screens() -> Array:
	return [_landing, _roster_view, _scouts_view, _finances_view,
		_board_view, _summary_view, _jobs_view, _placeholder]


func _screen_for(view: String) -> Control:
	match view:
		"youth_roster":
			return _roster_view
		"youth_scouts":
			return _scouts_view
		"finances":
			return _finances_view if _finances_view != null else _placeholder
		"board":
			return _board_view if _board_view != null else _placeholder
		"summary":
			return _summary_view if _summary_view != null else _placeholder
		"jobs":
			return _jobs_view if _jobs_view != null else _placeholder
	return _landing


func _is_instant() -> bool:
	var tr := get_node_or_null("/root/UiTransition")
	return tr != null and bool(tr.get("instant"))


func _landing_tiles() -> Array[BentoTile]:
	return [_board_tile, _finances_tile, _youth_tile, _summary_tile, _jobs_tile]


func _cancel_crossfade() -> void:
	var tr := get_node_or_null("/root/UiTransition") if is_inside_tree() else null
	if tr != null and tr.has_method("cancel_owner"):
		tr.call("cancel_owner", self)


func _freeze_landing(frozen: bool) -> void:
	for tile in _landing_tiles():
		if tile != null:
			tile.set_visual_frozen(frozen)


func _snap_landing() -> void:
	for tile in _landing_tiles():
		if tile != null:
			tile.snap_selection()


func _layout_screen(node: Control) -> void:
	if node == null or size.x <= 0.0 or size.y <= 0.0:
		return
	if node == _landing:
		_layout()
	else:
		node.position = Vector2.ZERO
		node.size = size


func _tile_for_view(view: String) -> BentoTile:
	match _normalize_view(view):
		"board":
			return _board_tile
		"finances":
			return _finances_tile
		"youth_roster", "youth_scouts":
			return _youth_tile
		"summary":
			return _summary_tile
		"jobs":
			return _jobs_tile
	return null


func _focus_return_tile(from_view: String) -> void:
	var tile := _tile_for_view(from_view)
	if tile != null and tile.visible and not tile.disabled \
			and tile.focus_mode != Control.FOCUS_NONE:
		tile.grab_focus()
		return
	focus_initial()


func _show(view: String, payload: Dictionary) -> void:
	if not _open or _busy:
		return
	var target := _normalize_view(view)
	if CareerJobs.is_unemployed(_career) and target in ["board", "finances", "youth_roster", "youth_scouts"]:
		target = "hub"
	if target == "youth_roster":
		_youth_mode = 0
	elif target == "youth_scouts":
		_youth_mode = 1
	var from_view := _current
	var next := _ensure_subview(target)
	var previous := _screen_for(_current)
	if previous != null and not previous.visible:
		previous = null
	var returning_hub := target == "hub" and previous != null and from_view != "hub"
	if previous == next and next != null and next.visible:
		_open_screen(target, next, payload)
		_layout()
		view_changed.emit()
		if target != "hub" or not _shell_focused:
			focus_initial()
		return

	var tr := get_node_or_null("/root/UiTransition") if is_inside_tree() else null
	if tr == null or bool(tr.get("instant")) or previous == null or next == null or not is_inside_tree():
		_busy = true
		view_opening.emit(target)
		for s in _all_screens():
			if s != null and s != next:
				s.visible = false
				s.modulate.a = 1.0
				s.scale = Vector2.ONE
				if s != _landing and s.has_method("close"):
					s.call("close")
		_current = target
		_open_screen(target, next, payload)
		_layout()
		if next != null:
			next.visible = true
			next.modulate.a = 1.0
			next.scale = Vector2.ONE
		_busy = false
		view_changed.emit()
		if target != "hub" or not _shell_focused:
			if returning_hub:
				_focus_return_tile(from_view)
			else:
				focus_initial()
		return

	_busy = true
	if previous == _landing:
		_freeze_landing(true)
	for s in _all_screens():
		if s != null and s != previous and s != next:
			s.visible = false
			s.modulate.a = 1.0
			s.scale = Vector2.ONE
			if s != _landing and s.has_method("close"):
				s.call("close")
	move_child(next, get_child_count() - 1)
	_current = target
	if next == _landing:
		_freeze_landing(false)
	next.modulate.a = 0.0
	next.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	_open_screen(target, next, payload)
	_layout_screen(next)
	next.visible = true
	next.modulate.a = 0.0
	next.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	if target != "hub" or not _shell_focused:
		if returning_hub:
			_focus_return_tile(from_view)
		else:
			focus_initial()
	if next == _landing:
		_snap_landing()
	_run_crossfade(tr, previous, next, target)


func _run_crossfade(tr: Node, previous: Control, next: Control, target: String) -> void:
	_fade_token += 1
	var token := _fade_token
	await tr.crossfade_controls(previous, next, [], [],
		func() -> void: view_opening.emit(target), self)
	if _fade_token != token or not _open or not is_inside_tree():
		return
	if is_instance_valid(previous):
		previous.visible = false
		previous.modulate.a = 1.0
		previous.scale = Vector2.ONE
		if previous == _landing:
			_freeze_landing(false)
		elif previous.has_method("close"):
			previous.call("close")
	if is_instance_valid(next):
		next.modulate.a = 1.0
		next.scale = Vector2.ONE
	_busy = false
	view_changed.emit()


func _open_screen(target: String, node: Control, payload: Dictionary) -> void:
	if target == "hub":
		if _landing_dirty:
			_refresh_landing()
		return
	if node == _placeholder:
		_placeholder.setup(_crumb_label(target), [])
		return
	if node != null and node.has_method("open"):
		node.call("open", _career, _catalog, payload)


func _on_sub_closed() -> void:
	_suppress_next = true
	_show("hub", {})
	call_deferred("_clear_suppress")


func _clear_suppress() -> void:
	_suppress_next = false


func _on_sub_changed() -> void:
	_landing_dirty = true
	if _current == "hub":
		_refresh_landing()
	changed.emit()


func _on_tile_focused() -> void:
	set_deferred("_shell_focused", false)
	if _busy:
		return
	view_changed.emit()


# Landing input (grid navigation + youth tile Z/X / right stick / wheel) ----

func _connect_nav() -> void:
	var nav := _ui_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.confirmed.connect(_on_nav_confirmed)
	nav.cancelled.connect(_on_nav_cancelled)


func _input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree() or _current != "hub" or _shell_focused:
		return
	var owner := get_viewport().gui_get_focus_owner()
	if owner != _youth_tile:
		_rstick_latched = false
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_Z or ke.keycode == KEY_BRACKETLEFT:
				get_viewport().set_input_as_handled()
				toggle_youth_mode(-1)
			elif ke.keycode == KEY_X or ke.keycode == KEY_BRACKETRIGHT:
				get_viewport().set_input_as_handled()
				toggle_youth_mode(1)
	elif event is InputEventJoypadMotion:
		var jm := event as InputEventJoypadMotion
		if jm.axis == JOY_AXIS_RIGHT_X:
			if absf(jm.axis_value) >= 0.55:
				if not _rstick_latched:
					_rstick_latched = true
					get_viewport().set_input_as_handled()
					toggle_youth_mode(1 if jm.axis_value > 0.0 else -1)
			elif absf(jm.axis_value) < 0.25:
				_rstick_latched = false


func _on_youth_tile_gui_input(event: InputEvent) -> void:
	if not _open or _current != "hub":
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed:
			if mb.button_index == MOUSE_BUTTON_WHEEL_UP:
				get_viewport().set_input_as_handled()
				toggle_youth_mode(-1)
			elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				get_viewport().set_input_as_handled()
				toggle_youth_mode(1)


func _focusable_tiles() -> Array[Control]:
	var list: Array[Control] = []
	for tile in [_board_tile, _finances_tile, _youth_tile, _summary_tile, _jobs_tile]:
		if tile != null and tile.visible and not tile.disabled and tile.focus_mode != Control.FOCUS_NONE:
			list.append(tile)
	return list


func _on_nav_moved(direction: Vector2i) -> void:
	if not _open or not is_visible_in_tree() or _current != "hub" or _shell_focused:
		return
	if _suppress_next:
		_suppress_next = false
		return
	var tiles := _focusable_tiles()
	if tiles.is_empty():
		return
	var owner := get_viewport().gui_get_focus_owner() as Control
	if owner == null or not tiles.has(owner):
		focus_initial()
		return
	var rects: Array[Rect2] = []
	for t in tiles:
		rects.append(t.get_global_rect())
	var idx := FocusGrid.neighbour(rects, owner.get_global_rect(), direction,
		UiTokens.SELECTED_PUSH * 2.0)
	if idx >= 0:
		tiles[idx].grab_focus()
		return
	if direction == Vector2i.UP or direction == Vector2i.LEFT or direction == Vector2i.RIGHT:
		edge_requested.emit(direction)


func _on_nav_confirmed() -> void:
	if not _open or not is_visible_in_tree() or _current != "hub" or _shell_focused:
		return
	if _suppress_next:
		_suppress_next = false
		return
	var owner := get_viewport().gui_get_focus_owner()
	if owner is BaseButton and not (owner as BaseButton).disabled:
		(owner as BaseButton).pressed.emit()


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree() or _shell_focused:
		return
	if _suppress_next:
		_suppress_next = false
		return
	if _current != "hub":
		if _screen_for(_current) == _placeholder:
			_on_sub_closed()
		return
	exit_requested.emit()


func _ui_nav() -> Node:
	return get_node_or_null("/root/UiNav")


static func _money(amount: int) -> String:
	return UiText.format_money(amount)


class _YouthModeBar extends Control:
	signal switched(delta: int)

	var _index := 0
	var _count := 2
	var _hint := "Z / X"

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP
		focus_mode = Control.FOCUS_NONE

	func setup(index: int, count: int, hint_text: String) -> void:
		_index = index
		_count = count
		_hint = hint_text
		queue_redraw()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				accept_event()
				switched.emit(-1 if mb.position.x < size.x * 0.35 else 1)

	func _draw() -> void:
		if size.x <= 0.0 or size.y <= 0.0:
			return
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.0, 0.0, 0.0, 0.32), true)
		var font := UiTheme.inter(600)
		draw_string(font, Vector2(8.0, 20.0), "<", HORIZONTAL_ALIGNMENT_LEFT, 16.0, 14, Color.WHITE)
		draw_string(font, Vector2(size.x - 20.0, 20.0), ">", HORIZONTAL_ALIGNMENT_LEFT, 16.0, 14, Color.WHITE)
		var dots_x := 30.0
		for i in range(_count):
			var c := Color.WHITE if i == _index else Color(1.0, 1.0, 1.0, 0.35)
			draw_circle(Vector2(dots_x + float(i) * 14.0, size.y * 0.5), 4.0, c)
		draw_string(font, Vector2(62.0, 20.0), _hint, HORIZONTAL_ALIGNMENT_LEFT, 64.0, 12,
			Color(1.0, 1.0, 1.0, 0.85))
