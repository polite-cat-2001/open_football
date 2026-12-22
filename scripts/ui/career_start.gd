extends UiScreen
# Career entry screen: Continue (latest compatible save), New Career, Load.

const MAIN_MENU_SCENE := "res://scenes/main_menu.tscn"
const NEW_SCENE := "res://scenes/career_new.tscn"
const LOAD_SCENE := "res://scenes/career_load.tscn"
const HUB_SCENE := "res://scenes/career_hub.tscn"

@onready var panel_wrap: Control = $Design/PanelWrap
@onready var breadcrumb: UiBreadcrumb = $Design/PanelWrap/Breadcrumb
@onready var grid: BentoGrid = $Design/PanelWrap/Grid
@onready var continue_tile: BentoTile = $Design/PanelWrap/Grid/ContinueTile
@onready var new_tile: BentoTile = $Design/PanelWrap/Grid/NewCareerTile
@onready var load_tile: BentoTile = $Design/PanelWrap/Grid/LoadTile
@onready var hints: UiHintsBar = $Design/PanelWrap/Hints

var _store: CareerSaveStore
var _catalog: TeamCatalog
var _latest_career_id := ""


func _ready() -> void:
	add_to_group(&"ui_shell")
	panel_wrap.add_to_group(&"ui_transition_target")
	theme = UiTheme.load_or_build()
	CareerWarmup.start(self, CareerWarmup.ENTRY + CareerWarmup.TRANSFERS)
	breadcrumb.set_items(["GAMEPLAYFOOTBALL", "CAREER"])
	grid.add_cell(continue_tile, 1, 1, 2, 2)
	grid.add_cell(new_tile, 3, 1, 2, 1)
	grid.add_cell(load_tile, 3, 2, 2, 1)
	continue_tile.pressed.connect(_continue_latest)
	new_tile.pressed.connect(_open_scene.bind(NEW_SCENE))
	load_tile.pressed.connect(_open_scene.bind(LOAD_SCENE))
	hints.setup(_keyboard_hints())
	_refresh()
	UiNav.moved.connect(_on_nav_moved)
	UiNav.confirmed.connect(_on_nav_confirmed)
	UiNav.cancelled.connect(_open_scene.bind(MAIN_MENU_SCENE))
	UiNav.device_changed.connect(_on_device_changed)
	_layout()
	get_viewport().size_changed.connect(_layout)
	theme_changed.connect(_layout)
	resized.connect(_layout)
	call_deferred("_focus_initial")


func _refresh() -> void:
	_store = CareerSaveStore.new()
	_catalog = TeamCatalog.shared()
	var loaded := _catalog.load_data_root()
	if not loaded:
		hints.set_status("Career database is unavailable.", true)
	if not _store.ensure_directory():
		hints.set_status(_store.last_error, true)
	var entries := _store.scan_meta()
	_latest_career_id = ""
	var latest_meta: Dictionary = {}
	var latest_club := {}
	var is_unemployed := false
	if loaded:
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
		for meta in metas:
			var cid := str((meta as Dictionary).get("club_id", ""))
			if bool((meta as Dictionary).get("unemployed", false)) or cid.is_empty():
				latest_meta = meta
				is_unemployed = true
				break
			if cid.is_valid_int():
				var candidate := _catalog.career_club(int(cid))
				if not candidate.is_empty():
					latest_meta = meta
					latest_club = candidate
					break
	CareerSession.clear()
	CareerSession.store = _store
	CareerSession.catalog = _catalog
	if loaded:
		# The career screens reuse this catalog; the club map takes a moment to
		# read, so start it while the entry screen is up.
		_catalog.warm_clubs()

	if not latest_meta.is_empty():
		_latest_career_id = str(latest_meta.get("id", ""))
		var manager_dict: Dictionary = latest_meta.get("manager", {}) \
			if latest_meta.get("manager") is Dictionary else {}
		var manager_name := str(manager_dict.get("name", ""))
		var updated := str(latest_meta.get("updated_at", ""))
		if is_unemployed:
			continue_tile.set_copy(
				"CONTINUE",
				"UNEMPLOYED · %s" % manager_name,
				"LATEST SAVE · %s" % _timestamp(updated)
			)
			continue_tile.set_art(null)
		else:
			var team := _catalog.team_by_id(int(str(latest_meta.get("club_id", ""))))
			continue_tile.set_copy(
				"CONTINUE",
				"%s · %s" % [str(latest_club.get("name", "")), manager_name],
				"LATEST SAVE · %s" % _timestamp(updated)
			)
			continue_tile.set_art(UiAssets.usable_texture(UiAssets.team_logo(team)))
		continue_tile.set_enabled(true)
	elif entries.is_empty():
		continue_tile.set_copy("CONTINUE", "Create a new career first", "NO SAVES")
		continue_tile.set_art(null)
		continue_tile.set_enabled(false)
	else:
		continue_tile.set_copy("CONTINUE", "No compatible saves", "CHECK LOAD")
		continue_tile.set_art(null)
		continue_tile.set_enabled(false)

	var count := entries.size()
	load_tile.set_copy(
		"LOAD",
		"No saves yet" if count == 0 else "%d %s" % [count, _career_word(count)],
		"CAREER LIST"
	)
	load_tile.set_enabled(count > 0)


func _focus_initial() -> void:
	if continue_tile.disabled:
		new_tile.grab_focus()
	else:
		continue_tile.grab_focus()


func _layout() -> void:
	if layout_canvas() <= 0.0:
		return
	var hints_height := hints.height()
	var total := UiTokens.TAB_H + UiTokens.GAP + UiTokens.GRID_H + UiTokens.HINTS_GAP \
		+ hints_height
	panel_wrap.position = Vector2(
		(UiTokens.DESIGN_SIZE.x - UiTokens.PANEL_W) * 0.5,
		(UiTokens.DESIGN_SIZE.y - total) * 0.5
	)
	panel_wrap.size = Vector2(UiTokens.PANEL_W, total)
	breadcrumb.position = Vector2.ZERO
	grid.position = Vector2(0.0, UiTokens.TAB_H + UiTokens.GAP)
	grid.size = Vector2(UiTokens.PANEL_W, UiTokens.GRID_H)
	hints.position = Vector2(
		0.0, UiTokens.TAB_H + UiTokens.GAP + UiTokens.GRID_H + UiTokens.HINTS_GAP)
	hints.size = Vector2(UiTokens.PANEL_W, hints_height)


func _on_nav_moved(direction: Vector2i) -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if focus == continue_tile:
		if direction == Vector2i.RIGHT:
			new_tile.grab_focus()
		elif direction == Vector2i.DOWN:
			load_tile.grab_focus()
	elif focus == new_tile:
		if direction == Vector2i.LEFT:
			continue_tile.grab_focus()
		elif direction == Vector2i.DOWN:
			load_tile.grab_focus()
	elif focus == load_tile:
		if direction == Vector2i.LEFT:
			continue_tile.grab_focus()
		elif direction == Vector2i.UP:
			new_tile.grab_focus()
	else:
		_focus_initial()


func _on_nav_confirmed() -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if focus is BaseButton and not (focus as BaseButton).disabled:
		(focus as BaseButton).pressed.emit()


func _on_device_changed(_gamepad: bool) -> void:
	hints.setup(_gamepad_hints() if UiNav.using_gamepad() else _keyboard_hints())


func _continue_latest() -> void:
	if _latest_career_id.is_empty() or UiTransition.is_busy():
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
	var career := _store.load_career(_latest_career_id)
	if career == null:
		if busy != null:
			busy.call("end_named", &"scene_load")
		hints.set_status(_store.last_error if not _store.last_error.is_empty() \
			else "Save could not be loaded.", true)
		_refresh()
		return
	CareerSession.career = career
	if not UiTransition.change_scene_loading(HUB_SCENE):
		if busy != null:
			busy.call("end_named", &"scene_load")


func _open_scene(path: String) -> void:
	UiTransition.change_scene(path)


func _keyboard_hints() -> Array:
	return [
		{"keys": ["ARROWS"], "label": "move"},
		{"keys": ["ENTER"], "label": "select"},
		{"keys": ["ESC"], "label": "back"},
	]


func _gamepad_hints() -> Array:
	return [
		{"keys": ["D-PAD"], "label": "move"},
		{"keys": ["A"], "label": "select"},
		{"keys": ["B"], "label": "back"},
	]


static func _timestamp(iso: String) -> String:
	return iso.substr(0, 16).replace("T", " ") if iso.length() >= 16 else iso


static func _career_word(count: int) -> String:
	return "career" if count == 1 else "careers"
