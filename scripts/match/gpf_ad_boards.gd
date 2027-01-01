class_name GpfAdBoards
extends Node
# Localized perimeter stadium ad-board generator.
# Replaces the 23 shipped GameplayFootball ad panels (mat03..mat25) with 6
# vibrant, broadcast-style LED banners: 4 localized callouts in the active game
# language (including "Visit our website") alternating with the contact email
# (OPENFOOTBALL.GAME@GMAIL.COM) and full-width partner website URL, all set in
# bold full-height single-line typography for clear broadcast readability.
#
# Standard 16m x 1m boards (2048x128) tile 2 identical 8m x 1m units (1024x128);
# the longer website URL spans 1 full 16m unit (2048x128) so its letters stay
# the same large broadcast height as every other board.

const CONTACT_EMAIL := "OPENFOOTBALL.GAME@GMAIL.COM"
const WEBSITE_URL := "POLITE-CAT-2001.GITHUB.IO/OPENFOOTBALL-ADS"
const BOARD_WIDTH := 2048
const BOARD_HEIGHT := 128
const UNIT_WIDTH := 1024
const VARIANT_COUNT := 6
const RENDER_FRAMES := 2

# Physical perimeter order of mat03..mat25 around the stadium bowl:
# far touchline (left->right), right goal line (top->bottom),
# near touchline (right->left), left goal line (bottom->top).
# Offset +3 puts variant 0 ("YOUR BRAND HERE", Navy & Lime) on mat03 (center).
const PERIMETER_ORDER := [
	9, 8, 7, 3, 4, 5, 6,
	24, 23, 21, 22, 25,
	12, 11, 10, 13, 14, 15,
	19, 18, 17, 16, 20,
]

const VARIANTS := [
	{
		"key": "match.adboard.1",
		"literal": "",
		"units": 2,
		"bg": Color(0.055, 0.094, 0.220, 1.0),
		"bg2": Color(0.094, 0.165, 0.365, 1.0),
		"accent": Color(0.788, 0.949, 0.153, 1.0),
		"text": Color(0.788, 0.949, 0.153, 1.0),
		"shadow": Color(0.0, 0.0, 0.0, 0.36),
	},
	{
		"key": "",
		"literal": CONTACT_EMAIL,
		"units": 2,
		"bg": Color(0.710, 0.078, 0.263, 1.0),
		"bg2": Color(0.863, 0.118, 0.333, 1.0),
		"accent": Color(1.0, 0.878, 0.400, 1.0),
		"text": Color(1.0, 1.0, 1.0, 1.0),
		"shadow": Color(0.0, 0.0, 0.0, 0.34),
	},
	{
		"key": "match.adboard.2",
		"literal": "",
		"units": 2,
		"bg": Color(0.075, 0.267, 0.690, 1.0),
		"bg2": Color(0.125, 0.369, 0.878, 1.0),
		"accent": Color(0.322, 0.898, 1.0, 1.0),
		"text": Color(1.0, 1.0, 1.0, 1.0),
		"shadow": Color(0.0, 0.0, 0.0, 0.34),
	},
	{
		"key": "match.adboard.3",
		"literal": "",
		"units": 2,
		"bg": Color(0.949, 0.961, 0.980, 1.0),
		"bg2": Color(0.875, 0.906, 0.953, 1.0),
		"accent": Color(0.902, 0.137, 0.431, 1.0),
		"text": Color(0.055, 0.086, 0.196, 1.0),
		"shadow": Color(0.0, 0.0, 0.0, 0.12),
	},
	{
		"key": "",
		"literal": WEBSITE_URL,
		"units": 1,
		"bg": Color(0.031, 0.400, 0.282, 1.0),
		"bg2": Color(0.055, 0.549, 0.388, 1.0),
		"accent": Color(0.788, 0.949, 0.153, 1.0),
		"text": Color(1.0, 1.0, 1.0, 1.0),
		"shadow": Color(0.0, 0.0, 0.0, 0.34),
	},
	{
		"key": "match.adboard.4",
		"literal": "",
		"units": 2,
		"bg": Color(0.851, 0.396, 0.031, 1.0),
		"bg2": Color(0.949, 0.510, 0.071, 1.0),
		"accent": Color(0.055, 0.078, 0.165, 1.0),
		"text": Color(0.055, 0.078, 0.165, 1.0),
		"shadow": Color(1.0, 1.0, 1.0, 0.14),
	},
]

static var _material_to_variant: Dictionary = {}
static var _baked_cache: Dictionary = {}     # locale -> Array[ImageTexture]
static var _fallback_cache: Dictionary = {}  # locale -> Array[ImageTexture]
static var _host: GpfAdBoards = null
static var _pending_locale := ""
static var _pending_callbacks: Array = []    # [{cb, owner}]
static var _frames_left := 0

var _viewport: SubViewport = null
var _canvas: Control = null


static func variant_for_material(material_index: int) -> int:
	if _material_to_variant.is_empty():
		for pos in PERIMETER_ORDER.size():
			_material_to_variant[int(PERIMETER_ORDER[pos])] = (pos + 3) % VARIANT_COUNT
	if _material_to_variant.has(material_index):
		return int(_material_to_variant[material_index])
	return posmod(material_index - 3, VARIANT_COUNT)


static func text_for_variant(lang_id: String, variant_index: int) -> String:
	var v: Dictionary = VARIANTS[posmod(variant_index, VARIANT_COUNT)]
	var literal := str(v.get("literal", ""))
	if not literal.is_empty():
		return literal
	var valid := lang_id if LocaleRegistry.has(lang_id) else LocaleRegistry.DEFAULT_ID
	var raw := UiText.t_for(valid, str(v["key"]))
	return raw if LocaleRegistry.is_rtl_text(valid) else UiText.upper(raw)


static func fallback_textures(lang_id: String) -> Array[ImageTexture]:
	var valid := lang_id if LocaleRegistry.has(lang_id) else LocaleRegistry.DEFAULT_ID
	if _fallback_cache.has(valid):
		return _fallback_cache[valid]
	var out: Array[ImageTexture] = []
	for i in VARIANT_COUNT:
		var v: Dictionary = VARIANTS[i]
		var units := int(v.get("units", 2))
		var uw := BOARD_WIDTH / maxi(1, units)
		var img := Image.create(BOARD_WIDTH, BOARD_HEIGHT, false, Image.FORMAT_RGBA8)
		img.fill(v["bg"] as Color)
		for unit in units:
			var ux := unit * uw
			img.fill_rect(Rect2i(ux, 0, uw, 4), Color(0.03, 0.05, 0.10, 1.0))
			img.fill_rect(Rect2i(ux, BOARD_HEIGHT - 4, uw, 4), Color(0.03, 0.05, 0.10, 1.0))
			img.fill_rect(Rect2i(ux, 4, 22, BOARD_HEIGHT - 8), v["accent"] as Color)
			img.fill_rect(Rect2i(ux + uw - 22, 4, 20, BOARD_HEIGHT - 8), v["accent"] as Color)
			img.fill_rect(Rect2i(ux + uw - 2, 0, 2, BOARD_HEIGHT), Color(0.03, 0.05, 0.10, 1.0))
		img.generate_mipmaps()
		out.append(ImageTexture.create_from_image(img))
	_fallback_cache[valid] = out
	return out


# Returns cached baked textures immediately if ready; otherwise returns instant
# colored fallback textures and queues a single windowed SubViewport bake that
# invokes `callback.call(textures, lang_id)` once typography is ready.
static func request_textures(lang_id: String, callback: Callable = Callable(), owner: Object = null) -> Array[ImageTexture]:
	var valid := lang_id if LocaleRegistry.has(lang_id) else LocaleRegistry.DEFAULT_ID
	if _baked_cache.has(valid):
		return _baked_cache[valid]
	var immediate := fallback_textures(valid)
	if DisplayServer.get_name() == "headless":
		return immediate
	if callback.is_valid():
		_append_cb(callback, owner)
	_queue_bake(valid)
	return immediate


static func cancel(owner: Object) -> void:
	if owner == null:
		return
	var i := _pending_callbacks.size() - 1
	while i >= 0:
		if (_pending_callbacks[i] as Dictionary)["owner"] == owner:
			_pending_callbacks.remove_at(i)
		i -= 1


static func clear_cache() -> void:
	_baked_cache.clear()
	_fallback_cache.clear()
	_pending_locale = ""
	_pending_callbacks.clear()
	_frames_left = 0


static func _append_cb(cb: Callable, owner: Object) -> void:
	for item in _pending_callbacks:
		if item["owner"] == owner and item["cb"] == cb:
			return
	_pending_callbacks.append({"cb": cb, "owner": owner})


static func _queue_bake(lang_id: String) -> void:
	_pending_locale = lang_id
	_ensure_host()
	if _host != null and is_instance_valid(_host) and _host.is_inside_tree():
		_host._start_bake(lang_id)


static func _ensure_host() -> void:
	if _host != null and is_instance_valid(_host):
		return
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return
	var tree := loop as SceneTree
	if tree.root == null:
		return
	_host = GpfAdBoards.new()
	_host.name = "GpfAdBoardsHost"
	_host.process_mode = Node.PROCESS_MODE_ALWAYS
	tree.root.add_child.call_deferred(_host)


func _ready() -> void:
	_ensure_viewport()
	if not _pending_locale.is_empty():
		_start_bake(_pending_locale)


func _exit_tree() -> void:
	if _host == self:
		_host = null


func _ensure_viewport() -> void:
	if _viewport != null:
		return
	_viewport = SubViewport.new()
	_viewport.name = "AdBoardsViewport"
	_viewport.size = Vector2i(BOARD_WIDTH, BOARD_HEIGHT * VARIANT_COUNT)
	_viewport.transparent_bg = false
	_viewport.disable_3d = true
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_viewport)

	_canvas = _AdBoardSheet.new()
	_canvas.name = "AdBoardSheet"
	_canvas.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_canvas.size = Vector2(BOARD_WIDTH, BOARD_HEIGHT * VARIANT_COUNT)
	_canvas.layout_direction = Control.LAYOUT_DIRECTION_LTR
	_viewport.add_child(_canvas)


func _start_bake(lang_id: String) -> void:
	_ensure_viewport()
	if _canvas == null or _viewport == null:
		return
	(_canvas as _AdBoardSheet).configure(lang_id)
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_frames_left = RENDER_FRAMES


func _process(_delta: float) -> void:
	if _frames_left <= 0 or _viewport == null:
		return
	_frames_left -= 1
	if _frames_left > 0:
		return
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var finished_locale := _pending_locale
	var vp_tex := _viewport.get_texture()
	var full_img := vp_tex.get_image() if vp_tex != null else null
	if full_img == null or full_img.is_empty():
		return
	var baked: Array[ImageTexture] = []
	for i in VARIANT_COUNT:
		var slice := full_img.get_region(Rect2i(0, i * BOARD_HEIGHT, BOARD_WIDTH, BOARD_HEIGHT))
		slice.generate_mipmaps()
		baked.append(ImageTexture.create_from_image(slice))
	_baked_cache[finished_locale] = baked
	var callbacks := _pending_callbacks.duplicate()
	_pending_callbacks.clear()
	for item in callbacks:
		var cb: Callable = item["cb"]
		var own = item["owner"]
		if cb.is_valid() and (own == null or is_instance_valid(own)):
			cb.call(baked, finished_locale)


# Internal 2D Control that draws all 6 full-height single-line banners into one
# 2048x768 SubViewport sheet using UiTheme's multi-script display font chain.
class _AdBoardSheet extends Control:
	var _lang_id := "en"
	var _display_font: Font = null

	func configure(lang_id: String) -> void:
		_lang_id = lang_id
		_display_font = UiTheme.barlow(800)
		queue_redraw()

	func _draw() -> void:
		if _display_font == null:
			return
		var rtl := LocaleRegistry.is_rtl_text(_lang_id)
		var frame_dark := Color(0.03, 0.05, 0.10, 1.0)

		for i in VARIANT_COUNT:
			var v: Dictionary = VARIANTS[i]
			var y0 := float(i * BOARD_HEIGHT)
			var is_literal := not str(v.get("literal", "")).is_empty()
			var units := int(v.get("units", 2))
			var uw := float(BOARD_WIDTH) / float(maxi(1, units))
			var bh := float(BOARD_HEIGHT)
			var label_text := GpfAdBoards.text_for_variant(_lang_id, i)
			var bg: Color = v["bg"]
			var bg2: Color = v["bg2"]
			var accent: Color = v["accent"]
			var text_col: Color = v["text"]
			var shadow_col: Color = v["shadow"]
			var text_dir := TextServer.DIRECTION_LTR if (is_literal or not rtl) else TextServer.DIRECTION_RTL

			for unit in units:
				var x0 := float(unit) * uw

				# Two-tone stadium LED background with angled sheen
				draw_rect(Rect2(x0, y0, uw, bh), bg)
				draw_colored_polygon(
					PackedVector2Array([
						Vector2(x0 + uw * 0.54, y0),
						Vector2(x0 + uw, y0),
						Vector2(x0 + uw, y0 + bh),
						Vector2(x0 + uw * 0.44, y0 + bh),
					]),
					bg2
				)

				# Symmetric angled accent chevrons framing each banner unit
				draw_colored_polygon(
					PackedVector2Array([
						Vector2(x0, y0),
						Vector2(x0 + 28.0, y0),
						Vector2(x0 + 14.0, y0 + bh),
						Vector2(x0, y0 + bh),
					]),
					accent
				)
				draw_colored_polygon(
					PackedVector2Array([
						Vector2(x0 + 36.0, y0),
						Vector2(x0 + 46.0, y0),
						Vector2(x0 + 32.0, y0 + bh),
						Vector2(x0 + 22.0, y0 + bh),
					]),
					Color(accent, 0.38)
				)
				draw_colored_polygon(
					PackedVector2Array([
						Vector2(x0 + uw - 14.0, y0),
						Vector2(x0 + uw, y0),
						Vector2(x0 + uw, y0 + bh),
						Vector2(x0 + uw - 28.0, y0 + bh),
					]),
					accent
				)

				# Subtle top/bottom LED frame rails and unit divider
				draw_rect(Rect2(x0, y0, uw, 4.0), frame_dark)
				draw_rect(Rect2(x0, y0 + bh - 4.0, uw, 4.0), frame_dark)
				draw_rect(Rect2(x0 + uw - 2.0, y0, 2.0, bh), frame_dark)

				# Full-height centered headline (up to 92px inside 128px board)
				var pad_x := 64.0
				var text_w := uw - pad_x * 2.0
				var font_size := _fit_font_size(_display_font, label_text, text_w, 92, 42)
				var ascent := _display_font.get_ascent(font_size)
				var descent := _display_font.get_descent(font_size)
				var line_h := ascent + descent
				var base_y := y0 + (bh - line_h) * 0.5 + ascent

				draw_string(
					_display_font,
					Vector2(x0 + pad_x + 3.0, base_y + 3.0),
					label_text,
					HORIZONTAL_ALIGNMENT_CENTER,
					text_w,
					font_size,
					shadow_col,
					TextServer.JUSTIFICATION_NONE,
					text_dir
				)
				draw_string(
					_display_font,
					Vector2(x0 + pad_x, base_y),
					label_text,
					HORIZONTAL_ALIGNMENT_CENTER,
					text_w,
					font_size,
					text_col,
					TextServer.JUSTIFICATION_NONE,
					text_dir
				)

	func _fit_font_size(font: Font, text: String, max_width: float, start_size: int, min_size: int) -> int:
		var sz := start_size
		while sz > min_size:
			var measured := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, sz).x
			if measured <= max_width:
				return sz
			sz -= 2
		return min_size
