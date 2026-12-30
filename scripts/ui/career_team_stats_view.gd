class_name CareerTeamStatsView
extends Control
# Team analytics screen (1480 x 626.4) for SEASON > TEAM STATS.
# Built on CareerTeamStatsModel: top competition chips + OTHER LEAGUE picker
# (Country -> League via CareerWorldLeagues.ensure_up_to), 3 UiTabBar tabs
# (FORM & STANDING, ATTACK & DEFENCE, DISCIPLINE & SQUAD), S/Y -> CareerSortModal
# + clickable column headers, and 360px right club summary card.

signal closed
signal changed
signal world_changed
signal state_changed

const TABS: Array[String] = ["FORM & STANDING", "ATTACK & DEFENCE", "DISCIPLINE & SQUAD"]
const TAB_KEYS: Array[String] = [
	"career.team_stats.tab.form_standing",
	"career.team_stats.tab.attack_defence",
	"career.team_stats.tab.discipline_squad",
]
const RIGHT_W := 360.0
const PANEL_GAP := 10.0

const COL_WIN := Color("1f7a44")
const COL_DRAW := Color("b07a12")
const COL_LOSS := Color("b23a48")

const TAB_COLUMNS := [
	[
		{"key": "position", "label": "#", "label_key": "table.col.rank", "w": 42.0, "align": "left"},
		{"key": "club_name", "label": "CLUB", "label_key": "table.col.club", "w": 0.0, "align": "left"},
		{"key": "played", "label": "P", "label_key": "table.col.p", "w": 52.0, "align": "right"},
		{"key": "won", "label": "W", "label_key": "table.col.w", "w": 52.0, "align": "right"},
		{"key": "drawn", "label": "D", "label_key": "table.col.d", "w": 52.0, "align": "right"},
		{"key": "lost", "label": "L", "label_key": "table.col.l", "w": 52.0, "align": "right"},
		{"key": "points", "label": "PTS", "label_key": "table.col.pts", "w": 62.0, "align": "right"},
		{"key": "form", "label": "FORM", "label_key": "table.col.form", "w": 116.0, "align": "center"},
		{"key": "streak", "label": "STREAK", "label_key": "table.col.streak", "w": 74.0, "align": "right"},
	],
	[
		{"key": "position", "label": "#", "label_key": "table.col.rank", "w": 42.0, "align": "left"},
		{"key": "club_name", "label": "CLUB", "label_key": "table.col.club", "w": 0.0, "align": "left"},
		{"key": "goals_for", "label": "GF", "label_key": "table.col.gf", "w": 56.0, "align": "right"},
		{"key": "goals_against", "label": "GA", "label_key": "table.col.ga", "w": 56.0, "align": "right"},
		{"key": "goal_difference", "label": "GD", "label_key": "table.col.gd", "w": 58.0, "align": "right"},
		{"key": "gf_per_game", "label": "GF/G", "label_key": "table.col.gfg", "w": 66.0, "align": "right"},
		{"key": "ga_per_game", "label": "GA/G", "label_key": "table.col.gag", "w": 66.0, "align": "right"},
		{"key": "clean_sheets", "label": "CS", "label_key": "table.col.cs", "w": 52.0, "align": "right"},
		{"key": "home_ppg", "label": "H PPG", "label_key": "table.col.hppg", "w": 72.0, "align": "right"},
		{"key": "away_ppg", "label": "A PPG", "label_key": "table.col.appg", "w": 72.0, "align": "right"},
	],
	[
		{"key": "position", "label": "#", "label_key": "table.col.rank", "w": 42.0, "align": "left"},
		{"key": "club_name", "label": "CLUB", "label_key": "table.col.club", "w": 0.0, "align": "left"},
		{"key": "yellow", "label": "YC", "label_key": "table.col.yc", "w": 64.0, "align": "right"},
		{"key": "red", "label": "RC", "label_key": "table.col.rc", "w": 64.0, "align": "right"},
		{"key": "avg_ovr", "label": "AVG OVR", "label_key": "career.team_stats.col.avg_ovr", "w": 92.0, "align": "right"},
		{"key": "avg_age", "label": "AVG AGE", "label_key": "career.team_stats.col.avg_age", "w": 92.0, "align": "right"},
		{"key": "squad_value", "label": "VALUE", "label_key": "table.col.value", "w": 118.0, "align": "right"},
	],
]

var _career: Career
var _catalog: TeamCatalog
var _open := false
var _tab := 0
var _comp_id := ""
var _is_world := false
var _world_state: Dictionary = {}
var _competitions: Array = []
var _model: Dictionary = {}
var _rows: Array = []
var _sort_key := "position"
var _sort_desc := false
var _selected_idx := 0
var _modal_just_closed := false

# UI nodes
var _comp_strip: HBoxContainer
var _tab_bar: UiTabBar
var _table_panel: Panel
var _header_bar: Control
var _scroll: ScrollContainer
var _rows_box: VBoxContainer
var _row_nodes: Array[_TeamRow] = []
var _right_panel: Panel
var _card_crest: TextureRect
var _card_name: Label
var _card_pos: Label
var _card_body: VBoxContainer

var _sort_modal: CareerSortModal
var _league_picker: _LeaguePickerModal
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
	_open = true
	visible = true
	_tab = clampi(int(payload.get("tab", 0)), 0, TABS.size() - 1)
	_tab_bar.select_tab(_tab, false)
	_sort_key = "position"
	_sort_desc = false
	_build_competitions()

	var requested := str(payload.get("competition_id", ""))
	if CareerJobs.is_unemployed(_career):
		var fallback_lid := requested
		if fallback_lid.is_empty():
			fallback_lid = str(_career.data.get("last_league_id", ""))
		if fallback_lid.is_empty():
			fallback_lid = "GB1"
		_select_other_league(fallback_lid)
	else:
		_is_world = false
		_world_state = {}
		_comp_id = requested if not requested.is_empty() else _career.league_id
		_rebuild_comp_strip()
		_rebuild_data()
	_layout()
	call_deferred("focus_initial")


func close() -> void:
	_load_gen += 1
	_busy_end()
	_open = false
	visible = false
	if _sort_modal != null and _sort_modal.is_open():
		_sort_modal.dismiss()
	if _league_picker != null and _league_picker.is_open():
		_league_picker.close()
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
		_tab_bar.set_labels(_tab_labels())
	if _open:
		var saved_idx := _selected_idx
		_rebuild_comp_strip()
		_rebuild_headers()
		for r in _row_nodes:
			r.queue_redraw()
		_selected_idx = clampi(saved_idx, 0, maxi(0, _row_nodes.size() - 1))
		_update_summary_card()
		_layout()
	if _league_picker != null:
		_league_picker._apply_locale()


func _tab_labels() -> Array[String]:
	var out: Array[String] = []
	for k in TAB_KEYS:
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
	return [
		{"keys": ["LB", "RB"] if gp else ["Q", "E"], "label": UiText.t("career.team_stats.hint.view")},
		{"keys": ["Y"] if gp else ["S"], "label": UiText.t("career.hint.sort")},
		{"keys": ["B"] if gp else ["ESC"], "label": UiText.t("career.hint.back")},
	]


func status() -> String:
	return ""


func status_error() -> bool:
	return false


# Inspection / test helpers --------------------------------------------------

func active_tab() -> int:
	return _tab


func set_tab(index: int) -> void:
	_tab = clampi(index, 0, TABS.size() - 1)
	_tab_bar.select_tab(_tab, false)
	_rebuild_table_ui()
	state_changed.emit()


func active_competition() -> String:
	return _comp_id


func select_other_league(league_id: String) -> void:
	_select_other_league(league_id)


func sort_modal() -> CareerSortModal:
	return _sort_modal


func open_sort_modal() -> void:
	if _sort_modal == null or _sort_modal.is_open():
		return
	var fields: Array = []
	for col in (TAB_COLUMNS[_tab] as Array):
		var key := str((col as Dictionary).get("key", ""))
		if key == "form":
			continue
		fields.append({"value": key, "label": _col_label(col as Dictionary)})
	_sort_modal.open(_sort_key, "desc" if _sort_desc else "asc", fields, UiText.t("career.team_stats.sort_title"))


func apply_sort(field: String, direction: String) -> void:
	_sort_key = field
	_sort_desc = (direction == "desc")
	_apply_sort_and_render()


func rows() -> Array:
	return _rows


func selected_club_name() -> String:
	return _card_name.text if _card_name != null else ""


func table_columns_fit() -> bool:
	if _table_panel == null or _table_panel.size.x <= 0.0:
		return false
	var avail := _table_panel.size.x - 24.0
	var fixed := 0.0
	for col in (TAB_COLUMNS[_tab] as Array):
		fixed += float((col as Dictionary).get("w", 0.0))
	return (avail - fixed) >= 160.0


# Build ----------------------------------------------------------------------

func _build() -> void:
	_comp_strip = HBoxContainer.new()
	_comp_strip.name = "CompStrip"
	_comp_strip.add_theme_constant_override(&"separation", 8)
	add_child(_comp_strip)

	_tab_bar = UiTabBar.new()
	_tab_bar.name = "StatsTabBar"
	_tab_bar.solid_style = true
	_tab_bar.external_focus = true
	_tab_bar.setup(_tab_labels())
	_tab_bar.tab_selected.connect(func(idx: int) -> void: set_tab(idx))
	add_child(_tab_bar)

	_table_panel = Panel.new()
	_table_panel.name = "TablePanel"
	var tbox := StyleBoxFlat.new()
	tbox.bg_color = Color(UiTokens.TILE, 1.0)
	_table_panel.add_theme_stylebox_override(&"panel", tbox)
	add_child(_table_panel)

	_header_bar = Control.new()
	_header_bar.name = "ColumnHeaders"
	_table_panel.add_child(_header_bar)

	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_table_panel.add_child(_scroll)
	_rows_box = VBoxContainer.new()
	_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_box.add_theme_constant_override(&"separation", 2)
	_scroll.add_child(_rows_box)

	# Right 360px dark summary card
	_right_panel = Panel.new()
	_right_panel.name = "SummaryCard"
	var rbox := StyleBoxFlat.new()
	rbox.bg_color = UiTokens.FOCUS_FILL
	_right_panel.add_theme_stylebox_override(&"panel", rbox)
	add_child(_right_panel)

	_card_crest = TextureRect.new()
	_card_crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_card_crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_card_crest.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	_right_panel.add_child(_card_crest)

	_card_name = _label(22, UiTheme.barlow(700), UiTokens.FOCUS_INK)
	_card_name.clip_text = true
	_right_panel.add_child(_card_name)
	_card_pos = _label(14, UiTheme.inter(700), UiTokens.FOCUS_MARK)
	_right_panel.add_child(_card_pos)

	_card_body = VBoxContainer.new()
	_card_body.add_theme_constant_override(&"separation", 8)
	_right_panel.add_child(_card_body)

	_sort_modal = CareerSortModal.new()
	_sort_modal.name = "TeamSortModal"
	_sort_modal.applied.connect(func(field: String, dir: String) -> void:
		apply_sort(field, dir)
		state_changed.emit())
	_sort_modal.closed.connect(func() -> void:
		_arm_modal_guard()
		call_deferred("focus_initial"))
	add_child(_sort_modal)

	_league_picker = _LeaguePickerModal.new()
	_league_picker.name = "OtherLeaguePicker"
	_league_picker.league_picked.connect(func(lid: String) -> void:
		_select_other_league(lid)
		call_deferred("focus_initial"))
	_league_picker.closed.connect(func() -> void:
		_arm_modal_guard()
		call_deferred("focus_initial"))
	add_child(_league_picker)


func _arm_modal_guard() -> void:
	_modal_just_closed = true
	call_deferred("_clear_modal_guard")


func _clear_modal_guard() -> void:
	_modal_just_closed = false


func _layout() -> void:
	if _table_panel == null or size.x <= 0.0 or size.y <= 0.0:
		return
	_comp_strip.position = Vector2(0.0, 0.0)
	_comp_strip.size = Vector2(size.x, 36.0)
	_tab_bar.position = Vector2(0.0, 42.0)
	_tab_bar.fit_width()

	var body_y := 42.0 + UiTokens.TAB_H + 8.0
	var body_h := maxf(160.0, size.y - body_y)
	var lw := size.x - RIGHT_W - PANEL_GAP
	_table_panel.position = Vector2(0.0, body_y)
	_table_panel.size = Vector2(lw, body_h)
	_header_bar.position = Vector2(12.0, 8.0)
	_header_bar.size = Vector2(lw - 24.0, 32.0)
	_scroll.position = Vector2(12.0, 44.0)
	_scroll.size = Vector2(lw - 24.0, body_h - 52.0)
	_rows_box.custom_minimum_size = Vector2(_scroll.size.x - 8.0, 0.0)
	_layout_headers()

	_right_panel.position = Vector2(lw + PANEL_GAP, body_y)
	_right_panel.size = Vector2(RIGHT_W, body_h)
	_card_crest.position = Vector2(20.0, 20.0)
	_card_crest.size = Vector2(56.0, 56.0)
	_card_name.position = Vector2(88.0, 22.0)
	_card_name.size = Vector2(RIGHT_W - 108.0, 30.0)
	_card_pos.position = Vector2(88.0, 52.0)
	_card_pos.size = Vector2(RIGHT_W - 108.0, 22.0)
	_card_body.position = Vector2(20.0, 94.0)
	_card_body.size = Vector2(RIGHT_W - 40.0, body_h - 110.0)


# Data & rendering -----------------------------------------------------------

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


func _rebuild_comp_strip() -> void:
	for c in _comp_strip.get_children():
		c.queue_free()
	for comp in _competitions:
		var cid := str((comp as Dictionary).get("id", ""))
		var active := (not _is_world) and cid == _comp_id
		_comp_strip.add_child(_chip_btn(UiText.upper(str((comp as Dictionary).get("label", cid))), func() -> void:
			_is_world = false
			_world_state = {}
			_comp_id = cid
			_rebuild_comp_strip()
			_rebuild_data()
			state_changed.emit(), active))
	var other_lbl := UiText.t("career.team_stats.other_league")
	if _is_world and not _comp_id.is_empty():
		var lg := _catalog.league_by_id(_comp_id) if _catalog != null else {}
		other_lbl = UiText.t("career.team_stats.other_selected", {
			"league": UiText.ltr_isolate(UiText.upper(str(lg.get("name", _comp_id)))),
		})
	_comp_strip.add_child(_chip_btn(other_lbl, func() -> void:
		_league_picker.open(_catalog), _is_world))


func _select_other_league(league_id: String) -> void:
	if _career == null or _catalog == null or league_id.is_empty():
		return
	_load_gen += 1
	var gen := _load_gen
	var before_wl := str(_career.data.get("world_leagues", {}).keys().size())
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
	var after_wl := str(_career.data.get("world_leagues", {}).keys().size())
	_comp_id = league_id
	_is_world = true
	_world_state = state
	CareerSeasonView.last_other_league_id = league_id
	_rebuild_comp_strip()
	_rebuild_data()
	if after_wl != before_wl or (needs_sim and not state.is_empty()):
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
	if _career == null or _catalog == null:
		return
	_model = CareerTeamStatsModel.build(_career, _catalog, _comp_id, _world_state if _is_world else {})
	_apply_sort_and_render()


func _apply_sort_and_render() -> void:
	var src: Array = _model.get("rows", []) if _model.get("rows") is Array else []
	_rows = CareerTeamStatsModel.sort_rows(src, _sort_key, _sort_desc)
	_rebuild_table_ui()


func _rebuild_table_ui() -> void:
	_rebuild_headers()
	for r in _row_nodes:
		r.queue_free()
	_row_nodes.clear()
	var cols: Array = TAB_COLUMNS[_tab]
	for i in range(_rows.size()):
		var row_data: Dictionary = _rows[i]
		var idx := i
		var rnode := _TeamRow.new()
		rnode.setup(row_data, cols, _tab)
		rnode.focus_entered.connect(func() -> void:
			_selected_idx = idx
			_update_summary_card())
		_rows_box.add_child(rnode)
		_row_nodes.append(rnode)
	_selected_idx = clampi(_selected_idx, 0, maxi(0, _row_nodes.size() - 1))
	_update_summary_card()


func _rebuild_headers() -> void:
	for c in _header_bar.get_children():
		_header_bar.remove_child(c)
		c.queue_free()
	var cols: Array = TAB_COLUMNS[_tab]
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
		if key != "form":
			b.pressed.connect(func() -> void:
				if _sort_key == key:
					_sort_desc = not _sort_desc
				else:
					_sort_key = key
					_sort_desc = (key != "position" and key != "club_name")
				_apply_sort_and_render())
		_header_bar.add_child(b)
	_layout_headers()


func _layout_headers() -> void:
	if _header_bar == null or _header_bar.size.x <= 0.0:
		return
	var cols: Array = TAB_COLUMNS[_tab]
	var total_w := _header_bar.size.x
	var fixed := 0.0
	for col in cols:
		fixed += float((col as Dictionary).get("w", 0.0))
	var flex_w := maxf(120.0, total_w - fixed)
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


func _update_summary_card() -> void:
	for c in _card_body.get_children():
		c.queue_free()
	if _rows.is_empty() or _selected_idx < 0 or _selected_idx >= _rows.size():
		_card_name.text = UiText.t("career.team_stats.no_clubs")
		_card_pos.text = ""
		_card_crest.texture = null
		return
	var row: Dictionary = _rows[_selected_idx]
	var cid := str(row.get("club_id", ""))
	var summaries: Dictionary = _model.get("summaries", {})
	var sum: Dictionary = summaries.get(cid, {}) if summaries.get(cid) is Dictionary else {}
	_card_name.text = str(row.get("club_name", cid))
	_card_pos.text = UiText.t("career.team_stats.card_pos", {
		"pos": int(row.get("position", 0)),
		"pts": int(row.get("points", 0)),
		"played": int(row.get("played", 0)),
	})
	var lp := str(row.get("club_logo", ""))
	_card_crest.texture = UiAssets.usable_texture(UiAssets.load_texture_mipmapped(lp.trim_prefix("/"))) \
		if not lp.is_empty() else null

	# Last 5 matches
	var h1 := _label(13, UiTheme.barlow(700), UiTokens.FOCUS_MARK)
	h1.text = UiText.t("career.team_stats.last_five")
	_card_body.add_child(h1)
	var last5: Array = sum.get("last_five", []) if sum.get("last_five") is Array else []
	if last5.is_empty():
		var e1 := _label(13, UiTheme.inter(500), UiTokens.FOCUS_INK_2)
		e1.text = UiText.t("career.team_stats.no_matches_yet")
		_card_body.add_child(e1)
	else:
		for m in last5:
			if not (m is Dictionary):
				continue
			var oc := str(m.get("result", "D"))
			var col := Color("7fe3a6") if oc == "W" else (Color("f3cc6c") if oc == "D" else Color("f28b96"))
			var oc_lbl := UiText.t("table.col.w" if oc == "W" else ("table.col.d" if oc == "D" else "table.col.l"))
			var ml := _label(13, UiTheme.inter(600), col)
			var is_h := bool(m.get("home", true))
			ml.text = UiText.t("career.team_stats.last_match_home" if is_h else "career.team_stats.last_match_away", {
				"wdl": oc_lbl,
				"score": UiText.ltr_isolate("%d–%d" % [int(m.get("gf", 0)), int(m.get("ga", 0))]),
				"opponent": UiText.ltr_isolate(str(m.get("opponent_name", ""))),
			})
			ml.clip_text = true
			_card_body.add_child(ml)

	# Top scorer
	var h2 := _label(13, UiTheme.barlow(700), UiTokens.FOCUS_MARK)
	h2.text = UiText.t("career.team_stats.top_scorer")
	_card_body.add_child(h2)
	var ts: Dictionary = sum.get("top_scorer", {}) if sum.get("top_scorer") is Dictionary else {}
	var tsl := _label(14, UiTheme.inter(600), UiTokens.FOCUS_INK)
	tsl.text = UiText.t("career.team_stats.scorer_line", {
		"name": UiText.ltr_isolate(str(ts.get("name", ""))),
		"goals": UiText.plural("career.team_stats.goals_count", int(ts.get("goals", 0))),
	}) if not ts.is_empty() else "—"
	_card_body.add_child(tsl)

	# Biggest win
	var h3 := _label(13, UiTheme.barlow(700), UiTokens.FOCUS_MARK)
	h3.text = UiText.t("career.team_stats.biggest_win")
	_card_body.add_child(h3)
	var bw: Dictionary = sum.get("biggest_win", {}) if sum.get("biggest_win") is Dictionary else {}
	var bwl := _label(14, UiTheme.inter(600), UiTokens.FOCUS_INK)
	bwl.text = UiText.t("career.team_stats.biggest_win_line", {
		"score": UiText.ltr_isolate("%d–%d" % [int(bw.get("gf", 0)), int(bw.get("ga", 0))]),
		"opponent": UiText.ltr_isolate(str(bw.get("opponent_name", ""))),
	}) if not bw.is_empty() else "—"
	_card_body.add_child(bwl)


# Input ----------------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _safe_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.cancelled.connect(_on_nav_cancelled)
	nav.tab_previous.connect(_on_nav_tab_prev)
	nav.tab_next.connect(_on_nav_tab_next)


func _modal_busy() -> bool:
	var nav := _safe_nav()
	var nm := nav != null and (bool(nav.call("is_modal")) or bool(nav.call("event_was_modal")))
	return _modal_just_closed or nm \
		or (_sort_modal != null and _sort_modal.is_open()) \
		or (_league_picker != null and _league_picker.is_open())


func _on_nav_moved(dir: Vector2i) -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	if dir == Vector2i.LEFT or dir == Vector2i.RIGHT:
		set_tab(posmod(_tab + dir.x, TABS.size()))
		call_deferred("focus_initial")
		return
	if (dir == Vector2i.UP or dir == Vector2i.DOWN) and not _row_nodes.is_empty():
		_selected_idx = clampi(_selected_idx + dir.y, 0, _row_nodes.size() - 1)
		_row_nodes[_selected_idx].grab_focus()


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	closed.emit()


func _on_nav_tab_prev() -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	set_tab(posmod(_tab - 1, TABS.size()))


func _on_nav_tab_next() -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	set_tab(posmod(_tab + 1, TABS.size()))


func _input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree() or _modal_busy():
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_Q or ke.physical_keycode == KEY_Q:
				get_viewport().set_input_as_handled()
				set_tab(posmod(_tab - 1, TABS.size()))
			elif ke.keycode == KEY_E or ke.physical_keycode == KEY_E:
				get_viewport().set_input_as_handled()
				set_tab(posmod(_tab + 1, TABS.size()))
			elif ke.keycode == KEY_S or ke.physical_keycode == KEY_S:
				get_viewport().set_input_as_handled()
				open_sort_modal()
	elif event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		if jb.pressed and jb.button_index == JOY_BUTTON_Y:
			get_viewport().set_input_as_handled()
			open_sort_modal()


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


func _label(px: int, font: Font, col: Color) -> Label:
	var l := Label.new()
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_override(&"font", font)
	l.add_theme_font_size_override(&"font_size", px)
	l.add_theme_color_override(&"font_color", col)
	return l


# Inner classes --------------------------------------------------------------

class _TeamRow extends Button:
	var _data: Dictionary = {}
	var _cols: Array = []
	var _tab := 0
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

	func setup(data: Dictionary, cols: Array, tab_idx: int) -> void:
		_data = data
		_cols = cols
		_tab = tab_idx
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
		_crest.position = Vector2(44.0, (size.y - 20.0) * 0.5)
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
		var flex_w := maxf(120.0, size.x - fixed)
		var ink := UiTokens.FOCUS_INK if focused else UiTokens.INK
		var ink2 := UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2
		var f600 := UiTheme.inter(600)
		var f700 := UiTheme.inter(700)
		var ty := size.y * 0.5 + 5.0
		var x := 0.0

		for c in _cols:
			var cd: Dictionary = c
			var key := str(cd.get("key", ""))
			var cw := float(cd.get("w", 0.0))
			if cw <= 0.0:
				cw = flex_w
			var al := str(cd.get("align", "left"))
			var ha := HORIZONTAL_ALIGNMENT_RIGHT if al == "right" \
				else (HORIZONTAL_ALIGNMENT_CENTER if al == "center" else HORIZONTAL_ALIGNMENT_LEFT)
			if key == "form":
				var form: Array = _data.get("form", []) if _data.get("form") is Array else []
				var sq := 14.0
				var gap := 4.0
				var total := 5.0 * sq + 4.0 * gap
				var sx := x + (cw - total) * 0.5
				var sy := (size.y - sq) * 0.5
				for fi in range(5):
					var col := Color(0.5, 0.54, 0.6, 0.25)
					if fi < form.size():
						var ch := str(form[fi])
						col = COL_WIN if ch == "W" else (COL_DRAW if ch == "D" else COL_LOSS)
					draw_rect(Rect2(sx + float(fi) * (sq + gap), sy, sq, sq), col, true)
			elif key == "club_name":
				draw_string(f600, Vector2(x + 28.0, ty), str(_data.get("club_name", "")),
					HORIZONTAL_ALIGNMENT_LEFT, cw - 34.0, 14, ink)
			else:
				var txt := _format_cell(key)
				var is_bold := key in ["points", "goal_difference", "streak", "avg_ovr", "squad_value"]
				var col := UiTokens.FOCUS_MARK if (focused and is_bold) else (ink if is_bold else ink2)
				draw_string(f700 if is_bold else f600, Vector2(x + 4.0, ty), txt, ha, cw - 8.0, 14, col)
			x += cw

	func _format_cell(key: String) -> String:
		var v = _data.get(key)
		if v == null:
			return "—"
		match key:
			"gf_per_game", "ga_per_game", "home_ppg", "away_ppg":
				return "%.2f" % float(v)
			"avg_ovr", "avg_age":
				return "%.1f" % float(v)
			"squad_value":
				return UiText.format_money(int(v))
			"goal_difference":
				var gd := int(v)
				return "+%d" % gd if gd > 0 else str(gd)
		return str(v)


class _LeaguePickerModal extends UiModalShell:
	signal league_picked(league_id: String)
	signal closed

	const CARD_W := 720.0
	const CARD_H := 520.0

	var _scrim: ColorRect
	var _card: Panel
	var _title: Label
	var _countries_scroll: ScrollContainer
	var _countries_box: VBoxContainer
	var _leagues_scroll: ScrollContainer
	var _leagues_box: VBoxContainer
	var _catalog: TeamCatalog
	var _by_country: Dictionary = {}
	var _open := false

	func _ready() -> void:
		visible = false
		z_index = 125
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		_build()
		_connect_nav()
		resized.connect(_layout)

	func open(catalog: TeamCatalog) -> void:
		_catalog = catalog
		UiModalShell.host_overlay(self)
		_open = true
		visible = true
		mouse_filter = Control.MOUSE_FILTER_STOP
		var nav := _safe_nav()
		if nav != null:
			nav.call("push_modal", self)
		_populate()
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
		_title.text = UiText.t("career.team_stats.picker_title")
		_title.add_theme_font_override(&"font", UiTheme.barlow(700))
		_title.add_theme_font_size_override(&"font_size", 24)
		_title.add_theme_color_override(&"font_color", UiTokens.INK)
		_card.add_child(_title)

		_countries_scroll = ScrollContainer.new()
		_countries_box = VBoxContainer.new()
		_countries_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_countries_scroll.add_child(_countries_box)
		_card.add_child(_countries_scroll)

		_leagues_scroll = ScrollContainer.new()
		_leagues_box = VBoxContainer.new()
		_leagues_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_leagues_scroll.add_child(_leagues_box)
		_card.add_child(_leagues_scroll)

	func _apply_locale() -> void:
		if _title != null:
			_title.text = UiText.t("career.team_stats.picker_title")
		if _open:
			_populate()

	func _populate() -> void:
		_by_country.clear()
		for c in _countries_box.get_children():
			c.queue_free()
		for c in _leagues_box.get_children():
			c.queue_free()
		if _catalog == null:
			return
		var cmap := {}
		for co in _catalog.countries():
			if co is Dictionary:
				cmap[int((co as Dictionary).get("id", 0))] = str((co as Dictionary).get("name", ""))
		for lg in _catalog.career_leagues():
			if not (lg is Dictionary):
				continue
			var cn := str((lg as Dictionary).get("country_name", ""))
			if cn.is_empty():
				cn = str(cmap.get(int((lg as Dictionary).get("country_id", 0)), "Other"))
			if not _by_country.has(cn):
				_by_country[cn] = []
			(_by_country[cn] as Array).append(lg)
		var countries: Array = _by_country.keys()
		countries.sort()
		for cn in countries:
			var cname := str(cn)
			var b := Button.new()
			b.text = UiText.t("career.other_leagues.country_other") if cname == "Other" else UiText.country(cname)
			b.alignment = HORIZONTAL_ALIGNMENT_LEFT
			b.pressed.connect(func() -> void: _show_country(cname))
			_countries_box.add_child(b)
		if not countries.is_empty():
			_show_country(str(countries[0]))

	func _show_country(country_name: String) -> void:
		for c in _leagues_box.get_children():
			c.queue_free()
		var list: Array = _by_country.get(country_name, [])
		for lg in list:
			var lid := str((lg as Dictionary).get("id", ""))
			var b := Button.new()
			b.text = UiText.t("career.team_stats.picker_league_tier", {
				"league": UiText.ltr_isolate(str((lg as Dictionary).get("name", lid))),
				"tier": int((lg as Dictionary).get("tier", 1)),
			})
			b.alignment = HORIZONTAL_ALIGNMENT_LEFT
			b.pressed.connect(func() -> void:
				close()
				league_picked.emit(lid))
			_leagues_box.add_child(b)

	func _layout() -> void:
		if _card == null or size.x <= 0.0 or size.y <= 0.0:
			return
		_scrim.position = Vector2.ZERO
		_scrim.size = size
		var cw := minf(CARD_W, size.x - 40.0)
		var ch := minf(CARD_H, size.y - 40.0)
		_card.position = Vector2((size.x - cw) * 0.5, (size.y - ch) * 0.5)
		_card.size = Vector2(cw, ch)
		_title.position = Vector2(20.0, 16.0)
		_title.size = Vector2(cw - 40.0, 32.0)
		var col_w := (cw - 52.0) * 0.5
		_countries_scroll.position = Vector2(20.0, 58.0)
		_countries_scroll.size = Vector2(col_w, ch - 76.0)
		_leagues_scroll.position = Vector2(32.0 + col_w, 58.0)
		_leagues_scroll.size = Vector2(col_w, ch - 76.0)

	func _connect_nav() -> void:
		var nav := _safe_nav()
		if nav == null:
			return
		nav.cancelled.connect(func() -> void:
			if _open and nav.call("modal_owner") == self:
				close())

	func _safe_nav() -> Node:
		if not is_inside_tree():
			return null
		return get_node_or_null("/root/UiNav")
