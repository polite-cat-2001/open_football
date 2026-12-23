class_name GpfSetPieceTakerMenu
extends Control
# In-match set-piece taker selector styled on UiTokens (matching SetPieceHints
# and GpfShootoutOrder): right-docked dark navy card with a magenta rail,
# BarlowCondensed typography, position pills, set-piece-relevant stats, a lime
# focus bar and device-aware keycap hints. Only the device that owns the taker
# may open or drive it; GpfHud enforces that before calling here.

signal closed

const MOVE_REPEAT_MS := 220
const OPEN_DURATION := 0.15
const CLOSE_DURATION := 0.12
const RIGHT_MARGIN := 24.0
const VERTICAL_MARGIN := 24.0

var runtime: Node
var candidates: Array = []
var selected := 0
var owner_kind := "keyboard"
var owner_device := 0

var _built := false
var _open := false
var _repeat_dir := 0
var _repeat_ms := 0
var _last_stick_ms := 0
var _panel: TakerPanel
var _tween: Tween
var _fit_scale := 1.0
var _rest_position := Vector2.ZERO


func setup(runtime_node: Node) -> void:
	runtime = runtime_node
	if _built:
		return
	_built = true
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel = TakerPanel.new()
	_panel.name = "TakerPanel"
	_panel.row_hovered.connect(_on_row_hovered)
	_panel.row_activated.connect(_activate)
	add_child(_panel)
	visible = false
	resized.connect(_layout_panel)
	_layout_panel()


func open(entries: Array, kind: String, device: int, current_index: int = -1,
		context: Dictionary = {}) -> bool:
	candidates = entries.duplicate(true)
	if candidates.is_empty():
		return false
	owner_kind = kind
	owner_device = device
	selected = current_index
	if selected < 0 or selected >= candidates.size():
		selected = 0
		for i in candidates.size():
			if bool(candidates[i].get("current", false)):
				selected = i
				break
	_repeat_dir = 0
	_repeat_ms = 0
	_open = true
	if _panel != null:
		_panel.configure(candidates, selected, owner_kind, context)
	visible = true
	_layout_panel()
	_animate(true)
	return true


func close(apply_choice: bool, notify_runtime: bool = true) -> void:
	if not _open:
		return
	var chosen := -1
	if apply_choice and selected >= 0 and selected < candidates.size():
		chosen = int(candidates[selected].get("id", -1))
	_open = false
	_repeat_dir = 0
	_repeat_ms = 0
	if chosen >= 0 and runtime != null:
		runtime.request_set_piece_taker(chosen)
	if notify_runtime and runtime != null:
		runtime.close_set_piece_taker_menu()
	_animate(false)
	closed.emit()


func is_open() -> bool:
	return _open


func accepts_keyboard() -> bool:
	return _open and owner_kind == "keyboard"


func accepts_joy(device: int) -> bool:
	return _open and owner_kind == "gamepad" and int(device) == owner_device


func handle_key(event: InputEventKey) -> bool:
	if not (_open and accepts_keyboard()):
		return false
	if not event.pressed:
		if event.keycode in [KEY_UP, KEY_DOWN, KEY_ENTER, KEY_KP_ENTER, KEY_ESCAPE,
				KEY_W, KEY_A, KEY_S, KEY_D]:
			_repeat_dir = 0
			_repeat_ms = 0
			return true
		return false
	match event.keycode:
		KEY_UP:
			_move(-1)
		KEY_DOWN:
			_move(1)
		KEY_ENTER, KEY_KP_ENTER:
			_activate(selected)
		KEY_ESCAPE:
			close(false)
		KEY_W, KEY_A, KEY_S, KEY_D:
			# A kick button closes the overlay without striking: gameplay input
			# is frozen by the runtime while it is open (original Process()).
			close(false)
		_:
			return false
	return true


func handle_joy(event: InputEventJoypadButton) -> bool:
	if not accepts_joy(int(event.device)):
		return false
	if not event.pressed:
		if int(event.button_index) in [JOY_BUTTON_DPAD_UP, JOY_BUTTON_DPAD_DOWN,
				JOY_BUTTON_A, JOY_BUTTON_B, JOY_BUTTON_X, JOY_BUTTON_Y]:
			_repeat_dir = 0
			_repeat_ms = 0
			return true
		return false
	match int(event.button_index):
		JOY_BUTTON_A:
			_activate(selected)
		JOY_BUTTON_B, JOY_BUTTON_X, JOY_BUTTON_Y:
			close(false)
		JOY_BUTTON_DPAD_UP:
			_move(-1)
		JOY_BUTTON_DPAD_DOWN:
			_move(1)
		_:
			return false
	return true


func handle_joy_motion(event: InputEventJoypadMotion) -> bool:
	if not accepts_joy(int(event.device)):
		return false
	if int(event.axis) != JOY_AXIS_LEFT_Y:
		return true
	var value := float(event.axis_value)
	if absf(value) <= 0.5:
		_repeat_dir = 0
		_repeat_ms = 0
		return true
	var now := Time.get_ticks_msec()
	if now - _last_stick_ms < MOVE_REPEAT_MS:
		return true
	_last_stick_ms = now
	var direction := 1 if value > 0.0 else -1
	_move(direction)
	_repeat_dir = direction
	_repeat_ms = now + MOVE_REPEAT_MS
	return true


func button_texts() -> PackedStringArray:
	var texts := PackedStringArray()
	for entry in candidates:
		texts.append(_caption_for(entry))
	return texts


func selected_index() -> int:
	return selected


func _process(_delta: float) -> void:
	if not _open:
		return
	var direction := _poll_direction()
	var now := Time.get_ticks_msec()
	if direction == 0:
		_repeat_dir = 0
		_repeat_ms = 0
		return
	if _repeat_dir != direction:
		_repeat_dir = direction
		_repeat_ms = now + MOVE_REPEAT_MS
		return
	if now >= _repeat_ms:
		_move(direction)
		_repeat_ms = now + MOVE_REPEAT_MS


func _poll_direction() -> int:
	if owner_kind == "keyboard":
		if Input.is_key_pressed(KEY_UP):
			return -1
		if Input.is_key_pressed(KEY_DOWN):
			return 1
		return 0
	if not Input.is_joy_button_pressed(owner_device, JOY_BUTTON_DPAD_DOWN) \
			and not Input.is_joy_button_pressed(owner_device, JOY_BUTTON_DPAD_UP):
		var axis := Input.get_joy_axis(owner_device, JOY_AXIS_LEFT_Y)
		if absf(axis) > 0.5:
			return 1 if axis > 0.0 else -1
	if Input.is_joy_button_pressed(owner_device, JOY_BUTTON_DPAD_UP):
		return -1
	if Input.is_joy_button_pressed(owner_device, JOY_BUTTON_DPAD_DOWN):
		return 1
	return 0


func _move(delta: int) -> void:
	var count := candidates.size()
	if count == 0:
		return
	selected = wrapi(selected + delta, 0, count)
	if _panel != null:
		_panel.set_selected(selected)


func _on_row_hovered(index: int) -> void:
	if not _open or index < 0 or index >= candidates.size():
		return
	selected = index
	if _panel != null:
		_panel.set_selected(selected)


func _activate(index: int) -> void:
	if index < 0 or index >= candidates.size():
		close(false)
		return
	selected = index
	close(true)


func _apply_locale() -> void:
	if _panel != null:
		_panel._apply_locale()
		_layout_panel()


func _caption_for(entry: Dictionary) -> String:
	var caption := String(entry.get("name", ""))
	if String(entry.get("role", "")) == "goalkeeper":
		caption += " (%s)" % UiText.pos("GK")
	if bool(entry.get("current", false)):
		caption += " *"
	return caption


func _layout_panel() -> void:
	if not _built or _panel == null:
		return
	var view := size
	if view.x <= 1.0 or view.y <= 1.0:
		var viewport := get_viewport()
		view = viewport.get_visible_rect().size if viewport != null else UiTokens.DESIGN_SIZE
	var desired := _panel.desired_size()
	_panel.size = desired
	_panel.pivot_offset = Vector2(desired.x, desired.y * 0.5)
	var max_w := maxf(1.0, view.x - RIGHT_MARGIN * 2.0)
	var max_h := maxf(1.0, view.y - VERTICAL_MARGIN * 2.0)
	_fit_scale = minf(1.0, minf(max_w / maxf(1.0, desired.x), max_h / maxf(1.0, desired.y)))
	var margin_x := RIGHT_MARGIN * _fit_scale
	# Pivot sits on the right edge, vertically centred, so scaling shrinks
	# inward from the right margin without drifting away from the viewport edge.
	_rest_position = Vector2(
		roundf(view.x - margin_x - desired.x),
		roundf((view.y - desired.y) * 0.5)
	)
	_panel.position = _rest_position
	_panel.scale = Vector2.ONE * _fit_scale


func _animate(show_panel: bool) -> void:
	if _tween != null and _tween.is_valid():
		_tween.kill()
	if _panel == null:
		visible = show_panel
		return
	if DisplayServer.get_name() == "headless" or not is_inside_tree():
		_panel.modulate.a = 1.0 if show_panel else 0.0
		_panel.position = _rest_position
		_panel.scale = Vector2.ONE * _fit_scale
		visible = show_panel
		return
	_tween = create_tween().set_parallel().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	if show_panel:
		_panel.modulate.a = 0.0
		_panel.position = _rest_position + Vector2(18.0 * _fit_scale, 0.0)
		_panel.scale = Vector2(0.98, 0.98) * _fit_scale
		_tween.tween_property(_panel, "modulate:a", 1.0, OPEN_DURATION)
		_tween.tween_property(_panel, "position", _rest_position, OPEN_DURATION)
		_tween.tween_property(_panel, "scale", Vector2.ONE * _fit_scale, OPEN_DURATION)
	else:
		_tween.tween_property(_panel, "modulate:a", 0.0, CLOSE_DURATION)
		_tween.tween_property(_panel, "position",
			_rest_position + Vector2(12.0 * _fit_scale, 0.0), CLOSE_DURATION)
		_tween.chain().tween_callback(func() -> void:
			if not _open:
				visible = false)


class TakerPanel extends Control:
	signal row_hovered(index: int)
	signal row_activated(index: int)

	const WIDTH_WITH_STATS := 480.0
	const WIDTH_COMPACT := 364.0
	const PAD_X := 18.0
	const PAD_TOP := 16.0
	const PAD_BOTTOM := 14.0
	const HEADER_H := 52.0
	const COL_HEAD_H := 24.0
	const ROW_H := 34.0
	const ROW_GAP := 3.0
	const LIST_PAD_TOP := 6.0
	const LIST_PAD_BOTTOM := 10.0
	const FOOTER_H := 34.0

	const POS_W := 36.0
	const POS_H := 20.0
	const STAT_COL_W := 42.0
	const STAT_GAP := 8.0
	const RAIL_W := 5.0

	const TITLE_SIZE := 24
	const SUB_SIZE := 13
	const COL_SIZE := 12
	const POS_SIZE := 12
	const NAME_SIZE := 18
	const BADGE_SIZE := 11
	const STAT_SIZE := 16
	const KEY_SIZE := 12
	const HINT_SIZE := 14

	var entries: Array = []
	var selected := 0
	var hovered := -1
	var owner_kind := "keyboard"
	var piece_type := 0
	var title_text := ""
	var team_name := ""
	var crest: Texture2D
	var columns: Array = []
	var has_stats := false
	var has_positions := false
	var best_primary := 0

	var _title_font: Font = UiTheme.barlow(800)
	var _name_font: Font = UiTheme.barlow(700)
	var _small_font: Font = UiTheme.barlow(600)
	var _plate := StyleBoxFlat.new()
	var _focus_row := StyleBoxFlat.new()
	var _hover_row := StyleBoxFlat.new()
	var _zebra_row := StyleBoxFlat.new()
	var _pos_box := StyleBoxFlat.new()
	var _taker_box := StyleBoxFlat.new()


	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP
		_plate.bg_color = Color(UiTokens.FOCUS_FILL, 0.95)
		_plate.set_corner_radius_all(8)
		_plate.border_width_right = int(RAIL_W)
		_plate.border_color = UiTokens.RAIL
		_plate.shadow_color = UiTokens.SHADOW_SELECTED
		_plate.shadow_size = 18
		_plate.shadow_offset = Vector2(0, 6)

		_focus_row.bg_color = Color(UiTokens.FOCUS_INK, 0.14)
		_focus_row.set_corner_radius_all(4)

		_hover_row.bg_color = Color(UiTokens.FOCUS_INK, 0.07)
		_hover_row.set_corner_radius_all(4)

		_zebra_row.bg_color = Color(UiTokens.FOCUS_INK, 0.03)
		_zebra_row.set_corner_radius_all(4)

		_pos_box.set_corner_radius_all(3)

		_taker_box.bg_color = Color(UiTokens.FOCUS_MARK, 0.16)
		_taker_box.border_color = Color(UiTokens.FOCUS_MARK, 0.58)
		_taker_box.set_border_width_all(1)
		_taker_box.set_corner_radius_all(3)


	func configure(new_entries: Array, new_selected: int, new_owner_kind: String,
			context: Dictionary) -> void:
		entries = new_entries
		selected = new_selected
		hovered = -1
		owner_kind = new_owner_kind
		piece_type = int(context.get("piece_type", 0))
		title_text = _title_for_piece(piece_type)
		team_name = String(context.get("team_name", "")).strip_edges().to_upper()
		var raw_crest = context.get("crest")
		crest = raw_crest as Texture2D if raw_crest is Texture2D else null
		columns = _columns_for_piece(piece_type)
		has_stats = false
		has_positions = false
		best_primary = 0
		var primary_key := String(columns[0]["key"]) if not columns.is_empty() else ""
		for entry in entries:
			if not String(entry.get("pos", "")).is_empty():
				has_positions = true
			var stats: Dictionary = entry.get("stats", {})
			var ovr := int(entry.get("ovr", 0))
			if not stats.is_empty() or ovr > 0:
				has_stats = true
				var value := _stat_value(entry, primary_key)
				if value > best_primary:
					best_primary = value
		queue_redraw()


	func _apply_locale() -> void:
		title_text = _title_for_piece(piece_type)
		columns = _columns_for_piece(piece_type)
		queue_redraw()


	func set_selected(index: int) -> void:
		if selected == index:
			return
		selected = index
		queue_redraw()


	func desired_size() -> Vector2:
		var count := entries.size()
		var rows_h := count * ROW_H + maxi(0, count - 1) * ROW_GAP
		var width := WIDTH_WITH_STATS if has_stats else WIDTH_COMPACT
		var height := PAD_TOP + HEADER_H + COL_HEAD_H + LIST_PAD_TOP + rows_h \
			+ LIST_PAD_BOTTOM + FOOTER_H + PAD_BOTTOM
		return Vector2(width, height)


	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			var idx := _row_at((event as InputEventMouseMotion).position)
			if idx != hovered:
				hovered = idx
				if idx >= 0:
					row_hovered.emit(idx)
				queue_redraw()
		elif event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				var idx := _row_at(mb.position)
				if idx >= 0:
					row_activated.emit(idx)
					accept_event()


	func _notification(what: int) -> void:
		if what == NOTIFICATION_MOUSE_EXIT and hovered >= 0:
			hovered = -1
			queue_redraw()


	func _list_top() -> float:
		return PAD_TOP + HEADER_H + COL_HEAD_H + LIST_PAD_TOP


	func _row_at(point: Vector2) -> int:
		var top := _list_top()
		var right_edge := size.x - PAD_X - RAIL_W
		if point.x < PAD_X or point.x > right_edge or point.y < top:
			return -1
		var step := ROW_H + ROW_GAP
		var idx := int(floorf((point.y - top) / step))
		if idx < 0 or idx >= entries.size():
			return -1
		var local_y := point.y - (top + idx * step)
		return idx if local_y <= ROW_H else -1


	func _draw() -> void:
		draw_style_box(_plate, Rect2(Vector2.ZERO, size))
		var left := PAD_X
		var right := size.x - PAD_X - RAIL_W
		var content_w := right - left

		# Header: crest + title + team name
		var header_top := PAD_TOP
		var text_x := left
		if crest != null:
			var src := crest.get_size()
			if src.x > 0.0 and src.y > 0.0:
				var s := minf(30.0 / src.x, 30.0 / src.y)
				var drawn := src * s
				draw_texture_rect(crest, Rect2(
					Vector2(left, header_top + (HEADER_H - 8.0 - drawn.y) * 0.5), drawn), false)
				text_x = left + 38.0
		var title_y := header_top + (22.0 if not team_name.is_empty() else 30.0)
		draw_string(_title_font, Vector2(text_x, title_y), title_text,
			HORIZONTAL_ALIGNMENT_LEFT, right - text_x, TITLE_SIZE, UiTokens.FOCUS_INK)
		if not team_name.is_empty():
			draw_string(_small_font, Vector2(text_x, title_y + 17.0), UiText.ltr_isolate(team_name),
				HORIZONTAL_ALIGNMENT_LEFT, right - text_x, SUB_SIZE, UiTokens.FOCUS_INK_2)

		var div1_y := PAD_TOP + HEADER_H
		draw_line(Vector2(left, div1_y), Vector2(right, div1_y),
			Color(UiTokens.FOCUS_INK, 0.14), 1.0)

		# Column headers
		var col_y := div1_y + 17.0
		draw_string(_small_font, Vector2(left + 10.0, col_y), UiText.t("match.taker.col.player"),
			HORIZONTAL_ALIGNMENT_LEFT, content_w * 0.5, COL_SIZE, UiTokens.FOCUS_INK_2)
		var stats_block_w := 0.0
		if has_stats and not columns.is_empty():
			stats_block_w = columns.size() * STAT_COL_W + maxi(0, columns.size() - 1) * STAT_GAP
			var stats_start := right - stats_block_w - 6.0
			for c in columns.size():
				var col_x := stats_start + c * (STAT_COL_W + STAT_GAP)
				var label := String(columns[c]["label"])
				var col_color := UiTokens.FOCUS_MARK if c == 0 else UiTokens.FOCUS_INK_2
				draw_string(_small_font, Vector2(col_x, col_y), label,
					HORIZONTAL_ALIGNMENT_RIGHT, STAT_COL_W, COL_SIZE, col_color)

		var div2_y := div1_y + COL_HEAD_H
		draw_line(Vector2(left, div2_y), Vector2(right, div2_y),
			Color(UiTokens.FOCUS_INK, 0.08), 1.0)

		# Candidate rows
		var top := _list_top()
		for i in entries.size():
			var row := Rect2(left, top + i * (ROW_H + ROW_GAP), content_w, ROW_H)
			_draw_row(row, i, entries[i], i == selected, i == hovered, stats_block_w)

		# Footer with device-aware keycap chips
		var footer_top := size.y - PAD_BOTTOM - FOOTER_H
		draw_line(Vector2(left, footer_top), Vector2(right, footer_top),
			Color(UiTokens.FOCUS_INK, 0.14), 1.0)
		_draw_footer(left, footer_top + 8.0)


	func _draw_row(row: Rect2, index: int, entry: Dictionary, is_selected: bool,
			is_hovered: bool, stats_block_w: float) -> void:
		if is_selected:
			draw_style_box(_focus_row, row)
			draw_rect(Rect2(row.position.x, row.position.y, 4.0, row.size.y),
				UiTokens.FOCUS_MARK, true)
		elif is_hovered:
			draw_style_box(_hover_row, row)
		elif index % 2 == 1:
			draw_style_box(_zebra_row, row)

		var cursor_x := row.position.x + 10.0
		var pos_code := String(entry.get("pos", "")).to_upper()
		if pos_code.is_empty() and String(entry.get("role", "")) == "goalkeeper":
			pos_code = "GK"
		if has_positions or pos_code == "GK":
			if not pos_code.is_empty():
				var group := _pos_group(pos_code)
				_pos_box.bg_color = UiTokens.position_color(group)
				var pos_rect := Rect2(cursor_x, row.position.y + (ROW_H - POS_H) * 0.5,
					POS_W, POS_H)
				draw_style_box(_pos_box, pos_rect)
				draw_string(_title_font, Vector2(pos_rect.position.x, pos_rect.position.y + 15.0),
					UiText.pos(pos_code), HORIZONTAL_ALIGNMENT_CENTER, POS_W, POS_SIZE, UiTokens.FOCUS_INK)
			cursor_x += POS_W + 10.0

		var right_limit := row.end.x - 8.0
		if has_stats and stats_block_w > 0.0:
			right_limit -= stats_block_w + 12.0

		var is_current := bool(entry.get("current", false))
		var badge_text := UiText.t("match.taker.badge") if is_current else ""
		var badge_w := maxf(44.0, _title_font.get_string_size(
			badge_text, HORIZONTAL_ALIGNMENT_LEFT, -1, BADGE_SIZE).x + 12.0) if is_current else 0.0
		var badge_gap := 8.0 if is_current else 0.0
		var name_max_w := maxf(40.0, right_limit - cursor_x - badge_w - badge_gap)

		var raw_name := String(entry.get("name", ""))
		var drawn_name := _fit_text(_name_font, raw_name, NAME_SIZE, name_max_w)
		var name_color := UiTokens.FOCUS_INK
		draw_string(_name_font, Vector2(cursor_x, row.position.y + 23.0),
			UiText.ltr_isolate(drawn_name), HORIZONTAL_ALIGNMENT_LEFT, name_max_w, NAME_SIZE, name_color)

		if is_current:
			var name_w := minf(name_max_w, _name_font.get_string_size(
				drawn_name, HORIZONTAL_ALIGNMENT_LEFT, -1, NAME_SIZE).x)
			var badge_x := cursor_x + name_w + badge_gap
			var badge_h := 18.0
			var badge_rect := Rect2(badge_x, row.position.y + (ROW_H - badge_h) * 0.5,
				badge_w, badge_h)
			draw_style_box(_taker_box, badge_rect)
			draw_string(_title_font, Vector2(badge_rect.position.x, badge_rect.position.y + 13.0),
				badge_text, HORIZONTAL_ALIGNMENT_CENTER, badge_w, BADGE_SIZE, UiTokens.FOCUS_MARK)

		if has_stats and not columns.is_empty():
			var stats_start := row.end.x - stats_block_w - 6.0
			for c in columns.size():
				var key := String(columns[c]["key"])
				var value := _stat_value(entry, key)
				var col_x := stats_start + c * (STAT_COL_W + STAT_GAP)
				var text := str(value) if value > 0 else "—"
				var color := UiTokens.FOCUS_INK_2
				if c == 0 and value > 0 and value == best_primary:
					color = UiTokens.FOCUS_MARK
				elif c == 0 or key == "ovr":
					color = UiTokens.FOCUS_INK
				draw_string(_name_font, Vector2(col_x, row.position.y + 23.0), text,
					HORIZONTAL_ALIGNMENT_RIGHT, STAT_COL_W, STAT_SIZE, color)


	func _draw_footer(start_x: float, top_y: float) -> void:
		var hints: Array = [
			{"key": "D-pad" if owner_kind == "gamepad" else "↑↓", "label": UiText.t("hints.move")},
			{"key": "A" if owner_kind == "gamepad" else "Enter", "label": UiText.t("hints.select")},
			{"key": "B" if owner_kind == "gamepad" else "Esc", "label": UiText.t("match.taker.hint_close")},
		]
		var x := start_x
		var chip_h := 20.0
		for item in hints:
			var key := String(item["key"])
			var label := String(item["label"])
			var key_w := maxf(24.0, _title_font.get_string_size(
				key, HORIZONTAL_ALIGNMENT_LEFT, -1, KEY_SIZE).x + 12.0)
			var chip_rect := Rect2(x, top_y + 2.0, key_w, chip_h)
			draw_rect(chip_rect, UiTokens.KBD_FILL, true)
			draw_rect(chip_rect, UiTokens.KBD_BORDER, false, 1.0)
			draw_string(_title_font, Vector2(chip_rect.position.x, top_y + 16.0), key,
				HORIZONTAL_ALIGNMENT_CENTER, key_w, KEY_SIZE, UiTokens.FOCUS_INK)
			x += key_w + 6.0
			var label_w := _small_font.get_string_size(
				label, HORIZONTAL_ALIGNMENT_LEFT, -1, HINT_SIZE).x
			draw_string(_small_font, Vector2(x, top_y + 17.0), label,
				HORIZONTAL_ALIGNMENT_LEFT, label_w + 4.0, HINT_SIZE, UiTokens.LEGEND_INK)
			x += label_w + 18.0


	func _fit_text(font: Font, text: String, font_size: int, max_width: float) -> String:
		if font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x <= max_width:
			return text
		var trimmed := text
		while trimmed.length() > 1:
			trimmed = trimmed.substr(0, trimmed.length() - 1)
			var candidate := trimmed.strip_edges() + "…"
			if font.get_string_size(candidate, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x <= max_width:
				return candidate
		return text.substr(0, 1)


	func _title_for_piece(piece: int) -> String:
		match piece:
			2:
				return UiText.t("match.taker.goal_kick")
			3:
				return UiText.t("match.taker.free_kick")
			4:
				return UiText.t("match.taker.corner")
			6:
				return UiText.t("match.taker.penalty")
		return UiText.t("match.taker.generic")


	func _columns_for_piece(piece: int) -> Array:
		match piece:
			2:
				return [
					{"key": "technical_highpass", "label": UiText.t("match.taker.col.long")},
					{"key": "physical_shotpower", "label": UiText.t("match.taker.col.pwr")},
					{"key": "ovr", "label": UiText.t("match.taker.col.ovr")},
				]
			3:
				return [
					{"key": "technical_shot", "label": UiText.t("match.taker.col.shot")},
					{"key": "physical_shotpower", "label": UiText.t("match.taker.col.pwr")},
					{"key": "ovr", "label": UiText.t("match.taker.col.ovr")},
				]
			4:
				return [
					{"key": "technical_highpass", "label": UiText.t("match.taker.col.cross")},
					{"key": "technical_shortpass", "label": UiText.t("match.taker.col.pass")},
					{"key": "ovr", "label": UiText.t("match.taker.col.ovr")},
				]
			6:
				return [
					{"key": "technical_shot", "label": UiText.t("match.taker.col.shot")},
					{"key": "mental_calmness", "label": UiText.t("match.taker.col.calm")},
					{"key": "ovr", "label": UiText.t("match.taker.col.ovr")},
				]
		return [
			{"key": "technical_shot", "label": UiText.t("match.taker.col.shot")},
			{"key": "technical_highpass", "label": UiText.t("match.taker.col.pass")},
			{"key": "ovr", "label": UiText.t("match.taker.col.ovr")},
		]


	func _stat_value(entry: Dictionary, key: String) -> int:
		if key == "ovr":
			return int(entry.get("ovr", 0))
		var stats: Dictionary = entry.get("stats", {})
		if not stats.has(key):
			return 0
		var raw := float(stats.get(key, 0.0))
		return int(round(raw * 100.0)) if raw <= 1.0 else int(round(raw))


	func _pos_group(code: String) -> String:
		match code:
			"GK":
				return "GK"
			"SW", "CB", "LB", "RB", "LWB", "RWB", "DEF":
				return "DEF"
			"DM", "CDM", "CM", "LM", "RM", "AM", "CAM", "MID":
				return "MID"
			"LW", "RW", "SS", "CF", "ST", "FWD":
				return "FWD"
		return ""
