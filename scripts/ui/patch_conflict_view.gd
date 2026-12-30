class_name PatchConflictView
extends Control
# Three-level conflict resolution overlay (All / Category / Per-item with strict
# 40-row pagination and lazy name lookup). Supports keyboard, mouse, and gamepad
# through UiNav / host routing.

signal confirmed(updated_order: Dictionary)
signal cancelled(newly_enabled_id: String)

const HINTS_SCENE := preload("res://scenes/ui/ui_hints_bar.tscn")
const PAGE_SIZE := 40
const ASYNC_KEY_THRESHOLD := 5000

const CATEGORY_LABEL_KEYS := {
	"emblems": "patches.cat.emblems",
	"kits_spec": "patches.cat.kits_spec",
	"kits_texture": "patches.cat.kits_texture",
	"faces": "patches.cat.faces",
	"teams": "patches.cat.teams",
	"players": "patches.cat.players",
	"tournaments": "patches.cat.tournaments",
	"tournament_logos": "patches.cat.tournament_logos",
	"music": "patches.cat.music",
}

var _working_order: Dictionary = {}
var _patches_by_id: Dictionary = {}
var _newly_enabled_id := ""
var _conflict_data: Dictionary = {}
var _expanded_category := ""
var _item_page := 0
var _item_filter := ""
var _compute_job: CareerJob = null
var _computing := false

var _built := false
var _breadcrumb: UiBreadcrumb
var _panel: Panel
var _title: Label
var _quick_row: HBoxContainer
var _scroll: ScrollContainer
var _list_box: VBoxContainer
var _footer_row: HBoxContainer
var _confirm_btn: Button
var _cancel_btn: Button
var _hints: UiHintsBar
var _filter_input: LineEdit = null

# Flat ordered list of navigable controls for deterministic keyboard/gamepad nav
var _nav_items: Array[Dictionary] = []
var _focus_idx := 0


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
	set_process(false)


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)
	if _compute_job != null:
		_compute_job.take()
		_compute_job = null


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	if not _built:
		return
	_breadcrumb.set_items([
		UiText.t("settings.page.default"),
		UiText.t("patches.crumb.datapacks"),
		UiText.t("patches.crumb.conflicts"),
	])
	_confirm_btn.text = UiText.upper(UiText.t("hints.confirm"))
	_cancel_btn.text = UiText.upper(UiText.t("common.cancel"))
	if visible:
		if not _computing:
			_rebuild_list()
		_refresh_hints()
	else:
		_title.text = UiText.t("patches.conflicts.title")


static func _category_label(cat: String) -> String:
	if CATEGORY_LABEL_KEYS.has(cat):
		return UiText.t(str(CATEGORY_LABEL_KEYS[cat]))
	return cat


func open(draft_order: Dictionary, patches_by_id: Dictionary, newly_enabled_id: String = "") -> void:
	_build()
	_working_order = draft_order.duplicate(true)
	if not (_working_order.get("conflict_resolutions") is Dictionary):
		_working_order["conflict_resolutions"] = {"category_order": {}, "items": {}}
	var res: Dictionary = _working_order["conflict_resolutions"]
	if not (res.get("category_order") is Dictionary):
		res["category_order"] = {}
	if not (res.get("items") is Dictionary):
		res["items"] = {}
	_patches_by_id = patches_by_id
	_newly_enabled_id = newly_enabled_id
	_expanded_category = ""
	_item_page = 0
	_item_filter = ""
	visible = true
	_layout()
	_refresh_hints()
	_recompute_conflicts()


func dismiss() -> void:
	if _compute_job != null:
		_compute_job.take()
		_compute_job = null
	_computing = false
	set_process(false)
	visible = false


func is_open() -> bool:
	return visible


func is_typing() -> bool:
	return _filter_input != null and is_instance_valid(_filter_input) and _filter_input.has_focus()


func conflict_summary() -> Dictionary:
	return _conflict_data


func working_order() -> Dictionary:
	return _working_order


func handle_nav(direction: Vector2i) -> bool:
	if not visible or _computing:
		return false
	if is_typing():
		if direction == Vector2i.DOWN or direction == Vector2i.UP:
			_filter_input.release_focus()
		else:
			return false
	if _nav_items.is_empty():
		return false
	var current: Dictionary = _nav_items[_focus_idx] if _focus_idx >= 0 and _focus_idx < _nav_items.size() else {}
	var kind := str(current.get("kind", ""))
	if direction == Vector2i.LEFT or direction == Vector2i.RIGHT:
		var delta := -1 if direction == Vector2i.LEFT else 1
		if kind == "category":
			_cycle_category_winner(str(current["category"]), delta)
			return true
		if kind == "item":
			_cycle_item_winner(str(current["category"]), str(current["item_key"]), delta)
			return true
		if kind == "quick" or kind == "footer" or kind == "pager":
			_move_focus(delta)
			return true
	if direction == Vector2i.UP:
		_move_focus(-1)
		return true
	if direction == Vector2i.DOWN:
		_move_focus(1)
		return true
	return false


func handle_confirm() -> void:
	if not visible or _computing or is_typing():
		return
	if _focus_idx < 0 or _focus_idx >= _nav_items.size():
		return
	var current: Dictionary = _nav_items[_focus_idx]
	var kind := str(current.get("kind", ""))
	match kind:
		"category":
			toggle_category(str(current["category"]))
		"item":
			_cycle_item_winner(str(current["category"]), str(current["item_key"]), 1)
		"quick", "footer", "pager":
			var btn := current.get("control") as BaseButton
			if btn != null and not btn.disabled:
				btn.pressed.emit()


func handle_cancel() -> void:
	if not visible:
		return
	if is_typing():
		_filter_input.release_focus()
		_focus_current()
		return
	_on_cancel_pressed()


# Public programmatic actions (used by UI and headless tests) ----------------

func use_all_from(patch_id: String) -> void:
	var enabled := _enabled_overlays_arr()
	var conflicting := _conflicting_overlay_ids()
	if not enabled.has(patch_id):
		return
	# Move patch_id above all other conflicting overlays in enabled_overlays.
	var first_conf_idx := enabled.size()
	for pid in conflicting:
		var idx := enabled.find(pid)
		if idx >= 0 and idx < first_conf_idx:
			first_conf_idx = idx
	enabled.erase(patch_id)
	enabled.insert(mini(first_conf_idx, enabled.size()), patch_id)
	_working_order["enabled_overlays"] = enabled

	# Clear competing manual category_order & items where patch_id participates.
	var res: Dictionary = _working_order["conflict_resolutions"]
	var cat_order: Dictionary = res["category_order"]
	var items_map: Dictionary = res["items"]
	var cats: Dictionary = _conflict_data.get("categories", {})
	for cat in cats.keys():
		var cinfo: Dictionary = cats[cat]
		var cat_items: Dictionary = cinfo.get("items", {})
		var patch_in_cat := false
		for raw_key in cat_items.keys():
			var cands: Array = (cat_items[raw_key] as Dictionary).get("candidates", [])
			if cands.has(patch_id):
				patch_in_cat = true
				var ikey := "%s:%s" % [str(cat), str(raw_key)]
				items_map.erase(ikey)
		if patch_in_cat and cat_order.has(cat):
			var arr: Array = Array(cat_order[cat]).duplicate()
			arr.erase(patch_id)
			arr.insert(0, patch_id)
			cat_order[cat] = arr
	_rebuild_list()


func reset_to_load_order() -> void:
	_working_order["conflict_resolutions"] = {"category_order": {}, "items": {}}
	_rebuild_list()


func set_category_winner(category: String, patch_id: String) -> void:
	var res: Dictionary = _working_order["conflict_resolutions"]
	var cat_order: Dictionary = res["category_order"]
	var items_map: Dictionary = res["items"]
	var existing: Array = Array(cat_order.get(category, _enabled_overlays_arr())).duplicate()
	existing.erase(patch_id)
	existing.insert(0, patch_id)
	cat_order[category] = existing
	# Clear per-item overrides for this category so the whole category follows the winner.
	var prefix := "%s:" % category
	for k in items_map.keys():
		if str(k).begins_with(prefix):
			items_map.erase(k)
	_rebuild_list()


func set_item_winner(category: String, item_key: String, patch_id: String) -> void:
	var res: Dictionary = _working_order["conflict_resolutions"]
	var items_map: Dictionary = res["items"]
	items_map["%s:%s" % [category, item_key]] = patch_id
	_rebuild_list()


func toggle_category(category: String) -> void:
	if _expanded_category == category:
		_expanded_category = ""
	else:
		_expanded_category = category
		_item_page = 0
		_item_filter = ""
	_rebuild_list()


func set_item_page(page: int) -> void:
	_item_page = maxi(0, page)
	_rebuild_list()


func set_item_filter(query: String) -> void:
	_item_filter = query.strip_edges()
	_item_page = 0
	_rebuild_list()


func category_display_winner(category: String) -> String:
	var cats: Dictionary = _conflict_data.get("categories", {})
	if not cats.has(category):
		return ""
	var items: Dictionary = (cats[category] as Dictionary).get("items", {})
	if items.is_empty():
		return ""
	var enabled := _enabled_overlays_arr()
	var res: Dictionary = _working_order.get("conflict_resolutions", {})
	var first_winner := ""
	for raw_key in items.keys():
		var idict: Dictionary = items[raw_key]
		var cands: Array[String] = []
		for c in idict.get("candidates", []):
			cands.append(str(c))
		var w := PatchConflicts.resolve_winner(category, str(raw_key), cands, enabled, res)
		if first_winner.is_empty():
			first_winner = w
		elif w != first_winner:
			return UiText.t("patches.conflicts.mixed")
	return _patch_label(first_winner)


func confirm_now() -> void:
	_on_confirm_pressed()


func cancel_now() -> void:
	_on_cancel_pressed()


# Internal compute & build ---------------------------------------------------

func _recompute_conflicts() -> void:
	var enabled := _enabled_overlays_arr()
	var total_est := _estimate_active_keys(enabled)
	if total_est > ASYNC_KEY_THRESHOLD and DisplayServer.get_name() != "headless":
		_computing = true
		var busy := get_node_or_null("/root/UiBusy")
		if busy != null:
			busy.call("begin_named", &"patch_conflicts", -1, Color(-1.0, 0.0, 0.0, 0.0), true, true)
		var pmap := _patches_by_id.duplicate(true)
		var en_copy := enabled.duplicate()
		var res_copy: Dictionary = (_working_order.get("conflict_resolutions", {}) as Dictionary).duplicate(true)
		_compute_job = CareerJob.new()
		_compute_job.start(func() -> Dictionary:
			return PatchConflicts.compute(pmap, en_copy, res_copy)
		)
		set_process(true)
		return
	_conflict_data = PatchConflicts.compute(_patches_by_id, enabled,
		_working_order.get("conflict_resolutions", {}) as Dictionary)
	_rebuild_list()


func _process(_delta: float) -> void:
	if not _computing or _compute_job == null:
		set_process(false)
		return
	if not _compute_job.done():
		return
	var result = _compute_job.take()
	_compute_job = null
	_computing = false
	set_process(false)
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("end_named", &"patch_conflicts")
	_conflict_data = result if result is Dictionary else {}
	_rebuild_list()


func _estimate_active_keys(enabled: Array[String]) -> int:
	var total := 0
	for pid in enabled:
		var info: Dictionary = _patches_by_id.get(pid, {})
		var counts: Dictionary = info.get("content_counts", {})
		for k in counts.keys():
			total += int(counts[k])
	return total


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
		UiText.t("patches.crumb.conflicts"),
	])
	add_child(_breadcrumb)

	_panel = Panel.new()
	_panel.name = "Panel"
	var pstyle := StyleBoxFlat.new()
	pstyle.bg_color = UiTokens.TILE
	pstyle.shadow_color = UiTokens.SHADOW
	pstyle.shadow_size = 24
	pstyle.shadow_offset = Vector2(0.0, 18.0)
	_panel.add_theme_stylebox_override(&"panel", pstyle)
	add_child(_panel)

	_title = Label.new()
	_title.name = "Title"
	_title.add_theme_font_override(&"font", UiTheme.barlow(800))
	_title.add_theme_font_size_override(&"font_size", 28)
	_title.add_theme_color_override(&"font_color", UiTokens.INK)
	_title.text = UiText.t("patches.conflicts.title")
	_panel.add_child(_title)

	_quick_row = HBoxContainer.new()
	_quick_row.name = "QuickRow"
	_quick_row.add_theme_constant_override(&"separation", 10)
	_panel.add_child(_quick_row)

	_scroll = ScrollContainer.new()
	_scroll.name = "Scroll"
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_panel.add_child(_scroll)

	_list_box = VBoxContainer.new()
	_list_box.name = "ListBox"
	_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_box.add_theme_constant_override(&"separation", 8)
	_scroll.add_child(_list_box)

	_footer_row = HBoxContainer.new()
	_footer_row.name = "FooterRow"
	_footer_row.add_theme_constant_override(&"separation", 12)
	_panel.add_child(_footer_row)

	_confirm_btn = _make_button(UiText.upper(UiText.t("hints.confirm")), true)
	_confirm_btn.pressed.connect(_on_confirm_pressed)
	_footer_row.add_child(_confirm_btn)

	_cancel_btn = _make_button(UiText.upper(UiText.t("common.cancel")), false)
	_cancel_btn.pressed.connect(_on_cancel_pressed)
	_footer_row.add_child(_cancel_btn)

	_hints = HINTS_SCENE.instantiate() as UiHintsBar
	_hints.name = "Hints"
	add_child(_hints)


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

	_panel.position = Vector2(left, top + UiTokens.TAB_H + UiTokens.GAP)
	_panel.size = Vector2(UiTokens.PANEL_W, UiTokens.GRID_H)

	var pad := 28.0
	var inner_w := UiTokens.PANEL_W - pad * 2.0
	_title.position = Vector2(pad, 20.0)
	_title.size = Vector2(inner_w, 34.0)

	_quick_row.position = Vector2(pad, 62.0)
	_quick_row.size = Vector2(inner_w, 42.0)

	_scroll.position = Vector2(pad, 114.0)
	_scroll.size = Vector2(inner_w, UiTokens.GRID_H - 186.0)

	_footer_row.position = Vector2(pad, UiTokens.GRID_H - 60.0)
	_footer_row.size = Vector2(inner_w, 44.0)

	_hints.position = Vector2(left, _panel.position.y + UiTokens.GRID_H + UiTokens.HINTS_GAP)
	_hints.size = Vector2(UiTokens.PANEL_W, hints_h)


func _rebuild_list() -> void:
	var prev_key := ""
	if _focus_idx >= 0 and _focus_idx < _nav_items.size():
		prev_key = str(_nav_items[_focus_idx].get("nav_id", ""))

	for child in _quick_row.get_children():
		_quick_row.remove_child(child)
		child.queue_free()
	for child in _list_box.get_children():
		_list_box.remove_child(child)
		child.queue_free()
	_filter_input = null
	_nav_items.clear()

	var total_conflicts := int(_conflict_data.get("total", 0))
	_title.text = UiText.t("patches.conflicts.title_count", {"count": total_conflicts})

	# Level 1: Quick bulk buttons
	for pid in _conflicting_overlay_ids():
		var btn := _make_button(
			UiText.t("patches.conflicts.use_all_from", {"name": UiText.upper(_patch_label(pid))}),
			false
		)
		btn.pressed.connect(use_all_from.bind(pid))
		_quick_row.add_child(btn)
		_nav_items.append({"kind": "quick", "nav_id": "quick:" + pid, "control": btn})

	var reset_btn := _make_button(UiText.t("patches.conflicts.reset_order"), false)
	reset_btn.pressed.connect(reset_to_load_order)
	_quick_row.add_child(reset_btn)
	_nav_items.append({"kind": "quick", "nav_id": "quick:reset", "control": reset_btn})

	# Level 2: Categories
	var cats: Dictionary = _conflict_data.get("categories", {})
	var any_cat := false
	for cat in PatchConflicts.CATEGORIES:
		if not cats.has(cat):
			continue
		var cinfo: Dictionary = cats[cat]
		var cat_items: Dictionary = cinfo.get("items", {})
		if cat_items.is_empty():
			continue
		any_cat = true
		var expanded := (_expanded_category == cat)
		var winner_label := category_display_winner(cat)
		var row_btn := _make_row_button(
			"%s %s (%d)" % ["▼" if expanded else "▶", _category_label(cat), cat_items.size()],
			"◀ %s ▶" % winner_label,
			expanded
		)
		row_btn.pressed.connect(toggle_category.bind(cat))
		_list_box.add_child(row_btn)
		_nav_items.append({
			"kind": "category",
			"category": cat,
			"nav_id": "cat:" + cat,
			"control": row_btn,
		})

		# Level 3: Expanded per-item paginated list (strict 40/page)
		if expanded:
			_build_expanded_items(cat, cat_items)

	if not any_cat:
		var empty_lbl := Label.new()
		empty_lbl.text = UiText.t("patches.conflicts.empty")
		empty_lbl.add_theme_font_override(&"font", UiTheme.inter(500))
		empty_lbl.add_theme_font_size_override(&"font_size", 18)
		empty_lbl.add_theme_color_override(&"font_color", UiTokens.INK_2)
		_list_box.add_child(empty_lbl)

	_nav_items.append({"kind": "footer", "nav_id": "footer:confirm", "control": _confirm_btn})
	_nav_items.append({"kind": "footer", "nav_id": "footer:cancel", "control": _cancel_btn})

	_focus_idx = 0
	if not prev_key.is_empty():
		for i in range(_nav_items.size()):
			if str(_nav_items[i].get("nav_id", "")) == prev_key:
				_focus_idx = i
				break
	_focus_current()


func _build_expanded_items(cat: String, cat_items: Dictionary) -> void:
	# Filter bar + pagination controls
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override(&"separation", 10)
	_list_box.add_child(bar)

	_filter_input = LineEdit.new()
	_filter_input.placeholder_text = UiText.t("patches.conflicts.filter_placeholder")
	_filter_input.text = _item_filter
	_filter_input.custom_minimum_size = Vector2(360.0, 36.0)
	_filter_input.text_submitted.connect(func(new_text: String) -> void:
		set_item_filter(new_text))
	bar.add_child(_filter_input)

	var sorted_keys: Array[String] = []
	for raw_k in cat_items.keys():
		sorted_keys.append(str(raw_k))
	sorted_keys.sort()

	var filtered: Array[Dictionary] = []
	var q := _item_filter.to_lower()
	for key_str in sorted_keys:
		if q.is_empty() or key_str.to_lower().contains(q):
			var rec: Dictionary = cat_items[key_str]
			filtered.append({"key": key_str, "candidates": rec.get("candidates", [])})

	var total_pages := maxi(1, int(ceil(float(filtered.size()) / float(PAGE_SIZE))))
	_item_page = clampi(_item_page, 0, total_pages - 1)
	var start_idx := _item_page * PAGE_SIZE
	var end_idx := mini(filtered.size(), start_idx + PAGE_SIZE)
	var page_slice := filtered.slice(start_idx, end_idx)

	var prev_btn := _make_button("◀ " + UiText.t("patches.conflicts.prev"), false)
	prev_btn.disabled = _item_page <= 0
	prev_btn.pressed.connect(set_item_page.bind(_item_page - 1))
	bar.add_child(prev_btn)
	_nav_items.append({"kind": "pager", "nav_id": "pager:prev", "control": prev_btn})

	var page_lbl := Label.new()
	page_lbl.text = UiText.plural("patches.conflicts.page_items", filtered.size(), {
		"page": _item_page + 1,
		"total_pages": total_pages,
	})
	page_lbl.add_theme_font_override(&"font", UiTheme.inter(600))
	page_lbl.add_theme_font_size_override(&"font_size", 15)
	page_lbl.add_theme_color_override(&"font_color", UiTokens.INK_2)
	page_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	bar.add_child(page_lbl)

	var next_btn := _make_button(UiText.t("hints.next") + " ▶", false)
	next_btn.disabled = _item_page >= total_pages - 1
	next_btn.pressed.connect(set_item_page.bind(_item_page + 1))
	bar.add_child(next_btn)
	_nav_items.append({"kind": "pager", "nav_id": "pager:next", "control": next_btn})

	# Lazy name resolution strictly for the <=40 visible page items.
	var labels_by_key := _resolve_page_labels(cat, page_slice)
	var enabled := _enabled_overlays_arr()
	var res: Dictionary = _working_order.get("conflict_resolutions", {})
	for idict in page_slice:
		var item_key := str(idict.get("key", ""))
		var cands: Array[String] = []
		for c in idict.get("candidates", []):
			cands.append(str(c))
		var winner := PatchConflicts.resolve_winner(cat, item_key, cands, enabled, res)
		var display_label := str(labels_by_key.get(item_key, item_key))
		var item_btn := _make_row_button(
			"    %s" % display_label,
			"◀ %s ▶" % _patch_label(winner),
			false
		)
		item_btn.pressed.connect(_cycle_item_winner.bind(cat, item_key, 1))
		_list_box.add_child(item_btn)
		_nav_items.append({
			"kind": "item",
			"category": cat,
			"item_key": item_key,
			"nav_id": "item:%s:%s" % [cat, item_key],
			"control": item_btn,
		})


func _resolve_page_labels(cat: String, page_slice: Array) -> Dictionary:
	var out := {}
	if page_slice.is_empty():
		return out
	var cat_shared := TeamCatalog.shared()
	if cat == "players" or cat == "faces":
		var pids: Array = []
		for it in page_slice:
			var k := str((it as Dictionary).get("key", ""))
			if k.is_valid_int():
				pids.append(int(k))
		var briefs := cat_shared.career_player_briefs(pids) if cat_shared.is_loaded() else {}
		for it in page_slice:
			var k := str((it as Dictionary).get("key", ""))
			var b: Dictionary = briefs.get(k, {})
			var nm := str(b.get("name", ""))
			out[k] = "%s (#%s)" % [nm, k] if not nm.is_empty() else UiText.t("patches.conflicts.player_fallback", {"id": k})
	elif cat == "teams" or cat == "emblems":
		for it in page_slice:
			var k := str((it as Dictionary).get("key", ""))
			var nm := ""
			if k.is_valid_int() and cat_shared.is_loaded():
				nm = str(cat_shared.team_by_id(int(k)).get("name", ""))
			out[k] = "%s (#%s)" % [nm, k] if not nm.is_empty() else UiText.t("patches.conflicts.club_fallback", {"id": k})
	elif cat == "kits_spec" or cat == "kits_texture":
		for it in page_slice:
			var k := str((it as Dictionary).get("key", ""))
			var parts := k.split(":")
			var tid := parts[0] if parts.size() >= 1 else k
			var kid := parts[1] if parts.size() >= 2 else ""
			var nm := ""
			if tid.is_valid_int() and cat_shared.is_loaded():
				nm = str(cat_shared.team_by_id(int(tid)).get("name", ""))
			out[k] = "%s — %s" % [
				nm if not nm.is_empty() else UiText.t("patches.conflicts.club_fallback", {"id": tid}),
				kid.to_upper(),
			]
	elif cat == "tournaments" or cat == "tournament_logos":
		for it in page_slice:
			var k := str((it as Dictionary).get("key", ""))
			var nm := TournamentNames.label(k, "")
			if nm.is_empty() and cat_shared.is_loaded():
				nm = str(cat_shared.league_by_id(k).get("name", ""))
			out[k] = "%s (%s)" % [nm, k] if not nm.is_empty() else k
	else:
		for it in page_slice:
			var k := str((it as Dictionary).get("key", ""))
			out[k] = k
	return out


func _cycle_category_winner(category: String, delta: int) -> void:
	var cands := _category_candidates(category)
	if cands.size() < 2:
		return
	var current_label := category_display_winner(category)
	var cur_idx := -1
	for i in range(cands.size()):
		if _patch_label(cands[i]) == current_label:
			cur_idx = i
			break
	var next_idx := 0 if cur_idx < 0 else posmod(cur_idx + delta, cands.size())
	set_category_winner(category, cands[next_idx])


func _cycle_item_winner(category: String, item_key: String, delta: int) -> void:
	var cands := _item_candidates(category, item_key)
	if cands.size() < 2:
		return
	var enabled := _enabled_overlays_arr()
	var res: Dictionary = _working_order.get("conflict_resolutions", {})
	var cur := PatchConflicts.resolve_winner(category, item_key, cands, enabled, res)
	var cur_idx := cands.find(cur)
	var next_idx := posmod(cur_idx + delta, cands.size())
	set_item_winner(category, item_key, cands[next_idx])


func _category_candidates(category: String) -> Array[String]:
	var seen := {}
	var out: Array[String] = []
	var cats: Dictionary = _conflict_data.get("categories", {})
	if not cats.has(category):
		return out
	var items: Dictionary = (cats[category] as Dictionary).get("items", {})
	for raw_k in items.keys():
		for c in (items[raw_k] as Dictionary).get("candidates", []):
			var cs := str(c)
			if not seen.has(cs):
				seen[cs] = true
				out.append(cs)
	return out


func _item_candidates(category: String, item_key: String) -> Array[String]:
	var cats: Dictionary = _conflict_data.get("categories", {})
	if not cats.has(category):
		return []
	var items: Dictionary = (cats[category] as Dictionary).get("items", {})
	if not items.has(item_key):
		return []
	var out: Array[String] = []
	for c in (items[item_key] as Dictionary).get("candidates", []):
		out.append(str(c))
	return out


func _conflicting_overlay_ids() -> Array[String]:
	var out: Array[String] = []
	var by_patch: Dictionary = _conflict_data.get("by_patch", {})
	for pid in _enabled_overlays_arr():
		if int(by_patch.get(pid, 0)) > 0:
			out.append(pid)
	return out


func _enabled_overlays_arr() -> Array[String]:
	var out: Array[String] = []
	for x in Array(_working_order.get("enabled_overlays", [])):
		out.append(str(x))
	return out


func _patch_label(pid: String) -> String:
	var info: Dictionary = _patches_by_id.get(pid, {})
	var nm := str(info.get("name", "")).strip_edges()
	return nm if not nm.is_empty() else pid


func _move_focus(delta: int) -> void:
	if _nav_items.is_empty():
		return
	var tries := _nav_items.size()
	var idx := _focus_idx
	while tries > 0:
		idx = posmod(idx + delta, _nav_items.size())
		var ctrl := _nav_items[idx].get("control") as Control
		if ctrl != null and is_instance_valid(ctrl) and not (ctrl is BaseButton and (ctrl as BaseButton).disabled):
			_focus_idx = idx
			_focus_current()
			return
		tries -= 1


func _focus_current() -> void:
	if _focus_idx < 0 or _focus_idx >= _nav_items.size():
		return
	var ctrl := _nav_items[_focus_idx].get("control") as Control
	if ctrl != null and is_instance_valid(ctrl):
		ctrl.grab_focus()
		if _scroll.is_ancestor_of(ctrl):
			_scroll.ensure_control_visible(ctrl)


func _on_confirm_pressed() -> void:
	var out := _working_order.duplicate(true)
	dismiss()
	confirmed.emit(out)


func _on_cancel_pressed() -> void:
	var rev := _newly_enabled_id
	dismiss()
	cancelled.emit(rev)


func _make_button(label_text: String, primary: bool) -> Button:
	var btn := Button.new()
	btn.text = label_text
	btn.custom_minimum_size = Vector2(150.0, 40.0)
	btn.focus_mode = Control.FOCUS_ALL
	btn.add_theme_font_override(&"font", UiTheme.barlow(700))
	btn.add_theme_font_size_override(&"font_size", 18)
	var normal := StyleBoxFlat.new()
	normal.bg_color = UiTokens.FOCUS_FILL if primary else Color(UiTokens.INK, 0.08)
	normal.content_margin_left = 16.0
	normal.content_margin_right = 16.0
	var focused := StyleBoxFlat.new()
	focused.bg_color = UiTokens.FOCUS_FILL
	focused.border_color = UiTokens.FOCUS_MARK
	focused.set_border_width_all(2)
	focused.content_margin_left = 16.0
	focused.content_margin_right = 16.0
	btn.add_theme_stylebox_override(&"normal", normal)
	btn.add_theme_stylebox_override(&"hover", focused)
	btn.add_theme_stylebox_override(&"focus", focused)
	btn.add_theme_stylebox_override(&"pressed", focused)
	btn.add_theme_color_override(&"font_color", UiTokens.FOCUS_MARK if primary else UiTokens.INK)
	btn.add_theme_color_override(&"font_hover_color", UiTokens.FOCUS_MARK)
	btn.add_theme_color_override(&"font_focus_color", UiTokens.FOCUS_MARK)
	return btn


func _make_row_button(left_text: String, right_text: String, accent: bool) -> Button:
	var btn := Button.new()
	btn.text = left_text + "    —    " + right_text
	btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn.custom_minimum_size = Vector2(0.0, 44.0)
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.focus_mode = Control.FOCUS_ALL
	btn.add_theme_font_override(&"font", UiTheme.inter(600))
	btn.add_theme_font_size_override(&"font_size", 17)
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color(UiTokens.FOCUS_FILL, 0.10) if accent else Color(UiTokens.INK, 0.045)
	normal.content_margin_left = 16.0
	normal.content_margin_right = 16.0
	var focused := StyleBoxFlat.new()
	focused.bg_color = UiTokens.FOCUS_FILL
	focused.content_margin_left = 16.0
	focused.content_margin_right = 16.0
	btn.add_theme_stylebox_override(&"normal", normal)
	btn.add_theme_stylebox_override(&"hover", focused)
	btn.add_theme_stylebox_override(&"focus", focused)
	btn.add_theme_stylebox_override(&"pressed", focused)
	btn.add_theme_color_override(&"font_color", UiTokens.INK)
	btn.add_theme_color_override(&"font_hover_color", UiTokens.FOCUS_MARK)
	btn.add_theme_color_override(&"font_focus_color", UiTokens.FOCUS_MARK)
	return btn


func _on_device_changed(_gamepad: bool) -> void:
	_refresh_hints()


func _refresh_hints() -> void:
	if _hints == null:
		return
	var nav := get_node_or_null("/root/UiNav")
	var pad := nav != null and bool(nav.using_gamepad())
	if pad:
		_hints.setup([
			{"keys": ["D-PAD"], "label": UiText.t("patches.hint.nav_switch_winner")},
			{"keys": ["A"], "label": UiText.t("patches.hint.expand_select")},
			{"keys": ["B"], "label": UiText.t("hints.cancel")},
		])
	else:
		_hints.setup([
			{"keys": ["↑", "↓"], "label": UiText.t("hints.move")},
			{"keys": ["←", "→"], "label": UiText.t("patches.hint.switch_winner")},
			{"keys": ["ENTER"], "label": UiText.t("patches.hint.expand_select")},
			{"keys": ["ESC"], "label": UiText.t("hints.cancel")},
		])
