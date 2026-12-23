class_name CareerYouthScoutsView
extends Control
# YOUTH SCOUTS sub-screen: top UiTabBar (SCOUTS / REPORTS with unread badge),
# 3 youth scout slots with hire/assign/recall/dismiss, region->country->mission
# flow (CareerScoutMapPanel -> CareerYouthMissionPanel), and REPORTS feed with
# ALL/GK/DEF/MID/FWD tabs, cyclic scout filter (X), fog-of-war CareerPlayerPane
# and Sign / Reject actions.

signal closed
signal changed
signal state_changed

const TOP_TABS := ["SCOUTS", "REPORTS"]
const TOP_IDS := ["scouts", "reports"]
const POS_TABS := ["ALL", "GK", "DEF", "MID", "FWD"]
const POS_IDS := ["all", "GK", "DEF", "MID", "FWD"]
const TAB_H := 52.0
const GAP := 10.0
const PAD := 14.0
const CARD_H := 112.0
const UI_MODAL := preload("res://scripts/ui/ui_modal.gd")


class YouthScoutCard extends Control:
	signal pressed(scout_id: String)

	const FLAG_W := 60.0
	const FLAG_H := 40.0
	const STAR_OFF := Color(0.113725, 0.129412, 0.219608, 0.18)

	var _scout: Dictionary = {}
	var _scout_id := ""
	var _selected := false

	var _bg: Panel
	var _rail: ColorRect
	var _center: CenterContainer
	var _stack: VBoxContainer
	var _flag: TextureRect
	var _name_lbl: Label
	var _nat_lbl: Label
	var _divider: ColorRect
	var _status_title: Label
	var _status_detail: Label
	var _status_sub: Label
	var _exp_stars: HBoxContainer
	var _exp_lbl: Label
	var _judge_stars: HBoxContainer
	var _judge_lbl: Label
	var _normal_box: StyleBoxFlat
	var _focus_box: StyleBoxFlat

	func _ready() -> void:
		focus_mode = Control.FOCUS_ALL
		mouse_filter = Control.MOUSE_FILTER_STOP
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		size_flags_vertical = Control.SIZE_EXPAND_FILL
		_normal_box = StyleBoxFlat.new()
		_normal_box.bg_color = UiTokens.TILE
		_normal_box.shadow_color = UiTokens.SHADOW
		_normal_box.shadow_size = 32
		_normal_box.shadow_offset = Vector2(0.0, 24.0)
		_normal_box.anti_aliasing = true
		_focus_box = StyleBoxFlat.new()
		_focus_box.bg_color = UiTokens.FOCUS_FILL
		_focus_box.shadow_color = UiTokens.SHADOW_SELECTED
		_focus_box.shadow_size = 32
		_focus_box.shadow_offset = Vector2(0.0, 24.0)
		_focus_box.anti_aliasing = true

		_bg = Panel.new()
		_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_bg)
		_rail = ColorRect.new()
		_rail.color = UiTokens.RAIL
		_rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_rail)

		_center = CenterContainer.new()
		_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_center)

		_stack = VBoxContainer.new()
		_stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_stack.alignment = BoxContainer.ALIGNMENT_CENTER
		_stack.add_theme_constant_override(&"separation", 8)
		_center.add_child(_stack)

		_flag = TextureRect.new()
		_flag.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_flag.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_flag.custom_minimum_size = Vector2(FLAG_W, FLAG_H)
		_flag.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		_flag.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_stack.add_child(_flag)

		_name_lbl = _lbl(UiTheme.barlow(800), 30)
		_stack.add_child(_name_lbl)

		_nat_lbl = _lbl(UiTheme.inter(500), 15)
		_stack.add_child(_nat_lbl)

		var div_wrap := CenterContainer.new()
		div_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
		div_wrap.custom_minimum_size = Vector2(0.0, 14.0)
		_divider = ColorRect.new()
		_divider.custom_minimum_size = Vector2(64.0, 2.0)
		_divider.mouse_filter = Control.MOUSE_FILTER_IGNORE
		div_wrap.add_child(_divider)
		_stack.add_child(div_wrap)

		_status_title = _lbl(UiTheme.barlow(700), 22)
		_stack.add_child(_status_title)

		_status_detail = _lbl(UiTheme.inter(600), 15)
		_stack.add_child(_status_detail)

		_status_sub = _lbl(UiTheme.inter(500), 14)
		_stack.add_child(_status_sub)

		var spacer := Control.new()
		spacer.custom_minimum_size = Vector2(0.0, 10.0)
		spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_stack.add_child(spacer)

		var exp_row := _rating_block(UiText.t("career.youth.scout.experience"))
		_exp_stars = exp_row["stars"]
		_exp_lbl = exp_row["label"]
		_stack.add_child(exp_row["box"])

		var judge_row := _rating_block(UiText.t("career.youth.scout.judgement"))
		_judge_stars = judge_row["stars"]
		_judge_lbl = judge_row["label"]
		_stack.add_child(judge_row["box"])

		resized.connect(_layout_content)
		focus_entered.connect(_apply_state)
		focus_exited.connect(_apply_state)
		mouse_entered.connect(grab_focus)
		_refresh()
		_apply_state()
		call_deferred("_layout_content")

	func _lbl(font: Font, font_size: int) -> Label:
		var l := Label.new()
		l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.add_theme_font_override(&"font", font)
		l.add_theme_font_size_override(&"font_size", font_size)
		return l

	func _rating_block(title: String) -> Dictionary:
		var box := VBoxContainer.new()
		box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		box.alignment = BoxContainer.ALIGNMENT_CENTER
		box.add_theme_constant_override(&"separation", 2)
		var lbl := _lbl(UiTheme.inter(600), 12)
		lbl.text = title
		box.add_child(lbl)
		var stars := CareerScoutCard.star_row()
		stars.alignment = BoxContainer.ALIGNMENT_CENTER
		stars.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		box.add_child(stars)
		return {"box": box, "label": lbl, "stars": stars}

	func setup(scout: Dictionary, title_text: String, detail_text: String, sub_text := "") -> void:
		_scout = scout
		_scout_id = str(scout.get("id", ""))
		_scout["_title_text"] = title_text
		_scout["_detail_text"] = detail_text
		_scout["_sub_text"] = sub_text
		if _name_lbl != null:
			_refresh()
			_apply_state()

	func set_selected(value: bool) -> void:
		_selected = value
		_apply_state()

	func _refresh() -> void:
		if _name_lbl == null:
			return
		_name_lbl.text = UiText.upper(str(_scout.get("name", "")))
		var nat_raw := str(_scout.get("nationality", ""))
		_nat_lbl.text = UiText.country(nat_raw) if not nat_raw.is_empty() else ""
		_flag.texture = CareerScoutCard.flag_texture(_scout)
		_flag.visible = _flag.texture != null
		_status_title.text = str(_scout.get("_title_text", UiText.t("career.youth.scout.available")))
		_status_detail.text = str(_scout.get("_detail_text", ""))
		_status_detail.visible = not _status_detail.text.is_empty()
		_status_sub.text = str(_scout.get("_sub_text", ""))
		_status_sub.visible = not _status_sub.text.is_empty()

	func _layout_content() -> void:
		if _bg == null:
			return
		_bg.position = Vector2.ZERO
		_bg.size = size
		_rail.position = Vector2.ZERO
		_rail.size = Vector2(UiTokens.RAIL_W, size.y)
		var pad := 24.0
		_center.position = Vector2(pad, pad)
		_center.size = Vector2(maxf(40.0, size.x - pad * 2.0), maxf(40.0, size.y - pad * 2.0))
		_stack.custom_minimum_size.x = maxf(40.0, size.x - pad * 2.0)

	func _apply_state() -> void:
		if _bg == null:
			return
		var focused := has_focus()
		_bg.add_theme_stylebox_override(&"panel", _focus_box if focused else _normal_box)
		_rail.visible = focused or _selected
		_name_lbl.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_MARK if focused else UiTokens.INK)
		_nat_lbl.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2)
		_divider.color = Color(UiTokens.FOCUS_INK, 0.18) if focused else Color(UiTokens.INK, 0.12)
		_status_title.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_INK if focused else UiTokens.INK)
		_status_detail.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2)
		_status_sub.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2)
		_exp_lbl.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2)
		_judge_lbl.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2)
		var on := UiTokens.FOCUS_INK if focused else UiTokens.INK
		var off := Color(UiTokens.FOCUS_INK, 0.22) if focused else STAR_OFF
		CareerScoutCard.paint_stars(_exp_stars, int(_scout.get("experience", 0)), on, off)
		CareerScoutCard.paint_stars(_judge_stars, int(_scout.get("judgement", 0)), on, off)
		UiTileMotion.apply_focus(self, focused)

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton:
			var click := event as InputEventMouseButton
			if click.pressed and click.button_index == MOUSE_BUTTON_LEFT:
				grab_focus()
				pressed.emit(_scout_id)
				accept_event()


class YouthEmptySlot extends Button:
	var _bg: Panel
	var _rail: ColorRect
	var _center: CenterContainer
	var _plus: Label
	var _label: Label
	var _sub: Label
	var _normal_box: StyleBoxFlat
	var _focus_box: StyleBoxFlat

	func _ready() -> void:
		flat = true
		text = ""
		focus_mode = Control.FOCUS_ALL
		mouse_filter = Control.MOUSE_FILTER_STOP
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		size_flags_vertical = Control.SIZE_EXPAND_FILL
		for state in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
			add_theme_stylebox_override(state, StyleBoxEmpty.new())
		_normal_box = StyleBoxFlat.new()
		_normal_box.bg_color = UiTokens.TILE
		_normal_box.shadow_color = UiTokens.SHADOW
		_normal_box.shadow_size = 32
		_normal_box.shadow_offset = Vector2(0.0, 24.0)
		_normal_box.anti_aliasing = true
		_focus_box = StyleBoxFlat.new()
		_focus_box.bg_color = UiTokens.FOCUS_FILL
		_focus_box.shadow_color = UiTokens.SHADOW_SELECTED
		_focus_box.shadow_size = 32
		_focus_box.shadow_offset = Vector2(0.0, 24.0)
		_focus_box.anti_aliasing = true

		_bg = Panel.new()
		_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_bg)
		_rail = ColorRect.new()
		_rail.color = UiTokens.RAIL
		_rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_rail)

		_center = CenterContainer.new()
		_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_center)
		var stack := VBoxContainer.new()
		stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
		stack.alignment = BoxContainer.ALIGNMENT_CENTER
		stack.add_theme_constant_override(&"separation", 6)
		_center.add_child(stack)

		_plus = Label.new()
		_plus.text = "+"
		_plus.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_plus.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_plus.add_theme_font_override(&"font", UiTheme.barlow(600))
		_plus.add_theme_font_size_override(&"font_size", 56)
		stack.add_child(_plus)

		_label = Label.new()
		_label.text = UiText.t("career.actions.hire_scout")
		_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_label.add_theme_font_override(&"font", UiTheme.barlow(700))
		_label.add_theme_font_size_override(&"font_size", 24)
		stack.add_child(_label)

		_sub = Label.new()
		_sub.text = UiText.t("career.youth.scout.recruit_sub")
		_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_sub.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_sub.add_theme_font_override(&"font", UiTheme.inter(500))
		_sub.add_theme_font_size_override(&"font_size", 15)
		stack.add_child(_sub)

		resized.connect(_layout_content)
		focus_entered.connect(_apply_state)
		focus_exited.connect(_apply_state)
		mouse_entered.connect(grab_focus)
		_apply_state()
		call_deferred("_layout_content")

	func _layout_content() -> void:
		if _bg == null:
			return
		_bg.position = Vector2.ZERO
		_bg.size = size
		_rail.position = Vector2.ZERO
		_rail.size = Vector2(UiTokens.RAIL_W, size.y)
		_center.position = Vector2(24.0, 24.0)
		_center.size = Vector2(maxf(40.0, size.x - 48.0), maxf(40.0, size.y - 48.0))

	func _apply_state() -> void:
		if _bg == null:
			return
		var focused := has_focus()
		_bg.add_theme_stylebox_override(&"panel", _focus_box if focused else _normal_box)
		_rail.visible = focused
		_plus.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_MARK if focused else UiTokens.INK_2)
		_label.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_MARK if focused else UiTokens.INK)
		_sub.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2)
		UiTileMotion.apply_focus(self, focused)

var career: Career
var catalog: TeamCatalog

var _open := false
var _mode := "scouts" # "scouts" | "reports" | "map_region" | "map_country" | "mission"
var _snapshot: Dictionary = {}

var _selected_slot := 0 # 0..2 on scouts tab
var _selected_player_id := ""
var _pos_filter := "all"
var _scout_filter := "" # "" = ALL SCOUTS, else scout_id
var _assign_scout_id := ""
var _region_id := ""
var _country_id := ""
var _status := ""
var _status_error := false
var _pending_dismiss_id := ""
var _opening_confirm := false
var _confirm_armed := false
var _last_badge := -1
var _body_tween: Tween
var _transitioning := false

var _top_tabs: UiTabBar
var _body: Control

# Scouts view (3 full-width scout / empty slot tiles)
var _scouts_root: Control
var _slots_grid: Control
var _slot_nodes: Array[Control] = []

# Reports view
var _reports_root: Control
var _reports_left: Panel
var _pos_tabs: UiTabBar
var _scout_filter_btn: Button
var _rep_scroll: ScrollContainer
var _rep_grid: GridContainer
var _rep_empty: Label
var _rep_cards: Array[CareerPlayerCard] = []
var _rep_pane: CareerPlayerPane
var _filtered_reports: Array = []

# Map & Mission views
var _map_panel: CareerScoutMapPanel
var _mission_panel: CareerYouthMissionPanel

# Modals
var _hire_modal: CareerScoutHireModal
var _scout_action_modal: CareerScoutingModal
var _rep_action_modal: CareerScoutingModal
var _confirm


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = false
	_connect_nav()
	_build()
	resized.connect(_layout)
	call_deferred("_layout")
	if _open:
		_refresh_all()
		focus_initial()


func _exit_tree() -> void:
	_set_music_blocked(false)
	if _confirm != null and is_instance_valid(_confirm) and _confirm.is_open():
		_confirm.close()


func open(next_career: Career, next_catalog: TeamCatalog, payload := {}) -> void:
	career = next_career
	catalog = next_catalog
	_open = true
	visible = true
	_status = ""
	_status_error = false
	_set_music_blocked(true)

	var subtab := str(payload.get("subtab", payload.get("mode", "scouts")))
	_mode = "reports" if subtab == "reports" else "scouts"
	_scout_filter = str(payload.get("scout_id", "")) if _mode == "reports" else ""
	_selected_player_id = str(payload.get("player_id", ""))
	_pos_filter = "all"
	_selected_slot = 0
	if _mode == "scouts" and not str(payload.get("scout_id", "")).is_empty():
		_snapshot = CareerYouthScouting.snapshot(career, catalog)
		var scouts: Array = _snapshot.get("scouts", [])
		for i in range(scouts.size()):
			if str((scouts[i] as Dictionary).get("id", "")) == str(payload["scout_id"]):
				_selected_slot = i
				break
	if _mode == "reports":
		CareerYouthScouting.acknowledge_reports(career, _scout_filter)
		changed.emit()

	if not is_node_ready():
		return
	_refresh_all(false)
	_layout()
	focus_initial()


func close() -> void:
	_open = false
	visible = false
	_set_music_blocked(false)
	if _body_tween != null:
		_body_tween.kill()
	_transitioning = false
	if _body != null:
		_body.modulate.a = 1.0
		_body.scale = Vector2.ONE
	if _hire_modal != null and _hire_modal.is_open():
		_hire_modal.close()
	if _scout_action_modal != null and _scout_action_modal.is_open():
		_scout_action_modal.close()
	if _rep_action_modal != null and _rep_action_modal.is_open():
		_rep_action_modal.close()
	if _confirm != null and _confirm.is_open():
		_confirm.close()
	var focus := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	if focus != null and is_ancestor_of(focus):
		focus.release_focus()


func focus_initial() -> void:
	if not _open or not is_inside_tree():
		return
	match _mode:
		"scouts":
			if _selected_slot >= 0 and _selected_slot < _slot_nodes.size():
				_slot_nodes[_selected_slot].grab_focus()
			elif not _slot_nodes.is_empty():
				_slot_nodes[0].grab_focus()
		"reports":
			for card in _rep_cards:
				if card.player_id() == _selected_player_id:
					card.grab_focus()
					state_changed.emit()
					return
			if not _rep_cards.is_empty():
				_rep_cards[0].grab_focus()
		"map_region", "map_country":
			var nodes := _map_panel.map_nodes()
			if not nodes.is_empty():
				nodes[0].grab_focus()
		"mission":
			_mission_panel.focus_initial()
	state_changed.emit()


func _top_tab_labels() -> Array[String]:
	return [
		UiText.t("career.youth.tab.scouts"),
		UiText.t("career.youth.tab.reports"),
	]


func _pos_tab_labels() -> Array[String]:
	return [
		UiText.upper(UiText.t("common.all")),
		UiText.pos("GK"),
		UiText.t("career.youth.pos.def"),
		UiText.t("career.youth.pos.mid"),
		UiText.t("career.youth.pos.fwd"),
	]


func _archetype_label(aid: String) -> String:
	var k := "career.youth.archetype." + aid
	var txt := UiText._lookup(UiText.locale(), k)
	if txt.is_empty():
		txt = UiText._lookup(UiText.FALLBACK, k)
	return txt if not txt.is_empty() else str(CareerYouthGenerator.ARCHETYPE_LABELS.get(aid, aid))


func _apply_locale() -> void:
	if _top_tabs != null:
		_top_tabs.set_labels(_top_tab_labels())
		_top_tabs.fit_width(false)
	if _pos_tabs != null:
		_pos_tabs.set_labels(_pos_tab_labels())
		_pos_tabs.fit_width(true)
	if _rep_empty != null:
		_rep_empty.text = UiText.t("career.youth.reports.empty")
	if _map_panel != null:
		_map_panel.country_prompt = UiText.t("career.youth.map.prompt")
		_map_panel.confirm_label = UiText.t("career.youth.map.next")
	if _rep_pane != null and _rep_pane.has_method("_apply_locale"):
		_rep_pane.call("_apply_locale")
	if _mission_panel != null and _mission_panel.has_method("_apply_locale"):
		_mission_panel.call("_apply_locale")
	if _open:
		_refresh_all(false)


func hints() -> Array:
	var nav := _ui_nav()
	var gamepad: bool = nav != null and bool(nav.call("using_gamepad"))
	if _confirm != null and _confirm.is_open():
		return [
			{"keys": ["D-PAD"] if gamepad else ["↑", "↓"], "label": UiText.t("hints.choose")},
			{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("hints.confirm")},
			{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("hints.cancel")},
		]
	if _hire_modal != null and _hire_modal.is_open():
		return [
			{"keys": ["D-PAD"] if gamepad else ["↑", "↓"], "label": UiText.t("career.youth.hint.scouts")},
			{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.youth.hint.hire")},
			{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("hints.cancel")},
		]
	if _mode == "map_region" or _mode == "map_country" or _mode == "mission":
		return [
			{"keys": ["D-PAD"] if gamepad else ["↑", "↓", "←", "→"], "label": UiText.t("hints.select")},
			{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("hints.confirm")},
			{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("hints.back")},
		]
	if _mode == "reports":
		return [
			{"keys": ["D-PAD"] if gamepad else ["↑", "↓", "←", "→"], "label": UiText.t("career.youth.hint.reports")},
			{"keys": ["LB", "RB"] if gamepad else ["Q", "E"], "label": UiText.t("career.youth.hint.scouts_reports")},
			{"keys": ["X"], "label": UiText.t("career.youth.hint.scout_filter")},
			{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.youth.hint.actions")},
			{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("hints.back")},
		]
	return [
		{"keys": ["D-PAD"] if gamepad else ["←", "→"], "label": UiText.t("career.youth.hint.scouts")},
		{"keys": ["LB", "RB"] if gamepad else ["Q", "E"], "label": UiText.t("career.youth.hint.scouts_reports")},
		{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.youth.hint.actions")},
		{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("hints.back")},
	]


func status() -> String:
	return _status


func status_error() -> bool:
	return _status_error


# Test seams -----------------------------------------------------------------

func mode() -> String:
	return _mode


func scout_filter() -> String:
	return _scout_filter


func pos_filter() -> String:
	return _pos_filter


func report_player_ids() -> Array:
	var out: Array = []
	for rep in _filtered_reports:
		out.append(str((rep as Dictionary).get("player_id", "")))
	return out


func selected_player_id() -> String:
	return _selected_player_id


func switch_top_tab(tab_id: String) -> void:
	if _transitioning or (tab_id != "scouts" and tab_id != "reports"):
		return
	if tab_id == _mode:
		return
	var prev_idx := TOP_IDS.find(_mode)
	var next_idx := TOP_IDS.find(tab_id)
	var dir := signi(next_idx - prev_idx) if prev_idx >= 0 else 0
	_top_tabs.select_tab(next_idx, false)
	_transition_mode(tab_id, dir, func() -> void:
		_status = ""
		_status_error = false
		if _mode == "reports":
			CareerYouthScouting.acknowledge_reports(career, _scout_filter)
			changed.emit(), true)


func cycle_scout_filter() -> void:
	var scouts: Array = _snapshot.get("scouts", [])
	var ids: Array[String] = [""]
	for s in scouts:
		if s is Dictionary:
			ids.append(str(s.get("id", "")))
	# Include scouts present only on reports (e.g. dismissed scouts).
	for rep in _snapshot.get("reports", []):
		if rep is Dictionary:
			var sid := str(rep.get("scout_id", ""))
			if not sid.is_empty() and not ids.has(sid):
				ids.append(sid)
	var cur := ids.find(_scout_filter)
	_scout_filter = ids[posmod(cur + 1, ids.size())]
	_selected_player_id = ""
	_refresh_reports()
	focus_initial()


func open_hire_modal() -> void:
	if _hire_modal == null or career == null:
		return
	var candidates: Array = _snapshot.get("candidates", [])
	var bal := CareerFinances.transfer_budget(career)
	_hire_modal.setup_candidates(candidates, bal, UiText.t("career.youth.hire_title"))
	_hire_modal.open()
	state_changed.emit()


func begin_assignment(scout_id: String) -> void:
	_transition_mode("map_region", 1, func() -> void:
		_assign_scout_id = scout_id
		var regions: Array = _snapshot.get("regions", [])
		_region_id = str((regions[0] as Dictionary).get("id", "")) if not regions.is_empty() else ""
		_country_id = "")


func trigger_report_action(action_id: String) -> void:
	_on_report_action(action_id)


# Build ----------------------------------------------------------------------

func _build() -> void:
	_top_tabs = UiTabBar.new()
	_top_tabs.name = "YouthScoutTabs"
	add_child(_top_tabs)
	_top_tabs.setup(_top_tab_labels())
	_top_tabs.fit_width()
	_top_tabs.tab_selected.connect(func(idx: int) -> void:
		if idx >= 0 and idx < TOP_IDS.size():
			switch_top_tab(TOP_IDS[idx]))

	_body = Control.new()
	_body.name = "Body"
	add_child(_body)

	# --- Scouts body (3 full-width scout / empty slot tiles) ---
	_scouts_root = Control.new()
	_scouts_root.name = "ScoutsRoot"
	_body.add_child(_scouts_root)

	_slots_grid = Control.new()
	_slots_grid.name = "SlotsGrid"
	_scouts_root.add_child(_slots_grid)

	# --- Reports body ---
	_reports_root = Control.new()
	_reports_root.name = "ReportsRoot"
	_reports_root.visible = false
	_body.add_child(_reports_root)

	_reports_left = _make_tile_panel("ReportsFeed")
	_reports_root.add_child(_reports_left)

	_pos_tabs = UiTabBar.new()
	_pos_tabs.name = "PosTabs"
	_pos_tabs.setup(_pos_tab_labels())
	_pos_tabs.tab_selected.connect(func(idx: int) -> void:
		if idx >= 0 and idx < POS_IDS.size():
			_pos_filter = POS_IDS[idx]
			_selected_player_id = ""
			_refresh_reports()
			focus_initial())
	_reports_left.add_child(_pos_tabs)

	_scout_filter_btn = Button.new()
	_scout_filter_btn.focus_mode = Control.FOCUS_NONE
	_scout_filter_btn.add_theme_font_override(&"font", UiTheme.inter(700))
	_scout_filter_btn.add_theme_font_size_override(&"font_size", 14)
	var fbox := StyleBoxFlat.new()
	fbox.bg_color = Color(UiTokens.INK, 0.08)
	fbox.content_margin_left = 10.0
	fbox.content_margin_right = 10.0
	_scout_filter_btn.add_theme_stylebox_override(&"normal", fbox)
	_scout_filter_btn.add_theme_stylebox_override(&"hover", fbox)
	_scout_filter_btn.add_theme_stylebox_override(&"pressed", fbox)
	_scout_filter_btn.add_theme_color_override(&"font_color", UiTokens.INK)
	_scout_filter_btn.pressed.connect(cycle_scout_filter)
	_reports_left.add_child(_scout_filter_btn)

	_rep_scroll = ScrollContainer.new()
	_rep_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_reports_left.add_child(_rep_scroll)

	_rep_grid = GridContainer.new()
	_rep_grid.columns = 2
	_rep_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rep_grid.add_theme_constant_override(&"h_separation", 8)
	_rep_grid.add_theme_constant_override(&"v_separation", 8)
	_rep_scroll.add_child(_rep_grid)

	_rep_empty = Label.new()
	_rep_empty.text = UiText.t("career.youth.reports.empty")
	_rep_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_rep_empty.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_rep_empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_rep_empty.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rep_empty.add_theme_font_override(&"font", UiTheme.inter(500))
	_rep_empty.add_theme_font_size_override(&"font_size", 16)
	_rep_empty.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_reports_left.add_child(_rep_empty)

	_rep_pane = CareerPlayerPane.new()
	_rep_pane.name = "ReportPane"
	_reports_root.add_child(_rep_pane)

	# --- Map & Mission ---
	_map_panel = CareerScoutMapPanel.new()
	_map_panel.name = "YouthMap"
	_map_panel.country_prompt = UiText.t("career.youth.map.prompt")
	_map_panel.confirm_label = UiText.t("career.youth.map.next")
	_map_panel.dim_existing_networks = false
	_map_panel.visible = false
	_map_panel.region_focused.connect(func(rid: String) -> void:
		_region_id = rid
		_sync_map())
	_map_panel.region_selected.connect(func(rid: String) -> void:
		_region_id = rid
		_enter_country_step())
	_map_panel.country_focused.connect(func(cid: String) -> void:
		_country_id = cid
		_sync_map())
	_map_panel.country_selected.connect(func(cid: String) -> void:
		_country_id = cid
		_enter_mission_step())
	_map_panel.next_requested.connect(func() -> void:
		if _mode == "map_region":
			_enter_country_step()
		elif _mode == "map_country":
			_enter_mission_step())
	_body.add_child(_map_panel)

	_mission_panel = CareerYouthMissionPanel.new()
	_mission_panel.name = "YouthMission"
	_mission_panel.visible = false
	_mission_panel.confirmed.connect(_on_mission_confirmed)
	_mission_panel.back_requested.connect(func() -> void:
		_transition_mode("map_country", -1))
	_body.add_child(_mission_panel)

	# --- Modals ---
	_hire_modal = CareerScoutHireModal.new()
	_hire_modal.name = "HireModal"
	add_child(_hire_modal)
	_hire_modal.hire_requested.connect(_on_hire_selected)
	_hire_modal.closed.connect(func() -> void: focus_initial())

	_scout_action_modal = CareerScoutingModal.new()
	_scout_action_modal.name = "ScoutActionsModal"
	add_child(_scout_action_modal)
	_scout_action_modal.action_chosen.connect(_on_scout_action)
	_scout_action_modal.closed.connect(_on_scout_modal_closed)

	_rep_action_modal = CareerScoutingModal.new()
	_rep_action_modal.name = "ReportActionsModal"
	add_child(_rep_action_modal)
	_rep_action_modal.action_chosen.connect(_on_report_action)
	_rep_action_modal.closed.connect(func() -> void: focus_initial())

	_confirm = UI_MODAL.new()
	_confirm.name = "DismissConfirm"
	add_child(_confirm)
	_confirm.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm.action_chosen.connect(_on_confirm_action)
	_confirm.closed.connect(_on_confirm_closed)


func _make_tile_panel(panel_name: String) -> Panel:
	var panel := Panel.new()
	panel.name = panel_name
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.TILE
	box.shadow_color = UiTokens.SHADOW
	box.shadow_size = 32
	box.shadow_offset = Vector2(0.0, 24.0)
	panel.add_theme_stylebox_override(&"panel", box)
	return panel


# Layout ---------------------------------------------------------------------

func _layout() -> void:
	if _top_tabs == null or size.x <= 0.0 or size.y <= 0.0:
		return
	var show_tabs := _mode == "scouts" or _mode == "reports"
	_top_tabs.visible = show_tabs
	_top_tabs.position = Vector2.ZERO

	var top := (TAB_H + GAP) if show_tabs else 0.0
	var bh := maxf(120.0, size.y - top)
	_body.position = Vector2(0.0, top)
	_body.size = Vector2(size.x, bh)

	_scouts_root.position = Vector2.ZERO
	_scouts_root.size = _body.size
	_slots_grid.position = Vector2.ZERO
	_slots_grid.size = _body.size
	_layout_slot_tiles()

	_reports_root.position = Vector2.ZERO
	_reports_root.size = _body.size
	var r_left_w := floorf((size.x - GAP) * 0.54)
	var r_right_w := size.x - GAP - r_left_w
	_reports_left.position = Vector2.ZERO
	_reports_left.size = Vector2(r_left_w, bh)
	_pos_tabs.position = Vector2(0.0, 0.0)
	_pos_tabs.fit_width(true)
	_scout_filter_btn.position = Vector2(r_left_w - PAD - 190.0, 10.0)
	_scout_filter_btn.size = Vector2(190.0, 32.0)
	var list_top := TAB_H + 8.0
	_rep_scroll.position = Vector2(PAD, list_top)
	_rep_scroll.size = Vector2(r_left_w - PAD * 2.0, maxf(60.0, bh - list_top - PAD))
	_rep_empty.position = _rep_scroll.position
	_rep_empty.size = _rep_scroll.size
	_rep_pane.position = Vector2(r_left_w + GAP, 0.0)
	_rep_pane.size = Vector2(r_right_w, bh)

	_map_panel.position = Vector2.ZERO
	_map_panel.size = _body.size
	_mission_panel.position = Vector2.ZERO
	_mission_panel.size = _body.size


# Refresh --------------------------------------------------------------------

func _refresh_all(animate_tabs := false) -> void:
	if career == null or catalog == null or _top_tabs == null:
		return
	_snapshot = CareerYouthScouting.snapshot(career, catalog)
	var unread := int(_snapshot.get("unread", 0))
	if unread != _last_badge:
		_last_badge = unread
		_top_tabs.set_badge(0, 0)
		_top_tabs.set_badge(1, unread)
		_top_tabs.fit_width(animate_tabs)
	if _mode == "scouts" or _mode == "reports":
		var tidx := 0 if _mode == "scouts" else 1
		if _top_tabs.get_active_tab() != tidx:
			_top_tabs.select_tab(tidx, false)

	_scouts_root.visible = _mode == "scouts"
	_reports_root.visible = _mode == "reports"
	_map_panel.visible = _mode == "map_region" or _mode == "map_country"
	_mission_panel.visible = _mode == "mission"

	if _mode == "scouts":
		_refresh_scouts()
	elif _mode == "reports":
		_refresh_reports()
	elif _mode == "map_region" or _mode == "map_country":
		_sync_map()
	elif _mode == "mission":
		_sync_mission()
	_layout()
	state_changed.emit()


func _transition_mode(next_mode: String, direction := 0, before_refresh: Callable = Callable(),
		animate_tabs := false) -> void:
	if _transitioning:
		return
	var tr := get_node_or_null("/root/UiTransition")
	var instant: bool = tr != null and bool(tr.get("instant"))
	var apply := func() -> void:
		_mode = next_mode
		if before_refresh.is_valid():
			before_refresh.call()
		_refresh_all(animate_tabs)
	if instant or _body == null or not is_inside_tree():
		apply.call()
		focus_initial()
		return
	_transitioning = true
	if _body_tween != null:
		_body_tween.kill()
	_body.pivot_offset = _body.size * 0.5
	var out := create_tween().set_parallel(true)
	out.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	out.tween_property(_body, "modulate:a", 0.0, UiTokens.SCREEN_OUT)
	out.tween_property(_body, "scale", Vector2(0.975, 0.975), UiTokens.SCREEN_OUT)
	_body_tween = out
	out.finished.connect(func() -> void:
		if not _open:
			_transitioning = false
			return
		apply.call()
		focus_initial()
		var target_pos := _body.position
		_body.pivot_offset = _body.size * 0.5
		if direction != 0:
			_body.position = target_pos + Vector2(28.0 * float(direction), 0.0)
		_body.modulate.a = 0.0
		_body.scale = Vector2(0.975, 0.975)
		var enter := create_tween().set_parallel(true)
		enter.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		if direction != 0:
			enter.tween_property(_body, "position", target_pos, UiTokens.SCREEN_IN)
		enter.tween_property(_body, "modulate:a", 1.0, UiTokens.SCREEN_IN)
		enter.tween_property(_body, "scale", Vector2.ONE, UiTokens.SCREEN_IN)
		_body_tween = enter
		enter.finished.connect(func() -> void:
			_transitioning = false))


func _refresh_scouts() -> void:
	for node in _slot_nodes:
		_slots_grid.remove_child(node)
		node.queue_free()
	_slot_nodes.clear()

	var scouts: Array = _snapshot.get("scouts", [])
	for slot_idx in range(CareerYouthScouting.MAX_YOUTH_SCOUTS):
		if slot_idx < scouts.size():
			var scout: Dictionary = scouts[slot_idx]
			var card := YouthScoutCard.new()
			_slots_grid.add_child(card)
			var m = scout.get("mission")
			var rep_count := int(scout.get("reports_count", 0))
			var title_txt := UiText.t("career.youth.scout.available")
			var detail_txt := UiText.t("career.youth.scout.ready_assign")
			var sub_txt := "" if rep_count == 0 else UiText.plural("career.youth.scout.reports_ready", rep_count)
			if m is Dictionary:
				title_txt = UiText.upper(UiText.country(str(m.get("country_name", ""))))
				detail_txt = UiText.t("career.youth.scout.mission_progress", {
					"archetype": _archetype_label(str(m.get("archetype", "any"))),
					"sent": int(m.get("reports_sent", 0)),
					"total": int(m.get("duration_months", 3)),
				})
				sub_txt = UiText.t("career.youth.scout.next_report", {
					"date": CareerInboxView.date_label(str(m.get("next_report_at", ""))),
				})
			card.setup(scout, title_txt, detail_txt, sub_txt)
			card.set_selected(slot_idx == _selected_slot)
			var idx := slot_idx
			card.focus_entered.connect(func() -> void:
				_selected_slot = idx
				_update_slot_selection())
			card.pressed.connect(func(_sid: String) -> void:
				_selected_slot = idx
				_update_slot_selection()
				_open_scout_action_modal(idx))
			_slot_nodes.append(card)
		else:
			var empty := YouthEmptySlot.new()
			_slots_grid.add_child(empty)
			var idx := slot_idx
			empty.focus_entered.connect(func() -> void:
				_selected_slot = idx
				_update_slot_selection())
			empty.pressed.connect(func() -> void:
				_selected_slot = idx
				open_hire_modal())
			_slot_nodes.append(empty)
	_layout_slot_tiles()


func _layout_slot_tiles() -> void:
	if _slots_grid == null or _slots_grid.size.x <= 0.0 or _slots_grid.size.y <= 0.0:
		return
	var count := maxi(1, _slot_nodes.size())
	var gap := 12.0
	var tile_w := (_slots_grid.size.x - gap * float(count - 1)) / float(count)
	var tile_h := _slots_grid.size.y
	for i in range(_slot_nodes.size()):
		var rect := Rect2(float(i) * (tile_w + gap), 0.0, tile_w, tile_h)
		var push := UiTileMotion.grid_push(rect, _slots_grid.size)
		UiTileMotion.set_base_rect(_slot_nodes[i], rect, push, _slot_nodes[i].has_focus())


func _update_slot_selection() -> void:
	for i in range(_slot_nodes.size()):
		if _slot_nodes[i] is YouthScoutCard:
			(_slot_nodes[i] as YouthScoutCard).set_selected(i == _selected_slot)


func _open_scout_action_modal(slot_idx: int) -> void:
	if _modal_open() or _scout_action_modal == null:
		return
	var scouts: Array = _snapshot.get("scouts", [])
	if slot_idx < 0 or slot_idx >= scouts.size():
		open_hire_modal()
		return
	var scout: Dictionary = scouts[slot_idx]
	var nav := _ui_nav()
	var gamepad: bool = nav != null and bool(nav.call("using_gamepad"))
	var ok_key := "A" if gamepad else "ENTER"
	var back_key := "B" if gamepad else "ESC"
	var m = scout.get("mission")
	var status_line := UiText.t("career.youth.scout.available_line")
	if m is Dictionary:
		status_line = UiText.t("career.youth.scout.scouting_line", {
			"country": UiText.country(str(m.get("country_name", ""))),
			"archetype": _archetype_label(str(m.get("archetype", "any"))),
			"sent": int(m.get("reports_sent", 0)),
			"total": int(m.get("duration_months", 3)),
		})
	var subtitle := UiText.t("career.youth.scout.modal_sub", {
		"nat": UiText.country(str(scout.get("nationality", ""))),
		"exp": int(scout.get("experience", 1)),
		"judg": int(scout.get("judgement", 1)),
		"status": status_line,
	})
	var rows: Array = []
	if m is Dictionary:
		rows.append({"id": "recall", "label": UiText.t("career.actions.recall_scout"), "ticket": ok_key, "enabled": true})
	else:
		rows.append({"id": "assign", "label": UiText.t("career.youth.scout.send_assign"), "ticket": UiText.t("career.youth.mission.free"), "enabled": true})
	var rep_count := int(scout.get("reports_count", 0))
	rows.append({
		"id": "reports",
		"label": UiText.t("career.youth.scout.view_reports", {"count": rep_count}),
		"ticket": ok_key if rep_count > 0 else UiText.t("career.youth.scout.empty"),
		"enabled": rep_count > 0,
	})
	rows.append({"id": "dismiss", "label": UiText.t("career.youth.scout.dismiss"), "ticket": ok_key, "enabled": true})
	rows.append({"id": "cancel", "label": UiText.t("common.cancel"), "ticket": back_key, "enabled": true})
	var s_name := str(scout.get("name", ""))
	if s_name.is_empty():
		s_name = UiText.t("career.youth.scout.fallback_name")
	_scout_action_modal.setup(s_name, subtitle, rows)
	_scout_action_modal.open()
	state_changed.emit()


func _on_scout_modal_closed() -> void:
	if _opening_confirm:
		return
	focus_initial()


func _refresh_reports() -> void:
	var all_reports: Array = _snapshot.get("reports", [])
	_filtered_reports = []
	for rep in all_reports:
		if not (rep is Dictionary):
			continue
		if not _scout_filter.is_empty() and str(rep.get("scout_id", "")) != _scout_filter:
			continue
		var p: Dictionary = rep.get("player", {})
		if _pos_filter != "all" and str(p.get("position_group", "")) != _pos_filter:
			continue
		_filtered_reports.append(rep)

	var pidx := maxi(0, POS_IDS.find(_pos_filter))
	if _pos_tabs.get_active_tab() != pidx:
		_pos_tabs.select_tab(pidx, false)
	_scout_filter_btn.text = _scout_filter_label()

	for card in _rep_cards:
		_rep_grid.remove_child(card)
		card.queue_free()
	_rep_cards.clear()

	if _find_report(_selected_player_id).is_empty():
		_selected_player_id = str((_filtered_reports[0] as Dictionary).get("player_id", "")) \
			if not _filtered_reports.is_empty() else ""

	for rep in _filtered_reports:
		var p: Dictionary = rep.get("player", {})
		var status := str(rep.get("status", "available"))
		var poached := status == "poached"
		var chips: Array = []
		if poached:
			var poached_club := str(rep.get("poached_by_club_name", ""))
			chips.append(UiText.t("career.youth.chip.signed_by", {
				"club": UiText.ltr_isolate(UiText.upper(poached_club)) if not poached_club.is_empty() else UiText.t("career.youth.fallback_club"),
			}))
		var card := CareerPlayerCard.new()
		card.custom_minimum_size.y = CARD_H
		_rep_grid.add_child(card)
		card.setup(p, {
			"rail": not bool(rep.get("acknowledged", false)),
			"ovr_text": str(p.get("ovr_text", "")),
			"pot_text": str(p.get("pot_text", "")),
			"custom_chips": chips,
			"dimmed": poached,
			"show_flag": true,
		})
		card.focus_entered.connect(func() -> void:
			if _selected_player_id != card.player_id():
				_selected_player_id = card.player_id()
				_refresh_report_detail())
		card.pressed.connect(func(pid: String) -> void:
			_selected_player_id = pid
			_refresh_report_detail()
			_open_report_action_modal())
		_rep_cards.append(card)

	var empty := _filtered_reports.is_empty()
	_rep_grid.visible = not empty
	_rep_empty.visible = empty
	_refresh_report_detail()


func _refresh_report_detail() -> void:
	for card in _rep_cards:
		card.set_selected(card.player_id() == _selected_player_id)
	var rep := _find_report(_selected_player_id)
	if rep.is_empty():
		_rep_pane.visible = false
		return
	_rep_pane.visible = true
	var p: Dictionary = rep.get("player", {})
	var poached := str(rep.get("status", "available")) == "poached"
	var chips: Array = []
	if poached:
		chips.append("SIGNED BY %s" % str(rep.get("poached_by_club_name", "CLUB")).to_upper())
	_rep_pane.setup(p, {
		"mode": "youth_report",
		"custom_chips": chips,
		"show_actions": false,
	})


func _open_report_action_modal() -> void:
	if _modal_open():
		return
	var rep := _find_report(_selected_player_id)
	if rep.is_empty() or _rep_action_modal == null:
		return
	var p: Dictionary = rep.get("player", {})
	var poached := str(rep.get("status", "available")) == "poached"
	var nav := _ui_nav()
	var gamepad: bool = nav != null and bool(nav.call("using_gamepad"))
	var ok_key := "A" if gamepad else "ENTER"
	var back_key := "B" if gamepad else "ESC"
	var pos := UiText.pos(CareerPlayerCard.position_code(
		str(p.get("position", "")), str(p.get("position_group", ""))))
	var nat_raw := str(p.get("nationality", ""))
	var nat := UiText.country(nat_raw) if not nat_raw.is_empty() else ""
	var subtitle := UiText.t("career.youth.modal_sub_nat", {
		"pos": pos, "nat": nat, "age": int(p.get("age", 0)),
		"ovr": str(p.get("ovr_text", "?")), "pot": str(p.get("pot_text", "?")),
	}) if not nat.is_empty() else UiText.t("career.youth.modal_sub", {
		"pos": pos, "age": int(p.get("age", 0)),
		"ovr": str(p.get("ovr_text", "?")), "pot": str(p.get("pot_text", "?")),
	})
	var rows: Array = []
	if poached:
		rows.append({
			"id": "reject",
			"label": UiText.t("career.youth.report.remove"),
			"ticket": ok_key,
			"enabled": true,
		})
	else:
		var academy_summary := CareerYouthAcademy.summary(career, catalog)
		var full := int(academy_summary.get("count", 0)) >= CareerYouthAcademy.MAX_ACADEMY_PLAYERS
		var budget_ok := CareerSquad.wage_fund_ok(career, "", CareerYouthAcademy.YOUTH_WEEKLY_WAGE)
		var sign_enabled := not full and budget_ok
		var sign_reason := UiText.t("career.youth.report.academy_full") if full \
			else ("" if budget_ok else UiText.t("career.academy.reason.insufficient_budget"))
		rows.append({
			"id": "sign",
			"label": UiText.t("career.youth.report.sign", {
				"wage": UiText.format_money(CareerYouthAcademy.YOUTH_WEEKLY_WAGE, true),
			}),
			"ticket": ok_key if sign_enabled else sign_reason,
			"enabled": sign_enabled,
		})
		rows.append({
			"id": "reject",
			"label": UiText.t("career.youth.report.reject"),
			"ticket": ok_key,
			"enabled": true,
		})
	rows.append({
		"id": "cancel",
		"label": UiText.t("common.cancel"),
		"ticket": back_key,
		"enabled": true,
	})
	var p_name := str(p.get("name", ""))
	if p_name.is_empty():
		p_name = UiText.upper(UiText.t("career.player.youth_prospect"))
	_rep_action_modal.setup(p_name, subtitle, rows)
	_rep_action_modal.open()
	state_changed.emit()


func _sync_map() -> void:
	var regions: Array = _snapshot.get("regions", [])
	var region := _find_region(_region_id)
	if region.is_empty() and not regions.is_empty():
		region = regions[0]
		_region_id = str(region.get("id", ""))
	var country := _find_country(region, _country_id)
	if country.is_empty():
		var clist: Array = region.get("countries", [])
		if not clist.is_empty():
			country = clist[0]
			_country_id = str(country.get("id", ""))
	var step := "country" if _mode == "map_country" else "region"
	_map_panel.setup(step, regions, region, country, [],
		_snapshot.get("scouts", []), _assign_scout_id, [])


func _sync_mission() -> void:
	var scout := _find_scout(_assign_scout_id)
	var region := _find_region(_region_id)
	var country := _find_country(region, _country_id)
	_mission_panel.setup(scout, str(country.get("name", "")))


func _enter_country_step() -> void:
	var region := _find_region(_region_id)
	var clist: Array = region.get("countries", [])
	_country_id = str((clist[0] as Dictionary).get("id", "")) if not clist.is_empty() else ""
	_mode = "map_country"
	_refresh_all()
	focus_initial()


func _enter_mission_step() -> void:
	if _country_id.is_empty():
		return
	_transition_mode("mission", 1)


# Actions --------------------------------------------------------------------

func _on_scout_action(action_id: String) -> void:
	if action_id == "cancel":
		if _scout_action_modal != null and _scout_action_modal.is_open():
			_scout_action_modal.close()
		return
	var scouts: Array = _snapshot.get("scouts", [])
	if action_id == "hire":
		if _scout_action_modal != null and _scout_action_modal.is_open():
			_scout_action_modal.close()
		open_hire_modal()
		return
	if _selected_slot >= scouts.size():
		return
	var scout: Dictionary = scouts[_selected_slot]
	var sid := str(scout.get("id", ""))
	match action_id:
		"assign":
			_opening_confirm = true
			if _scout_action_modal != null and _scout_action_modal.is_open():
				_scout_action_modal.close()
			_opening_confirm = false
			begin_assignment(sid)
		"recall":
			if _scout_action_modal != null and _scout_action_modal.is_open():
				_scout_action_modal.close()
			var res := CareerYouthScouting.recall(career, sid)
			if not bool(res.get("ok", false)):
				_set_status(UiText.resolve_record(res, "error"), true)
				return
			_set_status(UiText.t("career.youth.status.recalled"), false)
			_refresh_all(false)
			focus_initial()
			changed.emit()
		"reports":
			_opening_confirm = true
			if _scout_action_modal != null and _scout_action_modal.is_open():
				_scout_action_modal.close()
			_opening_confirm = false
			_scout_filter = sid
			switch_top_tab("reports")
		"dismiss":
			_pending_dismiss_id = sid
			_opening_confirm = true
			if _scout_action_modal != null and _scout_action_modal.is_open():
				_scout_action_modal.close()
			_opening_confirm = false
			UiModalShell.host_overlay(_confirm)
			var nav := _ui_nav()
			var gp: bool = nav != null and bool(nav.call("using_gamepad"))
			_confirm_armed = false
			var s_name := str(scout.get("name", ""))
			if s_name.is_empty():
				s_name = UiText.t("career.youth.this_scout")
			_confirm.open(
				UiText.t("career.youth.dismiss_confirm", {"scout": UiText.ltr_isolate(s_name)}),
				[
					{"id": "confirm", "label": UiText.t("career.youth.dismiss_btn"), "key": "A" if gp else "ENTER"},
					{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": "B" if gp else "ESC"},
				])
			if nav != null:
				nav.push_modal(_confirm)
			call_deferred("_arm_confirm")
			state_changed.emit()


func _on_hire_selected(candidate_id: String) -> void:
	_hire_modal.close()
	var res := CareerYouthScouting.hire(career, candidate_id)
	if not bool(res.get("ok", false)):
		var err := UiText.resolve_record(res, "error")
		_set_status(err if not err.is_empty() else UiText.t("career.youth.err.hire_failed"), true)
		focus_initial()
		return
	_set_status(UiText.t("career.youth.status.hired"), false)
	_refresh_all(false)
	focus_initial()
	changed.emit()


func _on_confirm_action(id: String) -> void:
	var target_id := _pending_dismiss_id
	_pending_dismiss_id = ""
	_confirm.close()
	if id == "confirm" and not target_id.is_empty():
		var res := CareerYouthScouting.dismiss(career, target_id)
		if not bool(res.get("ok", false)):
			_set_status(UiText.resolve_record(res, "error"), true)
		else:
			_set_status(UiText.t("career.youth.status.dismissed"), false)
			_selected_slot = maxi(0, _selected_slot - 1)
			_refresh_all(false)
			changed.emit()
	focus_initial()


func _on_confirm_closed() -> void:
	_confirm_armed = false
	var nav := _ui_nav()
	if nav != null:
		nav.pop_modal(_confirm)
	_pending_dismiss_id = ""
	focus_initial()
	state_changed.emit()


func _arm_confirm() -> void:
	if _confirm != null and _confirm.is_open():
		_confirm_armed = true


func _on_mission_confirmed(archetype: String, duration_months: int) -> void:
	var res := CareerYouthScouting.assign_mission(career, catalog, _assign_scout_id,
		_region_id, _country_id, archetype, duration_months)
	if not bool(res.get("ok", false)):
		var err := UiText.resolve_record(res, "error")
		_set_status(err if not err.is_empty() else UiText.t("career.youth.err.mission_failed"), true)
		return
	_set_status(UiText.t("career.youth.status.assigned", {"months": duration_months}), false)
	_transition_mode("scouts", -1, func() -> void: changed.emit())


func _on_report_action(action_id: String) -> void:
	if _rep_action_modal != null and _rep_action_modal.is_open():
		_rep_action_modal.close()
	if action_id == "cancel" or _selected_player_id.is_empty():
		return
	if action_id == "sign":
		var res := CareerYouthAcademy.sign_to_academy(career, catalog, _selected_player_id)
		if not bool(res.get("ok", false)):
			var err := UiText.resolve_record(res, "error")
			_set_status(err if not err.is_empty() else UiText.t("career.youth.err.sign_failed"), true)
			return
		_set_status(UiText.t("career.youth.status.signed", {
			"wage": UiText.format_money(CareerYouthAcademy.YOUTH_WEEKLY_WAGE, true),
		}), false)
		_selected_player_id = ""
		_refresh_all(false)
		focus_initial()
		changed.emit()
	elif action_id == "reject":
		var res := CareerYouthScouting.reject_report(career, _selected_player_id)
		if not bool(res.get("ok", false)):
			_set_status(UiText.resolve_record(res, "error"), true)
			return
		_set_status(UiText.t("career.youth.status.removed"), false)
		_selected_player_id = ""
		_refresh_all(false)
		focus_initial()
		changed.emit()


# Input ----------------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _ui_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.confirmed.connect(_on_nav_confirmed)
	nav.cancelled.connect(_on_nav_cancelled)
	nav.tab_previous.connect(_on_tab_step.bind(-1))
	nav.tab_next.connect(_on_tab_step.bind(1))


func _modal_open() -> bool:
	return _transitioning \
		or (_hire_modal != null and _hire_modal.is_open()) \
		or (_scout_action_modal != null and _scout_action_modal.is_open()) \
		or (_rep_action_modal != null and _rep_action_modal.is_open()) \
		or (_confirm != null and _confirm.is_open())


func _on_tab_step(delta: int) -> void:
	if not _open or not is_visible_in_tree() or _modal_open():
		return
	if _mode == "scouts" or _mode == "reports":
		var idx := posmod(TOP_IDS.find(_mode) + delta, TOP_IDS.size())
		switch_top_tab(TOP_IDS[idx])


func _on_nav_moved(direction: Vector2i) -> void:
	if _confirm != null and _confirm.is_open():
		if _confirm_armed:
			_confirm.move_focus(direction)
		return
	if not _open or not is_visible_in_tree() or _modal_open():
		return
	if _mode == "mission":
		_mission_panel.handle_moved(direction)
		return
	if _mode == "map_region" or _mode == "map_country":
		_handle_map_move(direction)
		return
	if _mode == "scouts":
		_handle_scouts_move(direction)
		return
	if _mode == "reports":
		_handle_reports_move(direction)


func _handle_scouts_move(direction: Vector2i) -> void:
	if direction == Vector2i.LEFT and _selected_slot > 0:
		_selected_slot -= 1
		_slot_nodes[_selected_slot].grab_focus()
	elif direction == Vector2i.RIGHT and _selected_slot + 1 < _slot_nodes.size():
		_selected_slot += 1
		_slot_nodes[_selected_slot].grab_focus()


func _handle_reports_move(direction: Vector2i) -> void:
	if _rep_cards.is_empty():
		if direction == Vector2i.LEFT or direction == Vector2i.RIGHT:
			var p_idx := posmod(POS_IDS.find(_pos_filter) + (1 if direction == Vector2i.RIGHT else -1),
				POS_IDS.size())
			_pos_filter = POS_IDS[p_idx]
			_refresh_reports()
		return
	var cur := -1
	for i in range(_rep_cards.size()):
		if _rep_cards[i].player_id() == _selected_player_id:
			cur = i
			break
	if cur < 0:
		cur = 0
	var next := cur
	match direction:
		Vector2i.LEFT:
			if cur % 2 > 0:
				next = cur - 1
		Vector2i.RIGHT:
			if cur % 2 == 0 and cur + 1 < _rep_cards.size():
				next = cur + 1
		Vector2i.UP:
			if cur >= 2:
				next = cur - 2
		Vector2i.DOWN:
			if cur + 2 < _rep_cards.size():
				next = cur + 2
	if next != cur:
		_rep_cards[next].grab_focus()
		_rep_scroll.ensure_control_visible(_rep_cards[next])


func _handle_map_move(direction: Vector2i) -> void:
	var nodes := _map_panel.map_nodes()
	var rows := _map_panel.side_rows()
	var next_btn := _map_panel.next_button()
	var owner := get_viewport().gui_get_focus_owner()
	if owner == next_btn:
		if direction == Vector2i.UP and not rows.is_empty():
			rows[-1].grab_focus()
		elif direction == Vector2i.LEFT or direction == Vector2i.UP:
			var back := _map_panel.node_for_id(_region_id if _mode == "map_region" else _country_id)
			if back != null:
				back.grab_focus()
		return
	var ridx := rows.find(owner)
	if ridx >= 0:
		if direction == Vector2i.UP and ridx > 0:
			rows[ridx - 1].grab_focus()
		elif direction == Vector2i.DOWN:
			if ridx + 1 < rows.size():
				rows[ridx + 1].grab_focus()
			elif next_btn != null:
				next_btn.grab_focus()
		elif direction == Vector2i.LEFT:
			var back := _map_panel.node_for_id(_region_id if _mode == "map_region" else _country_id)
			if back != null:
				back.grab_focus()
		return
	if nodes.is_empty():
		return
	if not nodes.has(owner):
		nodes[0].grab_focus()
		return
	var target := _map_panel.nearest_node(owner, direction)
	if target != null:
		target.grab_focus()
		return
	if direction == Vector2i.RIGHT:
		if not rows.is_empty():
			rows[0].grab_focus()
		elif next_btn != null:
			next_btn.grab_focus()


func _on_nav_confirmed() -> void:
	if _confirm != null and _confirm.is_open():
		if _confirm_armed:
			_confirm.activate_focused()
		return
	if not _open or not is_visible_in_tree() or _modal_open():
		return
	if _mode == "mission":
		_mission_panel.handle_confirmed()
		return
	if _mode == "map_region":
		_enter_country_step()
		return
	if _mode == "map_country":
		_enter_mission_step()
		return
	if _mode == "scouts":
		var scouts: Array = _snapshot.get("scouts", [])
		if _selected_slot >= scouts.size():
			open_hire_modal()
		else:
			_open_scout_action_modal(_selected_slot)
		return
	if _mode == "reports":
		if not _selected_player_id.is_empty():
			_open_report_action_modal()


func _on_nav_cancelled() -> void:
	if _confirm != null and _confirm.is_open():
		if _confirm_armed:
			_confirm.close()
		return
	if not _open or not is_visible_in_tree() or _modal_open():
		return
	if _mode == "mission":
		_transition_mode("map_country", -1)
		return
	if _mode == "map_country":
		_mode = "map_region"
		_refresh_all(false)
		focus_initial()
		return
	if _mode == "map_region":
		_transition_mode("scouts", -1)
		return
	closed.emit()


func _input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree() or _modal_open():
		return
	if event is InputEventKey:
		var key := event as InputEventKey
		if not key.pressed or key.echo:
			return
		var code := key.physical_keycode if key.physical_keycode != KEY_NONE else key.keycode
		if (_mode == "scouts" or _mode == "reports"):
			if code == KEY_Q:
				get_viewport().set_input_as_handled()
				_on_tab_step(-1)
				return
			if code == KEY_E:
				get_viewport().set_input_as_handled()
				_on_tab_step(1)
				return
			if code == KEY_TAB:
				get_viewport().set_input_as_handled()
				_on_tab_step(1)
				return
		if code == KEY_X and _mode == "reports":
			get_viewport().set_input_as_handled()
			cycle_scout_filter()
	elif event is InputEventJoypadButton:
		var btn := event as InputEventJoypadButton
		if btn.pressed and btn.button_index == JOY_BUTTON_X and _mode == "reports":
			get_viewport().set_input_as_handled()
			cycle_scout_filter()


# Helpers --------------------------------------------------------------------

func _scout_filter_label() -> String:
	if _scout_filter.is_empty():
		return UiText.t("career.youth.filter.all")
	for s in _snapshot.get("scouts", []):
		if s is Dictionary and str(s.get("id", "")) == _scout_filter:
			return UiText.t("career.youth.filter.named", {
				"scout": UiText.upper(str(s.get("name", "")).get_slice(" ", 0)),
			})
	for rep in _snapshot.get("reports", []):
		if rep is Dictionary and str(rep.get("scout_id", "")) == _scout_filter:
			return UiText.t("career.youth.filter.named", {
				"scout": UiText.upper(str(rep.get("scout_name", "")).get_slice(" ", 0)),
			})
	return UiText.t("career.youth.filter.filtered")


func _find_report(pid: String) -> Dictionary:
	for rep in _filtered_reports:
		if rep is Dictionary and str(rep.get("player_id", "")) == pid:
			return rep
	return {}


func _find_region(rid: String) -> Dictionary:
	for r in _snapshot.get("regions", []):
		if r is Dictionary and str(r.get("id", "")) == rid:
			return r
	return {}


func _find_country(region: Dictionary, cid: String) -> Dictionary:
	for c in region.get("countries", []):
		if c is Dictionary and str(c.get("id", "")) == cid:
			return c
	return {}


func _find_scout(sid: String) -> Dictionary:
	for s in _snapshot.get("scouts", []):
		if s is Dictionary and str(s.get("id", "")) == sid:
			return s
	return {}


func _set_status(text: String, is_error: bool) -> void:
	_status = text
	_status_error = is_error
	state_changed.emit()


func _ui_nav() -> Node:
	return get_node_or_null("/root/UiNav")


func _set_music_blocked(blocked: bool) -> void:
	var music := get_node_or_null("/root/UiMusic")
	if music == null:
		return
	if blocked:
		music.call("block_shortcuts", self)
	else:
		music.call("unblock_shortcuts", self)
