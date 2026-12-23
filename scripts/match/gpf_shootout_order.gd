class_name GpfShootoutOrder
extends Node
# Pre-series penalty order (our extension, ticket 11): the host/P1, both local
# players in 2P, or each network peer for its own half reorder the active squad.
# The C++ Match owns the queue; this node presents it and emits the orders.

signal confirmed(orders: Array)   # [{ "team": int, "ids": Array }, ...]
signal unreadied(team: int)       # a side took its READY back

const PANEL_ONE := Vector2(760.0, 640.0)
const PANEL_TWO := Vector2(1240.0, 640.0)
const READY_HOLD_SEC := 0.65

var layer: CanvasLayer
var scrim: ColorRect
var panel: OrderPanel
var _closing := false
var _emitted := false
var _fit_scale := 1.0
var _ready_at_ms := 0
var _stick_ms := 0
var _tween: Tween


func setup() -> void:
	layer = CanvasLayer.new()
	layer.name = "ShootoutOrder"
	layer.layer = 8
	layer.visible = false
	add_child(layer)

	scrim = ColorRect.new()
	scrim.color = Color(0.015686, 0.035294, 0.078431, 0.0)
	scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	scrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	layer.add_child(scrim)

	panel = OrderPanel.new()
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	layer.add_child(panel)
	panel.unreadied.connect(func(team: int) -> void:
		# Took READY back: the next READY must emit (and re-arm) again.
		_emitted = false
		_ready_at_ms = 0
		unreadied.emit(team))
	_center_panel()
	get_viewport().size_changed.connect(_center_panel)


func is_open() -> bool:
	return layer != null and layer.visible


# lists: [{ team, name, crest, entries, device_kind, device_id, local, ready }]
func open_lists(lists: Array) -> void:
	if lists.is_empty():
		return
	_closing = false
	_emitted = false
	_ready_at_ms = 0
	panel.set_lists(lists)
	var panel_size := PANEL_TWO if lists.size() > 1 else PANEL_ONE
	panel.size = panel_size
	panel.pivot_offset = panel_size * 0.5
	layer.visible = true
	_center_panel()
	scrim.color.a = 0.0
	panel.modulate.a = 0.0
	panel.scale = Vector2(0.97, 0.97) * _fit_scale
	_animate(true)


func close_order() -> void:
	if not is_open():
		return
	_closing = true
	_animate(false)


func close_now() -> void:
	_closing = false
	_ready_at_ms = 0
	if _tween != null and _tween.is_valid():
		_tween.kill()
	if layer != null:
		layer.visible = false


func local_team() -> int:
	return panel.local_team() if panel != null else -1


func set_plate_ready(team: int, ready: bool) -> void:
	if panel != null:
		panel.set_plate_ready(team, ready)


func _apply_locale() -> void:
	if panel != null:
		panel.queue_redraw()


func set_note(text: String) -> void:
	if panel != null:
		panel.note = text
		panel.queue_redraw()
	# An apply/start failure is retryable: READY may emit again on the next key.
	_emitted = false


func handle_key(event: InputEventKey) -> bool:
	if not is_open():
		return false
	if _closing or not event.pressed:
		return true
	if panel.lists.is_empty():
		return true
	var index := _keyboard_list()
	panel.handle_key(index, event)
	panel.use_keyboard(index)
	_after_input()
	return true


# Left stick mirrors the D-pad: the order screen only had button events.
func handle_joy_motion(event: InputEventJoypadMotion) -> bool:
	if not is_open():
		return false
	if _closing:
		return true
	if int(event.axis) != JOY_AXIS_LEFT_Y or absf(event.axis_value) <= 0.5:
		return false
	var now := Time.get_ticks_msec()
	if now - _stick_ms < 220:
		return true
	_stick_ms = now
	var button := InputEventJoypadButton.new()
	button.device = event.device
	button.button_index = JOY_BUTTON_DPAD_DOWN if event.axis_value > 0.0 else JOY_BUTTON_DPAD_UP
	button.pressed = true
	return handle_joy(button)


func handle_joy(event: InputEventJoypadButton) -> bool:
	if not is_open():
		return false
	if _closing or not event.pressed:
		return true
	if panel.lists.is_empty():
		return true
	var index := _joy_list(int(event.device))
	if index < 0:
		return true
	panel.handle_joy(index, event)
	panel.use_gamepad(index, int(event.device))
	_after_input()
	return true


func _emit_if_ready() -> void:
	if _emitted or not panel.all_ready():
		return
	var now := Time.get_ticks_msec()
	if _ready_at_ms == 0:
		# Keep the ready widget on screen for a beat before the series starts.
		_ready_at_ms = now + int(READY_HOLD_SEC * 1000.0)
		return
	if now < _ready_at_ms:
		return
	_emitted = true
	confirmed.emit(panel.orders())


func _after_input() -> void:
	if not panel.all_ready():
		_ready_at_ms = 0
		return
	_emit_if_ready()


func _process(_delta: float) -> void:
	if is_open() and _ready_at_ms > 0 \
			and Time.get_ticks_msec() >= _ready_at_ms:
		_emit_if_ready()


func _keyboard_list() -> int:
	for i in panel.lists.size():
		if String(panel.lists[i].get("device_kind", "keyboard")) == "keyboard":
			return i
	var only := _single_editable()
	return only if only >= 0 else 0


func _joy_list(device: int) -> int:
	for i in panel.lists.size():
		var list: Dictionary = panel.lists[i]
		if String(list.get("device_kind", "")) == "gamepad" \
				and int(list.get("device_id", -1)) == device:
			return i
	# One side still orders: a pad drives it whatever the setup said.
	var only := _single_editable()
	return only if only >= 0 else -1


func _single_editable() -> int:
	var found := -1
	for i in panel.lists.size():
		if bool(panel.lists[i].get("ready", false)):
			continue
		if found >= 0:
			return -1
		found = i
	return found


func _center_panel() -> void:
	if panel == null:
		return
	var view := get_viewport().get_visible_rect().size
	_fit_scale = minf(1.0, minf(view.x / maxf(1.0, panel.size.x),
		view.y / maxf(1.0, panel.size.y)))
	panel.position = ((view - panel.size) * 0.5).round()
	panel.scale = Vector2.ONE * _fit_scale


func _animate(on: bool) -> void:
	if _tween != null and _tween.is_valid():
		_tween.kill()
	_tween = create_tween().set_parallel()
	var duration := 0.15 if on else 0.24
	_tween.tween_property(scrim, "color:a", 0.55 if on else 0.0, duration)
	_tween.tween_property(panel, "modulate:a", 1.0 if on else 0.0, duration)
	_tween.tween_property(panel, "scale",
		Vector2.ONE * _fit_scale if on else Vector2(0.97, 0.97) * _fit_scale,
		duration)
	if not on:
		_tween.chain().tween_callback(func() -> void:
			layer.visible = false
			_closing = false)


class OrderPanel extends Control:
	signal unreadied(team: int)

	const PAD := 24.0
	const ROW_H := 34.0
	const ROW_GAP := 2.0
	const TITLE_SIZE := 28
	const NAME_SIZE := 18
	const RATE_SIZE := 15
	const SMALL := 12

	var lists: Array = []
	var note := ""

	var _title_font: Font = UiTheme.barlow(800)
	var _name_font: Font = UiTheme.barlow(700)
	var _small_font: Font = UiTheme.barlow(600)
	var _plate := StyleBoxFlat.new()
	var _row_style := StyleBoxFlat.new()
	var _held_style := StyleBoxFlat.new()


	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP
		_plate.bg_color = Color(UiTokens.FOCUS_FILL, 0.97)
		_plate.set_corner_radius_all(8)
		_plate.border_width_left = 6
		_plate.border_color = UiTokens.RAIL
		_row_style.set_corner_radius_all(4)
		_row_style.bg_color = Color(UiTokens.FOCUS_INK, 0.08)
		_held_style.set_corner_radius_all(4)
		_held_style.bg_color = Color(UiTokens.FOCUS_INK, 0.04)
		_held_style.border_width_left = 3
		_held_style.border_width_right = 3
		_held_style.border_width_top = 3
		_held_style.border_width_bottom = 3
		_held_style.border_color = UiTokens.FOCUS_MARK


	func set_lists(new_lists: Array) -> void:
		lists = new_lists.duplicate(true)
		for list in lists:
			list["entries"] = (list.get("entries", []) as Array).duplicate(true)
			list["cursor"] = 0
			list["held"] = -1
			list["ready"] = bool(list.get("ready", false))
		note = ""
		queue_redraw()


	func local_team() -> int:
		for list in lists:
			if bool(list.get("local", true)):
				return int(list.get("team", -1))
		return -1


	func set_plate_ready(team: int, ready: bool) -> void:
		for list in lists:
			if bool(list.get("local", true)) or int(list.get("team", -1)) != team:
				continue
			if bool(list.get("ready", false)) == ready:
				return
			list["ready"] = ready
			queue_redraw()
			return


	# The hint follows the device that last drove this side.
	func use_keyboard(index: int) -> void:
		set_device(index, "keyboard", 0)


	func use_gamepad(index: int, device: int) -> void:
		set_device(index, "gamepad", device)


	func set_device(index: int, kind: String, device: int) -> void:
		if index < 0 or index >= lists.size():
			return
		var list: Dictionary = lists[index]
		if bool(list.get("ready", false)):
			return
		if String(list.get("device_kind", "")) == kind \
				and int(list.get("device_id", -1)) == device:
			return
		list["device_kind"] = kind
		list["device_id"] = device
		queue_redraw()


	func orders() -> Array:
		var result: Array = []
		for list in lists:
			# Only the sides this peer configured; a pre-set plate (AI/opponent)
			# must not be sent as if the local player chose it.
			if not bool(list.get("local", true)):
				continue
			var ids: Array = []
			for entry in list.get("entries", []):
				ids.append(int(entry.get("id", -1)))
			result.append({"team": int(list.get("team", 0)), "ids": ids})
		return result


	func all_ready() -> bool:
		if lists.is_empty():
			return false
		for list in lists:
			if not bool(list.get("local", true)):
				continue
			if not bool(list.get("ready", false)):
				return false
		return true


	# B/Esc clears a held player or takes READY back; the screen itself cannot
	# be cancelled (choosing PENALTIES is irreversible).
	func handle_key(index: int, event: InputEventKey) -> void:
		if index < 0 or index >= lists.size():
			return
		match event.keycode:
			KEY_UP, KEY_W:
				move(index, -1)
			KEY_DOWN, KEY_S:
				move(index, 1)
			KEY_ENTER, KEY_KP_ENTER, KEY_A:
				activate(index)
			KEY_ESCAPE, KEY_B:
				clear_state(index)


	func handle_joy(index: int, event: InputEventJoypadButton) -> void:
		if index < 0 or index >= lists.size():
			return
		match event.button_index:
			JOY_BUTTON_DPAD_UP:
				move(index, -1)
			JOY_BUTTON_DPAD_DOWN:
				move(index, 1)
			JOY_BUTTON_A:
				activate(index)
			JOY_BUTTON_B:
				clear_state(index)


	func move(index: int, delta: int) -> void:
		var list: Dictionary = lists[index]
		if bool(list.get("ready", false)):
			return
		var count := (list.get("entries", []) as Array).size()
		list["cursor"] = clampi(int(list.get("cursor", 0)) + delta, 0, count)
		queue_redraw()


	func activate(index: int) -> void:
		var list: Dictionary = lists[index]
		if bool(list.get("ready", false)):
			return
		var entries: Array = list.get("entries", [])
		var cursor := int(list.get("cursor", 0))
		if cursor >= entries.size():
			list["ready"] = true
			list["held"] = -1
			queue_redraw()
			return
		var held := int(list.get("held", -1))
		if held < 0:
			list["held"] = cursor
		elif held == cursor:
			list["held"] = -1
		else:
			var moved = entries[held]
			entries[held] = entries[cursor]
			entries[cursor] = moved
			list["held"] = -1
		queue_redraw()


	func clear_state(index: int) -> void:
		var list: Dictionary = lists[index]
		if bool(list.get("ready", false)):
			list["ready"] = false
			list["held"] = -1
			queue_redraw()
			unreadied.emit(int(list.get("team", -1)))
			return
		if int(list.get("held", -1)) >= 0:
			list["held"] = -1
			queue_redraw()


	func _draw() -> void:
		draw_style_box(_plate, Rect2(Vector2.ZERO, size))
		draw_string(_title_font, Vector2(PAD, 42.0), UiText.t("shootout.title"),
			HORIZONTAL_ALIGNMENT_LEFT, size.x - PAD * 2.0, TITLE_SIZE, UiTokens.FOCUS_INK)
		draw_line(Vector2(PAD, 64.0), Vector2(size.x - PAD, 64.0),
			Color(UiTokens.FOCUS_INK, 0.16), 1.0)

		var gap := 24.0 if lists.size() > 1 else 0.0
		var column_w := (size.x - PAD * 2.0 - gap * (lists.size() - 1)) / lists.size()
		for i in lists.size():
			_draw_list(lists[i], PAD + i * (column_w + gap), column_w)
		if not note.is_empty():
			draw_string(_small_font, Vector2(PAD, size.y - 38.0), note,
				HORIZONTAL_ALIGNMENT_LEFT, size.x - PAD * 2.0, SMALL,
				UiTokens.ERROR_PINK)


	func _draw_list(list: Dictionary, x: float, width: float) -> void:
		var entries: Array = list.get("entries", [])
		# A side this peer does not own is always a plate (READY / WAITING), and
		# a confirmed local side replaces its list with the same plate.
		if not bool(list.get("local", true)) or bool(list.get("ready", false)):
			_draw_ready_widget(list, x, width)
			return
		var crest = list.get("crest")
		if crest is Texture2D:
			var source := (crest as Texture2D).get_size()
			if source.x > 0.0 and source.y > 0.0:
				var scale := minf(24.0 / source.x, 24.0 / source.y)
				var drawn := source * scale
				draw_texture_rect(crest, Rect2(
					Vector2(x + 4.0, 90.0 - drawn.y * 0.5), drawn), false)
		draw_string(_name_font, Vector2(x + 36.0, 100.0),
			UiText.ltr_isolate(String(list.get("name", ""))),
			HORIZONTAL_ALIGNMENT_LEFT, width - 136.0, NAME_SIZE, UiTokens.FOCUS_INK)
		draw_string(_small_font, Vector2(x + 8.0, 120.0), UiText.t("shootout.col.name"),
			HORIZONTAL_ALIGNMENT_LEFT, width - 190.0, SMALL, UiTokens.FOCUS_INK_2)
		draw_string(_small_font, Vector2(x + width - 166.0, 120.0), UiText.t("shootout.col.pen"),
			HORIZONTAL_ALIGNMENT_RIGHT, 44.0, SMALL, UiTokens.FOCUS_INK_2)
		draw_string(_small_font, Vector2(x + width - 112.0, 120.0), UiText.t("shootout.col.calm"),
			HORIZONTAL_ALIGNMENT_RIGHT, 44.0, SMALL, UiTokens.FOCUS_INK_2)
		draw_string(_small_font, Vector2(x + width - 58.0, 120.0), UiText.t("shootout.col.ovr"),
			HORIZONTAL_ALIGNMENT_RIGHT, 40.0, SMALL, UiTokens.FOCUS_INK_2)
		draw_line(Vector2(x, 126.0), Vector2(x + width, 126.0),
			Color(UiTokens.FOCUS_INK, 0.10), 1.0)

		var cursor := int(list.get("cursor", 0))
		var held := int(list.get("held", -1))
		var top := 132.0
		for i in entries.size():
			var row := Rect2(x, top + i * (ROW_H + ROW_GAP), width, ROW_H)
			_draw_row(row, i, entries[i], i == cursor, i == held, list)
		var ready_row := Rect2(x, top + entries.size() * (ROW_H + ROW_GAP) + 16.0,
			width, ROW_H)
		_draw_ready_row(ready_row, cursor == entries.size(), bool(list.get("ready", false)))
		# One hint per column: in 2P the two players may hold different devices.
		draw_string(_small_font, Vector2(x, size.y - 18.0), _hint_for(list),
			HORIZONTAL_ALIGNMENT_LEFT, width, SMALL, UiTokens.LEGEND_INK)


	func _hint_for(list: Dictionary) -> String:
		if String(list.get("device_kind", "keyboard")) == "gamepad":
			return UiText.t("shootout.hint.gamepad")
		return UiText.t("shootout.hint.keyboard")


	func _cancel_hint(list: Dictionary) -> String:
		match String(list.get("device_kind", "keyboard")):
			"gamepad":
				return UiText.t("shootout.cancel_ready.gamepad")
			"keyboard":
				return UiText.t("shootout.cancel_ready.keyboard")
		return ""


	func _draw_ready_widget(list: Dictionary, x: float, width: float) -> void:
		var center := x + width * 0.5
		var ready := bool(list.get("ready", false))
		# Center the crest + READY + cancel hint in the column below the rule.
		var block_h := 168.0
		var top := 88.0 + maxf(0.0, (size.y - 44.0 - 88.0 - block_h) * 0.5)
		var crest = list.get("crest")
		if crest is Texture2D:
			var texture := crest as Texture2D
			var source := texture.get_size()
			if source.x > 0.0 and source.y > 0.0:
				var scale := minf(96.0 / source.x, 96.0 / source.y)
				var drawn := source * scale
				draw_texture_rect(texture, Rect2(
					Vector2(center - drawn.x * 0.5, top + (96.0 - drawn.y) * 0.5), drawn),
					false)
		else:
			draw_rect(Rect2(center - 48.0, top, 96.0, 96.0),
				Color(UiTokens.FOCUS_INK, 0.10), true)
			draw_string(_title_font, Vector2(center - 48.0, top + 60.0),
				String(list.get("name", "")).substr(0, 2).to_upper(),
				HORIZONTAL_ALIGNMENT_CENTER, 96.0, 34, UiTokens.FOCUS_MARK)
		draw_string(_title_font, Vector2(x, top + 140.0),
			UiText.t("shootout.ready") if ready else UiText.t("shootout.waiting"),
			HORIZONTAL_ALIGNMENT_CENTER, width, 44,
			UiTokens.FOCUS_MARK if ready else UiTokens.FOCUS_INK_2)
		if ready:
			var hint := _cancel_hint(list)
			if not hint.is_empty():
				draw_string(_small_font, Vector2(x, top + 168.0), hint,
					HORIZONTAL_ALIGNMENT_CENTER, width, SMALL, UiTokens.FOCUS_INK_2)


	func _draw_row(row: Rect2, index: int, entry: Dictionary, selected: bool,
			held: bool, list: Dictionary) -> void:
		if selected:
			_row_style.bg_color = Color(UiTokens.FOCUS_INK, 0.10)
			draw_style_box(_row_style, row)
			draw_rect(Rect2(row.position.x, row.position.y, 4.0, ROW_H),
				UiTokens.FOCUS_MARK, true)
		if held:
			draw_style_box(_held_style, row)
		var name := String(entry.get("name", ""))
		if bool(entry.get("goalkeeper", false)):
			name += "  (%s)" % UiText.pos("GK")
		draw_string(_small_font, Vector2(row.position.x + 8.0, row.position.y + 22.0),
			str(index + 1), HORIZONTAL_ALIGNMENT_LEFT, 22.0, SMALL,
			UiTokens.FOCUS_MARK if selected else UiTokens.FOCUS_INK_2)
		draw_string(_name_font, Vector2(row.position.x + 32.0, row.position.y + 23.0),
			UiText.ltr_isolate(name), HORIZONTAL_ALIGNMENT_LEFT, row.size.x - 214.0, NAME_SIZE,
			UiTokens.FOCUS_INK)
		_draw_number(row, row.end.x - 166.0, int(entry.get("penalty", 0)), 44.0)
		_draw_number(row, row.end.x - 112.0, int(entry.get("calmness", 0)), 44.0)
		_draw_number(row, row.end.x - 58.0, int(entry.get("rating", 0)), 40.0)


	func _draw_number(row: Rect2, x: float, value: int, width: float) -> void:
		draw_string(_name_font, Vector2(x, row.position.y + 23.0), str(value),
			HORIZONTAL_ALIGNMENT_RIGHT, width, RATE_SIZE, UiTokens.FOCUS_INK)


	func _draw_ready_row(row: Rect2, selected: bool, ready: bool) -> void:
		if ready or selected:
			_row_style.bg_color = Color(UiTokens.FOCUS_MARK, 0.18) if ready \
				else Color(UiTokens.FOCUS_INK, 0.10)
			draw_style_box(_row_style, row)
			draw_rect(Rect2(row.position.x, row.position.y, 4.0, ROW_H),
				UiTokens.FOCUS_MARK, true)
		draw_string(_name_font, Vector2(row.position.x + 8.0, row.position.y + 23.0),
			UiText.t("shootout.ready"), HORIZONTAL_ALIGNMENT_LEFT, row.size.x - 16.0, NAME_SIZE,
			UiTokens.FOCUS_MARK if ready else UiTokens.FOCUS_INK)
