class_name UiModal
extends UiModalShell
# Confirmation modal shared across the shell (calendar, career hub, save delete,
# match pause): clean light TILE plate, Barlow Condensed headline + Inter body,
# and full-width action rows aligned to the headline with the keycap on the
# right (navy + lime when focused, matching TILE with hairline divider when idle).
#
# Reuse: add to a screen ROOT (or call UiModalShell.host_overlay) so the scrim
# covers the whole viewport, then call open(message, actions). Actions are
# {id, label, key}; key is drawn as a keycap on the right of the focused row.

signal action_chosen(id: String)
signal closed

const PANEL_W := 680.0
const PAD_X := 40.0
const PAD_TOP := 36.0
const PAD_BOTTOM := 32.0
const ROW_H := 62.0
const BODY := Color(UiTokens.TILE.r, UiTokens.TILE.g, UiTokens.TILE.b, 0.99)
const HAIRLINE := Color(UiTokens.INK.r, UiTokens.INK.g, UiTokens.INK.b, 0.10)
const IDLE_INK := Color("2c3148")
const SCRIM := Color(0.024, 0.047, 0.102, 0.68)


class ModalAction extends Button:
	var id := ""
	var key := ""
	var _bg: Panel
	var _cap: PanelContainer
	var _cap_label: Label
	var _label: Label
	var _normal_box: StyleBoxFlat
	var _focus_box: StyleBoxFlat

	func _ready() -> void:
		flat = true
		text = ""
		focus_mode = Control.FOCUS_ALL
		mouse_filter = Control.MOUSE_FILTER_STOP
		for state in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
			add_theme_stylebox_override(state, StyleBoxEmpty.new())
		_build()
		resized.connect(_layout_content)
		focus_entered.connect(_apply_state)
		focus_exited.connect(_apply_state)
		mouse_entered.connect(grab_focus)
		_apply_state()

	func setup(action_id: String, label_text: String, key_text: String) -> void:
		id = action_id
		key = key_text
		if _label != null:
			_label.text = UiText.upper(label_text)
			_cap_label.text = UiText.upper(key_text)
		_apply_state()

	func _build() -> void:
		_bg = Panel.new()
		_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_bg)

		_label = Label.new()
		_label.add_theme_font_override(&"font", UiTheme.inter(700))
		_label.add_theme_font_size_override(&"font_size", 19)
		_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_label)

		_cap = PanelContainer.new()
		_cap.theme_type_variation = &"KbdBox"
		_cap.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_cap_label = Label.new()
		_cap_label.theme_type_variation = &"Kbd"
		_cap_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_cap_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_cap.add_child(_cap_label)
		add_child(_cap)

		_normal_box = StyleBoxFlat.new()
		_normal_box.bg_color = BODY
		_normal_box.border_width_top = 1
		_normal_box.border_color = HAIRLINE

		_focus_box = StyleBoxFlat.new()
		_focus_box.bg_color = UiTokens.FOCUS_FILL

	func _layout_content() -> void:
		if _bg == null:
			return
		_bg.position = Vector2.ZERO
		_bg.size = size
		var focused := has_focus()
		_cap.visible = focused and not key.is_empty()
		var cap_width := 34.0
		if _cap.visible:
			var font := _cap_label.get_theme_font(&"font")
			var font_size := _cap_label.get_theme_font_size(&"font_size")
			cap_width = maxf(cap_width, font.get_string_size(
				_cap_label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x + 16.0)
		var cap_size := Vector2(cap_width, 24.0)
		_cap.position = Vector2(size.x - PAD_X - cap_size.x, (size.y - cap_size.y) * 0.5)
		_cap.size = cap_size
		var right_reserve := (cap_size.x + 16.0) if _cap.visible else 0.0
		_label.position = Vector2(PAD_X, 0.0)
		_label.size = Vector2(maxf(40.0, size.x - PAD_X * 2.0 - right_reserve), size.y)

	func _apply_state() -> void:
		if _bg == null:
			return
		var focused := has_focus()
		_bg.add_theme_stylebox_override(&"panel", _focus_box if focused else _normal_box)
		_label.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_MARK if focused else IDLE_INK)
		_layout_content()


var _scrim: ColorRect
var _panel: PanelContainer
var _title: Label
var _message: RichTextLabel
var _actions: VBoxContainer
var _rows: Array[ModalAction] = []
var _panel_style: StyleBoxFlat
var _open := false


func _ready() -> void:
	visible = false
	z_index = 100
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build()
	resized.connect(_layout)


func _build() -> void:
	_scrim = ColorRect.new()
	_scrim.color = SCRIM
	_scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	_scrim.gui_input.connect(_on_scrim_input)
	add_child(_scrim)

	_panel = PanelContainer.new()
	_panel_style = StyleBoxFlat.new()
	_panel_style.bg_color = BODY
	_panel_style.shadow_color = Color(0.015, 0.035, 0.078, 0.52)
	_panel_style.shadow_size = 32
	_panel_style.shadow_offset = Vector2(0.0, 18.0)
	_panel.add_theme_stylebox_override(&"panel", _panel_style)
	add_child(_panel)

	var box := VBoxContainer.new()
	box.add_theme_constant_override(&"separation", 0)
	_panel.add_child(box)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override(&"margin_left", int(PAD_X))
	margin.add_theme_constant_override(&"margin_right", int(PAD_X))
	margin.add_theme_constant_override(&"margin_top", int(PAD_TOP))
	margin.add_theme_constant_override(&"margin_bottom", int(PAD_BOTTOM))
	box.add_child(margin)

	var text_col := VBoxContainer.new()
	text_col.add_theme_constant_override(&"separation", 12)
	margin.add_child(text_col)

	_title = Label.new()
	_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_title.add_theme_font_override(&"font", UiTheme.barlow(800))
	_title.add_theme_font_size_override(&"font_size", 36)
	_title.add_theme_color_override(&"font_color", UiTokens.INK)
	_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	text_col.add_child(_title)

	_message = RichTextLabel.new()
	_message.fit_content = true
	_message.scroll_active = false
	_message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_message.add_theme_font_override(&"normal_font", UiTheme.inter(500))
	_message.add_theme_font_size_override(&"normal_font_size", 20)
	_message.add_theme_color_override(&"default_color", UiTokens.INK_2)
	_message.add_theme_constant_override(&"line_separation", 6)
	_message.mouse_filter = Control.MOUSE_FILTER_IGNORE
	text_col.add_child(_message)

	_actions = VBoxContainer.new()
	_actions.add_theme_constant_override(&"separation", 0)
	box.add_child(_actions)


func open(message: String, actions: Array) -> void:
	for row in _rows:
		if row.get_parent() == _actions:
			_actions.remove_child(row)
		row.queue_free()
	_rows.clear()
	for action in actions:
		var row := ModalAction.new()
		row.custom_minimum_size = Vector2(0.0, ROW_H)
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.pressed.connect(_on_row_pressed.bind(String(action.get("id", ""))))
		_actions.add_child(row)
		row.setup(String(action.get("id", "")), String(action.get("label", "")),
			String(action.get("key", "")))
		_rows.append(row)
	_apply_message(message)
	_open = true
	visible = true
	move_to_front()
	_layout()
	focus_first()
	call_deferred("_layout")
	present(_panel, _scrim)


func _apply_message(raw: String) -> void:
	var split_idx := raw.find("\n\n")
	if split_idx >= 0:
		var head := raw.substr(0, split_idx).strip_edges()
		var body := raw.substr(split_idx + 2).strip_edges()
		_title.text = UiText.upper(head)
		_title.visible = not head.is_empty()
		_message.text = body
		_message.visible = not body.is_empty()
		_message.add_theme_font_override(&"normal_font", UiTheme.inter(500))
		_message.add_theme_font_size_override(&"normal_font_size", 20)
		_message.add_theme_color_override(&"default_color", UiTokens.INK_2)
	else:
		_title.text = ""
		_title.visible = false
		_message.text = raw.strip_edges()
		_message.visible = true
		_message.add_theme_font_override(&"normal_font", UiTheme.inter(600))
		_message.add_theme_font_size_override(&"normal_font_size", 22)
		_message.add_theme_color_override(&"default_color", UiTokens.INK)


func close() -> void:
	if not _open:
		release_modal_scrim()
		visible = false
		return
	_open = false
	var focus := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	if focus != null:
		focus.release_focus()
	closed.emit()
	_panel.pivot_offset = _panel.size * 0.5
	dismiss_modal(_panel, _scrim, func() -> void: visible = false)


func is_open() -> bool:
	return _open


func focus_first() -> void:
	if not _rows.is_empty():
		_rows[0].grab_focus()


func move_focus(direction: Vector2i) -> void:
	if _rows.is_empty() or (direction != Vector2i.UP and direction != Vector2i.DOWN):
		return
	var focus := get_viewport().gui_get_focus_owner()
	var index := _rows.find(focus)
	if index == -1:
		_rows[0].grab_focus()
		return
	var step := -1 if direction == Vector2i.UP else 1
	_rows[clampi(index + step, 0, _rows.size() - 1)].grab_focus()


func activate_focused() -> void:
	var focus := get_viewport().gui_get_focus_owner()
	var index := _rows.find(focus)
	if index >= 0:
		_rows[index].pressed.emit()


func _on_row_pressed(id: String) -> void:
	action_chosen.emit(id)


# A click on the dark backdrop cancels; the plate itself stops the mouse.
func _on_scrim_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var mouse := event as InputEventMouseButton
	if mouse.pressed and mouse.button_index == MOUSE_BUTTON_LEFT:
		close()


func _layout() -> void:
	if _scrim == null:
		return
	_scrim.position = Vector2.ZERO
	_scrim.size = size
	if _message == null or size.x <= 0.0:
		return
	var w := minf(PANEL_W, maxf(360.0, size.x - 80.0))
	_panel.custom_minimum_size.x = w
	var text_w := w - PAD_X * 2.0
	_title.custom_minimum_size = Vector2(text_w, 0.0)
	_message.custom_minimum_size = Vector2(text_w, 0.0)
	var panel_height := maxf(_panel.get_combined_minimum_size().y, ROW_H * 2.0)
	_panel.size = Vector2(w, panel_height)
	_panel.position = ((size - _panel.size) * 0.5).round()
	_panel.pivot_offset = _panel.size * 0.5
