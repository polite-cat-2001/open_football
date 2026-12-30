class_name CareerPlayerStatsView
extends Control
# Player leaderboards screen (1480 x 626.4) for SEASON > PLAYER STATS.
# Built on CareerPlayerStatsModel: MY COMPETITIONS / MY CLUB / OTHER LEAGUES
# scopes (UNEMPLOYED disables first two), 5 category tabs (GOALS, ASSISTS,
# CLEAN SHEETS with GA & GA/90, DISCIPLINE, APPEARANCES), F filter modal
# (Club + Position), S/Y CareerSortModal, top-100 batched row rendering,
# and Enter -> CareerPlayerActions (read_only in UNEMPLOYED) or
# squad_player_requested for own club players.
# Also exposes render_external_league / render_archive_leaders for OTHER LEAGUES.

signal closed
signal changed
signal world_changed
signal state_changed
signal transfer_route_requested(view: String, payload: Dictionary)
signal squad_player_requested(player_id: String)

const CAT_LABELS: Array[String] = ["GOALS", "ASSISTS", "CLEAN SHEETS", "DISCIPLINE", "APPEARANCES"]
const CAT_KEYS: Array[String] = [
	"career.player_stats.cat.goals",
	"career.player_stats.cat.assists",
	"career.player_stats.cat.clean_sheets",
	"career.player_stats.cat.discipline",
	"career.player_stats.cat.appearances",
]
const CAT_IDS: Array[String] = ["goals", "assists", "clean_sheets", "discipline", "appearances"]
const POS_FILTERS: Array[String] = ["ALL", "GK", "DEF", "MID", "FWD"]
const INITIAL_BATCH := 18
const BATCH_SIZE := 12

const CAT_COLUMNS := {
	"goals": [
		{"key": "rank", "label": "#", "label_key": "table.col.rank", "w": 44.0, "align": "left"},
		{"key": "name", "label": "PLAYER", "label_key": "table.col.player", "w": 0.0, "align": "left"},
		{"key": "role", "label": "POS", "label_key": "table.col.pos", "w": 56.0, "align": "center"},
		{"key": "club_name", "label": "CLUB", "label_key": "table.col.club", "w": 240.0, "align": "left"},
		{"key": "apps", "label": "APPS", "label_key": "table.col.apps", "w": 64.0, "align": "right"},
		{"key": "minutes", "label": "MIN", "label_key": "table.col.min", "w": 74.0, "align": "right"},
		{"key": "goals_per_90", "label": "G/90", "label_key": "table.col.g90", "w": 72.0, "align": "right"},
		{"key": "goals", "label": "G", "label_key": "table.col.g", "w": 64.0, "align": "right"},
	],
	"assists": [
		{"key": "rank", "label": "#", "label_key": "table.col.rank", "w": 44.0, "align": "left"},
		{"key": "name", "label": "PLAYER", "label_key": "table.col.player", "w": 0.0, "align": "left"},
		{"key": "role", "label": "POS", "label_key": "table.col.pos", "w": 56.0, "align": "center"},
		{"key": "club_name", "label": "CLUB", "label_key": "table.col.club", "w": 240.0, "align": "left"},
		{"key": "apps", "label": "APPS", "label_key": "table.col.apps", "w": 64.0, "align": "right"},
		{"key": "minutes", "label": "MIN", "label_key": "table.col.min", "w": 74.0, "align": "right"},
		{"key": "goal_contributions", "label": "G+A", "label_key": "table.col.ga_sum", "w": 72.0, "align": "right"},
		{"key": "assists", "label": "A", "label_key": "table.col.a", "w": 64.0, "align": "right"},
	],
	"clean_sheets": [
		{"key": "rank", "label": "#", "label_key": "table.col.rank", "w": 44.0, "align": "left"},
		{"key": "name", "label": "PLAYER", "label_key": "table.col.player", "w": 0.0, "align": "left"},
		{"key": "role", "label": "POS", "label_key": "table.col.pos", "w": 56.0, "align": "center"},
		{"key": "club_name", "label": "CLUB", "label_key": "table.col.club", "w": 220.0, "align": "left"},
		{"key": "apps", "label": "APPS", "label_key": "table.col.apps", "w": 60.0, "align": "right"},
		{"key": "minutes", "label": "MIN", "label_key": "table.col.min", "w": 70.0, "align": "right"},
		{"key": "goals_conceded", "label": "GA", "label_key": "table.col.ga", "w": 58.0, "align": "right"},
		{"key": "ga_per_90", "label": "GA/90", "label_key": "table.col.ga90", "w": 72.0, "align": "right"},
		{"key": "clean_sheets", "label": "CS", "label_key": "table.col.cs", "w": 60.0, "align": "right"},
	],
	"discipline": [
		{"key": "rank", "label": "#", "label_key": "table.col.rank", "w": 44.0, "align": "left"},
		{"key": "name", "label": "PLAYER", "label_key": "table.col.player", "w": 0.0, "align": "left"},
		{"key": "role", "label": "POS", "label_key": "table.col.pos", "w": 56.0, "align": "center"},
		{"key": "club_name", "label": "CLUB", "label_key": "table.col.club", "w": 240.0, "align": "left"},
		{"key": "apps", "label": "APPS", "label_key": "table.col.apps", "w": 64.0, "align": "right"},
		{"key": "minutes", "label": "MIN", "label_key": "table.col.min", "w": 74.0, "align": "right"},
		{"key": "yellow", "label": "YC", "label_key": "table.col.yc", "w": 64.0, "align": "right"},
		{"key": "red", "label": "RC", "label_key": "table.col.rc", "w": 64.0, "align": "right"},
	],
	"appearances": [
		{"key": "rank", "label": "#", "label_key": "table.col.rank", "w": 44.0, "align": "left"},
		{"key": "name", "label": "PLAYER", "label_key": "table.col.player", "w": 0.0, "align": "left"},
		{"key": "role", "label": "POS", "label_key": "table.col.pos", "w": 56.0, "align": "center"},
		{"key": "club_name", "label": "CLUB", "label_key": "table.col.club", "w": 240.0, "align": "left"},
		{"key": "apps", "label": "APPS", "label_key": "table.col.apps", "w": 68.0, "align": "right"},
		{"key": "starts", "label": "STARTS", "label_key": "table.col.starts", "w": 74.0, "align": "right"},
		{"key": "minutes", "label": "MIN", "label_key": "table.col.min", "w": 78.0, "align": "right"},
	],
}

var _career: Career
var _catalog: TeamCatalog
var _open := false
var _embedded := false
var _embedded_archive := false
var _archive_entry: Dictionary = {}
var _return_view := "player_stats"

var _scope_mode := "my_competitions" # my_competitions | my_club | other_league | archive
var _comp_id := ""
var _world_state: Dictionary = {}
var _cat_idx := 0
var _filter_club_id := ""
var _filter_pos := "ALL"
var _sort_key := ""
var _sort_desc := true

var _competitions: Array = []
var _clubs_in_scope: Array = []
var _rows: Array = []
var _row_nodes: Array[_PlayerRow] = []
var _render_cursor := 0
var _render_token := 0
var _selected_idx := 0
var _modal_just_closed := false
var _notice := ""
var _notice_error := false

# UI nodes
var _top_bar: HBoxContainer
var _scope_strip: HBoxContainer
var _comp_strip: HBoxContainer
var _filter_badge: Button
var _tab_bar: UiTabBar
var _table_bg: Panel
var _header_bar: Control
var _scroll: ScrollContainer
var _rows_box: VBoxContainer
var _empty_label: Label

var _sort_modal: CareerSortModal
var _filter_modal: _FilterModal
var _league_picker: CareerTeamStatsView._LeaguePickerModal
var _actions_modal: CareerPlayerActions
var _load_gen := 0
var _busy_token := -1
var _world_dirty := false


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
	_embedded_archive = false
	_archive_entry = {}
	_return_view = "player_stats"
	_open = true
	visible = true
	_notice = ""
	_notice_error = false
	_filter_club_id = str(payload.get("club_id", ""))
	_filter_pos = str(payload.get("position_group", "ALL"))
	_sort_key = ""
	_sort_desc = true

	var tab_val = payload.get("tab", 0)
	if tab_val is String:
		var idx := CAT_IDS.find(str(tab_val).to_lower())
		_cat_idx = maxi(0, idx)
	else:
		_cat_idx = clampi(int(tab_val), 0, CAT_IDS.size() - 1)
	_tab_bar.select_tab(_cat_idx, false)

	_top_bar.visible = true
	_build_competitions()

	var unemployed := CareerJobs.is_unemployed(_career)
	var req_scope := str(payload.get("scope", ""))
	if unemployed:
		_scope_mode = "other_league"
		var lid := str(payload.get("competition_id", ""))
		if lid.is_empty():
			lid = str(_career.data.get("last_league_id", ""))
		if lid.is_empty():
			lid = "GB1"
		_select_other_league(lid)
	else:
		if req_scope in ["my_competitions", "my_club", "other_league"]:
			_scope_mode = req_scope
		else:
			_scope_mode = "my_competitions"
		if _scope_mode == "other_league":
			var lid := str(payload.get("competition_id", ""))
			if lid.is_empty():
				lid = CareerSeasonView.last_other_league_id if not CareerSeasonView.last_other_league_id.is_empty() else "GB1"
			_select_other_league(lid)
		else:
			_comp_id = str(payload.get("competition_id", _career.league_id))
			if _comp_id.is_empty():
				_comp_id = _career.league_id
			_world_state = {}
			_rebuild_top_strips()
			_rebuild_data()
	_layout()
	call_deferred("focus_initial")


func render_external_league(career: Career, catalog: TeamCatalog,
		world_league_state: Dictionary, league_id: String,
		return_view := "other_leagues") -> void:
	_career = career
	_catalog = catalog
	_embedded = true
	_embedded_archive = false
	_archive_entry = {}
	_return_view = return_view
	_open = true
	visible = true
	_scope_mode = "other_league"
	_comp_id = league_id
	_world_state = world_league_state
	_filter_club_id = ""
	_filter_pos = "ALL"
	_sort_key = ""
	_sort_desc = true
	_top_bar.visible = false
	_tab_bar.select_tab(_cat_idx, false)
	_rebuild_data()
	_layout()


func render_archive_leaders(career: Career, catalog: TeamCatalog,
		archive_entry: Dictionary, league_id: String) -> void:
	_career = career
	_catalog = catalog
	_embedded = true
	_embedded_archive = true
	_archive_entry = archive_entry
	_return_view = "other_leagues"
	_open = true
	visible = true
	_scope_mode = "archive"
	_comp_id = league_id
	_world_state = {}
	_filter_club_id = ""
	_filter_pos = "ALL"
	_sort_key = ""
	_sort_desc = true
	_top_bar.visible = false
	_tab_bar.select_tab(_cat_idx, false)
	_rebuild_data()
	_layout()


func close() -> void:
	_render_token += 1
	_load_gen += 1
	_busy_end()
	_open = false
	visible = false
	if _sort_modal != null and _sort_modal.is_open():
		_sort_modal.dismiss()
	if _filter_modal != null and _filter_modal.is_open():
		_filter_modal.close()
	if _league_picker != null and _league_picker.is_open():
		_league_picker.close()
	if _actions_modal != null and _actions_modal.is_open():
		_actions_modal.close()
	if _world_dirty:
		_world_dirty = false
		world_changed.emit()


func _exit_tree() -> void:
	_load_gen += 1
	_busy_end()


func refresh() -> void:
	if not _open or _career == null:
		return
	_rebuild_data()


func _apply_locale() -> void:
	if _tab_bar != null:
		_tab_bar.set_labels(_cat_labels())
	if _open:
		_rebuild_top_strips()
		_rebuild_headers()
		for r in _row_nodes:
			r.queue_redraw()
		if _empty_label != null and _empty_label.visible:
			_empty_label.text = UiText.t("career.player_stats.empty")
		_layout()
	if _filter_modal != null:
		_filter_modal._apply_locale()
	if _league_picker != null:
		_league_picker._apply_locale()
	if _actions_modal != null and _actions_modal.has_method("_apply_locale"):
		_actions_modal.call("_apply_locale")


func _cat_labels() -> Array[String]:
	var out: Array[String] = []
	for k in CAT_KEYS:
		out.append(UiText.t(k))
	return out


static func _col_label(col: Dictionary) -> String:
	var lk := str(col.get("label_key", ""))
	return UiText.t(lk) if not lk.is_empty() else str(col.get("label", ""))


func focus_initial() -> void:
	if not _open or not is_inside_tree():
		return
	if not _row_nodes.is_empty():
		_selected_idx = clampi(_selected_idx, 0, _row_nodes.size() - 1)
		_row_nodes[_selected_idx].grab_focus()


func hints() -> Array:
	var nav := _safe_nav()
	var gp: bool = nav != null and bool(nav.call("using_gamepad"))
	var out: Array = [
		{"keys": ["LB", "RB"] if gp else ["Q", "E"], "label": UiText.t("career.player_stats.hint.category")},
	]
	if not _embedded_archive:
		out.append({"keys": ["A"] if gp else ["ENTER"], "label": UiText.t("career.player_stats.hint.player")})
	out.append({"keys": ["F"], "label": UiText.t("career.hint.filter")})
	out.append({"keys": ["Y"] if gp else ["S"], "label": UiText.t("career.hint.sort")})
	if not _embedded:
		out.append({"keys": ["B"] if gp else ["ESC"], "label": UiText.t("career.hint.back")})
	return out


func status() -> String:
	return _notice


func status_error() -> bool:
	return _notice_error


# Test / inspection helpers --------------------------------------------------

func active_category() -> String:
	return CAT_IDS[_cat_idx]


func set_category(index: int) -> void:
	_cat_idx = clampi(index, 0, CAT_IDS.size() - 1)
	_sort_key = ""
	_sort_desc = true
	_tab_bar.select_tab(_cat_idx, false)
	_rebuild_data()
	state_changed.emit()


func active_scope() -> String:
	return _scope_mode


func set_scope(mode: String, league_id := "") -> void:
	if _embedded:
		return
	if CareerJobs.is_unemployed(_career) and mode != "other_league":
		return
	_scope_mode = mode
	_filter_club_id = ""
	if mode == "other_league":
		var lid := league_id
		if lid.is_empty():
			lid = CareerSeasonView.last_other_league_id if not CareerSeasonView.last_other_league_id.is_empty() else "GB1"
		_select_other_league(lid)
		return
	if not league_id.is_empty():
		_comp_id = league_id
	elif _comp_id.is_empty():
		_comp_id = _career.league_id
	_world_state = {}
	_rebuild_top_strips()
	_rebuild_data()
	state_changed.emit()


func apply_filter(club_id: String, pos_group: String) -> void:
	_filter_club_id = club_id
	_filter_pos = pos_group.to_upper() if not pos_group.is_empty() else "ALL"
	_update_filter_badge()
	_rebuild_data()
	state_changed.emit()


func apply_sort(field: String, direction: String) -> void:
	_sort_key = field
	_sort_desc = (direction == "desc")
	_rebuild_data()
	state_changed.emit()


func rows() -> Array:
	return _rows


func open_filter_modal() -> void:
	if _filter_modal == null or _filter_modal.is_open():
		return
	_filter_modal.open(_clubs_in_scope, _filter_club_id, _filter_pos)


func filter_modal() -> Control:
	return _filter_modal


func open_sort_modal() -> void:
	if _sort_modal == null or _sort_modal.is_open():
		return
	var cols: Array = CAT_COLUMNS.get(active_category(), [])
	var fields: Array = []
	for c in cols:
		var key := str((c as Dictionary).get("key", ""))
		if key == "rank":
			continue
		fields.append({"value": key, "label": _col_label(c as Dictionary)})
	_sort_modal.open(_sort_key, "desc" if _sort_desc else "asc", fields, UiText.t("career.player_stats.sort_title"))


func sort_modal() -> CareerSortModal:
	return _sort_modal


func actions_modal() -> CareerPlayerActions:
	return _actions_modal


func activate_row(index: int) -> void:
	if index < 0 or index >= _rows.size():
		return
	_on_row_activated(_rows[index])


# Build ----------------------------------------------------------------------

func _build() -> void:
	_top_bar = HBoxContainer.new()
	_top_bar.name = "TopBar"
	_top_bar.add_theme_constant_override(&"separation", 12)
	add_child(_top_bar)

	_scope_strip = HBoxContainer.new()
	_scope_strip.add_theme_constant_override(&"separation", 6)
	_top_bar.add_child(_scope_strip)

	_comp_strip = HBoxContainer.new()
	_comp_strip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_comp_strip.add_theme_constant_override(&"separation", 6)
	_top_bar.add_child(_comp_strip)

	_filter_badge = _chip_btn(UiText.t("career.player_stats.filter_btn"), func() -> void: open_filter_modal(), false)
	_top_bar.add_child(_filter_badge)

	_tab_bar = UiTabBar.new()
	_tab_bar.name = "CatTabBar"
	_tab_bar.solid_style = true
	_tab_bar.external_focus = true
	_tab_bar.setup(_cat_labels())
	_tab_bar.tab_selected.connect(func(idx: int) -> void: set_category(idx))
	add_child(_tab_bar)

	_table_bg = Panel.new()
	_table_bg.name = "TableBg"
	var tbox := StyleBoxFlat.new()
	tbox.bg_color = Color(UiTokens.TILE, 1.0)
	_table_bg.add_theme_stylebox_override(&"panel", tbox)
	add_child(_table_bg)

	_header_bar = Control.new()
	_table_bg.add_child(_header_bar)

	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_table_bg.add_child(_scroll)
	_rows_box = VBoxContainer.new()
	_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_box.add_theme_constant_override(&"separation", 2)
	_scroll.add_child(_rows_box)

	_empty_label = _label(16, UiTheme.inter(600), UiTokens.INK_2)
	_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty_label.visible = false
	_table_bg.add_child(_empty_label)

	_sort_modal = CareerSortModal.new()
	_sort_modal.name = "PlayerSortModal"
	_sort_modal.applied.connect(func(field: String, dir: String) -> void: apply_sort(field, dir))
	_sort_modal.closed.connect(func() -> void:
		_arm_modal_guard()
		call_deferred("focus_initial"))
	add_child(_sort_modal)

	_filter_modal = _FilterModal.new()
	_filter_modal.name = "PlayerFilterModal"
	_filter_modal.applied.connect(func(cid: String, pos: String) -> void: apply_filter(cid, pos))
	_filter_modal.closed.connect(func() -> void:
		_arm_modal_guard()
		call_deferred("focus_initial"))
	add_child(_filter_modal)

	_league_picker = CareerTeamStatsView._LeaguePickerModal.new()
	_league_picker.name = "PlayerStatsLeaguePicker"
	_league_picker.league_picked.connect(func(lid: String) -> void:
		_select_other_league(lid)
		call_deferred("focus_initial"))
	_league_picker.closed.connect(func() -> void:
		_arm_modal_guard()
		call_deferred("focus_initial"))
	add_child(_league_picker)

	_actions_modal = CareerPlayerActions.new()
	_actions_modal.name = "PlayerStatsActions"
	_actions_modal.scout_requested.connect(_on_actions_scout)
	_actions_modal.navigate.connect(_on_actions_navigate)
	_actions_modal.changed.connect(func() -> void:
		changed.emit()
		state_changed.emit())
	_actions_modal.closed.connect(func() -> void:
		_arm_modal_guard()
		call_deferred("focus_initial"))
	add_child(_actions_modal)


func _arm_modal_guard() -> void:
	_modal_just_closed = true
	call_deferred("_clear_modal_guard")


func _clear_modal_guard() -> void:
	_modal_just_closed = false


func _layout() -> void:
	if _table_bg == null or size.x <= 0.0 or size.y <= 0.0:
		return
	var y := 0.0
	if not _embedded:
		_top_bar.position = Vector2(0.0, 0.0)
		_top_bar.size = Vector2(size.x, 36.0)
		y = 42.0
	_tab_bar.position = Vector2(0.0, y)
	_tab_bar.fit_width()
	y += UiTokens.TAB_H + 8.0

	_table_bg.position = Vector2(0.0, y)
	_table_bg.size = Vector2(size.x, maxf(120.0, size.y - y))
	_header_bar.position = Vector2(12.0, 8.0)
	_header_bar.size = Vector2(size.x - 24.0, 32.0)
	_scroll.position = Vector2(12.0, 44.0)
	_scroll.size = Vector2(size.x - 24.0, _table_bg.size.y - 52.0)
	_rows_box.custom_minimum_size = Vector2(_scroll.size.x - 8.0, 0.0)
	_empty_label.position = Vector2(20.0, 48.0)
	_empty_label.size = Vector2(size.x - 40.0, _table_bg.size.y - 68.0)
	_layout_headers()


# Scope strips & data --------------------------------------------------------

func _build_competitions() -> void:
	_competitions.clear()
	if _career == null or CareerJobs.is_unemployed(_career):
		return
	var seen := {}
	if not _career.league_id.is_empty():
		var lg := _catalog.league_by_id(_career.league_id) if _catalog != null else {}
		_competitions.append({"id": _career.league_id, "label": TournamentNames.label(_career.league_id, str(lg.get("name", _career.league_id)))})
		seen[_career.league_id] = true
	for entry in _career.data.get("competitions", []):
		if not (entry is Dictionary):
			continue
		var cid := str((entry as Dictionary).get("id", ""))
		if cid.is_empty() or seen.has(cid):
			continue
		var entrants = (entry as Dictionary).get("entrants", [])
		if entrants is Array and not (entrants as Array).has(_career.club_id):
			continue
		_competitions.append({"id": cid, "label": TournamentNames.label(cid, str((entry as Dictionary).get("label", cid)))})
		seen[cid] = true
	_competitions.append({"id": "ALL", "label": "ALL"})


func _rebuild_top_strips() -> void:
	for c in _scope_strip.get_children():
		c.queue_free()
	for c in _comp_strip.get_children():
		c.queue_free()
	if _embedded:
		return
	var unemployed := _career != null and CareerJobs.is_unemployed(_career)

	var b_mc := _chip_btn(UiText.t("career.player_stats.scope.my_competitions"), func() -> void: set_scope("my_competitions"),
		_scope_mode == "my_competitions", unemployed)
	var b_club := _chip_btn(UiText.t("career.player_stats.scope.my_club"), func() -> void: set_scope("my_club"),
		_scope_mode == "my_club", unemployed)
	var b_other := _chip_btn(UiText.t("career.player_stats.scope.other_leagues"), func() -> void: set_scope("other_league"),
		_scope_mode == "other_league", false)
	_scope_strip.add_child(b_mc)
	_scope_strip.add_child(b_club)
	_scope_strip.add_child(b_other)

	if _scope_mode == "my_competitions":
		for comp in _competitions:
			var cid := str((comp as Dictionary).get("id", ""))
			var clbl := UiText.upper(UiText.t("common.all")) if cid == "ALL" \
				else UiText.upper(str((comp as Dictionary).get("label", cid)))
			_comp_strip.add_child(_chip_btn(clbl,
				func() -> void:
					_comp_id = cid
					_filter_club_id = ""
					_rebuild_top_strips()
					_rebuild_data()
					state_changed.emit(), cid == _comp_id))
	elif _scope_mode == "other_league":
		var lg := _catalog.league_by_id(_comp_id) if _catalog != null else {}
		var lbl := UiText.t("career.player_stats.league_chip", {
			"league": UiText.ltr_isolate(UiText.upper(str(lg.get("name", _comp_id)))),
		})
		_comp_strip.add_child(_chip_btn(lbl, func() -> void: _league_picker.open(_catalog), true))
	_update_filter_badge()


func _update_filter_badge() -> void:
	if _filter_badge == null:
		return
	var active := not _filter_club_id.is_empty() or _filter_pos != "ALL"
	_filter_badge.text = UiText.t("career.player_stats.filtered_btn" if active else "career.player_stats.filter_btn")


func _select_other_league(league_id: String) -> void:
	if _career == null or _catalog == null or league_id.is_empty():
		return
	_load_gen += 1
	var gen := _load_gen
	var needs_sim := CareerWorldLeagues.needs_simulation(_career, league_id, _career.date, true)
	var used_busy := false
	var state: Dictionary
	if needs_sim and DisplayServer.get_name() != "headless" and is_inside_tree():
		_busy_begin()
		used_busy = true
		var cancel_cb := func() -> bool:
			return not _open or _load_gen != gen
		state = await CareerWorldLeagues.ensure_up_to_async(
			get_tree(), _career, _catalog, league_id, _career.date, true, 5.0, cancel_cb)
		if not _open or _load_gen != gen:
			_busy_end()
			return
	else:
		state = CareerWorldLeagues.ensure_up_to(_career, _catalog, league_id, _career.date, true)
	_scope_mode = "other_league"
	_comp_id = league_id
	_world_state = state
	_filter_club_id = ""
	CareerSeasonView.last_other_league_id = league_id
	_rebuild_top_strips()
	_rebuild_data()
	if needs_sim and not state.is_empty():
		if DisplayServer.get_name() == "headless":
			changed.emit()
		else:
			_world_dirty = true
	state_changed.emit()
	if used_busy:
		if is_inside_tree():
			await get_tree().process_frame
		if _load_gen == gen:
			_busy_end()


func _busy_begin() -> void:
	_busy_end()
	var busy := get_node_or_null("/root/UiBusy") if is_inside_tree() else null
	if busy != null:
		_busy_token = int(busy.call("begin"))


func _busy_end() -> void:
	if _busy_token < 0:
		return
	var tok := _busy_token
	_busy_token = -1
	var busy := get_node_or_null("/root/UiBusy") if is_inside_tree() else null
	if busy != null:
		busy.call("end", tok)


func _rebuild_data() -> void:
	if _catalog == null:
		return
	var scope := {
		"mode": _scope_mode,
		"competition_id": _comp_id,
		"world_league_state": _world_state,
		"archive_entry": _archive_entry,
		"category": active_category(),
		"club_id": _filter_club_id,
		"position_group": _filter_pos,
		"sort_key": _sort_key,
		"sort_desc": _sort_desc,
		"limit": 100,
	}
	var built := CareerPlayerStatsModel.build(_career, _catalog, scope)
	_rows = built.get("rows", []) if built.get("rows") is Array else []
	_clubs_in_scope = built.get("clubs", []) if built.get("clubs") is Array else []
	_rebuild_headers()
	_render_rows_batched()


func _rebuild_headers() -> void:
	for c in _header_bar.get_children():
		_header_bar.remove_child(c)
		c.queue_free()
	var cols: Array = CAT_COLUMNS.get(active_category(), [])
	for col in cols:
		var key := str((col as Dictionary).get("key", ""))
		var lbl := _col_label(col as Dictionary)
		var arrow := ""
		if key == _sort_key:
			arrow = " ▼" if _sort_desc else " ▲"
		var b := Button.new()
		b.flat = true
		b.focus_mode = Control.FOCUS_NONE
		b.text = lbl + arrow
		b.add_theme_font_override(&"font", UiTheme.inter(700))
		b.add_theme_font_size_override(&"font_size", 12)
		b.add_theme_color_override(&"font_color", UiTokens.INK if key == _sort_key else UiTokens.INK_2)
		for st in [&"normal", &"hover", &"pressed", &"focus"]:
			b.add_theme_stylebox_override(st, StyleBoxEmpty.new())
		if key != "rank":
			b.pressed.connect(func() -> void:
				if _sort_key == key:
					_sort_desc = not _sort_desc
				else:
					_sort_key = key
					_sort_desc = not (key in ["name", "club_name", "role"])
				_rebuild_data())
		_header_bar.add_child(b)
	_layout_headers()


func _layout_headers() -> void:
	if _header_bar == null or _header_bar.size.x <= 0.0:
		return
	var cols: Array = CAT_COLUMNS.get(active_category(), [])
	var fixed := 0.0
	for c in cols:
		fixed += float((c as Dictionary).get("w", 0.0))
	var flex_w := maxf(140.0, _header_bar.size.x - fixed)
	var x := 0.0
	var children := _header_bar.get_children()
	for i in range(mini(cols.size(), children.size())):
		var cw := float((cols[i] as Dictionary).get("w", 0.0))
		if cw <= 0.0:
			cw = flex_w
		var btn := children[i] as Button
		btn.position = Vector2(x, 0.0)
		btn.size = Vector2(cw, 30.0)
		var al := str((cols[i] as Dictionary).get("align", "left"))
		btn.alignment = HORIZONTAL_ALIGNMENT_RIGHT if al == "right" \
			else (HORIZONTAL_ALIGNMENT_CENTER if al == "center" else HORIZONTAL_ALIGNMENT_LEFT)
		x += cw


func _render_rows_batched() -> void:
	_render_token += 1
	var tok := _render_token
	for r in _row_nodes:
		r.queue_free()
	_row_nodes.clear()
	_render_cursor = 0
	_scroll.scroll_vertical = 0

	if _rows.is_empty():
		_empty_label.text = UiText.t("career.player_stats.empty")
		_empty_label.visible = true
		return
	_empty_label.visible = false

	var cols: Array = CAT_COLUMNS.get(active_category(), [])
	if _is_instant() or not is_inside_tree():
		for i in range(_rows.size()):
			_append_row(i, _rows[i], cols)
		return
	var first_end := mini(_rows.size(), INITIAL_BATCH)
	for i in range(first_end):
		_append_row(i, _rows[i], cols)
	_render_cursor = first_end
	if _render_cursor < _rows.size():
		get_tree().process_frame.connect(_render_next_batch.bind(tok, cols), CONNECT_ONE_SHOT)


func _render_next_batch(tok: int, cols: Array) -> void:
	if tok != _render_token or not is_inside_tree() or not _open:
		return
	if modulate.a < 0.99:
		get_tree().process_frame.connect(_render_next_batch.bind(tok, cols), CONNECT_ONE_SHOT)
		return
	var end := mini(_rows.size(), _render_cursor + BATCH_SIZE)
	for i in range(_render_cursor, end):
		_append_row(i, _rows[i], cols)
	_render_cursor = end
	if _render_cursor < _rows.size():
		get_tree().process_frame.connect(_render_next_batch.bind(tok, cols), CONNECT_ONE_SHOT)


func _append_row(idx: int, data: Dictionary, cols: Array) -> void:
	var row := _PlayerRow.new()
	row.setup(data, cols)
	row.focus_entered.connect(func() -> void: _selected_idx = idx)
	row.pressed.connect(func() -> void: _on_row_activated(data))
	_rows_box.add_child(row)
	_row_nodes.append(row)


# Player activation & CareerPlayerActions ------------------------------------

func _on_row_activated(row: Dictionary) -> void:
	if _embedded_archive or _career == null or _catalog == null:
		return
	var pid := str(row.get("player_id", ""))
	if pid.is_empty():
		return
	if bool(row.get("own", false)) and not CareerJobs.is_unemployed(_career):
		squad_player_requested.emit(pid)
		return
	var player_raw := CareerPlayers.by_id(_career, _catalog, pid, true)
	if player_raw.is_empty():
		return
	var item := CareerSearch._item(_catalog, _career,
		CareerSearch._row_from_player(player_raw), {})
	var ro := CareerJobs.is_unemployed(_career)
	_actions_modal.setup(_career, _catalog, item, {
		"date": _career.date,
		"eyebrow": UiText.t("career.player_stats.eyebrow_profile" if ro else "career.player_stats.eyebrow_actions"),
		"read_only": ro,
	})
	_actions_modal.open()


func _on_actions_scout(scout_id: String) -> void:
	if _career == null or _catalog == null or _actions_modal == null:
		return
	var pid := _actions_modal.player_id()
	var res := CareerScouting.assign(_career, _catalog, scout_id, pid)
	if not bool(res.get("ok", false)):
		var err := UiText.resolve_record(res, "error")
		_notice = err if not err.is_empty() else UiText.t("career.player_stats.err_assign_scout")
		_notice_error = true
	else:
		_notice = ""
		_notice_error = false
		changed.emit()
	state_changed.emit()


func _on_actions_navigate(view: String, payload: Dictionary) -> void:
	if _actions_modal != null and _actions_modal.is_open():
		_actions_modal.close()
	var out := payload.duplicate(true)
	out["return_route"] = {
		"tab": "season",
		"view": _return_view,
		"payload": {
			"tab": active_category(),
			"scope": _scope_mode,
			"competition_id": _comp_id,
			"club_id": _filter_club_id,
			"position_group": _filter_pos,
		},
	}
	transfer_route_requested.emit(view, out)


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
	return _modal_just_closed or nm \
		or (_sort_modal != null and _sort_modal.is_open()) \
		or (_filter_modal != null and _filter_modal.is_open()) \
		or (_league_picker != null and _league_picker.is_open()) \
		or (_actions_modal != null and _actions_modal.is_open())


func _on_nav_moved(dir: Vector2i) -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	if _embedded and not _is_focused_inside():
		return
	if dir == Vector2i.LEFT or dir == Vector2i.RIGHT:
		set_category(posmod(_cat_idx + dir.x, CAT_IDS.size()))
		call_deferred("focus_initial")
		return
	if (dir == Vector2i.UP or dir == Vector2i.DOWN) and not _row_nodes.is_empty():
		_selected_idx = clampi(_selected_idx + dir.y, 0, _row_nodes.size() - 1)
		_row_nodes[_selected_idx].grab_focus()


func _on_nav_confirmed() -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	if _embedded and not _is_focused_inside():
		return
	if _selected_idx >= 0 and _selected_idx < _rows.size():
		_on_row_activated(_rows[_selected_idx])


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	if _embedded:
		return
	closed.emit()


func _on_nav_tab_prev() -> void:
	if _embedded or not _open or not is_visible_in_tree() or _modal_busy():
		return
	set_category(posmod(_cat_idx - 1, CAT_IDS.size()))


func _on_nav_tab_next() -> void:
	if _embedded or not _open or not is_visible_in_tree() or _modal_busy():
		return
	set_category(posmod(_cat_idx + 1, CAT_IDS.size()))


func _input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	if _embedded and not _is_focused_inside():
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if not _embedded and (ke.keycode == KEY_Q or ke.physical_keycode == KEY_Q):
				get_viewport().set_input_as_handled()
				set_category(posmod(_cat_idx - 1, CAT_IDS.size()))
			elif not _embedded and (ke.keycode == KEY_E or ke.physical_keycode == KEY_E):
				get_viewport().set_input_as_handled()
				set_category(posmod(_cat_idx + 1, CAT_IDS.size()))
			elif ke.keycode == KEY_F or ke.physical_keycode == KEY_F:
				get_viewport().set_input_as_handled()
				open_filter_modal()
			elif ke.keycode == KEY_S or ke.physical_keycode == KEY_S:
				get_viewport().set_input_as_handled()
				open_sort_modal()
	elif event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		if jb.pressed and jb.button_index == JOY_BUTTON_Y:
			get_viewport().set_input_as_handled()
			open_sort_modal()


func _is_focused_inside() -> bool:
	var owner := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	return owner != null and (owner == self or is_ancestor_of(owner))


func _safe_nav() -> Node:
	if not is_inside_tree():
		return null
	return get_node_or_null("/root/UiNav")


func _is_instant() -> bool:
	if not is_inside_tree():
		return true
	var tr := get_node_or_null("/root/UiTransition")
	return tr != null and bool(tr.get("instant"))


func _chip_btn(txt: String, cb: Callable, active := false, is_disabled := false) -> Button:
	var b := Button.new()
	b.text = txt
	b.disabled = is_disabled
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_override(&"font", UiTheme.inter(700))
	b.add_theme_font_size_override(&"font_size", 12)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(UiTokens.TILE, 0.45) if is_disabled \
		else (UiTokens.FOCUS_FILL if active else Color(UiTokens.TILE, 0.92))
	sb.content_margin_left = 10
	sb.content_margin_right = 10
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	for st in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
		b.add_theme_stylebox_override(st, sb)
	b.add_theme_color_override(&"font_color", Color(UiTokens.INK_2, 0.45) if is_disabled \
		else (UiTokens.FOCUS_MARK if active else UiTokens.INK))
	b.add_theme_color_override(&"font_disabled_color", Color(UiTokens.INK_2, 0.45))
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


# Inner classes --------------------------------------------------------------

class _PlayerRow extends Button:
	var _data: Dictionary = {}
	var _cols: Array = []
	var _crest: TextureRect

	func _ready() -> void:
		flat = true
		text = ""
		custom_minimum_size = Vector2(0.0, 36.0)
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		for st in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
			add_theme_stylebox_override(st, StyleBoxEmpty.new())
		_crest = TextureRect.new()
		_crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_crest.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		add_child(_crest)
		_apply_crest()
		focus_entered.connect(queue_redraw)
		focus_exited.connect(queue_redraw)
		mouse_entered.connect(grab_focus)
		resized.connect(_layout_crest)
		_layout_crest()

	func setup(data: Dictionary, cols: Array) -> void:
		_data = data
		_cols = cols
		_apply_crest()
		queue_redraw()

	func _apply_crest() -> void:
		if _crest == null:
			return
		var lp := str(_data.get("club_logo", ""))
		_crest.texture = UiAssets.usable_texture(UiAssets.load_texture_mipmapped(lp.trim_prefix("/"))) \
			if not lp.is_empty() else null
		_layout_crest()

	func _layout_crest() -> void:
		if _crest == null:
			return
		_crest.position = Vector2(46.0, (size.y - 20.0) * 0.5)
		_crest.size = Vector2(20.0, 20.0)

	func _draw() -> void:
		if size.x <= 0.0 or size.y <= 0.0 or _cols.is_empty():
			return
		var focused := has_focus()
		var own := bool(_data.get("own", false))
		var bg := UiTokens.FOCUS_FILL if focused else (UiTokens.TABLE_ROW_OWN if own else Color("f6f7fa"))
		draw_rect(Rect2(Vector2.ZERO, size), bg, true)
		if own:
			draw_rect(Rect2(0.0, 0.0, 3.0, size.y), UiTokens.FOCUS_MARK if focused else UiTokens.RAIL, true)
		draw_line(Vector2(0.0, size.y - 1.0), Vector2(size.x, size.y - 1.0), Color(UiTokens.INK, 0.07), 1.0)

		var fixed := 0.0
		for c in _cols:
			fixed += float((c as Dictionary).get("w", 0.0))
		var flex_w := maxf(140.0, size.x - fixed)
		var ink := UiTokens.FOCUS_INK if focused else UiTokens.INK
		var ink2 := UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2
		var f600 := UiTheme.inter(600)
		var f700 := UiTheme.inter(700)
		var ty := size.y * 0.5 + 5.0
		var x := 0.0
		for i in range(_cols.size()):
			var cd: Dictionary = _cols[i]
			var key := str(cd.get("key", ""))
			var cw := float(cd.get("w", 0.0))
			if cw <= 0.0:
				cw = flex_w
			var al := str(cd.get("align", "left"))
			var ha := HORIZONTAL_ALIGNMENT_RIGHT if al == "right" \
				else (HORIZONTAL_ALIGNMENT_CENTER if al == "center" else HORIZONTAL_ALIGNMENT_LEFT)
			if key == "name":
				draw_string(f600, Vector2(x + 28.0, ty), str(_data.get("name", "")),
					HORIZONTAL_ALIGNMENT_LEFT, cw - 34.0, 14, ink)
			else:
				var txt := _format_cell(key)
				var is_primary := i == _cols.size() - 1
				var col := UiTokens.FOCUS_MARK if (focused and is_primary) else (ink if is_primary else ink2)
				draw_string(f700 if is_primary else f600, Vector2(x + 4.0, ty), txt, ha, cw - 8.0, 14, col)
			x += cw

	func _format_cell(key: String) -> String:
		if key == "goals_per_90":
			return str(_data.get("goals_per_90_text", "—"))
		if key == "ga_per_90":
			return str(_data.get("ga_per_90_text", "—"))
		if key == "role":
			var r := str(_data.get("role", ""))
			return UiText.pos(r) if not r.is_empty() else "—"
		var v = _data.get(key)
		return "—" if v == null else str(v)


class _FilterModal extends UiModalShell:
	signal applied(club_id: String, pos_group: String)
	signal closed

	const CARD_W := 520.0
	const CARD_H := 320.0

	var _scrim: ColorRect
	var _card: Panel
	var _title: Label
	var _club_btn: Button
	var _pos_btn: Button
	var _apply_btn: Button
	var _reset_btn: Button
	var _clubs: Array = [] # [{club_id, club_name}]
	var _club_idx := 0
	var _pos_idx := 0
	var _focus_row := 0
	var _open := false

	func _ready() -> void:
		visible = false
		z_index = 125
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		_build()
		_connect_nav()
		resized.connect(_layout)

	func open(clubs: Array, current_club_id: String, current_pos: String) -> void:
		_clubs = [{"club_id": "", "club_name": UiText.t("career.player_stats.filter.all_clubs")}]
		for c in clubs:
			_clubs.append(c)
		_club_idx = 0
		for i in range(_clubs.size()):
			if str((_clubs[i] as Dictionary).get("club_id", "")) == current_club_id:
				_club_idx = i
				break
		_pos_idx = maxi(0, POS_FILTERS.find(current_pos.to_upper()))
		_focus_row = 0
		UiModalShell.host_overlay(self)
		_open = true
		visible = true
		mouse_filter = Control.MOUSE_FILTER_STOP
		var nav := _safe_nav()
		if nav != null:
			nav.call("push_modal", self)
		_refresh_labels()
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

	func _apply_locale() -> void:
		if _title != null:
			_title.text = UiText.t("career.player_stats.filter.title")
		if _open:
			if not _clubs.is_empty() and str((_clubs[0] as Dictionary).get("club_id", "")).is_empty():
				(_clubs[0] as Dictionary)["club_name"] = UiText.t("career.player_stats.filter.all_clubs")
			_refresh_labels()

	func _build() -> void:
		_scrim = ColorRect.new()
		_scrim.color = UiModalShell.SHELL_SCRIM
		_scrim.mouse_filter = Control.MOUSE_FILTER_STOP
		add_child(_scrim)
		_card = Panel.new()
		var box := StyleBoxFlat.new()
		box.bg_color = Color(UiTokens.TILE, 1.0)
		_card.add_theme_stylebox_override(&"panel", box)
		add_child(_card)

		_title = Label.new()
		_title.text = UiText.t("career.player_stats.filter.title")
		_title.add_theme_font_override(&"font", UiTheme.barlow(700))
		_title.add_theme_font_size_override(&"font_size", 26)
		_title.add_theme_color_override(&"font_color", UiTokens.INK)
		_card.add_child(_title)

		_club_btn = _row_btn(func() -> void:
			_club_idx = posmod(_club_idx + 1, _clubs.size())
			_refresh_labels())
		_pos_btn = _row_btn(func() -> void:
			_pos_idx = posmod(_pos_idx + 1, POS_FILTERS.size())
			_refresh_labels())
		_apply_btn = _row_btn(func() -> void:
			var cid := str((_clubs[_club_idx] as Dictionary).get("club_id", ""))
			var pos := POS_FILTERS[_pos_idx]
			close()
			applied.emit(cid, pos))
		_reset_btn = _row_btn(func() -> void:
			_club_idx = 0
			_pos_idx = 0
			close()
			applied.emit("", "ALL"))
		for b in [_club_btn, _pos_btn, _apply_btn, _reset_btn]:
			_card.add_child(b)

	func _row_btn(cb: Callable) -> Button:
		var b := Button.new()
		b.focus_mode = Control.FOCUS_NONE
		b.add_theme_font_override(&"font", UiTheme.inter(700))
		b.add_theme_font_size_override(&"font_size", 15)
		b.pressed.connect(cb)
		return b

	func _refresh_labels() -> void:
		var club_entry: Dictionary = _clubs[_club_idx] as Dictionary
		var cname := UiText.t("career.player_stats.filter.all_clubs") if str(club_entry.get("club_id", "")).is_empty() \
			else str(club_entry.get("club_name", ""))
		var pos_code := POS_FILTERS[_pos_idx]
		var pos_lbl := UiText.upper(UiText.t("common.all")) if pos_code == "ALL" \
			else UiText.t("career.player_stats.pos_group." + pos_code.to_lower())
		_club_btn.text = UiText.t("career.player_stats.filter.club_row", {"club": UiText.ltr_isolate(cname)})
		_pos_btn.text = UiText.t("career.player_stats.filter.pos_row", {"pos": pos_lbl})
		_apply_btn.text = UiText.t("career.player_stats.filter.apply")
		_reset_btn.text = UiText.t("career.player_stats.filter.reset")
		var btns := [_club_btn, _pos_btn, _apply_btn, _reset_btn]
		for i in range(btns.size()):
			var b: Button = btns[i]
			var focused := i == _focus_row
			var sb := StyleBoxFlat.new()
			sb.bg_color = UiTokens.FOCUS_FILL if focused else Color(UiTokens.INK, 0.08)
			for st in [&"normal", &"hover", &"pressed", &"focus"]:
				b.add_theme_stylebox_override(st, sb)
			b.add_theme_color_override(&"font_color", UiTokens.FOCUS_MARK if focused else UiTokens.INK)

	func _layout() -> void:
		if _card == null or size.x <= 0.0 or size.y <= 0.0:
			return
		_scrim.position = Vector2.ZERO
		_scrim.size = size
		var cw := minf(CARD_W, size.x - 40.0)
		var ch := minf(CARD_H, size.y - 40.0)
		_card.position = Vector2((size.x - cw) * 0.5, (size.y - ch) * 0.5)
		_card.size = Vector2(cw, ch)
		_title.position = Vector2(24.0, 20.0)
		_title.size = Vector2(cw - 48.0, 34.0)
		var btns := [_club_btn, _pos_btn, _apply_btn, _reset_btn]
		for i in range(btns.size()):
			var b: Button = btns[i]
			b.position = Vector2(24.0, 72.0 + float(i) * 54.0)
			b.size = Vector2(cw - 48.0, 44.0)

	func _connect_nav() -> void:
		var nav := _safe_nav()
		if nav == null:
			return
		nav.moved.connect(func(dir: Vector2i) -> void:
			if not _open or nav.call("modal_owner") != self:
				return
			if dir == Vector2i.UP or dir == Vector2i.DOWN:
				_focus_row = clampi(_focus_row + dir.y, 0, 3)
				_refresh_labels()
			elif dir == Vector2i.LEFT or dir == Vector2i.RIGHT:
				if _focus_row == 0:
					_club_idx = posmod(_club_idx + dir.x, _clubs.size())
					_refresh_labels()
				elif _focus_row == 1:
					_pos_idx = posmod(_pos_idx + dir.x, POS_FILTERS.size())
					_refresh_labels())
		nav.confirmed.connect(func() -> void:
			if not _open or nav.call("modal_owner") != self:
				return
			var btns := [_club_btn, _pos_btn, _apply_btn, _reset_btn]
			(btns[_focus_row] as Button).pressed.emit())
		nav.cancelled.connect(func() -> void:
			if not _open or nav.call("modal_owner") != self:
				return
			close())

	func _safe_nav() -> Node:
		if not is_inside_tree():
			return null
		return get_node_or_null("/root/UiNav")
