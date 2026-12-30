class_name CareerFixturesView
extends Control
# Fixtures & results screen (1480 x 626.4) for SEASON > FIXTURES.
# Supports BY ROUND and MY CLUB modes, competition chips, canonical round
# headers (regular, multi-stage, knockout), CareerMatchReportModal on Enter,
# and T/Y -> tournament_requested(comp_id).
# Also exposes render_external_league(...) for reuse inside CareerOtherLeaguesView.

signal closed
signal changed
signal state_changed
signal tournament_requested(competition_id: String)

const MODE_TABS: Array[String] = ["BY ROUND", "MY CLUB"]
const MODE_TAB_KEYS: Array[String] = ["career.fixtures.mode.by_round", "career.fixtures.mode.my_club"]
const STATUS_FILTERS: Array[String] = ["ALL", "PLAYED", "UPCOMING"]
const STATUS_FILTER_KEYS: Array[String] = [
	"common.all", "career.fixtures.filter.played", "career.fixtures.filter.upcoming",
]
const COL_WIN := Color("1f7a44")
const COL_DRAW := Color("b07a12")
const COL_LOSS := Color("b23a48")

var _career: Career
var _catalog: TeamCatalog
var _open := false
var _embedded := false
var _mode := 0 # 0 = BY ROUND, 1 = MY CLUB
var _status_filter := 0 # 0 = ALL, 1 = PLAYED, 2 = UPCOMING
var _comp_id := ""
var _competitions: Array = [] # [{id, label, kind}]
var _rounds: Array = [] # [{key, label, fixtures}]
var _round_idx := 0
var _focus_idx := 0
var _modal_just_closed := false

# External/embedded data source (used by CareerOtherLeaguesView)
var _ext_schedule: Array = []
var _ext_results: Dictionary = {}
var _ext_events: Dictionary = {}
var _ext_league_id := ""
var _ext_archived_note := ""

# UI nodes
var _tab_bar: UiTabBar
var _comp_strip: HBoxContainer
var _filter_strip: HBoxContainer
var _round_bar: Panel
var _prev_round_btn: Button
var _next_round_btn: Button
var _round_title: Label
var _list_bg: Panel
var _scroll: ScrollContainer
var _rows_box: VBoxContainer
var _empty_label: Label
var _row_nodes: Array[_FixtureRow] = []
var _report_modal: CareerMatchReportModal


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	_build()
	_connect_nav()
	resized.connect(_layout)
	call_deferred("_layout")


func open(career: Career, catalog: TeamCatalog, payload: Dictionary = {}) -> void:
	_career = career
	_catalog = catalog
	_embedded = false
	_ext_schedule = []
	_ext_results = {}
	_ext_events = {}
	_ext_league_id = ""
	_ext_archived_note = ""
	_open = true
	visible = true
	_mode = 1 if str(payload.get("mode", "")) == "my_club" else 0
	_status_filter = 0
	_tab_bar.visible = true
	_tab_bar.select_tab(_mode, false)
	_comp_strip.visible = true
	_build_competitions()
	_comp_id = str(payload.get("competition_id", ""))
	if _comp_id.is_empty() and not _competitions.is_empty():
		_comp_id = str((_competitions[0] as Dictionary).get("id", ""))
	_rebuild_comp_chips()
	_rebuild_filter_chips()
	_rebuild_list(true)
	_layout()
	call_deferred("focus_initial")


func render_external_league(career: Career, catalog: TeamCatalog,
		schedule: Array, results: Dictionary, match_events: Dictionary,
		league_id: String, archived_note := "") -> void:
	_career = career
	_catalog = catalog
	_embedded = true
	_open = true
	visible = true
	_mode = 0
	_ext_schedule = schedule
	_ext_results = results
	_ext_events = match_events
	_ext_league_id = league_id
	_ext_archived_note = archived_note
	_comp_id = league_id
	_tab_bar.visible = false
	_comp_strip.visible = false
	_filter_strip.visible = false
	_rebuild_list(true)
	_layout()


func close() -> void:
	_open = false
	visible = false
	if _report_modal != null and _report_modal.is_open():
		_report_modal.close()


func refresh() -> void:
	if not _open or _career == null:
		return
	if _embedded:
		_rebuild_list(false)
		return
	_build_competitions()
	_rebuild_comp_chips()
	_rebuild_list(false)


func _apply_locale() -> void:
	if _tab_bar != null:
		_tab_bar.set_labels(_mode_tab_labels())
	if _prev_round_btn != null:
		_prev_round_btn.text = UiText.t("career.fixtures.prev_round")
	if _next_round_btn != null:
		_next_round_btn.text = UiText.t("career.fixtures.next_round")
	if _open:
		var saved_round := _round_idx
		var saved_focus := _focus_idx
		_rebuild_comp_chips()
		_rebuild_filter_chips()
		_rebuild_list(false)
		_round_idx = clampi(saved_round, 0, maxi(0, _rounds.size() - 1))
		_focus_idx = clampi(saved_focus, 0, maxi(0, _row_nodes.size() - 1))
		_populate_rows()
		_layout()
	if _report_modal != null and _report_modal.has_method("_apply_locale"):
		_report_modal.call("_apply_locale")


func _mode_tab_labels() -> Array[String]:
	var out: Array[String] = []
	for k in MODE_TAB_KEYS:
		out.append(UiText.t(k))
	return out


func focus_initial() -> void:
	if not _open or not is_inside_tree():
		return
	if not _row_nodes.is_empty():
		_focus_idx = clampi(_focus_idx, 0, _row_nodes.size() - 1)
		_row_nodes[_focus_idx].grab_focus()


func hints() -> Array:
	var nav := _safe_nav()
	var gp: bool = nav != null and bool(nav.call("using_gamepad"))
	var out: Array = []
	if not _embedded:
		out.append({"keys": ["LB", "RB"] if gp else ["Q", "E"], "label": UiText.t("career.fixtures.hint.mode")})
	if _mode == 0:
		out.append({"keys": ["←", "→"], "label": UiText.t("career.fixtures.hint.round")})
	out.append({"keys": ["A"] if gp else ["ENTER"], "label": UiText.t("career.fixtures.hint.report")})
	if not _embedded and not _comp_id.is_empty() and _comp_id != "ALL":
		out.append({"keys": ["Y"] if gp else ["T"], "label": UiText.t("career.fixtures.hint.standings")})
	if not _embedded:
		out.append({"keys": ["B"] if gp else ["ESC"], "label": UiText.t("career.hint.back")})
	return out


func status() -> String:
	return ""


func status_error() -> bool:
	return false


# Inspection / test helpers --------------------------------------------------

func active_mode() -> String:
	return "by_round" if _mode == 0 else "my_club"


func set_mode(index: int) -> void:
	if _embedded:
		return
	_mode = clampi(index, 0, 1)
	_tab_bar.select_tab(_mode, false)
	if _mode == 0 and _comp_id == "ALL" and not _competitions.is_empty():
		_comp_id = str((_competitions[0] as Dictionary).get("id", ""))
	_rebuild_comp_chips()
	_rebuild_filter_chips()
	_rebuild_list(true)
	_layout()
	state_changed.emit()


func active_competition() -> String:
	return _comp_id


func select_competition_chip(comp_id: String) -> void:
	_comp_id = comp_id
	_rebuild_comp_chips()
	_rebuild_list(true)
	state_changed.emit()


func current_round_label() -> String:
	return _round_title.text if _round_title != null else ""


func round_count() -> int:
	return _rounds.size()


func step_round(delta: int) -> void:
	if _mode != 0 or _rounds.is_empty() or delta == 0:
		return
	var nxt := clampi(_round_idx + delta, 0, _rounds.size() - 1)
	if nxt == _round_idx:
		return
	_round_idx = nxt
	_focus_idx = 0
	_populate_rows()
	state_changed.emit()


func row_count() -> int:
	return _row_nodes.size()


func open_report_at(index: int) -> bool:
	if index < 0 or index >= _row_nodes.size():
		return false
	return _activate_row(_row_nodes[index])


func report_modal() -> CareerMatchReportModal:
	return _report_modal


func archived_note_text() -> String:
	return _empty_label.text if (_empty_label != null and _empty_label.visible) else ""


static func format_round_header(fixtures: Array, comp_id: String, is_cup: bool) -> String:
	if fixtures.is_empty():
		return ""
	var first: Dictionary = fixtures[0]
	var round_no := int(first.get("round", 0))
	var stage := str(first.get("stage", ""))
	var stage_round := int(first.get("stage_round", 0))
	var stage_label := str(first.get("stage_label", ""))

	if is_cup or stage in ["knockout", "playoff", "final", "semi_final", "quarter_final", "round_of_16", "round_of_32"]:
		if not stage_label.is_empty():
			return UiText.upper(stage_label)
		if stage == "final":
			return UiText.upper(UiText.t("career.intro.round.final"))
		if stage == "semi_final" or stage == "semi_finals":
			return UiText.upper(UiText.t("career.intro.round.semi_finals"))
		if stage == "quarter_final" or stage == "quarter_finals":
			return UiText.upper(UiText.t("career.intro.round.quarter_finals"))
		if stage == "round_of_16":
			return UiText.upper(UiText.t("career.intro.round.round_of_16"))
		if stage == "round_of_32":
			return UiText.upper(UiText.t("career.intro.round.round_of_32"))
		# Infer knockout stage name from match count in round for domestic cups
		if is_cup:
			var n := fixtures.size()
			if n == 1:
				return UiText.upper(UiText.t("career.intro.round.final"))
			if n == 2:
				return UiText.upper(UiText.t("career.intro.round.semi_finals"))
			if n == 4:
				return UiText.upper(UiText.t("career.intro.round.quarter_finals"))
			if n == 8:
				return UiText.upper(UiText.t("career.intro.round.round_of_16"))
			if n == 16:
				return UiText.upper(UiText.t("career.intro.round.round_of_32"))
			return UiText.t("career.match.round_num", {"round": round_no})

	if not stage.is_empty() and stage != "regular" and stage != "league":
		var pretty := stage_label if not stage_label.is_empty() \
			else stage.replace("_", " ")
		if stage_round > 0:
			return UiText.t("career.fixtures.stage_round", {
				"stage": UiText.upper(pretty),
				"round": stage_round,
			})
		if round_no > 0:
			return UiText.t("career.fixtures.stage_round", {
				"stage": UiText.upper(pretty),
				"round": round_no,
			})
		return UiText.upper(pretty)

	if round_no > 0:
		return UiText.t("career.match.round_num", {"round": round_no})
	return UiText.upper(comp_id)


# Build ----------------------------------------------------------------------

func _build() -> void:
	_tab_bar = UiTabBar.new()
	_tab_bar.name = "ModeTabBar"
	_tab_bar.solid_style = true
	_tab_bar.external_focus = true
	_tab_bar.setup(_mode_tab_labels())
	_tab_bar.tab_selected.connect(func(idx: int) -> void: set_mode(idx))
	add_child(_tab_bar)

	_comp_strip = HBoxContainer.new()
	_comp_strip.name = "CompStrip"
	_comp_strip.add_theme_constant_override(&"separation", 8)
	add_child(_comp_strip)

	_filter_strip = HBoxContainer.new()
	_filter_strip.name = "FilterStrip"
	_filter_strip.add_theme_constant_override(&"separation", 6)
	add_child(_filter_strip)

	_round_bar = Panel.new()
	_round_bar.name = "RoundBar"
	var rbox := StyleBoxFlat.new()
	rbox.bg_color = UiTokens.FOCUS_FILL
	_round_bar.add_theme_stylebox_override(&"panel", rbox)
	add_child(_round_bar)

	_prev_round_btn = _round_nav_btn(UiText.t("career.fixtures.prev_round"), func() -> void: step_round(-1))
	_next_round_btn = _round_nav_btn(UiText.t("career.fixtures.next_round"), func() -> void: step_round(1))
	_round_title = _label(20, UiTheme.barlow(700), UiTokens.FOCUS_MARK)
	_round_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_round_bar.add_child(_prev_round_btn)
	_round_bar.add_child(_round_title)
	_round_bar.add_child(_next_round_btn)

	_list_bg = Panel.new()
	_list_bg.name = "ListBg"
	var lbox := StyleBoxFlat.new()
	lbox.bg_color = Color(UiTokens.TILE, 1.0)
	_list_bg.add_theme_stylebox_override(&"panel", lbox)
	add_child(_list_bg)

	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_list_bg.add_child(_scroll)
	_rows_box = VBoxContainer.new()
	_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_box.add_theme_constant_override(&"separation", 4)
	_scroll.add_child(_rows_box)

	_empty_label = _label(16, UiTheme.inter(600), UiTokens.INK_2)
	_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty_label.visible = false
	_list_bg.add_child(_empty_label)

	_report_modal = CareerMatchReportModal.new()
	_report_modal.name = "FixturesReportModal"
	_report_modal.closed.connect(func() -> void:
		_modal_just_closed = true
		call_deferred("_clear_modal_guard")
		state_changed.emit()
		call_deferred("focus_initial"))
	add_child(_report_modal)


func arm_modal_guard() -> void:
	_modal_just_closed = true
	call_deferred("_clear_modal_guard")


func _clear_modal_guard() -> void:
	_modal_just_closed = false


func _layout() -> void:
	if _list_bg == null or size.x <= 0.0 or size.y <= 0.0:
		return
	var y := 0.0
	if not _embedded:
		_tab_bar.position = Vector2.ZERO
		_tab_bar.fit_width()
		_comp_strip.position = Vector2(_tab_bar.size.x + 16.0, 6.0)
		_comp_strip.size = Vector2(maxf(200.0, size.x - _tab_bar.size.x - 280.0), 38.0)
		_filter_strip.visible = _mode == 1
		_filter_strip.position = Vector2(size.x - 256.0, 6.0)
		_filter_strip.size = Vector2(256.0, 38.0)
		y = UiTokens.TAB_H + 8.0

	var show_round := _mode == 0 and _ext_archived_note.is_empty()
	_round_bar.visible = show_round
	if show_round:
		_round_bar.position = Vector2(0.0, y)
		_round_bar.size = Vector2(size.x, 44.0)
		_prev_round_btn.position = Vector2(12.0, 7.0)
		_prev_round_btn.size = Vector2(86.0, 30.0)
		_next_round_btn.position = Vector2(size.x - 98.0, 7.0)
		_next_round_btn.size = Vector2(86.0, 30.0)
		_round_title.position = Vector2(106.0, 4.0)
		_round_title.size = Vector2(size.x - 212.0, 36.0)
		y += 50.0

	_list_bg.position = Vector2(0.0, y)
	_list_bg.size = Vector2(size.x, maxf(80.0, size.y - y))
	_scroll.position = Vector2(12.0, 10.0)
	_scroll.size = Vector2(_list_bg.size.x - 24.0, _list_bg.size.y - 20.0)
	_rows_box.custom_minimum_size = Vector2(_scroll.size.x - 8.0, 0.0)
	_empty_label.position = Vector2(20.0, 20.0)
	_empty_label.size = Vector2(_list_bg.size.x - 40.0, _list_bg.size.y - 40.0)


# Data loading ---------------------------------------------------------------

func _build_competitions() -> void:
	_competitions.clear()
	if _career == null:
		return
	var seen := {}
	if not _career.league_id.is_empty():
		var lg := _catalog.league_by_id(_career.league_id) if _catalog != null else {}
		_competitions.append({
			"id": _career.league_id,
			"label": str(lg.get("name", _career.league_id)),
			"kind": "league",
		})
		seen[_career.league_id] = true
	for entry in _career.data.get("competitions", []):
		if not (entry is Dictionary):
			continue
		var cid := str((entry as Dictionary).get("id", ""))
		if cid.is_empty() or seen.has(cid):
			continue
		if not (_career.club_id.is_empty()):
			var entrants = (entry as Dictionary).get("entrants", [])
			if entrants is Array and not (entrants as Array).has(_career.club_id):
				continue
		_competitions.append({
			"id": cid,
			"label": TournamentNames.label(cid, str((entry as Dictionary).get("label", cid))),
			"kind": str((entry as Dictionary).get("kind", "cup")),
		})
		seen[cid] = true
	# Any additional competition IDs present in schedule (continental etc.)
	for f in _career.schedule:
		if not (f is Dictionary):
			continue
		var cid := str(f.get("competition", _career.league_id))
		if cid.is_empty() or seen.has(cid):
			continue
		var lg := _catalog.league_by_id(cid) if _catalog != null else {}
		var conf := str(f.get("confederation", ""))
		_competitions.append({
			"id": cid,
			"label": TournamentNames.label(cid, str(lg.get("name", cid)), conf),
			"kind": "continental",
		})
		seen[cid] = true


func _rebuild_comp_chips() -> void:
	for c in _comp_strip.get_children():
		c.queue_free()
	if _embedded:
		return
	var items: Array = []
	if _mode == 1:
		items.append({"id": "ALL", "label": UiText.t("career.fixtures.all_competitions")})
	for comp in _competitions:
		items.append(comp)
	for it in items:
		var cid := str((it as Dictionary).get("id", ""))
		var lbl := UiText.upper(str((it as Dictionary).get("label", cid)))
		var active := cid == _comp_id
		var btn := _chip_btn(lbl, func() -> void: select_competition_chip(cid), active)
		_comp_strip.add_child(btn)


func _rebuild_filter_chips() -> void:
	for c in _filter_strip.get_children():
		c.queue_free()
	if _embedded or _mode != 1:
		return
	for i in range(STATUS_FILTER_KEYS.size()):
		var idx := i
		var btn := _chip_btn(UiText.upper(UiText.t(STATUS_FILTER_KEYS[i])), func() -> void:
			_status_filter = idx
			_rebuild_filter_chips()
			_rebuild_list(false)
			state_changed.emit(), i == _status_filter)
		_filter_strip.add_child(btn)


func _active_schedule() -> Array:
	return _ext_schedule if _embedded else (_career.schedule if _career != null else [])


func _active_results() -> Dictionary:
	return _ext_results if _embedded else (_career.results if _career != null else {})


func _active_events() -> Dictionary:
	if _embedded:
		return _ext_events
	if _career != null and _career.data.get("match_events") is Dictionary:
		return _career.data["match_events"]
	return {}


func _rebuild_list(pick_default_round: bool) -> void:
	_rounds.clear()
	if not _ext_archived_note.is_empty():
		_clear_rows()
		_empty_label.text = _ext_archived_note
		_empty_label.visible = true
		return

	if _mode == 0:
		var sched := _active_schedule()
		var results := _active_results()
		var default_cid := _ext_league_id if _embedded else (_career.league_id if _career != null else "")
		var groups := {}
		var order: Array[String] = []
		var is_cup := false
		for comp in _competitions:
			if str((comp as Dictionary).get("id", "")) == _comp_id:
				is_cup = str((comp as Dictionary).get("kind", "")) in ["cup", "super_cup"]
				break
		for f in sched:
			if not (f is Dictionary):
				continue
			var cid := str(f.get("competition", default_cid))
			if not _embedded and cid != _comp_id:
				continue
			var stage := str(f.get("stage", ""))
			var rnd := int(f.get("round", 0))
			var sr := int(f.get("stage_round", 0))
			var key := "%s|%04d|%04d" % [stage, rnd, sr]
			if not groups.has(key):
				groups[key] = []
				order.append(key)
			(groups[key] as Array).append(f)
		for key in order:
			var list: Array = groups[key]
			list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var da := str(a.get("date", ""))
				var db := str(b.get("date", ""))
				return da < db if da != db else str(a.get("id", "")) < str(b.get("id", "")))
			_rounds.append({
				"key": key,
				"label": format_round_header(list, _comp_id, is_cup),
				"fixtures": list,
				"first_date": str((list[0] as Dictionary).get("date", "")),
			})
		_rounds.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return str(a["first_date"]) < str(b["first_date"]))
		if pick_default_round and not _rounds.is_empty():
			var last_played := -1
			var first_upcoming := -1
			for idx in range(_rounds.size()):
				var has_played := false
				var has_unplayed := false
				for f in (_rounds[idx] as Dictionary)["fixtures"]:
					if results.has(str((f as Dictionary).get("id", ""))):
						has_played = true
					else:
						has_unplayed = true
				if has_played:
					last_played = idx
				if has_unplayed and first_upcoming < 0:
					first_upcoming = idx
			_round_idx = last_played if last_played >= 0 else maxi(0, first_upcoming)
		_round_idx = clampi(_round_idx, 0, maxi(0, _rounds.size() - 1))
	_focus_idx = 0
	_populate_rows()


func _clear_rows() -> void:
	for r in _row_nodes:
		r.queue_free()
	_row_nodes.clear()


func _populate_rows() -> void:
	_clear_rows()
	var results := _active_results()
	var fixtures: Array = []
	if _mode == 0:
		if _rounds.is_empty():
			_round_title.text = UiText.t("career.fixtures.no_fixtures_title")
			_empty_label.text = UiText.t("career.fixtures.empty_comp")
			_empty_label.visible = true
			return
		var grp: Dictionary = _rounds[_round_idx]
		_round_title.text = "%s   (%d / %d)" % [str(grp["label"]), _round_idx + 1, _rounds.size()]
		fixtures = grp["fixtures"]
	else:
		if _career == null:
			return
		var own_id := _career.club_id
		for f in _career.schedule:
			if not (f is Dictionary):
				continue
			if str(f.get("home", "")) != own_id and str(f.get("away", "")) != own_id:
				continue
			var cid := str(f.get("competition", _career.league_id))
			if _comp_id != "ALL" and cid != _comp_id:
				continue
			var played := results.has(str(f.get("id", "")))
			if _status_filter == 1 and not played:
				continue
			if _status_filter == 2 and played:
				continue
			fixtures.append(f)
		fixtures.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return str(a.get("date", "")) < str(b.get("date", "")))

	if fixtures.is_empty():
		_empty_label.text = UiText.t("career.fixtures.empty_filter")
		_empty_label.visible = true
		return
	_empty_label.visible = false

	var own_club := "" if (_embedded or _career == null or CareerJobs.is_unemployed(_career)) else _career.club_id
	for f in fixtures:
		var fid := str((f as Dictionary).get("id", ""))
		var score: Dictionary = results.get(fid, {}) if results.get(fid) is Dictionary else {}
		var row := _FixtureRow.new()
		var idx := _row_nodes.size()
		row.setup(_catalog, f, score, own_club, _mode == 1)
		row.focus_entered.connect(func() -> void: _focus_idx = idx)
		row.pressed.connect(func() -> void: _activate_row(row))
		_rows_box.add_child(row)
		_row_nodes.append(row)
	_scroll.scroll_vertical = 0


func _activate_row(row: _FixtureRow) -> bool:
	if row == null or row.score.is_empty():
		return false
	var fid := str(row.fixture.get("id", ""))
	var evs: Dictionary = _active_events().get(fid, {}) if _active_events().get(fid) is Dictionary else {}
	_report_modal.open(_career, _catalog, row.fixture, row.score, evs)
	state_changed.emit()
	return true


# Input ----------------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _safe_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.confirmed.connect(_on_nav_confirmed)
	nav.cancelled.connect(_on_nav_cancelled)
	nav.tab_previous.connect(_on_nav_tab_prev)
	nav.tab_next.connect(_on_nav_tab_next)


func _modal_busy() -> bool:
	var nav := _safe_nav()
	var nm := nav != null and (bool(nav.call("is_modal")) or bool(nav.call("event_was_modal")))
	return _modal_just_closed or nm or (_report_modal != null and _report_modal.is_open())


func _on_nav_moved(dir: Vector2i) -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	if _embedded and not _is_focused_inside():
		return
	if dir == Vector2i.LEFT and _mode == 0:
		step_round(-1)
		focus_initial()
		return
	if dir == Vector2i.RIGHT and _mode == 0:
		step_round(1)
		focus_initial()
		return
	if (dir == Vector2i.UP or dir == Vector2i.DOWN) and not _row_nodes.is_empty():
		_focus_idx = clampi(_focus_idx + dir.y, 0, _row_nodes.size() - 1)
		_row_nodes[_focus_idx].grab_focus()


func _on_nav_confirmed() -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	if _embedded and not _is_focused_inside():
		return
	if _focus_idx >= 0 and _focus_idx < _row_nodes.size():
		_activate_row(_row_nodes[_focus_idx])


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	if _embedded:
		return
	closed.emit()


func _on_nav_tab_prev() -> void:
	if _embedded or not _open or not is_visible_in_tree() or _modal_busy():
		return
	set_mode(posmod(_mode - 1, MODE_TABS.size()))


func _on_nav_tab_next() -> void:
	if _embedded or not _open or not is_visible_in_tree() or _modal_busy():
		return
	set_mode(posmod(_mode + 1, MODE_TABS.size()))


func _input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	if _embedded:
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_Q or ke.physical_keycode == KEY_Q:
				get_viewport().set_input_as_handled()
				set_mode(posmod(_mode - 1, MODE_TABS.size()))
			elif ke.keycode == KEY_E or ke.physical_keycode == KEY_E:
				get_viewport().set_input_as_handled()
				set_mode(posmod(_mode + 1, MODE_TABS.size()))
			elif ke.keycode == KEY_T or ke.physical_keycode == KEY_T:
				if not _comp_id.is_empty() and _comp_id != "ALL":
					get_viewport().set_input_as_handled()
					tournament_requested.emit(_comp_id)
	elif event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		if jb.pressed and jb.button_index == JOY_BUTTON_Y:
			if not _comp_id.is_empty() and _comp_id != "ALL":
				get_viewport().set_input_as_handled()
				tournament_requested.emit(_comp_id)


func _is_focused_inside() -> bool:
	var owner := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	return owner != null and (owner == self or is_ancestor_of(owner))


func _safe_nav() -> Node:
	if not is_inside_tree():
		return null
	return get_node_or_null("/root/UiNav")


func _chip_btn(txt: String, cb: Callable, active := false) -> Button:
	var b := Button.new()
	b.text = txt
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_override(&"font", UiTheme.inter(700))
	b.add_theme_font_size_override(&"font_size", 12)
	var sb := StyleBoxFlat.new()
	sb.bg_color = UiTokens.FOCUS_FILL if active else Color(UiTokens.TILE, 0.92)
	sb.content_margin_left = 12
	sb.content_margin_right = 12
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	for st in [&"normal", &"hover", &"pressed", &"focus"]:
		b.add_theme_stylebox_override(st, sb)
	b.add_theme_color_override(&"font_color", UiTokens.FOCUS_MARK if active else UiTokens.INK)
	b.pressed.connect(cb)
	return b


func _round_nav_btn(txt: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = txt
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_override(&"font", UiTheme.inter(700))
	b.add_theme_font_size_override(&"font_size", 12)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1.0, 1.0, 1.0, 0.14)
	sb.content_margin_left = 10
	sb.content_margin_right = 10
	for st in [&"normal", &"hover", &"pressed", &"focus"]:
		b.add_theme_stylebox_override(st, sb)
	b.add_theme_color_override(&"font_color", UiTokens.FOCUS_INK)
	b.pressed.connect(cb)
	return b


func _label(px: int, font: Font, col: Color) -> Label:
	var l := Label.new()
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_override(&"font", font)
	l.add_theme_font_size_override(&"font_size", px)
	l.add_theme_color_override(&"font_color", col)
	return l


class _FixtureRow extends Button:
	var fixture: Dictionary = {}
	var score: Dictionary = {}
	var _own := false
	var _wdl := ""
	var _date_txt := ""
	var _home_name := ""
	var _away_name := ""
	var _score_txt := "VS"
	var _home_logo_path := ""
	var _away_logo_path := ""
	var _home_logo: TextureRect
	var _away_logo: TextureRect

	func _ready() -> void:
		flat = true
		text = ""
		custom_minimum_size = Vector2(0.0, 44.0)
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		for st in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
			add_theme_stylebox_override(st, StyleBoxEmpty.new())
		_home_logo = _tex()
		_away_logo = _tex()
		add_child(_home_logo)
		add_child(_away_logo)
		_home_logo.texture = _logo(_home_logo_path)
		_away_logo.texture = _logo(_away_logo_path)
		focus_entered.connect(queue_redraw)
		focus_exited.connect(queue_redraw)
		mouse_entered.connect(grab_focus)
		resized.connect(_layout_logos)
		_layout_logos()

	func setup(catalog: TeamCatalog, f: Dictionary, sc: Dictionary,
			own_club_id: String, show_wdl: bool) -> void:
		fixture = f
		score = sc
		var h_id := str(f.get("home", ""))
		var a_id := str(f.get("away", ""))
		_own = not own_club_id.is_empty() and (h_id == own_club_id or a_id == own_club_id)
		_date_txt = CareerHubModel.short_date(str(f.get("date", "")))
		var hc := catalog.career_club(int(h_id)) if catalog != null and h_id.is_valid_int() else {}
		var ac := catalog.career_club(int(a_id)) if catalog != null and a_id.is_valid_int() else {}
		_home_name = str(hc.get("name", h_id))
		_away_name = str(ac.get("name", a_id))
		_home_logo_path = str(hc.get("career_logo", hc.get("logo", "")))
		_away_logo_path = str(ac.get("career_logo", ac.get("logo", "")))
		if _home_logo != null:
			_home_logo.texture = _logo(_home_logo_path)
		if _away_logo != null:
			_away_logo.texture = _logo(_away_logo_path)
		if sc.is_empty():
			_score_txt = UiText.t("common.vs")
			_wdl = ""
		else:
			var hg := int(sc.get("home", 0))
			var ag := int(sc.get("away", 0))
			var suffix := ""
			if sc.get("pens") is Dictionary:
				suffix = " " + UiText.t("career.fixtures.pens_short")
			elif sc.get("et") is Dictionary:
				suffix = " " + UiText.t("career.fixtures.aet_short")
			_score_txt = "%d – %d%s" % [hg, ag, suffix]
			if show_wdl and _own:
				var is_h := h_id == own_club_id
				var og := hg if is_h else ag
				var tg := ag if is_h else hg
				_wdl = "W" if og > tg else ("D" if og == tg else "L")
		queue_redraw()

	func _layout_logos() -> void:
		if _home_logo == null or size.x <= 0.0:
			return
		var mid := size.x * 0.5 + 32.0
		_home_logo.position = Vector2(mid - 86.0, (size.y - 24.0) * 0.5)
		_home_logo.size = Vector2(24.0, 24.0)
		_away_logo.position = Vector2(mid + 62.0, (size.y - 24.0) * 0.5)
		_away_logo.size = Vector2(24.0, 24.0)

	func _draw() -> void:
		if size.x <= 0.0 or size.y <= 0.0:
			return
		var focused := has_focus()
		var bg := UiTokens.FOCUS_FILL if focused else (UiTokens.TABLE_ROW_OWN if _own else Color("f6f7fa"))
		draw_rect(Rect2(Vector2.ZERO, size), bg, true)
		if _own:
			draw_rect(Rect2(0.0, 0.0, 4.0, size.y), UiTokens.FOCUS_MARK if focused else UiTokens.RAIL, true)
		draw_line(Vector2(0.0, size.y - 1.0), Vector2(size.x, size.y - 1.0), Color(UiTokens.INK, 0.08), 1.0)

		var ink := UiTokens.FOCUS_INK if focused else UiTokens.INK
		var ink2 := UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2
		var f600 := UiTheme.inter(600)
		var f700 := UiTheme.inter(700)
		var mid := size.x * 0.5 + 32.0
		var ty := size.y * 0.5 + 5.0

		draw_string(f600, Vector2(14.0, ty), _date_txt, HORIZONTAL_ALIGNMENT_LEFT, 80.0, 13, ink2)
		var name_w := maxf(80.0, mid - 96.0 - 98.0)
		draw_string(f600, Vector2(96.0, ty), _home_name, HORIZONTAL_ALIGNMENT_RIGHT, name_w, 15, ink)
		draw_string(f700, Vector2(mid - 56.0, ty), _score_txt, HORIZONTAL_ALIGNMENT_CENTER, 112.0, 16,
			UiTokens.FOCUS_MARK if focused else (UiTokens.INK if not score.is_empty() else ink2))
		draw_string(f600, Vector2(mid + 94.0, ty), _away_name, HORIZONTAL_ALIGNMENT_LEFT,
			maxf(80.0, size.x - (mid + 94.0) - 56.0), 15, ink)

		if not _wdl.is_empty():
			var pcol := COL_WIN if _wdl == "W" else (COL_DRAW if _wdl == "D" else COL_LOSS)
			var wdl_lbl := UiText.t("table.col.w" if _wdl == "W" else ("table.col.d" if _wdl == "D" else "table.col.l"))
			var pr := Rect2(size.x - 42.0, (size.y - 22.0) * 0.5, 28.0, 22.0)
			draw_rect(pr, pcol, true)
			draw_string(f700, Vector2(pr.position.x, pr.position.y + 15.0), wdl_lbl,
				HORIZONTAL_ALIGNMENT_CENTER, pr.size.x, 12, Color.WHITE)

	func _tex() -> TextureRect:
		var t := TextureRect.new()
		t.mouse_filter = Control.MOUSE_FILTER_IGNORE
		t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		t.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		t.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		return t

	func _logo(path: String) -> Texture2D:
		if path.is_empty():
			return null
		return UiAssets.usable_texture(UiAssets.load_texture_mipmapped(path.trim_prefix("/")))
