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
var _body_height := 0.0
var _teams: Dictionary = {}
var _team_boxes: Dictionary = {}
var _team_header_layer: Control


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
	hints.setup(_keyboard_hints())
	theme_changed.connect(_layout)
	resized.connect(_layout)
	get_viewport().size_changed.connect(_layout)
	_layout()


func setup(new_rows: Array, options: Dictionary = {}) -> void:
	_input_mode = str(options.get("input_mode", _input_mode))
	_show_names = bool(options.get("show_names", _show_names))
	_row_layout = str(options.get("row_layout", _row_layout))
	_back_label = str(options.get("back_label", _back_label))
	set_title(str(options.get("title", "SIDE SELECT")))
	overlay_mode = bool(options.get("overlay", overlay_mode))
	_apply_overlay_mode()
	set_status(
		str(options.get("status", "")),
		bool(options.get("status_error", false))
	)
	hints.setup(
		_gamepad_hints() if _ui_nav != null and _ui_nav.using_gamepad()
		else _keyboard_hints()
	)
	set_teams(options.get("teams", {}) if options.get("teams") is Dictionary else {})
	apply_rows(new_rows)
	_layout()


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
		(node["icon"] as TextureRect).modulate = UiTokens.SIDE_TONES[
			posmod(tone_index, UiTokens.SIDE_TONES.size())
		]
		(node["ready"] as ReadyMark).set_checked(bool(row.get("ready", false)))
		(node["left_cue"] as Polygon2D).visible = side != -1
		(node["right_cue"] as Polygon2D).visible = side != 1
		_place_ready_badge(node, side)
		var name := str(row.get("name", ""))
		if bool(row.get("local", false)) and not name.is_empty():
			name = "YOU  " + name
		(node["name_label"] as Label).text = name

	_update_row_geometry()
	_layout_team_boxes()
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
	return "" if node.is_empty() else (node["name_label"] as Label).text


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
		name_label.visible = _show_names and not name_label.text.is_empty() \
			and row_height >= UiTokens.SIDE_NAME_MIN_ROW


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
	chip_lbl.text = "YOUR CLUB"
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

	var name_label := Label.new()
	name_label.theme_type_variation = &"SidePlayerName"
	name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	name_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name_label.position = Vector2(
		UiTokens.SIDE_DEVICE * 0.5 - UiTokens.SIDE_NAME_W * 0.5,
		UiTokens.SIDE_DEVICE + UiTokens.SIDE_NAME_GAP
	)
	name_label.size = Vector2(UiTokens.SIDE_NAME_W, UiTokens.SIDE_NAME_H)
	name_label.visible = false
	device.add_child(name_label)

	return {
		"root": root,
		"device": device,
		"icon": icon,
		"left_cue": left_cue,
		"right_cue": right_cue,
		"ready": ready,
		"name_label": name_label,
		"last_side": 0,
		"tween": null,
	}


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


func _keyboard_hints() -> Array:
	return [
		{"keys": ["←", "→"], "label": "move"},
		{"keys": ["ENTER"], "label": "ready"},
		{"keys": ["ESC"], "label": _back_label},
	]


func _gamepad_hints() -> Array:
	return [
		{"keys": ["D-PAD"], "label": "move"},
		{"keys": ["A"], "label": "ready"},
		{"keys": ["B"], "label": _back_label},
	]




