extends UiScreen

# Main menu: shared stage + 1920x1080 design surface with the prototype's bento
# menu, driven by the shared UiNav router (keyboard, gamepad, mouse).

const CONTROLLER_SCENE := preload("res://scenes/controller_select.tscn")
const NETWORK_SCENE := preload("res://scenes/network_menu.tscn")
# The runtime is process-wide and its owner lives in the match script; warm it
# through that script instead of duplicating the acquisition here.
const GpfSliceScript := preload("res://scripts/match/gpf_slice.gd")

const PLAY_TAB := 0
const SETTINGS_TAB := 1

enum Zone { GRID, TABS }

@onready var panel_wrap: Control = $Design/PanelWrap
@onready var tab_bar: UiTabBar = $Design/PanelWrap/TabBar
@onready var play_grid: BentoGrid = $Design/PanelWrap/PlayGrid
@onready var settings_grid: BentoGrid = $Design/PanelWrap/SettingsGrid
@onready var hints: UiHintsBar = $Design/PanelWrap/Hints
@onready var settings_screen: SettingsScreen = $Design/SettingsScreen
@onready var quick_tile: BentoTile = $Design/PanelWrap/PlayGrid/QuickMatchTile
@onready var continue_tile: BentoTile = $Design/PanelWrap/PlayGrid/ContinueCareerTile
@onready var career_tile: BentoTile = $Design/PanelWrap/PlayGrid/CareerTile
@onready var network_tile: BentoTile = $Design/PanelWrap/PlayGrid/NetworkTile
@onready var gameplay_tile: BentoTile = $Design/PanelWrap/SettingsGrid/GameplayTile
@onready var controls_tile: BentoTile = $Design/PanelWrap/SettingsGrid/ControlsTile
@onready var graphics_tile: BentoTile = $Design/PanelWrap/SettingsGrid/GraphicsTile
@onready var audio_tile: BentoTile = $Design/PanelWrap/SettingsGrid/AudioTile
@onready var camera_tile: BentoTile = $Design/PanelWrap/SettingsGrid/CameraTile
@onready var options_tile: BentoTile = $Design/PanelWrap/SettingsGrid/MatchOptionsTile

var _zone := Zone.GRID
var _last_tab := PLAY_TAB
var _settings_open := false
var _settings_opener: BentoTile


func _ready() -> void:
	add_to_group(&"ui_shell")
	panel_wrap.add_to_group(&"ui_transition_target")
	theme = UiTheme.load_or_build()
	SettingsStore.apply_graphics_once()
	SettingsStore.apply_audio()
	# The main menu is where the saved match-option defaults enter the shell;
	# the hub's own edits live only in ShellState for that match.
	ShellState.set_match_options(SettingsStore.match_options())

	_setup_grids()
	tab_bar.setup(["PLAY", "SETTINGS"])
	tab_bar.tab_selected.connect(_on_tab_selected)
	tab_bar.bar_focused.connect(_on_bar_focused)
	hints.setup(_keyboard_hints())

	UiNav.moved.connect(_on_nav_moved)
	UiNav.confirmed.connect(_on_nav_confirmed)
	UiNav.cancelled.connect(_on_nav_cancelled)
	UiNav.tab_previous.connect(_on_nav_tab_previous)
	UiNav.tab_next.connect(_on_nav_tab_next)
	UiNav.device_changed.connect(_on_device_changed)

	quick_tile.pressed.connect(_open_scene.bind(CONTROLLER_SCENE))
	network_tile.pressed.connect(_open_scene.bind(NETWORK_SCENE))
	gameplay_tile.pressed.connect(_open_settings_page.bind("gameplay", gameplay_tile))
	controls_tile.pressed.connect(_open_settings_page.bind("controls", controls_tile))
	graphics_tile.pressed.connect(_open_settings_page.bind("graphics", graphics_tile))
	audio_tile.pressed.connect(_open_settings_page.bind("audio", audio_tile))
	camera_tile.pressed.connect(_open_settings_page.bind("camera", camera_tile))
	options_tile.pressed.connect(_open_settings_page.bind("options", options_tile))
	settings_screen.closed.connect(_on_settings_closed)
	settings_screen.match_options_changed.connect(_on_match_option_changed)
	for tile in [quick_tile, continue_tile, career_tile, network_tile,
			gameplay_tile, controls_tile, graphics_tile, audio_tile,
			camera_tile, options_tile]:
		tile.focus_entered.connect(_on_tile_focused)

	_layout()
	get_viewport().size_changed.connect(_layout)
	call_deferred("_focus_initial")
	# One-shot 3D warm-up and runtime init add nodes under the tree root. The
	# root is still busy building this scene during _ready, so both must run
	# deferred; the deferred idle of this frame still precedes the first draw.
	KitPreview3D.prewarm.call_deferred(self)
	_warm_runtime.call_deferred()


func _warm_runtime() -> void:
	if DisplayServer.get_name() == "headless":
		return
	var runtime := GpfSliceScript.acquire_runtime(get_tree())
	if runtime == null or not runtime.is_inside_tree():
		push_warning("MainMenu: original runtime could not be parked")
		return
	if not GpfSliceScript.start_runtime(runtime):
		push_warning("MainMenu: original runtime unavailable: "
			+ str(runtime.get_last_error()))


func _setup_grids() -> void:
	play_grid.add_cell(quick_tile, 1, 1, 2, 2)
	play_grid.add_cell(continue_tile, 3, 1, 2, 1)
	play_grid.add_cell(career_tile, 3, 2, 1, 1)
	play_grid.add_cell(network_tile, 4, 2, 1, 1)

	# Six logical columns, two per tile: three tiles per row.
	settings_grid.columns = 6
	settings_grid.add_cell(gameplay_tile, 1, 1, 2, 1)
	settings_grid.add_cell(controls_tile, 3, 1, 2, 1)
	settings_grid.add_cell(graphics_tile, 5, 1, 2, 1)
	settings_grid.add_cell(audio_tile, 1, 2, 2, 1)
	settings_grid.add_cell(camera_tile, 3, 2, 2, 1)
	settings_grid.add_cell(options_tile, 5, 2, 2, 1)


func _layout() -> void:
	if layout_canvas() <= 0.0:
		return
	_apply_view_state()


func _apply_view_state() -> void:
	var active_tab := tab_bar.get_active_tab()
	tab_bar.visible = true
	play_grid.visible = active_tab == PLAY_TAB
	settings_grid.visible = active_tab == SETTINGS_TAB

	var hints_height := hints.height()
	var panel_x := (UiTokens.DESIGN_SIZE.x - UiTokens.PANEL_W) * 0.5
	var total_height := UiTokens.TAB_H + UiTokens.GAP + UiTokens.GRID_H \
		+ UiTokens.HINTS_GAP + hints_height
	var top := (UiTokens.DESIGN_SIZE.y - total_height) * 0.5
	panel_wrap.position = Vector2(panel_x, top)
	panel_wrap.size = Vector2(UiTokens.PANEL_W, total_height)

	tab_bar.position = Vector2.ZERO
	tab_bar.size = Vector2(UiTokens.PANEL_W, UiTokens.TAB_H)
	tab_bar.refresh_layout()

	var grid_position := Vector2(0.0, UiTokens.TAB_H + UiTokens.GAP)
	var grid_size := Vector2(UiTokens.PANEL_W, UiTokens.GRID_H)
	play_grid.position = grid_position
	play_grid.size = grid_size
	settings_grid.position = grid_position
	settings_grid.size = grid_size

	hints.position = Vector2(0.0, grid_position.y + UiTokens.GRID_H + UiTokens.HINTS_GAP)
	hints.size = Vector2(UiTokens.PANEL_W, hints_height)
	_update_focus_chain()


func _focus_initial() -> void:
	tab_bar.select_tab(PLAY_TAB, false)
	_apply_view_state()
	quick_tile.grab_focus()
	_zone = Zone.GRID


func _settings_tiles() -> Array:
	return [gameplay_tile, controls_tile, graphics_tile,
		audio_tile, camera_tile, options_tile]


func _update_focus_chain() -> void:
	var tab_play := tab_bar.get_tab_button(PLAY_TAB)
	var tab_settings := tab_bar.get_tab_button(SETTINGS_TAB)
	if tab_play == null or tab_settings == null:
		return

	tab_play.focus_next = tab_play.get_path_to(tab_settings)
	tab_play.focus_neighbor_right = tab_play.get_path_to(tab_settings)
	tab_settings.focus_neighbor_left = tab_settings.get_path_to(tab_play)

	if tab_bar.get_active_tab() == PLAY_TAB:
		tab_settings.focus_next = tab_settings.get_path_to(quick_tile)
		tab_play.focus_neighbor_bottom = tab_play.get_path_to(quick_tile)
		tab_settings.focus_neighbor_bottom = tab_settings.get_path_to(quick_tile)
		quick_tile.focus_next = quick_tile.get_path_to(network_tile)
		quick_tile.focus_neighbor_right = quick_tile.get_path_to(network_tile)
		quick_tile.focus_neighbor_top = quick_tile.get_path_to(tab_play)
		network_tile.focus_next = network_tile.get_path_to(tab_play)
		network_tile.focus_neighbor_left = network_tile.get_path_to(quick_tile)
		network_tile.focus_neighbor_top = network_tile.get_path_to(tab_play)
		return

	var tiles := _settings_tiles()
	tab_settings.focus_next = tab_settings.get_path_to(tiles[0])
	tab_play.focus_neighbor_bottom = tab_play.get_path_to(tiles[0])
	tab_settings.focus_neighbor_bottom = tab_settings.get_path_to(tiles[0])
	for index in tiles.size():
		var tile: BentoTile = tiles[index]
		tile.focus_next = tile.get_path_to(tiles[index + 1]
			if index + 1 < tiles.size() else tab_play)
		var column := index % 3
		if column > 0:
			tile.focus_neighbor_left = tile.get_path_to(tiles[index - 1])
		if column < 2:
			tile.focus_neighbor_right = tile.get_path_to(tiles[index + 1])
		if index >= 3:
			tile.focus_neighbor_top = tile.get_path_to(tiles[index - 3])
		else:
			tile.focus_neighbor_top = tile.get_path_to(tab_settings)
		if index < 3:
			tile.focus_neighbor_bottom = tile.get_path_to(tiles[index + 3])


func _on_nav_moved(direction: Vector2i) -> void:
	if _settings_open:
		settings_screen.handle_nav(direction)
		return
	if _zone == Zone.TABS:
		if direction == Vector2i.LEFT:
			_switch_tab(-1)
		elif direction == Vector2i.RIGHT:
			_switch_tab(1)
		elif direction == Vector2i.DOWN:
			_focus_first_tile()
		return

	_move_in_grid(direction)


func _focus_active_tab() -> void:
	tab_bar.focus_tab(tab_bar.get_active_tab())
	_zone = Zone.TABS


func _move_in_grid(direction: Vector2i) -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if tab_bar.get_active_tab() == PLAY_TAB:
		if focus == quick_tile:
			if direction == Vector2i.UP:
				_focus_active_tab()
			elif direction == Vector2i.RIGHT or direction == Vector2i.DOWN:
				network_tile.grab_focus()
		elif focus == network_tile:
			if direction == Vector2i.UP or direction == Vector2i.LEFT:
				quick_tile.grab_focus()
		else:
			quick_tile.grab_focus()
		return

	var tiles := _settings_tiles()
	var index := tiles.find(focus)
	if index == -1:
		tiles[0].grab_focus()
		return
	var target := index
	if direction == Vector2i.LEFT and index % 3 > 0:
		target = index - 1
	elif direction == Vector2i.RIGHT and index % 3 < 2:
		target = index + 1
	elif direction == Vector2i.UP and index >= 3:
		target = index - 3
	elif direction == Vector2i.UP:
		_focus_active_tab()
		return
	elif direction == Vector2i.DOWN and index < 3:
		target = index + 3
	if target != index:
		tiles[target].grab_focus()


func _on_nav_confirmed() -> void:
	if _settings_open:
		settings_screen.handle_confirm()
		return
	if _zone == Zone.TABS:
		_focus_first_tile()
		return
	var focus := get_viewport().gui_get_focus_owner()
	if focus is BaseButton and not (focus as BaseButton).disabled:
		(focus as BaseButton).pressed.emit()


func _on_nav_cancelled() -> void:
	if _settings_open:
		settings_screen.handle_cancel()
		return


func _on_nav_tab_previous() -> void:
	if not _settings_open:
		_switch_tab(-1)


func _on_nav_tab_next() -> void:
	if not _settings_open:
		_switch_tab(1)


func _switch_tab(delta: int) -> void:
	var count := 2
	var next := posmod(tab_bar.get_active_tab() + delta, count)
	tab_bar.select_tab(next)
	if _zone == Zone.TABS:
		tab_bar.focus_tab(next)
	else:
		_focus_first_tile()


func _focus_first_tile() -> void:
	if tab_bar.get_active_tab() == PLAY_TAB:
		quick_tile.grab_focus()
	else:
		gameplay_tile.grab_focus()
	_zone = Zone.GRID


func _on_tab_selected(index: int) -> void:
	var direction := signi(index - _last_tab)
	_last_tab = index
	_apply_view_state()
	if _zone == Zone.GRID:
		_focus_first_tile()
	if direction != 0:
		var grid := play_grid if index == PLAY_TAB else settings_grid
		grid.play_entrance(direction)


func _on_bar_focused() -> void:
	_zone = Zone.TABS


func _on_tile_focused() -> void:
	_zone = Zone.GRID


func _open_settings_page(page: String, tile: BentoTile) -> void:
	if _settings_open:
		return
	_settings_open = true
	_settings_opener = tile
	panel_wrap.visible = false
	var context := {
		"runtime": get_tree().get_first_node_in_group(&"gpf_runtime"),
		"side_select_available": false,
		"close_on_cancel": true,
		"animate_close": true,
	}
	if page == "options":
		var options := SettingsStore.match_options()
		context["options"] = {
			"difficulty": float(options["difficulty"]),
			"duration": float(options["duration"]),
			"editable": true,
		}
	settings_screen.open(context, page)
	settings_screen.modulate.a = 1.0
	settings_screen.scale = Vector2.ONE
	var transition := get_node_or_null("/root/UiTransition")
	if transition != null:
		transition.show_target(settings_screen)


func _on_settings_closed() -> void:
	if not _settings_open:
		return
	_settings_open = false
	var transition := get_node_or_null("/root/UiTransition")
	if transition != null:
		transition.hide_target(settings_screen, _finish_settings_close)
	else:
		_finish_settings_close()


func _finish_settings_close() -> void:
	settings_screen.dismiss()
	settings_screen.visible = false
	panel_wrap.visible = true
	_apply_view_state()
	if _settings_opener != null:
		_settings_opener.grab_focus()
		_settings_opener = null
	_zone = Zone.GRID


func _on_match_option_changed(field: String, value: float) -> void:
	SettingsStore.set_match_option(field, value)
	# The shell's per-match copy follows the main-menu default until the hub
	# edits it for a single match.
	ShellState.set_match_options(SettingsStore.match_options())


func _input(event: InputEvent) -> void:
	if not _settings_open or not settings_screen.is_capturing():
		return
	var captured := false
	if event is InputEventKey:
		captured = settings_screen.handle_key(event as InputEventKey)
	elif event is InputEventJoypadButton:
		captured = settings_screen.handle_joy(event as InputEventJoypadButton)
	elif event is InputEventJoypadMotion:
		captured = settings_screen.handle_motion(event as InputEventJoypadMotion)
	if captured:
		get_viewport().set_input_as_handled()


func _on_device_changed(gamepad: bool) -> void:
	hints.setup(_gamepad_hints() if gamepad else _keyboard_hints())
	_apply_view_state()


func _keyboard_hints() -> Array:
	return [
		{"keys": ["←", "↑", "↓", "→"], "label": "move"},
		{"keys": ["ENTER"], "label": "select"},
		{"keys": ["ESC"], "label": "back"},
	]


func _gamepad_hints() -> Array:
	return [
		{"keys": ["D-PAD"], "label": "move"},
		{"keys": ["A"], "label": "select"},
		{"keys": ["B"], "label": "back"},
		{"keys": ["LB/RB"], "label": "tabs"},
	]


func _open_scene(scene: PackedScene) -> void:
	UiTransition.change_scene_packed(scene)
