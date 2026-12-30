extends UiScreen

# Main menu: shared stage + 1920x1080 design surface with the prototype's bento
# menu, driven by the shared UiNav router (keyboard, gamepad, mouse).

const CONTROLLER_SCENE := preload("res://scenes/controller_select.tscn")
const NETWORK_SCENE := preload("res://scenes/network_menu.tscn")
const CAREER_START_SCENE := "res://scenes/career_start.tscn"
const CAREER_HUB_SCENE := "res://scenes/career_hub.tscn"
# The runtime is process-wide and its owner lives in the match script; warm it
# through that script instead of duplicating the acquisition here.
const GpfSliceScript := preload("res://scripts/match/gpf_slice.gd")

const PLAY_TAB := 0
const SETTINGS_TAB := 1
const FocusGrid := preload("res://scripts/ui/ui_focus_grid.gd")
const UI_MODAL := preload("res://scripts/ui/ui_modal.gd")

enum Zone { GRID, TABS }

@onready var panel_wrap: Control = $Design/PanelWrap
@onready var tab_bar: UiTabBar = $Design/PanelWrap/TabBar
@onready var play_grid: BentoGrid = $Design/PanelWrap/PlayGrid
@onready var settings_grid: BentoGrid = $Design/PanelWrap/SettingsGrid
@onready var hints: UiHintsBar = $Design/PanelWrap/Hints
@onready var settings_screen: SettingsScreen = $Design/SettingsScreen
@onready var patch_manager: PatchManagerView = $Design/PatchManagerView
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
@onready var language_tile: BentoTile = $Design/PanelWrap/SettingsGrid/LanguageTile
@onready var datapacks_tile: BentoTile = $Design/PanelWrap/SettingsGrid/DatapacksTile

var _zone := Zone.GRID
var _last_tab := PLAY_TAB
var _settings_open := false
var _patch_manager_open := false
var _settings_opener: BentoTile
var _language_open := false
var _language_picker: LanguagePickerView = null
var _latest_career_id := ""
var _latest_career_meta: Dictionary = {}
var _latest_career_compat: Dictionary = {}
var _compat_modal
var _career_store: CareerSaveStore
var _career_catalog: TeamCatalog
var _continue_state: Dictionary = {"kind": "empty"}


func _ready() -> void:
	add_to_group(&"ui_shell")
	panel_wrap.add_to_group(&"ui_transition_target")
	theme = UiTheme.load_or_build()
	SettingsStore.apply_graphics_once()
	SettingsStore.apply_audio()
	# The main menu is where the saved match-option defaults enter the shell;
	# the hub's own edits live only in ShellState for that match.
	ShellState.set_match_options(SettingsStore.match_options())
	var music := get_node_or_null("/root/UiMusic")
	if music != null and music.has_method("start_if_needed"):
		music.call("start_if_needed")

	_refresh_career()
	# Compile UI screens one script per frame when booted directly into MainMenu;
	# skipped automatically when BootScreen already warmed CareerWarmup.ALL.
	CareerWarmup.start(self, CareerWarmup.ALL)
	_setup_grids()
	tab_bar.setup([UiText.t("menu.tab.play"), UiText.t("menu.tab.settings")])
	tab_bar.tab_selected.connect(_on_tab_selected)
	tab_bar.bar_focused.connect(_on_bar_focused)
	hints.setup(_gamepad_hints() if UiNav.using_gamepad() else _keyboard_hints())

	UiNav.moved.connect(_on_nav_moved)
	UiNav.confirmed.connect(_on_nav_confirmed)
	UiNav.cancelled.connect(_on_nav_cancelled)
	UiNav.tab_previous.connect(_on_nav_tab_previous)
	UiNav.tab_next.connect(_on_nav_tab_next)
	UiNav.device_changed.connect(_on_device_changed)

	quick_tile.pressed.connect(_open_scene.bind(CONTROLLER_SCENE))
	network_tile.pressed.connect(_open_scene.bind(NETWORK_SCENE))
	career_tile.pressed.connect(_open_scene.bind(CAREER_START_SCENE))
	continue_tile.pressed.connect(_continue_career)
	gameplay_tile.pressed.connect(_open_settings_page.bind("gameplay", gameplay_tile))
	controls_tile.pressed.connect(_open_settings_page.bind("controls", controls_tile))
	graphics_tile.pressed.connect(_open_settings_page.bind("graphics", graphics_tile))
	audio_tile.pressed.connect(_open_settings_page.bind("audio", audio_tile))
	camera_tile.pressed.connect(_open_settings_page.bind("camera", camera_tile))
	options_tile.pressed.connect(_open_settings_page.bind("options", options_tile))
	language_tile.pressed.connect(_open_language_overlay)
	datapacks_tile.pressed.connect(_open_patch_manager)
	settings_screen.closed.connect(_on_settings_closed)
	settings_screen.match_options_changed.connect(_on_match_option_changed)
	patch_manager.closed.connect(_on_patch_manager_closed)
	for tile in [quick_tile, continue_tile, career_tile, network_tile,
			gameplay_tile, controls_tile, graphics_tile, audio_tile,
			camera_tile, options_tile, language_tile, datapacks_tile]:
		tile.focus_entered.connect(_on_tile_focused)

	_compat_modal = UI_MODAL.new()
	_compat_modal.name = "CompatModal"
	add_child(_compat_modal)
	_compat_modal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_compat_modal.action_chosen.connect(_on_compat_action)
	_compat_modal.closed.connect(_on_compat_closed)
	if not PatchRegistry.shared().patches_reloaded.is_connected(_on_patches_reloaded):
		PatchRegistry.shared().patches_reloaded.connect(_on_patches_reloaded)

	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed"):
		ui_locale.locale_changed.connect(_on_locale_changed)
	_apply_locale()

	_layout()
	get_viewport().size_changed.connect(_layout)
	call_deferred("_focus_initial")
	# One-shot 3D warm-up and runtime init add nodes under the tree root. The
	# root is still busy building this scene during _ready, so both must run
	# deferred; the deferred idle of this frame still precedes the first draw.
	KitPreview3D.prewarm.call_deferred(self)
	_warm_runtime.call_deferred()
	_drop_scene_loader()


func _exit_tree() -> void:
	if PatchRegistry.shared().patches_reloaded.is_connected(_on_patches_reloaded):
		PatchRegistry.shared().patches_reloaded.disconnect(_on_patches_reloaded)
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)
	if _language_picker != null and is_instance_valid(_language_picker):
		_language_picker.close_immediate()
	_language_picker = null
	_language_open = false


func _on_patches_reloaded(_rev: int) -> void:
	_refresh_career()


func _drop_scene_loader() -> void:
	var busy := get_node_or_null("/root/UiBusy")
	if busy == null or not bool(busy.call("has_named", &"scene_load")):
		return
	if DisplayServer.get_name() == "headless":
		busy.call("end_named", &"scene_load")
		return
	call_deferred("_drop_scene_loader_deferred")


func _drop_scene_loader_deferred() -> void:
	await get_tree().process_frame
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("end_named", &"scene_load")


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

	# 4x2 grid (matches SettingsScreen): all 8 1x1 tiles.
	settings_grid.columns = 4
	settings_grid.rows = 2
	settings_grid.add_cell(gameplay_tile, 1, 1, 1, 1)
	settings_grid.add_cell(controls_tile, 2, 1, 1, 1)
	settings_grid.add_cell(graphics_tile, 3, 1, 1, 1)
	settings_grid.add_cell(audio_tile, 4, 1, 1, 1)
	settings_grid.add_cell(camera_tile, 1, 2, 1, 1)
	settings_grid.add_cell(options_tile, 2, 2, 1, 1)
	settings_grid.add_cell(language_tile, 3, 2, 1, 1)
	settings_grid.add_cell(datapacks_tile, 4, 2, 1, 1)


func _layout() -> void:
	if layout_canvas() <= 0.0:
		return
	_apply_view_state()
	# Only a real layout change re-measures the tabs; doing it on every tab
	# switch snapped the sliding marker instead of animating it.
	tab_bar.refresh_layout()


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

	var grid_position := Vector2(0.0, UiTokens.TAB_H + UiTokens.GAP)
	var grid_size := Vector2(UiTokens.PANEL_W, UiTokens.GRID_H)
	play_grid.position = grid_position
	play_grid.size = grid_size
	settings_grid.position = grid_position
	settings_grid.size = grid_size

	hints.position = Vector2(0.0, grid_position.y + UiTokens.GRID_H + UiTokens.HINTS_GAP)
	hints.size = Vector2(UiTokens.PANEL_W, hints_height)


func _focus_initial() -> void:
	tab_bar.select_tab(PLAY_TAB, false)
	_apply_view_state()
	quick_tile.grab_focus()
	_zone = Zone.GRID



func _on_nav_moved(direction: Vector2i) -> void:
	if _compat_modal != null and _compat_modal.is_open():
		_compat_modal.move_focus(direction)
		return
	if _language_open:
		if _language_picker != null:
			_language_picker.handle_nav(direction)
		return
	if _patch_manager_open:
		patch_manager.handle_nav(direction)
		return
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
	var neighbour := _focus_grid_neighbour(direction)
	if neighbour != null:
		neighbour.grab_focus()
		return
	if direction == Vector2i.UP:
		_focus_active_tab()
	elif direction == Vector2i.LEFT or direction == Vector2i.RIGHT:
		# Focus was on a tile, so the new page opens on its top-left tile.
		_switch_tab(-1 if direction == Vector2i.LEFT else 1)


# Nearest focusable tile in the pushed direction, measured on the real rects:
# the hero spans two rows, so a row/column map would send Down to the wrong
# neighbour (e.g. Quick Match -> Continue Career instead of Career).
func _focus_grid_neighbour(direction: Vector2i) -> Control:
	var current := get_viewport().gui_get_focus_owner() as Control
	var grid := play_grid if tab_bar.get_active_tab() == PLAY_TAB else settings_grid
	if current == null or not grid.is_ancestor_of(current):
		return null
	var tiles: Array[Control] = []
	var rects: Array[Rect2] = []
	for child in grid.get_children():
		var tile := child as Control
		if tile == null or not tile.is_visible_in_tree() \
				or tile.focus_mode == Control.FOCUS_NONE:
			continue
		tiles.append(tile)
		rects.append(tile.get_global_rect())
	var index := FocusGrid.neighbour(rects, current.get_global_rect(), direction,
		UiTokens.SELECTED_PUSH * 2.0)
	return tiles[index] if index >= 0 else null


func _on_nav_confirmed() -> void:
	if _compat_modal != null and _compat_modal.is_open():
		_compat_modal.activate_focused()
		return
	if _language_open:
		if _language_picker != null:
			_language_picker.handle_confirm()
		return
	if _patch_manager_open:
		patch_manager.handle_confirm()
		return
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
	if _compat_modal != null and _compat_modal.is_open():
		_compat_modal.close()
		return
	if _language_open:
		if _language_picker != null:
			_language_picker.handle_cancel()
		return
	if _patch_manager_open:
		patch_manager.handle_cancel()
		return
	if _settings_open:
		settings_screen.handle_cancel()
		return


func _on_nav_tab_previous() -> void:
	if not _language_open and not _settings_open and not _patch_manager_open \
			and (_compat_modal == null or not _compat_modal.is_open()):
		_switch_tab(-1)


func _on_nav_tab_next() -> void:
	if not _language_open and not _settings_open and not _patch_manager_open \
			and (_compat_modal == null or not _compat_modal.is_open()):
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


func _refresh_career() -> void:
	_career_store = CareerSaveStore.new()
	_career_catalog = null
	_latest_career_id = ""
	_latest_career_meta = {}
	_latest_career_compat = {}
	var entries := _career_store.scan_meta()
	if entries.is_empty() and _career_store.last_error.is_empty():
		_continue_state = {"kind": "empty"}
		_apply_continue_tile()
		continue_tile.set_art(null)
		continue_tile.set_enabled(false)
		return
	if entries.is_empty():
		_continue_state = {"kind": "folder_err"}
		_apply_continue_tile()
		continue_tile.set_art(null)
		continue_tile.set_enabled(false)
		return
	_career_catalog = TeamCatalog.shared()
	if not _career_catalog.load_data_root():
		_continue_state = {"kind": "db_err"}
		_apply_continue_tile()
		continue_tile.set_art(null)
		continue_tile.set_enabled(false)
		return
	var metas: Array = []
	for entry in entries:
		var meta = entry.get("meta")
		if meta is Dictionary:
			metas.append(meta)
	metas.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ua := str(a.get("updated_at", ""))
		var ub := str(b.get("updated_at", ""))
		if ua != ub:
			return ua > ub
		return str(a.get("id", "")) > str(b.get("id", "")))
	var latest_meta: Dictionary = {}
	var latest_compat: Dictionary = {}
	var club := {}
	var is_unemployed := false
	for meta in metas:
		var m := meta as Dictionary
		var cid := str(m.get("club_id", ""))
		var compat := CareerFactory.evaluate_datapack_compat(m, _career_catalog)
		var unemp := bool(m.get("unemployed", false)) or cid.is_empty()
		if bool(compat["datapack_mismatch"]):
			if bool(compat["datapack_installed"]):
				latest_meta = m
				latest_compat = compat
				is_unemployed = unemp
				break
			continue
		if unemp:
			latest_meta = m
			latest_compat = compat
			is_unemployed = true
			break
		if cid.is_valid_int():
			var candidate := _career_catalog.career_club(int(cid))
			if not candidate.is_empty():
				latest_meta = m
				latest_compat = compat
				club = candidate
				break
	if latest_meta.is_empty():
		_continue_state = {"kind": "no_compat"}
		_apply_continue_tile()
		continue_tile.set_art(null)
		continue_tile.set_enabled(false)
		return
	_latest_career_id = str(latest_meta.get("id", ""))
	_latest_career_meta = latest_meta
	_latest_career_compat = latest_compat
	# The club map behind the pickers and result cards takes a moment to read;
	# start it while the player is still in the menu.
	_career_catalog.warm_clubs()
	var manager_dict: Dictionary = latest_meta.get("manager", {}) \
		if latest_meta.get("manager") is Dictionary else {}
	var manager_name := str(manager_dict.get("name", ""))
	var updated := str(latest_meta.get("updated_at", ""))
	if bool(latest_compat.get("datapack_mismatch", false)):
		var dp_label := str(latest_compat.get("dp_name", ""))
		if dp_label.is_empty():
			dp_label = str(latest_compat.get("dp_id", ""))
		_continue_state = {
			"kind": "datapack_mismatch",
			"unemployed": is_unemployed,
			"club": str(latest_meta.get("club_name", "")).strip_edges(),
			"manager": manager_name,
			"dp_label": dp_label,
			"updated": updated,
		}
		_apply_continue_tile()
		continue_tile.set_art(null)
	elif is_unemployed:
		_continue_state = {
			"kind": "unemployed",
			"manager": manager_name,
			"updated": updated,
		}
		_apply_continue_tile()
		continue_tile.set_art(null)
	else:
		var team := _career_catalog.team_by_id(int(str(latest_meta.get("club_id", ""))))
		_continue_state = {
			"kind": "club",
			"club": str(club.get("name", "")),
			"manager": manager_name,
			"updated": updated,
		}
		_apply_continue_tile()
		continue_tile.set_art(UiAssets.usable_texture(UiAssets.team_logo(team)))
	continue_tile.set_enabled(true)


func _apply_continue_tile() -> void:
	if continue_tile == null:
		return
	var title := UiText.t("menu.continue_career")
	var kind := str(_continue_state.get("kind", "empty"))
	match kind:
		"folder_err":
			continue_tile.set_copy(title, UiText.t("menu.continue_career.folder_err"),
				UiText.upper(UiText.t("common.error")))
		"db_err":
			continue_tile.set_copy(title, UiText.t("menu.continue_career.db_err"),
				UiText.upper(UiText.t("common.error")))
		"no_compat":
			continue_tile.set_copy(title, UiText.t("menu.continue_career.no_compat"),
				UiText.t("menu.continue_career.check_load"))
		"datapack_mismatch":
			var manager := UiText.ltr_isolate(str(_continue_state.get("manager", "")))
			var stamp := UiText.ltr_isolate(_timestamp(str(_continue_state.get("updated", ""))))
			var dp_label := UiText.ltr_isolate(str(_continue_state.get("dp_label", "")))
			var sub := ""
			if bool(_continue_state.get("unemployed", false)):
				sub = UiText.t("menu.continue_career.unemployed", {"manager": manager})
			else:
				var club_raw := str(_continue_state.get("club", ""))
				var club_name := UiText.ltr_isolate(club_raw) if not club_raw.is_empty() \
					else UiText.t("menu.continue_career.unknown_club")
				sub = UiText.t("menu.continue_career.club_manager",
					{"club": club_name, "manager": manager})
			continue_tile.set_copy(
				title,
				sub,
				UiText.t("menu.continue_career.datapack_save",
					{"datapack": dp_label, "time": stamp})
			)
		"unemployed":
			var manager := UiText.ltr_isolate(str(_continue_state.get("manager", "")))
			var stamp := UiText.ltr_isolate(_timestamp(str(_continue_state.get("updated", ""))))
			continue_tile.set_copy(
				title,
				UiText.t("menu.continue_career.unemployed", {"manager": manager}),
				UiText.t("menu.continue_career.latest_save", {"time": stamp})
			)
		"club":
			var club_name := UiText.ltr_isolate(str(_continue_state.get("club", "")))
			var manager := UiText.ltr_isolate(str(_continue_state.get("manager", "")))
			var stamp := UiText.ltr_isolate(_timestamp(str(_continue_state.get("updated", ""))))
			continue_tile.set_copy(
				title,
				UiText.t("menu.continue_career.club_manager",
					{"club": club_name, "manager": manager}),
				UiText.t("menu.continue_career.latest_save", {"time": stamp})
			)
		_:
			continue_tile.set_copy(title, UiText.t("menu.continue_career.empty_sub"),
				UiText.t("menu.continue_career.no_saves"))


func _continue_career() -> void:
	if _latest_career_id.is_empty() or _career_catalog == null:
		_open_scene(CAREER_START_SCENE)
		return
	if UiTransition.is_busy():
		return
	var compat := CareerFactory.evaluate_datapack_compat(_latest_career_meta, _career_catalog)
	_latest_career_compat = compat
	var status := str(compat.get("status", "ok"))
	if status != "ok":
		_open_continue_compat_modal(compat, status)
		return
	_finish_continue_career()


func _open_continue_compat_modal(compat: Dictionary, status: String) -> void:
	var confirm_key := "A" if UiNav.using_gamepad() else "ENTER"
	var cancel_key := "B" if UiNav.using_gamepad() else "ESC"
	var dp_id := str(compat.get("dp_id", ""))
	var dp_label := str(compat.get("dp_name", ""))
	if dp_label.is_empty():
		dp_label = dp_id
	var dp_shown := UiText.ltr_isolate(dp_label)
	var dp_id_shown := UiText.ltr_isolate(dp_id)
	match status:
		"switch_available":
			_compat_modal.open(
				UiText.t("menu.compat.switch_available", {"datapack": dp_shown}),
				[
					{"id": "switch_load", "label": UiText.t("menu.compat.switch_load"), "key": confirm_key},
					{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": cancel_key},
				]
			)
		"missing_can_force":
			_compat_modal.open(
				UiText.t("menu.compat.missing_can_force", {"datapack": dp_shown, "id": dp_id_shown}),
				[
					{"id": "load_anyway", "label": UiText.t("menu.compat.load_anyway"), "key": confirm_key},
					{"id": "cancel", "label": UiText.upper(UiText.t("common.back")), "key": cancel_key},
				]
			)
		"missing_blocked":
			_compat_modal.open(
				UiText.t("menu.compat.missing_blocked", {"datapack": dp_shown, "id": dp_id_shown}),
				[
					{"id": "cancel", "label": UiText.upper(UiText.t("common.back")), "key": cancel_key},
				]
			)
		"hash_warn":
			_compat_modal.open(
				UiText.t("menu.compat.hash_warn", {"datapack": dp_shown}),
				[
					{"id": "load_anyway", "label": UiText.t("menu.compat.load"), "key": confirm_key},
					{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": cancel_key},
				]
			)
		"hash_blocked":
			_compat_modal.open(
				UiText.t("menu.compat.hash_blocked", {"datapack": dp_shown}),
				[
					{"id": "cancel", "label": UiText.upper(UiText.t("common.back")), "key": cancel_key},
				]
			)
		_:
			_finish_continue_career()


func _on_compat_action(id: String) -> void:
	var dp_id := str(_latest_career_compat.get("dp_id", ""))
	_compat_modal.close()
	if id == "switch_load" and not dp_id.is_empty():
		var draft := PatchRegistry.current_load_order()
		draft["active_database"] = dp_id
		if not PatchRegistry.apply_and_reload(draft, true):
			_refresh_career()
			return
		_career_catalog = TeamCatalog.shared()
		if not _career_catalog.is_loaded():
			_career_catalog.load_data_root()
		_finish_continue_career()
	elif id == "load_anyway":
		_finish_continue_career()


func _on_compat_closed() -> void:
	if continue_tile != null and continue_tile.visible:
		continue_tile.grab_focus()


func _finish_continue_career() -> void:
	if _latest_career_id.is_empty() or _career_catalog == null:
		_open_scene(CAREER_START_SCENE)
		return
	if UiTransition.is_busy():
		return
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("begin_named", &"scene_load", -1, Color(-1.0, 0.0, 0.0, 0.0), true, true)
	if DisplayServer.get_name() != "headless":
		await get_tree().process_frame
		if not is_inside_tree():
			if busy != null:
				busy.call("end_named", &"scene_load")
			return
	var career := _career_store.load_career(_latest_career_id)
	if career == null:
		if busy != null:
			busy.call("end_named", &"scene_load")
		_refresh_career()
		return
	CareerSession.career = career
	CareerSession.store = _career_store
	CareerSession.catalog = _career_catalog
	if not UiTransition.change_scene_loading(CAREER_HUB_SCENE):
		if busy != null:
			busy.call("end_named", &"scene_load")


func _timestamp(iso: String) -> String:
	return iso.substr(0, 16).replace("T", " ") if iso.length() >= 16 else iso


func _open_settings_page(page: String, tile: BentoTile) -> void:
	if _settings_open or _language_open or _patch_manager_open:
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


func _open_patch_manager() -> void:
	if _patch_manager_open or _settings_open or _language_open:
		return
	_patch_manager_open = true
	panel_wrap.visible = false
	patch_manager.open()
	var transition := get_node_or_null("/root/UiTransition")
	if transition != null:
		transition.show_target(patch_manager)


func _on_patch_manager_closed() -> void:
	if not _patch_manager_open:
		return
	_patch_manager_open = false
	var transition := get_node_or_null("/root/UiTransition")
	if transition != null:
		transition.hide_target(patch_manager, _finish_patch_manager_close)
	else:
		_finish_patch_manager_close()


func _finish_patch_manager_close() -> void:
	patch_manager.dismiss()
	panel_wrap.visible = true
	_apply_view_state()
	if datapacks_tile != null:
		datapacks_tile.grab_focus()
	_zone = Zone.GRID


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


func _open_language_overlay() -> void:
	if _language_open or _settings_open or _patch_manager_open:
		return
	_language_open = true
	var ui_locale := get_node_or_null("/root/UiLocale")
	var current_lang := str(ui_locale.call("current")) if ui_locale != null else UiText.locale()
	_language_picker = LanguagePickerView.open_overlay(self, current_lang)
	_language_picker.language_confirmed.connect(_on_language_confirmed)
	_language_picker.cancelled.connect(_on_language_cancelled)


func _on_language_confirmed(lang_id: String) -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null:
		ui_locale.call("set_language", lang_id, true)
	else:
		SettingsStore.set_language(lang_id)
		SettingsStore.save()
	_close_language_overlay()


func _on_language_cancelled() -> void:
	_close_language_overlay()


func _close_language_overlay() -> void:
	_language_open = false
	if _language_picker != null and is_instance_valid(_language_picker):
		_language_picker.close_overlay()
	_language_picker = null
	if language_tile != null and is_inside_tree():
		language_tile.grab_focus()
		_zone = Zone.GRID


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	if tab_bar != null:
		tab_bar.set_labels([UiText.t("menu.tab.play"), UiText.t("menu.tab.settings")])
	if quick_tile != null:
		quick_tile.set_copy(
			UiText.t("menu.quick_match"),
			UiText.t("menu.quick_match.sub"),
			UiText.t("menu.quick_match.meta")
		)
	_apply_continue_tile()
	if career_tile != null:
		career_tile.set_copy(UiText.t("menu.career"), UiText.t("menu.career.sub"), "")
	if network_tile != null:
		network_tile.set_copy(UiText.t("menu.network"), UiText.t("menu.network.sub"), "")
	if gameplay_tile != null:
		gameplay_tile.set_copy(UiText.t("settings.gameplay"), "", "")
	if controls_tile != null:
		controls_tile.set_copy(UiText.t("settings.controls"), "", "")
	if graphics_tile != null:
		graphics_tile.set_copy(UiText.t("settings.graphics"), "", "")
	if audio_tile != null:
		audio_tile.set_copy(UiText.t("settings.audio"), "", "")
	if camera_tile != null:
		camera_tile.set_copy(UiText.t("settings.camera"), "", "")
	if options_tile != null:
		options_tile.set_copy(UiText.t("settings.options"), "", "")
	if language_tile != null:
		LanguagePickerView.apply_settings_tile(language_tile)
	if datapacks_tile != null:
		datapacks_tile.set_copy(
			UiText.t("settings.datapacks"),
			UiText.t("settings.datapacks_sub"),
			""
		)
	if _compat_modal != null and _compat_modal.is_open():
		var status := str(_latest_career_compat.get("status", "ok"))
		if status != "ok":
			_open_continue_compat_modal(_latest_career_compat, status)
	if hints != null:
		hints.setup(_gamepad_hints() if UiNav.using_gamepad() else _keyboard_hints())


func _input(event: InputEvent) -> void:
	if _language_open or _patch_manager_open:
		return
	if _compat_modal != null and _compat_modal.is_open():
		return
	if _settings_open:
		if not settings_screen.is_capturing():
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
		return
	if _is_key(event, KEY_Q):
		get_viewport().set_input_as_handled()
		_on_nav_tab_previous()
	elif _is_key(event, KEY_E):
		get_viewport().set_input_as_handled()
		_on_nav_tab_next()


func _on_device_changed(gamepad: bool) -> void:
	hints.setup(_gamepad_hints() if gamepad else _keyboard_hints())
	_apply_view_state()


func _is_key(event: InputEvent, code: Key) -> bool:
	if not (event is InputEventKey):
		return false
	var key := event as InputEventKey
	return key.pressed and not key.echo \
		and (key.keycode == code or key.physical_keycode == code)


func _keyboard_hints() -> Array:
	return [
		{"keys": ["←", "↑", "↓", "→"], "label": UiText.t("hints.move")},
		{"keys": ["ENTER"], "label": UiText.t("hints.select")},
		{"keys": ["ESC"], "label": UiText.t("hints.back")},
	]


func _gamepad_hints() -> Array:
	return [
		{"keys": ["D-PAD"], "label": UiText.t("hints.move")},
		{"keys": ["A"], "label": UiText.t("hints.select")},
		{"keys": ["B"], "label": UiText.t("hints.back")},
		{"keys": ["LB/RB"], "label": UiText.t("hints.tabs")},
	]


func _open_scene(scene: Variant) -> void:
	if scene is PackedScene:
		UiTransition.change_scene_packed(scene as PackedScene)
	else:
		UiTransition.change_scene(str(scene))
