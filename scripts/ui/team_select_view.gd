class_name TeamSelectView
extends UiScreen

signal side_move_requested(side: int, field: String, delta: int, input: Dictionary)
signal side_confirm_requested(side: int, input: Dictionary)
signal side_cancel_requested(side: int, input: Dictionary)
signal back_requested
signal retry_requested

const FIELD_COUNTRY := "country"
const FIELD_TEAM := "team"
const FIELD_COMPETITION := "competition"
const FOCUS_ORDER := [FIELD_COUNTRY, FIELD_TEAM, FIELD_COMPETITION]

@onready var panel_wrap: Control = $Design/PanelWrap
@onready var teams: Control = $Design/PanelWrap/Teams
@onready var home_panel: TeamPanel = $Design/PanelWrap/Teams/HomePanel
@onready var away_panel: TeamPanel = $Design/PanelWrap/Teams/AwayPanel
@onready var hints: UiHintsBar = $Design/PanelWrap/Hints
var status_label: Label
var legend: UiLegend


var _ui_nav: Node
var _sides: Array = []
var _focus := [FIELD_TEAM, FIELD_TEAM]
var _was_live := [false, false]
var _active_side := 0
var _editable_key := ""
var _error := false
var _status_text := ""
var _status_error := false
var _back_label := "back"
var _applied_panels: Array = [{}, {}]
var _away_build_deferred := false


func _ready() -> void:
	_ui_nav = get_node_or_null("/root/UiNav")
	if _ui_nav != null:
		_ui_nav.moved.connect(_on_nav_moved)
		if _ui_nav.has_signal("moved_gamepad"):
			_ui_nav.moved_gamepad.connect(_on_nav_gamepad_moved)
		_ui_nav.confirmed.connect(_on_nav_confirmed)
		_ui_nav.cancelled.connect(_on_nav_cancelled)
		_ui_nav.tab_previous.connect(_on_nav_tab)
		_ui_nav.tab_next.connect(_on_nav_tab)
		_ui_nav.device_changed.connect(_on_device_changed)
	status_label = hints.status_label
	legend = hints.legend
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed"):
		ui_locale.locale_changed.connect(_on_locale_changed)
	theme_changed.connect(_layout)
	resized.connect(_layout)
	get_viewport().size_changed.connect(_layout)
	_apply_locale()
	_layout()


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)


func setup(state: Dictionary, options: Dictionary = {}) -> void:
	_back_label = str(options.get("back_label", _back_label))
	_status_text = str(options.get("status", _status_text))
	_status_error = bool(options.get("status_error", _status_error))
	apply_state(state)
	_layout()


func apply_state(state: Dictionary) -> void:
	_sides = state.get("sides", [])
	_error = bool(state.get("error", false))
	if state.has("status"):
		_status_text = str(state.get("status", ""))
	if state.has("status_error"):
		_status_error = bool(state.get("status_error", false))
	set_status(_status_text, _status_error)

	var editable := _editable_sides()
	var editable_key := str(editable)
	if editable_key != _editable_key:
		_editable_key = editable_key
		if not editable.is_empty():
			_active_side = int(editable[0])
	elif not editable.is_empty() and not editable.has(_active_side):
		_active_side = int(editable[0])
	for side in 2:
		var side_state := _side_state(side)
		var live := bool(side_state.get("live", false))
		var ready := bool(side_state.get("ready", false))
		if live and not _was_live[side] and not ready:
			_focus[side] = FIELD_TEAM
		_was_live[side] = live
		if _defer_away_build(side):
			continue
		_apply_panel_if_changed(side)
	refresh_legend()


func set_status(text: String, error := false) -> void:
	_status_text = text
	_status_error = error
	if hints == null:
		return
	hints.set_status(text, error)



func status_text() -> String:
	return _status_text


func sides() -> Array:
	return _sides


func side_state(side: int) -> Dictionary:
	return _side_state(side)


func focus_for(side: int) -> String:
	return str(_focus[side])


func set_focus(side: int, field: String) -> void:
	if side < 0 or side > 1 or not FOCUS_ORDER.has(field):
		return
	_focus[side] = field
	_apply_panel(side)


func active_side() -> int:
	return _active_side


func design_scale_value() -> float:
	return design.scale.x


func panel_rect(side: int) -> Rect2:
	var panel := _panel(side)
	return Rect2() if panel == null else panel.get_global_rect()


func _side_state(side: int) -> Dictionary:
	if side < 0 or side >= _sides.size() or not (_sides[side] is Dictionary):
		return {}
	return _sides[side]


func _panel(side: int) -> TeamPanel:
	return home_panel if side == 0 else away_panel


func _apply_panel_if_changed(side: int) -> void:
	# A panel redraw is the expensive part of a state push (~0.2-0.7 ms each); a
	# refresh that leaves one side's snapshot and focus untouched skips it.
	if _applied_panels[side] == {"state": _side_state(side), "focus": _visible_focus(side)}:
		return
	_apply_panel(side)


# A card's first build costs ~25 ms. The home card is built on this frame; the
# away card joins one frame later, hidden behind the ~200 ms crossfade.
func _defer_away_build(side: int) -> bool:
	if side != 1 or _away_build_deferred or not _applied_panels[1].is_empty():
		return false
	if get_tree() == null:
		return false
	_away_build_deferred = true
	get_tree().process_frame.connect(_apply_away_build, CONNECT_ONE_SHOT)
	return true


func _apply_away_build() -> void:
	if _applied_panels[1].is_empty():
		_apply_panel(1)


func _apply_panel(side: int) -> void:
	var side_state := _side_state(side)
	var focus := _visible_focus(side)
	var panel := _panel(side)
	if panel == null:
		return
	var data := side_state.duplicate(true)
	# Snapshot by value: an adapter may hand back the same nested dictionaries on
	# the next push, and a live reference would hide an in-place change.
	_applied_panels[side] = {"state": data.duplicate(true), "focus": focus}
	data["focus"] = focus
	panel.setup(data)


func _visible_focus(side: int) -> String:
	var side_state := _side_state(side)
	if side_state.is_empty():
		return ""
	if not bool(side_state.get("live", false)) or bool(side_state.get("ready", false)):
		return ""
	if _shares_device() and side != _active_side:
		return ""
	return str(_focus[side])


func _layout() -> void:
	if not is_inside_tree():
		return
	var view := get_viewport_rect().size
	if view.x <= 0.0 or view.y <= 0.0:
		return
	layout_canvas()
	var hints_height := hints.height()
	var total := UiTokens.TEAM_PANEL_H + UiTokens.HINTS_GAP + hints_height

	panel_wrap.position = Vector2(
		(UiTokens.DESIGN_SIZE.x - UiTokens.PANEL_W) * 0.5,
		(UiTokens.DESIGN_SIZE.y - total) * 0.5
	)
	panel_wrap.size = Vector2(UiTokens.PANEL_W, total)
	teams.position = Vector2.ZERO
	teams.size = Vector2(UiTokens.PANEL_W, UiTokens.TEAM_PANEL_H)
	var first_x := (UiTokens.TEAM_COLUMN_W - UiTokens.TEAM_PANEL_W) * 0.5
	var second_x := UiTokens.TEAM_COLUMN_W + UiTokens.TEAM_GAP + first_x
	home_panel.position = Vector2(first_x, 0.0)
	home_panel.size = Vector2(UiTokens.TEAM_PANEL_W, UiTokens.TEAM_PANEL_H)
	away_panel.position = Vector2(second_x, 0.0)
	away_panel.size = Vector2(UiTokens.TEAM_PANEL_W, UiTokens.TEAM_PANEL_H)
	var status_y := UiTokens.TEAM_PANEL_H + UiTokens.HINTS_GAP
	hints.position = Vector2(first_x, status_y)
	hints.size = Vector2(second_x + UiTokens.TEAM_PANEL_W - first_x, hints_height)



func _editable_sides() -> Array:
	var result: Array = []
	for side in _sides.size():
		if _sides[side] is Dictionary and bool((_sides[side] as Dictionary).get("editable", false)):
			result.append(side)
	return result


func _device_key(side: int) -> String:
	var side_state := _side_state(side)
	var device: Dictionary = side_state.get("device", {})
	return "%s:%d" % [str(device.get("kind", "keyboard")), int(device.get("device", -1))]


func _shares_device() -> bool:
	var editable := _editable_sides()
	if editable.size() < 2:
		return false
	var key := _device_key(int(editable[0]))
	for side in editable.slice(1):
		if _device_key(int(side)) != key:
			return false
	return true


func _input_side(input: Dictionary) -> int:
	var editable := _editable_sides()
	if editable.is_empty():
		return -1
	if editable.size() == 1:
		return int(editable[0])
	if _shares_device():
		return _active_side
	var kind := str(input.get("kind", "keyboard"))
	var device_id := int(input.get("device", -1))
	for raw_side in editable:
		var side := int(raw_side)
		var side_device: Dictionary = _side_state(side).get("device", {})
		if str(side_device.get("kind", "keyboard")) != kind:
			continue
		if kind == "keyboard" or int(side_device.get("device", -1)) == device_id:
			return side
	return -1


func _current_input() -> Dictionary:
	if _ui_nav != null and _ui_nav.last_input_gamepad():
		return {"kind": "gamepad", "device": int(_ui_nav.last_device_id())}
	return {"kind": "keyboard", "device": 0}


func _is_live(side: int) -> bool:
	var side_state := _side_state(side)
	return not side_state.is_empty() and bool(side_state.get("live", false)) \
		and not bool(side_state.get("ready", false))


func _handle_move(direction: Vector2i, input: Dictionary) -> void:
	if _error:
		return
	var side := _input_side(input)
	if side < 0 or not _is_live(side):
		return
	if direction == Vector2i.UP or direction == Vector2i.DOWN:
		_move_focus(side, -1 if direction == Vector2i.UP else 1)
		return
	if direction != Vector2i.LEFT and direction != Vector2i.RIGHT:
		return
	var field := str(_focus[side])
	side_move_requested.emit(side, field, -1 if direction == Vector2i.LEFT else 1, input)


func _move_focus(side: int, delta: int) -> void:
	var index := FOCUS_ORDER.find(str(_focus[side]))
	if index < 0:
		index = 1
	index = clampi(index + delta, 0, FOCUS_ORDER.size() - 1)
	_focus[side] = FOCUS_ORDER[index]
	var panel := _panel(side)
	if panel != null:
		panel.set_focus(_visible_focus(side))


func _on_nav_moved(direction: Vector2i) -> void:
	if _ui_nav != null and _ui_nav.event_was_modal():
		return
	if _ui_nav != null and _ui_nav.last_input_gamepad():
		return
	_handle_move(direction, {"kind": "keyboard", "device": 0})


func _on_nav_gamepad_moved(direction: Vector2i, device: int) -> void:
	if _ui_nav != null and _ui_nav.event_was_modal():
		return
	_handle_move(direction, {"kind": "gamepad", "device": device})


func _on_nav_confirmed() -> void:
	if _ui_nav != null and _ui_nav.event_was_modal():
		return
	if _error:
		retry_requested.emit()
		return
	var side := _input_side(_current_input())
	if side < 0:
		return
	side_confirm_requested.emit(side, _current_input())


func _on_nav_cancelled() -> void:
	if _ui_nav != null and _ui_nav.event_was_modal():
		return
	if _error:
		back_requested.emit()
		return
	var side := _input_side(_current_input())
	if side < 0:
		back_requested.emit()
		return
	side_cancel_requested.emit(side, _current_input())


func _on_nav_tab() -> void:
	if _ui_nav != null and _ui_nav.event_was_modal():
		return
	if _error or not _shares_device():
		return
	var editable := _editable_sides()
	if editable.size() < 2:
		return
	var index := editable.find(_active_side)
	if index < 0:
		index = 0
	_active_side = int(editable[(index + 1) % editable.size()])
	for side in 2:
		_apply_panel(side)


func _on_device_changed(_gamepad: bool) -> void:
	refresh_legend()


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	_applied_panels = [{}, {}]
	for side in 2:
		if not _side_state(side).is_empty():
			_apply_panel(side)
	refresh_legend()


func refresh_legend() -> void:
	if hints == null:
		return
	hints.setup(_gamepad_hints() if _ui_nav != null and _ui_nav.using_gamepad()
		else _keyboard_hints())


func _localized_back_label() -> String:
	match _back_label:
		"leave":
			return UiText.t("hints.leave")
		"back":
			return UiText.t("hints.back")
		_:
			return _back_label


func _keyboard_hints() -> Array:
	if _error:
		return [
			{"keys": ["ENTER"], "label": UiText.t("common.retry")},
			{"keys": ["ESC"], "label": _localized_back_label()},
		]
	var hints_list := [
		{"keys": ["←", "→"], "label": UiText.t("hints.change")},
		{"keys": ["↑", "↓"], "label": UiText.t("hints.level")},
		{"keys": ["ENTER"], "label": UiText.t("hints.ready")},
		{"keys": ["ESC"], "label": _localized_back_label()},
	]
	if _shares_device():
		hints_list.insert(3, {"keys": ["TAB"], "label": UiText.t("hints.panel")})
	return hints_list


func _gamepad_hints() -> Array:
	if _error:
		return [
			{"keys": ["A"], "label": UiText.t("common.retry")},
			{"keys": ["B"], "label": _localized_back_label()},
		]
	var hints_list := [
		{"keys": ["D-PAD"], "label": UiText.t("hints.change_level")},
		{"keys": ["A"], "label": UiText.t("hints.ready")},
		{"keys": ["B"], "label": _localized_back_label()},
	]
	if _shares_device():
		hints_list.insert(2, {"keys": ["LB/RB"], "label": UiText.t("hints.panel")})
	return hints_list

