extends UiScreen
# Join setup on the design system: address + port + name, the shared OSK,
# inline validation, "Connecting..." polling and readable reject reasons.
# Back cancels a pending connection instead of leaving a dead client behind.

const NETWORK_MENU_SCENE := "res://scenes/network_menu.tscn"
const SIDES_SCENE := "res://scenes/network_sides.tscn"

@onready var panel_wrap: Control = $Design/PanelWrap
@onready var breadcrumb: UiBreadcrumb = $Design/PanelWrap/Breadcrumb
@onready var form_panel: PanelContainer = $Design/PanelWrap/FormPanel
@onready var eyebrow_label: Label = $Design/PanelWrap/FormPanel/Content/Eyebrow
@onready var title_label: Label = $Design/PanelWrap/FormPanel/Content/Title
@onready var address_row: UiFormRow = $Design/PanelWrap/FormPanel/Content/AddressRow
@onready var port_row: UiFormRow = $Design/PanelWrap/FormPanel/Content/PortRow
@onready var name_row: UiFormRow = $Design/PanelWrap/FormPanel/Content/NameRow
@onready var connect_row: UiMenuRow = $Design/PanelWrap/FormPanel/Content/ConnectRow
@onready var hints: UiHintsBar = $Design/PanelWrap/Hints
var status_label: Label
var legend: UiLegend
@onready var osk: UiOnScreenKeyboard = $Design/Osk


var _rows: Array = []
var _focus_index := 0
var _osk_row: UiFormRow
var _connecting := false
var _showing_assets_hint := true


func _ready() -> void:
	add_to_group(&"ui_shell")
	panel_wrap.add_to_group(&"ui_transition_target")
	theme = UiTheme.load_or_build()
	_rows = [address_row, port_row, name_row, connect_row]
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
			UiText.t("net.crumb.join"),
		])
	if eyebrow_label != null:
		eyebrow_label.text = UiText.t("net.join.title")
	if title_label != null:
		title_label.text = UiText.t("net.join.heading")
	if address_row != null:
		_set_form_row_locale(address_row, UiText.t("net.field.address"), UiText.t("net.hint.address"))
	if port_row != null:
		_set_form_row_locale(port_row, UiText.t("net.field.port"), UiText.t("net.hint.port"))
	if name_row != null:
		_set_form_row_locale(name_row, UiText.t("net.field.name"), UiText.t("net.hint.name"))
	if connect_row != null:
		_set_menu_row_locale(connect_row, UiText.t("net.join.connect"), UiText.t("net.join.connect_sub"))
	if hints != null:
		hints.setup(_gamepad_hints() if UiNav.using_gamepad() else _keyboard_hints())
		if _showing_assets_hint and not _connecting:
			hints.set_status(_host_assets_status())


func _host_assets_status() -> String:
	var mode := SettingsStore.net_use_host_assets()
	return UiText.t("net.host_assets_status", {
		"mode": UiText.t("net.host_assets.%s" % mode),
	})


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
	var values := NetworkSettings.load_join()
	address_row.set_value(str(values.get("address", NetworkSettings.DEFAULT_JOIN_ADDRESS)))
	port_row.set_value(str(values.get("port", NetworkSettings.DEFAULT_JOIN_PORT)))
	name_row.set_value(str(values.get("name", NetworkSettings.DEFAULT_JOIN_NAME)))


func _connect_rows() -> void:
	address_row.pressed.connect(_open_address)
	port_row.pressed.connect(_open_port)
	name_row.pressed.connect(_open_name)
	connect_row.pressed.connect(_connect)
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
	address_row.grab_focus()
	_focus_index = 0


func _on_row_focused(row: Control) -> void:
	_focus_index = _rows.find(row)


func _on_nav_moved(direction: Vector2i) -> void:
	if _event_modal():
		return
	if _connecting:
		return
	if direction == Vector2i.UP or direction == Vector2i.DOWN:
		_move_focus(-1 if direction == Vector2i.UP else 1)


func _on_nav_confirmed() -> void:
	if _event_modal() or _connecting:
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
	if focus == address_row:
		_open_address()
	elif focus == port_row:
		_open_port()
	elif focus == name_row:
		_open_name()
	elif focus == connect_row:
		_connect()



func _open_address() -> void:
	if _connecting:
		return
	_osk_row = address_row
	osk.open(UiText.t("net.field.address"), address_row.value_text(), NetworkValidation.ADDRESS_MAX,
		NetworkValidation.ADDRESS_CHARS)


func _open_port() -> void:
	if _connecting:
		return
	_osk_row = port_row
	osk.open(UiText.t("net.field.port"), port_row.value_text(), 5, NetworkValidation.PORT_CHARS)


func _open_name() -> void:
	if _connecting:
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


func _connect() -> void:
	if _connecting:
		return
	_clear_errors()
	var address := address_row.value_text().strip_edges()
	var port_text := port_row.value_text().strip_edges()
	var name := name_row.value_text().strip_edges()
	var valid := true
	var addr_err := NetworkValidation.address_error_key(address)
	if not addr_err.is_empty():
		address_row.set_error(UiText.t(addr_err))
		valid = false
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
	if not bool(runtime.net_join(address, port, name)):
		_set_status(runtime.get_last_error(), true)
		return
	NetworkSettings.save_join(address, port, name)
	NetShell.set_join_endpoint(address, port)
	_connecting = true
	_set_status(UiText.t("net.join.connecting", {
		"address": UiText.ltr_isolate(address),
		"port": port,
	}), false)


func _process(_delta: float) -> void:
	if not _connecting:
		return
	var runtime := NetShell.active_runtime(get_tree())
	if runtime == null:
		_finish_connection_error(UiText.t("net.err.connection_closed"))
		return
	var info: Dictionary = runtime.net_lobby()
	var connection := int(info.get("connection", 0))
	if connection == 3 and bool(info.get("accepted", false)):
		_connecting = false
		UiTransition.change_scene(SIDES_SCENE)
		return
	if connection == 0:
		var reason_code := int(info.get("reject_reason", 0))
		var reason := str(info.get("reject_text", ""))
		_finish_connection_error(NetworkValidation.format_reject_reason(reason_code, reason))


func _finish_connection_error(reason: String) -> void:
	_connecting = false
	if NetShell.is_active(get_tree()):
		NetShell.leave(get_tree())
	address_row.set_error(reason)
	_set_status(reason, true)
	address_row.grab_focus()
	_focus_index = 0


func _back() -> void:
	if _connecting:
		_connecting = false
		if NetShell.is_active(get_tree()):
			NetShell.leave(get_tree())
		UiTransition.change_scene(NETWORK_MENU_SCENE)
		return
	if NetShell.is_active(get_tree()):
		NetShell.leave(get_tree())
	UiTransition.change_scene(NETWORK_MENU_SCENE)


func _clear_errors() -> void:
	address_row.set_error("")
	port_row.set_error("")
	name_row.set_error("")


func _set_status(text: String, error: bool) -> void:
	_showing_assets_hint = false
	if hints == null:
		return
	hints.set_status(text, error)


func _keyboard_hints() -> Array:
	return [
		{"keys": ["↑", "↓"], "label": UiText.t("hints.field")},
		{"keys": ["ENTER"], "label": UiText.t("hints.edit_connect")},
		{"keys": ["ESC"], "label": UiText.t("hints.back")},
	]


func _gamepad_hints() -> Array:
	return [
		{"keys": ["D-PAD"], "label": UiText.t("hints.field")},
		{"keys": ["A"], "label": UiText.t("hints.edit_connect")},
		{"keys": ["B"], "label": UiText.t("hints.back")},
	]






