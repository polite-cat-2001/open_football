class_name CareerHubTableTile
extends BentoTile
# Centre "Overview" tile: a six-row league-table window around the own club,
# a live six-row SCORERS leaderboard (section 1), and the remaining prototype
# "soon" placeholders. Switch sections with mouse dots, Z/X, or right stick.

signal section_changed(section: String)

const PAD := 22.0
const HEAD_H := 20.0
const DOT := 16.0
const DOT_GAP := 2.0

var _title: Label
var _competition: Label
var _round: Label
var _rows: Array = []
var _scorers_rows: Array = []
var _section_dots: Array = []
var _soon: Label
var _section := 0
var _unemployed := false
var _rstick_latched := false
var _last_model: Dictionary = {}


func _ready() -> void:
	super._ready()
	_title = _label(30, UiTheme.barlow(700), UiTokens.INK)
	_competition = _label(16, UiTheme.inter(600), UiTokens.INK_2)
	_round = _label(16, UiTheme.inter(600), UiTokens.INK_2)
	_round.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_soon = _label(16, UiTheme.inter(500), UiTokens.INK_2)
	_soon.text = UiText.t("common.soon")
	_soon.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_soon.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	add_child(_title)
	add_child(_competition)
	add_child(_round)
	add_child(_soon)
	for index in range(CareerHubModel.OVERVIEW_SECTIONS.size()):
		var dot := Button.new()
		dot.flat = true
		dot.focus_mode = Control.FOCUS_NONE
		dot.mouse_filter = Control.MOUSE_FILTER_STOP
		for state in [&"normal", &"hover", &"pressed", &"focus", &"disabled"]:
			dot.add_theme_stylebox_override(state, StyleBoxEmpty.new())
		var mark := Panel.new()
		mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
		dot.add_child(mark)
		dot.pressed.connect(_select_section.bind(index))
		add_child(dot)
		_section_dots.append({"button": dot, "mark": mark})
	_layout_content()


func setup(model: Dictionary) -> void:
	_last_model = model
	if _title == null:
		return
	_unemployed = bool(model.get("unemployed", false))
	_competition.text = UiText.upper(str(model.get("competition", "")))
	var round := int(model.get("round", 0))
	_round.text = UiText.t("career.hub.table.round", {"round": round}) if round > 0 else ""
	_build_rows(model.get("rows", []))
	_build_scorers_rows(model.get("scorers", []))
	for dot in _section_dots:
		(dot["button"] as Button).visible = not _unemployed
	if _unemployed:
		_section = 0
		_title.text = str(model.get("title", UiText.t("career.hub.free_agent")))
		for row in _rows:
			(row["root"] as Control).visible = false
		for row in _scorers_rows:
			(row["root"] as Control).visible = false
		_soon.visible = false
		_apply_state(false)
		return
	_select_section(_section)


func _apply_locale(_lang_id := "") -> void:
	if not _last_model.is_empty():
		setup(_last_model)


func active_section_name() -> String:
	if _unemployed:
		return "UNEMPLOYED"
	return CareerHubModel.OVERVIEW_SECTIONS[_section]


func switch_section(delta: int) -> void:
	if _unemployed or delta == 0:
		return
	var next := posmod(_section + delta, CareerHubModel.OVERVIEW_SECTIONS.size())
	_select_section(next)


func _input(event: InputEvent) -> void:
	if not visible or not is_visible_in_tree() or disabled or _unemployed:
		return
	if not has_focus():
		_rstick_latched = false
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_Z or ke.physical_keycode == KEY_Z:
				get_viewport().set_input_as_handled()
				switch_section(-1)
			elif ke.keycode == KEY_X or ke.physical_keycode == KEY_X:
				get_viewport().set_input_as_handled()
				switch_section(1)
	elif event is InputEventJoypadMotion:
		var jm := event as InputEventJoypadMotion
		if jm.axis == JOY_AXIS_RIGHT_X:
			if absf(jm.axis_value) >= 0.55:
				if not _rstick_latched:
					_rstick_latched = true
					get_viewport().set_input_as_handled()
					switch_section(1 if jm.axis_value > 0.0 else -1)
			elif absf(jm.axis_value) < 0.25:
				_rstick_latched = false


func _build_rows(rows: Array) -> void:
	for row in _rows:
		row["root"].queue_free()
	_rows.clear()
	var head := _make_row()
	_set_row_text(head, "#", "", UiText.t("table.col.club"), UiText.t("table.col.p"),
		UiText.t("table.col.pts"), false, true)
	_rows.append(head)
	for item in rows:
		var row := _make_row()
		_set_row_text(row,
			str(int(item.get("position", 0))),
			str(item.get("club_logo", "")),
			str(item.get("club_name", "")),
			str(int(item.get("played", 0))),
			str(int(item.get("points", 0))),
			bool(item.get("own", false)),
			false,
			item.get("club_id"))
		_rows.append(row)


func _build_scorers_rows(scorers: Array) -> void:
	for row in _scorers_rows:
		row["root"].queue_free()
	_scorers_rows.clear()
	var head := _make_row()
	_set_row_text(head, "#", "", UiText.t("table.col.player"), UiText.t("table.col.apps"),
		UiText.t("table.col.g"), false, true)
	_scorers_rows.append(head)
	var limit := mini(6, scorers.size())
	for idx in range(limit):
		var item = scorers[idx]
		if not (item is Dictionary):
			continue
		var row := _make_row()
		_set_row_text(row,
			str(int(item.get("rank", idx + 1))),
			str(item.get("club_logo", "")),
			str(item.get("name", "")),
			str(int(item.get("apps", 0))),
			str(int(item.get("goals", 0))),
			bool(item.get("own", false)),
			false,
			item.get("club_id"))
		_scorers_rows.append(row)


func _make_row() -> Dictionary:
	var root := Control.new()
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var bg := Panel.new()
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var rail := ColorRect.new()
	rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var pos := _label(16, UiTheme.inter(500), UiTokens.INK_2)
	var crest := TextureRect.new()
	crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
	crest.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	crest.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	crest.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	var name := _label(16, UiTheme.inter(600), UiTokens.INK)
	name.clip_text = true
	var played := _label(16, UiTheme.inter(500), UiTokens.INK_2)
	played.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var points := _label(16, UiTheme.inter(700), UiTokens.INK)
	points.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	root.add_child(bg)
	root.add_child(rail)
	for node in [pos, crest, name, played, points]:
		root.add_child(node)
	add_child(root)
	return {
		"root": root, "bg": bg, "rail": rail, "pos": pos, "crest": crest,
		"name": name, "played": played, "points": points, "own": false, "head": false,
	}


func _set_row_text(row: Dictionary, pos: String, logo: String, club: String,
		played: String, points: String, own: bool, head: bool, club_id = null) -> void:
	(row["pos"] as Label).text = pos
	(row["name"] as Label).text = club
	(row["played"] as Label).text = played
	(row["points"] as Label).text = points
	(row["crest"] as TextureRect).texture = null if head else UiAssets.club_crest_from_ref(club_id, logo)
	row["own"] = own
	row["head"] = head


func _select_section(index: int) -> void:
	_section = clampi(index, 0, CareerHubModel.OVERVIEW_SECTIONS.size() - 1)
	var sec_id := CareerHubModel.OVERVIEW_SECTIONS[_section]
	_title.text = CareerHubModel.overview_section_label(sec_id)
	var show_table := _section == 0
	var show_scorers := _section == 1 and _scorers_rows.size() > 1
	for row in _rows:
		(row["root"] as Control).visible = show_table
	for row in _scorers_rows:
		(row["root"] as Control).visible = show_scorers
	if show_table or show_scorers:
		_soon.visible = false
	elif _section == 1:
		_soon.text = UiText.t("career.hub.table.no_goals")
		_soon.visible = true
	else:
		_soon.text = UiText.t("common.soon")
		_soon.visible = true
	for i in range(_section_dots.size()):
		(_section_dots[i]["button"] as Button).set_meta(&"active", i == _section)
	_apply_state(false)
	section_changed.emit(sec_id)


func _layout_content() -> void:
	super._layout_content()
	if _title == null or size.x <= 0.0:
		return
	var width := size.x
	_title.position = Vector2(PAD, 16.0)
	_title.size = Vector2(width * 0.6, 34.0)
	_competition.position = Vector2(PAD, 52.0)
	_competition.size = Vector2(width * 0.7, 20.0)
	_round.position = Vector2(width - PAD - 160.0, 18.0)
	_round.size = Vector2(160.0, 20.0)

	var dots_width := _section_dots.size() * DOT + maxi(0, _section_dots.size() - 1) * DOT_GAP
	var dots_y := size.y - PAD - DOT
	for index in range(_section_dots.size()):
		var dot: Dictionary = _section_dots[index]
		var button: Button = dot["button"]
		button.position = Vector2(width - PAD - dots_width + index * (DOT + DOT_GAP), dots_y)
		button.size = Vector2(DOT, DOT)
		var mark: Panel = dot["mark"]
		mark.position = Vector2(5.0, 5.0)
		mark.size = Vector2(6.0, 6.0)
		var box := StyleBoxFlat.new()
		box.bg_color = _dot_color(bool(button.get_meta(&"active", false)))
		box.corner_radius_top_left = 3
		box.corner_radius_top_right = 3
		box.corner_radius_bottom_left = 3
		box.corner_radius_bottom_right = 3
		mark.add_theme_stylebox_override(&"panel", box)

	var top := 80.0
	var available := dots_y - 6.0 - top
	_layout_row_list(_rows, top, available, width)
	_layout_row_list(_scorers_rows, top, available, width)
	_soon.position = Vector2(PAD, top)
	_soon.size = Vector2(width - PAD * 2.0, available)


func _layout_row_list(list: Array, top: float, available: float, width: float) -> void:
	if list.is_empty():
		return
	var row_height := available / maxf(1.0, float(maxi(list.size(), 7)))
	for index in range(list.size()):
		var row: Dictionary = list[index]
		var root: Control = row["root"]
		root.position = Vector2(PAD - 6.0, top + index * row_height)
		root.size = Vector2(width - PAD * 2.0 + 12.0, row_height)
		var bg: Panel = row["bg"]
		bg.position = Vector2.ZERO
		bg.size = root.size
		var rail: ColorRect = row["rail"]
		rail.position = Vector2.ZERO
		rail.size = Vector2(2.0, root.size.y)
		var box := StyleBoxFlat.new()
		box.bg_color = UiTokens.TABLE_ROW_OWN if bool(row["own"]) \
			else Color(0.0, 0.0, 0.0, 0.0)
		box.border_width_bottom = 1
		box.border_color = UiTokens.TABLE_DIVIDER_FOCUS if has_focus() \
			else UiTokens.TABLE_DIVIDER
		bg.add_theme_stylebox_override(&"panel", box)
		bg.visible = true
		rail.visible = bool(row["own"])
		rail.color = UiTokens.RAIL
		var text_x := 6.0
		var crest_size := 20.0
		var pos: Label = row["pos"]
		pos.position = Vector2(text_x, 0.0)
		pos.size = Vector2(24.0, root.size.y)
		var crest: TextureRect = row["crest"]
		crest.position = Vector2(text_x + 26.0, (root.size.y - crest_size) * 0.5)
		crest.size = Vector2(crest_size, crest_size)
		crest.visible = not bool(row["head"])
		var name: Label = row["name"]
		name.position = Vector2(text_x + 52.0, 0.0)
		name.size = Vector2(root.size.x - 52.0 - 84.0, root.size.y)
		var played: Label = row["played"]
		played.position = Vector2(root.size.x - 84.0, 0.0)
		played.size = Vector2(40.0, root.size.y)
		var points: Label = row["points"]
		points.position = Vector2(root.size.x - 34.0, 0.0)
		points.size = Vector2(28.0, root.size.y)


func _apply_state(animate: bool) -> void:
	super._apply_state(animate)
	if _title == null:
		return
	var focused := has_focus() and not disabled
	var ink := UiTokens.FOCUS_INK if focused else UiTokens.INK
	var ink_2 := UiTokens.FOCUS_INK_2 if focused else UiTokens.INK_2
	_title.add_theme_color_override(&"font_color", ink)
	_competition.add_theme_color_override(&"font_color", ink_2)
	_round.add_theme_color_override(&"font_color", ink_2)
	_soon.add_theme_color_override(&"font_color", ink_2)
	for list in [_rows, _scorers_rows]:
		for row in list:
			(row["pos"] as Label).add_theme_color_override(&"font_color", ink_2)
			(row["played"] as Label).add_theme_color_override(&"font_color", ink_2)
			(row["name"] as Label).add_theme_color_override(&"font_color", ink)
			(row["points"] as Label).add_theme_color_override(&"font_color", ink)
	for i in range(_section_dots.size()):
		var active := bool((_section_dots[i]["button"] as Button).get_meta(&"active", false))
		var mark: Panel = _section_dots[i]["mark"]
		var box := StyleBoxFlat.new()
		box.bg_color = _dot_color(active)
		for corner in ["corner_radius_top_left", "corner_radius_top_right",
				"corner_radius_bottom_left", "corner_radius_bottom_right"]:
			box.set(corner, 3)
		mark.add_theme_stylebox_override(&"panel", box)
	_layout_content()


func _dot_color(active: bool) -> Color:
	var focused := has_focus()
	if active:
		return UiTokens.FOCUS_MARK if focused else UiTokens.INK
	return Color(UiTokens.FOCUS_INK, 0.28) if focused else Color(UiTokens.INK, 0.24)


func _label(size: int, font: Font, color: Color) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_override(&"font", font)
	label.add_theme_font_size_override(&"font_size", size)
	label.add_theme_color_override(&"font_color", color)
	return label


func _logo(path: String) -> Texture2D:
	return UiAssets.club_crest_from_ref(null, path)
