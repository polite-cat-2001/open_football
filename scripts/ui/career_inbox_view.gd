class_name CareerInboxView
extends Control
# Career Inbox (Message Centre): three-tab FIFA 18-inspired message screen
# (EMAIL / PLAYER CHAT / ARCHIVE) in OpenFootball's design system.
# Supports `navigate` CTAs and inline `choices` decision rows, plus keyboard,
# gamepad and mouse input. Designed as an independent hostable Control so it
# opens from CENTRE › INBOX now and can later be embedded in OFFICE unchanged.

signal closed
signal changed
signal inbox_updated
signal route_requested(route: Dictionary)
signal state_changed
signal club_switched
signal retention_requested(context: Dictionary)

const TABS := ["EMAIL", "PLAYER CHAT", "ARCHIVE"]
const TAB_IDS := [CareerInbox.TAB_EMAIL, CareerInbox.TAB_PLAYER_CHAT, CareerInbox.TAB_ARCHIVE]
const TAB_H := 52.0
const GAP := 10.0
const PAD := 16.0
const ROW_H := 76.0
const LEFT_RATIO := 0.46
const CREST_SIZE := 64.0
const FOOTER_H := 42.0


class InboxRow extends Button:
	signal row_focused(msg_id: String)
	signal row_activated(msg_id: String)

	var msg_id := ""
	var _msg: Dictionary = {}
	var _selected := false

	var _bg: Panel
	var _rail: ColorRect
	var _icon: TextureRect
	var _sender: Label
	var _subject: Label
	var _date: Label
	var _flag: Label

	func _ready() -> void:
		flat = true
		text = ""
		focus_mode = Control.FOCUS_ALL
		mouse_filter = Control.MOUSE_FILTER_STOP
		custom_minimum_size = Vector2(0.0, ROW_H)
		for st in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
			add_theme_stylebox_override(st, StyleBoxEmpty.new())

		_bg = Panel.new()
		_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_bg)

		_rail = ColorRect.new()
		_rail.color = UiTokens.RAIL
		_rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_rail)

		_icon = TextureRect.new()
		_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_icon)

		_sender = Label.new()
		_sender.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_sender.clip_text = true
		_sender.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		_sender.add_theme_font_override(&"font", UiTheme.inter(600))
		_sender.add_theme_font_size_override(&"font_size", 14)
		add_child(_sender)

		_subject = Label.new()
		_subject.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_subject.clip_text = true
		_subject.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		_subject.add_theme_font_override(&"font", UiTheme.barlow(700))
		_subject.add_theme_font_size_override(&"font_size", 20)
		add_child(_subject)

		_date = Label.new()
		_date.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_date.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		_date.add_theme_font_override(&"font", UiTheme.inter(600))
		_date.add_theme_font_size_override(&"font_size", 13)
		add_child(_date)

		_flag = Label.new()
		_flag.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_flag.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		_flag.text = "⚑"
		_flag.add_theme_font_override(&"font", UiTheme.inter(700))
		_flag.add_theme_font_size_override(&"font_size", 18)
		add_child(_flag)

		resized.connect(_layout_row)
		focus_entered.connect(_on_focused)
		focus_exited.connect(_apply_state)
		pressed.connect(func() -> void: row_activated.emit(msg_id))
		if not _msg.is_empty():
			_sync_content()

	func setup(msg: Dictionary, selected: bool) -> void:
		_msg = msg
		msg_id = str(msg.get("id", ""))
		_selected = selected
		if _bg == null:
			return
		_sync_content()

	func set_selected(selected: bool) -> void:
		_selected = selected
		_apply_state()

	func _sync_content() -> void:
		var tab := str(_msg.get("tab", CareerInbox.TAB_EMAIL))
		var read := bool(_msg.get("read", false))
		var icon_name := "chat" if tab == CareerInbox.TAB_PLAYER_CHAT \
			else ("mail_open" if read or bool(_msg.get("archived", false)) else "mail")
		_icon.texture = UiIcon.texture(icon_name)
		_sender.text = UiText.resolve_record(_msg, "sender")
		_subject.text = UiText.resolve_record(_msg, "subject")
		_date.text = CareerInboxView.date_label(str(_msg.get("date", "")))
		_flag.visible = CareerInbox.is_important_active(_msg)
		_apply_state()
		_layout_row()

	func _layout_row() -> void:
		if _bg == null:
			return
		_bg.position = Vector2.ZERO
		_bg.size = size
		_rail.position = Vector2.ZERO
		_rail.size = Vector2(UiTokens.RAIL_W, size.y)
		_icon.position = Vector2(18.0, (size.y - 24.0) * 0.5)
		_icon.size = Vector2(24.0, 24.0)
		var right_w := 112.0
		var text_x := 56.0
		var text_w := maxf(40.0, size.x - text_x - right_w - 20.0)
		_sender.position = Vector2(text_x, 12.0)
		_sender.size = Vector2(text_w, 22.0)
		_subject.position = Vector2(text_x, 36.0)
		_subject.size = Vector2(text_w, 28.0)
		_date.position = Vector2(size.x - right_w - 14.0, 13.0)
		_date.size = Vector2(right_w, 20.0)
		_flag.position = Vector2(size.x - right_w - 14.0, 38.0)
		_flag.size = Vector2(right_w, 24.0)

	func _apply_state() -> void:
		if _bg == null:
			return
		var lit := has_focus() or _selected
		var unread := not bool(_msg.get("read", false)) and not bool(_msg.get("archived", false))
		var box := StyleBoxFlat.new()
		if has_focus():
			box.bg_color = UiTokens.FOCUS_FILL
		elif _selected:
			box.bg_color = Color(UiTokens.INK, 0.085)
		else:
			box.bg_color = UiTokens.TILE
		box.border_color = Color(UiTokens.INK, 0.10)
		box.border_width_bottom = 0 if has_focus() else 1
		box.anti_aliasing = true
		_bg.add_theme_stylebox_override(&"panel", box)
		_rail.visible = unread and not has_focus()
		var focused := has_focus()
		_icon.modulate = UiTokens.FOCUS_INK if focused else (UiTokens.INK if unread else UiTokens.INK_2)
		_sender.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2)
		_subject.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_MARK if focused else UiTokens.INK)
		_date.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2)
		_flag.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_MARK if focused else UiTokens.RAIL)

	func _on_focused() -> void:
		_apply_state()
		row_focused.emit(msg_id)


var career: Career
var catalog: TeamCatalog

var _open := false
var _tab := CareerInbox.TAB_EMAIL
var _zone := "list" # "list" | "actions"
var _messages: Array = []
var _selected_id := ""
var _status := ""
var _status_error := false
var _last_email_badge := -1
var _last_chat_badge := -1
var _tab_tween: Tween
var _switching := false

var _tab_bar: UiTabBar
var _body: Control
var _left_panel: Panel
var _list_scroll: ScrollContainer
var _list_box: VBoxContainer
var _empty_label: Label
var _rows: Array[InboxRow] = []

var _right_panel: Panel
var _detail_root: Control
var _detail_empty: Label
var _meta_date: Label
var _meta_from: Label
var _meta_to: Label
var _meta_subject: Label
var _meta_captions: Array[Label] = []
var _crest: CareerPlayerCard.Photo
var _head_divider: ColorRect
var _body_scroll: ScrollContainer
var _body_label: Label
var _action_divider: ColorRect
var _action_box: VBoxContainer
var _action_rows: Array[CareerPlayerPane.ActionRow] = []


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	_build()
	_connect_nav()
	resized.connect(_layout)
	call_deferred("_layout")
	if _open:
		_refresh_all()


func _exit_tree() -> void:
	_set_music_blocked(false)


# Host contract --------------------------------------------------------------

func open(next_career: Career, next_catalog: TeamCatalog,
		focus_msg_id := "") -> void:
	career = next_career
	catalog = next_catalog
	_open = true
	visible = true
	_zone = "list"
	_status = ""
	_status_error = false
	_set_music_blocked(true)

	var target_tab := CareerInbox.TAB_EMAIL
	_selected_id = ""
	if not focus_msg_id.is_empty():
		var target := CareerInbox.get_message(career, focus_msg_id)
		if not target.is_empty():
			target_tab = CareerInbox.TAB_ARCHIVE if bool(target.get("archived", false)) \
				else str(target.get("tab", CareerInbox.TAB_EMAIL))
			_selected_id = focus_msg_id
	else:
		var counts := CareerInbox.unread_counts(career)
		if int(counts.get("email", 0)) == 0 and int(counts.get("player_chat", 0)) > 0:
			target_tab = CareerInbox.TAB_PLAYER_CHAT
	_tab = target_tab

	if not is_node_ready():
		return
	_refresh_all()
	_layout()
	focus_initial()


func close() -> void:
	_open = false
	_switching = false
	if _tab_tween != null:
		_tab_tween.kill()
		_tab_tween = null
	if _body != null:
		_body.modulate.a = 1.0
		_body.scale = Vector2.ONE
	visible = false
	_zone = "list"
	_set_music_blocked(false)
	var focus := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	if focus != null and is_ancestor_of(focus):
		focus.release_focus()


func is_open() -> bool:
	return _open


func focus_initial() -> void:
	if not _open or not is_inside_tree():
		return
	_zone = "list"
	var row := _row_for(_selected_id)
	if row != null:
		row.grab_focus()
	elif not _rows.is_empty():
		_rows[0].grab_focus()
	else:
		var btn := _tab_bar.get_tab_button(_tab_index(_tab))
		if btn != null:
			btn.grab_focus()
	state_changed.emit()


func hints() -> Array:
	var nav := _ui_nav()
	var gamepad: bool = nav != null and bool(nav.call("using_gamepad"))
	var out: Array = []
	if _zone == "actions":
		out.append({"keys": ["D-PAD"] if gamepad else ["↑", "↓"], "label": UiText.t("hints.choose")})
		out.append({"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("hints.confirm")})
		out.append({"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("career.inbox.hint.messages")})
		return out
	out.append({"keys": ["D-PAD"] if gamepad else ["↑", "↓"], "label": UiText.t("career.inbox.hint.messages")})
	out.append({"keys": ["LB", "RB"] if gamepad else ["Q", "E"], "label": UiText.t("career.inbox.hint.folders")})
	var msg := selected_message()
	if not msg.is_empty():
		var action = msg.get("action")
		if action is Dictionary:
			if str(action.get("kind", "")) == "navigate":
				out.append({"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("hints.open")})
			elif str(action.get("kind", "")) == "choices" and not bool(action.get("resolved", false)):
				out.append({"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.inbox.hint.respond")})
		if _tab != CareerInbox.TAB_ARCHIVE:
			out.append({"keys": ["Y"] if gamepad else ["F"], "label": UiText.t("career.inbox.hint.archive")})
		if not CareerInbox.has_unresolved_choice(msg):
			out.append({"keys": ["X"] if gamepad else ["X"], "label": UiText.t("career.load.hint.delete")})
	out.append({"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("hints.close")})
	return out


func _tab_labels() -> Array[String]:
	return [
		UiText.t("career.inbox.tab.email"),
		UiText.t("career.inbox.tab.player_chat"),
		UiText.t("career.inbox.tab.archive"),
	]


func _apply_locale() -> void:
	if _tab_bar != null:
		_tab_bar.set_labels(_tab_labels())
		_tab_bar.fit_width(false)
	if _empty_label != null:
		_empty_label.text = UiText.t("career.inbox.empty_folder")
	if _detail_empty != null:
		_detail_empty.text = UiText.t("career.inbox.select_to_read")
	var meta_keys := [
		"career.inbox.meta.date",
		"career.inbox.meta.from",
		"career.inbox.meta.to",
		"career.inbox.meta.subject",
	]
	for i in mini(_meta_captions.size(), meta_keys.size()):
		_meta_captions[i].text = UiText.t(meta_keys[i])
	if _open:
		_refresh_all(false)


func status() -> String:
	return _status


func status_error() -> bool:
	return _status_error


# Test seams -----------------------------------------------------------------

func current_tab() -> String:
	return _tab


func zone() -> String:
	return _zone


func message_ids() -> Array:
	var ids: Array = []
	for msg in _messages:
		ids.append(str((msg as Dictionary).get("id", "")))
	return ids


func selected_id() -> String:
	return _selected_id


func selected_message() -> Dictionary:
	for msg in _messages:
		if msg is Dictionary and str(msg.get("id", "")) == _selected_id:
			return msg
	return {}


func is_empty_state() -> bool:
	return _messages.is_empty()


func detail_subject() -> String:
	return "" if _meta_subject == null else str(_meta_subject.text)


func detail_body() -> String:
	return "" if _body_label == null else str(_body_label.text)


func choice_rows() -> Array:
	return _action_rows.duplicate()


func switch_tab(tab_id: String) -> void:
	if not TAB_IDS.has(tab_id) or tab_id == _tab or _switching:
		return
	var prev_idx := _tab_index(_tab)
	var next_idx := _tab_index(tab_id)
	var dir := signi(next_idx - prev_idx)
	_tab = tab_id
	_selected_id = ""
	_zone = "list"
	_status = ""
	_status_error = false
	if _tab_bar != null:
		_tab_bar.select_tab(next_idx, false)

	var tr := get_node_or_null("/root/UiTransition")
	var instant: bool = tr != null and bool(tr.get("instant"))
	if instant or _body == null or not is_inside_tree():
		_refresh_all(true)
		focus_initial()
		return

	_switching = true
	if _tab_tween != null:
		_tab_tween.kill()
	_body.pivot_offset = _body.size * 0.5
	var out := create_tween().set_parallel(true)
	out.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	out.tween_property(_body, "modulate:a", 0.0, UiTokens.SCREEN_OUT)
	out.tween_property(_body, "scale", Vector2(0.98, 0.98), UiTokens.SCREEN_OUT)
	_tab_tween = out
	out.finished.connect(func() -> void:
		if not _open:
			_switching = false
			return
		_refresh_all(true)
		focus_initial()
		var target_pos := Vector2(0.0, TAB_H + GAP)
		_body.pivot_offset = _body.size * 0.5
		_body.position = target_pos + Vector2(28.0 * float(dir), 0.0)
		_body.modulate.a = 0.0
		_body.scale = Vector2(0.98, 0.98)
		var enter := create_tween().set_parallel(true)
		enter.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		enter.tween_property(_body, "position", target_pos, UiTokens.SCREEN_IN)
		enter.tween_property(_body, "modulate:a", 1.0, UiTokens.SCREEN_IN)
		enter.tween_property(_body, "scale", Vector2.ONE, UiTokens.SCREEN_IN)
		_tab_tween = enter
		enter.finished.connect(func() -> void:
			_switching = false))


func archive_selected() -> bool:
	if not _open or _tab == CareerInbox.TAB_ARCHIVE or _selected_id.is_empty():
		return false
	var idx := _index_of(_selected_id)
	var res := CareerInbox.archive(career, _selected_id)
	if not bool(res.get("ok", false)):
		var err := UiText.resolve_record(res, "error")
		_set_status(err if not err.is_empty() else UiText.t("career.inbox.err.cannot_archive"), true)
		return false
	_set_status(UiText.t("career.inbox.status.archived"), false)
	_select_after_removal(idx)
	_refresh_all()
	focus_initial()
	inbox_updated.emit()
	return true


func delete_selected() -> bool:
	if not _open or _selected_id.is_empty():
		return false
	var idx := _index_of(_selected_id)
	var res := CareerInbox.delete(career, _selected_id)
	if not bool(res.get("ok", false)):
		var err := UiText.resolve_record(res, "error")
		_set_status(err if not err.is_empty() else UiText.t("career.inbox.err.cannot_delete"), true)
		return false
	_set_status(UiText.t("career.inbox.status.deleted"), false)
	_select_after_removal(idx)
	_refresh_all()
	focus_initial()
	inbox_updated.emit()
	return true


func activate_selected() -> bool:
	var msg := selected_message()
	if msg.is_empty():
		return false
	var action = msg.get("action")
	if not (action is Dictionary):
		return false
	var kind := str(action.get("kind", ""))
	if kind == "navigate":
		var route = action.get("route")
		if route is Dictionary:
			route_requested.emit(route.duplicate(true))
			return true
	elif kind == "choices" and not bool(action.get("resolved", false)):
		if not _action_rows.is_empty():
			_zone = "actions"
			_action_rows[0].grab_focus()
			state_changed.emit()
			return true
	return false


# Build ----------------------------------------------------------------------

func _build() -> void:
	_tab_bar = UiTabBar.new()
	_tab_bar.name = "InboxTabs"
	add_child(_tab_bar)
	_tab_bar.setup(_tab_labels())
	_tab_bar.fit_width()
	_tab_bar.tab_selected.connect(_on_tab_selected)

	_body = Control.new()
	_body.name = "Body"
	add_child(_body)

	_left_panel = _make_tile_panel("MessageList")
	_body.add_child(_left_panel)

	_list_scroll = ScrollContainer.new()
	_list_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_list_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_left_panel.add_child(_list_scroll)

	_list_box = VBoxContainer.new()
	_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_box.add_theme_constant_override(&"separation", 0)
	_list_scroll.add_child(_list_box)

	_empty_label = Label.new()
	_empty_label.text = UiText.t("career.inbox.empty_folder")
	_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_empty_label.add_theme_font_override(&"font", UiTheme.barlow(700))
	_empty_label.add_theme_font_size_override(&"font_size", 22)
	_empty_label.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_left_panel.add_child(_empty_label)

	_right_panel = _make_tile_panel("MessageDetail")
	_body.add_child(_right_panel)

	_detail_empty = Label.new()
	_detail_empty.text = UiText.t("career.inbox.select_to_read")
	_detail_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_detail_empty.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_detail_empty.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_detail_empty.add_theme_font_override(&"font", UiTheme.inter(500))
	_detail_empty.add_theme_font_size_override(&"font_size", 16)
	_detail_empty.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_right_panel.add_child(_detail_empty)

	_detail_root = Control.new()
	_detail_root.name = "DetailContent"
	_detail_root.mouse_filter = Control.MOUSE_FILTER_PASS
	_right_panel.add_child(_detail_root)

	var head_row := HBoxContainer.new()
	head_row.name = "HeaderRow"
	head_row.add_theme_constant_override(&"separation", 16)
	_detail_root.add_child(head_row)

	var meta_grid := GridContainer.new()
	meta_grid.name = "MetaGrid"
	meta_grid.columns = 2
	meta_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	meta_grid.add_theme_constant_override(&"h_separation", 16)
	meta_grid.add_theme_constant_override(&"v_separation", 4)
	head_row.add_child(meta_grid)

	_meta_date = _add_meta_row(meta_grid, UiText.t("career.inbox.meta.date"), false)
	_meta_from = _add_meta_row(meta_grid, UiText.t("career.inbox.meta.from"), false)
	_meta_to = _add_meta_row(meta_grid, UiText.t("career.inbox.meta.to"), false)
	_meta_subject = _add_meta_row(meta_grid, UiText.t("career.inbox.meta.subject"), true)

	_crest = CareerPlayerCard.Photo.new()
	_crest.custom_minimum_size = Vector2(CREST_SIZE, CREST_SIZE)
	_crest.size_flags_horizontal = Control.SIZE_SHRINK_END
	_crest.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
	head_row.add_child(_crest)

	_head_divider = ColorRect.new()
	_head_divider.color = Color(UiTokens.INK, 0.12)
	_head_divider.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_detail_root.add_child(_head_divider)

	_body_scroll = ScrollContainer.new()
	_body_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_body_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_detail_root.add_child(_body_scroll)

	_body_label = Label.new()
	_body_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body_label.add_theme_font_override(&"font", UiTheme.inter(500))
	_body_label.add_theme_font_size_override(&"font_size", 17)
	_body_label.add_theme_color_override(&"font_color", UiTokens.INK)
	_body_scroll.add_child(_body_label)

	_action_divider = ColorRect.new()
	_action_divider.color = Color(UiTokens.INK, 0.12)
	_action_divider.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_detail_root.add_child(_action_divider)

	_action_box = VBoxContainer.new()
	_action_box.add_theme_constant_override(&"separation", 8)
	_detail_root.add_child(_action_box)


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


func _add_meta_row(grid: GridContainer, caption: String, bold: bool) -> Label:
	var key := Label.new()
	key.text = caption
	key.custom_minimum_size = Vector2(88.0, 22.0)
	key.add_theme_font_override(&"font", UiTheme.inter(600))
	key.add_theme_font_size_override(&"font_size", 14)
	key.add_theme_color_override(&"font_color", UiTokens.INK_2)
	grid.add_child(key)
	_meta_captions.append(key)

	var val := Label.new()
	val.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	val.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if bold else TextServer.AUTOWRAP_OFF
	val.clip_text = not bold
	val.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING if bold \
		else TextServer.OVERRUN_TRIM_ELLIPSIS
	val.add_theme_font_override(&"font", UiTheme.barlow(700) if bold else UiTheme.inter(600))
	val.add_theme_font_size_override(&"font_size", 22 if bold else 15)
	val.add_theme_color_override(&"font_color", UiTokens.INK)
	grid.add_child(val)
	return val


# Layout ---------------------------------------------------------------------

func _layout() -> void:
	if _tab_bar == null or size.x <= 0.0 or size.y <= 0.0:
		return
	_tab_bar.position = Vector2.ZERO

	var top := TAB_H + GAP
	var body_h := maxf(120.0, size.y - top)
	var left_w := floorf((size.x - GAP) * LEFT_RATIO)
	var right_w := size.x - GAP - left_w

	if not _switching:
		_body.position = Vector2(0.0, top)
	_body.size = Vector2(size.x, body_h)

	_left_panel.position = Vector2.ZERO
	_left_panel.size = Vector2(left_w, body_h)
	_list_scroll.position = Vector2.ZERO
	_list_scroll.size = Vector2(left_w, body_h)
	_empty_label.position = Vector2(PAD, 0.0)
	_empty_label.size = Vector2(left_w - PAD * 2.0, body_h)

	_right_panel.position = Vector2(left_w + GAP, 0.0)
	_right_panel.size = Vector2(right_w, body_h)
	_detail_empty.position = Vector2(PAD, 0.0)
	_detail_empty.size = Vector2(right_w - PAD * 2.0, body_h)
	_detail_root.position = Vector2(PAD, PAD)
	_detail_root.size = Vector2(right_w - PAD * 2.0, body_h - PAD * 2.0)

	_layout_detail()


func _layout_detail() -> void:
	if _detail_root == null:
		return
	var w := _detail_root.size.x
	var h := _detail_root.size.y
	if w <= 0.0 or h <= 0.0:
		return

	var head_row := _detail_root.get_node("HeaderRow") as Control
	head_row.size.x = w
	var head_h := clampf(head_row.get_combined_minimum_size().y, 114.0, 180.0)
	head_row.position = Vector2.ZERO
	head_row.size = Vector2(w, head_h)

	_head_divider.position = Vector2(0.0, head_h + 10.0)
	_head_divider.size = Vector2(w, 1.0)

	var action_h := 0.0
	if _action_box.visible:
		action_h = minf(_measure_action_box_height(w), maxf(64.0, h - head_h - 140.0))
	var action_bottom := h
	if _action_box.visible:
		_action_box.position = Vector2(0.0, action_bottom - action_h)
		_action_box.size = Vector2(w, action_h)
		_action_divider.visible = true
		_action_divider.position = Vector2(0.0, _action_box.position.y - 10.0)
		_action_divider.size = Vector2(w, 1.0)
	else:
		_action_divider.visible = false

	var body_top := _head_divider.position.y + 14.0
	var body_bottom := (_action_divider.position.y - 12.0) if _action_box.visible \
		else action_bottom
	_body_scroll.position = Vector2(0.0, body_top)
	_body_scroll.size = Vector2(w, maxf(60.0, body_bottom - body_top))


func _measure_action_box_height(width: float) -> float:
	if _action_box == null:
		return 0.0
	var sep := float(_action_box.get_theme_constant(&"separation"))
	var total := 0.0
	var count := 0
	for child in _action_box.get_children():
		var ctrl := child as Control
		if ctrl == null or not ctrl.visible:
			continue
		var ch := 0.0
		if ctrl.has_meta("resolved_label"):
			var lbl := ctrl.get_meta("resolved_label") as Label
			var inner_w := maxf(120.0, width - 28.0)
			var font := lbl.get_theme_font(&"font")
			var fsize := lbl.get_theme_font_size(&"font_size")
			var text_h := font.get_multiline_string_size(
				lbl.text, HORIZONTAL_ALIGNMENT_LEFT, inner_w, fsize).y
			ch = ceilf(text_h + 20.0)
			ctrl.custom_minimum_size = Vector2(0.0, ch)
		else:
			ch = maxf(ctrl.custom_minimum_size.y, ctrl.get_combined_minimum_size().y)
		if count > 0:
			total += sep
		total += ch
		count += 1
	return maxf(48.0, total)


# Refresh --------------------------------------------------------------------

func _refresh_all(animate_tabs := false) -> void:
	if _tab_bar == null or career == null:
		return
	_messages = CareerInbox.list_messages(career, _tab)
	if _selected_id.is_empty() or _index_of(_selected_id) < 0:
		_selected_id = str((_messages[0] as Dictionary).get("id", "")) \
			if not _messages.is_empty() else ""

	var marked := false
	if not _selected_id.is_empty():
		marked = CareerInbox.mark_read(career, _selected_id)

	_refresh_tabs(animate_tabs)
	_rebuild_rows()
	_refresh_detail()
	_layout()
	if marked:
		inbox_updated.emit()
	state_changed.emit()


func _refresh_tabs(animate := false) -> void:
	var counts := CareerInbox.unread_counts(career)
	var idx := _tab_index(_tab)
	if _tab_bar.get_active_tab() != idx:
		_tab_bar.select_tab(idx, false)
	var email_n := int(counts.get("email", 0))
	var chat_n := int(counts.get("player_chat", 0))
	if email_n != _last_email_badge or chat_n != _last_chat_badge:
		_last_email_badge = email_n
		_last_chat_badge = chat_n
		_tab_bar.set_badge(0, email_n)
		_tab_bar.set_badge(1, chat_n)
		_tab_bar.set_badge(2, 0)
		_tab_bar.fit_width(animate)


func _rebuild_rows() -> void:
	for row in _rows:
		_list_box.remove_child(row)
		row.queue_free()
	_rows.clear()
	for msg in _messages:
		if not (msg is Dictionary):
			continue
		var row := InboxRow.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_list_box.add_child(row)
		row.setup(msg, str(msg.get("id", "")) == _selected_id)
		row.row_focused.connect(_on_row_focused)
		row.row_activated.connect(_on_row_activated)
		_rows.append(row)
	var empty := _messages.is_empty()
	_list_scroll.visible = not empty
	_empty_label.visible = empty


func _refresh_detail() -> void:
	var msg := selected_message()
	var has_msg := not msg.is_empty()
	_detail_root.visible = has_msg
	_detail_empty.visible = not has_msg
	if not has_msg:
		_clear_action_rows()
		return

	_meta_date.text = date_label(str(msg.get("date", "")))
	_meta_from.text = UiText.resolve_record(msg, "sender")
	_meta_to.text = str(msg.get("to", ""))
	_meta_subject.text = UiText.resolve_record(msg, "subject")
	_body_label.text = UiText.resolve_record(msg, "body")
	_body_scroll.scroll_vertical = 0
	_crest.show_texture(_sender_texture(msg))

	_clear_action_rows()
	var action = msg.get("action")
	if not (action is Dictionary):
		_action_box.visible = false
		_layout_detail()
		return

	var kind := str(action.get("kind", ""))
	if kind == "navigate":
		_action_box.visible = true
		var nav := _ui_nav()
		var ticket := "A" if (nav != null and bool(nav.call("using_gamepad"))) else "ENTER"
		var row := CareerPlayerPane.ActionRow.new()
		row.custom_minimum_size = Vector2(0.0, CareerPlayerPane.ACTION_H)
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_action_box.add_child(row)
		var nav_label := UiText.resolve_record(action, "label")
		if nav_label.is_empty():
			nav_label = UiText.t("career.inbox.action.open")
		row.setup({
			"id": "navigate",
			"label": "↵ %s" % nav_label,
			"key": ticket,
			"enabled": true,
		})
		row.pressed.connect(func() -> void: activate_selected())
		_action_rows.append(row)
	elif kind == "choices":
		_action_box.visible = true
		if bool(action.get("resolved", false)):
			var resolved_box := Panel.new()
			resolved_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			resolved_box.custom_minimum_size = Vector2(0.0, 48.0)
			var style := StyleBoxFlat.new()
			style.bg_color = Color(UiTokens.INK, 0.06)
			resolved_box.add_theme_stylebox_override(&"panel", style)
			var status_lbl := Label.new()
			status_lbl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
			status_lbl.offset_left = 14.0
			status_lbl.offset_right = -14.0
			status_lbl.offset_top = 10.0
			status_lbl.offset_bottom = -10.0
			status_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			var chosen_label := UiText.resolve_record(action, "chosen_label")
			var note := UiText.resolve_record(action, "resolution_note")
			if not chosen_label.is_empty() and not note.is_empty() and note != chosen_label:
				status_lbl.text = UiText.t("career.inbox.decision_both", {
					"chosen": chosen_label, "note": note,
				})
			elif not chosen_label.is_empty():
				status_lbl.text = UiText.t("career.inbox.decision_only", {"chosen": chosen_label})
			else:
				status_lbl.text = note if not note.is_empty() else UiText.t("career.inbox.resolved")
			status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			status_lbl.add_theme_font_override(&"font", UiTheme.barlow(700))
			status_lbl.add_theme_font_size_override(&"font_size", 18)
			status_lbl.add_theme_color_override(&"font_color", UiTokens.INK)
			resolved_box.add_child(status_lbl)
			resolved_box.set_meta("resolved_label", status_lbl)
			_action_box.add_child(resolved_box)
		else:
			var options := CareerInbox.refresh_options(career, catalog, msg)
			for opt in options:
				if not (opt is Dictionary):
					continue
				var row := CareerPlayerPane.ActionRow.new()
				row.custom_minimum_size = Vector2(0.0, CareerPlayerPane.ACTION_H)
				row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				_action_box.add_child(row)
				var enabled := bool(opt.get("enabled", true))
				var reason := UiText.resolve_record(opt, "reason")
				row.setup({
					"id": str(opt.get("id", "")),
					"label": UiText.resolve_record(opt, "label"),
					"key": "" if enabled else reason,
					"enabled": enabled,
				})
				var opt_id := str(opt.get("id", ""))
				row.pressed.connect(_on_choice_pressed.bind(opt_id))
				_action_rows.append(row)
			var expires_at := str(action.get("expires_at", ""))
			if not expires_at.is_empty():
				var deadline := Label.new()
				deadline.text = UiText.t("career.inbox.respond_by", {"date": date_label(expires_at)})
				deadline.add_theme_font_override(&"font", UiTheme.inter(600))
				deadline.add_theme_font_size_override(&"font_size", 14)
				deadline.add_theme_color_override(&"font_color", UiTokens.INK_2)
				_action_box.add_child(deadline)
	else:
		_action_box.visible = false
	_layout_detail()


func _clear_action_rows() -> void:
	for child in _action_box.get_children():
		_action_box.remove_child(child)
		child.queue_free()
	_action_rows.clear()


func _sender_texture(msg: Dictionary) -> Texture2D:
	if catalog == null or career == null:
		return null
	var kind := str(msg.get("sender_kind", "club"))
	if kind == "player":
		var pid := str(msg.get("sender_player_id", ""))
		var player: Dictionary = {}
		if not pid.is_empty():
			var gen = career.data.get("generated_players")
			if gen is Dictionary and gen.has(pid) and gen[pid] is Dictionary:
				player = gen[pid]
			elif pid.is_valid_int():
				player = catalog.career_player(int(pid), false)
		return CareerPlayerCard.face_texture(player)
	if kind == "other_club":
		var cid := str(msg.get("sender_club_id", ""))
		if not cid.is_empty() and cid.is_valid_int():
			var tex := UiAssets.club_crest(catalog.career_club(int(cid)))
			if tex != null:
				return tex
	if career.club_id.is_valid_int():
		return UiAssets.club_crest(catalog.career_club(int(career.club_id)))
	return null


# Selection & Actions --------------------------------------------------------

func _on_tab_selected(index: int) -> void:
	if index < 0 or index >= TAB_IDS.size():
		return
	switch_tab(TAB_IDS[index])


func _on_row_focused(msg_id: String) -> void:
	if not _open:
		return
	_zone = "list"
	if _selected_id == msg_id:
		return
	_selected_id = msg_id
	var marked := CareerInbox.mark_read(career, msg_id)
	for row in _rows:
		row.set_selected(row.msg_id == _selected_id)
		if marked and row.msg_id == _selected_id:
			var msg := selected_message()
			if not msg.is_empty():
				row.setup(msg, true)
	if marked:
		_refresh_tabs()
		inbox_updated.emit()
	_refresh_detail()
	state_changed.emit()


func _on_row_activated(msg_id: String) -> void:
	if not _open:
		return
	if _selected_id != msg_id:
		_on_row_focused(msg_id)
	activate_selected()


var _resolving := false


func _on_choice_pressed(option_id: String) -> void:
	if not _open or _selected_id.is_empty() or _resolving:
		return
	var msg := CareerInbox.get_message(career, _selected_id)
	var action: Dictionary = msg.get("action", {}) if msg.get("action") is Dictionary else {}
	var will_switch := str(action.get("handler", "")) == "jobs.offer" \
		and option_id == "accept" \
		and not CareerJobs.needs_retention_offer(career)
	_resolving = true
	var busy := get_node_or_null("/root/UiBusy")
	var tok := -1
	if will_switch and busy != null:
		tok = int(busy.call("begin", -1, Color(-1.0, 0.0, 0.0, 0.0), true))
	var res := await CareerInbox.resolve_choice_async(
		get_tree(), career, catalog, _selected_id, option_id)
	if busy != null and tok >= 0:
		busy.call("end", tok)
	_resolving = false
	if not is_inside_tree():
		return
	if not bool(res.get("ok", false)):
		var err := UiText.resolve_record(res, "error")
		_set_status(err if not err.is_empty() else UiText.t("career.inbox.err.option_unavailable_msg"), true)
		return
	if bool(res.get("needs_retention_confirm", false)):
		retention_requested.emit({
			"kind": "inbox_offer",
			"msg_id": _selected_id,
			"offer_id": str(res.get("offer_id", "")),
			"club_id": str(res.get("club_id", "")),
			"club_name": str(res.get("club_name", "")),
			"retention": res.get("retention", {}),
		})
		return
	var note := UiText.resolve_record(res, "note")
	_set_status(note if not note.is_empty() else UiText.t("career.inbox.status.decision_recorded"), false)
	_zone = "list"
	_refresh_all()
	focus_initial()
	if bool(res.get("switched_club", false)):
		club_switched.emit()
	changed.emit()


# Input ----------------------------------------------------------------------

func _connect_nav() -> void:
	var nav := _ui_nav()
	if nav == null:
		return
	nav.moved.connect(_on_nav_moved)
	nav.confirmed.connect(_on_nav_confirmed)
	nav.cancelled.connect(_on_nav_cancelled)
	nav.tab_previous.connect(_on_tab_prev)
	nav.tab_next.connect(_on_tab_next)


func _on_nav_moved(direction: Vector2i) -> void:
	if not _open or not is_visible_in_tree():
		return
	if _zone == "actions":
		if direction == Vector2i.LEFT:
			_zone = "list"
			focus_initial()
			return
		if direction == Vector2i.UP or direction == Vector2i.DOWN:
			_step_action_focus(1 if direction == Vector2i.DOWN else -1)
		return
	if direction == Vector2i.UP or direction == Vector2i.DOWN:
		_step_row_focus(1 if direction == Vector2i.DOWN else -1)
	elif direction == Vector2i.RIGHT:
		var msg := selected_message()
		if CareerInbox.has_unresolved_choice(msg) and not _action_rows.is_empty():
			_zone = "actions"
			_action_rows[0].grab_focus()
			state_changed.emit()


func _on_nav_confirmed() -> void:
	if not _open or not is_visible_in_tree():
		return
	if _zone == "actions":
		var owner := get_viewport().gui_get_focus_owner()
		if owner is CareerPlayerPane.ActionRow:
			var row := owner as CareerPlayerPane.ActionRow
			if row.enabled:
				_on_choice_pressed(row.id)
			else:
				_set_status(row.key if not row.key.is_empty() else UiText.t("career.inbox.err.option_unavailable_msg"), true)
		return
	activate_selected()


func _on_nav_cancelled() -> void:
	if not _open or not is_visible_in_tree():
		return
	if _zone == "actions":
		_zone = "list"
		focus_initial()
		return
	closed.emit()


func _on_tab_prev() -> void:
	if not _open or not is_visible_in_tree():
		return
	var next_idx := posmod(_tab_index(_tab) - 1, TAB_IDS.size())
	switch_tab(TAB_IDS[next_idx])


func _on_tab_next() -> void:
	if not _open or not is_visible_in_tree():
		return
	var next_idx := posmod(_tab_index(_tab) + 1, TAB_IDS.size())
	switch_tab(TAB_IDS[next_idx])


func _input(event: InputEvent) -> void:
	if not _open or not is_visible_in_tree():
		return
	if event is InputEventKey:
		var key := event as InputEventKey
		if not key.pressed or key.echo:
			return
		var code := key.physical_keycode if key.physical_keycode != KEY_NONE else key.keycode
		if code == KEY_Q:
			get_viewport().set_input_as_handled()
			_on_tab_prev()
		elif code == KEY_E or code == KEY_TAB:
			get_viewport().set_input_as_handled()
			_on_tab_next()
		elif code == KEY_F:
			get_viewport().set_input_as_handled()
			archive_selected()
		elif code == KEY_X or code == KEY_DELETE:
			get_viewport().set_input_as_handled()
			delete_selected()
	elif event is InputEventJoypadButton:
		var btn := event as InputEventJoypadButton
		if not btn.pressed:
			return
		if btn.button_index == JOY_BUTTON_Y:
			get_viewport().set_input_as_handled()
			archive_selected()
		elif btn.button_index == JOY_BUTTON_X:
			get_viewport().set_input_as_handled()
			delete_selected()


func _step_row_focus(delta: int) -> void:
	if _rows.is_empty():
		return
	var current := _index_of(_selected_id)
	var next := clampi((0 if current < 0 else current) + delta, 0, _rows.size() - 1)
	_rows[next].grab_focus()
	_list_scroll.ensure_control_visible(_rows[next])


func _step_action_focus(delta: int) -> void:
	if _action_rows.is_empty():
		return
	var owner := get_viewport().gui_get_focus_owner()
	var current := _action_rows.find(owner)
	var next := clampi((0 if current < 0 else current) + delta, 0, _action_rows.size() - 1)
	_action_rows[next].grab_focus()


# Helpers --------------------------------------------------------------------

func _index_of(msg_id: String) -> int:
	for i in range(_messages.size()):
		if _messages[i] is Dictionary and str(_messages[i].get("id", "")) == msg_id:
			return i
	return -1


func _row_for(msg_id: String) -> InboxRow:
	for row in _rows:
		if row.msg_id == msg_id:
			return row
	return null


func _select_after_removal(old_idx: int) -> void:
	if _messages.size() <= 1:
		_selected_id = ""
		return
	var next_idx := old_idx + 1 if old_idx + 1 < _messages.size() else old_idx - 1
	_selected_id = str((_messages[next_idx] as Dictionary).get("id", ""))


func _tab_index(tab_id: String) -> int:
	return maxi(0, TAB_IDS.find(tab_id))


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


static func date_label(iso: String) -> String:
	if iso.length() < 10:
		return iso
	return UiText.format_date(int(iso.substr(0, 4)), int(iso.substr(5, 2)), int(iso.substr(8, 2)), true)
