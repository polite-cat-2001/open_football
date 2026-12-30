extends SceneTree
# Geometry and navigation check for the ported main menu. Values are the
# prototype's computed CSS at a 1920x1080 canvas; at 1280x720 the whole design
# surface must scale uniformly by 2/3.
#
# Run:  godot --headless --path . -s res://tests/check_main_menu_layout.gd

const MAIN_MENU := "res://scenes/main_menu.tscn"
const TOLERANCE := 2.0

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _check_close(actual: float, expected: float, message: String) -> void:
	_check(absf(actual - expected) <= TOLERANCE,
		"%s (actual %.2f, expected %.2f)" % [message, actual, expected])


func _check_vec(actual: Vector2, expected: Vector2, message: String) -> void:
	_check_close(actual.x, expected.x, message + ".x")
	_check_close(actual.y, expected.y, message + ".y")


func _frames(count: int) -> void:
	for i in count:
		await process_frame


func _finish() -> void:
	print("== check_main_menu_layout: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	CareerSaveStore.root_override = "user://main_menu_layout_empty_%d" % Time.get_ticks_usec()
	await _check_geometry(Vector2i(1920, 1080), 1.0)
	await _check_geometry(Vector2i(1280, 720), 2.0 / 3.0)
	await _check_navigation()
	await _check_window_scrim()
	var transition := root.get_node_or_null("UiTransition")
	_check(transition != null and transition.instant, "UiTransition is instant in headless")
	_finish()


func _check_geometry(size: Vector2i, scale: float) -> void:
	print("-- geometry @ %dx%d" % [size.x, size.y])
	var viewport := SubViewport.new()
	viewport.size = size
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	root.add_child(viewport)
	var screen: Node = load(MAIN_MENU).instantiate()
	viewport.add_child(screen)
	await _frames(8)
	await create_timer(0.4).timeout

	var design: Control = screen.get_node("Design")
	var panel_wrap: Control = screen.get_node("Design/PanelWrap")
	var tab := screen.get_node("Design/PanelWrap/TabBar") as UiTabBar
	var grid: Control = screen.get_node("Design/PanelWrap/PlayGrid")
	var quick := screen.get_node("Design/PanelWrap/PlayGrid/QuickMatchTile") as BentoTile
	var continued := screen.get_node(
		"Design/PanelWrap/PlayGrid/ContinueCareerTile") as BentoTile
	var career := screen.get_node("Design/PanelWrap/PlayGrid/CareerTile") as BentoTile
	var network := screen.get_node("Design/PanelWrap/PlayGrid/NetworkTile") as BentoTile

	_check_vec(design.scale, Vector2(scale, scale), "design scale")
	_check_vec(design.position, Vector2.ZERO, "design position")
	_check_vec(panel_wrap.position, Vector2(220.0, 157.8), "panel wrap position")
	_check_vec(panel_wrap.size, Vector2(1480.0, 764.4), "panel wrap size")
	_check_vec(tab.position, Vector2.ZERO, "tab bar position")
	_check_vec(tab.size, Vector2(1480.0, 52.0), "tab bar size")
	_check_vec(grid.position, Vector2(0.0, 62.0), "grid position")
	_check_vec(grid.size, Vector2(1480.0, 626.4), "grid size")
	_check_vec(quick.size, Vector2(735.0, 626.4), "hero size")
	_check_vec(quick.position, Vector2(-6.0, 0.0), "hero selected push")
	_check_vec(continued.position, Vector2(745.0, 0.0), "wide tile position")
	_check_vec(continued.size, Vector2(735.0, 308.2), "wide tile size")
	_check_vec(career.position, Vector2(745.0, 318.2), "small tile position")
	_check_vec(career.size, Vector2(362.5, 308.2), "small tile size")
	_check_vec(network.position, Vector2(1117.5, 318.2), "network tile position")
	_check_vec(network.size, Vector2(362.5, 308.2), "network tile size")
	_check(quick.get("_title_label").get_theme_font_size(&"font_size") == 64,
		"hero title is 64px")
	_check(continued.get("_title_label").get_theme_font_size(&"font_size") == 52,
		"wide title is 52px")
	_check(career.get("_title_label").get_theme_font_size(&"font_size") == 44,
		"small title is 44px")
	_check(tab.get_tab_button(0).get_theme_font_size(&"font_size") == 23,
		"tab label is 23px")
	_check(continued.disabled and continued.focus_mode == Control.FOCUS_NONE,
		"Continue Career is disabled and unfocusable without saves")
	_check(not career.disabled and career.focus_mode == Control.FOCUS_ALL,
		"Career is enabled and focusable")
	_check(quick.find_next_valid_focus() == career,
		"focus follows hero -> career when Continue is disabled")

	viewport.queue_free()
	await _frames(1)


func _check_navigation() -> void:
	print("-- navigation")
	var viewport := SubViewport.new()
	viewport.size = Vector2i(1920, 1080)
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	root.add_child(viewport)
	var screen: Node = load(MAIN_MENU).instantiate()
	viewport.add_child(screen)
	await _frames(8)

	var panel_wrap: Control = screen.get_node("Design/PanelWrap")
	var ui_nav := root.get_node("UiNav")
	var tab := screen.get_node("Design/PanelWrap/TabBar") as UiTabBar
	var settings_grid: Control = screen.get_node("Design/PanelWrap/SettingsGrid")
	var settings_screen := screen.get_node("Design/SettingsScreen") as SettingsScreen
	var gameplay := screen.get_node(
		"Design/PanelWrap/SettingsGrid/GameplayTile") as BentoTile
	var audio := screen.get_node(
		"Design/PanelWrap/SettingsGrid/AudioTile") as BentoTile
	var camera := screen.get_node(
		"Design/PanelWrap/SettingsGrid/CameraTile") as BentoTile
	var options := screen.get_node(
		"Design/PanelWrap/SettingsGrid/MatchOptionsTile") as BentoTile
	var language := screen.get_node(
		"Design/PanelWrap/SettingsGrid/LanguageTile") as BentoTile

	_check(tab.get_active_tab() == 0, "starts on the Play tab")
	_joy(JOY_BUTTON_RIGHT_SHOULDER)
	await _frames(4)
	_check(tab.get_active_tab() == 1, "RB switches to Settings")
	_check(settings_grid.visible, "Settings grid is shown")
	_check(settings_grid.get("columns") == 4,
		"eight settings tiles use a 4-column grid")
	_check(settings_grid.get_child_count() == 8,
		"SettingsGrid has all 8 tiles (6 settings + Language + Datapacks)")
	_check(not language.wide, "Language tile uses 1x1 cell (wide == false)")
	_check_vec(language.size, Vector2(362.5, 308.2), "language tile size")
	_check(language.get("_flag_frame") != null and language.get("_flag_frame").visible,
		"Language tile shows full-colour flag frame")
	var datapacks := screen.get_node_or_null(
		"Design/PanelWrap/SettingsGrid/DatapacksTile") as BentoTile
	_check(datapacks != null, "Datapacks tile exists in SettingsGrid")
	if datapacks != null:
		_check(not datapacks.wide, "Datapacks tile uses 1x1 cell (wide == false)")
		_check_vec(datapacks.size, Vector2(362.5, 308.2), "datapacks tile size")

	# Down from the tab bar must land on the first tile, not skip to the bottom row.
	tab.focus_tab(1)
	await _frames(2)
	ui_nav.moved.emit(Vector2i.DOWN)
	await _frames(2)
	_check(viewport.gui_get_focus_owner() == gameplay, "DOWN from tabs focuses Gameplay")
	ui_nav.moved.emit(Vector2i.UP)
	await _frames(2)
	_check(viewport.gui_get_focus_owner() == tab.get_tab_button(1), "UP from the grid focuses the active tab")
	ui_nav.moved.emit(Vector2i.DOWN)
	await _frames(2)

	camera.grab_focus()
	await _frames(2)
	ui_nav.moved.emit(Vector2i.UP)
	await _frames(2)
	_check(viewport.gui_get_focus_owner() == gameplay,
		"UP from Camera focuses Gameplay")
	ui_nav.moved.emit(Vector2i.UP)
	await _frames(2)
	_check(viewport.gui_get_focus_owner() == tab.get_tab_button(1),
		"UP from the top row focuses the active tab")
	gameplay.grab_focus()
	await _frames(2)

	gameplay.pressed.emit()
	await _frames(3)
	_check(settings_screen.visible, "Settings tile opens the real settings screen")
	_check(settings_screen.mode_name() == "gameplay",
		"the tile opens its own page directly")
	_check(settings_screen.size.x > 1000.0 and settings_screen.size.y > 700.0,
		"the settings screen fills the design canvas")
	_check(not panel_wrap.visible,
		"the menu is hidden behind the settings screen")

	_joy(JOY_BUTTON_B)
	await _frames(4)
	_check(not settings_screen.visible, "B closes the settings screen")
	_check(tab.visible and settings_grid.visible, "Settings grid returns after close")
	_check(viewport.gui_get_focus_owner() == gameplay,
		"focus returns to the tile that opened settings")
	_check_vec(panel_wrap.position, Vector2(220.0, 157.8), "panel wrap position restored")
	_check_vec(panel_wrap.size, Vector2(1480.0, 764.4), "panel wrap size restored")

	# Every one of the six tiles opens a real page.
	camera.pressed.emit()
	await _frames(3)
	_check(settings_screen.visible and settings_screen.mode_name() == "camera",
		"Camera tile opens the camera page")
	_joy(JOY_BUTTON_B)
	await _frames(3)
	options.pressed.emit()
	await _frames(3)
	_check(settings_screen.visible and settings_screen.mode_name() == "options",
		"Match Options tile opens the options page")
	_joy(JOY_BUTTON_B)
	await _frames(3)

	# Language tile opens the waving-flag overlay above PanelWrap and blocks Q/E.
	language.grab_focus()
	await _frames(2)
	language.pressed.emit()
	await _frames(3)
	var lang_layer := screen.get_node_or_null("LanguageOverlayLayer") as CanvasLayer
	_check(lang_layer != null and lang_layer.layer == 9,
		"Language tile opens overlay on CanvasLayer layer 9")
	_check(panel_wrap.visible, "PanelWrap stays visible behind language scrim")
	_nav_key(screen, KEY_Q)
	await _frames(2)
	_check(tab.get_active_tab() == 1, "Q is blocked while language overlay is open")
	ui_nav.cancelled.emit()
	await _frames(3)
	_check(screen.get_node_or_null("LanguageOverlayLayer") == null,
		"Cancel closes language overlay")
	_check(viewport.gui_get_focus_owner() == language,
		"focus returns to LanguageTile after closing overlay")

	_joy(JOY_BUTTON_LEFT_SHOULDER)
	await _frames(4)
	_check(tab.get_active_tab() == 0, "LB switches back to Play")

	# The hero spans two rows: Down follows the layout (Career), not the old
	# hand-written neighbour (Continue Career). An edge push pages the tab.
	var quick := screen.get_node("Design/PanelWrap/PlayGrid/QuickMatchTile") as BentoTile
	var career := screen.get_node("Design/PanelWrap/PlayGrid/CareerTile") as BentoTile
	var network := screen.get_node("Design/PanelWrap/PlayGrid/NetworkTile") as BentoTile
	_check(quick.has_focus(), "Play opens on the Quick Match hero")
	ui_nav.moved.emit(Vector2i.DOWN)
	await _frames(2)
	_check(viewport.gui_get_focus_owner() == career,
		"DOWN from the hero reaches Career, not Continue Career")
	ui_nav.moved.emit(Vector2i.RIGHT)
	await _frames(2)
	_check(viewport.gui_get_focus_owner() == network, "RIGHT from Career reaches Network")
	ui_nav.moved.emit(Vector2i.RIGHT)
	await _frames(3)
	_check(tab.get_active_tab() == 1 and viewport.gui_get_focus_owner() == gameplay,
		"RIGHT at the Play edge opens Settings on its top-left tile")
	ui_nav.moved.emit(Vector2i.LEFT)
	await _frames(3)
	_check(tab.get_active_tab() == 0 and viewport.gui_get_focus_owner() == quick,
		"LEFT at the Settings edge opens Play on the hero")

	# Q/E page the tabs here too (they were keyboard-dead in this screen).
	# From the strip the strip keeps focus; from a tile the page's first tile
	# takes it.
	ui_nav.moved.emit(Vector2i.UP)
	await _frames(2)
	_nav_key(screen, KEY_E)
	await _frames(3)
	_check(tab.get_active_tab() == 1
		and viewport.gui_get_focus_owner() == tab.get_tab_button(1),
		"E on the strip pages to Settings")
	_nav_key(screen, KEY_Q)
	await _frames(3)
	_check(tab.get_active_tab() == 0
		and viewport.gui_get_focus_owner() == tab.get_tab_button(0),
		"Q on the strip pages back to Play")
	ui_nav.moved.emit(Vector2i.DOWN)
	await _frames(2)
	_nav_key(screen, KEY_E)
	await _frames(3)
	_check(tab.get_active_tab() == 1 and viewport.gui_get_focus_owner() == gameplay,
		"E from a tile lands on the first tile of the new page")

	# The marker must slide, not snap: re-measuring the bar on every switch
	# used to kill its tween.
	var marker: Control = tab.get("_marker")
	_nav_key(screen, KEY_Q)
	await _frames(1)
	_check(marker.position.x > 1.0, "the tab marker starts travelling")
	await create_timer(0.35).timeout
	_check(absf(marker.position.x) < 0.5, "the tab marker reaches the Play tab")

	viewport.queue_free()
	await _frames(1)


func _check_window_scrim() -> void:
	print("-- full-window settings scrim")
	change_scene_to_file(MAIN_MENU)
	await _frames(6)
	var screen := current_scene
	if screen == null or screen.name != "MainMenu":
		_check(false, "the main menu scene is current")
		return
	var tile: BentoTile = screen.get_node("Design/PanelWrap/SettingsGrid/AudioTile")
	screen.call("_open_settings_page", "audio", tile)
	await _frames(3)
	var scrim := screen.get_node_or_null("WindowScrim") as ColorRect
	_check(scrim != null, "the settings overlay adds a window scrim")
	if scrim != null:
		_check(scrim.size.x > 1000.0 and scrim.size.y > 700.0,
			"the window scrim covers the viewport, not just the design canvas")
		_check(scrim.color.a <= 0.6, "the window scrim is a light dim")
	var settings: SettingsScreen = screen.get_node("Design/SettingsScreen")
	settings.close()
	await _frames(4)
	_check(screen.get_node_or_null("WindowScrim") == null,
		"closing the settings removes the window scrim")


func _nav_key(screen: Node, code: Key) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = true
	screen.call("_input", event)


func _joy(button: int) -> void:
	var event := InputEventJoypadButton.new()
	event.device = 0
	event.button_index = button
	event.pressed = true
	Input.parse_input_event(event)

