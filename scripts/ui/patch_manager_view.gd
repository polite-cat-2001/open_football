class_name PatchManagerView
extends Control
# Full-screen Datapacks & Patches manager overlay mounted under MainMenu/Design.
# Two-column layout:
#   Left:  DATABASE (1 active) + OVERLAY PATCHES (priority TOP -> BOTTOM) +
#          ACTIONS (+ IMPORT .ZIP, RESOLVE CONFLICTS, OPEN FOLDER).
#   Right: Selected pack details + per-pack actions (ENABLE/DISABLE or SELECT
#          DATABASE, priority move, DELETE PATCH for non-native packs).
# Changes are applied immediately on enable/disable/select/reorder/delete/resolve.
# Navigation: A/Enter on a pack enters its details panel; B/Esc returns to the
# pack list. Left/Right arrows & stick do not switch columns.
# Includes nested PatchConflictView and UiModal confirmations.

signal closed
signal import_finished(ok: bool, patch_id: String)

const HINTS_SCENE := preload("res://scenes/ui/ui_hints_bar.tscn")
const CONFLICT_SCENE := preload("res://scenes/ui/patch_conflict_view.tscn")
const UI_MODAL := preload("res://scripts/ui/ui_modal.gd")
const WINDOW_SCRIM := Color(0.015686, 0.035294, 0.078431, 0.55)

var _built := false
var _window_scrim: ColorRect = null
var _breadcrumb: UiBreadcrumb
var _left_panel: Panel
var _right_panel: Panel
var _left_scroll: ScrollContainer
var _left_box: VBoxContainer
var _detail_title: Label
var _detail_meta: Label
var _detail_body: RichTextLabel
var _action_box: VBoxContainer
var _toggle_btn: Button
var _move_up_btn: Button
var _move_down_btn: Button
var _delete_btn: Button
var _hints: UiHintsBar
var _conflict_view: PatchConflictView
var _modal: UiModal
var _file_dialog: FileDialog = null

var _import_overlay: UiModalShell = null
var _import_scrim: ColorRect = null
var _import_card: Panel = null
var _import_title_lbl: Label = null
var _import_sub_lbl: Label = null
var _import_pct_lbl: Label = null
var _import_bar_bg: ColorRect = null
var _import_bar_fill: ColorRect = null
var _import_stats_lbl: Label = null
var _import_file_lbl: Label = null
var _import_cancel_hint: Label = null
var _import_cancelling := false
var _import_overlay_open := false

var _import_job: PatchImporter.ImportJob = null
var _import_stage := "" # "" | "inspect" | "extract" | "delete"
var _import_zip_path := ""
var _import_display_name := ""
var _import_pulse_t := 0.0
var _pending_import_parsed: Dictionary = {}
var _active_delete_id := ""
var _active_delete_path := ""

var _all_patches: Array[Dictionary] = []
var _patches_by_id: Dictionary = {}
var _saved_order: Dictionary = {}
var _draft_order: Dictionary = {}
var _conflict_data: Dictionary = {}
var _selected_id := PatchRegistry.BUILTIN_DATABASE_ID
var _selected_path := ""
var _pending_import_path := ""
var _pending_delete_id := ""
var _pending_delete_path := ""
var _modal_mode := "" # "replace_import" | "delete_patch" | "cancel_import"

var _nav_items: Array[Dictionary] = []
var _focus_idx := 0
var _right_column_focus := false


func _ready() -> void:
	_build()
	var nav := get_node_or_null("/root/UiNav")
	if nav != null and not nav.device_changed.is_connected(_on_device_changed):
		nav.device_changed.connect(_on_device_changed)
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and not ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.connect(_on_locale_changed)
	resized.connect(_layout)
	visible = false


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)
	if _import_job != null:
		_import_job.request_cancel()
		_import_job.wait_blocking()
		_import_job = null
	if _import_overlay != null:
		_import_overlay.release_modal_scrim()
	_release_window_scrim()


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	if not _built:
		return
	_breadcrumb.set_items([
		UiText.t("settings.page.default"),
		UiText.t("patches.crumb.datapacks"),
	])
	_move_up_btn.text = UiText.t("patches.btn.move_up")
	_move_down_btn.text = UiText.t("patches.btn.move_down")
	_refresh_import_cancel_hint()
	if _file_dialog != null:
		_file_dialog.filters = PackedStringArray(["*.zip, *.ofpatch ; " + UiText.t("patches.dialog.filter_label")])
	if not visible:
		return
	var has_overlay := (_conflict_view != null and _conflict_view.is_open()) \
		or (_modal != null and _modal.is_open()) \
		or _import_overlay_open
	if not has_overlay:
		_rebuild_ui()
	else:
		_refresh_pack_actions()
		_refresh_inspector()
		_refresh_hints()


func _process(delta: float) -> void:
	if _import_job == null:
		return
	_import_pulse_t += delta
	var snap := _import_job.poll()
	_update_import_progress_ui(snap)
	if bool(snap.get("finished", false)):
		var stage := _import_stage
		var res: Dictionary = snap.get("result", {})
		_import_job = null
		_import_stage = ""
		if stage == "inspect":
			_on_inspect_finished(res)
		elif stage == "extract":
			_on_extract_finished(res)
		elif stage == "delete":
			_on_delete_finished(res)


func open() -> void:
	_build()
	PatchRegistry.ensure_manifest_ready()
	_reload_state_from_registry()
	_right_column_focus = false
	visible = true
	modulate.a = 1.0
	scale = Vector2.ONE
	_host_window_scrim()
	_layout()
	_rebuild_ui()
	_refresh_hints()


func dismiss() -> void:
	if _conflict_view != null and _conflict_view.is_open():
		_conflict_view.dismiss()
	if _modal != null and _modal.is_open():
		_modal.close()
	if _import_overlay != null:
		_import_overlay_open = false
		_import_overlay.release_modal_scrim()
		_import_overlay.visible = false
	visible = false
	modulate.a = 1.0
	scale = Vector2.ONE
	_release_window_scrim()


func is_open() -> bool:
	return visible


func is_dirty() -> bool:
	return JSON.stringify(_draft_order) != JSON.stringify(_saved_order)


func draft_order() -> Dictionary:
	return _draft_order


func conflict_view() -> PatchConflictView:
	return _conflict_view


# Input routing from MainMenu ------------------------------------------------

func is_importing() -> bool:
	return _import_job != null


func handle_nav(direction: Vector2i) -> bool:
	if not visible:
		return false
	if _modal != null and _modal.is_open():
		_modal.move_focus(direction)
		return true
	if is_importing():
		return true
	if _conflict_view != null and _conflict_view.is_open():
		return _conflict_view.handle_nav(direction)
	if direction == Vector2i.LEFT or direction == Vector2i.RIGHT:
		return true
	if direction == Vector2i.UP or direction == Vector2i.DOWN:
		var step := -1 if direction == Vector2i.UP else 1
		if _right_column_focus:
			_move_action_focus(step)
		else:
			_move_left_focus(step)
		return true
	return false


func handle_confirm() -> void:
	if not visible:
		return
	if _modal != null and _modal.is_open():
		_modal.activate_focused()
		return
	if is_importing():
		return
	if _conflict_view != null and _conflict_view.is_open():
		_conflict_view.handle_confirm()
		return
	if not _right_column_focus:
		var item := _current_nav_item()
		if str(item.get("kind", "")) == "action":
			var ctrl := item.get("control") as BaseButton
			if ctrl != null and is_instance_valid(ctrl) and not ctrl.disabled:
				ctrl.pressed.emit()
		elif not item.is_empty():
			_enter_details()
		return
	var focused := get_viewport().gui_get_focus_owner()
	if focused is BaseButton and not (focused as BaseButton).disabled:
		(focused as BaseButton).pressed.emit()


func handle_cancel() -> void:
	if not visible:
		return
	if _modal != null and _modal.is_open():
		_modal.close()
		return
	if is_importing():
		_open_cancel_import_modal()
		return
	if _conflict_view != null and _conflict_view.is_open():
		_conflict_view.handle_cancel()
		return
	if _right_column_focus:
		_exit_details()
		return
	closed.emit()


func is_in_details() -> bool:
	return _right_column_focus


func _current_nav_item() -> Dictionary:
	if _nav_items.is_empty():
		return {}
	var idx := clampi(_focus_idx, 0, _nav_items.size() - 1)
	return _nav_items[idx]


func _has_enabled_pack_action() -> bool:
	if _action_box == null or not _action_box.visible:
		return false
	for b in _action_buttons():
		if b != null and b.visible and not b.disabled:
			return true
	return false


func _enter_details(pid: String = "", patch_path: String = "") -> void:
	if not pid.is_empty():
		_selected_id = pid
		_selected_path = patch_path
		for i in range(_nav_items.size()):
			var it: Dictionary = _nav_items[i]
			if str(it.get("id", "")) == pid and (patch_path.is_empty() or str(it.get("path", "")) == patch_path):
				_focus_idx = i
				break
		_refresh_inspector()
	if _selected_id.begins_with("__action:") or not _has_enabled_pack_action():
		return
	_right_column_focus = true
	_update_panel_focus_style()
	_focus_action_button(0)
	_refresh_hints()


func _exit_details() -> void:
	_right_column_focus = false
	_update_panel_focus_style()
	_focus_left_current()
	_refresh_hints()


func _update_panel_focus_style() -> void:
	if _right_panel == null:
		return
	var s := StyleBoxFlat.new()
	s.bg_color = UiTokens.TILE
	s.shadow_color = UiTokens.SHADOW
	s.shadow_size = 22
	s.shadow_offset = Vector2(0.0, 16.0)
	if _right_column_focus:
		s.border_color = UiTokens.FOCUS_FILL
		s.set_border_width_all(3)
	_right_panel.add_theme_stylebox_override(&"panel", s)


# Public programmatic actions (used by UI and headless tests) ----------------

func select_database(db_id: String) -> void:
	if db_id != PatchRegistry.BUILTIN_DATABASE_ID:
		var info: Dictionary = _patches_by_id.get(db_id, {})
		if str(info.get("type", "")) != "database" or str(info.get("status", "")) != "ok":
			return
	if str(_draft_order.get("active_database", PatchRegistry.BUILTIN_DATABASE_ID)) == db_id:
		return
	_draft_order["active_database"] = db_id
	_selected_id = db_id
	apply_changes()


func toggle_overlay(patch_id: String) -> void:
	var info: Dictionary = _patches_by_id.get(patch_id, {})
	if str(info.get("type", "")) != "overlay" or str(info.get("status", "")) != "ok":
		return
	_selected_id = patch_id
	var enabled := _draft_enabled()
	if enabled.has(patch_id):
		enabled.erase(patch_id)
		_draft_order["enabled_overlays"] = enabled
		_recompute_conflicts()
		apply_changes()
		return

	# Enable and check conflicts; if overlapping, confirm conflicts before applying.
	enabled.append(patch_id)
	_draft_order["enabled_overlays"] = enabled
	_recompute_conflicts()
	if _overlay_has_conflict(patch_id):
		_rebuild_ui()
		open_conflicts(patch_id)
		return
	apply_changes()


func move_overlay(patch_id: String, delta: int) -> void:
	# Reorder enabled_overlays WITHOUT silently erasing manual category_order / items.
	var enabled := _draft_enabled()
	var idx := enabled.find(patch_id)
	if idx < 0:
		return
	var target := clampi(idx + delta, 0, enabled.size() - 1)
	if target == idx:
		return
	enabled.remove_at(idx)
	enabled.insert(target, patch_id)
	_draft_order["enabled_overlays"] = enabled
	_selected_id = patch_id
	_recompute_conflicts()
	apply_changes()


func open_conflicts(newly_enabled_id: String = "") -> void:
	_conflict_view.open(_draft_order, _patches_by_id, newly_enabled_id)
	var tr := get_node_or_null("/root/UiTransition")
	if tr != null and tr.has_method("show_target"):
		tr.call("show_target", _conflict_view)


func apply_changes() -> bool:
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("begin_named", &"patch_apply", -1, Color(-1.0, 0.0, 0.0, 0.0), true, true)
	var ok := PatchRegistry.apply_and_reload(_draft_order, true)
	if busy != null:
		busy.call("end_named", &"patch_apply")
	if ok:
		_reload_state_from_registry()
		_rebuild_ui()
		_hints.set_status(UiText.t("patches.status.changes_applied"), false)
	else:
		_hints.set_status(UiText.t("patches.status.apply_failed"), true)
	return ok


func start_import_archive(zip_path: String) -> void:
	if is_importing():
		return
	_import_zip_path = zip_path
	_import_display_name = zip_path.get_file()
	_pending_import_parsed = {}
	_show_import_overlay(UiText.t("patches.import.title_inspecting"), _import_display_name)
	_import_stage = "inspect"
	_import_job = PatchImporter.start_inspect_async(zip_path)


func _on_inspect_finished(info: Dictionary) -> void:
	if not bool(info.get("ok", false)):
		_hide_import_overlay()
		var err_msg := str(info.get("error", ""))
		_hints.set_status(err_msg if not err_msg.is_empty() else UiText.t("patches.status.import_failed"), true)
		import_finished.emit(false, "")
		return
	var parsed: Dictionary = info.get("_parsed", {})
	var display := "%s (%s)" % [str(info.get("name", _import_display_name)), str(info.get("patch_id", ""))]
	if bool(info.get("needs_confirm", false)):
		_hide_import_overlay()
		_pending_import_path = _import_zip_path
		_pending_import_parsed = parsed
		_import_display_name = display
		_modal_mode = "replace_import"
		var confirm_key := "A" if _using_gamepad() else "ENTER"
		var cancel_key := "B" if _using_gamepad() else "ESC"
		_modal.open(
			UiText.t("patches.modal.replace_body", {
				"name": str(info.get("name", "")),
				"id": str(info.get("patch_id", "")),
			}),
			[
				{"id": "replace", "label": UiText.t("patches.modal.replace_btn"), "key": confirm_key},
				{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": cancel_key},
			]
		)
		return
	_finish_import_archive(_import_zip_path, false, parsed, display)


func _finish_import_archive(
	zip_path: String,
	replace: bool,
	cached_parsed: Dictionary = {},
	display_name: String = ""
) -> void:
	var title_sub := display_name if not display_name.is_empty() else zip_path.get_file()
	_import_display_name = title_sub
	_show_import_overlay(UiText.t("patches.import.title_importing"), title_sub)
	_import_stage = "extract"
	_import_job = PatchImporter.start_import_async(zip_path, replace, cached_parsed)


func _on_extract_finished(res: Dictionary) -> void:
	_import_cancelling = false
	if _modal != null and _modal.is_open() and _modal_mode == "cancel_import":
		_modal_mode = ""
		_modal.close()
	if not bool(res.get("ok", false)):
		_hide_import_overlay()
		var err_msg := str(res.get("error", ""))
		_hints.set_status(err_msg if not err_msg.is_empty() else UiText.t("patches.status.import_failed"), true)
		import_finished.emit(false, str(res.get("patch_id", "")))
		return
	if _import_stats_lbl != null:
		_import_stats_lbl.text = UiText.t("patches.import.reloading_registry")
	if bool(res.get("replaced_active", false)):
		PatchRegistry.apply_and_reload({}, true)
	else:
		PatchRegistry.shared()._invalidate_loaded_state()
		PatchRegistry.ensure_manifest_ready()
	_hide_import_overlay()
	_reload_state_from_registry()
	var pid := str(res.get("patch_id", _selected_id))
	_selected_id = pid
	_rebuild_ui()
	_hints.set_status(UiText.t("patches.status.imported", {"id": pid}), false)
	import_finished.emit(true, pid)


func _open_cancel_import_modal() -> void:
	if _import_job == null or _import_stage != "extract" or _import_cancelling:
		return
	_modal_mode = "cancel_import"
	var confirm_key := "A" if _using_gamepad() else "ENTER"
	_modal.open(
		UiText.t("patches.modal.cancel_import_body"),
		[
			{"id": "continue", "label": UiText.t("patches.modal.continue_import_btn"), "key": confirm_key},
			{"id": "cancel_import", "label": UiText.t("patches.modal.cancel_import_btn"), "key": confirm_key},
		]
	)


func _request_cancel_import() -> void:
	if _import_job != null and _import_stage == "extract":
		_import_cancelling = true
		_import_job.request_cancel()
		if _import_cancel_hint != null:
			_import_cancel_hint.text = UiText.t("patches.import.cancelling_hint")
		if _import_stats_lbl != null:
			_import_stats_lbl.text = UiText.t("patches.import.cancelling_stats")


# Internal UI build & state --------------------------------------------------

func _reload_state_from_registry() -> void:
	PatchRegistry.ensure_manifest_ready()
	_all_patches = PatchRegistry.all_patches()
	_patches_by_id = PatchRegistry.patches_by_id()
	_saved_order = PatchRegistry.current_load_order()
	_draft_order = _saved_order.duplicate(true)
	_recompute_conflicts()


func _recompute_conflicts() -> void:
	_conflict_data = PatchConflicts.compute(
		_patches_by_id, _draft_enabled(),
		_draft_order.get("conflict_resolutions", {}) as Dictionary
	)


func _overlay_has_conflict(patch_id: String) -> bool:
	return _overlay_conflict_count(patch_id) > 0


func _overlay_conflict_count(patch_id: String) -> int:
	var by_patch: Dictionary = _conflict_data.get("by_patch", {})
	return int(by_patch.get(patch_id, 0))


func _draft_enabled() -> Array[String]:
	var out: Array[String] = []
	for x in Array(_draft_order.get("enabled_overlays", [])):
		out.append(str(x))
	return out


func _build() -> void:
	if _built:
		return
	_built = true
	mouse_filter = Control.MOUSE_FILTER_STOP

	_breadcrumb = UiBreadcrumb.new()
	_breadcrumb.name = "Breadcrumb"
	_breadcrumb.set_items([
		UiText.t("settings.page.default"),
		UiText.t("patches.crumb.datapacks"),
	])
	add_child(_breadcrumb)

	_left_panel = _make_card_panel("LeftPanel")
	add_child(_left_panel)

	_left_scroll = ScrollContainer.new()
	_left_scroll.name = "LeftScroll"
	_left_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_left_panel.add_child(_left_scroll)

	_left_box = VBoxContainer.new()
	_left_box.name = "LeftBox"
	_left_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_left_box.add_theme_constant_override(&"separation", 8)
	_left_scroll.add_child(_left_box)

	_right_panel = _make_card_panel("RightPanel")
	add_child(_right_panel)

	_detail_title = Label.new()
	_detail_title.name = "DetailTitle"
	_detail_title.add_theme_font_override(&"font", UiTheme.barlow(800))
	_detail_title.add_theme_font_size_override(&"font_size", 32)
	_detail_title.add_theme_color_override(&"font_color", UiTokens.INK)
	_detail_title.clip_text = true
	_right_panel.add_child(_detail_title)

	_detail_meta = Label.new()
	_detail_meta.name = "DetailMeta"
	_detail_meta.add_theme_font_override(&"font", UiTheme.inter(600))
	_detail_meta.add_theme_font_size_override(&"font_size", 14)
	_detail_meta.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_right_panel.add_child(_detail_meta)

	_detail_body = RichTextLabel.new()
	_detail_body.name = "DetailBody"
	_detail_body.bbcode_enabled = false
	_detail_body.fit_content = false
	_detail_body.add_theme_font_override(&"normal_font", UiTheme.inter(500))
	_detail_body.add_theme_font_size_override(&"normal_font_size", 16)
	_detail_body.add_theme_color_override(&"default_color", UiTokens.INK)
	_right_panel.add_child(_detail_body)

	_action_box = VBoxContainer.new()
	_action_box.name = "Actions"
	_action_box.add_theme_constant_override(&"separation", 10)
	_right_panel.add_child(_action_box)

	_toggle_btn = _make_action_button(UiText.t("patches.btn.enable"))
	_toggle_btn.pressed.connect(_on_toggle_selected_clicked)
	_toggle_btn.focus_entered.connect(_on_action_focused)
	_action_box.add_child(_toggle_btn)

	_move_up_btn = _make_action_button(UiText.t("patches.btn.move_up"))
	_move_up_btn.pressed.connect(_on_move_selected_up)
	_move_up_btn.focus_entered.connect(_on_action_focused)
	_action_box.add_child(_move_up_btn)

	_move_down_btn = _make_action_button(UiText.t("patches.btn.move_down"))
	_move_down_btn.pressed.connect(_on_move_selected_down)
	_move_down_btn.focus_entered.connect(_on_action_focused)
	_action_box.add_child(_move_down_btn)

	_delete_btn = _make_action_button(UiText.t("patches.btn.delete"))
	_delete_btn.pressed.connect(_on_delete_selected_clicked)
	_delete_btn.focus_entered.connect(_on_action_focused)
	_action_box.add_child(_delete_btn)

	_hints = HINTS_SCENE.instantiate() as UiHintsBar
	_hints.name = "Hints"
	add_child(_hints)

	_conflict_view = CONFLICT_SCENE.instantiate() as PatchConflictView
	_conflict_view.name = "PatchConflictView"
	_conflict_view.visible = false
	_conflict_view.confirmed.connect(_on_conflicts_confirmed)
	_conflict_view.cancelled.connect(_on_conflicts_cancelled)
	add_child(_conflict_view)

	_build_import_overlay()

	_modal = UI_MODAL.new()
	_modal.name = "Modal"
	_modal.z_index = 120
	_modal.action_chosen.connect(_on_modal_action)
	_modal.closed.connect(_on_modal_closed)
	add_child(_modal)


func _layout() -> void:
	if not _built:
		return
	var design_w := UiTokens.DESIGN_SIZE.x
	var design_h := UiTokens.DESIGN_SIZE.y
	var hints_h := _hints.height()
	var total_h := UiTokens.TAB_H + UiTokens.GAP + UiTokens.GRID_H + UiTokens.HINTS_GAP + hints_h
	var left := (design_w - UiTokens.PANEL_W) * 0.5
	var top := (design_h - total_h) * 0.5

	_breadcrumb.position = Vector2(left, top)
	_breadcrumb.size = Vector2(UiTokens.PANEL_W, UiTokens.TAB_H)

	var body_y := top + UiTokens.TAB_H + UiTokens.GAP
	var left_w := 860.0
	var gap := 16.0
	var right_w := UiTokens.PANEL_W - left_w - gap

	_left_panel.position = Vector2(left, body_y)
	_left_panel.size = Vector2(left_w, UiTokens.GRID_H)
	_left_scroll.position = Vector2(20.0, 20.0)
	_left_scroll.size = Vector2(left_w - 40.0, UiTokens.GRID_H - 40.0)

	_right_panel.position = Vector2(left + left_w + gap, body_y)
	_right_panel.size = Vector2(right_w, UiTokens.GRID_H)
	var rpad := 24.0
	var rw := right_w - rpad * 2.0
	_detail_title.position = Vector2(rpad, 20.0)
	_detail_title.size = Vector2(rw, 40.0)
	_detail_meta.position = Vector2(rpad, 64.0)
	_detail_meta.size = Vector2(rw, 22.0)
	_detail_body.position = Vector2(rpad, 96.0)
	_detail_body.size = Vector2(rw, UiTokens.GRID_H - 320.0)
	_action_box.position = Vector2(rpad, UiTokens.GRID_H - 210.0)
	_action_box.size = Vector2(rw, 190.0)

	_hints.position = Vector2(left, body_y + UiTokens.GRID_H + UiTokens.HINTS_GAP)
	_hints.size = Vector2(UiTokens.PANEL_W, hints_h)

	if _conflict_view != null:
		_conflict_view.position = Vector2.ZERO
		_conflict_view.size = UiTokens.DESIGN_SIZE
	if _modal != null:
		_modal.position = Vector2.ZERO
		_modal.size = UiTokens.DESIGN_SIZE
	_layout_import_overlay()


func _rebuild_ui() -> void:
	for child in _left_box.get_children():
		_left_box.remove_child(child)
		child.queue_free()
	_nav_items.clear()

	var active_db := str(_draft_order.get("active_database", PatchRegistry.BUILTIN_DATABASE_ID))

	# Section 1: DATABASE (1 ACTIVE)
	_left_box.add_child(_make_section_header(UiText.t("patches.section.database")))
	var builtin_btn := _make_list_row(
		"%s  %s" % [
			"(●)" if active_db == PatchRegistry.BUILTIN_DATABASE_ID else "( )",
			UiText.t("patches.builtin_base_name"),
		],
		active_db == PatchRegistry.BUILTIN_DATABASE_ID,
		false
	)
	builtin_btn.pressed.connect(_enter_details.bind(PatchRegistry.BUILTIN_DATABASE_ID, ""))
	builtin_btn.focus_entered.connect(_on_item_focused.bind(PatchRegistry.BUILTIN_DATABASE_ID, ""))
	_left_box.add_child(builtin_btn)
	_nav_items.append({"kind": "pack", "id": PatchRegistry.BUILTIN_DATABASE_ID, "path": "", "control": builtin_btn})

	for entry in _all_patches:
		if str(entry.get("type", "")) != "database":
			continue
		var pid := str(entry.get("id", ""))
		var epath := str(entry.get("path", ""))
		var ok := str(entry.get("status", "")) == "ok" and str(entry.get("duplicate_warning", "")).is_empty()
		var selected := (active_db == pid and ok)
		var badge := ("  " + UiText.t("patches.badge.error")) if not ok else ""
		var btn := _make_list_row(
			"%s  %s%s" % ["(●)" if selected else "( )", str(entry.get("name", pid)), badge],
			selected,
			not ok
		)
		btn.pressed.connect(_enter_details.bind(pid, epath))
		btn.focus_entered.connect(_on_item_focused.bind(pid, epath))
		_left_box.add_child(btn)
		_nav_items.append({"kind": "pack", "id": pid, "path": epath, "control": btn})

	# Section 2: OVERLAY PATCHES (PRIORITY TOP -> BOTTOM)
	_left_box.add_child(_make_section_header(UiText.t("patches.section.overlays")))
	var enabled := _draft_enabled()
	var overlays_ordered: Array[Dictionary] = []
	var seen_ov := {}
	for pid in enabled:
		if _patches_by_id.has(pid) and str((_patches_by_id[pid] as Dictionary).get("type", "")) == "overlay":
			overlays_ordered.append(_patches_by_id[pid])
			seen_ov[pid] = true
	for entry in _all_patches:
		var etype := str(entry.get("type", ""))
		if etype != "overlay" and not (etype.is_empty() and str(entry.get("status", "")) != "ok"):
			continue
		var pid := str(entry.get("id", ""))
		if seen_ov.has(pid) and str(entry.get("duplicate_warning", "")).is_empty():
			continue
		overlays_ordered.append(entry)

	if overlays_ordered.is_empty():
		var none_lbl := Label.new()
		none_lbl.text = UiText.t("patches.empty_overlays", {"path": PatchRegistry.local_patches_root()})
		none_lbl.add_theme_font_override(&"font", UiTheme.inter(500))
		none_lbl.add_theme_font_size_override(&"font_size", 15)
		none_lbl.add_theme_color_override(&"font_color", UiTokens.INK_2)
		_left_box.add_child(none_lbl)

	for entry in overlays_ordered:
		var pid := str(entry.get("id", ""))
		var epath := str(entry.get("path", ""))
		var is_dup := not str(entry.get("duplicate_warning", "")).is_empty()
		var ok := str(entry.get("status", "")) == "ok" and not is_dup
		var is_on := ok and enabled.has(pid)
		var row_hbox := HBoxContainer.new()
		row_hbox.add_theme_constant_override(&"separation", 6)
		_left_box.add_child(row_hbox)

		var badges: Array[String] = []
		if not ok:
			badges.append(UiText.t("patches.badge.error"))
		else:
			var c_count := _overlay_conflict_count(pid) if is_on else 0
			if c_count > 0:
				badges.append(UiText.plural("patches.badge.conflicts", c_count))
			if _is_compat_warning(entry, active_db):
				badges.append(UiText.t("patches.badge.compat"))
		var suffix := ("  " + " ".join(badges)) if not badges.is_empty() else ""
		var main_btn := _make_list_row(
			"%s  %s%s" % ["[✓]" if is_on else "[ ]", str(entry.get("name", pid)), suffix],
			is_on,
			not ok
		)
		main_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		main_btn.pressed.connect(_enter_details.bind(pid, epath))
		main_btn.focus_entered.connect(_on_item_focused.bind(pid, epath))
		row_hbox.add_child(main_btn)
		_nav_items.append({"kind": "pack", "id": pid, "path": epath, "control": main_btn})

		if is_on:
			var up_btn := _make_small_button("↑")
			up_btn.disabled = enabled.find(pid) <= 0
			up_btn.pressed.connect(move_overlay.bind(pid, -1))
			row_hbox.add_child(up_btn)

			var down_btn := _make_small_button("↓")
			down_btn.disabled = enabled.find(pid) >= enabled.size() - 1
			down_btn.pressed.connect(move_overlay.bind(pid, 1))
			row_hbox.add_child(down_btn)

	# Section 3: MANAGER ACTIONS (directly accessible from the list)
	_left_box.add_child(_make_section_header(UiText.t("patches.section.actions")))
	var import_row := _make_list_row(UiText.t("patches.action.import_zip_row"), false, false)
	import_row.pressed.connect(_on_import_clicked)
	import_row.focus_entered.connect(_on_item_focused.bind("__action:import", ""))
	_left_box.add_child(import_row)
	_nav_items.append({"kind": "action", "id": "__action:import", "path": "", "control": import_row})

	var total_conf := int(_conflict_data.get("total", 0))
	var conf_row := _make_list_row(
		UiText.t("patches.action.resolve_conflicts_count", {"count": total_conf}),
		total_conf > 0,
		false
	)
	conf_row.disabled = total_conf <= 0
	conf_row.pressed.connect(open_conflicts.bind(""))
	conf_row.focus_entered.connect(_on_item_focused.bind("__action:conflicts", ""))
	_left_box.add_child(conf_row)
	_nav_items.append({"kind": "action", "id": "__action:conflicts", "path": "", "control": conf_row})

	var folder_row := _make_list_row(UiText.t("patches.action.open_folder"), false, false)
	folder_row.pressed.connect(_on_open_folder_clicked)
	folder_row.focus_entered.connect(_on_item_focused.bind("__action:folder", ""))
	_left_box.add_child(folder_row)
	_nav_items.append({"kind": "action", "id": "__action:folder", "path": "", "control": folder_row})

	# Re-sync _focus_idx with _selected_id after rebuild
	var found_idx := -1
	for i in range(_nav_items.size()):
		var it: Dictionary = _nav_items[i]
		if str(it.get("id", "")) == _selected_id and (_selected_path.is_empty() or str(it.get("path", "")) == _selected_path):
			found_idx = i
			break
	if found_idx >= 0:
		_focus_idx = found_idx
	else:
		_focus_idx = 0
		if not _nav_items.is_empty():
			_selected_id = str(_nav_items[0].get("id", PatchRegistry.BUILTIN_DATABASE_ID))
			_selected_path = str(_nav_items[0].get("path", ""))

	_update_panel_focus_style()
	_refresh_inspector()
	if _right_column_focus and not _has_enabled_pack_action():
		_right_column_focus = false
		_update_panel_focus_style()
	if _right_column_focus:
		var focused := get_viewport().gui_get_focus_owner()
		if not (focused is Button) or not _action_buttons().has(focused) or not (focused as Button).visible or (focused as Button).disabled:
			_focus_action_button(0)
	else:
		_focus_left_current()
	_refresh_hints()


func _selected_patch_entry() -> Dictionary:
	if _selected_id == PatchRegistry.BUILTIN_DATABASE_ID or _selected_id.begins_with("__action:"):
		return {}
	if not _selected_path.is_empty():
		for e in _all_patches:
			if str(e.get("path", "")) == _selected_path:
				return e
	if _patches_by_id.has(_selected_id):
		return _patches_by_id[_selected_id]
	for e in _all_patches:
		if str(e.get("id", "")) == _selected_id:
			return e
	return {}


func _on_toggle_selected_clicked() -> void:
	if _selected_id == PatchRegistry.BUILTIN_DATABASE_ID:
		select_database(PatchRegistry.BUILTIN_DATABASE_ID)
		return
	var info := _selected_patch_entry()
	var ptype := str(info.get("type", ""))
	if ptype == "database":
		select_database(_selected_id)
	elif ptype == "overlay":
		toggle_overlay(_selected_id)


func _on_move_selected_up() -> void:
	move_overlay(_selected_id, -1)


func _on_move_selected_down() -> void:
	move_overlay(_selected_id, 1)


func _on_delete_selected_clicked() -> void:
	var info := _selected_patch_entry()
	if info.is_empty() or bool(info.get("read_only", false)):
		return
	_pending_delete_id = str(info.get("id", _selected_id))
	_pending_delete_path = str(info.get("path", _selected_path))
	_modal_mode = "delete_patch"
	var confirm_key := "A" if _using_gamepad() else "ENTER"
	var cancel_key := "B" if _using_gamepad() else "ESC"
	_modal.open(
		UiText.t("patches.modal.delete_body", {"name": str(info.get("name", _pending_delete_id))}),
		[
			{"id": "delete", "label": UiText.t("patches.modal.delete_btn"), "key": confirm_key},
			{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": cancel_key},
		]
	)


func _start_delete_patch_async(patch_id: String, patch_path: String, display_name: String) -> void:
	if is_importing():
		return
	_active_delete_id = patch_id
	_active_delete_path = patch_path
	var label := display_name if not display_name.is_empty() else (patch_id if not patch_id.is_empty() else patch_path.get_file())
	_import_stage = "delete"
	_show_import_overlay(UiText.t("patches.import.title_deleting"), label)
	_import_job = PatchImporter.start_delete_async(patch_id, patch_path)


func _on_delete_finished(res: Dictionary) -> void:
	var patch_id := _active_delete_id
	var patch_path := _active_delete_path
	_active_delete_id = ""
	_active_delete_path = ""
	if not bool(res.get("ok", false)):
		_hide_import_overlay()
		var err_msg := str(res.get("error", ""))
		_hints.set_status(err_msg if not err_msg.is_empty() else UiText.t("patches.status.delete_failed"), true)
		return
	if _import_stats_lbl != null:
		_import_stats_lbl.text = UiText.t("patches.import.reloading_registry")
	_finalize_patch_deletion(patch_id, patch_path, bool(res.get("was_active", false)))
	_hide_import_overlay()


func delete_patch_now(patch_id: String, patch_path: String = "") -> bool:
	var res := PatchImporter.delete_patch(patch_id, patch_path)
	if not bool(res.get("ok", false)):
		var err_msg := str(res.get("error", ""))
		_hints.set_status(err_msg if not err_msg.is_empty() else UiText.t("patches.status.delete_failed"), true)
		return false
	_finalize_patch_deletion(patch_id, patch_path, bool(res.get("was_active", false)))
	return true


func _finalize_patch_deletion(patch_id: String, patch_path: String, was_active: bool) -> void:
	# Clean deleted patch from both draft and saved orders.
	_strip_patch_from_order(_draft_order, patch_id)
	_strip_patch_from_order(_saved_order, patch_id)
	if was_active:
		PatchRegistry.apply_and_reload(_saved_order, true)
	else:
		PatchRegistry.shared()._invalidate_loaded_state()
		PatchRegistry.ensure_manifest_ready()

	_right_column_focus = false
	_reload_state_from_registry()
	_selected_id = PatchRegistry.BUILTIN_DATABASE_ID
	_selected_path = ""
	_focus_idx = 0
	_rebuild_ui()
	var deleted_id := patch_id if not patch_id.is_empty() else patch_path.get_file()
	_hints.set_status(UiText.t("patches.status.deleted", {"id": deleted_id}), false)


static func _strip_patch_from_order(order: Dictionary, patch_id: String) -> void:
	if patch_id.is_empty():
		return
	if str(order.get("active_database", "")) == patch_id:
		order["active_database"] = PatchRegistry.BUILTIN_DATABASE_ID
	var enabled: Array = Array(order.get("enabled_overlays", []))
	enabled.erase(patch_id)
	order["enabled_overlays"] = enabled
	var res: Dictionary = order.get("conflict_resolutions", {})
	var cat_order: Dictionary = res.get("category_order", {})
	for cat in cat_order.keys():
		var arr: Array = Array(cat_order[cat])
		arr.erase(patch_id)
		cat_order[cat] = arr
	var items_map: Dictionary = res.get("items", {})
	var to_erase: Array = []
	for k in items_map.keys():
		if str(items_map[k]) == patch_id:
			to_erase.append(k)
	for k in to_erase:
		items_map.erase(k)


func _on_action_focused() -> void:
	if not _right_column_focus:
		_right_column_focus = true
		_update_panel_focus_style()
		_refresh_hints()


func _refresh_pack_actions() -> void:
	if _action_box == null:
		return
	if _selected_id.begins_with("__action:"):
		_action_box.visible = false
		return
	_action_box.visible = true
	var active_db := str(_draft_order.get("active_database", PatchRegistry.BUILTIN_DATABASE_ID))

	_move_up_btn.visible = false
	_move_down_btn.visible = false

	if _selected_id == PatchRegistry.BUILTIN_DATABASE_ID:
		if active_db == PatchRegistry.BUILTIN_DATABASE_ID:
			_toggle_btn.text = UiText.t("patches.btn.active_database")
			_toggle_btn.disabled = true
		else:
			_toggle_btn.text = UiText.t("patches.btn.select_database")
			_toggle_btn.disabled = false
		_delete_btn.visible = false
		return

	var info := _selected_patch_entry()
	var is_read_only := bool(info.get("read_only", false))
	_delete_btn.visible = true
	_delete_btn.disabled = is_read_only
	_delete_btn.text = UiText.t("patches.btn.read_only_external") if is_read_only else UiText.t("patches.btn.delete")

	if info.is_empty():
		_toggle_btn.text = UiText.t("patches.btn.unavailable")
		_toggle_btn.disabled = true
		return
	var ok := str(info.get("status", "")) == "ok" and str(info.get("duplicate_warning", "")).is_empty()
	if not ok:
		_toggle_btn.text = UiText.t("patches.btn.unavailable")
		_toggle_btn.disabled = true
		return

	var ptype := str(info.get("type", ""))
	if ptype == "database":
		if active_db == _selected_id:
			_toggle_btn.text = UiText.t("patches.btn.active_database")
			_toggle_btn.disabled = true
		else:
			_toggle_btn.text = UiText.t("patches.btn.select_database")
			_toggle_btn.disabled = false
	elif ptype == "overlay":
		var enabled := _draft_enabled()
		var idx := enabled.find(_selected_id)
		var is_on := idx >= 0
		_toggle_btn.text = UiText.t("patches.btn.disable") if is_on else UiText.t("patches.btn.enable")
		_toggle_btn.disabled = false
		if is_on and enabled.size() > 1:
			_move_up_btn.visible = true
			_move_up_btn.disabled = idx <= 0
			_move_down_btn.visible = true
			_move_down_btn.disabled = idx >= enabled.size() - 1
	else:
		_toggle_btn.text = UiText.t("patches.btn.unavailable")
		_toggle_btn.disabled = true


func _refresh_inspector() -> void:
	_refresh_pack_actions()
	if _selected_id == "__action:import":
		_detail_title.text = UiText.t("patches.detail.import_title")
		_detail_meta.text = UiText.t("patches.detail.import_meta")
		_detail_body.text = UiText.t("patches.detail.import_body")
		return
	if _selected_id == "__action:conflicts":
		_detail_title.text = UiText.t("patches.detail.conflicts_title")
		_detail_meta.text = UiText.plural("patches.detail.conflicts_meta", int(_conflict_data.get("total", 0)))
		_detail_body.text = UiText.t("patches.detail.conflicts_body")
		return
	if _selected_id == "__action:folder":
		_detail_title.text = UiText.t("patches.action.open_folder")
		_detail_meta.text = UiText.t("patches.detail.folder_meta")
		_detail_body.text = UiText.t("patches.detail.folder_body", {"path": PatchRegistry.local_patches_root()})
		return
	if _selected_id == PatchRegistry.BUILTIN_DATABASE_ID:
		_detail_title.text = UiText.upper(UiText.t("patches.builtin_base_name"))
		_detail_meta.text = UiText.t("patches.detail.builtin_meta", {"id": PatchRegistry.BUILTIN_DATABASE_ID})
		_detail_body.text = UiText.t("patches.detail.builtin_body")
		return
	var info := _selected_patch_entry()
	if info.is_empty():
		_detail_title.text = UiText.t("patches.detail.no_selection")
		_detail_meta.text = ""
		_detail_body.text = ""
		return
	_detail_title.text = UiText.upper(str(info.get("name", _selected_id)))
	var ptype_raw := str(info.get("type", ""))
	var ptype_lbl := UiText.t("patches.type.database") if ptype_raw == "database" \
		else (UiText.t("patches.type.overlay") if ptype_raw == "overlay" else UiText.upper(ptype_raw))
	var author_raw := str(info.get("author", "")).strip_edges()
	var author_lbl := author_raw if not author_raw.is_empty() else UiText.t("patches.detail.author_unknown")
	_detail_meta.text = UiText.t("patches.detail.pack_meta", {
		"type": ptype_lbl,
		"version": str(info.get("version", "1.0.0")),
		"author": author_lbl,
		"id": str(info.get("id", "")),
	})
	var lines: Array[String] = []
	var desc := str(info.get("description", "")).strip_edges()
	if not desc.is_empty():
		lines.append(desc)
	lines.append(UiText.t("patches.detail.path", {"path": str(info.get("path", ""))}))
	var counts: Dictionary = info.get("counts", info.get("content_counts", {}))
	if not counts.is_empty():
		var parts: Array[String] = []
		for k in counts.keys():
			var ks := str(k)
			var val = counts[k]
			if typeof(val) == TYPE_BOOL:
				if bool(val) and ks.begins_with("has_"):
					parts.append(PatchConflictView._category_label(ks.substr(4)))
			elif int(val) > 0:
				parts.append("%s: %d" % [PatchConflictView._category_label(ks), int(val)])
		if not parts.is_empty():
			lines.append(UiText.t("patches.detail.contents", {"items": ", ".join(parts)}))
	if str(info.get("status", "")) != "ok":
		var err_msg := str(info.get("error_message", info.get("error", "")))
		if err_msg.is_empty():
			err_msg = UiText.t("patches.err.invalid_patch")
		lines.append(UiText.t("patches.detail.error", {"error": err_msg}))
	if not str(info.get("duplicate_warning", "")).is_empty():
		lines.append(UiText.t("patches.detail.duplicate", {"warning": str(info.get("duplicate_warning", ""))}))
	if _is_compat_warning(info, str(_draft_order.get("active_database", PatchRegistry.BUILTIN_DATABASE_ID))):
		lines.append(UiText.t("patches.detail.compat_warning"))
	var manual_rules := _count_manual_rules_for(_selected_id)
	if manual_rules > 0:
		lines.append(UiText.t("patches.detail.manual_rules", {"count": manual_rules}))
	_detail_body.text = "\n\n".join(lines)


func _count_manual_rules_for(pid: String) -> int:
	var n := 0
	var res: Dictionary = _draft_order.get("conflict_resolutions", {})
	var cat_order: Dictionary = res.get("category_order", {})
	for cat in cat_order.keys():
		if Array(cat_order[cat]).has(pid):
			n += 1
	var items_map: Dictionary = res.get("items", {})
	for k in items_map.keys():
		if str(items_map[k]) == pid:
			n += 1
	return n


func _is_compat_warning(entry: Dictionary, active_db: String) -> bool:
	var compat: Array = entry.get("compatible_datapacks", [])
	return not compat.is_empty() and not compat.has("*") and not compat.has(active_db)


func _on_item_focused(pid: String, patch_path: String = "") -> void:
	var was_right := _right_column_focus
	_right_column_focus = false
	_selected_id = pid
	_selected_path = patch_path
	for i in range(_nav_items.size()):
		var it: Dictionary = _nav_items[i]
		if str(it.get("id", "")) == pid and (patch_path.is_empty() or str(it.get("path", "")) == patch_path):
			_focus_idx = i
			break
	if was_right:
		_update_panel_focus_style()
	_refresh_inspector()
	_refresh_hints()


func _move_left_focus(delta: int) -> void:
	if _nav_items.is_empty():
		return
	var tries := _nav_items.size()
	var idx := _focus_idx
	while tries > 0:
		idx = posmod(idx + delta, _nav_items.size())
		var ctrl := _nav_items[idx].get("control") as BaseButton
		if ctrl != null and is_instance_valid(ctrl) and not ctrl.disabled:
			_focus_idx = idx
			_focus_left_current()
			return
		tries -= 1


func _focus_left_current() -> void:
	if _nav_items.is_empty():
		return
	_focus_idx = clampi(_focus_idx, 0, _nav_items.size() - 1)
	var ctrl := _nav_items[_focus_idx].get("control") as Control
	if ctrl != null and is_instance_valid(ctrl):
		ctrl.grab_focus()
		_left_scroll.ensure_control_visible(ctrl)


func _action_buttons() -> Array[Button]:
	return [_toggle_btn, _move_up_btn, _move_down_btn, _delete_btn]


func _focus_action_button(start_idx: int) -> void:
	var btns := _action_buttons()
	for offset in range(btns.size()):
		var b := btns[posmod(start_idx + offset, btns.size())]
		if b != null and b.visible and not b.disabled:
			b.grab_focus()
			return


func _move_action_focus(delta: int) -> void:
	var btns := _action_buttons()
	var cur := 0
	var focused := get_viewport().gui_get_focus_owner()
	for i in range(btns.size()):
		if btns[i] == focused:
			cur = i
			break
	for step in range(1, btns.size() + 1):
		var idx := posmod(cur + delta * step, btns.size())
		if btns[idx].visible and not btns[idx].disabled:
			btns[idx].grab_focus()
			return


func _on_conflicts_confirmed(updated_order: Dictionary) -> void:
	_draft_order = updated_order.duplicate(true)
	_recompute_conflicts()
	apply_changes()


func _on_conflicts_cancelled(newly_enabled_id: String) -> void:
	if not newly_enabled_id.is_empty():
		var enabled := _draft_enabled()
		enabled.erase(newly_enabled_id)
		_draft_order["enabled_overlays"] = enabled
		_recompute_conflicts()
		_rebuild_ui()


func _on_modal_action(id: String) -> void:
	# Snapshot pending state BEFORE _modal.close(), because close() synchronously
	# emits `closed` -> _on_modal_closed() which clears all pending fields.
	var mode := _modal_mode
	var pending_import_path := _pending_import_path
	var pending_import_parsed := _pending_import_parsed
	var display_name := _import_display_name
	var pending_delete_id := _pending_delete_id
	var pending_delete_path := _pending_delete_path
	_modal_mode = ""
	_pending_import_path = ""
	_pending_import_parsed = {}
	_pending_delete_id = ""
	_pending_delete_path = ""
	_modal.close()
	if mode == "replace_import":
		if id == "replace" and not pending_import_path.is_empty():
			_finish_import_archive(pending_import_path, true, pending_import_parsed, display_name)
	elif mode == "delete_patch":
		if id == "delete" and (not pending_delete_id.is_empty() or not pending_delete_path.is_empty()):
			var del_info := _selected_patch_entry()
			var del_label := str(del_info.get("name", pending_delete_id))
			_start_delete_patch_async(pending_delete_id, pending_delete_path, del_label)
	elif mode == "cancel_import":
		if id == "cancel_import":
			_request_cancel_import()


func _on_modal_closed() -> void:
	_modal_mode = ""
	_pending_import_path = ""
	_pending_import_parsed = {}
	_pending_delete_id = ""
	_pending_delete_path = ""
	if is_importing():
		return
	if _right_column_focus:
		_focus_action_button(0)
	else:
		_focus_left_current()


func _on_import_clicked() -> void:
	if DisplayServer.get_name() == "headless":
		return
	if _file_dialog == null:
		_file_dialog = FileDialog.new()
		_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_file_dialog.use_native_dialog = true
		_file_dialog.filters = PackedStringArray(["*.zip, *.ofpatch ; " + UiText.t("patches.dialog.filter_label")])
		_file_dialog.file_selected.connect(start_import_archive)
		add_child(_file_dialog)
	_file_dialog.popup_centered_ratio(0.6)


func _on_open_folder_clicked() -> void:
	var dir_path := PatchRegistry.local_patches_root()
	DirAccess.make_dir_recursive_absolute(dir_path)
	if DisplayServer.get_name() != "headless":
		OS.shell_open(dir_path)


func _host_window_scrim() -> void:
	if _window_scrim != null and is_instance_valid(_window_scrim):
		return
	var host := get_parent()
	if host == null:
		return
	var root_host := host.get_parent()
	if root_host == null:
		return
	_window_scrim = ColorRect.new()
	_window_scrim.name = "WindowScrim"
	_window_scrim.color = WINDOW_SCRIM
	_window_scrim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_window_scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root_host.add_child(_window_scrim)
	root_host.move_child(_window_scrim, host.get_index())


func _release_window_scrim() -> void:
	if _window_scrim != null and is_instance_valid(_window_scrim):
		_window_scrim.queue_free()
	_window_scrim = null


func _build_import_overlay() -> void:
	_import_overlay = UiModalShell.new()
	_import_overlay.name = "ImportProgressOverlay"
	_import_overlay.visible = false
	_import_overlay.z_index = 100
	_import_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_import_overlay)

	_import_scrim = ColorRect.new()
	_import_scrim.name = "Scrim"
	_import_scrim.color = UiModalShell.SHELL_SCRIM
	_import_scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_import_scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	_import_overlay.add_child(_import_scrim)

	_import_card = _make_card_panel("ImportCard")
	_import_overlay.add_child(_import_card)

	_import_title_lbl = Label.new()
	_import_title_lbl.text = UiText.t("patches.import.title_importing")
	_import_title_lbl.add_theme_font_override(&"font", UiTheme.barlow(800))
	_import_title_lbl.add_theme_font_size_override(&"font_size", 28)
	_import_title_lbl.add_theme_color_override(&"font_color", UiTokens.INK)
	_import_card.add_child(_import_title_lbl)

	_import_pct_lbl = Label.new()
	_import_pct_lbl.text = ""
	_import_pct_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_import_pct_lbl.add_theme_font_override(&"font", UiTheme.barlow(800))
	_import_pct_lbl.add_theme_font_size_override(&"font_size", 28)
	_import_pct_lbl.add_theme_color_override(&"font_color", UiTokens.FOCUS_FILL)
	_import_card.add_child(_import_pct_lbl)

	_import_sub_lbl = Label.new()
	_import_sub_lbl.text = ""
	_import_sub_lbl.clip_text = true
	_import_sub_lbl.add_theme_font_override(&"font", UiTheme.inter(600))
	_import_sub_lbl.add_theme_font_size_override(&"font_size", 15)
	_import_sub_lbl.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_import_card.add_child(_import_sub_lbl)

	_import_bar_bg = ColorRect.new()
	_import_bar_bg.name = "ProgressBarTrack"
	_import_bar_bg.color = Color(UiTokens.INK, 0.12)
	_import_card.add_child(_import_bar_bg)

	_import_bar_fill = ColorRect.new()
	_import_bar_fill.name = "ProgressBarFill"
	_import_bar_fill.color = UiTokens.FOCUS_FILL
	_import_bar_bg.add_child(_import_bar_fill)

	_import_stats_lbl = Label.new()
	_import_stats_lbl.text = UiText.t("patches.import.stats_inspecting")
	_import_stats_lbl.clip_text = true
	_import_stats_lbl.add_theme_font_override(&"font", UiTheme.inter(600))
	_import_stats_lbl.add_theme_font_size_override(&"font_size", 15)
	_import_stats_lbl.add_theme_color_override(&"font_color", UiTokens.INK)
	_import_card.add_child(_import_stats_lbl)

	_import_file_lbl = Label.new()
	_import_file_lbl.text = ""
	_import_file_lbl.clip_text = true
	_import_file_lbl.add_theme_font_override(&"font", UiTheme.inter(500))
	_import_file_lbl.add_theme_font_size_override(&"font_size", 13)
	_import_file_lbl.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_import_card.add_child(_import_file_lbl)

	_import_cancel_hint = Label.new()
	_import_cancel_hint.text = UiText.t("hints.busy_cancel", {"key": "ESC"})
	_import_cancel_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_import_cancel_hint.add_theme_font_override(&"font", UiTheme.barlow(700))
	_import_cancel_hint.add_theme_font_size_override(&"font_size", 15)
	_import_cancel_hint.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_import_card.add_child(_import_cancel_hint)


func _layout_import_overlay() -> void:
	if _import_overlay == null:
		return
	_import_overlay.position = Vector2.ZERO
	_import_overlay.size = UiTokens.DESIGN_SIZE
	var card_w := 680.0
	var card_h := 228.0
	_import_card.position = Vector2(
		(UiTokens.DESIGN_SIZE.x - card_w) * 0.5,
		(UiTokens.DESIGN_SIZE.y - card_h) * 0.5
	)
	_import_card.size = Vector2(card_w, card_h)
	var pad := 28.0
	var inner_w := card_w - pad * 2.0
	_import_title_lbl.position = Vector2(pad, 24.0)
	_import_title_lbl.size = Vector2(inner_w - 110.0, 34.0)
	_import_pct_lbl.position = Vector2(pad + inner_w - 110.0, 24.0)
	_import_pct_lbl.size = Vector2(110.0, 34.0)
	_import_sub_lbl.position = Vector2(pad, 62.0)
	_import_sub_lbl.size = Vector2(inner_w, 22.0)
	_import_bar_bg.position = Vector2(pad, 100.0)
	_import_bar_bg.size = Vector2(inner_w, 18.0)
	_import_stats_lbl.position = Vector2(pad, 130.0)
	_import_stats_lbl.size = Vector2(inner_w, 24.0)
	_import_file_lbl.position = Vector2(pad, 160.0)
	_import_file_lbl.size = Vector2(inner_w - 140.0, 20.0)
	_import_cancel_hint.position = Vector2(pad + inner_w - 140.0, card_h - 40.0)
	_import_cancel_hint.size = Vector2(140.0, 22.0)


func _refresh_import_cancel_hint() -> void:
	if _import_cancel_hint == null:
		return
	if _import_cancelling:
		_import_cancel_hint.text = UiText.t("patches.import.cancelling_hint")
	else:
		_import_cancel_hint.text = UiText.t("hints.busy_cancel", {"key": "B" if _using_gamepad() else "ESC"})


func _show_import_overlay(title: String, subtitle: String) -> void:
	if _import_overlay == null:
		return
	var already_open := _import_overlay_open
	_import_overlay_open = true
	_import_pulse_t = 0.0
	_import_cancelling = false
	_import_title_lbl.text = title
	_import_sub_lbl.text = subtitle
	_import_pct_lbl.text = ""
	_import_stats_lbl.text = UiText.t("patches.import.stats_inspecting") if _import_stage != "extract" \
		else UiText.t("patches.import.stats_starting")
	_import_file_lbl.text = ""
	_import_bar_fill.position = Vector2.ZERO
	_import_bar_fill.size = Vector2(0.0, _import_bar_bg.size.y)
	_refresh_import_cancel_hint()
	_import_cancel_hint.visible = false
	_import_overlay.visible = true
	_layout_import_overlay()
	if not already_open:
		_import_overlay.present(_import_card, _import_scrim)


func _hide_import_overlay() -> void:
	_import_overlay_open = false
	if _import_overlay != null and _import_overlay.visible:
		_import_overlay.dismiss_modal(_import_card, _import_scrim, func() -> void:
			if _import_overlay != null and not _import_overlay_open:
				_import_overlay.visible = false
		)


func _update_import_progress_ui(snap: Dictionary) -> void:
	if _import_overlay == null or not _import_overlay.visible:
		return
	var phase := str(snap.get("phase", "inspecting"))
	var done := int(snap.get("done", 0))
	var total := int(snap.get("total", 0))
	var bytes_done := int(snap.get("bytes_done", 0))
	var bytes_total := int(snap.get("bytes_total", 0))
	var cur_file := str(snap.get("current_file", ""))
	var track_w := _import_bar_bg.size.x
	var track_h := _import_bar_bg.size.y

	if phase == "extracting" and total > 0:
		var frac := 0.0
		if bytes_total > 0:
			frac = clampf(float(bytes_done) / float(bytes_total), 0.0, 1.0)
		else:
			frac = clampf(float(done) / float(total), 0.0, 1.0)
		var pct := int(round(frac * 100.0))
		_import_title_lbl.text = UiText.t("patches.import.title_importing")
		_import_pct_lbl.text = str(pct) + "%"
		_import_bar_fill.position = Vector2.ZERO
		_import_bar_fill.size = Vector2(track_w * frac, track_h)
		if _import_cancelling:
			_import_stats_lbl.text = UiText.t("patches.import.cancelling_stats")
		elif bytes_total > 0:
			_import_stats_lbl.text = UiText.t("patches.import.extracting_bytes", {
				"done": done,
				"total": total,
				"bytes_done": _format_mb(bytes_done),
				"bytes_total": _format_mb(bytes_total),
			})
		else:
			_import_stats_lbl.text = UiText.t("patches.import.extracting_files", {
				"done": done,
				"total": total,
			})
		_import_file_lbl.text = cur_file
		_refresh_import_cancel_hint()
		_import_cancel_hint.visible = true
	elif phase == "validating":
		_import_title_lbl.text = UiText.t("patches.import.title_validating")
		_import_pct_lbl.text = "100%"
		_import_bar_fill.position = Vector2.ZERO
		_import_bar_fill.size = Vector2(track_w, track_h)
		_import_stats_lbl.text = UiText.t("patches.import.stats_validating")
		_import_file_lbl.text = ""
		_import_cancel_hint.visible = false
	elif phase == "deleting" or phase == "cleaning":
		var frac := clampf(float(done) / float(maxi(1, total)), 0.0, 1.0)
		var pct := int(round(frac * 100.0))
		_import_title_lbl.text = UiText.t("patches.import.title_deleting") if phase == "deleting" \
			else UiText.t("patches.import.title_cleaning")
		_import_pct_lbl.text = str(pct) + "%"
		_import_bar_fill.position = Vector2.ZERO
		_import_bar_fill.size = Vector2(track_w * frac, track_h)
		_import_stats_lbl.text = UiText.t("patches.import.deleting_files", {"done": done, "total": total}) \
			if phase == "deleting" \
			else UiText.t("patches.import.cleaning_files", {"done": done, "total": total})
		_import_file_lbl.text = cur_file
		_import_cancel_hint.visible = false
	elif phase == "deleting_scan" or phase == "cleaning_scan":
		_import_title_lbl.text = UiText.t("patches.import.title_deleting") if phase == "deleting_scan" \
			else UiText.t("patches.import.title_cleaning")
		_import_pct_lbl.text = ""
		var seg_w := track_w * 0.28
		var cycle := fposmod(_import_pulse_t * 1.15, 1.0)
		var x0 := lerpf(-seg_w, track_w, cycle)
		var clamped_x0 := clampf(x0, 0.0, track_w)
		var clamped_x1 := clampf(x0 + seg_w, 0.0, track_w)
		_import_bar_fill.position = Vector2(clamped_x0, 0.0)
		_import_bar_fill.size = Vector2(maxf(0.0, clamped_x1 - clamped_x0), track_h)
		_import_stats_lbl.text = UiText.t("patches.import.stats_scanning_delete")
		_import_file_lbl.text = cur_file
		_import_cancel_hint.visible = false
	else:
		# Indeterminate smooth sweep during archive inspection.
		_import_title_lbl.text = UiText.t("patches.import.title_inspecting")
		_import_pct_lbl.text = ""
		var seg_w := track_w * 0.28
		var cycle := fposmod(_import_pulse_t * 1.15, 1.0)
		var x0 := lerpf(-seg_w, track_w, cycle)
		var clamped_x0 := clampf(x0, 0.0, track_w)
		var clamped_x1 := clampf(x0 + seg_w, 0.0, track_w)
		_import_bar_fill.position = Vector2(clamped_x0, 0.0)
		_import_bar_fill.size = Vector2(maxf(0.0, clamped_x1 - clamped_x0), track_h)
		_import_stats_lbl.text = UiText.t("patches.import.stats_reading_zip")
		_import_file_lbl.text = cur_file
		_import_cancel_hint.visible = false


static func _format_mb(bytes: int) -> String:
	if bytes >= 1048576:
		return UiText.t("patches.size.mb", {"value": "%.1f" % (float(bytes) / 1048576.0)})
	if bytes >= 1024:
		return UiText.t("patches.size.kb", {"value": "%.0f" % (float(bytes) / 1024.0)})
	return UiText.t("patches.size.b", {"value": bytes})


func _make_card_panel(node_name: String) -> Panel:
	var p := Panel.new()
	p.name = node_name
	var s := StyleBoxFlat.new()
	s.bg_color = UiTokens.TILE
	s.shadow_color = UiTokens.SHADOW
	s.shadow_size = 22
	s.shadow_offset = Vector2(0.0, 16.0)
	p.add_theme_stylebox_override(&"panel", s)
	return p


func _make_section_header(text: String) -> Label:
	var lbl := Label.new()
	lbl.text = text
	lbl.add_theme_font_override(&"font", UiTheme.barlow(700))
	lbl.add_theme_font_size_override(&"font_size", 15)
	lbl.add_theme_color_override(&"font_color", UiTokens.INK_2)
	return lbl


func _make_list_row(text: String, _active: bool, is_error: bool) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn.custom_minimum_size = Vector2(0.0, 44.0)
	btn.focus_mode = Control.FOCUS_ALL
	btn.focus_neighbor_left = NodePath(".")
	btn.focus_neighbor_right = NodePath(".")
	btn.add_theme_font_override(&"font", UiTheme.inter(600))
	btn.add_theme_font_size_override(&"font_size", 16)
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color.WHITE
	normal.border_color = Color(UiTokens.INK, 0.10)
	normal.set_border_width_all(1)
	normal.content_margin_left = 14.0
	normal.content_margin_right = 14.0
	var disabled_box := StyleBoxFlat.new()
	disabled_box.bg_color = Color(UiTokens.TILE, 0.72)
	disabled_box.border_color = Color(UiTokens.INK, 0.06)
	disabled_box.set_border_width_all(1)
	disabled_box.content_margin_left = 14.0
	disabled_box.content_margin_right = 14.0
	var focused := StyleBoxFlat.new()
	focused.bg_color = UiTokens.FOCUS_FILL
	focused.content_margin_left = 14.0
	focused.content_margin_right = 14.0
	btn.add_theme_stylebox_override(&"normal", normal)
	btn.add_theme_stylebox_override(&"disabled", disabled_box)
	btn.add_theme_stylebox_override(&"hover", focused)
	btn.add_theme_stylebox_override(&"focus", focused)
	btn.add_theme_stylebox_override(&"pressed", focused)
	btn.add_theme_color_override(&"font_color", UiTokens.MARK_LOSS if is_error else UiTokens.INK)
	btn.add_theme_color_override(&"font_disabled_color", Color(UiTokens.INK_2, 0.55))
	btn.add_theme_color_override(&"font_hover_color", UiTokens.FOCUS_MARK)
	btn.add_theme_color_override(&"font_focus_color", UiTokens.FOCUS_MARK)
	btn.add_theme_color_override(&"font_pressed_color", UiTokens.FOCUS_MARK)
	return btn


func _make_small_button(label_text: String) -> Button:
	var btn := Button.new()
	btn.text = label_text
	btn.custom_minimum_size = Vector2(40.0, 44.0)
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_override(&"font", UiTheme.barlow(700))
	btn.add_theme_font_size_override(&"font_size", 18)
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color.WHITE
	normal.border_color = Color(UiTokens.INK, 0.10)
	normal.set_border_width_all(1)
	var disabled_box := StyleBoxFlat.new()
	disabled_box.bg_color = Color(UiTokens.TILE, 0.72)
	disabled_box.border_color = Color(UiTokens.INK, 0.06)
	disabled_box.set_border_width_all(1)
	var focused := StyleBoxFlat.new()
	focused.bg_color = UiTokens.FOCUS_FILL
	btn.add_theme_stylebox_override(&"normal", normal)
	btn.add_theme_stylebox_override(&"disabled", disabled_box)
	btn.add_theme_stylebox_override(&"hover", focused)
	btn.add_theme_stylebox_override(&"pressed", focused)
	btn.add_theme_color_override(&"font_color", UiTokens.INK)
	btn.add_theme_color_override(&"font_disabled_color", Color(UiTokens.INK_2, 0.45))
	btn.add_theme_color_override(&"font_hover_color", UiTokens.FOCUS_MARK)
	btn.add_theme_color_override(&"font_pressed_color", UiTokens.FOCUS_MARK)
	return btn


func _make_action_button(label_text: String) -> Button:
	var btn := Button.new()
	btn.text = label_text
	btn.custom_minimum_size = Vector2(0.0, 40.0)
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.focus_mode = Control.FOCUS_ALL
	btn.focus_neighbor_left = NodePath(".")
	btn.focus_neighbor_right = NodePath(".")
	btn.add_theme_font_override(&"font", UiTheme.barlow(700))
	btn.add_theme_font_size_override(&"font_size", 18)
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color.WHITE
	normal.border_color = Color(UiTokens.INK, 0.12)
	normal.set_border_width_all(1)
	var disabled_box := StyleBoxFlat.new()
	disabled_box.bg_color = Color(UiTokens.TILE, 0.72)
	disabled_box.border_color = Color(UiTokens.INK, 0.06)
	disabled_box.set_border_width_all(1)
	var focused := StyleBoxFlat.new()
	focused.bg_color = UiTokens.FOCUS_FILL
	btn.add_theme_stylebox_override(&"normal", normal)
	btn.add_theme_stylebox_override(&"disabled", disabled_box)
	btn.add_theme_stylebox_override(&"hover", focused)
	btn.add_theme_stylebox_override(&"focus", focused)
	btn.add_theme_stylebox_override(&"pressed", focused)
	btn.add_theme_color_override(&"font_color", UiTokens.INK)
	btn.add_theme_color_override(&"font_disabled_color", Color(UiTokens.INK_2, 0.55))
	btn.add_theme_color_override(&"font_hover_color", UiTokens.FOCUS_MARK)
	btn.add_theme_color_override(&"font_focus_color", UiTokens.FOCUS_MARK)
	btn.add_theme_color_override(&"font_pressed_color", UiTokens.FOCUS_MARK)
	return btn


func _using_gamepad() -> bool:
	var nav := get_node_or_null("/root/UiNav")
	return nav != null and bool(nav.using_gamepad())


func _on_device_changed(_gamepad: bool) -> void:
	_refresh_hints()
	_refresh_import_cancel_hint()


func _refresh_hints() -> void:
	if _hints == null:
		return
	var on_action := _selected_id.begins_with("__action:")
	var can_enter_details := (not on_action) and _has_enabled_pack_action()
	if _using_gamepad():
		if _right_column_focus:
			_hints.setup([
				{"keys": ["D-PAD"], "label": UiText.t("hints.move")},
				{"keys": ["A"], "label": UiText.t("hints.select")},
				{"keys": ["B"], "label": UiText.t("patches.hint.pack_list")},
			])
		else:
			var items: Array = [{"keys": ["D-PAD"], "label": UiText.t("hints.move")}]
			if on_action:
				items.append({"keys": ["A"], "label": UiText.t("hints.select")})
			elif can_enter_details:
				items.append({"keys": ["A"], "label": UiText.t("hints.details")})
			items.append({"keys": ["B"], "label": UiText.t("hints.back")})
			_hints.setup(items)
	else:
		if _right_column_focus:
			_hints.setup([
				{"keys": ["↑", "↓"], "label": UiText.t("hints.move")},
				{"keys": ["ENTER"], "label": UiText.t("hints.select")},
				{"keys": ["ESC"], "label": UiText.t("patches.hint.pack_list")},
			])
		else:
			var items: Array = [{"keys": ["↑", "↓"], "label": UiText.t("hints.move")}]
			if on_action:
				items.append({"keys": ["ENTER"], "label": UiText.t("hints.select")})
			elif can_enter_details:
				items.append({"keys": ["ENTER"], "label": UiText.t("hints.details")})
			items.append({"keys": ["ESC"], "label": UiText.t("hints.back")})
			_hints.setup(items)
