extends UiScreen
# Load screen: the prototype's save list (club, manager, date, season).

const START_SCENE := "res://scenes/career_start.tscn"
const HUB_SCENE := "res://scenes/career_hub.tscn"
const UI_MODAL := preload("res://scripts/ui/ui_modal.gd")

@onready var panel_wrap: Control = $Design/PanelWrap
@onready var breadcrumb: UiBreadcrumb = $Design/PanelWrap/Breadcrumb
@onready var body: Control = $Design/PanelWrap/Body
@onready var scroll: ScrollContainer = $Design/PanelWrap/Body/Scroll
@onready var rows_box: VBoxContainer = $Design/PanelWrap/Body/Scroll/Rows
@onready var empty: Panel = $Design/PanelWrap/Body/Empty
@onready var hints: UiHintsBar = $Design/PanelWrap/Hints

var _store: CareerSaveStore
var _catalog: TeamCatalog
var _entries: Array = []
var _rows: Array = []
var _focus_index := 0
var _delete_modal
var _compat_modal
var _pending_load_entry: Dictionary = {}


func _ready() -> void:
	add_to_group(&"ui_shell")
	panel_wrap.add_to_group(&"ui_transition_target")
	theme = UiTheme.load_or_build()
	CareerWarmup.start(self, CareerWarmup.ENTRY + CareerWarmup.TRANSFERS)
	breadcrumb.set_items([UiText.t("menu.career"), UiText.t("career.start.load")])
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.TILE
	box.shadow_color = UiTokens.SHADOW
	box.shadow_size = 22
	box.shadow_offset = Vector2(0.0, 18.0)
	empty.add_theme_stylebox_override(&"panel", box)
	hints.setup(_keyboard_hints())
	UiNav.moved.connect(_on_nav_moved)
	UiNav.confirmed.connect(_on_nav_confirmed)
	UiNav.cancelled.connect(_back)
	UiNav.device_changed.connect(_on_device_changed)
	var loc := get_node_or_null("/root/UiLocale")
	if loc != null and not loc.locale_changed.is_connected(_apply_locale):
		loc.locale_changed.connect(_apply_locale)
	_delete_modal = UI_MODAL.new()
	_delete_modal.name = "DeleteModal"
	add_child(_delete_modal)
	_delete_modal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_delete_modal.action_chosen.connect(_on_delete_action)
	_delete_modal.closed.connect(_on_delete_closed)
	_compat_modal = UI_MODAL.new()
	_compat_modal.name = "CompatModal"
	add_child(_compat_modal)
	_compat_modal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_compat_modal.action_chosen.connect(_on_compat_action)
	_compat_modal.closed.connect(_on_compat_closed)
	_apply_empty_locale()
	_refresh()
	_layout()
	get_viewport().size_changed.connect(_layout)
	theme_changed.connect(_layout)
	resized.connect(_layout)
	call_deferred("_focus_initial")


func _exit_tree() -> void:
	var loc := get_node_or_null("/root/UiLocale")
	if loc != null and loc.locale_changed.is_connected(_apply_locale):
		loc.locale_changed.disconnect(_apply_locale)


func _apply_empty_locale() -> void:
	var et := empty.get_node_or_null("EmptyTitle") as Label
	if et != null:
		et.text = UiText.t("menu.continue_career.no_saves")
	var tx := empty.get_node_or_null("EmptyText") as Label
	if tx != null:
		tx.text = UiText.t("career.load.empty_sub")


func _apply_locale(_lang_id := "") -> void:
	var prev_focus := _focus_index
	breadcrumb.set_items([UiText.t("menu.career"), UiText.t("career.start.load")])
	_apply_empty_locale()
	if (_compat_modal != null and _compat_modal.is_open()) \
			or (_delete_modal != null and _delete_modal.is_open()):
		hints.setup(_modal_hints())
	else:
		hints.setup(_gamepad_hints() if UiNav.using_gamepad() else _keyboard_hints())
	_refresh()
	if not _rows.is_empty():
		_focus_index = clampi(prev_focus, 0, _rows.size() - 1)
		_rows[_focus_index].grab_focus()


func _refresh() -> void:
	_store = CareerSession.store if CareerSession.store != null else CareerSaveStore.new()
	_catalog = CareerSession.catalog if CareerSession.catalog != null else TeamCatalog.shared()
	if not _catalog.is_loaded():
		_catalog.load_data_root()
	_entries = CareerFactory.list_entries(_store, _catalog)
	empty.visible = _entries.is_empty()
	scroll.visible = not _entries.is_empty()
	for row in _rows:
		rows_box.remove_child(row)
		row.queue_free()
	_rows.clear()
	if _entries.is_empty():
		hints.set_status(UiText.t("career.load.zero_saves"), false)
		return

	var first_loadable := -1
	for index in range(_entries.size()):
		var entry: Dictionary = _entries[index]
		var row := CareerRow.new()
		row.title_size = 26
		row.custom_minimum_size.y = 88.0
		var detail := ""
		var meta := ""
		if bool(entry.get("compatible", false)):
			detail = UiText.t("career.load.detail", {
				"season": _season_label(str(entry.get("date", ""))),
				"date": _date(str(entry.get("date", ""))),
			})
			meta = UiText.t("career.load.updated", {
				"time": _timestamp(str(entry.get("updated_at", ""))),
			})
			if first_loadable < 0:
				first_loadable = index
		else:
			detail = str(entry.get("problem", ""))
			meta = UiText.t("career.load.incompatible", {
				"version": int(entry.get("version", 0)),
			})
		var tags: Array = []
		var lg_name := str(entry.get("league_name", ""))
		if not lg_name.is_empty():
			tags.append(UiText.ltr_isolate(lg_name))
		var cn_name := str(entry.get("country_name", ""))
		if not cn_name.is_empty():
			tags.append(UiText.country(cn_name))
		if bool(entry.get("datapack_mismatch", false)):
			var dp_label := str(entry.get("datapack_name", ""))
			if dp_label.is_empty():
				dp_label = str(entry.get("datapack_id", ""))
			if not dp_label.is_empty():
				tags.append(UiText.t("career.load.datapack_tag", {"name": UiText.ltr_isolate(dp_label)}))
		row.set_content(
			str(entry.get("club_name", "")),
			str(entry.get("manager_name", "")),
			meta,
			" · ".join(tags),
			detail
		)
		var team: Dictionary = entry.get("club", {})
		if not team.is_empty():
			row.set_lead(UiAssets.usable_texture(UiAssets.team_logo(team)))
		var league: Dictionary = entry.get("league", {})
		if not league.is_empty():
			row.set_league_lead(UiAssets.usable_texture(UiAssets.league_logo(league)))
		row.pressed.connect(_load_entry.bind(index))
		row.focus_entered.connect(_on_row_focused.bind(index, row))
		rows_box.add_child(row)
		_rows.append(row)
	_focus_index = maxi(first_loadable, 0)
	hints.set_status(UiText.plural("career.start.careers_count", _entries.size()))


func _layout() -> void:
	if layout_canvas() <= 0.0:
		return
	var hints_height := hints.height()
	var total := UiTokens.TAB_H + UiTokens.GAP + UiTokens.GRID_H + UiTokens.HINTS_GAP \
		+ hints_height
	panel_wrap.position = Vector2(
		(UiTokens.DESIGN_SIZE.x - UiTokens.PANEL_W) * 0.5,
		(UiTokens.DESIGN_SIZE.y - total) * 0.5
	)
	panel_wrap.size = Vector2(UiTokens.PANEL_W, total)
	breadcrumb.position = Vector2.ZERO
	body.position = Vector2(0.0, UiTokens.TAB_H + UiTokens.GAP)
	body.size = Vector2(UiTokens.PANEL_W, UiTokens.GRID_H)
	scroll.position = Vector2.ZERO
	scroll.size = Vector2(UiTokens.PANEL_W - 6.0, UiTokens.GRID_H)
	empty.position = Vector2.ZERO
	empty.size = Vector2(UiTokens.PANEL_W, 160.0)
	hints.position = Vector2(
		0.0, UiTokens.TAB_H + UiTokens.GAP + UiTokens.GRID_H + UiTokens.HINTS_GAP)
	hints.size = Vector2(UiTokens.PANEL_W, hints_height)


func _focus_initial() -> void:
	if _rows.is_empty():
		return
	_focus_index = clampi(_focus_index, 0, _rows.size() - 1)
	_rows[_focus_index].grab_focus()
	scroll.ensure_control_visible(_rows[_focus_index])


func _on_row_focused(index: int, row: Control) -> void:
	_focus_index = index
	scroll.ensure_control_visible(row)


func _on_nav_moved(direction: Vector2i) -> void:
	if _compat_modal != null and _compat_modal.is_open():
		_compat_modal.move_focus(direction)
		return
	if _delete_modal.is_open():
		_delete_modal.move_focus(direction)
		return
	if UiNav.is_modal() or UiNav.event_was_modal():
		return
	if _rows.is_empty():
		return
	if direction != Vector2i.UP and direction != Vector2i.DOWN:
		return
	var step := -1 if direction == Vector2i.UP else 1
	_focus_index = posmod(_focus_index + step, _rows.size())
	_rows[_focus_index].grab_focus()
	scroll.ensure_control_visible(_rows[_focus_index])


func _on_nav_confirmed() -> void:
	if _compat_modal != null and _compat_modal.is_open():
		_compat_modal.activate_focused()
		return
	if _delete_modal.is_open():
		_delete_modal.activate_focused()
		return
	if UiNav.is_modal() or UiNav.event_was_modal():
		return
	if _rows.is_empty():
		return
	_rows[_focus_index].pressed.emit()


func _input(event: InputEvent) -> void:
	if (_compat_modal != null and _compat_modal.is_open()) \
			or _delete_modal == null or _delete_modal.is_open() or UiNav.is_modal():
		return
	var wants_delete := false
	if event is InputEventKey:
		var key := event as InputEventKey
		wants_delete = key.pressed and not key.echo and (
			key.keycode == KEY_DELETE or key.physical_keycode == KEY_DELETE)
	elif event is InputEventJoypadButton:
		var button := event as InputEventJoypadButton
		wants_delete = button.pressed and button.button_index == JOY_BUTTON_X
	if wants_delete:
		get_viewport().set_input_as_handled()
		_open_delete()


func _open_delete() -> void:
	if _rows.is_empty():
		return
	var entry: Dictionary = _entries[_focus_index]
	var confirm_key := "A" if UiNav.using_gamepad() else "ENTER"
	var cancel_key := "B" if UiNav.using_gamepad() else "ESC"
	_delete_modal.open(
		UiText.t("career.load.delete_prompt", {
			"club": UiText.ltr_isolate(str(entry.get("club_name", ""))),
			"manager": UiText.ltr_isolate(str(entry.get("manager_name", ""))),
		}),
		[
			{"id": "delete", "label": UiText.t("career.load.delete_confirm"), "key": confirm_key},
			{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": cancel_key},
		]
	)
	hints.setup(_modal_hints())


func _on_delete_action(id: String) -> void:
	if id == "delete":
		_delete_focused()
	_delete_modal.close()


func _delete_focused() -> void:
	if _entries.is_empty():
		return
	var entry: Dictionary = _entries[_focus_index]
	if not _store.delete(str(entry.get("id", ""))):
		hints.set_status(_store.last_error, true)
		return
	_refresh()
	_focus_index = clampi(_focus_index, 0, maxi(0, _rows.size() - 1))


func _on_delete_closed() -> void:
	hints.setup(_gamepad_hints() if UiNav.using_gamepad() else _keyboard_hints())
	if _rows.is_empty():
		hints.set_status(UiText.t("career.load.zero_saves"), false)
		return
	_focus_index = clampi(_focus_index, 0, _rows.size() - 1)
	_rows[_focus_index].grab_focus()
	scroll.ensure_control_visible(_rows[_focus_index])


func _on_device_changed(_gamepad: bool) -> void:
	if (_compat_modal != null and _compat_modal.is_open()) \
			or (_delete_modal != null and _delete_modal.is_open()):
		hints.setup(_modal_hints())
		return
	hints.setup(_gamepad_hints() if UiNav.using_gamepad() else _keyboard_hints())


func _load_entry(index: int) -> void:
	var entry: Dictionary = _entries[index]
	if not bool(entry.get("compatible", false)):
		hints.set_status(str(entry.get("problem", UiText.t("career.load.err.cannot_load"))), true)
		return
	if UiTransition.is_busy():
		return
	var status := str(entry.get("compat_status", "ok"))
	if status != "ok":
		_open_compat_modal(entry, status)
		return
	_finish_load_entry(entry)


func _open_compat_modal(entry: Dictionary, status: String) -> void:
	_pending_load_entry = entry
	var confirm_key := "A" if UiNav.using_gamepad() else "ENTER"
	var cancel_key := "B" if UiNav.using_gamepad() else "ESC"
	var dp_id := str(entry.get("datapack_id", ""))
	var dp_label := str(entry.get("datapack_name", ""))
	if dp_label.is_empty():
		dp_label = dp_id
	match status:
		"switch_available":
			_compat_modal.open(
				UiText.t("career.load.compat.switch_prompt", {"name": UiText.ltr_isolate(dp_label)}),
				[
					{"id": "switch_load", "label": UiText.t("career.load.compat.switch_load"), "key": confirm_key},
					{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": cancel_key},
				]
			)
		"missing_can_force":
			_compat_modal.open(
				UiText.t("career.load.compat.missing_force_prompt", {
					"name": UiText.ltr_isolate(dp_label),
					"id": UiText.ltr_isolate(dp_id),
				}),
				[
					{"id": "load_anyway", "label": UiText.t("career.load.compat.load_anyway"), "key": confirm_key},
					{"id": "cancel", "label": UiText.upper(UiText.t("common.back")), "key": cancel_key},
				]
			)
		"missing_blocked":
			_compat_modal.open(
				UiText.t("career.load.compat.missing_blocked_prompt", {
					"name": UiText.ltr_isolate(dp_label),
					"id": UiText.ltr_isolate(dp_id),
				}),
				[
					{"id": "cancel", "label": UiText.upper(UiText.t("common.back")), "key": cancel_key},
				]
			)
		"hash_warn":
			_compat_modal.open(
				UiText.t("career.load.compat.hash_warn_prompt", {"name": UiText.ltr_isolate(dp_label)}),
				[
					{"id": "load_anyway", "label": UiText.t("career.load.compat.load"), "key": confirm_key},
					{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": cancel_key},
				]
			)
		"hash_blocked":
			_compat_modal.open(
				UiText.t("career.load.compat.hash_blocked_prompt", {"name": UiText.ltr_isolate(dp_label)}),
				[
					{"id": "cancel", "label": UiText.upper(UiText.t("common.back")), "key": cancel_key},
				]
			)
		_:
			_pending_load_entry = {}
			_finish_load_entry(entry)
			return
	hints.setup(_modal_hints())


func _on_compat_action(id: String) -> void:
	var entry := _pending_load_entry
	_pending_load_entry = {}
	_compat_modal.close()
	if id == "switch_load" and not entry.is_empty():
		var dp_id := str(entry.get("datapack_id", ""))
		var draft := PatchRegistry.current_load_order()
		draft["active_database"] = dp_id
		if not PatchRegistry.apply_and_reload(draft, true):
			hints.set_status(UiText.t("career.load.compat.switch_failed", {"id": UiText.ltr_isolate(dp_id)}), true)
			return
		_catalog = TeamCatalog.shared()
		if not _catalog.is_loaded():
			_catalog.load_data_root()
		_finish_load_entry(entry)
	elif id == "load_anyway" and not entry.is_empty():
		_finish_load_entry(entry)


func _on_compat_closed() -> void:
	_pending_load_entry = {}
	_on_delete_closed()


func _finish_load_entry(entry: Dictionary) -> void:
	if UiTransition.is_busy():
		return
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("begin_named", &"scene_load", -1, Color(-1.0, 0.0, 0.0, 0.0), true, true)
	if DisplayServer.get_name() != "headless":
		await get_tree().process_frame
		if not is_inside_tree():
			if busy != null:
				busy.call("end_named", &"scene_load")
			return
	var career := _store.load_career(str(entry.get("id", "")))
	if career == null:
		if busy != null:
			busy.call("end_named", &"scene_load")
		hints.set_status(_store.last_error, true)
		return
	CareerSession.career = career
	CareerSession.store = _store
	CareerSession.catalog = _catalog
	if not UiTransition.change_scene_loading(HUB_SCENE):
		if busy != null:
			busy.call("end_named", &"scene_load")


func _back() -> void:
	if _compat_modal != null and _compat_modal.is_open():
		_compat_modal.close()
		return
	if _delete_modal != null and _delete_modal.is_open():
		_delete_modal.close()
		return
	if UiNav.event_was_modal():
		return
	UiTransition.change_scene(START_SCENE)


func _keyboard_hints() -> Array:
	return [
		{"keys": ["ARROWS"], "label": UiText.t("hints.move")},
		{"keys": ["ENTER"], "label": UiText.t("hints.open")},
		{"keys": ["DEL"], "label": UiText.t("career.load.hint.delete")},
		{"keys": ["ESC"], "label": UiText.t("hints.back")},
	]


func _gamepad_hints() -> Array:
	return [
		{"keys": ["D-PAD"], "label": UiText.t("hints.move")},
		{"keys": ["A"], "label": UiText.t("hints.open")},
		{"keys": ["X"], "label": UiText.t("career.load.hint.delete")},
		{"keys": ["B"], "label": UiText.t("hints.back")},
	]


func _modal_hints() -> Array:
	return [
		{"keys": ["LEFT", "RIGHT"], "label": UiText.t("hints.choose")},
		{"keys": ["ENTER"], "label": UiText.t("hints.confirm")},
		{"keys": ["ESC"], "label": UiText.t("hints.cancel")},
	]


static func _timestamp(iso: String) -> String:
	return iso.substr(0, 16).replace("T", " ") if iso.length() >= 16 else iso


static func _date(iso: String) -> String:
	return iso.substr(0, 10) if iso.length() >= 10 else iso


static func _season_label(date: String) -> String:
	if date.length() < 7:
		return date
	var year := int(date.substr(0, 4))
	var month := int(date.substr(5, 2))
	var start := year if month >= 7 else year - 1
	return "%d/%d" % [start, start + 1]
