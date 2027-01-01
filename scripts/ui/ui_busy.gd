extends CanvasLayer
# Universal full-screen busy/loading overlay (FIFA-style dimmed scrim + pure
# geometric football symbol, zero text). Registered as the `UiBusy` autoload.
#
# Three built-in vector symbol presets are preserved:
#   Symbol.PITCH  (default, Variant C) — pitch outline with double radar ripple
#   Symbol.CIRCLE (Variant B)          — halfway line + orbiting center circle
#   Symbol.GOAL   (Variant E)          — geometric goalposts with tracing light
#
# Anti-flicker lifecycle:
#   - `begin()` immediately blocks UI input (via `is_busy()` in UiNav + scrim)
#     and starts a `SHOW_DELAY` timer (100 ms). Operations faster than that
#     (cached leagues, instant reads) finish without ever flashing the overlay.
#   - Once revealed, the overlay stays up at least `MIN_VISIBLE` (360 ms) before
#     fading out cleanly, so medium loads never cause a 1-frame blink.
#   - In `--headless` runs, delays and tweens are bypassed so tests stay instant.

enum Symbol { PITCH, CIRCLE, GOAL }

const SHOW_DELAY := 0.10
const FADE_IN := 0.18
const FADE_OUT := 0.28
const MIN_VISIBLE := 0.42
const MAX_FADE_STEP := 0.033
const EMBLEM_SCALE_MIN := 0.94
const SCRIM_COLOR := Color(0.024, 0.043, 0.094, 0.74)

var default_symbol: int = Symbol.PITCH
var default_accent: Color = UiTokens.FOCUS_MARK

var _root: Control
var _scrim: ColorRect
var _emblem: BusyEmblem
var _cancel_label: Label

var _tokens: Dictionary = {} # token_id -> {symbol, accent, cancel}
var _named_tokens: Dictionary = {} # StringName -> token_id
var _next_token: int = 1
var _shown: bool = false
var _closing: bool = false
var _delay_elapsed: float = 0.0
var _shown_at_ms: int = 0
var _hold_remaining: float = 0.0
var _fade_dir: int = 0 # 1 = fading in, -1 = fading out, 0 = steady
var _fade_t: float = 0.0 # linear 0..1 progress of current opacity


class BusyEmblem extends Control:
	var symbol: int = Symbol.PITCH
	var accent: Color = UiTokens.FOCUS_MARK
	var _t: float = 0.0

	func reset_time() -> void:
		_t = 0.0
		queue_redraw()

	func _process(delta: float) -> void:
		_t += delta
		queue_redraw()

	func _draw() -> void:
		match symbol:
			Symbol.CIRCLE:
				_draw_circle_symbol()
			Symbol.GOAL:
				_draw_goal_symbol()
			_:
				_draw_pitch_symbol()

	# Variant C — Pitch outline with continuous double radar ripple from center.
	func _draw_pitch_symbol() -> void:
		var w := 116.0
		var h := 78.0
		var ox := (size.x - w) * 0.5
		var oy := (size.y - h) * 0.5
		var cx := size.x * 0.5
		var cy := size.y * 0.5
		var pitch := Rect2(ox, oy, w, h)

		# Subtle navy pitch backing + crisp white-tinted field markings.
		draw_rect(pitch, Color(0.090, 0.106, 0.247, 0.48), true)
		var line_outer := Color(0.965, 0.973, 0.984, 0.36)
		var line_mid := Color(0.965, 0.973, 0.984, 0.25)
		var line_soft := Color(0.965, 0.973, 0.984, 0.20)
		var line_circle := Color(0.965, 0.973, 0.984, 0.54)

		draw_rect(pitch, line_outer, false, 2.0, false)
		draw_line(Vector2(cx, oy), Vector2(cx, oy + h), line_mid, 1.8, true)

		# Penalty areas.
		var pen_w := 17.0
		var pen_h := 42.0
		var pen_y := cy - pen_h * 0.5
		draw_rect(Rect2(ox, pen_y, pen_w, pen_h), line_mid, false, 1.8, false)
		draw_rect(Rect2(ox + w - pen_w, pen_y, pen_w, pen_h), line_mid, false, 1.8, false)

		# Six-yard boxes.
		var six_w := 6.5
		var six_h := 22.0
		var six_y := cy - six_h * 0.5
		draw_rect(Rect2(ox, six_y, six_w, six_h), line_soft, false, 1.5, false)
		draw_rect(Rect2(ox + w - six_w, six_y, six_w, six_h), line_soft, false, 1.5, false)

		# Two staggered radar ripples expanding from kickoff spot.
		const PERIOD := 1.65
		const BASE_R := 14.5
		for wave in 2:
			var p := fposmod(_t / PERIOD + float(wave) * 0.5, 1.0)
			# Ease-out expansion, fading cleanly to 0 before reaching the edges.
			var ease_p := 1.0 - pow(1.0 - p, 2.2)
			var r := lerpf(BASE_R * 0.42, BASE_R * 1.80, ease_p)
			var alpha := clampf((1.0 - p / 0.88), 0.0, 1.0) * 0.95
			if alpha > 0.01:
				var col := Color(accent.r, accent.g, accent.b, alpha)
				draw_arc(Vector2(cx, cy), r, 0.0, TAU, 48, col, 2.2, true)

		# Static center circle + kickoff dot.
		draw_arc(Vector2(cx, cy), BASE_R - 1.0, 0.0, TAU, 48, line_circle, 1.8, true)
		draw_circle(Vector2(cx, cy), 3.8, accent)

	# Variant B — Minimal halfway line, orbiting center circle arc & pulsing spot.
	func _draw_circle_symbol() -> void:
		var cx := size.x * 0.5
		var cy := size.y * 0.5
		var r := 28.0
		var line_col := Color(0.965, 0.973, 0.984, 0.25)
		draw_line(Vector2(cx, cy - 44.0), Vector2(cx, cy + 44.0), line_col, 2.0, true)
		draw_arc(Vector2(cx, cy), r, 0.0, TAU, 56, Color(0.965, 0.973, 0.984, 0.28), 2.0, true)

		const PERIOD := 1.25
		var p := fposmod(_t / PERIOD, 1.0)
		# Smooth ease-in-out angular sweep.
		var eased := p * p * (3.0 - 2.0 * p)
		var start_a := eased * TAU - PI * 0.5
		var arc_len := TAU * 0.29
		draw_arc(Vector2(cx, cy), r, start_a, start_a + arc_len, 32, accent, 3.2, true)

		var beat := 0.5 - 0.5 * cos(_t * TAU / PERIOD)
		var spot_r := lerpf(3.4, 5.2, beat)
		var spot_col := Color(accent.r, accent.g, accent.b, lerpf(0.60, 1.0, beat))
		draw_circle(Vector2(cx, cy), spot_r, spot_col)

	# Variant E — Geometric goal frame with subtle net and tracing accent beam.
	func _draw_goal_symbol() -> void:
		var w := 96.0
		var h := 54.0
		var ox := (size.x - w) * 0.5
		var oy := (size.y - h) * 0.5

		# Subtle shimmering net grid.
		var net_a := lerpf(0.13, 0.34, 0.5 - 0.5 * cos(_t * TAU / 1.35))
		var net_col := Color(0.965, 0.973, 0.984, net_a)
		for i in range(1, 6):
			var gx := ox + w * float(i) / 6.0
			draw_line(Vector2(gx, oy), Vector2(gx, oy + h), net_col, 1.2, true)
		for j in range(1, 3):
			var gy := oy + h * float(j) / 3.0
			draw_line(Vector2(ox, gy), Vector2(ox + w, gy), net_col, 1.2, true)

		# Goal line + base posts/crossbar.
		draw_line(Vector2(ox - 8.0, oy + h), Vector2(ox + w + 8.0, oy + h),
			Color(0.965, 0.973, 0.984, 0.22), 1.8, true)
		var pts := PackedVector2Array([
			Vector2(ox, oy + h),
			Vector2(ox, oy),
			Vector2(ox + w, oy),
			Vector2(ox + w, oy + h),
		])
		draw_polyline(pts, Color(0.965, 0.973, 0.984, 0.38), 3.0, true)

		# Tracing accent beam along left post -> crossbar -> right post.
		var total_len := h + w + h
		var beam_len := 62.0
		var head := fposmod(_t / 1.35, 1.0) * (total_len + beam_len)
		var seg_start := maxf(0.0, head - beam_len)
		var seg_end := minf(total_len, head)
		if seg_end > seg_start:
			_draw_polyline_slice(pts, seg_start, seg_end, accent, 3.6)

	func _draw_polyline_slice(pts: PackedVector2Array, d0: float, d1: float,
			col: Color, width: float) -> void:
		var acc := 0.0
		var out := PackedVector2Array()
		for i in range(pts.size() - 1):
			var a := pts[i]
			var b := pts[i + 1]
			var seg := a.distance_to(b)
			if seg <= 0.001:
				continue
			var s0 := maxf(d0, acc)
			var s1 := minf(d1, acc + seg)
			if s1 > s0:
				var p0 := a.lerp(b, (s0 - acc) / seg)
				var p1 := a.lerp(b, (s1 - acc) / seg)
				if out.is_empty() or out[out.size() - 1].distance_to(p0) > 0.01:
					out.append(p0)
				out.append(p1)
			acc += seg
		if out.size() >= 2:
			draw_polyline(out, col, width, true)


func _ready() -> void:
	layer = 12
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build()
	var nav := get_node_or_null("/root/UiNav")
	if nav != null and nav.has_signal("device_changed"):
		nav.connect("device_changed", _on_device_changed)
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed"):
		ui_locale.locale_changed.connect(_on_locale_changed)
	visible = false


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)
	# Join any background WorkerThreadPool job and close the GDExtension SQLite
	# handles held by global/session catalogs before engine/extension teardown runs.
	if CareerSession.catalog != null:
		CareerSession.catalog.close()
	TeamCatalog.close_shared()
	set_process(false)
	set_process_input(false)


func _build() -> void:
	_root = Control.new()
	_root.name = "BusyRoot"
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_STOP
	_root.modulate.a = 0.0
	add_child(_root)

	_scrim = ColorRect.new()
	_scrim.name = "Scrim"
	_scrim.color = SCRIM_COLOR
	_scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	_root.add_child(_scrim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(center)

	_emblem = BusyEmblem.new()
	_emblem.name = "Emblem"
	_emblem.custom_minimum_size = Vector2(140.0, 110.0)
	_emblem.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_emblem.symbol = default_symbol
	_emblem.accent = default_accent
	_emblem.set_process(false)
	center.add_child(_emblem)

	_cancel_label = Label.new()
	_cancel_label.name = "CancelHint"
	_cancel_label.anchor_left = 0.0
	_cancel_label.anchor_right = 1.0
	_cancel_label.anchor_top = 1.0
	_cancel_label.anchor_bottom = 1.0
	_cancel_label.offset_top = -56.0
	_cancel_label.offset_bottom = -28.0
	_cancel_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_cancel_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_cancel_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_cancel_label.add_theme_font_override(&"font", UiTheme.inter(600))
	_cancel_label.add_theme_font_size_override(&"font_size", 13)
	_cancel_label.add_theme_color_override(&"font_color", Color(0.965, 0.973, 0.984, 0.62))
	_cancel_label.visible = false
	_root.add_child(_cancel_label)
	_refresh_cancel_text()


func is_busy() -> bool:
	return not _tokens.is_empty()


func is_overlay_visible() -> bool:
	return visible and (_shown or _closing)


func is_opaque() -> bool:
	if _is_headless():
		return true
	return _shown and not _closing and _fade_t >= 1.0


func has_named(key: StringName) -> bool:
	return _named_tokens.has(key) and _tokens.has(int(_named_tokens[key]))


func active_symbol() -> int:
	return _emblem.symbol if _emblem != null else default_symbol


func begin(symbol: int = -1, accent: Color = Color(-1.0, 0.0, 0.0, 0.0),
		immediate := false, instant := false, cancel: Callable = Callable()) -> int:
	var tok := _next_token
	_next_token += 1
	var sym := default_symbol if symbol < 0 else symbol
	var col := default_accent if accent.r < 0.0 else accent
	_tokens[tok] = {"symbol": sym, "accent": col, "cancel": cancel}
	_apply_top_style()
	_closing = false
	_hold_remaining = 0.0

	set_process_input(true)
	if _is_headless():
		return tok

	set_process(true)
	if instant:
		_apply_instant_reveal()
	elif not _shown:
		if immediate:
			_reveal_now()
		else:
			_delay_elapsed = 0.0
	else:
		# Already shown or fading out: smoothly reverse back to full opacity.
		_fade_dir = 1
	return tok


func begin_named(key: StringName, symbol: int = -1,
		accent: Color = Color(-1.0, 0.0, 0.0, 0.0),
		immediate := false, instant := false, cancel: Callable = Callable()) -> void:
	if _named_tokens.has(key):
		var tok := int(_named_tokens[key])
		if _tokens.has(tok):
			var sym := default_symbol if symbol < 0 else symbol
			var col := default_accent if accent.r < 0.0 else accent
			_tokens[tok] = {"symbol": sym, "accent": col, "cancel": cancel}
			_apply_top_style()
			_closing = false
			_hold_remaining = 0.0
			set_process_input(true)
			if not _is_headless():
				set_process(true)
				if instant:
					_apply_instant_reveal()
				elif not _shown and immediate:
					_reveal_now()
				elif _shown:
					_fade_dir = 1
			return
		_named_tokens.erase(key)
	var new_tok := begin(symbol, accent, immediate, instant, cancel)
	_named_tokens[key] = new_tok


func end_named(key: StringName) -> void:
	if not _named_tokens.has(key):
		return
	var tok := int(_named_tokens[key])
	_named_tokens.erase(key)
	end(tok)


func end(token: int = -1) -> void:
	var removed := token
	if removed < 0:
		if not _tokens.is_empty():
			removed = int(_tokens.keys().back())
	if removed >= 0:
		_tokens.erase(removed)
		var keys_to_erase: Array[StringName] = []
		for k in _named_tokens:
			if int(_named_tokens[k]) == removed:
				keys_to_erase.append(k)
		for k in keys_to_erase:
			_named_tokens.erase(k)

	if not _tokens.is_empty():
		_apply_top_style()
		return

	_update_cancel_hint()
	if _is_headless():
		hide_now()
		return

	if not _shown:
		# Finished before SHOW_DELAY — never showed, just stop blocking input.
		hide_now()
		return

	# Already visible: respect MIN_VISIBLE before fading out.
	_closing = true
	var elapsed_sec := float(Time.get_ticks_msec() - _shown_at_ms) / 1000.0
	_hold_remaining = maxf(0.0, MIN_VISIBLE - elapsed_sec)
	if _hold_remaining <= 0.0:
		_start_fade_out()


func hide_now() -> void:
	_tokens.clear()
	_named_tokens.clear()
	_shown = false
	_closing = false
	_delay_elapsed = 0.0
	_hold_remaining = 0.0
	_fade_dir = 0
	_fade_t = 0.0
	if _root != null:
		_root.modulate.a = 0.0
	if _emblem != null:
		_emblem.scale = Vector2.ONE
		_emblem.set_process(false)
	if _cancel_label != null:
		_cancel_label.visible = false
	visible = false
	set_process(false)
	set_process_input(false)


func _process(delta: float) -> void:
	if not _tokens.is_empty() and not _shown:
		_delay_elapsed += delta
		if _delay_elapsed >= SHOW_DELAY:
			_reveal_now()
		return
	if _closing and _hold_remaining > 0.0:
		_hold_remaining -= delta
		if _hold_remaining <= 0.0:
			_hold_remaining = 0.0
			_start_fade_out()
	if _fade_dir != 0:
		# Clamp per-frame fade step so a single busy frame right after UI layout
		# or texture upload can never eat half the fade-out and feel abrupt.
		var step_dt := minf(delta, MAX_FADE_STEP)
		if _fade_dir > 0:
			_fade_t = minf(1.0, _fade_t + step_dt / FADE_IN)
			_apply_fade_visual()
			if _fade_t >= 1.0:
				_fade_dir = 0
		else:
			_fade_t = maxf(0.0, _fade_t - step_dt / FADE_OUT)
			_apply_fade_visual()
			if _fade_t <= 0.0:
				_fade_dir = 0
				if _tokens.is_empty():
					hide_now()


func _input(event: InputEvent) -> void:
	if not is_busy():
		return
	var top_tok: int = int(_tokens.keys().back())
	var top: Dictionary = _tokens[top_tok]
	var cb: Variant = top.get("cancel", Callable())
	if cb is Callable and (cb as Callable).is_valid() and _is_cancel_event(event):
		top["cancel"] = Callable()
		_update_cancel_hint()
		get_viewport().set_input_as_handled()
		(cb as Callable).call()
		return
	# Swallow input while busy so accidental double-Enter / clicks do not act
	# on the screen underneath. Mouse motion still passes so cursor stays alive.
	if event is InputEventKey or event is InputEventJoypadButton \
			or event is InputEventJoypadMotion or event is InputEventMouseButton:
		get_viewport().set_input_as_handled()


func _is_cancel_event(event: InputEvent) -> bool:
	if event is InputEventKey:
		var k := event as InputEventKey
		if not k.pressed or k.echo:
			return false
		return k.keycode == KEY_ESCAPE or k.physical_keycode == KEY_ESCAPE \
			or k.keycode == KEY_BACKSPACE or k.physical_keycode == KEY_BACKSPACE
	if event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		return jb.pressed and jb.button_index == JOY_BUTTON_B
	return false


func _on_device_changed(_gamepad: bool) -> void:
	_refresh_cancel_text()


func _on_locale_changed(_lang_id: String) -> void:
	_refresh_cancel_text()


func _refresh_cancel_text() -> void:
	if _cancel_label == null:
		return
	var nav := get_node_or_null("/root/UiNav")
	var gamepad := nav != null and bool(nav.call("using_gamepad"))
	_cancel_label.text = UiText.t("hints.busy_cancel", {"key": "B" if gamepad else "ESC"})


func _update_cancel_hint() -> void:
	if _cancel_label == null:
		return
	if _tokens.is_empty():
		_cancel_label.visible = false
		return
	var top: Dictionary = _tokens[_tokens.keys().back()]
	var cb: Variant = top.get("cancel", Callable())
	_cancel_label.visible = cb is Callable and (cb as Callable).is_valid()
	if _cancel_label.visible:
		_refresh_cancel_text()


func _apply_top_style() -> void:
	if _emblem == null or _tokens.is_empty():
		_update_cancel_hint()
		return
	var top: Dictionary = _tokens[_tokens.keys().back()]
	_emblem.symbol = int(top.get("symbol", default_symbol))
	_emblem.accent = top.get("accent", default_accent)
	_emblem.queue_redraw()
	_update_cancel_hint()


func _apply_instant_reveal() -> void:
	if not _shown:
		_reveal_now()
		set_process(true)
		set_process_input(true)
	_closing = false
	_hold_remaining = 0.0
	_fade_t = 1.0
	_fade_dir = 0
	_apply_fade_visual()
	visible = true


func _reveal_now() -> void:
	_shown = true
	_closing = false
	_shown_at_ms = Time.get_ticks_msec()
	_emblem.reset_time()
	_emblem.set_process(true)
	_fade_t = 0.0
	_fade_dir = 1
	_apply_fade_visual()
	visible = true


func _start_fade_out() -> void:
	_fade_dir = -1


func _apply_fade_visual() -> void:
	# Smoothstep (cubic ease-in-out) so both fade-in and fade-out start and end
	# softly with no abrupt drop on the first frames of dismissal.
	var eased := _fade_t * _fade_t * (3.0 - 2.0 * _fade_t)
	if _root != null:
		_root.modulate.a = eased
	if _emblem != null:
		_emblem.pivot_offset = _emblem.size * 0.5
		_emblem.scale = Vector2.ONE * lerpf(EMBLEM_SCALE_MIN, 1.0, eased)


static func _is_headless() -> bool:
	return DisplayServer.get_name() == "headless"
