class_name CareerYouthMissionPanel
extends Control
# Step 3 of assigning a youth scout: pick one of 8 scouting archetypes and a
# mission duration (3 / 6 / 9 months), then confirm the free assignment.

signal confirmed(archetype: String, duration_months: int)
signal back_requested

const PAD := 16.0
const GAP := 10.0

var _scout: Dictionary = {}
var _country_name := ""
var _archetype := "any"
var _duration := 6

var _panel: Panel
var _header_title: Label
var _header_sub: Label
var _arch_head: Label
var _dur_head: Label
var _arch_buttons: Array[CareerPlayerPane.ActionRow] = []
var _dur_buttons: Array[CareerPlayerPane.ActionRow] = []
var _confirm_btn: CareerPlayerPane.ActionRow
var _focus_items: Array[Control] = []


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	_build()
	resized.connect(_layout)
	call_deferred("_layout")


func setup(scout: Dictionary, country_name: String, default_archetype := "any",
		default_duration := 6) -> void:
	_scout = scout
	_country_name = country_name
	_archetype = default_archetype if CareerYouthGenerator.ARCHETYPE_ORDER.has(default_archetype) \
		else "any"
	_duration = default_duration if CareerYouthScouting.DURATIONS.has(default_duration) else 6
	if _panel == null:
		return
	_refresh()


func focus_initial() -> void:
	if not _arch_buttons.is_empty():
		var idx := maxi(0, CareerYouthGenerator.ARCHETYPE_ORDER.find(_archetype))
		_arch_buttons[idx].grab_focus()


func selected_archetype() -> String:
	return _archetype


func selected_duration() -> int:
	return _duration


func select_archetype(arch: String) -> void:
	if CareerYouthGenerator.ARCHETYPE_ORDER.has(arch):
		_archetype = arch
		_refresh()


func select_duration(months: int) -> void:
	if CareerYouthScouting.DURATIONS.has(months):
		_duration = months
		_refresh()


func _apply_locale() -> void:
	if _arch_head != null:
		_arch_head.text = UiText.t("career.youth.mission.player_type")
	if _dur_head != null:
		_dur_head.text = UiText.t("career.youth.mission.duration")
	if _panel != null:
		_refresh()


func handle_moved(direction: Vector2i) -> bool:
	if _focus_items.is_empty():
		return false
	var owner := get_viewport().gui_get_focus_owner()
	var idx := _focus_items.find(owner)
	if idx < 0:
		focus_initial()
		return true
	var arch_count := _arch_buttons.size()
	var dur_count := _dur_buttons.size()
	if idx < arch_count:
		if direction == Vector2i.UP:
			_focus_items[maxi(0, idx - 1)].grab_focus()
			return true
		if direction == Vector2i.DOWN:
			_focus_items[mini(arch_count - 1, idx + 1)].grab_focus()
			return true
		if direction == Vector2i.RIGHT:
			_dur_buttons[maxi(0, CareerYouthScouting.DURATIONS.find(_duration))].grab_focus()
			return true
	elif idx < arch_count + dur_count:
		var d_idx := idx - arch_count
		if direction == Vector2i.UP:
			if d_idx > 0:
				_dur_buttons[d_idx - 1].grab_focus()
			return true
		if direction == Vector2i.DOWN:
			if d_idx + 1 < dur_count:
				_dur_buttons[d_idx + 1].grab_focus()
			else:
				_confirm_btn.grab_focus()
			return true
		if direction == Vector2i.LEFT:
			var a_idx := maxi(0, CareerYouthGenerator.ARCHETYPE_ORDER.find(_archetype))
			_arch_buttons[a_idx].grab_focus()
			return true
	else:
		if direction == Vector2i.UP:
			_dur_buttons[-1].grab_focus()
			return true
		if direction == Vector2i.LEFT:
			var a_idx := maxi(0, CareerYouthGenerator.ARCHETYPE_ORDER.find(_archetype))
			_arch_buttons[a_idx].grab_focus()
			return true
	return true


func handle_confirmed() -> bool:
	var owner := get_viewport().gui_get_focus_owner()
	if owner == _confirm_btn:
		confirmed.emit(_archetype, _duration)
		return true
	if owner is CareerPlayerPane.ActionRow:
		var row := owner as CareerPlayerPane.ActionRow
		if _arch_buttons.has(row):
			_archetype = row.id
			_refresh()
			return true
		if _dur_buttons.has(row):
			_duration = int(row.id)
			_refresh()
			return true
	return false


func handle_cancelled() -> bool:
	back_requested.emit()
	return true


func _build() -> void:
	_panel = Panel.new()
	_panel.name = "MissionPanel"
	var box := StyleBoxFlat.new()
	box.bg_color = UiTokens.TILE
	box.shadow_color = UiTokens.SHADOW
	box.shadow_size = 32
	box.shadow_offset = Vector2(0.0, 24.0)
	_panel.add_theme_stylebox_override(&"panel", box)
	add_child(_panel)

	_header_title = Label.new()
	_header_title.add_theme_font_override(&"font", UiTheme.barlow(800))
	_header_title.add_theme_font_size_override(&"font_size", 26)
	_header_title.add_theme_color_override(&"font_color", UiTokens.INK)
	_panel.add_child(_header_title)

	_header_sub = Label.new()
	_header_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_header_sub.add_theme_font_override(&"font", UiTheme.inter(600))
	_header_sub.add_theme_font_size_override(&"font_size", 15)
	_header_sub.add_theme_color_override(&"font_color", UiTokens.INK_2)
	_panel.add_child(_header_sub)

	var left_col := VBoxContainer.new()
	left_col.name = "Archetypes"
	left_col.add_theme_constant_override(&"separation", 4)
	_panel.add_child(left_col)
	_arch_head = Label.new()
	_arch_head.text = UiText.t("career.youth.mission.player_type")
	_arch_head.add_theme_font_override(&"font", UiTheme.inter(700))
	_arch_head.add_theme_font_size_override(&"font_size", 14)
	_arch_head.add_theme_color_override(&"font_color", UiTokens.INK_2)
	left_col.add_child(_arch_head)

	for arch_id in CareerYouthGenerator.ARCHETYPE_ORDER:
		var row := CareerPlayerPane.ActionRow.new()
		row.custom_minimum_size = Vector2(0.0, 44.0)
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		left_col.add_child(row)
		row.pressed.connect(func() -> void:
			_archetype = arch_id
			_refresh())
		_arch_buttons.append(row)

	var right_col := VBoxContainer.new()
	right_col.name = "Duration"
	right_col.add_theme_constant_override(&"separation", 8)
	_panel.add_child(right_col)
	_dur_head = Label.new()
	_dur_head.text = UiText.t("career.youth.mission.duration")
	_dur_head.add_theme_font_override(&"font", UiTheme.inter(700))
	_dur_head.add_theme_font_size_override(&"font_size", 14)
	_dur_head.add_theme_color_override(&"font_color", UiTokens.INK_2)
	right_col.add_child(_dur_head)

	for months in CareerYouthScouting.DURATIONS:
		var row := CareerPlayerPane.ActionRow.new()
		row.custom_minimum_size = Vector2(0.0, 48.0)
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		right_col.add_child(row)
		var m := int(months)
		row.pressed.connect(func() -> void:
			_duration = m
			_refresh())
		_dur_buttons.append(row)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_col.add_child(spacer)

	_confirm_btn = CareerPlayerPane.ActionRow.new()
	_confirm_btn.custom_minimum_size = Vector2(0.0, 52.0)
	_confirm_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_col.add_child(_confirm_btn)
	_confirm_btn.pressed.connect(func() -> void:
		confirmed.emit(_archetype, _duration))

	_focus_items.clear()
	for b in _arch_buttons:
		_focus_items.append(b)
	for b in _dur_buttons:
		_focus_items.append(b)
	_focus_items.append(_confirm_btn)
	_refresh()


func _refresh() -> void:
	_header_title.text = UiText.t("career.youth.mission.setup", {
		"country": UiText.upper(UiText.country(_country_name)),
	})
	_header_sub.text = UiText.t("career.youth.mission.sub", {
		"scout": UiText.upper(str(_scout.get("name", ""))),
		"exp": int(_scout.get("experience", 1)),
		"judg": int(_scout.get("judgement", 1)),
	})
	var sel_key := UiText.t("career.youth.mission.selected")
	for i in range(CareerYouthGenerator.ARCHETYPE_ORDER.size()):
		var aid: String = CareerYouthGenerator.ARCHETYPE_ORDER[i]
		var ak := "career.youth.archetype." + aid
		var atxt := UiText._lookup(UiText.locale(), ak)
		if atxt.is_empty():
			atxt = UiText._lookup(UiText.FALLBACK, ak)
		var alabel := atxt if not atxt.is_empty() else str(CareerYouthGenerator.ARCHETYPE_LABELS.get(aid, aid))
		_arch_buttons[i].setup({
			"id": aid,
			"label": alabel,
			"key": sel_key if aid == _archetype else "",
			"enabled": true,
		})
	for i in range(CareerYouthScouting.DURATIONS.size()):
		var m: int = CareerYouthScouting.DURATIONS[i]
		_dur_buttons[i].setup({
			"id": str(m),
			"label": UiText.t("career.youth.mission.months", {"count": m}),
			"key": sel_key if m == _duration else "",
			"enabled": true,
		})
	_confirm_btn.setup({
		"id": "confirm",
		"label": UiText.t("career.youth.mission.confirm"),
		"key": UiText.t("career.youth.mission.free"),
		"enabled": true,
	})


func _layout() -> void:
	if _panel == null or size.x <= 0.0 or size.y <= 0.0:
		return
	_panel.position = Vector2.ZERO
	_panel.size = size
	_header_title.position = Vector2(PAD, PAD)
	_header_title.size = Vector2(size.x * 0.55, 34.0)
	_header_sub.position = Vector2(size.x * 0.50, PAD + 6.0)
	_header_sub.size = Vector2(size.x * 0.50 - PAD, 26.0)

	var top := PAD + 48.0
	var col_h := maxf(200.0, size.y - top - PAD)
	var left_w := floorf((size.x - PAD * 2.0 - GAP * 2.0) * 0.52)
	var right_w := size.x - PAD * 2.0 - GAP * 2.0 - left_w

	var left_col := _panel.get_node("Archetypes") as Control
	left_col.position = Vector2(PAD, top)
	left_col.size = Vector2(left_w, col_h)

	var right_col := _panel.get_node("Duration") as Control
	right_col.position = Vector2(PAD + left_w + GAP * 2.0, top)
	right_col.size = Vector2(right_w, col_h)
