class_name BentoTile
extends Button

# Bento tile from the prototype's TileGrid: a flat Button that owns its own
# background (stylebox with shadow), rail, hero hatch, labels and glyph. Focus
# is the selection: focus_entered/exited swaps the style and nudges the tile.

const HATCH_SHADER := preload("res://shaders/ui_hatch.gdshader")

# Bottom-right page indicator: a slot can host several pages (prototype's
# in-tile paging).
class TileDots extends Control:
	var count := 0
	var index := 0
	var active_color := Color.WHITE
	var idle_color := Color(0.0, 0.0, 0.0, 0.3)

	func _draw() -> void:
		if count <= 0:
			return
		var step := 9.0
		var x := (size.x - step * float(count - 1)) * 0.5
		for i in count:
			draw_circle(Vector2(x + step * float(i), size.y * 0.5), 2.6,
				active_color if i == index else idle_color)

@export var title := ""
@export var subtitle := ""
@export var meta := ""
@export var glyph_name := ""
@export var hero := false
@export var wide := false
@export var chip := ""
@export var still := false
@export var glyph_center := false
@export var tags := ""

var _bg: Panel
var _rail: ColorRect
var _hatch: ColorRect
var _title_label: Label
var _sub_label: Label
var _meta_label: Label
var _tags_label: Label
var _glyph_rect: TextureRect
var _art_rect: TextureRect
var _flag_frame: Panel
var _flag_rect: TextureRect
var _chip: PanelContainer
var _chip_label: Label
var _dots: TileDots
var _badge: PanelContainer
var _badge_label: Label

var page_count := 0
var page_index := 0

var _normal_box: StyleBoxFlat
var _selected_box: StyleBoxFlat
var _disabled_box: StyleBoxFlat
var _flag_box_normal: StyleBoxFlat
var _flag_box_focus: StyleBoxFlat
var _base_rect := Rect2()
var _push := Vector2.ZERO
var _selected := false
var _visual_frozen := false
var _tween: Tween
var _entrance_tween: Tween
var _glyph_size := UiTokens.GLYPH_SMALL


func _ready() -> void:
	flat = true
	text = ""
	focus_mode = Control.FOCUS_NONE if disabled else Control.FOCUS_ALL
	if disabled:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
	for state in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
		add_theme_stylebox_override(state, StyleBoxEmpty.new())

	_build_nodes()
	_init_boxes()
	resized.connect(_layout_content)
	focus_entered.connect(_on_focus_changed)
	focus_exited.connect(_on_focus_changed)
	# Always connect: tiles like Continue Career start disabled in the scene and
	# are enabled later, and would otherwise never answer the mouse.
	mouse_entered.connect(_on_mouse_entered)
	_apply_state(false)
	call_deferred("_layout_content")


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED and is_node_ready():
		_layout_content()
		_apply_state(false)


func set_tile_disabled(value: bool) -> void:
	disabled = value
	focus_mode = Control.FOCUS_NONE if value else Control.FOCUS_ALL
	mouse_filter = Control.MOUSE_FILTER_IGNORE if value else Control.MOUSE_FILTER_STOP
	if is_node_ready():
		_apply_state(false)


func set_base_rect(rect: Rect2, push: Vector2) -> void:
	_base_rect = rect
	_push = push
	size = rect.size
	pivot_offset = size * 0.5
	position = rect.position + (_push if _selected and not still else Vector2.ZERO)
	_layout_content()


func set_page(page_title: String, glyph: String, new_chip := "") -> void:
	title = page_title
	chip = new_chip
	if not is_node_ready():
		return
	_chip_label.text = new_chip
	_chip.visible = not new_chip.is_empty()
	_glyph_rect.texture = UiIcon.texture(glyph)
	_title_label.text = page_title
	_layout_content()


func set_note(text: String) -> void:
	meta = text
	if not is_node_ready():
		return
	_meta_label.text = text
	_meta_label.visible = not text.is_empty()


func set_heading(new_title: String, new_subtitle: String) -> void:
	title = new_title
	subtitle = new_subtitle
	if not is_node_ready():
		return
	_title_label.text = new_title
	_sub_label.text = new_subtitle
	_sub_label.visible = not new_subtitle.is_empty()
	_layout_content()


func set_pages(count: int, index: int, show_dots := true) -> void:
	page_count = count
	page_index = index
	if not is_node_ready():
		return
	_dots.count = count
	_dots.index = index
	_dots.visible = count > 1 and show_dots
	_layout_content()
	_apply_state(false)


func _build_nodes() -> void:
	_bg = Panel.new()
	_bg.name = "Bg"
	_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_bg)

	_rail = ColorRect.new()
	_rail.name = "Rail"
	_rail.color = UiTokens.RAIL
	_rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_rail)

	_hatch = ColorRect.new()
	_hatch.name = "Hatch"
	_hatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var material := ShaderMaterial.new()
	material.shader = HATCH_SHADER
	_hatch.material = material
	_hatch.visible = hero
	add_child(_hatch)

	_title_label = Label.new()
	_title_label.name = "Title"
	_title_label.text = title
	_title_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_title_label.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	_title_label.clip_text = true
	_title_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(_title_label)

	_sub_label = Label.new()
	_sub_label.name = "Sub"
	_sub_label.text = subtitle
	_sub_label.visible = not subtitle.is_empty()
	_sub_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sub_label.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	_sub_label.clip_text = true
	_sub_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(_sub_label)

	_meta_label = Label.new()
	_meta_label.name = "Meta"
	_meta_label.text = meta
	_meta_label.visible = not meta.is_empty()
	_meta_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_meta_label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	_meta_label.clip_text = true
	_meta_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(_meta_label)

	_tags_label = Label.new()
	_tags_label.name = "Tags"
	_tags_label.text = tags
	_tags_label.theme_type_variation = &"TileMeta"
	_tags_label.visible = not tags.is_empty()
	_tags_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_tags_label.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	_tags_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_tags_label)

	_glyph_rect = TextureRect.new()
	_glyph_rect.name = "Glyph"
	_glyph_rect.texture = UiIcon.texture(glyph_name)
	_glyph_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_glyph_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_glyph_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_glyph_rect)

	_art_rect = TextureRect.new()
	_art_rect.name = "Art"
	_art_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_art_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_art_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_art_rect.visible = false
	add_child(_art_rect)

	_flag_frame = Panel.new()
	_flag_frame.name = "FlagFrame"
	_flag_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flag_frame.visible = false
	_flag_rect = TextureRect.new()
	_flag_rect.name = "Flag"
	_flag_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_flag_rect.stretch_mode = TextureRect.STRETCH_SCALE
	_flag_rect.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	_flag_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flag_frame.add_child(_flag_rect)
	add_child(_flag_frame)

	_chip = PanelContainer.new()
	_chip.name = "Chip"
	_chip.theme_type_variation = &"SoonChip"
	_chip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_chip.visible = not chip.is_empty()
	_chip_label = Label.new()
	_chip_label.theme_type_variation = &"SoonChipLabel"
	_chip_label.text = chip
	_chip_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_chip.add_child(_chip_label)
	add_child(_chip)

	_dots = TileDots.new()
	_dots.name = "Dots"
	_dots.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dots.visible = false
	add_child(_dots)

	# Bright pill in the bottom-left corner: "3 NEW" style update counters.
	_badge = PanelContainer.new()
	_badge.name = "Badge"
	_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var badge_box := StyleBoxFlat.new()
	badge_box.bg_color = UiTokens.FOCUS_MARK
	badge_box.set_corner_radius_all(4)
	badge_box.content_margin_left = 9.0
	badge_box.content_margin_right = 9.0
	badge_box.content_margin_top = 3.0
	badge_box.content_margin_bottom = 3.0
	_badge.add_theme_stylebox_override(&"panel", badge_box)
	_badge_label = Label.new()
	_badge_label.name = "BadgeLabel"
	_badge_label.add_theme_font_override(&"font", UiTheme.inter(800))
	_badge_label.add_theme_font_size_override(&"font_size", 12)
	_badge_label.add_theme_color_override(&"font_color", UiTokens.INK)
	_badge_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_badge.add_child(_badge_label)
	_badge.visible = false
	add_child(_badge)

	var title_variation := &"TileTitle"
	if hero:
		title_variation = &"HeroTitle"
	elif wide:
		title_variation = &"WideTitle"
	_title_label.theme_type_variation = title_variation
	_sub_label.theme_type_variation = &"TileSubWide" if wide else &"TileSub"
	_meta_label.theme_type_variation = &"TileMeta"

	if hero:
		_glyph_size = UiTokens.GLYPH_HERO
	elif wide:
		_glyph_size = UiTokens.GLYPH_WIDE
	else:
		_glyph_size = UiTokens.GLYPH_SMALL


func _init_boxes() -> void:
	_normal_box = _make_box(UiTokens.TILE, UiTokens.SHADOW, 22, Vector2(0.0, 18.0))
	_selected_box = _make_box(UiTokens.FOCUS_FILL, UiTokens.SHADOW_SELECTED, 32, Vector2(0.0, 28.0))
	_disabled_box = _make_box(UiTokens.TILE_DISABLED, UiTokens.SHADOW_DISABLED, 10, Vector2(0.0, 10.0))
	_flag_box_normal = _make_flag_box(Color(0.11, 0.13, 0.22, 0.28))
	_flag_box_focus = _make_flag_box(Color(1.0, 1.0, 1.0, 0.30))


func _make_flag_box(border: Color) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	box.border_color = border
	box.set_border_width_all(2)
	box.shadow_color = Color(0.015686, 0.035294, 0.078431, 0.24)
	box.shadow_size = 6
	box.shadow_offset = Vector2(0.0, 2.0)
	box.anti_aliasing = true
	return box


func _make_box(fill: Color, shadow: Color, blur: int, offset: Vector2) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = fill
	box.shadow_color = shadow
	box.shadow_size = blur
	box.shadow_offset = offset
	box.anti_aliasing = true
	return box


func set_copy(next_title: String, next_subtitle: String, next_meta: String,
		next_tags := "") -> void:
	title = next_title
	subtitle = next_subtitle
	meta = next_meta
	tags = next_tags
	if _title_label == null:
		return
	_title_label.text = title
	_sub_label.text = subtitle
	_sub_label.visible = not subtitle.is_empty()
	_meta_label.text = meta
	_meta_label.visible = not meta.is_empty()
	_tags_label.text = tags
	_tags_label.visible = not tags.is_empty()
	_layout_content()


func set_enabled(enabled: bool) -> void:
	disabled = not enabled
	focus_mode = Control.FOCUS_NONE if disabled else Control.FOCUS_ALL
	mouse_filter = Control.MOUSE_FILTER_IGNORE if disabled else Control.MOUSE_FILTER_STOP
	if disabled and has_focus():
		release_focus()
	if _bg != null:
		_apply_state(false)


func set_badge(text: String, bg_color := UiTokens.FOCUS_MARK, text_color := UiTokens.INK) -> void:
	if _badge == null:
		return
	var style := _badge.get_theme_stylebox(&"panel") as StyleBoxFlat
	if style != null:
		style.bg_color = bg_color
	_badge_label.add_theme_color_override(&"font_color", text_color)
	_badge_label.text = text
	_badge.visible = not text.is_empty()
	_layout_content()


func set_art(texture: Texture2D) -> void:
	if _art_rect == null:
		return
	_art_rect.texture = texture
	_art_rect.visible = texture != null
	if texture != null and _flag_frame != null:
		_flag_frame.visible = false
	_glyph_rect.visible = texture == null and (_flag_frame == null or not _flag_frame.visible)
	_layout_content()


func set_flag(texture: Texture2D) -> void:
	if _flag_frame == null or _flag_rect == null:
		return
	_flag_rect.texture = texture
	_flag_frame.visible = texture != null
	if texture != null:
		_glyph_rect.visible = false
		_art_rect.visible = false
	else:
		_glyph_rect.visible = not _art_rect.visible
	_layout_content()
	_apply_state(false)


func _layout_content() -> void:
	if _bg == null or size.x <= 0.0:
		return

	_bg.position = Vector2.ZERO
	_bg.size = size

	_rail.position = Vector2.ZERO
	_rail.size = Vector2(UiTokens.RAIL_W, size.y)

	if hero:
		_hatch.position = Vector2(size.x * 0.48, 0.0)
		_hatch.size = Vector2(size.x * 0.52, size.y)
		var material := _hatch.material as ShaderMaterial
		if material != null:
			material.set_shader_parameter(&"area", _hatch.size)

	var pad_left := 24.0
	var pad_top := 22.0
	var pad_bottom := 22.0
	var max_title_w := maxf(40.0, size.x - pad_left * 2.0)
	_title_label.remove_theme_font_size_override(&"font_size")
	var base_title_size := _title_label.get_theme_font_size(&"font_size")
	if base_title_size <= 0:
		base_title_size = 44
	var title_font := _title_label.get_theme_font(&"font")
	var fitted_size := base_title_size
	if title_font != null and not _title_label.text.is_empty():
		var min_size := maxi(16, int(roundf(float(base_title_size) * 0.75)))
		var measured_w := title_font.get_string_size(
			_title_label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, base_title_size).x
		if measured_w > max_title_w and measured_w > 0.0:
			fitted_size = clampi(int(floorf(float(base_title_size) * (max_title_w / measured_w))),
				min_size, base_title_size)
	if fitted_size != base_title_size:
		_title_label.add_theme_font_size_override(&"font_size", fitted_size)
	var title_size := float(fitted_size)
	var title_height := title_size * 0.92
	# Godot clamps a Label's height to the full font line box, so centre that
	# box inside the CSS line box instead of letting the glyphs sit lower.
	var font_height := title_font.get_height(fitted_size)
	var line_offset := (font_height - title_height) * 0.5

	_title_label.position = Vector2(pad_left, pad_top - line_offset)
	_title_label.size = Vector2(max_title_w, title_height)

	_sub_label.position = Vector2(pad_left, pad_top + title_height + UiTokens.GAP)
	_sub_label.size = Vector2(minf(size.x - pad_left * 2.0, 340.0), 44.0)

	_meta_label.position = Vector2(pad_left, size.y - pad_bottom - 20.0)
	_meta_label.size = Vector2(size.x - pad_left * 2.0, 20.0)

	var tags_width := size.x * 0.45
	_tags_label.position = Vector2(size.x - pad_left - tags_width, pad_top)
	_tags_label.size = Vector2(tags_width, 20.0)

	var art_size := _glyph_size
	_art_rect.position = Vector2(
		size.x - pad_left - art_size,
		size.y - pad_bottom - art_size
	)
	_art_rect.size = Vector2(art_size, art_size)

	var glyph_y := size.y - pad_bottom - _glyph_size
	if glyph_center:
		glyph_y = (size.y - _glyph_size) * 0.5
	_glyph_rect.position = Vector2(size.x - pad_left - _glyph_size, glyph_y)
	_glyph_rect.size = Vector2(_glyph_size, _glyph_size)

	if _flag_frame != null:
		var flag_w := 114.0
		var flag_h := 76.0
		var border := 2.0
		var frame_w := flag_w + border * 2.0
		var frame_h := flag_h + border * 2.0
		_flag_frame.position = Vector2(
			size.x - pad_left - frame_w,
			size.y - pad_bottom - frame_h
		)
		_flag_frame.size = Vector2(frame_w, frame_h)
		_flag_rect.position = Vector2(border, border)
		_flag_rect.size = Vector2(flag_w, flag_h)

	if _chip.visible:
		_chip.position = Vector2(pad_left, 0.0)
		_chip.size = _chip.get_combined_minimum_size()
		_chip.position = Vector2(pad_left, size.y - pad_bottom - _chip.size.y)

	if _dots.visible:
		_dots.position = Vector2(size.x - pad_left - 40.0, size.y - 14.0)
		_dots.size = Vector2(40.0, 8.0)
		_dots.queue_redraw()

	if _badge.visible:
		_badge.size = _badge.get_combined_minimum_size()
		_badge.position = Vector2(pad_left, size.y - pad_bottom - _badge.size.y)
		if _meta_label.visible:
			var meta_x := pad_left + _badge.size.x + 12.0
			_meta_label.position = Vector2(meta_x, size.y - pad_bottom - 20.0)
			_meta_label.size = Vector2(maxf(40.0, size.x - meta_x - pad_left), 20.0)


func _on_mouse_entered() -> void:
	if not disabled:
		grab_focus()


func play_entrance(direction: int, delay: float) -> void:
	if _tween != null and _tween.is_valid():
		_tween.kill()
	if _entrance_tween != null and _entrance_tween.is_valid():
		_entrance_tween.kill()
	var target := _base_rect.position + (_push if _selected else Vector2.ZERO)
	var start := target + Vector2(UiTokens.TILE_ENTER_SHIFT * float(signi(direction)), 0.0)
	position = start
	modulate.a = 0.0
	scale = Vector2.ONE * (UiTokens.SELECTED_SCALE if _selected else 1.0)
	_entrance_tween = create_tween().set_parallel(true)
	_entrance_tween.tween_property(self, "position", target, UiTokens.TILE_ENTER) \
		.set_delay(delay).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_entrance_tween.tween_property(self, "modulate:a", 1.0, UiTokens.TILE_ENTER) \
		.set_delay(delay)


func set_visual_frozen(frozen: bool) -> void:
	_visual_frozen = frozen
	if frozen:
		if _tween != null and _tween.is_valid():
			_tween.kill()
			_tween = null
		if _entrance_tween != null and _entrance_tween.is_valid():
			_entrance_tween.kill()
			_entrance_tween = null
			modulate.a = 1.0


func snap_selection() -> void:
	_visual_frozen = false
	if _tween != null and _tween.is_valid():
		_tween.kill()
		_tween = null
	if _entrance_tween != null and _entrance_tween.is_valid():
		_entrance_tween.kill()
		_entrance_tween = null
		modulate.a = 1.0
	_selected = has_focus() and not disabled
	if is_node_ready():
		_apply_state(false)


func _on_focus_changed() -> void:
	if _visual_frozen:
		return
	var now_selected := has_focus() and not disabled
	if now_selected == _selected:
		return
	_selected = now_selected
	_apply_state(true)


func _apply_state(animate: bool) -> void:
	if _bg == null:
		return

	if disabled:
		_bg.add_theme_stylebox_override(&"panel", _disabled_box)
	elif _selected:
		_bg.add_theme_stylebox_override(&"panel", _selected_box)
	else:
		_bg.add_theme_stylebox_override(&"panel", _normal_box)

	_rail.visible = not _selected and not disabled

	var title_color := UiTokens.INK
	var sub_color := UiTokens.INK_2
	var glyph_color := Color(UiTokens.INK, 0.72)
	if disabled:
		title_color = UiTokens.INK_2
		sub_color = Color(UiTokens.INK_2, 0.9)
		glyph_color = Color(UiTokens.INK_2, 0.45)
	elif _selected:
		title_color = UiTokens.FOCUS_MARK
		sub_color = UiTokens.FOCUS_INK_2
		glyph_color = UiTokens.RAIL

	_title_label.add_theme_color_override(&"font_color", title_color)
	_sub_label.add_theme_color_override(&"font_color", sub_color)
	_meta_label.add_theme_color_override(&"font_color", sub_color)
	_tags_label.add_theme_color_override(&"font_color", sub_color)
	_glyph_rect.modulate = glyph_color
	_art_rect.modulate = Color.WHITE
	if _flag_frame != null and _flag_box_normal != null and _flag_box_focus != null:
		_flag_frame.add_theme_stylebox_override(&"panel",
			_flag_box_focus if _selected else _flag_box_normal)
		_flag_rect.modulate = Color.WHITE

	if _dots != null:
		_dots.active_color = UiTokens.FOCUS_MARK if _selected else UiTokens.RAIL
		_dots.idle_color = Color(UiTokens.FOCUS_INK, 0.26) if _selected \
			else Color(UiTokens.INK, 0.22)
		_dots.queue_redraw()

	var material := _hatch.material as ShaderMaterial
	if material != null:
		material.set_shader_parameter(&"line_color", title_color)

	z_index = 3 if _selected else 1
	_animate_selection(animate)


func _animate_selection(animate: bool) -> void:
	var target_position := _base_rect.position + (_push if _selected else Vector2.ZERO)
	var target_scale := Vector2.ONE * (UiTokens.SELECTED_SCALE if _selected else 1.0)
	if still:
		position = _base_rect.position
		scale = Vector2.ONE
		return
	if not animate:
		position = target_position
		scale = target_scale
		return
	var fading := _entrance_tween != null and _entrance_tween.is_valid()
	if fading:
		_entrance_tween.kill()
		_entrance_tween = null
		# A focus change during a delayed entrance used to cancel the fade
		# before it reached 1.0, leaving the tile half-transparent forever.
		modulate.a = 1.0
	if _tween != null and _tween.is_valid():
		_tween.kill()
	_tween = create_tween().set_parallel(true)
	_tween.tween_property(self, "position", target_position, UiTokens.TILE_MOVE) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_tween.tween_property(self, "scale", target_scale, UiTokens.TILE_MOVE) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)

