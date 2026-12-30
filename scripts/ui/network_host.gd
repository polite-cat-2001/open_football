extends UiScreen
# Host setup on the design system: port + name form, the shared OSK, inline
# errors and the real NetServer entry point. Values are remembered between
# launches by NetworkSettings after a successful bind.

const NETWORK_MENU_SCENE := "res://scenes/network_menu.tscn"
const SIDES_SCENE := "res://scenes/network_sides.tscn"
const CAREER_HUB_SCENE := "res://scenes/career_hub.tscn"

@onready var panel_wrap: Control = $Design/PanelWrap
@onready var breadcrumb: UiBreadcrumb = $Design/PanelWrap/Breadcrumb
@onready var form_panel: PanelContainer = $Design/PanelWrap/FormPanel
@onready var eyebrow_label: Label = $Design/PanelWrap/FormPanel/Content/Eyebrow
@onready var title_label: Label = $Design/PanelWrap/FormPanel/Content/Title
@onready var port_row: UiFormRow = $Design/PanelWrap/FormPanel/Content/PortRow
@onready var name_row: UiFormRow = $Design/PanelWrap/FormPanel/Content/NameRow
@onready var open_row: UiMenuRow = $Design/PanelWrap/FormPanel/Content/OpenRow
@onready var hints: UiHintsBar = $Design/PanelWrap/Hints
var status_label: Label
var legend: UiLegend
@onready var osk: UiOnScreenKeyboard = $Design/Osk

var _rows: Array = []
var _focus_index := 0
var _osk_row: UiFormRow
var _busy := false


func _ready() -> void:
	add_to_group(&"ui_shell")
	panel_wrap.add_to_group(&"ui_transition_target")
	theme = UiTheme.load_or_build()
	_rows = [port_row, name_row, open_row]
	status_label = hints.status_label
	legend = hints.legend
	_load_values()
	_connect_rows()
	osk.applied.connect(_on_osk_applied)
	osk.closed.connect(_on_osk_closed)
	_connect_nav()
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed"):
		ui_locale.locale_changed.connect(_on_locale_changed)
	_apply_locale()
	_layout()
	get_viewport().size_changed.connect(_layout)
	theme_changed.connect(_layout)
	resized.connect(_layout)
	if DisplayServer.get_name() != "headless":
		for path in [SIDES_SCENE, NETWORK_MENU_SCENE]:
			ResourceLoader.load_threaded_request(path, "PackedScene")
	call_deferred("_focus_initial")


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)
	for path in [SIDES_SCENE, NETWORK_MENU_SCENE]:
		if ResourceLoader.load_threaded_get_status(path) \
				== ResourceLoader.THREAD_LOAD_LOADED:
			ResourceLoader.load_threaded_get(path)


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	if breadcrumb != null:
		breadcrumb.set_items([
			UiText.t("menu.tab.play"),
			UiText.t("net.crumb.network"),
			UiText.t("net.crumb.host"),
		])
	if eyebrow_label != null:
		eyebrow_label.text = UiText.t("net.host.title")
	if title_label != null:
		title_label.text = UiText.t("net.host.heading")
	if port_row != null:
		_set_form_row_locale(port_row, UiText.t("net.field.port"), UiText.t("net.hint.port"))
	if name_row != null:
		_set_form_row_locale(name_row, UiText.t("net.field.name"), UiText.t("net.hint.name"))
	if open_row != null:
		_set_menu_row_locale(open_row, UiText.t("net.host.open_lobby"), UiText.t("net.host.open_lobby_sub"))
	if hints != null:
		hints.setup(_gamepad_hints() if UiNav.using_gamepad() else _keyboard_hints())


func _set_form_row_locale(row: UiFormRow, title_str: String, hint_str: String) -> void:
	row.field_title = title_str
	var lbl := row.get_node_or_null("Title") as Label
	if lbl != null:
		lbl.text = title_str
	row.set_hint(hint_str)


func _set_menu_row_locale(row: UiMenuRow, title_str: String, sub_str: String) -> void:
	row.title_text = title_str
	row.sub_text = sub_str
	for child in row.get_children():
		if child is Label:
			var lbl := child as Label
			if lbl.theme_type_variation == &"RowTitle":
				lbl.text = title_str
			elif lbl.theme_type_variation == &"RowSub":
				lbl.text = sub_str
				lbl.visible = not sub_str.is_empty()
	if row.is_node_ready():
		row.call("_layout_content")


func _load_values() -> void:
	var values := NetworkSettings.load_host()
	port_row.set_value(str(values.get("port", NetworkSettings.DEFAULT_HOST_PORT)))
	name_row.set_value(str(values.get("name", NetworkSettings.DEFAULT_HOST_NAME)))


func _connect_rows() -> void:
	port_row.pressed.connect(_open_port)
	name_row.pressed.connect(_open_name)
	open_row.pressed.connect(_open_lobby)
	for row in _rows:

		row.focus_entered.connect(_on_row_focused.bind(row))


func _connect_nav() -> void:
	UiNav.moved.connect(_on_nav_moved)
	UiNav.confirmed.connect(_on_nav_confirmed)
	UiNav.cancelled.connect(_on_nav_cancelled)
	UiNav.device_changed.connect(_on_device_changed)


func _layout() -> void:
	if layout_canvas() <= 0.0:
		return
	var hints_height := hints.height()
	var panel_height := form_panel.get_combined_minimum_size().y
	var total := UiTokens.TAB_H + UiTokens.FORM_BREADCRUMB_GAP + panel_height \
		+ UiTokens.HINTS_GAP + hints_height

	panel_wrap.position = Vector2(
		(UiTokens.DESIGN_SIZE.x - UiTokens.PANEL_W) * 0.5,
		(UiTokens.DESIGN_SIZE.y - total) * 0.5
	)
	panel_wrap.size = Vector2(UiTokens.PANEL_W, total)
	var panel_x := (UiTokens.PANEL_W - UiTokens.FORM_PANEL_W) * 0.5
	breadcrumb.position = Vector2(panel_x, 0.0)
	form_panel.position = Vector2(panel_x, UiTokens.TAB_H + UiTokens.FORM_BREADCRUMB_GAP)
	form_panel.size = Vector2(UiTokens.FORM_PANEL_W, panel_height)
	var hints_y := UiTokens.TAB_H + UiTokens.FORM_BREADCRUMB_GAP + panel_height \
		+ UiTokens.HINTS_GAP
	hints.position = Vector2(panel_x, hints_y)
	hints.size = Vector2(UiTokens.FORM_PANEL_W, hints_height)



func _focus_initial() -> void:
	port_row.grab_focus()
	_focus_index = 0


func _on_row_focused(row: Control) -> void:
	_focus_index = _rows.find(row)


func _on_nav_moved(direction: Vector2i) -> void:
	if _event_modal():
		return
	if direction == Vector2i.UP or direction == Vector2i.DOWN:
		_move_focus(-1 if direction == Vector2i.UP else 1)


func _on_nav_confirmed() -> void:
	if _event_modal():
		return
	_activate_focused()


func _on_nav_cancelled() -> void:
	if _event_modal():
		return
	_back()


func _on_device_changed(_gamepad: bool) -> void:
	hints.setup(_gamepad_hints() if UiNav.using_gamepad() else _keyboard_hints())


func _event_modal() -> bool:
	return UiNav.event_was_modal() or UiNav.is_modal() or osk.is_open()


func _move_focus(delta: int) -> void:
	if _rows.is_empty():
		return
	_focus_index = posmod(_focus_index + delta, _rows.size())
	_rows[_focus_index].grab_focus()


func _activate_focused() -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if focus == null:
		focus = _rows[_focus_index]
	if focus == port_row:
		_open_port()
	elif focus == name_row:
		_open_name()
	elif focus == open_row:
		_open_lobby()



func _open_port() -> void:
	if _busy:
		return
	_osk_row = port_row
	osk.open(UiText.t("net.field.port"), port_row.value_text(), 5, NetworkValidation.PORT_CHARS)


func _open_name() -> void:
	if _busy:
		return
	_osk_row = name_row
	osk.open(UiText.t("net.field.name"), name_row.value_text(), NetworkValidation.NAME_MAX,
		NetworkValidation.NAME_CHARS)


func _on_osk_applied(text: String) -> void:
	if _osk_row != null:
		_osk_row.set_value(text)
		_osk_row.set_error("")
		_osk_row.grab_focus()
	_osk_row = null


func _on_osk_closed() -> void:
	if _osk_row != null:
		_osk_row.grab_focus()
	_osk_row = null


func _open_lobby() -> void:
	if _busy:
		return
	_clear_errors()
	var port_text := port_row.value_text().strip_edges()
	var name := name_row.value_text().strip_edges()
	var valid := true
	var port_err := NetworkValidation.port_error_key(port_text)
	if not port_err.is_empty():
		port_row.set_error(UiText.t(port_err))
		valid = false
	var name_err := NetworkValidation.name_error_key(name)
	if not name_err.is_empty():
		name_row.set_error(UiText.t(name_err))
		valid = false
	if not valid:
		_set_status(UiText.t("net.err.check_fields"), true)
		return

	var port := int(port_text)
	var runtime := NetShell.runtime(get_tree())
	if runtime == null:
		_set_status(UiText.t("net.err.runtime_unavailable"), true)
		return
	if bool(runtime.is_net_active()):
		runtime.net_leave()
	_busy = true
	_set_status(UiText.t("net.host.opening_lobby"), false)
	if not bool(runtime.net_host(port, name)):
		_busy = false
		port_row.set_error(UiText.t("net.err.port_unavailable"))
		_set_status(UiText.t("net.err.bind_failed", {
			"port": port,
			"error": str(runtime.get_last_error()),
		}), true)
		port_row.grab_focus()
		_focus_index = 0
		return
	if _is_career_host():
		if not _publish_career_lobby(runtime):
			runtime.net_leave()
			_busy = false
			port_row.grab_focus()
			_focus_index = 0
			return
	NetShell.set_lobby_datapack(get_tree(), PatchRegistry.active_database_id(),
		PatchRegistry.active_database_hash(), NetShell.host_has_custom_visuals())
	NetworkSettings.save_host(port, name)
	NetShell.set_host_port(port)
	UiTransition.change_scene(SIDES_SCENE)


func _is_career_host() -> bool:
	return not CareerSession.pending_match.is_empty() \
		and str(CareerSession.pending_match.get("mode", "")) == "online_host" \
		and CareerSession.career != null


func _publish_career_lobby(runtime: Node) -> bool:
	var ctx := CareerSession.pending_match
	var opts := CareerSession.career.match_settings()
	var catalog := CareerSession.catalog
	if catalog == null:
		catalog = TeamCatalog.shared()
		catalog.load_data_root()
	var builder := MatchPackage.new()
	var pkg := builder.build_from_career(catalog, CareerSession.career, ctx, {}, opts, {})
	if pkg.is_empty():
		_set_status(builder.error if not builder.error.is_empty() else UiText.t("net.err.career_package_failed"), true)
		return false
	var payload_json := CareerPayloadCodec.encode(pkg)
	if payload_json.is_empty():
		_set_status(CareerPayloadCodec.last_error if not CareerPayloadCodec.last_error.is_empty() else UiText.t("net.err.career_payload_encode"), true)
		return false
	var home_team: Dictionary = ctx.get("home_team", {})
	var away_team: Dictionary = ctx.get("away_team", {})
	var home_id := int(home_team.get("id", home_team.get("database_id", 0)))
	var away_id := int(away_team.get("id", away_team.get("database_id", 0)))
	var difficulty := float(opts.get("difficulty", 0.8))
	var duration := float(opts.get("duration", MatchPackage.DEFAULT_DURATION))
	if not bool(runtime.net_set_career_payload(payload_json, home_id, away_id, difficulty, duration)):
		_set_status(String(runtime.get_last_error()), true)
		return false
	# Default the career host to their own club's side (Home = 0, Away = 1).
	var own_net_side := 1 if str(ctx.get("own_side", "home")) == "away" else 0
	runtime.net_action("set_side", own_net_side, 0, 0)
	ShellState.set_teams(home_team, away_team)
	ShellState.set_match_options(opts)
	return true


func _back() -> void:
	if _busy:
		return
	if NetShell.is_active(get_tree()):
		NetShell.leave(get_tree())
	if _is_career_host() or not CareerSession.pending_match.is_empty():
		CareerSession.clear_pending_match()
		UiTransition.change_scene_loading(CAREER_HUB_SCENE)
		return
	UiTransition.change_scene(NETWORK_MENU_SCENE)


func _clear_errors() -> void:
	port_row.set_error("")
	name_row.set_error("")


func _set_status(text: String, error: bool) -> void:
	if hints == null:
		return
	hints.set_status(text, error)


func _keyboard_hints() -> Array:
	return [
		{"keys": ["↑", "↓"], "label": UiText.t("hints.field")},
		{"keys": ["ENTER"], "label": UiText.t("hints.edit_open")},
		{"keys": ["ESC"], "label": UiText.t("hints.back")},
	]


func _gamepad_hints() -> Array:
	return [
		{"keys": ["D-PAD"], "label": UiText.t("hints.field")},
		{"keys": ["A"], "label": UiText.t("hints.edit_open")},
		{"keys": ["B"], "label": UiText.t("hints.back")},
	]





