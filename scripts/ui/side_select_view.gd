class_name SideSelectView
extends UiScreen

signal row_move_requested(row_id: String, delta: int, input: Dictionary)
signal row_confirm_requested(row_id: String, input: Dictionary)
signal row_cancel_requested(row_id: String, input: Dictionary)
signal back_requested

@onready var panel_wrap: Control = $Design/PanelWrap
@onready var head: PanelContainer = $Design/PanelWrap/Head
@onready var title_label: Label = $Design/PanelWrap/Head/Title
@onready var body: Control = $Design/PanelWrap/Body
@onready var body_fill: TextureRect = $Design/PanelWrap/Body/BodyFill
@onready var home_label: SideSelectVerticalLabel = $Design/PanelWrap/Body/HomeLabel
@onready var away_label: SideSelectVerticalLabel = $Design/PanelWrap/Body/AwayLabel
@onready var track: Control = $Design/PanelWrap/Body/Track
@onready var hints: UiHintsBar = $Design/PanelWrap/Hints
var status_label: Label
var legend: UiLegend

var overlay_mode := false

var _ui_nav: Node
var _input_override: Dictionary = {}
var _rows: Array = []
var _row_nodes: Dictionary = {}
var _row_geometry: Array = []
var _input_mode := "devices"
var _show_names := false
var _row_layout := "stack"
var _back_label := "back"
var _title_key := "sides.title"
var _custom_title := ""
var _body_height := 0.0
var _teams: Dictionary = {}
var _team_boxes: Dictionary = {}
var _team_header_layer: Control
var _lobby_endpoint := ""
var _endpoint_bar: Button
var _endpoint_bg: StyleBoxFlat
var _endpoint_bg_hover: StyleBoxFlat
var _endpoint_tag: Label
var _endpoint_label: Label
var _endpoint_chip: PanelContainer
var _endpoint_chip_style: StyleBoxFlat
var _endpoint_chip_label: Label
var _endpoint_copied_until_ms := 0
var _copied_status_text := ""
var _endpoint_hovered := false


func _ready() -> void:
	body_fill.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	body_fill.stretch_mode = TextureRect.STRETCH_SCALE
	body_fill.texture = _body_gradient()
	_apply_overlay_mode()
	_ui_nav = get_node_or_null("/root/UiNav")
	if _ui_nav != null:
		_ui_nav.moved.connect(_on_nav_moved)
		if _ui_nav.has_signal("moved_gamepad"):
			_ui_nav.moved_gamepad.connect(_on_nav_gamepad_moved)
		_ui_nav.confirmed.connect(_on_nav_confirmed)
		_ui_nav.cancelled.connect(_on_nav_cancelled)
		_ui_nav.device_changed.connect(_on_device_changed)
	status_label = hints.status_label
	legend = hints.legend
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed"):
		ui_locale.locale_changed.connect(_on_locale_changed)
	_apply_locale()
	theme_changed.connect(_layout)
	resized.connect(_layout)
	get_viewport().size_changed.connect(_layout)
	_layout()


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)


func setup(new_rows: Array, options: Dictionary = {}) -> void:
	_input_mode = str(options.get("input_mode", _input_mode))
	_show_names = bool(options.get("show_names", _show_names))
	_row_layout = str(options.get("row_layout", _row_layout))
	_back_label = str(options.get("back_label", _back_label))
	if options.has("title_key"):
		_title_key = str(options["title_key"])
		_custom_title = ""
	elif options.has("title") and str(options["title"]) != "SIDE SELECT":
		_title_key = ""
		_custom_title = str(options["title"])
	else:
		_title_key = "sides.title"
		_custom_title = ""
	_apply_locale()
	overlay_mode = bool(options.get("overlay", overlay_mode))
	_apply_overlay_mode()
	set_status(
		str(options.get("status", "")),
		bool(options.get("status_error", false))
	)
	set_teams(options.get("teams", {}) if options.get("teams") is Dictionary else {})
	if options.has("endpoint"):
		set_lobby_endpoint(str(options.get("endpoint", "")))
	apply_rows(new_rows)
	_layout()


func set_lobby_endpoint(endpoint: String) -> void:
	_lobby_endpoint = endpoint.strip_edges()
	if panel_wrap == null:
		return
	if _lobby_endpoint.is_empty():
		if _endpoint_bar != null:
			_endpoint_bar.visible = false
		_refresh_hints()
		return
	if _endpoint_bar == null:
		_create_endpoint_bar()
	_endpoint_bar.visible = true
	_endpoint_label.text = _lobby_endpoint
	_update_endpoint_visual()
	_layout_endpoint_bar()
	_refresh_hints()


func lobby_endpoint() -> String:
	return _lobby_endpoint


func copy_lobby_endpoint() -> String:
	if _lobby_endpoint.is_empty():
		return ""
	DisplayServer.clipboard_set(_lobby_endpoint)
	_endpoint_copied_until_ms = Time.get_ticks_msec() + 2000
	_update_endpoint_visual()
	_copied_status_text = UiText.t("sides.copied_endpoint", {
		"endpoint": UiText.ltr_isolate(_lobby_endpoint),
	})
	set_status(_copied_status_text, false)
	set_process(true)
	return _lobby_endpoint


func _process(_delta: float) -> void:
	if _endpoint_copied_until_ms == 0:
		set_process(false)
		return
	if Time.get_ticks_msec() >= _endpoint_copied_until_ms:
		_endpoint_copied_until_ms = 0
		_update_endpoint_visual()
		if status_label != null and not _copied_status_text.is_empty() \
				and status_label.text == _copied_status_text:
			set_status("", false)
		_copied_status_text = ""
		set_process(false)


func _input(event: InputEvent) -> void:
	if _lobby_endpoint.is_empty() or not is_visible_in_tree():
		return
	if not InputSetup.window_focused(self):
		return
	if _ui_nav != null and (_ui_nav.is_modal() or _ui_nav.event_was_modal()):
		return
	if event is InputEventKey:
		var key := event as InputEventKey
		var code := key.physical_keycode if key.physical_keycode != 0 else key.keycode
		if key.pressed and not key.echo and code == KEY_C:
			copy_lobby_endpoint()
			get_viewport().set_input_as_handled()
	elif event is InputEventJoypadButton:
		var joy := event as InputEventJoypadButton
		if joy.pressed and int(joy.button_index) == JOY_BUTTON_X:
			copy_lobby_endpoint()
			get_viewport().set_input_as_handled()


func _create_endpoint_bar() -> void:
	_endpoint_bar = Button.new()
	_endpoint_bar.name = "LobbyEndpointButton"
	_endpoint_bar.flat = true
	_endpoint_bar.text = ""
	_endpoint_bar.focus_mode = Control.FOCUS_NONE
	_endpoint_bar.mouse_filter = Control.MOUSE_FILTER_STOP
	_endpoint_bar.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_endpoint_bar.z_index = 4
	for state in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
		_endpoint_bar.add_theme_stylebox_override(state, StyleBoxEmpty.new())
	_endpoint_bar.pressed.connect(copy_lobby_endpoint)
	_endpoint_bar.mouse_entered.connect(func() -> void:
		_endpoint_hovered = true
		_update_endpoint_visual()
	)
	_endpoint_bar.mouse_exited.connect(func() -> void:
		_endpoint_hovered = false
		_update_endpoint_visual()
	)
	panel_wrap.add_child(_endpoint_bar)

	var plate := PanelContainer.new()
	plate.name = "Plate"
	plate.mouse_filter = Control.MOUSE_FILTER_IGNORE
	plate.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_endpoint_bg = StyleBoxFlat.new()
	_endpoint_bg.bg_color = Color(UiTokens.FOCUS_FILL.r, UiTokens.FOCUS_FILL.g, UiTokens.FOCUS_FILL.b, 0.86)
	_endpoint_bg.border_color = Color(1.0, 1.0, 1.0, 0.16)
	_endpoint_bg.set_border_width_all(1)
	_endpoint_bg.set_corner_radius_all(4)
	_endpoint_bg.content_margin_left = 12
	_endpoint_bg.content_margin_right = 8
	_endpoint_bg.content_margin_top = 4
	_endpoint_bg.content_margin_bottom = 4

	_endpoint_bg_hover = _endpoint_bg.duplicate() as StyleBoxFlat
	_endpoint_bg_hover.bg_color = Color(UiTokens.FOCUS_FILL.r, UiTokens.FOCUS_FILL.g, UiTokens.FOCUS_FILL.b, 0.98)
	_endpoint_bg_hover.border_color = UiTokens.FOCUS_MARK
	plate.add_theme_stylebox_override(&"panel", _endpoint_bg)
	_endpoint_bar.add_child(plate)

	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override(&"separation", 10)
	plate.add_child(row)

	_endpoint_tag = Label.new()
	_endpoint_tag.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_endpoint_tag.text = UiText.t("sides.ip_tag")
	_endpoint_tag.add_theme_font_override(&"font", UiTheme.barlow(700))
	_endpoint_tag.add_theme_font_size_override(&"font_size", 14)
	_endpoint_tag.add_theme_color_override(&"font_color", UiTokens.FOCUS_INK_2)
	_endpoint_tag.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(_endpoint_tag)

	_endpoint_label = Label.new()
	_endpoint_label.name = "Address"
	_endpoint_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_endpoint_label.add_theme_font_override(&"font", UiTheme.inter(600))
	_endpoint_label.add_theme_font_size_override(&"font_size", 15)
	_endpoint_label.add_theme_color_override(&"font_color", UiTokens.FOCUS_INK)
	_endpoint_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(_endpoint_label)

	_endpoint_chip = PanelContainer.new()
	_endpoint_chip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_endpoint_chip.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_endpoint_chip_style = StyleBoxFlat.new()
	_endpoint_chip_style.bg_color = Color(1.0, 1.0, 1.0, 0.14)
	_endpoint_chip_style.set_corner_radius_all(3)
	_endpoint_chip_style.content_margin_left = 8
	_endpoint_chip_style.content_margin_right = 8
	_endpoint_chip_style.content_margin_top = 2
	_endpoint_chip_style.content_margin_bottom = 2
	_endpoint_chip.add_theme_stylebox_override(&"panel", _endpoint_chip_style)
	row.add_child(_endpoint_chip)

	_endpoint_chip_label = Label.new()
	_endpoint_chip_label.name = "CopyLabel"
	_endpoint_chip_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_endpoint_chip_label.add_theme_font_override(&"font", UiTheme.barlow(700))
	_endpoint_chip_label.add_theme_font_size_override(&"font_size", 13)
	_endpoint_chip.add_child(_endpoint_chip_label)


func _update_endpoint_visual() -> void:
	if _endpoint_bar == null:
		return
	var plate := _endpoint_bar.get_node_or_null("Plate") as PanelContainer
	var copied := _endpoint_copied_until_ms > 0 and Time.get_ticks_msec() < _endpoint_copied_until_ms
	if plate != null:
		plate.add_theme_stylebox_override(&"panel", _endpoint_bg_hover if (_endpoint_hovered or copied) else _endpoint_bg)
	if copied:
		_endpoint_chip_style.bg_color = UiTokens.FOCUS_MARK
		_endpoint_chip_label.text = UiText.t("sides.copied")
		_endpoint_chip_label.add_theme_color_override(&"font_color", UiTokens.FOCUS_FILL)
	else:
		var use_pad := _ui_nav != null and bool(_ui_nav.using_gamepad())
		_endpoint_chip_style.bg_color = UiTokens.FOCUS_MARK if _endpoint_hovered else Color(1.0, 1.0, 1.0, 0.14)
		_endpoint_chip_label.text = UiText.t("sides.copy_key", {"key": "X" if use_pad else "C"})
		_endpoint_chip_label.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_FILL if _endpoint_hovered else UiTokens.FOCUS_INK)
	_layout_endpoint_bar()


func _layout_endpoint_bar() -> void:
	if _endpoint_bar == null or not _endpoint_bar.visible or hints == null:
		return
	var plate := _endpoint_bar.get_node_or_null("Plate") as PanelContainer
	var bar_size := plate.get_combined_minimum_size() if plate != null else Vector2(240.0, 32.0)
	bar_size.y = maxf(bar_size.y, 32.0)
	_endpoint_bar.size = bar_size
	var legend_y := hints.position.y + hints.height() - UiTokens.HINTS_LEGEND_H
	_endpoint_bar.position = Vector2(
		UiTokens.PANEL_W - bar_size.x,
		legend_y + (UiTokens.HINTS_LEGEND_H - bar_size.y) * 0.5
	)


func _refresh_hints() -> void:
	if hints == null:
		return
	var gamepad := _ui_nav != null and bool(_ui_nav.using_gamepad())
	hints.setup(_gamepad_hints() if gamepad else _keyboard_hints())


func set_teams(teams: Dictionary) -> void:
	_teams = teams.duplicate(true)
	if panel_wrap == null or head == null:
		return
	var has_teams := (_teams.get("home") is Dictionary) and (_teams.get("away") is Dictionary)
	if not has_teams:
		if _team_header_layer != null:
			_team_header_layer.visible = false
		for key in _team_boxes:
			var box: Control = _team_boxes[key]["root"]
			if box != null:
				box.visible = false
		return
	if _team_header_layer == null:
		_team_header_layer = Control.new()
		_team_header_layer.name = "TeamHeaderLayer"
		_team_header_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_team_header_layer.z_index = 1
		panel_wrap.add_child(_team_header_layer)
	_team_header_layer.visible = true
	if _team_boxes.is_empty():
		_team_boxes["home"] = _create_team_box(true)
		_team_boxes["away"] = _create_team_box(false)
	for side_key in ["home", "away"]:
		var info: Dictionary = _teams[side_key]
		var nodes: Dictionary = _team_boxes[side_key]
		(nodes["root"] as Control).visible = true
		var crest_tex = info.get("crest")
		var crest: TextureRect = nodes["crest"]
		crest.texture = crest_tex if crest_tex is Texture2D else null
		crest.visible = crest.texture != null
		var club_name := str(info.get("name", ""))
		if club_name.is_empty():
			club_name = str(info.get("short_name", ""))
		var name_lbl: Label = nodes["name"]
		name_lbl.text = club_name.to_upper()
		var font := UiTheme.barlow(700)
		var text_w := font.get_string_size(name_lbl.text, HORIZONTAL_ALIGNMENT_LEFT, -1, 22).x
		var max_name_w := 380.0
		if text_w > max_name_w:
			name_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			name_lbl.clip_text = true
			name_lbl.custom_minimum_size = Vector2(max_name_w, 0.0)
		else:
			name_lbl.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
			name_lbl.clip_text = false
			name_lbl.custom_minimum_size = Vector2.ZERO
		(nodes["chip"] as Control).visible = bool(info.get("own", false))
	_layout_team_boxes()


func teams_visible() -> bool:
	if _team_boxes.is_empty():
		return false
	return (_team_boxes["home"]["root"] as Control).visible \
		and (_team_boxes["away"]["root"] as Control).visible


func team_name_text(side_key: String) -> String:
	if not _team_boxes.has(side_key):
		return ""
	return (_team_boxes[side_key]["name"] as Label).text


func team_own_visible(side_key: String) -> bool:
	if not _team_boxes.has(side_key):
		return false
	return (_team_boxes[side_key]["chip"] as Control).visible


func apply_rows(new_rows: Array) -> void:
	var ids: Array[String] = []
	for raw_row in new_rows:
		if raw_row is Dictionary:
			ids.append(str((raw_row as Dictionary).get("id", "row:%d" % ids.size())))
	for id in _row_nodes.keys():
		if not ids.has(id):
			var removed: Dictionary = _row_nodes[id]
			(removed["root"] as Node).queue_free()
			_row_nodes.erase(id)

	var changed: Dictionary = {}
	_rows.clear()
	for i in new_rows.size():
		var row: Dictionary = new_rows[i] if new_rows[i] is Dictionary \
			else {"id": "row:%d" % i}
		var id := str(row.get("id", "row:%d" % i))
		var node: Dictionary = _row_nodes.get(id, {})
		var created := node.is_empty()
		if created:
			node = _create_row()
			node["root"].name = "Row_%s" % id.validate_node_name()
			_row_nodes[id] = node
		_rows.append(row)

		var side := int(row.get("side", 0))
		var last_side := int(node.get("last_side", side))
		if created:
			changed[id] = "new"
		elif side != last_side:
			changed[id] = "move"
		node["last_side"] = side

		var kind := str(row.get("kind", "keyboard"))
		(node["icon"] as TextureRect).texture = UiIcon.texture(
			"gamepad" if kind == "gamepad" else "keyboard"
		)
		var tone_index := int(row.get("tone_index", i))
		var tone: Color = UiTokens.SIDE_TONES[
			posmod(tone_index, UiTokens.SIDE_TONES.size())
		]
		(node["icon"] as TextureRect).modulate = tone
		(node["ready"] as ReadyMark).set_checked(bool(row.get("ready", false)))
		(node["left_cue"] as Polygon2D).visible = side != -1
		(node["right_cue"] as Polygon2D).visible = side != 1
		_place_ready_badge(node, side)
		var raw_name := str(row.get("name", "")).strip_edges()
		var is_local := bool(row.get("local", false))
		var name_lbl := node["name_label"] as Label
		name_lbl.text = raw_name.to_upper()
		name_lbl.add_theme_color_override(&"font_color", UiTokens.INK if is_local else UiTokens.INK_2)
		var you_chip := node["you_chip"] as PanelContainer
		you_chip.visible = is_local and not raw_name.is_empty()
		var you_lbl := node["you_label"] as Label
		you_lbl.text = UiText.t("common.you")
		var you_style := node["you_chip_style"] as StyleBoxFlat
		you_style.bg_color = tone
		_layout_row_name(node)

	_update_row_geometry()
	_layout_team_boxes()
	_layout_endpoint_bar()
	for i in _rows.size():
		var id := str(_rows[i].get("id", "row:%d" % i))
		var node: Dictionary = _row_nodes.get(id, {})
		if node.is_empty():
			continue
		if changed.get(id, "") == "move":
			_apply_device_x(node, i, true)
		elif changed.get(id, "") == "new":
			_apply_device_x(node, i, false)


func set_title(text: String) -> void:
	if title_label != null:
		title_label.text = text


func set_status(text: String, error := false) -> void:
	if hints == null:
		return
	hints.set_status(text, error)


func set_overlay_mode(enabled: bool) -> void:
	overlay_mode = enabled
	_apply_overlay_mode()


func rows_count() -> int:
	return _rows.size()


func head_height() -> float:
	return UiTokens.SIDE_HEAD_H


func body_height() -> float:
	return _body_height


func device_size() -> float:
	return UiTokens.SIDE_DEVICE


func edge_inset() -> float:
	return UiTokens.SIDE_DEVICE_INSET


func design_scale_value() -> float:
	return design.scale.x


func row_device_x(row_id: String) -> float:
	var node: Dictionary = _row_nodes.get(row_id, {})
	if node.is_empty():
		return -1.0
	return (node["device"] as Control).position.x


func row_device_rect(row_id: String) -> Rect2:
	var node: Dictionary = _row_nodes.get(row_id, {})
	if node.is_empty():
		return Rect2()
	return (node["device"] as Control).get_global_rect()


func row_ready_visible(row_id: String) -> bool:
	var node: Dictionary = _row_nodes.get(row_id, {})
	return not node.is_empty() and (node["ready"] as ReadyMark).visible


func row_ready_x(row_id: String) -> float:
	var node: Dictionary = _row_nodes.get(row_id, {})
	return -1.0 if node.is_empty() else (node["ready"] as Control).position.x


func row_ready_y(row_id: String) -> float:
	var node: Dictionary = _row_nodes.get(row_id, {})
	return -1.0 if node.is_empty() else (node["ready"] as Control).position.y


func row_cue_visible(row_id: String, left: bool) -> bool:
	var node: Dictionary = _row_nodes.get(row_id, {})
	if node.is_empty():
		return false
	return bool((node["left_cue" if left else "right_cue"] as Polygon2D).visible)


func row_tone(row_id: String) -> Color:
	var node: Dictionary = _row_nodes.get(row_id, {})
	if node.is_empty():
		return Color.TRANSPARENT
	return (node["icon"] as TextureRect).modulate


func row_name_text(row_id: String) -> String:
	var node: Dictionary = _row_nodes.get(row_id, {})
	if node.is_empty():
		return ""
	var label_text := (node["name_label"] as Label).text
	if label_text.is_empty():
		return ""
	if (node["you_chip"] as Control).visible:
		return UiText.t("sides.you_name", {"name": UiText.ltr_isolate(label_text)})
	return label_text


func status_text() -> String:
	return status_label.text


func _body_gradient() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 0.5, 1.0])
	gradient.colors = PackedColorArray([
		UiTokens.SIDE_BODY,
		UiTokens.SIDE_BODY,
		UiTokens.SIDE_BODY_FADE,
	])
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.width = 8
	texture.height = 256
	texture.fill_from = Vector2(0.0, 0.0)
	texture.fill_to = Vector2(0.0, 1.0)
	return texture


func _apply_overlay_mode() -> void:
	if stage != null:
		stage.set_overlay_mode(overlay_mode)


func _layout() -> void:
	if not is_inside_tree():
		return
	var view := get_viewport_rect().size
	if view.x <= 0.0 or view.y <= 0.0:
		return

	layout_canvas()

	_body_height = clampf(
		UiTokens.SIDE_BODY_RATIO * UiTokens.DESIGN_SIZE.y,
		UiTokens.SIDE_BODY_MIN,
		UiTokens.SIDE_BODY_MAX
	)
	var hints_height := hints.height()
	var total_height := UiTokens.SIDE_HEAD_H + UiTokens.GAP + _body_height \
		+ UiTokens.HINTS_GAP + hints_height
	panel_wrap.position = Vector2(
		(UiTokens.DESIGN_SIZE.x - UiTokens.PANEL_W) * 0.5,
		(UiTokens.DESIGN_SIZE.y - total_height) * 0.5
	)
	panel_wrap.size = Vector2(UiTokens.PANEL_W, total_height)

	head.position = Vector2.ZERO
	head.size = Vector2(UiTokens.PANEL_W, UiTokens.SIDE_HEAD_H)

	var body_position := Vector2(0.0, UiTokens.SIDE_HEAD_H + UiTokens.GAP)
	body.position = body_position
	body.size = Vector2(UiTokens.PANEL_W, _body_height)
	body_fill.position = Vector2.ZERO
	body_fill.size = body.size
	home_label.position = Vector2(UiTokens.SIDE_LABEL_OFFSET, 0.0)
	home_label.size = Vector2(UiTokens.SIDE_LABEL_BOX, _body_height)
	away_label.position = Vector2(
		UiTokens.PANEL_W - UiTokens.SIDE_LABEL_OFFSET - UiTokens.SIDE_LABEL_BOX,
		0.0
	)
	away_label.size = Vector2(UiTokens.SIDE_LABEL_BOX, _body_height)

	track.position = Vector2(0.0, UiTokens.SIDE_TRACK_INSET)
	track.size = Vector2(
		UiTokens.PANEL_W,
		_body_height - UiTokens.SIDE_TRACK_INSET * 2.0
	)

	var status_y := body_position.y + _body_height + UiTokens.HINTS_GAP
	hints.position = Vector2(0.0, status_y)
	hints.size = Vector2(UiTokens.PANEL_W, hints_height)

	_update_row_geometry()
	_layout_team_boxes()
	_layout_endpoint_bar()
	for i in _rows.size():
		var id := str(_rows[i].get("id", "row:%d" % i))
		var node: Dictionary = _row_nodes.get(id, {})
		if not node.is_empty():
			_apply_device_x(node, i, false)


func _update_row_geometry() -> void:
	_row_geometry.clear()
	var count := _rows.size()
	if count == 0:
		return
	var row_gap := UiTokens.SIDE_ROW_GAP
	var row_height := (
		track.size.y - row_gap * float(count - 1)
	) / float(count)
	if _row_layout == "stack":
		var extra := 0.0
		if _show_names:
			extra = UiTokens.SIDE_NAME_GAP + UiTokens.SIDE_NAME_H
		var stack_height := UiTokens.SIDE_DEVICE + UiTokens.SIDE_ROW_PAD + extra
		if stack_height * float(count) + row_gap * float(count - 1) <= track.size.y:
			row_height = stack_height
	for i in count:
		var top := float(i) * (row_height + row_gap)
		_row_geometry.append({"top": top, "height": row_height})
		var id := str(_rows[i].get("id", "row:%d" % i))
		var node: Dictionary = _row_nodes.get(id, {})
		if node.is_empty():
			continue
		var root := node["root"] as Control
		root.position = Vector2(0.0, top)
		root.size = Vector2(track.size.x, row_height)
		var device := node["device"] as Control
		device.position.y = row_height * 0.5 - UiTokens.SIDE_DEVICE * 0.5
		var name_label := node["name_label"] as Label
		var name_box := node["name_box"] as Control
		name_box.visible = _show_names and not name_label.text.is_empty() \
			and row_height >= UiTokens.SIDE_NAME_MIN_ROW
		_layout_row_name(node)


func _apply_device_x(node: Dictionary, index: int, animate: bool) -> void:
	if index < 0 or index >= _row_geometry.size():
		return
	var side := int(_rows[index].get("side", 0))
	var position_ratio := 0.0 if side < 0 else (1.0 if side > 0 else 0.5)
	var x := UiTokens.SIDE_DEVICE_INSET + (
		track.size.x - UiTokens.SIDE_DEVICE - UiTokens.SIDE_DEVICE_INSET * 2.0
	) * position_ratio
	var device := node["device"] as Control
	var current: Tween = node.get("tween")
	if current != null and current.is_valid():
		current.kill()
	node["tween"] = null
	if not animate:
		device.position.x = x
		return
	var tween := create_tween()
	tween.tween_property(device, "position:x", x, UiTokens.SIDE_DEVICE_MOVE) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	node["tween"] = tween


func _place_ready_badge(node: Dictionary, side: int) -> void:
	var ready := node["ready"] as Control
	var x := (UiTokens.SIDE_DEVICE - UiTokens.SIDE_READY) * 0.5
	var y := (UiTokens.SIDE_DEVICE - UiTokens.SIDE_READY) * 0.5
	if side < 0:
		x = -UiTokens.SIDE_READY - UiTokens.SIDE_READY_SIDE_GAP
	elif side > 0:
		x = UiTokens.SIDE_DEVICE + UiTokens.SIDE_READY_SIDE_GAP
	else:
		y = UiTokens.SIDE_READY_LIFT
	ready.position = Vector2(x, y)


func _create_team_box(is_home: bool) -> Dictionary:
	var root := HBoxContainer.new()
	root.name = "HomeTeamHeader" if is_home else "AwayTeamHeader"
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_theme_constant_override(&"separation", 12)
	root.alignment = BoxContainer.ALIGNMENT_BEGIN if is_home else BoxContainer.ALIGNMENT_END
	_team_header_layer.add_child(root)

	var crest := TextureRect.new()
	crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
	crest.custom_minimum_size = Vector2(36.0, 36.0)
	crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	crest.size_flags_vertical = Control.SIZE_SHRINK_CENTER

	var name_lbl := Label.new()
	name_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name_lbl.add_theme_font_override(&"font", UiTheme.barlow(700))
	name_lbl.add_theme_font_size_override(&"font_size", 22)
	name_lbl.add_theme_color_override(&"font_color", Color(1.0, 1.0, 1.0, 0.96))
	name_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if is_home else HORIZONTAL_ALIGNMENT_RIGHT
	name_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER

	var chip_panel := PanelContainer.new()
	chip_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chip_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var chip_style := StyleBoxFlat.new()
	chip_style.bg_color = UiTokens.FOCUS_MARK
	chip_style.content_margin_left = 8
	chip_style.content_margin_right = 8
	chip_style.content_margin_top = 2
	chip_style.content_margin_bottom = 2
	chip_style.corner_radius_top_left = 3
	chip_style.corner_radius_top_right = 3
	chip_style.corner_radius_bottom_right = 3
	chip_style.corner_radius_bottom_left = 3
	chip_panel.add_theme_stylebox_override(&"panel", chip_style)
	var chip_lbl := Label.new()
	chip_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chip_lbl.text = UiText.t("sides.your_club")
	chip_lbl.add_theme_font_override(&"font", UiTheme.barlow(700))
	chip_lbl.add_theme_font_size_override(&"font_size", 12)
	chip_lbl.add_theme_color_override(&"font_color", UiTokens.FOCUS_FILL)
	chip_panel.add_child(chip_lbl)
	chip_panel.visible = false

	if is_home:
		root.add_child(crest)
		root.add_child(name_lbl)
		root.add_child(chip_panel)
	else:
		root.add_child(chip_panel)
		root.add_child(name_lbl)
		root.add_child(crest)

	return {
		"root": root,
		"crest": crest,
		"name": name_lbl,
		"chip": chip_panel,
		"chip_label": chip_lbl,
	}


func _layout_team_boxes() -> void:
	if _team_boxes.is_empty() or _team_header_layer == null or head == null:
		return
	_team_header_layer.position = head.position
	_team_header_layer.size = head.size
	var pad_x := 20.0
	var center_reserve := 320.0
	var box_w := maxf(240.0, (head.size.x - pad_x * 2.0 - center_reserve) * 0.5)
	var box_h := head.size.y
	var home_root: Control = _team_boxes["home"]["root"]
	home_root.position = Vector2(pad_x, 0.0)
	home_root.size = Vector2(box_w, box_h)
	var away_root: Control = _team_boxes["away"]["root"]
	away_root.position = Vector2(head.size.x - pad_x - box_w, 0.0)
	away_root.size = Vector2(box_w, box_h)


func _create_row() -> Dictionary:
	var root := Control.new()
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	track.add_child(root)

	var device := Control.new()
	device.mouse_filter = Control.MOUSE_FILTER_IGNORE
	device.size = Vector2(UiTokens.SIDE_DEVICE, UiTokens.SIDE_DEVICE)
	root.add_child(device)

	var icon := TextureRect.new()
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.position = Vector2(
		(UiTokens.SIDE_DEVICE - UiTokens.SIDE_GLYPH) * 0.5,
		(UiTokens.SIDE_DEVICE - UiTokens.SIDE_GLYPH) * 0.5
	)
	icon.size = Vector2(UiTokens.SIDE_GLYPH, UiTokens.SIDE_GLYPH)
	device.add_child(icon)

	var center_y := UiTokens.SIDE_DEVICE * 0.5
	var half_cue := UiTokens.SIDE_CUE_H * 0.5
	var left_base := -UiTokens.SIDE_CUE_GAP + UiTokens.SIDE_CUE_W
	var left_tip := -UiTokens.SIDE_CUE_GAP
	var left_cue := Polygon2D.new()
	left_cue.polygon = PackedVector2Array([
		Vector2(left_tip, center_y),
		Vector2(left_base, center_y - half_cue),
		Vector2(left_base, center_y + half_cue),
	])
	left_cue.color = UiTokens.SIDE_CUE
	device.add_child(left_cue)

	var right_tip := UiTokens.SIDE_DEVICE + UiTokens.SIDE_CUE_GAP
	var right_base := right_tip - UiTokens.SIDE_CUE_W
	var right_cue := Polygon2D.new()
	right_cue.polygon = PackedVector2Array([
		Vector2(right_base, center_y - half_cue),
		Vector2(right_tip, center_y),
		Vector2(right_base, center_y + half_cue),
	])
	right_cue.color = UiTokens.SIDE_CUE
	device.add_child(right_cue)

	var ready := ReadyMark.new()
	ready.size = Vector2(UiTokens.SIDE_READY, UiTokens.SIDE_READY)
	ready.position = Vector2(
		UiTokens.SIDE_DEVICE - UiTokens.SIDE_READY + UiTokens.SIDE_READY_INSET,
		UiTokens.SIDE_READY_LIFT
	)
	ready.visible = false
	device.add_child(ready)

	var name_box := HBoxContainer.new()
	name_box.name = "NameBox"
	name_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name_box.alignment = BoxContainer.ALIGNMENT_CENTER
	name_box.add_theme_constant_override(&"separation", 6)
	name_box.visible = false
	device.add_child(name_box)

	var you_chip := PanelContainer.new()
	you_chip.name = "YouChip"
	you_chip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	you_chip.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var you_chip_style := StyleBoxFlat.new()
	you_chip_style.bg_color = UiTokens.SIDE_TONES[0]
	you_chip_style.set_corner_radius_all(3)
	you_chip_style.content_margin_left = 6
	you_chip_style.content_margin_right = 6
	you_chip_style.content_margin_top = 1
	you_chip_style.content_margin_bottom = 1
	you_chip.add_theme_stylebox_override(&"panel", you_chip_style)
	var you_lbl := Label.new()
	you_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	you_lbl.text = UiText.t("common.you")
	you_lbl.add_theme_font_override(&"font", UiTheme.barlow(700))
	you_lbl.add_theme_font_size_override(&"font_size", 12)
	you_lbl.add_theme_color_override(&"font_color", Color.WHITE)
	you_chip.add_child(you_lbl)
	you_chip.visible = false
	name_box.add_child(you_chip)

	var name_label := Label.new()
	name_label.name = "NameLabel"
	name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	name_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	name_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	name_label.add_theme_font_override(&"font", UiTheme.barlow(700))
	name_label.add_theme_font_size_override(&"font_size", 19)
	name_label.add_theme_color_override(&"font_color", UiTokens.INK_2)
	name_box.add_child(name_label)

	return {
		"root": root,
		"device": device,
		"icon": icon,
		"left_cue": left_cue,
		"right_cue": right_cue,
		"ready": ready,
		"name_box": name_box,
		"you_chip": you_chip,
		"you_label": you_lbl,
		"you_chip_style": you_chip_style,
		"name_label": name_label,
		"last_side": 0,
		"tween": null,
	}


func _layout_row_name(node: Dictionary) -> void:
	var name_box := node.get("name_box") as Control
	if name_box == null:
		return
	var min_sz := name_box.get_combined_minimum_size()
	var w := maxf(min_sz.x, UiTokens.SIDE_NAME_W)
	var h := maxf(min_sz.y, 24.0)
	name_box.size = Vector2(w, h)
	name_box.position = Vector2(UiTokens.SIDE_DEVICE * 0.5 - w * 0.5, 86.0)


func _input_row() -> Dictionary:
	if _rows.is_empty():
		return {}
	if _input_mode == "local_player":
		for row in _rows:
			if bool(row.get("local", false)):
				return {"row": row}
		return {}
	if not _input_override.is_empty():
		return _gamepad_row(int(_input_override.get("device", -1)))
	if _ui_nav != null and _ui_nav.last_input_gamepad():
		return _gamepad_row(int(_ui_nav.last_device_id()))
	for row in _rows:
		if str(row.get("kind", "")) == "keyboard" and bool(row.get("local", true)):
			return {"row": row}
	return {}


func _gamepad_row(device_id: int) -> Dictionary:
	for row in _rows:
		if str(row.get("kind", "")) == "gamepad" \
				and int(row.get("device", -1)) == device_id \
				and bool(row.get("local", true)):
			return {"row": row}
	return {}


func _current_input() -> Dictionary:
	if not _input_override.is_empty():
		return _input_override
	if _ui_nav == null or not _ui_nav.last_input_gamepad():
		return {"kind": "keyboard", "device": 0}
	return {"kind": "gamepad", "device": int(_ui_nav.last_device_id())}


func _on_nav_moved(direction: Vector2i) -> void:
	if _ui_nav != null and _ui_nav.event_was_modal():
		return
	# Gamepad directions arrive per device on moved_gamepad, so each player can
	# move their own row at the same time in 2P.
	if _ui_nav != null and _ui_nav.last_input_gamepad():
		return
	_emit_move(direction)


func _on_nav_gamepad_moved(direction: Vector2i, device: int) -> void:
	if _ui_nav != null and _ui_nav.event_was_modal():
		return
	_input_override = {"kind": "gamepad", "device": device}
	_emit_move(direction)
	_input_override = {}


func _emit_move(direction: Vector2i) -> void:
	if direction != Vector2i.LEFT and direction != Vector2i.RIGHT:
		return
	var target := _input_row()
	if target.is_empty():
		return
	var row: Dictionary = target["row"]
	row_move_requested.emit(
		str(row.get("id", "")),
		-1 if direction == Vector2i.LEFT else 1,
		_current_input()
	)


func _on_nav_confirmed() -> void:
	if _ui_nav != null and _ui_nav.event_was_modal():
		return
	var target := _input_row()
	if target.is_empty():
		return
	var row: Dictionary = target["row"]
	row_confirm_requested.emit(str(row.get("id", "")), _current_input())


func _on_nav_cancelled() -> void:
	if _ui_nav != null and _ui_nav.event_was_modal():
		return
	var target := _input_row()
	if target.is_empty():
		back_requested.emit()
		return
	var row: Dictionary = target["row"]
	row_cancel_requested.emit(str(row.get("id", "")), _current_input())


func _on_device_changed(gamepad: bool) -> void:
	hints.setup(_gamepad_hints() if gamepad else _keyboard_hints())
	_update_endpoint_visual()


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	if title_label != null:
		title_label.text = UiText.t(_title_key) if not _title_key.is_empty() else _custom_title
	if home_label != null:
		home_label.text = UiText.t("common.home")
	if away_label != null:
		away_label.text = UiText.t("common.away")
	for i in _rows.size():
		var row: Dictionary = _rows[i]
		var id := str(row.get("id", "row:%d" % i))
		var node: Dictionary = _row_nodes.get(id, {})
		if node.is_empty():
			continue
		if node.has("you_label"):
			(node["you_label"] as Label).text = UiText.t("common.you")
		_layout_row_name(node)
	for side_key in _team_boxes:
		var nodes: Dictionary = _team_boxes[side_key]
		if nodes.has("chip_label"):
			(nodes["chip_label"] as Label).text = UiText.t("sides.your_club")
	_layout_team_boxes()
	if _endpoint_tag != null:
		_endpoint_tag.text = UiText.t("sides.ip_tag")
	if _endpoint_bar != null:
		_update_endpoint_visual()
	if _endpoint_copied_until_ms > 0 and Time.get_ticks_msec() < _endpoint_copied_until_ms \
			and status_label != null and not _copied_status_text.is_empty() \
			and status_label.text == _copied_status_text:
		_copied_status_text = UiText.t("sides.copied_endpoint", {
			"endpoint": UiText.ltr_isolate(_lobby_endpoint),
		})
		set_status(_copied_status_text, false)
	if hints != null:
		hints.setup(
			_gamepad_hints() if _ui_nav != null and _ui_nav.using_gamepad()
			else _keyboard_hints()
		)


func _localized_back_label() -> String:
	match _back_label:
		"leave":
			return UiText.t("hints.leave")
		"back":
			return UiText.t("hints.back")
		_:
			return _back_label


func _keyboard_hints() -> Array:
	var result := [
		{"keys": ["←", "→"], "label": UiText.t("hints.move")},
		{"keys": ["ENTER"], "label": UiText.t("hints.ready")},
		{"keys": ["ESC"], "label": _localized_back_label()},
	]
	if not _lobby_endpoint.is_empty():
		result.append({"keys": ["C"], "label": UiText.t("hints.copy_ip")})
	return result


func _gamepad_hints() -> Array:
	var result := [
		{"keys": ["D-PAD"], "label": UiText.t("hints.move")},
		{"keys": ["A"], "label": UiText.t("hints.ready")},
		{"keys": ["B"], "label": _localized_back_label()},
	]
	if not _lobby_endpoint.is_empty():
		result.append({"keys": ["X"], "label": UiText.t("hints.copy_ip")})
	return result




