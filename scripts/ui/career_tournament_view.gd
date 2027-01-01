class_name CareerTournamentView
extends Control
# The competition screen: the club's league table with its zones, a full cup
# bracket, continental tables/groups/brackets, and a super-cup match. The hub
# owns input, hints and the fade/scale transition; this node draws and scrolls.

const PAD := 24.0
const LOGO := Vector2(56.0, 73.0)
const HEADER_H := 152.0
const EMBEDDED_CHIP_H := 36.0
const CHIP_H := 28.0
const CHIP_GAP := 8.0
const TABLE_ROW_H := 28.0
const ZONE_UCL := Color(0.231, 0.357, 0.859)
const ZONE_UEL := Color(0.910, 0.349, 0.047)
const ZONE_UECL := Color(0.059, 0.478, 0.302)
const ZONE_UP := Color(0.184, 0.490, 0.310)
const ZONE_DOWN := Color(0.698, 0.227, 0.282)
const ZONE_WARN := Color(0.690, 0.478, 0.071)
const TABLE_HEAD_H := 24.0
const NOTE_H := 56.0
const GROUP_GAP := 18.0
const GROUP_TITLE_H := 24.0
const GROUP_HEAD_H := 22.0
const GROUP_ROW_H := 24.0
const BRACKET_HEAD_H := 26.0
const TIE_H := 56.0
const BYE_H := 22.0
const TIE_GAP := 6.0
const PIN_ROUNDS := 4
const PIN_GAP := 10.0
const BRACKET_GAP := 14.0
const SPLIT_GAP := 18.0
const STAGE_HEAD_H := 26.0
const MATCH_W := 720.0
const MATCH_H := 220.0
const TABLE_COLUMNS := [
	{"key": "position", "width": 40.0, "label": "#", "label_key": "table.col.rank", "align": "left"},
	{"key": "crest", "width": 26.0, "label": "", "align": "left"},
	{"key": "club_name", "width": 0.0, "label": "CLUB", "label_key": "table.col.club", "align": "left"},
	{"key": "played", "width": 50.0, "label": "P", "label_key": "table.col.p", "align": "right"},
	{"key": "won", "width": 50.0, "label": "W", "label_key": "table.col.w", "align": "right"},
	{"key": "drawn", "width": 50.0, "label": "D", "label_key": "table.col.d", "align": "right"},
	{"key": "lost", "width": 50.0, "label": "L", "label_key": "table.col.l", "align": "right"},
	{"key": "goals_for", "width": 60.0, "label": "GF", "label_key": "table.col.gf", "align": "right"},
	{"key": "goals_against", "width": 60.0, "label": "GA", "label_key": "table.col.ga", "align": "right"},
	{"key": "goal_difference", "width": 70.0, "label": "GD", "label_key": "table.col.gd", "align": "right"},
	{"key": "points", "width": 60.0, "label": "PTS", "label_key": "table.col.pts", "align": "right"},
]
# The two-column split gives a table half the canvas. The number columns give
# their width back to the club name instead of clipping it.
const TABLE_COLUMNS_NARROW := [
	{"key": "position", "width": 30.0, "label": "#", "label_key": "table.col.rank", "align": "left"},
	{"key": "crest", "width": 20.0, "label": "", "align": "left"},
	{"key": "club_name", "width": 0.0, "label": "CLUB", "label_key": "table.col.club", "align": "left"},
	{"key": "played", "width": 38.0, "label": "P", "label_key": "table.col.p", "align": "right"},
	{"key": "won", "width": 34.0, "label": "W", "label_key": "table.col.w", "align": "right"},
	{"key": "drawn", "width": 34.0, "label": "D", "label_key": "table.col.d", "align": "right"},
	{"key": "lost", "width": 34.0, "label": "L", "label_key": "table.col.l", "align": "right"},
	{"key": "goals_for", "width": 44.0, "label": "GF", "label_key": "table.col.gf", "align": "right"},
	{"key": "goals_against", "width": 44.0, "label": "GA", "label_key": "table.col.ga", "align": "right"},
	{"key": "goal_difference", "width": 46.0, "label": "GD", "label_key": "table.col.gd", "align": "right"},
	{"key": "points", "width": 44.0, "label": "PTS", "label_key": "table.col.pts", "align": "right"},
]
const GROUP_COLUMNS := [
	{"key": "position", "width": 24.0, "label": "#", "label_key": "table.col.rank", "align": "left"},
	{"key": "crest", "width": 16.0, "label": "", "align": "left"},
	{"key": "club_name", "width": 0.0, "label": "CLUB", "label_key": "table.col.club", "align": "left"},
	{"key": "played", "width": 30.0, "label": "P", "label_key": "table.col.p", "align": "right"},
	{"key": "goal_difference", "width": 36.0, "label": "GD", "label_key": "table.col.gd", "align": "right"},
	{"key": "points", "width": 32.0, "label": "PTS", "label_key": "table.col.pts", "align": "right"},
]

var _card: Panel
var _logo: TextureRect
var _monogram: Label
var _eyebrow: Label
var _title: Label
var _meta: Label
var _divider: ColorRect
var _chips: Array = []
var _scroll: ScrollContainer
var _bracket_head: Control
var _pinned: Control
var _pin_cards: Array = []
var _body: Control
var _lines: Control
var _bracket_lines: Array = []
var _model: Dictionary = {}
var _index := 0
var _zone_competition := ""
var split_columns := true
var _open := false
var _embedded := false
var _card_rect := Rect2()
var _own_y := -1.0
var _own_table_y := -1.0
var _own_table_h := 0.0
var _own_current := false
var _row_h := TABLE_ROW_H


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_card = Panel.new()
	var box := StyleBoxFlat.new()
	box.bg_color = Color(UiTokens.TILE, 1.0)
	box.shadow_color = UiTokens.SHADOW
	box.shadow_size = 16
	box.shadow_offset = Vector2(0.0, 12.0)
	_card.add_theme_stylebox_override(&"panel", box)
	add_child(_card)

	_logo = TextureRect.new()
	_logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_logo.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_card.add_child(_logo)
	_monogram = _label(24, UiTheme.inter(700), UiTokens.INK)
	_monogram.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_monogram.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_card.add_child(_monogram)
	_eyebrow = _label(14, UiTheme.inter(600), UiTokens.INK_2)
	_title = _label(30, UiTheme.inter(700), UiTokens.INK)
	_meta = _label(14, UiTheme.inter(600), UiTokens.INK_2)
	_meta.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_divider = ColorRect.new()
	_divider.color = Color(UiTokens.INK, 0.15)
	_divider.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER
	_bracket_head = Control.new()
	_bracket_head.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_body = Control.new()
	_scroll.add_child(_body)
	_pinned = Control.new()
	_pinned.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pinned.clip_contents = true
	for node in [_eyebrow, _title, _meta, _divider, _bracket_head, _scroll,
			_pinned]:
		_card.add_child(node)
	_scroll.get_v_scroll_bar().value_changed.connect(_on_scroll_changed)
	resized.connect(_on_resized)


func set_embedded(enabled: bool) -> void:
	_embedded = enabled
	if _card == null:
		return
	var box := StyleBoxFlat.new()
	box.bg_color = Color(UiTokens.TILE, 1.0)
	if not _embedded:
		box.shadow_color = UiTokens.SHADOW
		box.shadow_size = 16
		box.shadow_offset = Vector2(0.0, 12.0)
	_card.add_theme_stylebox_override(&"panel", box)
	for node in [_logo, _monogram, _eyebrow, _title, _meta, _divider]:
		if node != null:
			node.visible = not _embedded
	if _embedded:
		visible = true
		mouse_filter = Control.MOUSE_FILTER_STOP
		if size.x > 0.0 and size.y > 0.0:
			layout_overlay(Rect2(Vector2.ZERO, size))
	else:
		visible = _open
		mouse_filter = Control.MOUSE_FILTER_IGNORE


func is_embedded() -> bool:
	return _embedded


func has_phase_chips() -> bool:
	return _chips.size() > 1


func _on_resized() -> void:
	if _embedded and size.x > 0.0 and size.y > 0.0:
		layout_overlay(Rect2(Vector2.ZERO, size))


func setup(model: Dictionary) -> void:
	_model = model
	_index = 0
	var competitions: Array = _as_array(model.get("competitions", []))
	for index in range(competitions.size()):
		if bool((competitions[index] as Dictionary).get("current", false)):
			_index = index
			break
	_build_chips(competitions)
	render()
	_scroll.scroll_vertical = 0
	_defer_scroll()


func open() -> void:
	_open = true
	visible = true
	move_to_front()
	_scroll.scroll_vertical = 0
	_defer_scroll()


func close() -> void:
	_open = false


func hide_card() -> void:
	visible = false


func card() -> Control:
	return _card


func is_open() -> bool:
	return _open


func current_id() -> String:
	var competitions: Array = _as_array(_model.get("competitions", []))
	if _index < 0 or _index >= competitions.size():
		return ""
	return str((competitions[_index] as Dictionary).get("id", ""))


func current_section() -> Dictionary:
	return _as_dict(_as_dict(_model.get("sections", {})).get(current_id(), {}))


func switch_competition(delta: int) -> void:
	var competitions: Array = _as_array(_model.get("competitions", []))
	if competitions.size() < 2 or delta == 0:
		return
	_index = posmod(_index + delta, competitions.size())
	render()
	_scroll.scroll_vertical = 0
	_defer_scroll()


func select_competition(competition_id: String) -> void:
	var competitions: Array = _as_array(_model.get("competitions", []))
	if competition_id.is_empty() or competitions.is_empty():
		return
	for idx in range(competitions.size()):
		var comp: Dictionary = _as_dict(competitions[idx])
		if str(comp.get("id", "")) == competition_id \
				or str(comp.get("base_id", "")) == competition_id:
			_index = idx
			render()
			_scroll.scroll_vertical = 0
			_defer_scroll()
			return


func scroll_step(direction: int) -> void:
	if (not _open and not _embedded) or direction == 0:
		return
	_scroll.scroll_vertical = maxi(0, _scroll.scroll_vertical
		+ int(signf(direction)) * int(_row_h))


func _header_height() -> float:
	if not _embedded:
		return HEADER_H
	return EMBEDDED_CHIP_H if _chips.size() > 1 else 8.0


func layout_overlay(card_rect: Rect2) -> void:
	if _card == null:
		return
	_card_rect = card_rect
	_card.position = card_rect.position
	_card.size = card_rect.size
	_card.pivot_offset = _card.size * 0.5
	var width := card_rect.size.x
	_logo.position = Vector2(PAD, 18.0)
	_logo.size = LOGO
	_monogram.position = Vector2(PAD, 18.0)
	_monogram.size = LOGO
	var text_x := PAD + LOGO.x + 20.0
	var text_w := maxf(120.0, width - text_x - 260.0 - PAD)
	_eyebrow.position = Vector2(text_x, 26.0)
	_eyebrow.size = Vector2(text_w, 18.0)
	_title.position = Vector2(text_x, 44.0)
	_title.size = Vector2(text_w, 38.0)
	_meta.position = Vector2(width - PAD - 250.0, 26.0)
	_meta.size = Vector2(250.0, 20.0)
	_layout_chips()
	_divider.position = Vector2(PAD, HEADER_H - 8.0)
	_divider.size = Vector2(width - PAD * 2.0, 2.0)
	_layout_scroll(str(current_section().get("view", "")) == "bracket")
	if not _body.get_children().is_empty() and not _model.is_empty():
		render()


func render() -> void:
	for child in _body.get_children():
		child.queue_free()
	for child in _bracket_head.get_children():
		child.queue_free()
	for child in _pinned.get_children():
		child.queue_free()
	_pin_cards.clear()
	_layout_scroll(str(current_section().get("view", "")) == "bracket")
	_lines = null
	_bracket_lines.clear()
	_own_y = -1.0
	_own_table_y = -1.0
	_own_table_h = 0.0
	_own_current = false
	_chips_style()
	_update_header()
	var section := current_section()
	if section.is_empty():
		var width := _body_width()
		var y := _render_empty(section, width)
		_body.custom_minimum_size = Vector2(width, y)
		return
	match str(section.get("view", "")):
		"table":
			_render_table(section)
		"tables":
			_render_tables(section)
		"groups":
			_render_groups(section)
		"bracket":
			_render_bracket(section)
		"match":
			_render_match(section)
		_:
			var width := _body_width()
			var y := _render_empty(section, width)
			_body.custom_minimum_size = Vector2(width, y)


func _apply_locale() -> void:
	if not _model.is_empty():
		render()


# --- header ----------------------------------------------------------------

func _update_header() -> void:
	if _embedded:
		for node in [_logo, _monogram, _eyebrow, _title, _meta, _divider]:
			if node != null:
				node.visible = false
		return
	var section := current_section()
	if section.is_empty():
		return
	_title.text = str(section.get("label", ""))
	_eyebrow.text = str(section.get("eyebrow", ""))
	_meta.text = str(section.get("meta", ""))
	var texture := _logo_texture(section)
	_logo.texture = texture
	_logo.visible = texture != null
	_monogram.visible = texture == null
	_monogram.text = str(section.get("base_id", section.get("id", ""))).to_upper()


func _build_chips(competitions: Array) -> void:
	for chip in _chips:
		(chip["panel"] as Control).queue_free()
	_chips.clear()
	for idx in range(competitions.size()):
		var competition: Dictionary = competitions[idx]
		var panel := Panel.new()
		panel.mouse_filter = Control.MOUSE_FILTER_STOP if _embedded else Control.MOUSE_FILTER_IGNORE
		if _embedded:
			var target_idx := idx
			panel.gui_input.connect(func(ev: InputEvent) -> void:
				if ev is InputEventMouseButton:
					var mb := ev as InputEventMouseButton
					if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
						_index = target_idx
						render()
						_scroll.scroll_vertical = 0
						_defer_scroll())
		var label := _label(13, UiTheme.inter(600), UiTokens.INK_2)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		label.text = UiText.upper(str(competition.get("label", "")))
		panel.add_child(label)
		_card.add_child(panel)
		_chips.append({"panel": panel, "label": label})
	if _card_rect.size != Vector2.ZERO:
		_layout_chips()


func _layout_chips() -> void:
	var show_chips := (not _embedded) or _chips.size() > 1
	var x := 12.0 if _embedded else PAD
	var y := 4.0 if _embedded else 106.0
	for chip in _chips:
		var label: Label = chip["label"]
		var panel: Panel = chip["panel"]
		panel.visible = show_chips
		var chip_w := label.get_combined_minimum_size().x + 24.0
		panel.position = Vector2(x, y)
		panel.size = Vector2(chip_w, CHIP_H)
		label.position = Vector2.ZERO
		label.size = Vector2(chip_w, CHIP_H)
		x += chip_w + CHIP_GAP


func _chips_style() -> void:
	for index in range(_chips.size()):
		var chip: Dictionary = _chips[index]
		var active := index == _index
		var panel: Panel = chip["panel"]
		var box := StyleBoxFlat.new()
		box.bg_color = UiTokens.FOCUS_FILL if active else UiTokens.CHIP_FILL
		panel.add_theme_stylebox_override(&"panel", box)
		(chip["label"] as Label).add_theme_color_override(&"font_color",
			UiTokens.FOCUS_MARK if active else UiTokens.INK_2)


# --- table -----------------------------------------------------------------

func _render_table(section: Dictionary) -> void:
	var width := _body_width()
	var height := _render_table_block(section, section, Vector2.ZERO, width, false)
	_body.custom_minimum_size = Vector2(width, height)


func _render_tables(section: Dictionary) -> void:
	var width := _body_width()
	var tables: Array = _as_array(section.get("tables", []))
	if tables.is_empty():
		var empty_y := _render_empty(section, width)
		_body.custom_minimum_size = Vector2(width, empty_y)
		return
	var single := tables.size() == 1
	var columns := 2 if split_columns and not single else 1
	var col_w := width if columns == 1 else floorf((width - SPLIT_GAP) / 2.0)
	var y := 0.0
	var x := 0.0
	var row_h := 0.0
	for index in range(tables.size()):
		var table: Dictionary = _as_dict(tables[index])
		var height := _render_table_block(section, table, Vector2(x, y), col_w,
			not single)
		row_h = maxf(row_h, height)
		if columns == 2 and index % 2 == 0 and index + 1 < tables.size():
			x += col_w + SPLIT_GAP
		else:
			y += row_h + SPLIT_GAP
			x = 0.0
			row_h = 0.0
	if row_h > 0.0:
		y += row_h + SPLIT_GAP
	y = _render_note(section, y, width)
	_body.custom_minimum_size = Vector2(width, y + 4.0)
	_row_h = TABLE_ROW_H


func _render_table_block(section: Dictionary, table: Dictionary,
		offset: Vector2, width: float, with_header: bool) -> float:
	_zone_competition = str(section.get("id", ""))
	var panel := Control.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.position = offset
	panel.size = Vector2(width, 0.0)
	_body.add_child(panel)
	var y := 0.0
	if with_header:
		_render_stage_head(panel, table, y, width)
		y += STAGE_HEAD_H
	var columns := _table_columns(width)
	var rows: Array = _as_array(table.get("rows", []))
	var markers := _markers_by_after(_as_array(table.get("markers", [])))
	var zones := _zone_rows(markers, rows.size())
	var head := _make_row(columns, true)
	_fill_row(head, {}, true)
	_place_row(head, y, TABLE_HEAD_H, width)
	panel.add_child(head["root"])
	y += TABLE_HEAD_H
	y += _render_legend(_as_array(table.get("markers", [])), y, width, panel)
	var own := str(_model.get("club_id", ""))
	var stage_current := bool(table.get("current", false))
	var own_here := false
	for index in range(rows.size()):
		var row: Dictionary = rows[index]
		var item := _make_row(columns, false)
		_fill_row(item, row, false)
		item["own"] = bool(row.get("own", false)) \
			or str(row.get("club_id", "")) == own
		var zone: Dictionary = zones[index] if zones[index] is Dictionary else {}
		_place_row(item, y, TABLE_ROW_H, width, _zone_tint(zone))
		panel.add_child(item["root"])
		if item["own"] and (_own_y < 0.0
				or (stage_current and not _own_current)):
			_own_y = offset.y + y
			_own_current = stage_current
			own_here = true
		y += TABLE_ROW_H
	y = _render_note(table, y, width, panel)
	if own_here:
		_own_table_y = offset.y
		_own_table_h = y
	panel.size = Vector2(width, y)
	return y


func _render_stage_head(parent: Control, table: Dictionary, y: float,
		width: float) -> void:
	var label := _label(13, UiTheme.inter(700), UiTokens.INK)
	label.text = UiText.upper(str(table.get("label", "")))
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.position = Vector2(4.0, y + 3.0)
	label.size = Vector2(maxf(80.0, width - 280.0), 20.0)
	parent.add_child(label)
	var meta := _label(10, UiTheme.inter(600), UiTokens.INK_2)
	meta.text = UiText.upper(str(table.get("meta", "")))
	meta.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	meta.position = Vector2(width - 204.0, y + 5.0)
	meta.size = Vector2(200.0, 16.0)
	parent.add_child(meta)


func _table_columns(width: float) -> Array:
	return TABLE_COLUMNS_NARROW if width < 900.0 else TABLE_COLUMNS


func _make_row(columns: Array, head: bool) -> Dictionary:
	var root := Control.new()
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var bg := Panel.new()
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var rail := ColorRect.new()
	rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(bg)
	root.add_child(rail)
	var cells := {}
	for value in columns:
		var column: Dictionary = value
		if str(column.get("key", "")) == "crest":
			var crest := TextureRect.new()
			crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
			crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			crest.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
			root.add_child(crest)
			cells["crest"] = crest
			continue
		var label := _label(14 if head else 15,
			UiTheme.inter(600) if head else UiTheme.inter(500), UiTokens.INK_2)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT \
			if str(column.get("align", "")) == "right" else HORIZONTAL_ALIGNMENT_LEFT
		if str(column.get("key", "")) == "club_name":
			label.clip_text = true
			label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		root.add_child(label)
		cells[str(column.get("key", ""))] = label
	return {"root": root, "bg": bg, "rail": rail, "cells": cells,
		"own": false, "head": head, "columns": columns}


func _fill_row(row: Dictionary, item: Dictionary, head: bool) -> void:
	var cells: Dictionary = row["cells"]
	for value in _as_array(row["columns"]):
		var column: Dictionary = value
		var key := str(column.get("key", ""))
		if key == "crest":
			var crest: TextureRect = cells["crest"]
			crest.texture = null if head else UiAssets.club_crest_from_ref(
				item.get("club_id"), str(item.get("club_logo", "")))
			crest.visible = crest.texture != null
			continue
		var label: Label = cells[key]
		if head:
			var lkey := str(column.get("label_key", ""))
			label.text = UiText.t(lkey) if not lkey.is_empty() else str(column.get("label", ""))
		else:
			label.text = str(item.get(key, ""))


func _place_row(row: Dictionary, y: float, height: float, width: float,
		tint := Color(0.0, 0.0, 0.0, 0.0)) -> void:
	var root: Control = row["root"]
	root.position = Vector2(0.0, y)
	root.size = Vector2(width, height)
	var bg: Panel = row["bg"]
	bg.position = Vector2.ZERO
	bg.size = root.size
	var own := bool(row.get("own", false)) and not bool(row.get("head", false))
	var box := StyleBoxFlat.new()
	if tint.a > 0.0:
		box.bg_color = tint
	elif own:
		box.bg_color = UiTokens.TABLE_ROW_OWN
	else:
		box.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	box.border_width_bottom = 1
	box.border_color = UiTokens.TABLE_DIVIDER
	bg.add_theme_stylebox_override(&"panel", box)
	var rail: ColorRect = row["rail"]
	rail.position = Vector2.ZERO
	rail.size = Vector2(2.0, root.size.y)
	rail.color = UiTokens.RAIL
	rail.visible = own
	var columns: Array = _as_array(row["columns"])
	var fixed := 0.0
	for value in columns:
		fixed += float((value as Dictionary).get("width", 0.0))
	var x := 6.0
	for value in columns:
		var column: Dictionary = value
		var key := str(column.get("key", ""))
		var cell_w := float(column.get("width", 0.0))
		if cell_w <= 0.0:
			cell_w = maxf(120.0, root.size.x - fixed - 12.0)
		if key == "crest":
			var crest: TextureRect = row["cells"]["crest"]
			crest.position = Vector2(x, (root.size.y - 18.0) * 0.5)
			crest.size = Vector2(18.0, 18.0)
		else:
			var label: Label = row["cells"][key]
			label.position = Vector2(x, 0.0)
			label.size = Vector2(cell_w, root.size.y)
		x += cell_w


func _markers_by_after(values: Array) -> Dictionary:
	var result := {}
	for value in values:
		if not (value is Dictionary):
			continue
		var marker: Dictionary = value
		var after := _int(marker.get("after", 0), 0)
		if result.has(after):
			var current: Dictionary = result[after]
			current["label"] = "%s / %s" % [str(current.get("label", "")),
				str(marker.get("label", ""))]
			result[after] = current
		else:
			result[after] = marker.duplicate(true)
	return result


func _zone_rows(markers: Dictionary, count: int) -> Array:
	# The markers are "after N" boundaries. Top markers end at N; bottom ones
	# start at N, so a row belongs to the zone between the boundaries around it.
	var rows: Array = []
	rows.resize(count)
	rows.fill(null)
	var top: Array = []
	var bottom: Array = []
	for value in markers.values():
		var after := _int(value.get("after", 0), 0)
		if after <= 0 or after >= count:
			continue
		var m_tone := str(value.get("tone", ""))
		var m_code := str(value.get("code", ""))
		if m_tone == "down" or m_code.begins_with("relegation") \
				or str(value.get("label", "")).to_upper().contains("RELEGATION"):
			bottom.append(value)
		else:
			top.append(value)
	top.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return _int(a.get("after", 0), 0) < _int(b.get("after", 0), 0))
	bottom.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return _int(a.get("after", 0), 0) < _int(b.get("after", 0), 0))
	var start := 0
	for value in top:
		var after := mini(_int(value.get("after", 0), 0), count)
		for index in range(start, after):
			rows[index] = value
		start = after
	for slot in range(bottom.size()):
		var from := mini(_int(bottom[slot].get("after", 0), 0), count)
		var to := count
		if slot + 1 < bottom.size():
			to = mini(_int(bottom[slot + 1].get("after", 0), 0), count)
		for index in range(from, to):
			rows[index] = bottom[slot]
	return rows


func _zone_color(marker: Dictionary) -> Color:
	var code := str(marker.get("code", ""))
	var tone := str(marker.get("tone", ""))
	if code == "CL":
		return ZONE_UCL
	if code == "EL":
		return ZONE_UEL
	if code == "UCOL":
		return ZONE_UECL
	if code == "r16" or code == "playoff":
		if _zone_competition == "EL":
			return ZONE_UEL
		if _zone_competition == "UCOL":
			return ZONE_UECL
		return ZONE_UCL
	if code.begins_with("promotion") or tone == "up":
		return ZONE_UP
	if code.begins_with("relegation") or tone == "down":
		return ZONE_DOWN
	var label := str(marker.get("label", "")).to_upper()
	if label.begins_with("UCL"):
		return ZONE_UCL
	if label.begins_with("UEL"):
		return ZONE_UEL
	if label.begins_with("UECL"):
		return ZONE_UECL
	if label.begins_with("ROUND OF 16") or label.begins_with("PLAY-OFF"):
		if _zone_competition == "EL":
			return ZONE_UEL
		if _zone_competition == "UCOL":
			return ZONE_UECL
		return ZONE_UCL
	if label.begins_with("PROMOTION"):
		return ZONE_UP
	if label.begins_with("RELEGATION"):
		return ZONE_DOWN
	if label.begins_with("ADVANCE"):
		return UiTokens.RAIL
	return UiTokens.INK_2


func _zone_tint(marker: Dictionary) -> Color:
	if marker.is_empty():
		return Color(0.0, 0.0, 0.0, 0.0)
	var tone := str(marker.get("tone", ""))
	var code := str(marker.get("code", ""))
	var label := str(marker.get("label", "")).to_upper()
	var alpha := 0.16
	if tone.ends_with("_qual") or tone.ends_with("_playoff") \
			or code == "playoff" or code.ends_with("_playoff") \
			or label.contains("PLAY-OFF"):
		alpha = 0.11
	return Color(_zone_color(marker), alpha)


func _render_legend(values: Array, y: float, width: float,
		parent: Control = null) -> float:
	var target: Control = parent if parent != null else _body
	var seen := {}
	var items: Array = []
	for value in values:
		if not (value is Dictionary):
			continue
		var marker: Dictionary = value
		var key := "%s|%s" % [str(marker.get("tone", "")),
			str(marker.get("label", ""))]
		if seen.has(key):
			continue
		seen[key] = true
		items.append(marker)
	if items.is_empty():
		return 0.0
	var x := 4.0
	var line_y := y + 4.0
	for value in items:
		var marker: Dictionary = value
		var label := _label(11, UiTheme.inter(600), UiTokens.INK_2)
		label.text = UiText.upper(str(marker.get("label", "")))
		var item_w := 14.0 + label.get_combined_minimum_size().x + 18.0
		if x + item_w > width and x > 4.0:
			x = 4.0
			line_y += 20.0
		var chip := ColorRect.new()
		chip.color = _zone_color(marker)
		chip.position = Vector2(x, line_y + 5.0)
		chip.size = Vector2(10.0, 10.0)
		chip.mouse_filter = Control.MOUSE_FILTER_IGNORE
		target.add_child(chip)
		label.position = Vector2(x + 14.0, line_y)
		label.size = Vector2(label.get_combined_minimum_size().x + 4.0, 18.0)
		target.add_child(label)
		x += item_w
	return line_y - y + 22.0


# --- groups ----------------------------------------------------------------

func _render_groups(section: Dictionary) -> void:
	var width := _body_width()
	var groups: Array = _as_array(section.get("groups", []))
	if groups.is_empty():
		var empty_y := _render_empty(section, width)
		_body.custom_minimum_size = Vector2(width, empty_y)
		return
	var max_rows := 0
	for value in groups:
		var group: Dictionary = value
		max_rows = maxi(max_rows, _as_array(group.get("rows", [])).size())
	var group_h := GROUP_TITLE_H + GROUP_HEAD_H + max_rows * GROUP_ROW_H
	var col_w := (width - GROUP_GAP) * 0.5
	for index in range(groups.size()):
		var column := index % 2
		var row := index / 2
		var x := column * (col_w + GROUP_GAP)
		var y := row * (group_h + GROUP_GAP)
		_group_panel(groups[index], x, y, col_w, group_h)
	var rows_count := int(ceil(float(groups.size()) / 2.0))
	var y := rows_count * group_h + maxi(0, rows_count - 1) * GROUP_GAP
	y = _render_note(section, y + 6.0, width)
	_body.custom_minimum_size = Vector2(width, y + 4.0)
	_row_h = 60.0


func _group_panel(group: Dictionary, x: float, y: float, w: float,
		h: float) -> void:
	var panel := Panel.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.position = Vector2(x, y)
	panel.size = Vector2(w, h)
	var own := bool(group.get("own", false))
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.TABLE_ROW_OWN if own else Color(UiTokens.INK, 0.03)
	box.border_width_bottom = 1
	box.border_color = UiTokens.TABLE_DIVIDER
	panel.add_theme_stylebox_override(&"panel", box)
	_body.add_child(panel)
	if own:
		var rail := ColorRect.new()
		rail.color = UiTokens.RAIL
		rail.position = Vector2.ZERO
		rail.size = Vector2(2.0, h)
		rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
		panel.add_child(rail)
		if _own_y < 0.0:
			_own_y = y
	var title := _label(13, UiTheme.inter(700),
		UiTokens.RAIL if own else UiTokens.INK)
	title.text = str(group.get("name", ""))
	title.position = Vector2(8.0, 2.0)
	title.size = Vector2(w - 16.0, 20.0)
	panel.add_child(title)
	var advance := _int(group.get("advance", 0), 0)
	var next_label := str(group.get("next_label", ""))
	if advance > 0:
		var hint := _label(9, UiTheme.inter(700), ZONE_UP)
		hint.text = UiText.t("career.tournament.group.top_advance", {"count": advance})
		if not next_label.is_empty():
			hint.text = UiText.t("career.tournament.group.top_advance_to", {
				"count": advance,
				"next": UiText.upper(next_label),
			})
		hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		hint.position = Vector2(w - 190.0, 2.0)
		hint.size = Vector2(182.0, 20.0)
		panel.add_child(hint)
	var head := _make_row(GROUP_COLUMNS, true)
	_fill_row(head, {}, true)
	_place_row(head, GROUP_TITLE_H, GROUP_HEAD_H, w)
	panel.add_child(head["root"])
	var rows: Array = _as_array(group.get("rows", []))
	for index in range(rows.size()):
		var row: Dictionary = rows[index]
		var item := _make_row(GROUP_COLUMNS, false)
		_fill_row(item, row, false)
		item["own"] = bool(row.get("own", false))
		var row_y := GROUP_TITLE_H + GROUP_HEAD_H + index * GROUP_ROW_H
		var tint := Color(ZONE_UP, 0.10) if index < advance \
			else Color(0.0, 0.0, 0.0, 0.0)
		_place_row(item, row_y, GROUP_ROW_H, w, tint)
		panel.add_child(item["root"])


# --- bracket ---------------------------------------------------------------

func _render_bracket(section: Dictionary) -> void:
	var width := _body_width()
	var rounds: Array = _as_array(section.get("rounds", []))
	if rounds.is_empty():
		var empty_y := _render_empty(section, width)
		_body.custom_minimum_size = Vector2(width, empty_y)
		return
	var count := rounds.size()
	var col_w := clampf((width - (count - 1) * BRACKET_GAP) / float(count),
		130.0, 280.0)
	var bracket_w := count * col_w + (count - 1) * BRACKET_GAP
	var x0 := maxf(0.0, (width - bracket_w) * 0.5)
	var current := _int(section.get("current", -1), -1)
	# Every tie is a node; the next round's node sits between its two feeders, so
	# the path from a first-round tie to the final is one continuous line. Byes
	# are one-line nodes, which keeps a 128-slot first round scrollable.
	var columns: Array = []
	var cursor := BRACKET_HEAD_H
	for round_index in range(count):
		var round: Dictionary = rounds[round_index]
		var previous: Dictionary = columns[round_index - 1] if round_index > 0 else {}
		var nodes := {}
		var floor_y := BRACKET_HEAD_H
		for value in _as_array(round.get("ties", [])):
			if not (value is Dictionary):
				continue
			var tie: Dictionary = value
			var display := _int(tie.get("display", -1), -1)
			var height := BYE_H if bool(tie.get("bye", false)) else TIE_H
			var y := -1.0
			if round_index == 0:
				y = cursor
				cursor += height + TIE_GAP
			else:
				var centers: Array = []
				for feeder in [display * 2, display * 2 + 1]:
					var node = previous.get(feeder)
					if node is Dictionary:
						centers.append(float(node.get("y", 0.0))
							+ float(node.get("h", TIE_H)) * 0.5)
				if not centers.is_empty():
					var center := 0.0
					for item in centers:
						center += float(item)
					y = center / float(centers.size()) - height * 0.5
				else:
					y = cursor
					cursor += height + TIE_GAP
			y = maxf(y, floor_y)
			nodes[display] = {"y": y, "h": height, "tie": tie}
			floor_y = y + height + TIE_GAP
		columns.append(nodes)
	var content_h := maxf(BRACKET_HEAD_H + TIE_H, cursor)
	_lines = Control.new()
	_lines.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_lines.position = Vector2.ZERO
	_lines.size = Vector2(width, content_h)
	_lines.draw.connect(_draw_lines.bind(_lines))
	_body.add_child(_lines)
	_bracket_lines.clear()
	for round_index in range(count):
		var round: Dictionary = rounds[round_index]
		var x := x0 + round_index * (col_w + BRACKET_GAP)
		var nodes: Dictionary = columns[round_index]
		var header := _label(11, UiTheme.inter(700), UiTokens.INK_2)
		header.text = UiText.upper(str(round.get("label", "")))
		header.position = Vector2(x, 0.0)
		header.size = Vector2(col_w, 20.0)
		if round_index == current:
			header.add_theme_color_override(&"font_color", UiTokens.RAIL)
		_bracket_head.add_child(header)
		for display in nodes:
			var node: Dictionary = nodes[display]
			var tie: Dictionary = node["tie"]
			var y := float(node["y"])
			var height := float(node.get("h", TIE_H))
			var bye := bool(tie.get("bye", false))
			var original: Control = _bye_card(tie, x, y, col_w) if bye \
				else _tie_card(tie, x, y, col_w)
			if round_index >= count - PIN_ROUNDS:
				var duplicate: Control = _bye_card(tie, x, 0.0, col_w, _pinned, true) \
					if bye else _tie_card(tie, x, 0.0, col_w, _pinned, true)
				if duplicate != null:
					duplicate.visible = false
					_pin_cards.append({"node": duplicate, "original": original,
						"x": x, "y": y, "h": height, "round": round_index})
			if bool(tie.get("own", false)) and _own_y < 0.0:
				_own_y = y
	for round_index in range(count - 1):
		var x := x0 + round_index * (col_w + BRACKET_GAP)
		var next_x := x0 + (round_index + 1) * (col_w + BRACKET_GAP)
		var targets: Dictionary = columns[round_index + 1]
		for display in columns[round_index]:
			var node: Dictionary = columns[round_index][display]
			var tie: Dictionary = node["tie"]
			var target = targets.get(_int(tie.get("next", -1), -1))
			if not (target is Dictionary):
				continue
			_bracket_lines.append({
				"from": Vector2(x + col_w, float(node["y"])
					+ float(node["h"]) * 0.5),
				"to": Vector2(next_x, float(target["y"]) + TIE_H * 0.5),
				"own": bool(tie.get("own", false)),
			})
	if _lines != null:
		_lines.queue_redraw()
	var note_y := content_h + 6.0
	note_y = _render_note(section, note_y, width)
	_body.custom_minimum_size = Vector2(width, note_y + 4.0)
	_row_h = 220.0
	_update_pinned()


func _bye_card(tie: Dictionary, x: float, y: float, w: float,
		parent: Control = null, _pinned := false) -> Control:
	var club: Dictionary = _as_dict(tie.get("home", {}))
	if club.is_empty():
		return null
	var own := bool(tie.get("own", false))
	var panel := Panel.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.position = Vector2(x, y)
	panel.size = Vector2(w, BYE_H)
	var box := StyleBoxFlat.new()
	box.bg_color = Color("f8edf2") if own else Color("f6f7fa")
	box.set_corner_radius_all(3)
	box.border_color = Color(UiTokens.RAIL, 0.35) if own else Color(UiTokens.INK, 0.12)
	box.set_border_width_all(1)
	panel.add_theme_stylebox_override(&"panel", box)
	var host := _body if parent == null else parent
	host.add_child(panel)
	if own:
		var rail := Panel.new()
		rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
		rail.position = Vector2.ZERO
		rail.size = Vector2(3.0, BYE_H)
		var rst := StyleBoxFlat.new()
		rst.bg_color = UiTokens.RAIL
		rst.corner_radius_top_left = 3
		rst.corner_radius_bottom_left = 3
		rail.add_theme_stylebox_override(&"panel", rst)
		panel.add_child(rail)
	var crest := TextureRect.new()
	crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
	crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	crest.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	crest.texture = null if bool(club.get("placeholder", false)) else UiAssets.club_crest(club)
	crest.visible = crest.texture != null
	crest.position = Vector2(8.0, (BYE_H - 13.0) * 0.5)
	crest.size = Vector2(13.0, 13.0)
	panel.add_child(crest)
	var name := _label(11, UiTheme.inter(600 if own else 500),
		UiTokens.INK if own else UiTokens.INK_2)
	name.text = str(club.get("name", ""))
	name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name.position = Vector2(26.0, 0.0)
	name.size = Vector2(maxf(20.0, w - 68.0), BYE_H)
	panel.add_child(name)
	var tag := _label(9, UiTheme.inter(700), Color(UiTokens.INK_2, 0.7))
	tag.text = UiText.t("career.tournament.bye")
	tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	tag.position = Vector2(w - 40.0, 0.0)
	tag.size = Vector2(34.0, BYE_H)
	panel.add_child(tag)
	return panel


func _tie_card(tie: Dictionary, x: float, y: float, w: float,
		parent: Control = null, _pinned := false) -> Control:
	var panel := Panel.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.position = Vector2(x, y)
	panel.size = Vector2(w, TIE_H)
	var own := bool(tie.get("own", false))
	var box := StyleBoxFlat.new()
	box.bg_color = Color("f8edf2") if own else Color("f6f7fa")
	box.set_corner_radius_all(4)
	box.border_color = Color(UiTokens.RAIL, 0.35) if own else Color(UiTokens.INK, 0.12)
	box.set_border_width_all(1)
	panel.add_theme_stylebox_override(&"panel", box)
	var host := _body if parent == null else parent
	host.add_child(panel)
	if own:
		var rail := Panel.new()
		rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
		rail.position = Vector2.ZERO
		rail.size = Vector2(3.0, TIE_H)
		var rst := StyleBoxFlat.new()
		rst.bg_color = UiTokens.RAIL
		rst.corner_radius_top_left = 4
		rst.corner_radius_bottom_left = 4
		rail.add_theme_stylebox_override(&"panel", rst)
		panel.add_child(rail)

	var mid := ColorRect.new()
	mid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mid.color = Color(UiTokens.INK, 0.08)
	mid.position = Vector2(8.0, TIE_H * 0.5)
	mid.size = Vector2(maxf(0.0, w - 16.0), 1.0)
	panel.add_child(mid)

	var score_str := str(tie.get("score", ""))
	var parts := _score_parts(score_str)
	var has_score := not score_str.is_empty()
	var home: Dictionary = _as_dict(tie.get("home", {}))
	var away: Dictionary = _as_dict(tie.get("away", {}))
	var winner := str(tie.get("winner", ""))
	var leg_info := _extract_tie_legs(tie, home, away)
	var two_legged := bool(leg_info["two_legged"])
	var played_legs := int(leg_info["played_legs"])
	var pen_decided := bool(leg_info["pen_decided"])
	var tie_decided := has_score and not winner.is_empty() \
		and (not two_legged or played_legs >= 2)

	var agg_w := 34.0 if w >= 200.0 else 28.0
	var leg_w := 20.0 if w >= 220.0 else (16.0 if w >= 180.0 else 13.0)
	if has_score:
		var agg_bg := Panel.new()
		agg_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		agg_bg.position = Vector2(w - agg_w - 1.0, 1.0)
		agg_bg.size = Vector2(agg_w, TIE_H - 2.0)
		var ast := StyleBoxFlat.new()
		ast.bg_color = Color(UiTokens.INK, 0.065)
		ast.corner_radius_top_right = 3
		ast.corner_radius_bottom_right = 3
		agg_bg.add_theme_stylebox_override(&"panel", ast)
		panel.add_child(agg_bg)

	var row_h := TIE_H * 0.5
	var home_legs: Array = leg_info["home_legs"]
	var away_legs: Array = leg_info["away_legs"]
	_tie_side(panel, home, 0.0, row_h, w, parts[0],
		str(home.get("id", "")) == winner, tie_decided, has_score,
		two_legged, home_legs, agg_w, leg_w, pen_decided)
	_tie_side(panel, away, row_h, row_h, w, parts[1],
		str(away.get("id", "")) == winner, tie_decided, has_score,
		two_legged, away_legs, agg_w, leg_w, pen_decided)
	return panel


func _tie_side(panel: Panel, club: Dictionary, y: float, row_h: float, w: float,
		score: String, winner: bool, tie_decided: bool, has_score: bool,
		two_legged: bool, leg_scores: Array, agg_w: float, leg_w: float,
		pen_decided: bool) -> void:
	if club.is_empty():
		return
	var dimmed := tie_decided and not winner
	var crest := TextureRect.new()
	crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
	crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	crest.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	crest.texture = null if bool(club.get("placeholder", false)) else UiAssets.club_crest(club)
	crest.visible = crest.texture != null
	crest.position = Vector2(10.0, y + (row_h - 16.0) * 0.5)
	crest.size = Vector2(16.0, 16.0)
	if dimmed:
		crest.modulate = Color(1.0, 1.0, 1.0, 0.65)
	panel.add_child(crest)

	var right_reserve := 12.0
	if has_score:
		right_reserve = (agg_w + leg_w * 2.0 + 14.0) if two_legged else (agg_w + 10.0)
	var name_px := 12 if w >= 175.0 else 11
	var name := _label(name_px,
		UiTheme.inter(500) if dimmed else UiTheme.inter(700),
		UiTokens.INK_2 if dimmed else UiTokens.INK)
	name.text = str(club.get("name", ""))
	name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name.position = Vector2(32.0, y)
	name.size = Vector2(maxf(24.0, w - 32.0 - right_reserve), row_h)
	panel.add_child(name)

	if not has_score:
		return

	if two_legged and leg_scores.size() >= 2:
		var leg_px := 11 if w >= 180.0 else 10
		var x_l2 := w - agg_w - leg_w - 4.0
		var x_l1 := x_l2 - leg_w - 2.0
		var l1 := _label(leg_px, UiTheme.inter(500), Color(UiTokens.INK_2, 0.78))
		l1.text = str(leg_scores[0])
		l1.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l1.position = Vector2(x_l1, y)
		l1.size = Vector2(leg_w, row_h)
		panel.add_child(l1)
		var l2 := _label(leg_px, UiTheme.inter(500), Color(UiTokens.INK_2, 0.78))
		l2.text = str(leg_scores[1])
		l2.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l2.position = Vector2(x_l2, y)
		l2.size = Vector2(leg_w, row_h)
		panel.add_child(l2)

	var agg := _label(14,
		UiTheme.barlow(600) if dimmed else UiTheme.barlow(800),
		UiTokens.INK_2 if dimmed else UiTokens.INK)
	agg.text = score
	agg.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	agg.position = Vector2(w - agg_w - 1.0, y)
	agg.size = Vector2(agg_w, row_h)
	panel.add_child(agg)

	if pen_decided and tie_decided and winner:
		var pchip := _label(9, UiTheme.barlow(800), UiTokens.RAIL)
		pchip.text = UiText.t("career.tournament.pen_chip")
		pchip.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		pchip.position = Vector2(w - agg_w - 1.0, y + 1.0)
		pchip.size = Vector2(agg_w - 3.0, 12.0)
		panel.add_child(pchip)


func _score_parts(score: String) -> Array:
	var main := score.split(" (")[0]
	var parts := main.split("–")
	if parts.size() != 2:
		parts = main.split("-")
	if parts.size() == 2:
		return [str(parts[0]).strip_edges(), str(parts[1]).strip_edges()]
	return [main.strip_edges(), ""]


func _extract_tie_legs(tie: Dictionary, home: Dictionary, away: Dictionary) -> Dictionary:
	var raw_legs: Array = _as_array(tie.get("legs", []))
	var sorted_legs: Array = raw_legs.duplicate()
	sorted_legs.sort_custom(func(a, b) -> bool:
		return _int(_as_dict(a).get("leg", 0), 0) < _int(_as_dict(b).get("leg", 0), 0))
	var home_id := str(home.get("id", ""))
	var away_id := str(away.get("id", ""))
	var home_legs: Array[String] = []
	var away_legs: Array[String] = []
	var played_legs := 0
	var pen_decided := str(tie.get("score", "")).to_lower().find("p)") >= 0 \
		or str(tie.get("score", "")).to_lower().find("p.)") >= 0
	for value in sorted_legs:
		var leg: Dictionary = _as_dict(value)
		var lscore := str(leg.get("score", ""))
		var lscore_low := lscore.to_lower()
		if lscore_low.find("p)") >= 0 or lscore_low.find("p.)") >= 0:
			pen_decided = true
		if lscore.is_empty():
			home_legs.append("–")
			away_legs.append("–")
			continue
		played_legs += 1
		var lp := _score_parts(lscore)
		var lh_id := str(_as_dict(leg.get("home", {})).get("id", ""))
		var la_id := str(_as_dict(leg.get("away", {})).get("id", ""))
		var flipped := false
		if not home_id.is_empty() and not lh_id.is_empty():
			flipped = (lh_id != home_id and (lh_id == away_id or la_id == home_id))
		if flipped:
			home_legs.append(str(lp[1]))
			away_legs.append(str(lp[0]))
		else:
			home_legs.append(str(lp[0]))
			away_legs.append(str(lp[1]))
	return {
		"two_legged": sorted_legs.size() >= 2,
		"played_legs": played_legs,
		"home_legs": home_legs,
		"away_legs": away_legs,
		"pen_decided": pen_decided,
	}


func _legs_line(tie: Dictionary) -> String:
	var legs: Array = _as_array(tie.get("legs", []))
	if legs.size() < 2:
		return ""
	var parts: Array = []
	for value in legs:
		var score := str((value as Dictionary).get("score", ""))
		if not score.is_empty():
			parts.append(score)
	return " / ".join(parts)


func _draw_lines(canvas: Control = null) -> void:
	if _lines == null or (canvas != null and canvas != _lines):
		return
	var color := Color(UiTokens.INK, 0.22)
	for value in _bracket_lines:
		var line: Dictionary = value
		var from: Vector2 = line.get("from", Vector2.ZERO)
		var to: Vector2 = line.get("to", Vector2.ZERO)
		var width := 2.5 if bool(line.get("own", false)) else 1.5
		var stroke := UiTokens.RAIL if bool(line.get("own", false)) else color
		var mid := Vector2((from.x + to.x) * 0.5, from.y)
		_lines.draw_line(from, mid, stroke, width)
		_lines.draw_line(mid, Vector2(mid.x, to.y), stroke, width)
		_lines.draw_line(Vector2(mid.x, to.y), to, stroke, width)


# --- match -----------------------------------------------------------------

func _render_match(section: Dictionary) -> void:
	var width := _body_width()
	var tie: Dictionary = _as_dict(section.get("match", {}))
	var card_w := minf(MATCH_W, width)
	var x := (width - card_w) * 0.5
	var panel := Panel.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.position = Vector2(x, 20.0)
	panel.size = Vector2(card_w, MATCH_H)
	var box := StyleBoxFlat.new()
	box.bg_color = Color(UiTokens.INK, 0.035)
	box.border_width_bottom = 1
	box.border_color = UiTokens.TABLE_DIVIDER
	panel.add_theme_stylebox_override(&"panel", box)
	_body.add_child(panel)
	var home: Dictionary = _as_dict(tie.get("home", {}))
	var away: Dictionary = _as_dict(tie.get("away", {}))
	var own := str(_model.get("club_id", ""))
	var home_own := str(home.get("id", "")) == own
	var away_own := str(away.get("id", "")) == own
	_match_club(panel, home, 24.0, 46.0, 250.0, home_own)
	_match_club(panel, away, card_w - 274.0, 46.0, 250.0, away_own)
	var parts := _score_parts(str(tie.get("score", "")))
	var score := _label(40, UiTheme.inter(700), UiTokens.INK)
	score.text = "%s – %s" % [parts[0], parts[1]] \
		if not str(tie.get("score", "")).is_empty() else "—"
	score.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	score.position = Vector2(card_w * 0.5 - 80.0, 66.0)
	score.size = Vector2(160.0, 48.0)
	panel.add_child(score)
	var meta := _label(14, UiTheme.inter(600), UiTokens.INK_2)
	meta.text = str(section.get("meta", ""))
	meta.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	meta.position = Vector2(0.0, 16.0)
	meta.size = Vector2(card_w, 20.0)
	panel.add_child(meta)
	var legs := _legs_line(tie)
	if not legs.is_empty():
		var line := _label(12, UiTheme.inter(500), UiTokens.INK_2)
		line.text = legs
		line.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		line.position = Vector2(0.0, 150.0)
		line.size = Vector2(card_w, 18.0)
		panel.add_child(line)
	var date := _label(12, UiTheme.inter(500), UiTokens.INK_2)
	date.text = str(tie.get("date", ""))
	date.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	date.position = Vector2(0.0, 172.0)
	date.size = Vector2(card_w, 18.0)
	panel.add_child(date)
	var y := 20.0 + MATCH_H + 8.0
	y = _render_note(section, y, width)
	_body.custom_minimum_size = Vector2(width, y + 4.0)
	_own_y = 20.0 if home_own or away_own else -1.0
	_row_h = 60.0


func _match_club(panel: Panel, club: Dictionary, x: float, y: float, w: float,
		own: bool) -> void:
	if club.is_empty():
		return
	if own:
		var plate := Panel.new()
		plate.mouse_filter = Control.MOUSE_FILTER_IGNORE
		plate.position = Vector2(x - 8.0, y - 8.0)
		plate.size = Vector2(w + 16.0, 116.0)
		var box := StyleBoxFlat.new()
		box.bg_color = UiTokens.TABLE_ROW_OWN
		plate.add_theme_stylebox_override(&"panel", box)
		panel.add_child(plate)
	var crest := TextureRect.new()
	crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
	crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	crest.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	crest.texture = null if bool(club.get("placeholder", false)) else UiAssets.club_crest(club)
	crest.visible = crest.texture != null
	crest.position = Vector2(x + (w - 56.0) * 0.5, y)
	crest.size = Vector2(56.0, 56.0)
	panel.add_child(crest)
	var name := _label(20, UiTheme.inter(700),
		UiTokens.INK if own else UiTokens.INK)
	name.text = str(club.get("name", ""))
	name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name.position = Vector2(x, y + 62.0)
	name.size = Vector2(w, 26.0)
	panel.add_child(name)


# --- shared ----------------------------------------------------------------

func _render_empty(section: Dictionary, width: float) -> float:
	var label := _label(16, UiTheme.inter(500), UiTokens.INK_2)
	label.text = UiText.t("career.tournament.empty")
	label.position = Vector2(4.0, 0.0)
	label.size = Vector2(width - 8.0, 24.0)
	_body.add_child(label)
	return _render_note(section, 30.0, width)


func _render_note(section: Dictionary, y: float, width: float,
		parent: Control = null) -> float:
	var target: Control = parent if parent != null else _body
	var note := str(section.get("note", ""))
	if note.is_empty():
		return y
	var label := _label(13, UiTheme.inter(500), UiTokens.INK_2)
	label.text = note
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.position = Vector2(4.0, y)
	label.size = Vector2(width - 8.0, NOTE_H)
	label.custom_minimum_size = Vector2(width - 8.0, 0.0)
	target.add_child(label)
	return y + NOTE_H


func _layout_scroll(bracket: bool) -> void:
	# The bracket's round headers stay outside the scroll, so a deep tie never
	# lands on a screen without column names.
	var top := _header_height()
	var pad_x := 12.0 if _embedded else PAD
	var height := 0.0 if not bracket else 22.0
	_bracket_head.visible = bracket
	_bracket_head.position = Vector2(pad_x, top)
	_bracket_head.size = Vector2(maxf(40.0, _card_rect.size.x - pad_x * 2.0 - 16.0),
		height)
	_scroll.position = Vector2(pad_x, top + height)
	_scroll.size = Vector2(maxf(40.0, _card_rect.size.x - pad_x * 2.0),
		maxf(40.0, _card_rect.size.y - _scroll.position.y - (8.0 if _embedded else 16.0)))
	_pinned.visible = bracket
	_pinned.position = _scroll.position
	_pinned.size = _scroll.size


func _on_scroll_changed(_value: float) -> void:
	_update_pinned()


func _update_pinned() -> void:
	# The last four rounds stick: a tie pins as soon as it touches the stack above
	# it, not when it reaches the very top, so the next one never slides under the
	# pinned card and peeks out between them.
	if _pinned == null:
		return
	var top := float(_scroll.scroll_vertical)
	var by_round := {}
	for value in _pin_cards:
		var card: Dictionary = value
		var round_index := _int(card.get("round", -1), -1)
		var list: Array = by_round.get(round_index, [])
		list.append(card)
		by_round[round_index] = list
	for round_index in by_round:
		var cards: Array = by_round[round_index]
		cards.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return float(a.get("y", 0.0)) < float(b.get("y", 0.0)))
		var stack_y := 2.0
		for value in cards:
			var card: Dictionary = value
			var node: Control = card.get("node")
			if node == null:
				continue
			var stuck := float(card.get("y", 0.0)) < top + stack_y
			node.visible = stuck
			var original: Control = card.get("original")
			if original != null:
				original.visible = not stuck
			if not stuck:
				continue
			node.position = Vector2(float(card.get("x", 0.0)), stack_y)
			stack_y += TIE_H + PIN_GAP


func _defer_scroll() -> void:
	await get_tree().process_frame
	_scroll_to_own()


func _scroll_to_own() -> void:
	if _own_y < 0.0 or _scroll == null or not is_inside_tree():
		return
	var view := _scroll.size.y
	if view <= 0.0:
		return
	# A whole table is more useful than a single row: open with the club's
	# current table at the top when it fits, otherwise bring the row into view.
	if _own_table_y >= 0.0 and _own_table_h > 0.0 \
			and _own_table_h <= view - 8.0:
		_scroll.scroll_vertical = maxi(0, int(_own_table_y - 8.0))
		return
	if _own_y + _row_h <= view:
		_scroll.scroll_vertical = 0
		return
	_scroll.scroll_vertical = maxi(0, int(_own_y - view * 0.35))


func _body_width() -> float:
	return maxf(240.0, _scroll.size.x - 16.0)


func _logo_texture(section: Dictionary) -> Texture2D:
	if str(section.get("logo_type", "")) == "league":
		return UiAssets.usable_texture(UiAssets.league_logo(
			_as_dict(section.get("league", {}))))
	return UiAssets.usable_texture(
		UiAssets.tournament_logo(str(section.get("id", ""))))


func _club_logo(path: String) -> Texture2D:
	return UiAssets.club_crest_from_ref(null, path)


func _label(size: int, font: Font, color: Color) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_override(&"font", font)
	label.add_theme_font_size_override(&"font_size", size)
	label.add_theme_color_override(&"font_color", color)
	return label


func _int(value, fallback: int) -> int:
	if value == null:
		return fallback
	if value is int or value is float or value is bool:
		return int(value)
	if value is String and (value as String).is_valid_int():
		return int(value)
	return fallback


func _as_array(value) -> Array:
	if value is Array:
		return value
	return []


func _as_dict(value) -> Dictionary:
	if value is Dictionary:
		return value
	return {}
