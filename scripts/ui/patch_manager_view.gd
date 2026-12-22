class_name PatchManagerView
extends Control
# Full-screen Datapacks & Patches manager overlay mounted under MainMenu/Design.
# Two-column layout:
#   Left:  DATABASE (1 active radio) + OVERLAY PATCHES (priority TOP -> BOTTOM,
#          toggle, up/down reorder, conflict/compat/error badges).
#   Right: Selected patch inspector + actions (APPLY CHANGES, RESOLVE CONFLICTS,
#          IMPORT .ZIP, OPEN FOLDER).
# Includes nested PatchConflictView and UiModal confirmations.

signal closed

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
var _apply_btn: Button
var _conflicts_btn: Button
var _import_btn: Button
var _folder_btn: Button
var _hints: UiHintsBar
var _conflict_view: PatchConflictView
var _modal: UiModal
var _file_dialog: FileDialog = null

var _all_patches: Array[Dictionary] = []
var _patches_by_id: Dictionary = {}
var _saved_order: Dictionary = {}
var _draft_order: Dictionary = {}
var _conflict_data: Dictionary = {}
var _selected_id := PatchRegistry.BUILTIN_DATABASE_ID
var _pending_import_path := ""
var _modal_mode := "" # "unsaved" | "replace_import"

var _nav_items: Array[Dictionary] = []
var _focus_idx := 0
var _right_column_focus := false


func _ready() -> void:
	_build()
	var nav := get_node_or_null("/root/UiNav")
	if nav != null and not nav.device_changed.is_connected(_on_device_changed):
		nav.device_changed.connect(_on_device_changed)
	resized.connect(_layout)
	visible = false


func _exit_tree() -> void:
	_release_window_scrim()


func open() -> void:
	_build()
	PatchRegistry.ensure_manifest_ready()
	_reload_state_from_registry()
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

func handle_nav(direction: Vector2i) -> bool:
	if not visible:
		return false
	if _modal != null and _modal.is_open():
		_modal.move_focus(direction)
		return true
	if _conflict_view != null and _conflict_view.is_open():
		return _conflict_view.handle_nav(direction)
	if direction == Vector2i.RIGHT and not _right_column_focus:
		_right_column_focus = true
		_focus_action_button(0)
		return true
	if direction == Vector2i.LEFT and _right_column_focus:
		_right_column_focus = false
		_focus_left_current()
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
	if _conflict_view != null and _conflict_view.is_open():
		_conflict_view.handle_confirm()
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
	if _conflict_view != null and _conflict_view.is_open():
		_conflict_view.handle_cancel()
		return
	if is_dirty():
		_open_unsaved_modal()
		return
	closed.emit()


# Public programmatic actions (used by UI and headless tests) ----------------

func select_database(db_id: String) -> void:
	if db_id != PatchRegistry.BUILTIN_DATABASE_ID:
		var info: Dictionary = _patches_by_id.get(db_id, {})
		if str(info.get("type", "")) != "database" or str(info.get("status", "")) != "ok":
			return
	_draft_order["active_database"] = db_id
	_selected_id = db_id
	_rebuild_ui()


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
		_rebuild_ui()
		return

	# Enable at top (or bottom? Keep existing order, append new overlay and check conflicts).
	enabled.append(patch_id)
	_draft_order["enabled_overlays"] = enabled
	_recompute_conflicts()
	_rebuild_ui()

	# Auto-open PatchConflictView if the newly enabled overlay overlaps any active overlay.
	if _overlay_has_conflict(patch_id):
		open_conflicts(patch_id)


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
	_rebuild_ui()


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
		_hints.set_status("Changes applied.", false)
	else:
		_hints.set_status("Could not apply patch changes.", true)
	return ok


func start_import_archive(zip_path: String) -> void:
	var info := PatchImporter.inspect_archive(zip_path)
	if not bool(info.get("ok", false)):
		_hints.set_status(str(info.get("error", "Import failed.")), true)
		return
	if bool(info.get("needs_confirm", false)):
		_pending_import_path = zip_path
		_modal_mode = "replace_import"
		var confirm_key := "A" if _using_gamepad() else "ENTER"
		var cancel_key := "B" if _using_gamepad() else "ESC"
		_modal.open(
			"Patch \"%s\" (%s) is already installed.\n\nReplace the existing version?" % [
				str(info.get("name", "")), str(info.get("patch_id", "")),
			],
			[
				{"id": "replace", "label": "REPLACE", "key": confirm_key},
				{"id": "cancel", "label": "CANCEL", "key": cancel_key},
			]
		)
		return
	_finish_import_archive(zip_path, false)


func _finish_import_archive(zip_path: String, replace: bool) -> void:
	var res := PatchImporter.import_archive(zip_path, replace)
	if not bool(res.get("ok", false)):
		_hints.set_status(str(res.get("error", "Import failed.")), true)
		return
	if bool(res.get("replaced_active", false)):
		PatchRegistry.apply_and_reload({}, true)
	else:
		PatchRegistry.shared()._invalidate_loaded_state()
		PatchRegistry.ensure_manifest_ready()
	_reload_state_from_registry()
	_selected_id = str(res.get("patch_id", _selected_id))
	_rebuild_ui()
	_hints.set_status("Imported patch '%s'." % str(res.get("patch_id", "")), false)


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
	_breadcrumb.set_items(["SETTINGS", "DATAPACKS"])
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

	_apply_btn = _make_action_button("APPLY CHANGES", true)
	_apply_btn.pressed.connect(apply_changes)
	_action_box.add_child(_apply_btn)

	_conflicts_btn = _make_action_button("RESOLVE CONFLICTS (0)", false)
	_conflicts_btn.pressed.connect(open_conflicts.bind(""))
	_action_box.add_child(_conflicts_btn)

	_import_btn = _make_action_button("IMPORT .ZIP", false)
	_import_btn.pressed.connect(_on_import_clicked)
	_action_box.add_child(_import_btn)

	_folder_btn = _make_action_button("OPEN FOLDER", false)
	_folder_btn.pressed.connect(_on_open_folder_clicked)
	_action_box.add_child(_folder_btn)

	_hints = HINTS_SCENE.instantiate() as UiHintsBar
	_hints.name = "Hints"
	add_child(_hints)

	_conflict_view = CONFLICT_SCENE.instantiate() as PatchConflictView
	_conflict_view.name = "PatchConflictView"
	_conflict_view.visible = false
	_conflict_view.confirmed.connect(_on_conflicts_confirmed)
	_conflict_view.cancelled.connect(_on_conflicts_cancelled)
	add_child(_conflict_view)

	_modal = UI_MODAL.new()
	_modal.name = "Modal"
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


func _rebuild_ui() -> void:
	for child in _left_box.get_children():
		_left_box.remove_child(child)
		child.queue_free()
	_nav_items.clear()

	var active_db := str(_draft_order.get("active_database", PatchRegistry.BUILTIN_DATABASE_ID))

	# Section 1: DATABASE (1 ACTIVE)
	_left_box.add_child(_make_section_header("DATABASE (1 ACTIVE)"))
	var builtin_btn := _make_list_row(
		("%s  Built-in Clean Base" % ["(●)" if active_db == PatchRegistry.BUILTIN_DATABASE_ID else "( )"]),
		active_db == PatchRegistry.BUILTIN_DATABASE_ID,
		false
	)
	builtin_btn.pressed.connect(select_database.bind(PatchRegistry.BUILTIN_DATABASE_ID))
	builtin_btn.focus_entered.connect(_on_item_focused.bind(PatchRegistry.BUILTIN_DATABASE_ID))
	_left_box.add_child(builtin_btn)
	_nav_items.append({"id": PatchRegistry.BUILTIN_DATABASE_ID, "control": builtin_btn})

	for entry in _all_patches:
		if str(entry.get("type", "")) != "database":
			continue
		var pid := str(entry.get("id", ""))
		var ok := str(entry.get("status", "")) == "ok" and str(entry.get("duplicate_warning", "")).is_empty()
		var selected := (active_db == pid)
		var badge := "  [ERROR]" if not ok else ""
		var btn := _make_list_row(
			"%s  %s%s" % ["(●)" if selected else "( )", str(entry.get("name", pid)), badge],
			selected,
			not ok
		)
		btn.disabled = not ok
		btn.pressed.connect(select_database.bind(pid))
		btn.focus_entered.connect(_on_item_focused.bind(pid))
		_left_box.add_child(btn)
		_nav_items.append({"id": pid, "control": btn})

	# Section 2: OVERLAY PATCHES (PRIORITY TOP -> BOTTOM)
	_left_box.add_child(_make_section_header("OVERLAY PATCHES (PRIORITY TOP → BOTTOM)"))
	var enabled := _draft_enabled()
	var overlays_ordered: Array[Dictionary] = []
	var seen_ov := {}
	for pid in enabled:
		if _patches_by_id.has(pid) and str((_patches_by_id[pid] as Dictionary).get("type", "")) == "overlay":
			overlays_ordered.append(_patches_by_id[pid])
			seen_ov[pid] = true
	for entry in _all_patches:
		if str(entry.get("type", "")) != "overlay":
			continue
		var pid := str(entry.get("id", ""))
		if seen_ov.has(pid) and str(entry.get("duplicate_warning", "")).is_empty():
			continue
		overlays_ordered.append(entry)

	if overlays_ordered.is_empty():
		var none_lbl := Label.new()
		none_lbl.text = "No overlay patches installed in %s" % PatchRegistry.local_patches_root()
		none_lbl.add_theme_font_override(&"font", UiTheme.inter(500))
		none_lbl.add_theme_font_size_override(&"font_size", 15)
		none_lbl.add_theme_color_override(&"font_color", UiTokens.INK_2)
		_left_box.add_child(none_lbl)

	for entry in overlays_ordered:
		var pid := str(entry.get("id", ""))
		var is_dup := not str(entry.get("duplicate_warning", "")).is_empty()
		var ok := str(entry.get("status", "")) == "ok" and not is_dup
		var is_on := ok and enabled.has(pid)
		var row_hbox := HBoxContainer.new()
		row_hbox.add_theme_constant_override(&"separation", 6)
		_left_box.add_child(row_hbox)

		var badges: Array[String] = []
		if not ok:
			badges.append("[ERROR]")
		else:
			var c_count := _overlay_conflict_count(pid) if is_on else 0
			if c_count > 0:
				badges.append("[%d CONFLICTS]" % c_count)
			if _is_compat_warning(entry, active_db):
				badges.append("[COMPAT]")
		var suffix := ("  " + " ".join(badges)) if not badges.is_empty() else ""
		var main_btn := _make_list_row(
			"%s  %s%s" % ["[✓]" if is_on else "[ ]", str(entry.get("name", pid)), suffix],
			is_on,
			not ok
		)
		main_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		main_btn.disabled = not ok
		main_btn.pressed.connect(toggle_overlay.bind(pid))
		main_btn.focus_entered.connect(_on_item_focused.bind(pid))
		row_hbox.add_child(main_btn)
		_nav_items.append({"id": pid, "control": main_btn})

		if is_on:
			var up_btn := _make_small_button("↑")
			up_btn.disabled = enabled.find(pid) <= 0
			up_btn.pressed.connect(move_overlay.bind(pid, -1))
			row_hbox.add_child(up_btn)

			var down_btn := _make_small_button("↓")
			down_btn.disabled = enabled.find(pid) >= enabled.size() - 1
			down_btn.pressed.connect(move_overlay.bind(pid, 1))
			row_hbox.add_child(down_btn)

	# Action buttons state
	var total_conf := int(_conflict_data.get("total", 0))
	_apply_btn.disabled = not is_dirty()
	_conflicts_btn.text = "RESOLVE CONFLICTS (%d)" % total_conf
	_conflicts_btn.disabled = total_conf <= 0

	_refresh_inspector()
	if not _right_column_focus:
		_focus_left_current()


func _refresh_inspector() -> void:
	if _selected_id == PatchRegistry.BUILTIN_DATABASE_ID:
		_detail_title.text = "BUILT-IN CLEAN BASE"
		_detail_meta.text = "DATABASE · BUILT-IN · ID: builtin:clean"
		_detail_body.text = "Clean, self-contained OpenFootball base database shipped with the game.\n\nNo external patches required."
		return
	var info: Dictionary = _patches_by_id.get(_selected_id, {})
	if info.is_empty():
		for e in _all_patches:
			if str(e.get("id", "")) == _selected_id:
				info = e
				break
	if info.is_empty():
		_detail_title.text = "NO SELECTION"
		_detail_meta.text = ""
		_detail_body.text = ""
		return
	_detail_title.text = str(info.get("name", _selected_id)).to_upper()
	_detail_meta.text = "%s · v%s · %s · ID: %s" % [
		str(info.get("type", "")).to_upper(),
		str(info.get("version", "1.0.0")),
		str(info.get("author", "Unknown")),
		str(info.get("id", "")),
	]
	var lines: Array[String] = []
	var desc := str(info.get("description", "")).strip_edges()
	if not desc.is_empty():
		lines.append(desc)
	lines.append("Path: %s" % str(info.get("path", "")))
	var counts: Dictionary = info.get("content_counts", {})
	if not counts.is_empty():
		var parts: Array[String] = []
		for k in counts.keys():
			if int(counts[k]) > 0:
				parts.append("%s: %d" % [str(k), int(counts[k])])
		if not parts.is_empty():
			lines.append("Contents: " + ", ".join(parts))
	if str(info.get("status", "")) != "ok":
		lines.append("ERROR: %s" % str(info.get("error", "Invalid patch")))
	if not str(info.get("duplicate_warning", "")).is_empty():
		lines.append("DUPLICATE: %s" % str(info.get("duplicate_warning", "")))
	if _is_compat_warning(info, str(_draft_order.get("active_database", PatchRegistry.BUILTIN_DATABASE_ID))):
		lines.append("COMPAT WARNING: Declared compatible_datapacks does not include the active database.")
	var manual_rules := _count_manual_rules_for(_selected_id)
	if manual_rules > 0:
		lines.append("Manual conflict overrides referencing this patch: %d" % manual_rules)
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
	return not compat.is_empty() and not compat.has(active_db)


func _on_item_focused(pid: String) -> void:
	_right_column_focus = false
	_selected_id = pid
	for i in range(_nav_items.size()):
		if str(_nav_items[i].get("id", "")) == pid:
			_focus_idx = i
			break
	_refresh_inspector()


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
	return [_apply_btn, _conflicts_btn, _import_btn, _folder_btn]


func _focus_action_button(start_idx: int) -> void:
	var btns := _action_buttons()
	for offset in range(btns.size()):
		var b := btns[posmod(start_idx + offset, btns.size())]
		if b != null and not b.disabled:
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
		if not btns[idx].disabled:
			btns[idx].grab_focus()
			return


func _on_conflicts_confirmed(updated_order: Dictionary) -> void:
	_draft_order = updated_order.duplicate(true)
	_recompute_conflicts()
	_rebuild_ui()


func _on_conflicts_cancelled(newly_enabled_id: String) -> void:
	if not newly_enabled_id.is_empty():
		var enabled := _draft_enabled()
		enabled.erase(newly_enabled_id)
		_draft_order["enabled_overlays"] = enabled
		_recompute_conflicts()
		_rebuild_ui()


func _open_unsaved_modal() -> void:
	_modal_mode = "unsaved"
	var confirm_key := "A" if _using_gamepad() else "ENTER"
	var cancel_key := "B" if _using_gamepad() else "ESC"
	_modal.open(
		"You have unsaved datapack or patch changes.\n\nApply changes before leaving?",
		[
			{"id": "apply_exit", "label": "APPLY & EXIT", "key": confirm_key},
			{"id": "discard", "label": "DISCARD", "key": ""},
			{"id": "cancel", "label": "CANCEL", "key": cancel_key},
		]
	)


func _on_modal_action(id: String) -> void:
	var mode := _modal_mode
	_modal_mode = ""
	_modal.close()
	if mode == "unsaved":
		if id == "apply_exit":
			if apply_changes():
				closed.emit()
		elif id == "discard":
			_draft_order = _saved_order.duplicate(true)
			closed.emit()
	elif mode == "replace_import":
		var path := _pending_import_path
		_pending_import_path = ""
		if id == "replace" and not path.is_empty():
			_finish_import_archive(path, true)


func _on_modal_closed() -> void:
	_modal_mode = ""
	_pending_import_path = ""
	_focus_left_current()


func _on_import_clicked() -> void:
	if DisplayServer.get_name() == "headless":
		return
	if _file_dialog == null:
		_file_dialog = FileDialog.new()
		_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_file_dialog.use_native_dialog = true
		_file_dialog.filters = PackedStringArray(["*.zip, *.ofpatch ; OpenFootball Patch Archives"])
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


func _make_list_row(text: String, active: bool, is_error: bool) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn.custom_minimum_size = Vector2(0.0, 44.0)
	btn.focus_mode = Control.FOCUS_ALL
	btn.add_theme_font_override(&"font", UiTheme.inter(600))
	btn.add_theme_font_size_override(&"font_size", 16)
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color(0.85, 0.2, 0.25, 0.14) if is_error else (
		Color(UiTokens.FOCUS_FILL, 0.10) if active else Color(UiTokens.INK, 0.045)
	)
	normal.content_margin_left = 14.0
	normal.content_margin_right = 14.0
	var focused := StyleBoxFlat.new()
	focused.bg_color = UiTokens.FOCUS_FILL
	focused.content_margin_left = 14.0
	focused.content_margin_right = 14.0
	btn.add_theme_stylebox_override(&"normal", normal)
	btn.add_theme_stylebox_override(&"hover", focused)
	btn.add_theme_stylebox_override(&"focus", focused)
	btn.add_theme_stylebox_override(&"pressed", focused)
	btn.add_theme_color_override(&"font_color", Color("b23a48") if is_error else UiTokens.INK)
	btn.add_theme_color_override(&"font_hover_color", UiTokens.FOCUS_MARK)
	btn.add_theme_color_override(&"font_focus_color", UiTokens.FOCUS_MARK)
	return btn


func _make_small_button(label_text: String) -> Button:
	var btn := Button.new()
	btn.text = label_text
	btn.custom_minimum_size = Vector2(40.0, 44.0)
	btn.focus_mode = Control.FOCUS_ALL
	btn.add_theme_font_override(&"font", UiTheme.barlow(700))
	btn.add_theme_font_size_override(&"font_size", 18)
	return btn


func _make_action_button(label_text: String, primary: bool) -> Button:
	var btn := Button.new()
	btn.text = label_text
	btn.custom_minimum_size = Vector2(0.0, 40.0)
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.focus_mode = Control.FOCUS_ALL
	btn.add_theme_font_override(&"font", UiTheme.barlow(700))
	btn.add_theme_font_size_override(&"font_size", 18)
	var normal := StyleBoxFlat.new()
	normal.bg_color = UiTokens.FOCUS_FILL if primary else Color(UiTokens.INK, 0.08)
	var focused := StyleBoxFlat.new()
	focused.bg_color = UiTokens.FOCUS_FILL
	focused.border_color = UiTokens.FOCUS_MARK
	focused.set_border_width_all(2)
	btn.add_theme_stylebox_override(&"normal", normal)
	btn.add_theme_stylebox_override(&"hover", focused)
	btn.add_theme_stylebox_override(&"focus", focused)
	btn.add_theme_stylebox_override(&"pressed", focused)
	btn.add_theme_color_override(&"font_color", UiTokens.FOCUS_MARK if primary else UiTokens.INK)
	btn.add_theme_color_override(&"font_hover_color", UiTokens.FOCUS_MARK)
	btn.add_theme_color_override(&"font_focus_color", UiTokens.FOCUS_MARK)
	return btn


func _using_gamepad() -> bool:
	var nav := get_node_or_null("/root/UiNav")
	return nav != null and bool(nav.using_gamepad())


func _on_device_changed(_gamepad: bool) -> void:
	_refresh_hints()


func _refresh_hints() -> void:
	if _hints == null:
		return
	if _using_gamepad():
		_hints.setup([
			{"keys": ["D-PAD"], "label": "navigate"},
			{"keys": ["A"], "label": "toggle / select"},
			{"keys": ["B"], "label": "back"},
		])
	else:
		_hints.setup([
			{"keys": ["↑", "↓"], "label": "move"},
			{"keys": ["←", "→"], "label": "actions"},
			{"keys": ["ENTER"], "label": "toggle / select"},
			{"keys": ["ESC"], "label": "back"},
		])
