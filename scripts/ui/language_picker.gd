class_name LanguagePickerView
extends Control
# Reusable waving-flag language picker used in two modes:
#   FIRST_RUN        — standalone scene after boot.tscn (Esc/B ignored)
#   SETTINGS_OVERLAY — mounted on CanvasLayer(layer=9) via open_overlay()
#
# Input routing follows the host-routed contract (spec §6.4): no UiNav modal
# stack and no standalone _input(), so MainMenu, SettingsScreen, PauseScreen,
# and LanguageFirstRun forward nav/confirm/cancel/key/joy explicitly.

enum Mode { FIRST_RUN, SETTINGS_OVERLAY }

signal language_confirmed(lang_id: String)
signal cancelled

const FLAG_SHADER := preload("res://shaders/ui_waving_flag.gdshader")
const HINTS_SCENE := preload("res://scenes/ui/ui_hints_bar.tscn")
const PICKER_SCENE_PATH := "res://scenes/ui/language_picker.tscn"

const OVERLAY_LAYER := 9
const SCRIM_COLOR := Color(0.015686, 0.035294, 0.078431, 0.72)

const FLAG_CANVAS_W := 540.0
const FLAG_CANVAS_H := 360.0
const FLAG_PAD := 48.0
const FLAG_BOX_W := FLAG_CANVAS_W + FLAG_PAD * 2.0 # 636
const FLAG_BOX_H := FLAG_CANVAS_H + FLAG_PAD * 2.0 # 456
const ARROW_GAP := 56.0
const ARROW_W := 84.0
const ARROW_H := 120.0
const ARROW_PULSE_PX := 8.0
const ARROW_PULSE_TIME := 0.12
const FLAG_SLIDE_PX := 42.0
const FLAG_SLIDE_TIME := 0.18

var _mode: int = Mode.FIRST_RUN
var _index: int = 0
var _built := false
var _closing := false

var _center_root: Control
var _flag_holder: Control
var _flag_rect: TextureRect
var _flag_material: ShaderMaterial
var _left_btn: Button
var _right_btn: Button
var _name_label: Label
var _counter_label: Label
var _hints: UiHintsBar

var _flag_tween: Tween
var _arrow_tween: Tween
var _overlay_tween: Tween
var _overlay_layer: CanvasLayer = null
var _overlay_scrim: ColorRect = null
var _overlay_design: Control = null
var _overlay_viewport: Viewport = null

var _left_base_x := 0.0
var _right_base_x := 0.0


func _ready() -> void:
	_ensure_built()
	_connect_device_signal()
	_refresh_view(0, false)


func _exit_tree() -> void:
	_disconnect_device_signal()
	_disconnect_viewport_signal()


func configure(mode: int, initial_lang_id: String) -> void:
	_mode = mode
	_index = LocaleRegistry.index_of(initial_lang_id)
	_ensure_built()
	_refresh_view(0, false)


func selected_lang_id() -> String:
	return str(LocaleRegistry.entry_at(_index)["id"])


func selected_index() -> int:
	return _index


func get_flag_material() -> ShaderMaterial:
	_ensure_built()
	return _flag_material


func get_endonym_text() -> String:
	_ensure_built()
	return _name_label.text


func get_counter_text() -> String:
	_ensure_built()
	return _counter_label.text


func get_hints_bar() -> UiHintsBar:
	_ensure_built()
	return _hints


func step(delta: int, play_sfx := false) -> void:
	if _closing or delta == 0:
		return
	var dir := 1 if delta > 0 else -1
	_index = posmod(_index + delta, LocaleRegistry.count())
	if play_sfx:
		_play_sfx("play_nav")
	_refresh_view(dir, true)


# Host-routed input API (§6.4) -------------------------------------------

func handle_nav(direction: Vector2i) -> bool:
	if _closing:
		return true
	if direction.x < 0:
		step(-1, false)
		return true
	if direction.x > 0:
		step(1, false)
		return true
	return false


func handle_confirm() -> void:
	if _closing:
		return
	language_confirmed.emit(selected_lang_id())


func handle_cancel() -> void:
	if _closing or _mode == Mode.FIRST_RUN:
		return
	cancelled.emit()


func handle_key(event: InputEventKey) -> bool:
	if _closing or not event.pressed:
		return false
	match event.keycode:
		KEY_LEFT:
			step(-1, true)
			return true
		KEY_RIGHT:
			step(1, true)
			return true
		KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
			if not event.echo:
				_play_sfx("play_confirm")
				handle_confirm()
			return true
		KEY_ESCAPE:
			if not event.echo and _mode == Mode.SETTINGS_OVERLAY:
				_play_sfx("play_back")
				handle_cancel()
			return true
	return false


func handle_joy(event: InputEventJoypadButton) -> bool:
	if _closing or not event.pressed:
		return false
	match event.button_index:
		JOY_BUTTON_DPAD_LEFT:
			step(-1, true)
			return true
		JOY_BUTTON_DPAD_RIGHT:
			step(1, true)
			return true
		JOY_BUTTON_A:
			_play_sfx("play_confirm")
			handle_confirm()
			return true
		JOY_BUTTON_B:
			if _mode == Mode.SETTINGS_OVERLAY:
				_play_sfx("play_back")
				handle_cancel()
			return true
	return false


# Overlay lifecycle (§6.1) -----------------------------------------------

static func open_overlay(owner: Node, initial_lang: String) -> LanguagePickerView:
	var layer := CanvasLayer.new()
	layer.name = "LanguageOverlayLayer"
	layer.layer = OVERLAY_LAYER
	owner.add_child(layer)

	var scrim := ColorRect.new()
	scrim.name = "Scrim"
	scrim.color = SCRIM_COLOR
	scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.add_child(scrim)

	var design := Control.new()
	design.name = "Design"
	design.size = UiTokens.DESIGN_SIZE
	design.mouse_filter = Control.MOUSE_FILTER_PASS
	layer.add_child(design)

	var scene := load(PICKER_SCENE_PATH) as PackedScene
	var picker: LanguagePickerView = scene.instantiate() as LanguagePickerView \
		if scene != null else LanguagePickerView.new()
	picker.name = "LanguagePickerView"
	picker.size = UiTokens.DESIGN_SIZE
	picker.mouse_filter = Control.MOUSE_FILTER_PASS
	design.add_child(picker)

	picker._overlay_layer = layer
	picker._overlay_scrim = scrim
	picker._overlay_design = design
	picker.configure(Mode.SETTINGS_OVERLAY, initial_lang)
	picker._layout_overlay()
	picker._connect_viewport_signal()

	scrim.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed \
				and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			picker._play_sfx("play_back")
			picker.handle_cancel()
	)

	picker._play_overlay_in()
	return picker


func close_overlay() -> void:
	if _closing:
		return
	_closing = true
	if _overlay_layer == null or not is_instance_valid(_overlay_layer):
		return
	if _is_instant():
		close_immediate()
		return
	if _overlay_tween != null and _overlay_tween.is_valid():
		_overlay_tween.kill()
	_overlay_tween = create_tween().set_parallel(true)
	if _overlay_scrim != null:
		_overlay_tween.tween_property(_overlay_scrim, "color:a", 0.0, UiTokens.SCREEN_OUT)
	if _center_root != null:
		_overlay_tween.tween_property(_center_root, "modulate:a", 0.0, UiTokens.SCREEN_OUT)
		_overlay_tween.tween_property(_center_root, "scale", Vector2(0.96, 0.96),
			UiTokens.SCREEN_OUT).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN)
	if _hints != null:
		_overlay_tween.tween_property(_hints, "modulate:a", 0.0, UiTokens.SCREEN_OUT)
	_overlay_tween.chain().tween_callback(close_immediate)


func close_immediate() -> void:
	_closing = true
	if _overlay_tween != null and _overlay_tween.is_valid():
		_overlay_tween.kill()
		_overlay_tween = null
	_disconnect_viewport_signal()
	if _overlay_layer != null and is_instance_valid(_overlay_layer):
		var parent := _overlay_layer.get_parent()
		if parent != null:
			parent.remove_child(_overlay_layer)
		_overlay_layer.queue_free()
	_overlay_layer = null
	_overlay_scrim = null
	_overlay_design = null


static func apply_settings_tile(tile: BentoTile) -> void:
	if tile == null:
		return
	var lang_id := UiText.locale()
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var ui_locale := (loop as SceneTree).root.get_node_or_null("UiLocale")
		if ui_locale != null and ui_locale.has_method("current"):
			lang_id = str(ui_locale.call("current"))
	var entry := LocaleRegistry.entry(lang_id)
	tile.set_copy(UiText.t("settings.language"), str(entry["native_name"]), "")
	if tile.has_method("set_flag"):
		tile.call("set_flag", LocaleRegistry.flag_texture(str(entry["id"])))


# Build & layout (§6.2) --------------------------------------------------

func _ensure_built() -> void:
	if _built:
		return
	_built = true
	theme = UiTheme.load_or_build()
	size = UiTokens.DESIGN_SIZE

	_center_root = Control.new()
	_center_root.name = "CenterRoot"
	_center_root.size = UiTokens.DESIGN_SIZE
	_center_root.pivot_offset = UiTokens.DESIGN_SIZE * 0.5
	_center_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_center_root)

	var cx := UiTokens.DESIGN_SIZE.x * 0.5 # 960
	var flag_cy := 468.0
	var flag_box_pos := Vector2(cx - FLAG_BOX_W * 0.5, flag_cy - FLAG_BOX_H * 0.5)

	_flag_holder = Control.new()
	_flag_holder.name = "FlagHolder"
	_flag_holder.position = flag_box_pos
	_flag_holder.size = Vector2(FLAG_BOX_W, FLAG_BOX_H)
	_flag_holder.mouse_filter = Control.MOUSE_FILTER_PASS
	_center_root.add_child(_flag_holder)

	_flag_material = ShaderMaterial.new()
	_flag_material.shader = FLAG_SHADER

	_flag_rect = TextureRect.new()
	_flag_rect.name = "FlagRect"
	_flag_rect.position = Vector2.ZERO
	_flag_rect.size = Vector2(FLAG_BOX_W, FLAG_BOX_H)
	_flag_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_flag_rect.stretch_mode = TextureRect.STRETCH_SCALE
	_flag_rect.material = _flag_material
	_flag_rect.mouse_filter = Control.MOUSE_FILTER_STOP
	_flag_rect.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_flag_rect.gui_input.connect(_on_confirm_click)
	_flag_holder.add_child(_flag_rect)

	_left_base_x = cx - FLAG_CANVAS_W * 0.5 - ARROW_GAP - ARROW_W
	_right_base_x = cx + FLAG_CANVAS_W * 0.5 + ARROW_GAP
	var arrow_y := flag_cy - ARROW_H * 0.5

	_left_btn = _make_arrow_button("LeftArrow", "‹", Vector2(_left_base_x, arrow_y), -1)
	_right_btn = _make_arrow_button("RightArrow", "›", Vector2(_right_base_x, arrow_y), 1)
	_center_root.add_child(_left_btn)
	_center_root.add_child(_right_btn)

	var flag_canvas_bottom := flag_cy + FLAG_CANVAS_H * 0.5
	var name_y := flag_canvas_bottom + 28.0

	_name_label = Label.new()
	_name_label.name = "EndonymLabel"
	_name_label.position = Vector2(cx - 460.0, name_y)
	_name_label.size = Vector2(920.0, 82.0)
	_name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_name_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_name_label.add_theme_font_override(&"font", UiTheme.barlow(800))
	_name_label.add_theme_font_size_override(&"font_size", 56)
	_name_label.add_theme_color_override(&"font_color", UiTokens.FOCUS_INK)
	_name_label.add_theme_color_override(&"font_shadow_color", Color(0.0, 0.0, 0.0, 0.45))
	_name_label.add_theme_constant_override(&"shadow_offset_x", 0)
	_name_label.add_theme_constant_override(&"shadow_offset_y", 3)
	_name_label.mouse_filter = Control.MOUSE_FILTER_STOP
	_name_label.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_name_label.gui_input.connect(_on_confirm_click)
	_center_root.add_child(_name_label)

	_counter_label = Label.new()
	_counter_label.name = "CounterLabel"
	_counter_label.position = Vector2(cx - 200.0, name_y + 82.0 + 8.0)
	_counter_label.size = Vector2(400.0, 32.0)
	_counter_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_counter_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_counter_label.add_theme_font_override(&"font", UiTheme.inter(600))
	_counter_label.add_theme_font_size_override(&"font_size", 20)
	_counter_label.add_theme_color_override(&"font_color", UiTokens.FOCUS_INK_2)
	_counter_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_center_root.add_child(_counter_label)

	_hints = HINTS_SCENE.instantiate() as UiHintsBar
	_hints.name = "Hints"
	var hints_x := (UiTokens.DESIGN_SIZE.x - UiTokens.PANEL_W) * 0.5
	_hints.position = Vector2(hints_x, UiTokens.DESIGN_SIZE.y - 96.0)
	_hints.size = Vector2(UiTokens.PANEL_W, 48.0)
	_hints.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_hints)
	_hints.set_status_visible(false)


func _make_arrow_button(node_name: String, glyph: String, pos: Vector2,
		delta: int) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = glyph
	btn.flat = true
	btn.focus_mode = Control.FOCUS_NONE
	btn.position = pos
	btn.size = Vector2(ARROW_W, ARROW_H)
	btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	btn.add_theme_font_override(&"font", UiTheme.barlow(700))
	btn.add_theme_font_size_override(&"font_size", 84)
	btn.add_theme_color_override(&"font_color", UiTokens.FOCUS_INK)
	btn.add_theme_color_override(&"font_hover_color", UiTokens.FOCUS_MARK)
	btn.add_theme_color_override(&"font_pressed_color", UiTokens.FOCUS_MARK)
	for state in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
		btn.add_theme_stylebox_override(state, StyleBoxEmpty.new())
	btn.pressed.connect(func() -> void: step(delta, true))
	return btn


func _on_confirm_click(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed \
			and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		_play_sfx("play_confirm")
		handle_confirm()


func _refresh_view(direction: int, animate: bool) -> void:
	var entry := LocaleRegistry.entry_at(_index)
	var lang_id := str(entry["id"])
	_flag_rect.texture = LocaleRegistry.flag_texture(lang_id)
	_name_label.text = str(entry["native_name"])
	_counter_label.text = "%d / %d" % [_index + 1, LocaleRegistry.count()]
	_refresh_hints(lang_id)

	if animate and direction != 0 and not _is_instant():
		_animate_flag_swap(direction)
		_pulse_arrow(direction)


func _refresh_hints(lang_id: String) -> void:
	if _hints == null:
		return
	var gamepad := _is_gamepad_active()
	var items: Array = []
	if gamepad:
		items.append({"keys": ["LS / D-PAD"], "label": UiText.t_for(lang_id, "hints.language")})
		items.append({"keys": ["A"], "label": UiText.t_for(lang_id, "hints.confirm")})
		if _mode == Mode.SETTINGS_OVERLAY:
			items.append({"keys": ["B"], "label": UiText.t_for(lang_id, "hints.cancel")})
	else:
		items.append({"keys": ["←", "→"], "label": UiText.t_for(lang_id, "hints.language")})
		items.append({"keys": ["ENTER"], "label": UiText.t_for(lang_id, "hints.confirm")})
		if _mode == Mode.SETTINGS_OVERLAY:
			items.append({"keys": ["ESC"], "label": UiText.t_for(lang_id, "hints.cancel")})
	_hints.setup(items)


func _animate_flag_swap(direction: int) -> void:
	if _flag_tween != null and _flag_tween.is_valid():
		_flag_tween.kill()
	_flag_rect.position.x = FLAG_SLIDE_PX * float(direction)
	_flag_rect.modulate.a = 0.0
	_flag_tween = create_tween().set_parallel(true)
	_flag_tween.tween_property(_flag_rect, "position:x", 0.0, FLAG_SLIDE_TIME) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_flag_tween.tween_property(_flag_rect, "modulate:a", 1.0, FLAG_SLIDE_TIME) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


func _pulse_arrow(direction: int) -> void:
	var btn := _right_btn if direction > 0 else _left_btn
	var base_x := _right_base_x if direction > 0 else _left_base_x
	if btn == null:
		return
	if _arrow_tween != null and _arrow_tween.is_valid():
		_arrow_tween.kill()
	_left_btn.position.x = _left_base_x
	_right_btn.position.x = _right_base_x
	_arrow_tween = create_tween()
	_arrow_tween.tween_property(btn, "position:x",
		base_x + ARROW_PULSE_PX * float(direction), ARROW_PULSE_TIME * 0.45) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_arrow_tween.tween_property(btn, "position:x",
		base_x, ARROW_PULSE_TIME * 0.55) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN)


func _play_overlay_in() -> void:
	if _is_instant():
		return
	if _overlay_scrim != null:
		_overlay_scrim.color.a = 0.0
	if _center_root != null:
		_center_root.modulate.a = 0.0
		_center_root.scale = Vector2(0.96, 0.96)
	if _hints != null:
		_hints.modulate.a = 0.0
	_overlay_tween = create_tween().set_parallel(true)
	if _overlay_scrim != null:
		_overlay_tween.tween_property(_overlay_scrim, "color:a", SCRIM_COLOR.a,
			UiTokens.SCREEN_IN).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	if _center_root != null:
		_overlay_tween.tween_property(_center_root, "modulate:a", 1.0,
			UiTokens.SCREEN_IN).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		_overlay_tween.tween_property(_center_root, "scale", Vector2.ONE,
			UiTokens.SCREEN_IN).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	if _hints != null:
		_overlay_tween.tween_property(_hints, "modulate:a", 1.0,
			UiTokens.SCREEN_IN).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


func _layout_overlay() -> void:
	if _overlay_design == null or not is_inside_tree():
		return
	var vp := get_viewport()
	if vp == null:
		return
	var view_size := vp.get_visible_rect().size
	if view_size.x <= 0.0 or view_size.y <= 0.0:
		return
	var s := minf(view_size.x / UiTokens.DESIGN_SIZE.x, view_size.y / UiTokens.DESIGN_SIZE.y)
	_overlay_design.scale = Vector2(s, s)
	_overlay_design.position = (view_size - UiTokens.DESIGN_SIZE * s) * 0.5
	_overlay_design.size = UiTokens.DESIGN_SIZE
	_overlay_design.pivot_offset = Vector2.ZERO


func _connect_viewport_signal() -> void:
	if _overlay_design == null or not is_inside_tree():
		return
	var vp := get_viewport()
	if vp != null and _overlay_viewport != vp:
		_disconnect_viewport_signal()
		_overlay_viewport = vp
		if not vp.size_changed.is_connected(_layout_overlay):
			vp.size_changed.connect(_layout_overlay)


func _disconnect_viewport_signal() -> void:
	if _overlay_viewport != null and is_instance_valid(_overlay_viewport):
		if _overlay_viewport.size_changed.is_connected(_layout_overlay):
			_overlay_viewport.size_changed.disconnect(_layout_overlay)
	_overlay_viewport = null


func _connect_device_signal() -> void:
	var nav := get_node_or_null("/root/UiNav")
	if nav != null and nav.has_signal("device_changed"):
		if not nav.device_changed.is_connected(_on_device_changed):
			nav.device_changed.connect(_on_device_changed)


func _disconnect_device_signal() -> void:
	var nav := get_node_or_null("/root/UiNav")
	if nav != null and nav.has_signal("device_changed"):
		if nav.device_changed.is_connected(_on_device_changed):
			nav.device_changed.disconnect(_on_device_changed)


func _on_device_changed(_device: String) -> void:
	_refresh_hints(selected_lang_id())


func _is_gamepad_active() -> bool:
	var nav := get_node_or_null("/root/UiNav")
	if nav != null:
		var dev = nav.get("last_device")
		if dev != null and str(dev) == "gamepad":
			return true
	return false


func _play_sfx(method_name: String) -> void:
	var sfx := get_node_or_null("/root/UiSfx")
	if sfx != null and sfx.has_method(method_name):
		sfx.call(method_name)


static func _is_instant() -> bool:
	return DisplayServer.get_name() == "headless"
