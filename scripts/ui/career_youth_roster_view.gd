class_name CareerYouthRosterView
extends Control
# YOUTH ACADEMY sub-screen: left 2-column grid of signed academy prospects
# (exact OVR, narrowing POT range, 16+ READY / WANTS PROMOTION chips, S/Y sort)
# and right CareerPlayerPane in mode="youth" with Promote / Release actions.

signal closed
signal changed
signal state_changed

const GAP := 10.0
const PAD := 14.0
const CARD_H := 112.0
const COLUMNS := 2
const SORT_MODES := ["ovr", "pot", "age", "position"]
const SORT_LABELS := {"ovr": "OVR", "pot": "POT", "age": "AGE", "position": "POS"}
const UI_MODAL := preload("res://scripts/ui/ui_modal.gd")

var career: Career
var catalog: TeamCatalog

var _open := false
var _sort := "ovr"
var _players: Array = []
var _selected_id := ""
var _status := ""
var _status_error := false
var _pending_release_id := ""
var _opening_confirm := false
var _confirm_armed := false

var _left: Panel
var _head_title: Label
var _sort_btn: Button
var _scroll: ScrollContainer
var _grid: GridContainer
var _empty: Label
var _cards: Array[CareerPlayerCard] = []

var _right: Control
var _pane: CareerPlayerPane
var _action_modal: CareerScoutingModal
var _confirm


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	_connect_nav()
	_build()
	resized.connect(_layout)
	call_deferred("_layout")
	if _open:
		_refresh()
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
	_selected_id = str(payload.get("player_id", ""))
	_set_music_blocked(true)
	if not is_node_ready():
		return
	_refresh()
	_layout()
	focus_initial()


func close() -> void:
	_open = false
	visible = false
	_set_music_blocked(false)
	if _action_modal != null and _action_modal.is_open():
		_action_modal.close()
	if _confirm != null and _confirm.is_open():
		_confirm.close()
	var focus := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	if focus != null and is_ancestor_of(focus):
		focus.release_focus()


func focus_initial() -> void:
	if not _open or not is_inside_tree():
		return
	for card in _cards:
		if card.player_id() == _selected_id:
			card.grab_focus()
			state_changed.emit()
			return
	if not _cards.is_empty():
		_cards[0].grab_focus()
	state_changed.emit()


func _sort_label(mode: String) -> String:
	var k := "career.youth.sort." + mode
	var txt := UiText._lookup(UiText.locale(), k)
	if txt.is_empty():
		txt = UiText._lookup(UiText.FALLBACK, k)
	return txt if not txt.is_empty() else str(SORT_LABELS.get(mode, "OVR"))


func _apply_locale() -> void:
	if _empty != null:
		_empty.text = UiText.t("career.youth.roster.empty")
	if _pane != null and _pane.has_method("_apply_locale"):
		_pane.call("_apply_locale")
	if _open:
		_refresh()


func hints() -> Array:
	var nav := _ui_nav()
	var gamepad: bool = nav != null and bool(nav.call("using_gamepad"))
	if _modal_open():
		return [
			{"keys": ["D-PAD"] if gamepad else ["↑", "↓"], "label": UiText.t("hints.choose")},
			{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("hints.confirm")},
			{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("hints.cancel")},
		]
	return [
		{"keys": ["D-PAD"] if gamepad else ["↑", "↓", "←", "→"], "label": UiText.t("career.youth.hint.players")},
		{"keys": ["R-STICK"] if gamepad else ["Q", "E"], "label": UiText.t("career.youth.hint.stats")},
		{"keys": ["Y"] if gamepad else ["S"], "label": UiText.t("career.youth.hint.sort")},
		{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.youth.hint.actions")},
		{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("hints.back")},
	]


func status() -> String:
	return _status


func status_error() -> bool:
	return _status_error


# Test seams -----------------------------------------------------------------

func player_ids() -> Array:
	var out: Array = []
	for p in _players:
		out.append(str((p as Dictionary).get("player_id", "")))
	return out


func selected_id() -> String:
	return _selected_id


func sort_mode() -> String:
	return _sort


func cycle_sort() -> void:
	var idx := SORT_MODES.find(_sort)
	_sort = SORT_MODES[posmod(idx + 1, SORT_MODES.size())]
	_refresh()
	focus_initial()


func action_modal() -> CareerScoutingModal:
	return _action_modal


func trigger_action(action_id: String) -> void:
	_on_action_chosen(action_id)


# Build ----------------------------------------------------------------------

func _build() -> void:
	_left = Panel.new()
	_left.name = "RosterList"
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.TILE
	box.shadow_color = UiTokens.SHADOW
	box.shadow_size = 32
	box.shadow_offset = Vector2(0.0, 24.0)
	_left.add_theme_stylebox_override(&"panel", box)
	add_child(_left)

	_head_title = Label.new()
	_head_title.add_theme_font_override(&"font", UiTheme.barlow(800))
	_head_title.add_theme_font_size_override(&"font_size", 22)
	_head_title.add_theme_color_override(&"font_color", UiTokens.INK)
	_left.add_child(_head_title)

	_sort_btn = Button.new()
	_sort_btn.focus_mode = Control.FOCUS_NONE
	_sort_btn.add_theme_font_override(&"font", UiTheme.inter(700))
	_sort_btn.add_theme_font_size_override(&"font_size", 14)
	var sbox := StyleBoxFlat.new()
	sbox.bg_color = Color(UiTokens.INK, 0.08)
	sbox.content_margin_left = 10.0
	sbox.content_margin_right = 10.0
	_sort_btn.add_theme_stylebox_override(&"normal", sbox)
	_sort_btn.add_theme_stylebox_override(&"hover", sbox)
	_sort_btn.add_theme_stylebox_override(&"pressed", sbox)
	_sort_btn.add_theme_color_override(&"font_color", UiTokens.INK)
	_sort_btn.pressed.connect(cycle_sort)
	_left.add_child(_sort_btn)

	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_left.add_child(_scroll)

	_grid = GridContainer.new()
	_grid.columns = COLUMNS
	_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_grid.add_theme_constant_override(&"h_separation", 8)
	_grid.add_theme_constant_override(&"v_separation", 8)
	_scroll.add_child(_grid)

	_empty = Label.new()
	_empty.text = UiText.t("career.youth.roster.empty")
	_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_empty.add_theme_font_override(&"font", UiTheme.inter(500))
	_empty.add_theme_font_size_override(&"font_size", 16)
	_empty.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_left.add_child(_empty)

	_right = Control.new()
	_right.name = "Detail"
	add_child(_right)

	_pane = CareerPlayerPane.new()
	_pane.name = "Pane"
	_right.add_child(_pane)

	_action_modal = CareerScoutingModal.new()
	_action_modal.name = "PlayerActionsModal"
	add_child(_action_modal)
	_action_modal.action_chosen.connect(_on_action_chosen)
	_action_modal.closed.connect(_on_action_modal_closed)

	_confirm = UI_MODAL.new()
	_confirm.name = "ReleaseConfirm"
	add_child(_confirm)
	_confirm.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm.action_chosen.connect(_on_confirm_action)
	_confirm.closed.connect(_on_confirm_closed)


func _layout() -> void:
	if _left == null or size.x <= 0.0 or size.y <= 0.0:
		return
	var left_w := floorf((size.x - GAP) * 0.54)
	var right_w := size.x - GAP - left_w

	_left.position = Vector2.ZERO
	_left.size = Vector2(left_w, size.y)
	_head_title.position = Vector2(PAD, PAD)
	_head_title.size = Vector2(left_w - 190.0, 32.0)
	_sort_btn.position = Vector2(left_w - PAD - 150.0, PAD + 2.0)
	_sort_btn.size = Vector2(150.0, 28.0)

	var list_top := PAD + 42.0
	_scroll.position = Vector2(PAD, list_top)
	_scroll.size = Vector2(left_w - PAD * 2.0, maxf(60.0, size.y - list_top - PAD))
	_empty.position = _scroll.position
	_empty.size = _scroll.size

	_right.position = Vector2(left_w + GAP, 0.0)
	_right.size = Vector2(right_w, size.y)
	_pane.position = Vector2.ZERO
	_pane.size = _right.size


# Refresh --------------------------------------------------------------------

func _refresh() -> void:
	if career == null or catalog == null or _grid == null:
		return
	var snap := CareerYouthAcademy.snapshot(career, catalog)
	_players = (snap.get("players", []) as Array).duplicate()
	_players.sort_custom(_compare_players)

	_head_title.text = UiText.t("career.youth.roster.header", {
		"count": int(snap.get("count", 0)),
		"max": int(snap.get("max", CareerYouthAcademy.MAX_ACADEMY_PLAYERS)),
	})
	_sort_btn.text = UiText.t("career.youth.roster.sort_btn", {"mode": _sort_label(_sort)})

	for card in _cards:
		_grid.remove_child(card)
		card.queue_free()
	_cards.clear()

	if _find_player(_selected_id).is_empty():
		_selected_id = str((_players[0] as Dictionary).get("player_id", "")) \
			if not _players.is_empty() else ""

	for p in _players:
		if not (p is Dictionary):
			continue
		var card := CareerPlayerCard.new()
		card.custom_minimum_size.y = CARD_H
		_grid.add_child(card)
		var chips: Array = []
		if bool(p.get("wants_promotion", false)):
			chips.append(UiText.t("career.youth.chip.wants_promotion"))
		elif bool(p.get("ready_to_promote", false)):
			chips.append(UiText.t("career.youth.chip.ready_16"))
		card.setup(p, {
			"rail": bool(p.get("wants_promotion", false)),
			"ovr_text": str(p.get("ovr_text", "")),
			"pot_text": str(p.get("pot_text", "")),
			"custom_chips": chips,
			"show_flag": true,
		})
		card.pressed.connect(_on_card_pressed)
		card.focus_entered.connect(_on_card_focused.bind(card))
		_cards.append(card)

	var empty := _players.is_empty()
	_grid.visible = not empty
	_empty.visible = empty
	_refresh_detail()
	state_changed.emit()


func _refresh_detail() -> void:
	var player := _find_player(_selected_id)
	for card in _cards:
		card.set_selected(card.player_id() == _selected_id)
	if player.is_empty():
		_pane.visible = false
		return
	_pane.visible = true
	var chips: Array = []
	if bool(player.get("wants_promotion", false)):
		chips.append(UiText.t("career.youth.chip.wants_promotion"))
	elif bool(player.get("ready_to_promote", false)):
		chips.append(UiText.t("career.youth.chip.ready_16"))
	_pane.setup(player, {
		"mode": "youth",
		"custom_chips": chips,
		"show_actions": false,
	})


func _compare_players(a: Dictionary, b: Dictionary) -> bool:
	match _sort:
		"pot":
			if int(a.get("pot_max", 0)) != int(b.get("pot_max", 0)):
				return int(a.get("pot_max", 0)) > int(b.get("pot_max", 0))
		"age":
			if int(a.get("age", 0)) != int(b.get("age", 0)):
				return int(a.get("age", 0)) > int(b.get("age", 0))
		"position":
			var ra := int(CareerSquad.ROLE_ORDER.get(str(a.get("role", "")), 99))
			var rb := int(CareerSquad.ROLE_ORDER.get(str(b.get("role", "")), 99))
			if ra != rb:
				return ra < rb
	if not is_equal_approx(float(a.get("overall", 0.0)), float(b.get("overall", 0.0))):
		return float(a.get("overall", 0.0)) > float(b.get("overall", 0.0))
	return str(a.get("name", "")) < str(b.get("name", ""))


# Actions --------------------------------------------------------------------

func _on_card_focused(card: CareerPlayerCard) -> void:
	if not _open:
		return
	if _selected_id == card.player_id():
		return
	_selected_id = card.player_id()
	_refresh_detail()
	state_changed.emit()


func _on_card_pressed(pid: String) -> void:
	if not _open or _modal_open():
		return
	_selected_id = pid
	_refresh_detail()
	_open_action_modal()


func _open_action_modal() -> void:
	var player := _find_player(_selected_id)
	if player.is_empty() or _action_modal == null:
		return
	var nav := _ui_nav()
	var gamepad: bool = nav != null and bool(nav.call("using_gamepad"))
	var ok_key := "A" if gamepad else "ENTER"
	var back_key := "B" if gamepad else "ESC"
	var can_prom := bool(player.get("can_promote", false))
	var prom_reason := UiText.resolve_record(player, "promote_reason")
	var pos := UiText.pos(CareerPlayerCard.position_code(
		str(player.get("position", "")), str(player.get("position_group", ""))))
	var nat_raw := str(player.get("nationality", ""))
	var nat := UiText.country(nat_raw) if not nat_raw.is_empty() else ""
	var subtitle := UiText.t("career.youth.modal_sub_nat", {
		"pos": pos, "nat": nat, "age": int(player.get("age", 0)),
		"ovr": str(player.get("ovr_text", "?")), "pot": str(player.get("pot_text", "?")),
	}) if not nat.is_empty() else UiText.t("career.youth.modal_sub", {
		"pos": pos, "age": int(player.get("age", 0)),
		"ovr": str(player.get("ovr_text", "?")), "pot": str(player.get("pot_text", "?")),
	})
	var p_name := str(player.get("name", ""))
	if p_name.is_empty():
		p_name = UiText.t("career.youth.fallback_player")
	_action_modal.setup(p_name, subtitle, [
		{
			"id": "promote",
			"label": UiText.t("career.youth.action.promote"),
			"ticket": ok_key if can_prom else prom_reason,
			"enabled": can_prom,
		},
		{
			"id": "release",
			"label": UiText.t("career.youth.action.release"),
			"ticket": ok_key,
			"enabled": true,
		},
		{
			"id": "cancel",
			"label": UiText.t("common.cancel"),
			"ticket": back_key,
			"enabled": true,
		},
	])
	_action_modal.open()
	state_changed.emit()


func _on_action_modal_closed() -> void:
	if _opening_confirm:
		return
	focus_initial()


func _on_action_chosen(action_id: String) -> void:
	if not _open or _selected_id.is_empty():
		return
	if action_id == "cancel":
		if _action_modal != null and _action_modal.is_open():
			_action_modal.close()
		return
	if action_id == "promote":
		if _action_modal != null and _action_modal.is_open():
			_action_modal.close()
		var res := CareerYouthAcademy.promote_to_first_team(career, catalog, _selected_id)
		if not bool(res.get("ok", false)):
			var err := UiText.resolve_record(res, "error")
			_set_status(err if not err.is_empty() else UiText.t("career.youth.err.promote_failed"), true)
			return
		_set_status(UiText.t("career.youth.status.promoted"), false)
		_selected_id = ""
		_refresh()
		focus_initial()
		changed.emit()
	elif action_id == "release":
		var p := _find_player(_selected_id)
		_pending_release_id = _selected_id
		_opening_confirm = true
		if _action_modal != null and _action_modal.is_open():
			_action_modal.close()
		_opening_confirm = false
		UiModalShell.host_overlay(_confirm)
		var nav := _ui_nav()
		var gp: bool = nav != null and bool(nav.call("using_gamepad"))
		_confirm_armed = false
		var p_name := str(p.get("name", ""))
		if p_name.is_empty():
			p_name = UiText.t("career.youth.this_player")
		_confirm.open(
			UiText.t("career.youth.release_confirm", {"player": UiText.ltr_isolate(p_name)}),
			[
				{"id": "confirm", "label": UiText.t("career.squad.crumb.release"), "key": "A" if gp else "ENTER"},
				{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": "B" if gp else "ESC"},
			])
		if nav != null:
			nav.push_modal(_confirm)
		call_deferred("_arm_confirm")
		state_changed.emit()


func _on_confirm_action(id: String) -> void:
	var target_id := _pending_release_id
	_pending_release_id = ""
	_confirm.close()
	if id == "confirm" and not target_id.is_empty():
		var res := CareerYouthAcademy.release_from_academy(career, target_id)
		if not bool(res.get("ok", false)):
			var err := UiText.resolve_record(res, "error")
			_set_status(err if not err.is_empty() else UiText.t("career.youth.err.release_failed"), true)
		else:
			_set_status(UiText.t("career.youth.status.released"), false)
			_selected_id = ""
			_refresh()
			changed.emit()
	focus_initial()


func _on_confirm_closed() -> void:
	_confirm_armed = false
	var nav := _ui_nav()
	if nav != null:
		nav.pop_modal(_confirm)
	_pending_release_id = ""
	focus_initial()
	state_changed.emit()


func _arm_confirm() -> void:
	if _confirm != null and _confirm.is_open():
		_confirm_armed = true


func _modal_open() -> bool:
	return (_action_modal != null and _action_modal.is_open()) \
		or (_confirm != null and _confirm.is_open())


# Input ----------------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _ui_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.confirmed.connect(_on_nav_confirmed)
	nav.cancelled.connect(_on_nav_cancelled)


func _on_nav_moved(direction: Vector2i) -> void:
	if _confirm != null and _confirm.is_open():
		if _confirm_armed:
			_confirm.move_focus(direction)
		return
	if not _open or not is_visible_in_tree() or _modal_open():
		return
	if _cards.is_empty():
		return
	var cur := -1
	for i in range(_cards.size()):
		if _cards[i].player_id() == _selected_id:
			cur = i
			break
	if cur < 0:
		cur = 0
	var next := cur
	match direction:
		Vector2i.LEFT:
			if cur % COLUMNS > 0:
				next = cur - 1
		Vector2i.RIGHT:
			if cur % COLUMNS < COLUMNS - 1 and cur + 1 < _cards.size():
				next = cur + 1
		Vector2i.UP:
			if cur >= COLUMNS:
				next = cur - COLUMNS
		Vector2i.DOWN:
			if cur + COLUMNS < _cards.size():
				next = cur + COLUMNS
	if next != cur:
		_cards[next].grab_focus()
		_scroll.ensure_control_visible(_cards[next])


func _on_nav_confirmed() -> void:
	if _confirm != null and _confirm.is_open():
		if _confirm_armed:
			_confirm.activate_focused()
		return
	if not _open or not is_visible_in_tree() or _modal_open():
		return
	if not _selected_id.is_empty():
		_on_card_pressed(_selected_id)


func _on_nav_cancelled() -> void:
	if _confirm != null and _confirm.is_open():
		if _confirm_armed:
			_confirm.close()
		return
	if not _open or not is_visible_in_tree() or _modal_open():
		return
	closed.emit()


func _input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree() or _modal_open():
		return
	if event is InputEventKey:
		var key := event as InputEventKey
		if key.pressed and not key.echo:
			var code := key.physical_keycode if key.physical_keycode != KEY_NONE else key.keycode
			if code == KEY_S:
				get_viewport().set_input_as_handled()
				cycle_sort()
	elif event is InputEventJoypadButton:
		var btn := event as InputEventJoypadButton
		if btn.pressed and btn.button_index == JOY_BUTTON_Y:
			get_viewport().set_input_as_handled()
			cycle_sort()


# Helpers --------------------------------------------------------------------

func _find_player(pid: String) -> Dictionary:
	for p in _players:
		if p is Dictionary and str(p.get("player_id", "")) == pid:
			return p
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
