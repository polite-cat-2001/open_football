extends UiScreen
# First-run language selection screen shown once after boot.tscn when no
# language has been saved in user://settings.cfg yet.

const MAIN_MENU_SCENE := "res://scenes/main_menu.tscn"

@onready var _panel_wrap: Control = $Design/PanelWrap
@onready var _picker: LanguagePickerView = $Design/PanelWrap/LanguagePickerView

var _confirmed := false


func _ready() -> void:
	theme = UiTheme.load_or_build()
	layout_canvas()
	get_viewport().size_changed.connect(layout_canvas)

	var initial := LocaleRegistry.match_os_locale(OS.get_locale())
	_picker.configure(LanguagePickerView.Mode.FIRST_RUN, initial)
	_picker.language_confirmed.connect(_on_language_confirmed)

	var nav := get_node_or_null("/root/UiNav")
	if nav != null:
		nav.moved.connect(_on_nav_moved)
		nav.confirmed.connect(_on_nav_confirmed)
		nav.cancelled.connect(_on_nav_cancelled)

	call_deferred("_drop_scene_loader")


func _exit_tree() -> void:
	var nav := get_node_or_null("/root/UiNav")
	if nav != null:
		if nav.moved.is_connected(_on_nav_moved):
			nav.moved.disconnect(_on_nav_moved)
		if nav.confirmed.is_connected(_on_nav_confirmed):
			nav.confirmed.disconnect(_on_nav_confirmed)
		if nav.cancelled.is_connected(_on_nav_cancelled):
			nav.cancelled.disconnect(_on_nav_cancelled)


func _drop_scene_loader() -> void:
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("end_named", &"scene_load")


func _on_nav_moved(direction: Vector2i) -> void:
	if _confirmed:
		return
	_picker.handle_nav(direction)


func _on_nav_confirmed() -> void:
	if _confirmed:
		return
	_picker.handle_confirm()


func _on_nav_cancelled() -> void:
	if _confirmed:
		return
	_picker.handle_cancel()


func _on_language_confirmed(lang_id: String) -> void:
	if _confirmed:
		return
	_confirmed = true
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null:
		ui_locale.call("set_language", lang_id, true)
	else:
		SettingsStore.set_language(lang_id)
		SettingsStore.save()
	var transition := get_node_or_null("/root/UiTransition")
	if transition != null:
		transition.call("change_scene", MAIN_MENU_SCENE)
	else:
		get_tree().change_scene_to_file(MAIN_MENU_SCENE)
