class_name CareerScoutMapPanel
extends Control
# Prototype career/scouting/ScoutMapPanel.svelte: the two steps of setting up a
# network — pick a region on the dotted world map, then a country — with the
# side list (the region's countries, or the country's leagues), the assigned
# scout card and the NEXT/ASSIGN action.
#
# The host owns the state; this panel reports focus/selection and rebuilds only
# when the step or the highlighted region changes.

signal region_focused(id: String)
signal region_selected(id: String)
signal country_focused(id: String)
signal country_selected(id: String)
signal next_requested

const GAP := 10.0
const PAD := 16.0
const ROW_H := 42.0
const HEAD_H := 40.0
const MINI_H := 128.0
const NEXT_H := 48.0
const DOT := 22.0
const FLAG_W := 34.0
const FLAG_H := 24.0
const WORLD_MAP_PATH := "res://assets/data/world_map.json"
const WORLD_ASPECT := 2.05
const REGION_KEYS := {
	"british-isles": "career.scout.region.british_isles",
	"north-europe": "career.scout.region.north_europe",
	"west-europe": "career.scout.region.west_europe",
	"south-europe": "career.scout.region.south_europe",
	"east-europe": "career.scout.region.east_europe",
	"north-america": "career.scout.region.north_america",
	"latin-america": "career.scout.region.latin_america",
	"africa": "career.scout.region.africa",
	"asia-pacific": "career.scout.region.asia_pacific",
}


static func region_label(region_id: String, fallback := "") -> String:
	var key := str(REGION_KEYS.get(region_id, ""))
	if not key.is_empty():
		return UiText.t(key)
	return fallback if not fallback.is_empty() else region_id

static var _world_cache: Dictionary = {}


static func _world_data() -> Dictionary:
	if not _world_cache.is_empty():
		return _world_cache
	if not FileAccess.file_exists(WORLD_MAP_PATH):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(WORLD_MAP_PATH))
	if not (parsed is Dictionary):
		return {}
	var countries: Dictionary = {}
	var raw_countries = (parsed as Dictionary).get("countries", {})
	if raw_countries is Dictionary:
		for name in raw_countries:
			var entry: Dictionary = raw_countries[name]
			var polys: Array = []
			for raw_poly in entry.get("polys", []):
				var pts := PackedVector2Array()
				for pair in raw_poly:
					pts.append(Vector2(float(pair[0]), float(pair[1])))
				if pts.size() >= 3:
					var tris := Geometry2D.triangulate_polygon(pts)
					polys.append({"pts": pts, "tris": tris})
			var pin_arr: Array = entry.get("pin", [0.5, 0.5])
			countries[str(name)] = {
				"region": str(entry.get("region", "")),
				"pin": Vector2(float(pin_arr[0]), float(pin_arr[1])),
				"polys": polys,
			}
	var bg: Array = []
	for raw_poly in (parsed as Dictionary).get("background", []):
		var pts := PackedVector2Array()
		for pair in raw_poly:
			pts.append(Vector2(float(pair[0]), float(pair[1])))
		if pts.size() >= 3:
			var tris := Geometry2D.triangulate_polygon(pts)
			bg.append({"pts": pts, "tris": tris})
	var regions: Dictionary = {}
	var raw_regions = (parsed as Dictionary).get("regions", {})
	if raw_regions is Dictionary:
		for rid in raw_regions:
			var rdata: Dictionary = raw_regions[rid]
			var b: Array = rdata.get("box", [0.0, 0.0, 1.0, 1.0])
			var p: Array = rdata.get("pin", [0.5, 0.5])
			regions[str(rid)] = {
				"box": Rect2(float(b[0]), float(b[1]),
					maxf(0.02, float(b[2]) - float(b[0])),
					maxf(0.02, float(b[3]) - float(b[1]))),
				"pin": Vector2(float(p[0]), float(p[1])),
			}
	_world_cache = {"regions": regions, "countries": countries, "background": bg}
	return _world_cache


# Interactive vector world map: draws all continents/countries, fills the
# selected region (step 1) or selected country (step 2), and smoothly zooms
# into the active region on step 2.
class Surface extends Control:
	var step := "region"
	var selected_region := ""
	var selected_country := ""
	var locked_regions: Dictionary = {}
	var active_countries: Dictionary = {}
	var view_rect := Rect2(0.0, 0.0, 1.0, 1.0)

	func project_point(norm: Vector2) -> Vector2:
		var inner := _map_rect()
		if view_rect.size.x <= 0.0001 or view_rect.size.y <= 0.0001:
			return inner.position + inner.size * 0.5
		return Vector2(
			inner.position.x + ((norm.x - view_rect.position.x) / view_rect.size.x) * inner.size.x,
			inner.position.y + ((norm.y - view_rect.position.y) / view_rect.size.y) * inner.size.y,
		)

	func fit_view_rect(raw: Rect2) -> Rect2:
		if size.x <= 1.0 or size.y <= 1.0:
			return raw
		var panel_aspect := size.x / size.y
		var target_norm_aspect := panel_aspect / WORLD_ASPECT
		var pad_x := raw.size.x * 0.12
		var pad_y := raw.size.y * 0.14
		var padded := Rect2(
			raw.position.x - pad_x, raw.position.y - pad_y,
			raw.size.x + pad_x * 2.0, raw.size.y + pad_y * 2.0)
		var cur_aspect := padded.size.x / maxf(0.001, padded.size.y)
		var center := padded.get_center()
		var w := padded.size.x
		var h := padded.size.y
		if cur_aspect < target_norm_aspect:
			w = h * target_norm_aspect
		else:
			h = w / target_norm_aspect
		w = minf(w, 1.0)
		h = minf(h, 1.0)
		var x := clampf(center.x - w * 0.5, 0.0, maxf(0.0, 1.0 - w))
		var y := clampf(center.y - h * 0.5, 0.0, maxf(0.0, 1.0 - h))
		return Rect2(x, y, w, h)

	func _map_rect() -> Rect2:
		if size.x <= 1.0 or size.y <= 1.0:
			return Rect2(Vector2.ZERO, size)
		var margin := 8.0
		var avail := Vector2(maxf(1.0, size.x - margin * 2.0), maxf(1.0, size.y - margin * 2.0))
		var rect_aspect := (view_rect.size.x * WORLD_ASPECT) / maxf(0.001, view_rect.size.y)
		var w := avail.x
		var h := w / maxf(0.2, rect_aspect)
		if h > avail.y:
			h = avail.y
			w = h * rect_aspect
		return Rect2((size.x - w) * 0.5, (size.y - h) * 0.5, w, h)

	func _draw() -> void:
		# Soft cool ocean backdrop + subtle map grid
		draw_rect(Rect2(Vector2.ZERO, size), Color("#e6eaf2"), true)
		var grid_col := Color(UiTokens.INK, 0.055)
		var inner := _map_rect()
		for i in range(1, 6):
			var gx := inner.position.x + inner.size.x * float(i) / 6.0
			draw_line(Vector2(gx, 0.0), Vector2(gx, size.y), grid_col, 1.0)
		for j in range(1, 4):
			var gy := inner.position.y + inner.size.y * float(j) / 4.0
			draw_line(Vector2(0.0, gy), Vector2(size.x, gy), grid_col, 1.0)

		var world := CareerScoutMapPanel._world_data()
		if world.is_empty():
			return

		var land_bg := Color("#c9d1df")
		var land_dim := Color("#d3dae6")
		var land_region_idle := Color("#b2bdd0")
		var land_locked := Color("#9ca9c0")
		var fill_focus := UiTokens.FOCUS_FILL
		var border_base := Color("#eef1f7")
		var border_focus := UiTokens.FOCUS_MARK

		# 1. Background landmasses (countries not in scouting pool)
		var bg_fill := land_dim if step == "country" else land_bg
		for poly in world.get("background", []):
			_draw_poly(poly, bg_fill, border_base, 1.0)

		# 2. Scouting countries — draw non-highlighted first, highlighted on top
		var countries: Dictionary = world.get("countries", {})
		var highlighted: Array = []
		for cname in countries:
			var cdata: Dictionary = countries[cname]
			var rid := str(cdata.get("region", ""))
			var is_active: bool = active_countries.is_empty() or active_countries.has(str(cname))
			var is_focus := false
			if step == "region":
				is_focus = (rid == selected_region) and is_active
			else:
				is_focus = (str(cname) == selected_country)
			if is_focus:
				highlighted.append(cdata)
				continue
			var fill := land_bg
			if step == "region":
				fill = land_locked if (locked_regions.has(rid) and is_active) else land_bg
			else:
				fill = land_region_idle if (rid == selected_region and is_active) else land_dim
			for poly in cdata.get("polys", []):
				_draw_poly(poly, fill, border_base, 1.0)

		# 3. Focused region / focused country drawn on top with crisp accent outline
		for cdata in highlighted:
			for poly in cdata.get("polys", []):
				_draw_poly(poly, fill_focus, border_focus, 1.8)
			if step == "country":
				var pin_pos := project_point(cdata.get("pin", Vector2(0.5, 0.5)))
				draw_circle(pin_pos, 18.0, Color(UiTokens.FOCUS_MARK, 0.22))
				draw_arc(pin_pos, 18.0, 0.0, TAU, 24, UiTokens.FOCUS_MARK, 2.0, true)

	func _draw_poly(poly: Dictionary, fill: Color, stroke: Color, stroke_w: float) -> void:
		var raw: PackedVector2Array = poly.get("pts", PackedVector2Array())
		if raw.size() < 3:
			return
		var pts := PackedVector2Array()
		pts.resize(raw.size())
		var min_x := 1e9
		var max_x := -1e9
		var min_y := 1e9
		var max_y := -1e9
		for i in range(raw.size()):
			var p := project_point(raw[i])
			pts[i] = p
			min_x = minf(min_x, p.x)
			max_x = maxf(max_x, p.x)
			min_y = minf(min_y, p.y)
			max_y = maxf(max_y, p.y)
		if max_x < -4.0 or min_x > size.x + 4.0 or max_y < -4.0 or min_y > size.y + 4.0:
			return
		var tris: PackedInt32Array = poly.get("tris", PackedInt32Array())
		if not tris.is_empty():
			var colors := PackedColorArray()
			colors.resize(pts.size())
			colors.fill(fill)
			RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), tris, pts, colors)
		var closed := PackedVector2Array(pts)
		closed.append(pts[0])
		draw_polyline(closed, stroke, stroke_w, true)


# A node on the map: a dot tile for regions, a flag tile for countries. The
# name plate under the tile appears on focus, like the prototype's hover label.
class MapNode extends Button:
	var id := ""
	var _is_flag := false
	var _bg: Panel
	var _dot: ColorRect
	var _flag: TextureRect
	var _frame: Panel
	var _label: Label
	var _normal: StyleBoxFlat
	var _focus: StyleBoxFlat
	var _flag_shadow: StyleBoxFlat
	var _flag_focus: StyleBoxFlat

	func _ready() -> void:
		flat = true
		text = ""
		focus_mode = Control.FOCUS_ALL
		mouse_filter = Control.MOUSE_FILTER_STOP
		for state in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
			add_theme_stylebox_override(state, StyleBoxEmpty.new())
		_normal = StyleBoxFlat.new()
		_normal.bg_color = UiTokens.TILE
		_normal.shadow_color = UiTokens.SHADOW
		_normal.shadow_size = 12
		_normal.anti_aliasing = true
		_focus = StyleBoxFlat.new()
		_focus.bg_color = UiTokens.FOCUS_FILL
		_focus.shadow_color = UiTokens.SHADOW_SELECTED
		_focus.shadow_size = 12
		_focus.anti_aliasing = true
		_flag_shadow = StyleBoxFlat.new()
		_flag_shadow.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		_flag_shadow.shadow_color = Color(0.0, 0.0, 0.0, 0.35)
		_flag_shadow.shadow_size = 6
		_flag_shadow.shadow_offset = Vector2(0.0, 2.0)
		_flag_focus = StyleBoxFlat.new()
		_flag_focus.draw_center = false
		_flag_focus.border_color = UiTokens.FOCUS_MARK
		_flag_focus.set_border_width_all(2)
		_flag_focus.shadow_color = UiTokens.SHADOW_SELECTED
		_flag_focus.shadow_size = 10
		_bg = Panel.new()
		_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_bg)
		_dot = ColorRect.new()
		_dot.color = UiTokens.INK_2
		_dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_dot)
		_flag = TextureRect.new()
		_flag.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_flag.stretch_mode = TextureRect.STRETCH_SCALE
		_flag.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_flag.visible = false
		add_child(_flag)
		_frame = Panel.new()
		_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_frame.visible = false
		add_child(_frame)
		_label = Label.new()
		_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_label.add_theme_font_override(&"font", UiTheme.inter(600))
		_label.add_theme_font_size_override(&"font_size", 14)
		_label.visible = false
		add_child(_label)
		resized.connect(_layout_content)
		focus_entered.connect(_apply_state)
		focus_exited.connect(_apply_state)
		mouse_entered.connect(grab_focus)
		_apply_state()

	func setup(node_id: String, flag_texture: Texture2D, label_text: String,
			flag_h := 22.0) -> void:
		id = node_id
		_label.text = label_text
		if flag_texture != null:
			_is_flag = true
			_flag.texture = flag_texture
			_flag.visible = true
			_dot.visible = false
			var aspect := clampf(
				float(flag_texture.get_width()) / maxf(1.0, float(flag_texture.get_height())),
				1.0, 2.0)
			custom_minimum_size = Vector2(roundf(flag_h * aspect), flag_h)
		else:
			_is_flag = false
			_flag.visible = false
			_dot.visible = true
			custom_minimum_size = Vector2(DOT, DOT)
		size = custom_minimum_size
		_apply_state()
		_layout_content()

	func _layout_content() -> void:
		_bg.position = Vector2.ZERO
		_bg.size = size
		_dot.position = ((size - Vector2(10.0, 10.0)) * 0.5).floor()
		_dot.size = Vector2(10.0, 10.0)
		_flag.position = Vector2.ZERO
		_flag.size = size
		_frame.position = Vector2(-2.0, -2.0)
		_frame.size = size + Vector2(4.0, 4.0)
		var font := _label.get_theme_font(&"font")
		var width := font.get_string_size(_label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x
		_label.size = Vector2(width + 12.0, 20.0)
		_label.position = Vector2((size.x - _label.size.x) * 0.5, size.y + 4.0)

	func _apply_state() -> void:
		if _bg == null:
			return
		var focused := has_focus()
		if _is_flag:
			_bg.add_theme_stylebox_override(&"panel", _flag_shadow)
			_frame.visible = focused
			if focused:
				_frame.add_theme_stylebox_override(&"panel", _flag_focus)
		else:
			_frame.visible = false
			_bg.add_theme_stylebox_override(&"panel", _focus if focused else _normal)
		_dot.color = UiTokens.FOCUS_MARK if focused else UiTokens.INK_2
		_label.visible = focused
		if focused:
			var pill := StyleBoxFlat.new()
			pill.bg_color = UiTokens.FOCUS_FILL
			pill.content_margin_left = 6.0
			pill.content_margin_right = 6.0
			_label.add_theme_stylebox_override(&"normal", pill)
			_label.add_theme_color_override(&"font_color", UiTokens.FOCUS_MARK)
			z_index = 2
		else:
			z_index = 0


# One row of the right-hand list (a country with its flag, or a league name).
class SideRow extends Button:
	var id := ""
	var _bg: Panel
	var _flag: TextureRect
	var _label: Label
	var _normal: StyleBoxFlat
	var _focus: StyleBoxFlat

	func _ready() -> void:
		flat = true
		text = ""
		focus_mode = Control.FOCUS_ALL
		mouse_filter = Control.MOUSE_FILTER_STOP
		for state in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
			add_theme_stylebox_override(state, StyleBoxEmpty.new())
		_normal = StyleBoxFlat.new()
		_normal.bg_color = Color(UiTokens.INK, 0.05)
		_normal.anti_aliasing = true
		_focus = StyleBoxFlat.new()
		_focus.bg_color = UiTokens.FOCUS_FILL
		_focus.anti_aliasing = true
		_bg = Panel.new()
		_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_bg)
		_flag = TextureRect.new()
		_flag.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_flag.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_flag.custom_minimum_size = Vector2(FLAG_W, FLAG_H)
		_flag.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_flag)
		_label = Label.new()
		_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_label.clip_text = true
		_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_label.add_theme_font_override(&"font", UiTheme.inter(600))
		_label.add_theme_font_size_override(&"font_size", 16)
		add_child(_label)
		resized.connect(_layout_content)
		focus_entered.connect(_apply_state)
		focus_exited.connect(_apply_state)
		mouse_entered.connect(grab_focus)
		_apply_state()

	func setup(row_id: String, flag_texture: Texture2D, label_text: String) -> void:
		id = row_id
		_label.text = label_text
		_flag.texture = flag_texture
		_flag.visible = flag_texture != null
		_layout_content()
		_apply_state()

	func _layout_content() -> void:
		_bg.position = Vector2.ZERO
		_bg.size = size
		var x := 10.0
		if _flag.visible and _flag.texture != null:
			var aspect := clampf(
				float(_flag.texture.get_width()) / maxf(1.0, float(_flag.texture.get_height())),
				1.0, 2.0)
			var fh := 20.0
			var fw := roundf(fh * aspect)
			_flag.stretch_mode = TextureRect.STRETCH_SCALE
			_flag.position = Vector2(x, (size.y - fh) * 0.5)
			_flag.size = Vector2(fw, fh)
			x += FLAG_W + 10.0
		_label.position = Vector2(x, 0.0)
		_label.size = Vector2(maxf(0.0, size.x - x - 10.0), size.y)

	func _apply_state() -> void:
		if _bg == null:
			return
		var focused := has_focus()
		_bg.add_theme_stylebox_override(&"panel", _focus if focused else _normal)
		_label.add_theme_color_override(&"font_color",
			UiTokens.FOCUS_INK if focused else UiTokens.INK)


var country_prompt := ""
var confirm_label := ""
var dim_existing_networks := true

var _step := "region"
var _regions: Array = []
var _region: Dictionary = {}
var _country: Dictionary = {}
var _networks: Array = []
var _scouts: Array = []
var _assign_id := ""
var _leagues: Array = []
var _built_step := ""
var _built_region := ""
var _list_step := ""
var _list_region := ""

var _panel: Panel
var _head_title: Label
var _head_sub: Label
var _map: Surface
var _map_tween: Tween
var _nodes: Array[MapNode] = []
var _region_label: Label
var _side: Control
var _list_panel: Panel
var _list_title: Label
var _list_scroll: ScrollContainer
var _list_box: VBoxContainer
var _mini: Panel
var _mini_flag: TextureRect
var _mini_name: Label
var _mini_country: Label
var _mini_exp: Label
var _mini_judge: Label
var _next: CareerScoutTaskPanel.ActionButton


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS
	_build()
	resized.connect(_layout)
	call_deferred("_layout")


func _apply_locale() -> void:
	if _panel == null:
		return
	_built_step = ""
	_list_step = ""
	if not _regions.is_empty():
		setup(_step, _regions, _region, _country, _networks, _scouts, _assign_id, _leagues)
	else:
		_head_title.text = UiText.t("career.scout.head.select_region")


func setup(step: String, regions: Array, region: Dictionary, country: Dictionary,
		networks: Array, scouts: Array, assign_scout_id: String,
		leagues: Array = []) -> void:
	_step = step
	_regions = regions
	_region = region
	_country = country
	_networks = networks
	_scouts = scouts
	_assign_id = assign_scout_id
	_leagues = leagues
	if _panel == null:
		return
	# Rebuild only when the node set actually changes: focusing a region or a
	# country only refills the side list, so the focused node survives.
	var region_id := str(region.get("id", ""))
	var same := _built_step == step and not _nodes.is_empty() \
		and (step == "region" or _built_region == region_id)
	if not same:
		_build_nodes()
		_built_step = step
		_built_region = region_id
	select(region, country)
	_layout()


# Restyles the current selection and refills the side list.
func select(region: Dictionary, country: Dictionary) -> void:
	_region = region
	_country = country
	var reg_name := region_label(str(region.get("id", "")), str(region.get("name", "")))
	_head_title.text = UiText.upper(reg_name) \
		if _step == "country" else UiText.t("career.scout.head.select_region")
	var prompt_country := country_prompt if not country_prompt.is_empty() \
		else UiText.t("career.scout.map.country_prompt")
	_head_sub.text = prompt_country if _step == "country" \
		else UiText.t("career.scout.map.region_prompt")
	_region_label.visible = false
	_sync_surface()
	_refresh_list()
	_refresh_mini()
	var confirm_text := confirm_label if not confirm_label.is_empty() \
		else UiText.t("career.scout.map.confirm_network")
	_next.set_copy(UiText.t("hints.next") if _step == "region" else confirm_text)
	_layout_nodes()


func _sync_surface() -> void:
	if _map == null:
		return
	var locked := {}
	if dim_existing_networks:
		for entry in _networks:
			if entry is Dictionary:
				locked[str((entry as Dictionary).get("region_id", ""))] = true
	var active := {}
	for reg in _regions:
		if reg is Dictionary:
			for c in (reg as Dictionary).get("countries", []):
				if c is Dictionary:
					active[str((c as Dictionary).get("name", ""))] = true
	_map.step = _step
	_map.selected_region = str(_region.get("id", ""))
	_map.selected_country = str(_country.get("name", ""))
	_map.locked_regions = locked
	_map.active_countries = active

	var target := Rect2(0.0, 0.0, 1.0, 1.0)
	if _step == "country":
		var world := _world_data()
		var rmap: Dictionary = world.get("regions", {})
		var rdata = rmap.get(_map.selected_region)
		if rdata is Dictionary and rdata.get("box") is Rect2:
			target = _map.fit_view_rect(rdata["box"] as Rect2)

	var tr := get_node_or_null("/root/UiTransition")
	var instant: bool = tr != null and bool(tr.get("instant"))
	if instant or _map.size.x <= 1.0:
		if _map_tween != null:
			_map_tween.kill()
		_map.view_rect = target
		_map.queue_redraw()
		return
	if _map.view_rect.is_equal_approx(target):
		_map.queue_redraw()
		return
	if _map_tween != null:
		_map_tween.kill()
	_map_tween = create_tween()
	_map_tween.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_map_tween.tween_method(_set_map_view, _map.view_rect, target, 0.28)


func _set_map_view(rect: Rect2) -> void:
	if _map == null:
		return
	_map.view_rect = rect
	_map.queue_redraw()
	_layout_nodes()


func map_nodes() -> Array[Control]:
	var result: Array[Control] = []
	for node in _nodes:
		result.append(node)
	return result


# True 2D spatial neighbor search across the map nodes (regions or countries).
# Primary pass stays inside a 40° directional cone (cross <= along * 0.85) so
# pressing Left from Africa or Southern Europe crosses the Atlantic instead of
# drifting upward into nearby European nodes; wider fallback catches diagonals.
func nearest_node(current: Control, direction: Vector2i) -> Control:
	if _nodes.is_empty():
		return null
	var origin: Control = current if _nodes.has(current) else _nodes[0]
	var origin_center := origin.position + origin.size * 0.5
	var dir := Vector2(float(direction.x), float(direction.y)).normalized()
	var perp := Vector2(-dir.y, dir.x)
	for max_ratio in [0.85, 2.2]:
		var best: Control = null
		var best_score := 1e18
		for candidate in _nodes:
			if candidate == origin:
				continue
			var delta := (candidate.position + candidate.size * 0.5) - origin_center
			var along := delta.dot(dir)
			if along <= 4.0:
				continue
			var cross := absf(delta.dot(perp))
			if cross > along * float(max_ratio):
				continue
			var score := along + cross * 2.5
			if score < best_score:
				best_score = score
				best = candidate
		if best != null:
			return best
	return null


func node_for_id(target_id: String) -> Control:
	for node in _nodes:
		if node.id == target_id:
			return node
	return _nodes[0] if not _nodes.is_empty() else null


func side_rows() -> Array[Control]:
	var result: Array[Control] = []
	for child in _list_box.get_children():
		if child is SideRow:
			result.append(child as Control)
	return result


func next_button() -> Button:
	return _next


func step() -> String:
	return _step


func _build() -> void:
	_panel = Panel.new()
	_panel.name = "Map"
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.TILE
	box.shadow_color = UiTokens.SHADOW
	box.shadow_size = 32
	box.shadow_offset = Vector2(0.0, 24.0)
	_panel.add_theme_stylebox_override(&"panel", box)
	add_child(_panel)

	_head_title = _label(UiTheme.barlow(700), 24)
	_head_title.text = UiText.t("career.scout.head.select_region")
	_panel.add_child(_head_title)
	_head_sub = _label(UiTheme.inter(500), 16)
	_head_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_head_sub.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_panel.add_child(_head_sub)

	_map = Surface.new()
	_map.name = "Surface"
	_map.clip_contents = true
	_panel.add_child(_map)
	_region_label = _label(UiTheme.barlow(700), 22)
	_region_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_region_label.add_theme_color_override(&"font_color", Color(UiTokens.INK, 0.12))
	_region_label.visible = false
	_map.add_child(_region_label)

	_side = Control.new()
	_side.name = "Side"
	add_child(_side)
	_list_panel = Panel.new()
	_list_panel.add_theme_stylebox_override(&"panel", box.duplicate())
	_side.add_child(_list_panel)
	_list_title = _label(UiTheme.barlow(700), 20)
	_list_title.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_list_panel.add_child(_list_title)
	_list_scroll = ScrollContainer.new()
	_list_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_list_panel.add_child(_list_scroll)
	_list_box = VBoxContainer.new()
	_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_box.add_theme_constant_override(&"separation", 2)
	_list_scroll.add_child(_list_box)

	_mini = Panel.new()
	_mini.add_theme_stylebox_override(&"panel", box.duplicate())
	_side.add_child(_mini)
	_mini_flag = TextureRect.new()
	_mini_flag.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_mini_flag.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_mini.add_child(_mini_flag)
	_mini_name = _label(UiTheme.barlow(700), 22)
	_mini_name.clip_text = true
	_mini.add_child(_mini_name)
	_mini_country = _label(UiTheme.inter(500), 16)
	_mini_country.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_mini.add_child(_mini_country)
	_mini_exp = _label(UiTheme.inter(500), 16)
	_mini.add_child(_mini_exp)
	_mini_judge = _label(UiTheme.inter(500), 16)
	_mini.add_child(_mini_judge)

	_next = CareerScoutTaskPanel.ActionButton.new()
	_next.custom_minimum_size.y = NEXT_H
	_next.pressed.connect(func() -> void: next_requested.emit())
	_side.add_child(_next)


func _label(font: Font, font_size: int) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_override(&"font", font)
	label.add_theme_font_size_override(&"font_size", font_size)
	label.add_theme_color_override(&"font_color", UiTokens.INK)
	return label


func _build_nodes() -> void:
	for node in _nodes:
		node.queue_free()
	_nodes.clear()
	if _step == "region":
		var locked := {}
		for entry in _networks:
			if entry is Dictionary:
				locked[str((entry as Dictionary).get("region_id", ""))] = true
		for region in _regions:
			if not (region is Dictionary):
				continue
			var data: Dictionary = region
			var node := MapNode.new()
			node.name = "Region_" + str(data.get("id", ""))
			_map.add_child(node)
			node.setup(str(data.get("id", "")), null,
				region_label(str(data.get("id", "")), str(data.get("name", ""))))
			node.modulate.a = 0.55 if (dim_existing_networks and locked.has(str(data.get("id", "")))) else 1.0
			node.pressed.connect(func() -> void: region_selected.emit(node.id))
			node.focus_entered.connect(func() -> void: region_focused.emit(node.id))
			_nodes.append(node)
	else:
		var countries: Array = _region.get("countries", []) \
			if _region.get("countries") is Array else []
		var flag_h := 16.0 if countries.size() > 26 else 22.0
		for index in countries.size():
			var data: Dictionary = countries[index]
			var node := MapNode.new()
			node.name = "Country_" + str(data.get("id", ""))
			_map.add_child(node)
			node.setup(str(data.get("id", "")),
				UiAssets.usable_texture(UiAssets.country_flag({
					"tm_id": str(data.get("id", "")),
					"iso2": str(data.get("iso2", "")),
				})),
				UiText.country(str(data.get("name", ""))), flag_h)
			node.pressed.connect(func() -> void: country_selected.emit(node.id))
			node.focus_entered.connect(func() -> void: country_focused.emit(node.id))
			_nodes.append(node)
	_layout_nodes()


func _refresh_list() -> void:
	var region_id := str(_region.get("id", ""))
	_list_title.text = UiText.upper(region_label(region_id, str(_region.get("name", "")))) \
		if _step == "region" else UiText.upper(UiText.country(str(_country.get("name", ""))))
	var youth_country_list := _step == "country" and _leagues.is_empty() and not dim_existing_networks
	if youth_country_list and _list_step == _step and _list_region == region_id \
			and _list_box.get_child_count() > 0:
		return
	_list_step = _step
	_list_region = region_id
	for child in _list_box.get_children():
		_list_box.remove_child(child)
		child.queue_free()
	if _step == "region":
		var countries: Array = _region.get("countries", []) \
			if _region.get("countries") is Array else []
		for country in countries:
			if not (country is Dictionary):
				continue
			var data: Dictionary = country
			var row := SideRow.new()
			row.custom_minimum_size.y = ROW_H
			_list_box.add_child(row)
			row.setup(str(data.get("id", "")),
				UiAssets.usable_texture(UiAssets.country_flag({
					"tm_id": str(data.get("id", "")),
					"iso2": str(data.get("iso2", "")),
				})),
				UiText.country(str(data.get("name", ""))))
			row.focus_entered.connect(func() -> void: _list_scroll.ensure_control_visible(row))
			row.pressed.connect(func() -> void: country_selected.emit(row.id))
	elif youth_country_list:
		# Youth scouting has no league restriction: list all countries in the region
		# so large regions (Africa / Asia) are easy to browse via map or list.
		var countries: Array = _region.get("countries", []) \
			if _region.get("countries") is Array else []
		for country in countries:
			if not (country is Dictionary):
				continue
			var data: Dictionary = country
			var row := SideRow.new()
			row.custom_minimum_size.y = ROW_H
			_list_box.add_child(row)
			row.setup(str(data.get("id", "")),
				UiAssets.usable_texture(UiAssets.country_flag({
					"tm_id": str(data.get("id", "")),
					"iso2": str(data.get("iso2", "")),
				})),
				UiText.country(str(data.get("name", ""))))
			row.focus_entered.connect(func() -> void:
				_list_scroll.ensure_control_visible(row)
				country_focused.emit(row.id))
			row.pressed.connect(func() -> void: country_selected.emit(row.id))
	else:
		for league in _leagues:
			if not (league is Dictionary):
				continue
			var ldata: Dictionary = league
			var row_panel := PanelContainer.new()
			row_panel.custom_minimum_size.y = ROW_H
			row_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
			var rbox := StyleBoxFlat.new()
			rbox.bg_color = Color(UiTokens.INK, 0.045)
			rbox.content_margin_left = 10.0
			rbox.content_margin_right = 10.0
			rbox.content_margin_top = 4.0
			rbox.content_margin_bottom = 4.0
			row_panel.add_theme_stylebox_override(&"panel", rbox)
			var hbox := HBoxContainer.new()
			hbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
			hbox.add_theme_constant_override(&"separation", 10)
			row_panel.add_child(hbox)
			var logo := TextureRect.new()
			logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			logo.custom_minimum_size = Vector2(28.0, 28.0)
			logo.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			logo.mouse_filter = Control.MOUSE_FILTER_IGNORE
			logo.texture = UiAssets.usable_texture(UiAssets.league_logo(ldata))
			logo.visible = logo.texture != null
			hbox.add_child(logo)
			var label := _label(UiTheme.inter(600), 15)
			label.text = str(ldata.get("name", ""))
			label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			label.mouse_filter = Control.MOUSE_FILTER_IGNORE
			hbox.add_child(label)
			_list_box.add_child(row_panel)


func _refresh_mini() -> void:
	var scout: Dictionary = {}
	for item in _scouts:
		if item is Dictionary and str((item as Dictionary).get("id", "")) == _assign_id:
			scout = item
			break
	_mini_flag.texture = null if scout.is_empty() else CareerScoutCard.flag_texture(scout)
	_mini_flag.visible = _mini_flag.texture != null
	_mini_name.text = UiText.upper(str(scout.get("name", "")))
	_mini_country.text = UiText.country(str(scout.get("nationality", "")))
	_mini_exp.text = UiText.t("career.scout.map.exp_of_five",
		{"value": int(scout.get("experience", 0))})
	_mini_judge.text = UiText.t("career.scout.map.judge_of_five",
		{"value": int(scout.get("judgement", 0))})


# Layout ---------------------------------------------------------------------

func _layout() -> void:
	if _panel == null or size.x <= 0.0:
		return
	var left_w := floorf((size.x - GAP) * 1.58 / 2.36)
	var right_w := maxf(0.0, size.x - left_w - GAP)
	_panel.position = Vector2.ZERO
	_panel.size = Vector2(left_w, size.y)
	_side.position = Vector2(left_w + GAP, 0.0)
	_side.size = Vector2(right_w, size.y)
	var inner := maxf(0.0, left_w - PAD * 2.0)
	_head_title.position = Vector2(PAD, 8.0)
	_head_title.size = Vector2(inner, 28.0)
	_head_sub.position = Vector2(PAD, 34.0)
	_head_sub.size = Vector2(inner, 20.0)
	var map_top := PAD + HEAD_H + GAP
	_map.position = Vector2(PAD, map_top)
	_map.size = Vector2(inner, maxf(80.0, size.y - map_top - PAD))
	if _region_label.visible:
		_region_label.position = Vector2(0.0, float(_region.get("y", 50)) * 0.01
			* _map.size.y - 15.0)
		_region_label.size = Vector2(_map.size.x, 30.0)

	var list_h := maxf(120.0, size.y - MINI_H - NEXT_H - GAP * 2.0)
	_list_panel.position = Vector2.ZERO
	_list_panel.size = Vector2(right_w, list_h)
	_list_title.position = Vector2(PAD, 8.0)
	_list_title.size = Vector2(maxf(0.0, right_w - PAD * 2.0), 24.0)
	_list_scroll.position = Vector2(8.0, 38.0)
	_list_scroll.size = Vector2(maxf(0.0, right_w - 16.0), maxf(0.0, list_h - 46.0))
	_mini.position = Vector2(0.0, list_h + GAP)
	_mini.size = Vector2(right_w, MINI_H)
	_mini_flag.position = Vector2(PAD, 12.0)
	_mini_flag.size = Vector2(40.0, 26.0)
	_mini_name.position = Vector2(PAD + 52.0, 10.0)
	_mini_name.size = Vector2(maxf(0.0, right_w - PAD - 52.0), 24.0)
	_mini_country.position = Vector2(PAD + 52.0, 34.0)
	_mini_country.size = Vector2(maxf(0.0, right_w - PAD - 52.0), 20.0)
	_mini_exp.position = Vector2(PAD, 66.0)
	_mini_exp.size = Vector2(maxf(0.0, right_w - PAD * 2.0), 20.0)
	_mini_judge.position = Vector2(PAD, 88.0)
	_mini_judge.size = Vector2(maxf(0.0, right_w - PAD * 2.0), 20.0)
	_next.position = Vector2(0.0, size.y - NEXT_H)
	_next.size = Vector2(right_w, NEXT_H)
	_layout_nodes()
	_sync_surface()


func _layout_nodes() -> void:
	if _map == null or _map.size.x <= 0.0:
		return
	var world := _world_data()
	var regions_map: Dictionary = world.get("regions", {})
	var countries_map: Dictionary = world.get("countries", {})
	if _step == "region":
		for node in _nodes:
			var norm := Vector2(0.5, 0.5)
			var rdata = regions_map.get(node.id)
			if rdata is Dictionary and rdata.get("pin") is Vector2:
				norm = rdata["pin"]
			else:
				for item in _regions:
					if item is Dictionary and str((item as Dictionary).get("id", "")) == node.id:
						norm = Vector2(float(item.get("x", 50)) * 0.01, float(item.get("y", 50)) * 0.01)
						break
			var pos := _map.project_point(norm)
			node.position = Vector2(
				clampf(pos.x - node.size.x * 0.5, 8.0, maxf(8.0, _map.size.x - node.size.x - 8.0)),
				clampf(pos.y - node.size.y * 0.5, 8.0, maxf(8.0, _map.size.y - node.size.y - 26.0)),
			)
	else:
		var countries: Array = _region.get("countries", []) \
			if _region.get("countries") is Array else []
		var centers: Array[Vector2] = []
		for index in _nodes.size():
			var cname := str((countries[index] as Dictionary).get("name", "")) if index < countries.size() else ""
			var cdata = countries_map.get(cname)
			var pos: Vector2
			if cdata is Dictionary and cdata.get("pin") is Vector2:
				pos = _map.project_point(cdata["pin"])
			else:
				var fallback := country_position(index)
				pos = Vector2(fallback.x * 0.01 * _map.size.x, fallback.y * 0.01 * _map.size.y)
			centers.append(pos)
		# Gentle repulsion pass so closely packed countries (e.g. Benelux / UK / Balkans) stay clickable
		var compact := _nodes.size() > 26
		var min_dx := 26.0 if compact else (FLAG_W + 4.0)
		var min_dy := 18.0 if compact else (FLAG_H + 4.0)
		for _iter in range(8):
			for i in range(centers.size()):
				for j in range(i + 1, centers.size()):
					var diff := centers[j] - centers[i]
					if absf(diff.x) < min_dx and absf(diff.y) < min_dy:
						var push_x := (min_dx - absf(diff.x)) * 0.5 * (1.0 if diff.x >= 0.0 else -1.0)
						var push_y := (min_dy - absf(diff.y)) * 0.5 * (1.0 if diff.y >= 0.0 else -1.0)
						if absf(diff.x) / min_dx > absf(diff.y) / min_dy:
							centers[i].x -= push_x
							centers[j].x += push_x
						else:
							centers[i].y -= push_y
							centers[j].y += push_y
		for index in _nodes.size():
			var c := centers[index]
			var node := _nodes[index]
			node.position = Vector2(
				clampf(c.x - node.size.x * 0.5, 8.0, maxf(8.0, _map.size.x - node.size.x - 8.0)),
				clampf(c.y - node.size.y * 0.5, 8.0, maxf(8.0, _map.size.y - node.size.y - 26.0)),
			)
	_map.queue_redraw()


# The prototype's three rings of country nodes around the region label.
static func country_position(index: int) -> Vector2:
	var rings := [[8, 19.0], [12, 32.0], [12, 43.0]]
	var rest := index
	var size := 8
	var radius := 19.0
	for ring in rings:
		if rest < int(ring[0]):
			size = int(ring[0])
			radius = float(ring[1])
			break
		rest -= int(ring[0])
	var angle := TAU * float(rest) / float(maxi(1, size)) - PI * 0.5
	return Vector2(50.0 + cos(angle) * radius, 50.0 + sin(angle) * radius)
