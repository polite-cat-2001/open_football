extends UiScreen
# Career hub: the prototype's tabbed shell (Centre / Squad / Transfers /
# Scouting) with the Centre dashboard, save and exit. Only the Centre tab is
# built; the other tabs show the shared "in progress" panel until their
# tickets land. Input goes through UiNav; the active tab is saved in the career.

const START_SCENE := "res://scenes/career_start.tscn"
const MAIN_MENU_SCENE := "res://scenes/main_menu.tscn"
const CONTROLLER_SELECT_SCENE := "res://scenes/controller_select.tscn"
const NETWORK_HOST_SCENE := "res://scenes/network_host.tscn"
const SETTINGS_SCENE := preload("res://scenes/ui/settings_screen.tscn")
const ADVANCE_TICK := 1.0
const FocusGrid := preload("res://scripts/ui/ui_focus_grid.gd")

enum Zone { TABS, GRID }

@onready var panel_wrap: Control = $Design/PanelWrap
@onready var header_bar: CareerHeaderBar = $Design/PanelWrap/HeaderBar
@onready var body: Control = $Design/PanelWrap/Body
@onready var tab_bar: UiTabBar = $Design/PanelWrap/Body/TabBar
@onready var breadcrumb: UiBreadcrumb = $Design/PanelWrap/Body/Breadcrumb
@onready var grid: BentoGrid = $Design/PanelWrap/Body/Grid
@onready var next_tile: CareerHubNextTile = $Design/PanelWrap/Body/Grid/NextTile
@onready var play_tile: BentoTile = $Design/PanelWrap/Body/Grid/PlayTile
@onready var simulation_tile: BentoTile = $Design/PanelWrap/Body/Grid/SimulationTile
@onready var table_tile: CareerHubTableTile = $Design/PanelWrap/Body/Grid/TableTile
@onready var transfer_tile: BentoTile = $Design/PanelWrap/Body/Grid/TransferTile
@onready var news_tile: BentoTile = $Design/PanelWrap/Body/Grid/NewsTile
@onready var training_tile: BentoTile = $Design/PanelWrap/Body/Grid/TrainingTile
@onready var placeholder: UiMenuPanel = $Design/PanelWrap/Body/Placeholder
@onready var squad_view: CareerSquadView = $Design/PanelWrap/Body/SquadView
@onready var transfers_view: CareerTransfersView = $Design/PanelWrap/Body/TransfersView
@onready var office_view: CareerOfficeView = $Design/PanelWrap/Body/OfficeView
@onready var season_view: CareerSeasonView = $Design/PanelWrap/Body/SeasonView
@onready var hints: UiHintsBar = $Design/PanelWrap/Hints
@onready var overlay: CareerTournamentView = $Design/Overlay
@onready var _match_overlay: CareerMatchOverlay = $Design/MatchOverlay
@onready var plan_host: Control = $Design/PlanHost
@onready var settings_host: Control = $Design/SettingsHost
@onready var _intro: CareerTournamentIntro = $Design/TournamentIntro

var _plan: GpfGamePlan
var _plan_open := false
var _plan_transition := false
var _plan_initial_sig := ""
var _settings_screen: SettingsScreen
var _settings_open := false
var _dirty := false
var _exit_modal: UiModal
var _exit_modal_open := false
var _play_modal: UiModal
var _play_modal_open := false
var _match_scenes_preloaded := false
var _prepared_play_ctx: Dictionary = {}
var _initial_focus_tile := ""
var _squad_screen: Control
var _squad_screen_kind := ""
var _inbox_view: CareerInboxView
var _inbox_open := false
var _inbox_dirty := false
var _inbox_from_tile := false
var _transfer_centre_open := false
var _pending_inbox_stop_id := ""
var _last_inbox_stop_id := ""
var _transfers_payload: Dictionary = {}
var _office_entry := "hub"
var _office_payload: Dictionary = {}
var _season_entry := "hub"
var _season_payload: Dictionary = {}
var _office_modal: UiModal
var _modal_context: Dictionary = {}

const SQUAD_SCREENS := {
	"renew": "res://scripts/ui/career_negotiation.gd",
	"number": "res://scripts/ui/career_shirt_number.gd",
	"release": "res://scripts/ui/career_release.gd",
}
const SQUAD_CRUMBS := {
	"renew": "CONTRACT TALKS",
	"number": "SHIRT NUMBER",
	"release": "RELEASE PLAYER",
}

var _snapshot: Dictionary = {}
var _career: Career
var _transfers_entry := "hub"
var _tabs_shown := true
var _path_shown := false
var _tabs_tween: Tween
var _slide_tween: Tween
var _zone := Zone.GRID
var _tab := 0
var _busy := false
var _advancing := false
var _advance_token := 0
var _sim_start := ""
var _sim_date := ""
var _intro_queue: Array = []
var _intro_target := ""
var _intro_from_screen := false
var _match_day := false
var _match_phase := ""
var _match_setup: Dictionary = {}
var _match_result: Dictionary = {}
var _matchday: Dictionary = {}
var _matchday_bracket_cache: Dictionary = {}
var _matchday_bracket_comp := ""
var _last_played_fixture: Dictionary = {}
var _match_minute := 0
var _match_token := 0
var _match_confirm_guard_until := 0
var _match_return_tile: Control
var _review: Dictionary = {}
var _review_step := 0
var _review_transition: Dictionary = {}
var _edge_handled := false
var _cancel_handled := false


func _ready() -> void:
	add_to_group(&"ui_shell")
	panel_wrap.add_to_group(&"ui_transition_target")
	theme = UiTheme.load_or_build()
	_career = CareerSession.career
	if _career == null or CareerSession.catalog == null:
		_end_scene_loader_now()
		call_deferred("_leave", START_SCENE)
		return
	# Compiling the career screens is the slow part of the first entry; do it
	# while the dashboard is up instead of on the next click.
	CareerWarmup.start(self, CareerWarmup.TRANSFERS)
	CareerScouting.forget_own_players(_career)
	CareerYouthScouting.ensure_initialized(_career, CareerSession.catalog)
	CareerYouthAcademy.ensure_initialized(_career, CareerSession.catalog)
	# The club map behind the search pickers takes a moment to read; build it on
	# a worker while the user reads the dashboard.
	CareerSession.catalog.warm_clubs()
	var loaded_tick := CareerAdvance.tick(_career, CareerSession.catalog)
	_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
	if _snapshot.is_empty():
		_end_scene_loader_now()
		call_deferred("_leave", START_SCENE)
		return
	if bool(loaded_tick.get("changed", false)):
		_autosave()
		_show_tick_event(loaded_tick.get("events", []))

	overlay.z_index = 10
	_match_overlay.z_index = 10
	_intro.z_index = 12
	plan_host.z_index = 10
	hints.z_index = 20
	hints.visible = true
	hints.set_status_visible(false)
	tab_bar.setup(CareerHubModel.tab_labels())
	tab_bar.tab_selected.connect(_on_tab_selected)
	tab_bar.bar_focused.connect(_on_bar_focused)
	grid.add_cell(next_tile, 1, 1, 2, 1)
	grid.add_cell(play_tile, 1, 1)
	grid.add_cell(simulation_tile, 2, 1)
	grid.add_cell(table_tile, 3, 1, 2, 1)
	grid.add_cell(transfer_tile, 1, 2)
	grid.add_cell(news_tile, 2, 2, 2, 1)
	grid.add_cell(training_tile, 4, 2)
	training_tile.focus_mode = Control.FOCUS_NONE
	_refresh_training_tile()
	news_tile.pressed.connect(_open_inbox)
	news_tile.focus_entered.connect(_on_tile_focused)
	_inbox_view = CareerInboxView.new()
	_inbox_view.name = "InboxView"
	_inbox_view.visible = false
	body.add_child(_inbox_view)
	_inbox_view.closed.connect(_close_inbox)
	_inbox_view.changed.connect(_on_inbox_changed)
	_inbox_view.inbox_updated.connect(_on_inbox_meta_updated)
	_inbox_view.route_requested.connect(_on_inbox_route)
	_inbox_view.state_changed.connect(_update_hints)
	_inbox_view.club_switched.connect(_on_club_switched)
	_inbox_view.retention_requested.connect(_on_retention_requested)
	transfer_tile.pressed.connect(_open_transfers_tab)
	transfer_tile.focus_entered.connect(_on_tile_focused)
	if not CareerJobs.is_unemployed(_career):
		squad_view.setup(_career, CareerSession.catalog)
	squad_view.changed.connect(_on_squad_changed)
	squad_view.state_changed.connect(_on_squad_state_changed)
	squad_view.pointer_focused.connect(_on_squad_pointer_focused)
	squad_view.view_changed.connect(_on_squad_view_changed)
	squad_view.plan_requested.connect(_open_plan_overlay)
	squad_view.player_action_requested.connect(_open_squad_screen)
	transfers_view.changed.connect(_on_transfers_changed)
	transfers_view.view_changed.connect(_on_transfers_view_changed)
	transfers_view.view_opening.connect(_on_transfers_opening)
	transfers_view.exit_requested.connect(_on_transfers_exit)
	transfers_view.tab_requested.connect(_on_transfers_tab)
	transfers_view.edge_requested.connect(_on_grid_edge)
	transfers_view.return_requested.connect(_on_transfers_return_requested)
	office_view.changed.connect(_on_office_changed)
	office_view.view_changed.connect(_on_office_view_changed)
	office_view.view_opening.connect(_on_office_opening)
	office_view.exit_requested.connect(_on_transfers_exit)
	office_view.tab_requested.connect(_on_transfers_tab)
	office_view.edge_requested.connect(_on_grid_edge)
	office_view.club_switched.connect(_on_club_switched)
	office_view.retention_requested.connect(_on_retention_requested)
	season_view.changed.connect(_on_season_changed)
	season_view.world_changed.connect(_on_world_data_dirty)
	season_view.view_changed.connect(_on_season_view_changed)
	season_view.view_opening.connect(_on_season_opening)
	season_view.exit_requested.connect(_on_transfers_exit)
	season_view.tab_requested.connect(_on_transfers_tab)
	season_view.edge_requested.connect(_on_grid_edge)
	season_view.settings_requested.connect(open_settings)
	season_view.tournament_requested.connect(_open_overlay_for_competition)
	season_view.transfer_route_requested.connect(_on_season_transfer_route)
	season_view.squad_player_requested.connect(_on_season_squad_player)
	season_view.inbox_requested.connect(_on_season_inbox_requested)
	placeholder.row_pressed.connect(_on_placeholder_row_pressed)
	_office_modal = UiModal.new()
	_office_modal.name = "OfficeModal"
	_office_modal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_office_modal.action_chosen.connect(_on_office_modal_action)
	_office_modal.closed.connect(_on_office_modal_closed)
	add_child(_office_modal)
	_exit_modal = UiModal.new()
	_exit_modal.name = "ExitModal"
	_exit_modal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_exit_modal.action_chosen.connect(_on_exit_modal_action)
	_exit_modal.closed.connect(_on_exit_modal_closed)
	add_child(_exit_modal)
	_play_modal = UiModal.new()
	_play_modal.name = "PlayModal"
	_play_modal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_play_modal.action_chosen.connect(_on_play_modal_action)
	_play_modal.closed.connect(_on_play_modal_closed)
	add_child(_play_modal)
	settings_host.z_index = 100
	_settings_screen = SETTINGS_SCENE.instantiate() as SettingsScreen
	_settings_screen.name = "SettingsScreen"
	_settings_screen.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_settings_screen.closed.connect(_on_settings_closed)
	_settings_screen.match_options_changed.connect(_on_settings_match_option_changed)
	_settings_screen.autosave_toggled.connect(_on_settings_autosave_toggled)
	settings_host.add_child(_settings_screen)
	_plan = GpfGamePlan.new()
	_plan.name = "GamePlan"
	_plan.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_plan.set_scrim(false)
	_plan.close_requested.connect(_close_plan_overlay)
	plan_host.add_child(_plan)
	next_tile.pressed.connect(_on_next_pressed)
	play_tile.pressed.connect(_on_play_pressed)
	simulation_tile.pressed.connect(_on_simulation_pressed)
	table_tile.pressed.connect(_on_table_tile_pressed)
	table_tile.section_changed.connect(func(_sec: String) -> void: _update_hints())
	next_tile.focus_entered.connect(_on_tile_focused)
	play_tile.focus_entered.connect(_on_tile_focused)
	simulation_tile.focus_entered.connect(_on_tile_focused)
	table_tile.focus_entered.connect(_on_tile_focused)
	_apply_snapshot()

	UiNav.moved.connect(_on_nav_moved)
	UiNav.confirmed.connect(_on_nav_confirmed)
	UiNav.cancelled.connect(_on_nav_cancelled)
	UiNav.tab_previous.connect(_on_nav_tab_previous)
	UiNav.tab_next.connect(_on_nav_tab_next)
	UiNav.device_changed.connect(_on_device_changed)
	var loc := get_node_or_null("/root/UiLocale")
	if loc != null and not loc.locale_changed.is_connected(_apply_locale):
		loc.locale_changed.connect(_apply_locale)

	if _career.hub_tab == "academy":
		_career.hub_tab = "office"
	_tab = maxi(0, CareerHubModel.TAB_IDS.find(_career.hub_tab))
	tab_bar.select_tab(_tab, false)
	_zone = Zone.TABS
	transfers_view.set_shell_focused(true)
	office_view.set_shell_focused(true)
	season_view.set_shell_focused(true)
	_apply_tab()
	_layout()
	get_viewport().size_changed.connect(_layout)
	theme_changed.connect(_layout)
	resized.connect(_layout)
	if CareerSession.options_dirty:
		_dirty = true
		CareerSession.options_dirty = false
	_initial_focus_tile = CareerSession.return_focus_tile
	CareerSession.return_focus_tile = ""
	if not CareerSession.post_match_result.is_empty():
		var pm: Dictionary = CareerSession.post_match_result.duplicate(true)
		CareerSession.post_match_result = {}
		CareerSession.clear_pending_match()
		_last_played_fixture = pm.get("fixture", {}) \
			if pm.get("fixture") is Dictionary else {}
		_pending_inbox_stop_id = str(pm.get("inbox_stop_id", ""))
		if bool(pm.get("dirty", false)):
			_dirty = true
		var tick_evs = pm.get("tick_events", [])
		if tick_evs is Array and not (tick_evs as Array).is_empty():
			_show_tick_event(tick_evs)
		var md = pm.get("matchday", {})
		_matchday = md if (md is Dictionary and not (md as Dictionary).is_empty()) \
			else _matchday_data()
		_match_phase = "matchday_results"
		_match_return_tile = next_tile
		var busy := get_node_or_null("/root/UiBusy")
		if busy != null and bool(busy.call("has_named", &"scene_load")):
			# Returning behind UiBusy: open RESULTS OF THE DAY right away so the
			# dashboard never flashes before the overlay appears.
			_render_match_overlay()
			_match_overlay.open()
			if not UiTransition.instant:
				_match_confirm_guard_until = Time.get_ticks_msec() + 300
			body.visible = false
			_sync_header_visibility()
		else:
			call_deferred("_open_match_overlay")
	else:
		call_deferred("_focus_initial")
		call_deferred("_reclaim_focus")
	_drop_scene_loader()


func _exit_tree() -> void:
	var loc := get_node_or_null("/root/UiLocale")
	if loc != null and loc.locale_changed.is_connected(_apply_locale):
		loc.locale_changed.disconnect(_apply_locale)
	var tr := get_node_or_null("/root/UiTransition")
	if tr != null and tr.has_method("cancel_owner"):
		tr.call("cancel_owner", self)
		if tab_bar != null:
			tr.call("cancel_owner", tab_bar)
		if hints != null:
			tr.call("cancel_owner", hints)
	for path in [CONTROLLER_SELECT_SCENE, NETWORK_HOST_SCENE]:
		if ResourceLoader.load_threaded_get_status(path) \
				== ResourceLoader.THREAD_LOAD_LOADED:
			ResourceLoader.load_threaded_get(path)


func _refresh_training_tile() -> void:
	if training_tile == null:
		return
	training_tile.set_copy(
		UiText.t("career.hub.training.title"),
		UiText.t("career.hub.training.sub"),
		""
	)
	training_tile.chip = UiText.t("common.soon")
	if training_tile.get("_chip_label") != null:
		(training_tile.get("_chip_label") as Label).text = UiText.t("common.soon")


func _apply_locale(_lang_id := "") -> void:
	if _career == null:
		return
	if tab_bar != null:
		tab_bar.set_labels(CareerHubModel.tab_labels())
		tab_bar.fit_width()
	_refresh_training_tile()
	_apply_snapshot()
	if header_bar != null:
		header_bar._apply_locale()
	if placeholder != null and placeholder.visible and CareerJobs.is_unemployed(_career):
		placeholder.setup(UiText.t("career.hub.unemployed.locked_title"), [
			{"title": UiText.t("career.hub.unemployed.open_jobs"),
				"sub": UiText.t("career.hub.unemployed.open_jobs_sub")},
		])
	for sub in [squad_view, transfers_view, office_view, season_view, _inbox_view,
			_squad_screen, _intro, _plan, _settings_screen]:
		if sub != null and sub.has_method("_apply_locale"):
			sub.call("_apply_locale")
	if _inbox_open:
		breadcrumb.set_items([UiText.t("menu.career"), UiText.t("career.hub.inbox.title")])
	elif _transfer_centre_open:
		breadcrumb.set_items(transfers_view.breadcrumb())
	elif _squad_screen != null:
		breadcrumb.set_items([
			UiText.t("menu.career"),
			UiText.t("career.hub.tab.squad"),
			_squad_crumb_label(_squad_screen_kind),
		])
	elif _transfers_overlay():
		breadcrumb.set_items(transfers_view.breadcrumb())
	elif _office_overlay():
		breadcrumb.set_items(office_view.breadcrumb())
	elif _season_overlay():
		breadcrumb.set_items(season_view.breadcrumb())
	if overlay != null and overlay.is_open():
		var cur_comp := overlay.current_id()
		overlay.setup(CareerTournamentModel.screen(_snapshot, _career, CareerSession.catalog))
		if not cur_comp.is_empty():
			overlay.select_competition(cur_comp)
		hints.setup(_overlay_hints())
	elif _match_overlay != null and _match_overlay.is_open():
		_render_match_overlay()
	else:
		_update_hints()


func _squad_crumb_label(action: String) -> String:
	match action:
		"renew": return UiText.t("career.squad.crumb.renew")
		"number": return UiText.t("career.squad.crumb.number")
		"release": return UiText.t("career.squad.crumb.release")
	return UiText.upper(action)


func _end_scene_loader_now() -> void:
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("end_named", &"scene_load")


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
	_end_scene_loader_now()


# The scene transition swaps scenes under us, so the grab scheduled from _ready
# can land before the old screen releases the viewport; take it again once the
# viewport has no owner, but never steal focus from the player.
func _reclaim_focus() -> void:
	for step in 8:
		await get_tree().process_frame
		if not is_inside_tree():
			return
		if _match_overlay.is_open() or _play_modal_open or _exit_modal_open:
			return
		if get_viewport().gui_get_focus_owner() != null:
			return
		_focus_initial()


func _apply_snapshot() -> void:
	var model := CareerHubModel.next_tile(_snapshot)
	next_tile.setup(model)
	var was_match_day := _match_day
	_match_day = bool(model.get("match_day", false))
	if _match_day and not _match_scenes_preloaded and DisplayServer.get_name() != "headless":
		_match_scenes_preloaded = true
		ResourceLoader.load_threaded_request(CONTROLLER_SELECT_SCENE, "PackedScene")
		ResourceLoader.load_threaded_request(NETWORK_HOST_SCENE, "PackedScene")
	next_tile.visible = not _match_day
	play_tile.visible = _match_day
	simulation_tile.visible = _match_day
	if _match_day:
		_setup_match_actions(model)
		# The calendar tile hides itself as the match day arrives, so hand focus
		# to PLAY instead of leaving it on a hidden control.
		if not was_match_day and not _match_overlay.is_open():
			call_deferred("_focus_matchday_tile")
	var scorers: Array = []
	if not CareerJobs.is_unemployed(_career):
		scorers = CareerPlayerStatsModel.top_scorers(
			_career, CareerSession.catalog, _career.league_id, 6)
	table_tile.setup(CareerHubModel.table_tile(_snapshot, scorers))
	_refresh_transfer_tile()
	_refresh_inbox_tile()
	if header_bar != null:
		header_bar.refresh(_career, CareerSession.catalog, _snapshot)
		_sync_header_visibility()


func _refresh_transfer_tile() -> void:
	if _career == null or transfer_tile == null:
		return
	if CareerJobs.is_unemployed(_career):
		var jobs_snap := CareerJobs.snapshot(_career, CareerSession.catalog)
		var off_n := int(jobs_snap.get("offers_count", 0))
		var app_n := int(jobs_snap.get("applications_count", 0))
		transfer_tile.set_copy(
			UiText.t("career.hub.jobs.title"),
			UiText.t("career.hub.jobs.sub"),
			UiText.t("career.hub.jobs.meta", {"offers": off_n, "pending": app_n})
		)
		transfer_tile.set_badge("" if off_n == 0 else UiText.t("career.hub.jobs.badge", {"count": off_n}))
	else:
		var unread := CareerIncomingOffers.unread_count(_career)
		transfer_tile.set_copy(
			UiText.t("career.hub.transfers.title"),
			UiText.t("career.hub.transfers.sub"),
			""
		)
		transfer_tile.set_badge("" if unread == 0 else UiText.t("career.hub.badge.new", {"count": unread}))


func _refresh_inbox_tile() -> void:
	if _career == null or news_tile == null:
		return
	var inbox_counts := CareerInbox.unread_counts(_career)
	var inbox_unread := int(inbox_counts.get("total", 0))
	var latest := CareerInbox.latest_preview(_career)
	var inbox_sub := UiText.resolve_record(latest, "subject") if not latest.is_empty() \
		else UiText.t("career.hub.inbox.empty")
	var inbox_meta := ""
	if not latest.is_empty():
		inbox_meta = "%s · %s" % [
			UiText.resolve_record(latest, "sender"),
			CareerInboxView.date_label(str(latest.get("date", ""))),
		]
	news_tile.set_copy(UiText.t("career.hub.inbox.title"), inbox_sub, inbox_meta)
	news_tile.set_badge("" if inbox_unread == 0 else UiText.t("career.hub.badge.new", {"count": inbox_unread}))


func _tab_id(index := _tab) -> String:
	if index < 0 or index >= CareerHubModel.TAB_IDS.size():
		return ""
	return CareerHubModel.TAB_IDS[index]


func _index_for_tab(id: String) -> int:
	return CareerHubModel.TAB_IDS.find(id)


func _sync_header_visibility() -> void:
	if header_bar == null:
		return
	var full_overlay := _plan_open or _settings_open or overlay.is_open() \
		or _match_overlay.is_open() or _intro.is_open()
	header_bar.visible = not full_overlay


func _focus_matchday_tile() -> void:
	if not _match_day or _tab_id() != "centre" or _busy or _inbox_open \
			or _transfer_centre_open or not is_inside_tree() or _match_overlay.is_open():
		return
	play_tile.grab_focus()
	_zone = Zone.GRID


func _setup_match_actions(model: Dictionary) -> void:
	var next = _snapshot.get("season", {}).get("next")
	if not (next is Dictionary):
		return
	var opponent: Dictionary = next.get("opponent", {})
	var meta := UiText.t("career.hub.match.action_meta", {
		"round": int(next.get("round", 0)),
		"date": CareerHubModel.short_date(str(next.get("date", ""))),
		"venue": UiText.t("common.home") if bool(next.get("home", true)) else UiText.t("common.away"),
	})
	var match_tag := UiText.t("career.hub.next.match")
	play_tile.set_copy(
		UiText.t("career.hub.match.play"),
		UiText.t("career.hub.match.vs_opponent", {"club": UiText.ltr_isolate(str(opponent.get("name", "")))}),
		meta, match_tag
	)
	simulation_tile.set_copy(
		UiText.t("career.hub.match.simulation"),
		UiText.t("career.hub.match.simulation_sub"),
		meta, match_tag
	)
	play_tile.set_art(_logo(str(model.get("opponent_logo", ""))))
	simulation_tile.set_art(null)


func _layout() -> void:
	if layout_canvas() <= 0.0:
		return
	var hints_height := hints.height()
	var body_top := CareerHeaderBar.HEADER_H + CareerHeaderBar.HEADER_GAP
	var content_top := UiTokens.TAB_H + UiTokens.GAP
	var total := body_top + content_top + UiTokens.GRID_H \
		+ UiTokens.HINTS_GAP + hints_height
	panel_wrap.position = Vector2(
		(UiTokens.DESIGN_SIZE.x - UiTokens.PANEL_W) * 0.5,
		(UiTokens.DESIGN_SIZE.y - total) * 0.5
	)
	panel_wrap.size = Vector2(UiTokens.PANEL_W, total)
	if header_bar != null:
		header_bar.position = Vector2.ZERO
		header_bar.size = Vector2(UiTokens.PANEL_W, CareerHeaderBar.HEADER_H)
	body.position = Vector2(0.0, body_top)
	body.size = Vector2(UiTokens.PANEL_W, content_top + UiTokens.GRID_H)
	if _squad_screen != null:
		_squad_screen.position = Vector2(0.0, content_top)
		_squad_screen.size = Vector2(UiTokens.PANEL_W, body.size.y - content_top)
	if _inbox_view != null:
		_inbox_view.position = Vector2(0.0, content_top)
		_inbox_view.size = Vector2(UiTokens.PANEL_W, body.size.y - content_top)
	tab_bar.position = Vector2.ZERO
	tab_bar.fit_width()
	grid.position = Vector2(0.0, content_top)
	grid.size = Vector2(UiTokens.PANEL_W, UiTokens.GRID_H)
	placeholder.position = grid.position
	placeholder.size = grid.size
	_apply_tab_layout()
	hints.position = Vector2(0.0, body_top + content_top + UiTokens.GRID_H + UiTokens.HINTS_GAP)
	hints.size = Vector2(UiTokens.PANEL_W, hints_height)
	# The overlay is a full shell replacement: it covers the header and tabs too.
	var full_body_size := Vector2(UiTokens.PANEL_W, body_top + body.size.y)
	overlay.layout_overlay(Rect2(panel_wrap.position, full_body_size))
	_intro.layout_overlay(Rect2(Vector2.ZERO, UiTokens.DESIGN_SIZE))
	_match_overlay.layout_overlay(Rect2(panel_wrap.position, full_body_size))


func _focus_initial() -> void:
	if _initial_focus_tile == "play" and _tab_id() == "centre" and _match_day \
			and play_tile != null and play_tile.visible:
		play_tile.grab_focus()
		_snap_grid_tiles()
		_zone = Zone.GRID
		_update_hints()
		return
	_focus_tabs()


func _apply_tab() -> void:
	var tid := _tab_id()
	var unemployed := CareerJobs.is_unemployed(_career)
	var centre := tid == "centre"
	var squad_tab := tid == "squad" and not unemployed
	var transfers_tab := tid == "transfers" and not unemployed
	var office_tab := tid == "office"
	var season_tab := tid == "season"
	var locked_unemployed := unemployed and (tid == "squad" or tid == "transfers")
	grid.visible = centre
	squad_view.visible = squad_tab
	transfers_view.visible = transfers_tab
	office_view.visible = office_tab
	season_view.visible = season_tab
	placeholder.visible = locked_unemployed or CareerHubModel.PLACEHOLDER_TABS.has(tid)
	if centre:
		squad_view.close()
		transfers_view.close()
		office_view.close()
		season_view.close()
	elif squad_tab:
		squad_view.open()
		transfers_view.close()
		office_view.close()
		season_view.close()
	elif transfers_tab:
		squad_view.close()
		office_view.close()
		season_view.close()
		transfers_view.open(_career, CareerSession.catalog, _transfers_entry, _transfers_payload)
	elif office_tab:
		squad_view.close()
		transfers_view.close()
		season_view.close()
		office_view.open(_career, CareerSession.catalog, _office_entry, _office_payload)
	elif season_tab:
		squad_view.close()
		transfers_view.close()
		office_view.close()
		season_view.open(_career, CareerSession.catalog, _season_entry, _season_payload)
	elif locked_unemployed:
		squad_view.close()
		transfers_view.close()
		office_view.close()
		season_view.close()
		placeholder.setup(UiText.t("career.hub.unemployed.locked_title"), [
			{"title": UiText.t("career.hub.unemployed.open_jobs"),
				"sub": UiText.t("career.hub.unemployed.open_jobs_sub")},
		])
	else:
		squad_view.close()
		transfers_view.close()
		office_view.close()
		season_view.close()
		placeholder.setup("", [])
	_apply_tab_layout()
	_sync_header_visibility()
	_update_hints()


# The plan/centre/details screens and the transfers/office subviews replace the
# whole body: the main tab strip hides and the view grows over the space.
func _apply_tab_layout() -> void:
	var tid := _tab_id()
	var animate := (tid == "squad" and squad_view.visible) \
		or (tid == "transfers" and transfers_view.visible) \
		or (tid == "office" and office_view.visible) \
		or (tid == "season" and season_view.visible)
	if _squad_screen != null or _inbox_open:
		_set_tabs_row(false, true, false)
		return
	if _transfer_centre_open:
		_set_tabs_row(false, true, false)
		breadcrumb.set_items(transfers_view.breadcrumb())
		breadcrumb.position = Vector2.ZERO
		var content_top := UiTokens.TAB_H + UiTokens.GAP
		transfers_view.position = Vector2(0.0, content_top)
		transfers_view.size = Vector2(UiTokens.PANEL_W, body.size.y - content_top)
		return
	var view: Control = null
	if tid == "squad" and squad_view.visible:
		view = squad_view
	elif tid == "transfers" and transfers_view.visible:
		view = transfers_view
	elif tid == "office" and office_view.visible:
		view = office_view
	elif tid == "season" and season_view.visible:
		view = season_view
	if view == null:
		_set_tabs_row(true, false, animate)
		return
	var is_sub := false
	if view == transfers_view:
		is_sub = transfers_view.is_overlay()
	elif view == office_view:
		is_sub = office_view.is_overlay()
	elif view == season_view:
		is_sub = season_view.is_overlay()
	else:
		is_sub = squad_view.current_view() != "overview"
	var uses_crumb := view == transfers_view or view == office_view or view == season_view
	if uses_crumb:
		_set_tabs_row(not is_sub, is_sub, animate)
	else:
		_set_tabs_row(not is_sub, false, animate)
	if uses_crumb and is_sub:
		var crumbs: Array[String] = []
		if view == transfers_view:
			crumbs = transfers_view.breadcrumb()
		elif view == office_view:
			crumbs = office_view.breadcrumb()
		else:
			crumbs = season_view.breadcrumb()
		breadcrumb.set_items(crumbs)
		breadcrumb.position = Vector2.ZERO
		view.position = Vector2(0.0, UiTokens.TAB_H + UiTokens.GAP)
		view.size = Vector2(UiTokens.PANEL_W, body.size.y - UiTokens.TAB_H - UiTokens.GAP)
		return
	if is_sub:
		view.position = Vector2.ZERO
		view.size = Vector2(UiTokens.PANEL_W, body.size.y)
	else:
		view.position = grid.position
		view.size = grid.size


# Swapping the tab strip for the path (and back) crossfades, so entering and
# leaving a subview does not pop. `_tabs_shown`/`_path_shown` are the logical
# state; the visibility flags lag by the tween.
func _set_tabs_row(show_tabs: bool, show_path: bool, animate := true) -> void:
	if _tabs_shown == show_tabs and _path_shown == show_path:
		return
	var leaving: Control = null
	if _tabs_shown and not show_tabs:
		leaving = tab_bar
	elif _path_shown and not show_path:
		leaving = breadcrumb
	var arriving: Control = null
	if show_tabs and not _tabs_shown:
		arriving = tab_bar
	elif show_path and not _path_shown:
		arriving = breadcrumb
	_tabs_shown = show_tabs
	_path_shown = show_path
	if _tabs_tween != null and _tabs_tween.is_valid():
		_tabs_tween.kill()
	if not animate or UiTransition.instant or not is_inside_tree() \
			or (leaving == null and arriving == null):
		UiTransition.cancel_owner(tab_bar)
		tab_bar.visible = show_tabs
		breadcrumb.visible = show_path
		tab_bar.modulate.a = 1.0
		breadcrumb.modulate.a = 1.0
		return
	UiTransition.fade_swap_controls(leaving, arriving, tab_bar)


func _crossfade_hints(updater: Callable = Callable()) -> void:
	if hints == null:
		return
	var fn := updater if updater.is_valid() else _update_hints
	UiTransition.fade_update_control(hints, fn, hints)


func _on_squad_view_changed(direction: int) -> void:
	_apply_tab_layout()
	_crossfade_hints()
	if direction == 0 or UiTransition.instant or not squad_view.visible:
		return
	if _slide_tween != null and _slide_tween.is_valid():
		_slide_tween.kill()
	var target := squad_view.position
	squad_view.pivot_offset = squad_view.size * 0.5
	squad_view.position = target + Vector2(28.0 * float(direction), 0.0)
	squad_view.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	squad_view.modulate.a = 0.0
	_slide_tween = create_tween().set_parallel(true)
	_slide_tween.tween_property(squad_view, "position", target, UiTokens.CROSS_TIME) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_slide_tween.tween_property(squad_view, "scale", Vector2.ONE, UiTokens.CROSS_TIME) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_slide_tween.tween_property(squad_view, "modulate:a", 1.0, UiTokens.CROSS_TIME) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


func _on_tab_selected(index: int) -> void:
	_set_section(index, signi(index - _tab))


func _switch_section(delta: int, suppress_landing := false) -> void:
	var target := posmod(_tab + delta, CareerHubModel.TABS.size())
	var tid := _tab_id(target)
	if suppress_landing and tid == "transfers":
		transfers_view.suppress_event()
	elif suppress_landing and tid == "office":
		office_view.suppress_event()
	elif suppress_landing and tid == "season":
		season_view.suppress_event()
	_set_section(target, delta)


func _set_section(index: int, direction: int) -> void:
	_tab = index
	if _career != null:
		_career.hub_tab = CareerHubModel.TAB_IDS[index]
	tab_bar.select_tab(index, false)
	_apply_tab()
	# Keep the strip focused only if it already had the focus; coming from a
	# tile lands on the new page's top-left tile.
	if _zone == Zone.TABS:
		_focus_tabs()
	else:
		_focus_first_tile()
	_play_section_entrance(direction)


func _play_section_entrance(direction: int) -> void:
	if direction == 0 or not is_inside_tree():
		return
	match _tab_id():
		"centre":
			grid.play_entrance(direction)
		"squad":
			_slide_in(squad_view, direction)
		"transfers":
			_slide_in(transfers_view, direction)
		"office":
			_slide_in(office_view, direction)
		"season":
			_slide_in(season_view, direction)
		_:
			_slide_in(placeholder, direction)


func _slide_in(node: Control, direction: int) -> void:
	if direction == 0 or UiTransition.instant or not node.visible:
		return
	if _slide_tween != null and _slide_tween.is_valid():
		_slide_tween.kill()
	var target := node.position
	node.position = target + Vector2(56.0 * float(direction), 0.0)
	node.modulate.a = 0.0
	_slide_tween = create_tween().set_parallel(true)
	_slide_tween.tween_property(node, "position", target, 0.30) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_slide_tween.tween_property(node, "modulate:a", 1.0, 0.26) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


func _freeze_grid_tiles(frozen: bool) -> void:
	for child in grid.get_children():
		if child is BentoTile:
			(child as BentoTile).set_visual_frozen(frozen)


func _snap_grid_tiles() -> void:
	for child in grid.get_children():
		if child is BentoTile:
			(child as BentoTile).snap_selection()


# A push at the edge of a section's own card grid: Up leaves for the main tab
# strip, Left/Right page through the sections, like the Centre dashboard.
func _on_grid_edge(direction: Vector2i) -> void:
	if _busy or _advancing:
		return
	_edge_handled = true
	call_deferred("_clear_edge_handled")
	if direction == Vector2i.UP:
		_focus_active_tab()
	elif direction == Vector2i.LEFT:
		_switch_section(-1, true)
	elif direction == Vector2i.RIGHT:
		_switch_section(1, true)


func _clear_edge_handled() -> void:
	_edge_handled = false


func _clear_cancel_handled() -> void:
	_cancel_handled = false


func _on_bar_focused() -> void:
	_zone = Zone.TABS
	if _tab_id() == "squad" and squad_view.visible:
		squad_view.blur()
	transfers_view.set_shell_focused(true)
	office_view.set_shell_focused(true)
	season_view.set_shell_focused(true)
	_update_hints()

func _on_tile_focused() -> void:
	_zone = Zone.GRID
	_update_hints()


func _focus_first_tile() -> void:
	if placeholder.visible:
		if placeholder.has_rows():
			placeholder.focus_first()
			_zone = Zone.GRID
		else:
			tab_bar.focus_tab(_tab)
			_zone = Zone.TABS
		_update_hints()
		return
	match _tab_id():
		"centre":
			if _match_day:
				play_tile.grab_focus()
			else:
				next_tile.grab_focus()
			_zone = Zone.GRID
		"squad":
			squad_view.focus_initial()
			get_viewport().gui_release_focus()
			_zone = Zone.GRID
		"transfers":
			transfers_view.set_shell_focused(false)
			transfers_view.focus_initial()
			_zone = Zone.GRID
		"office":
			office_view.set_shell_focused(false)
			office_view.focus_initial()
			_zone = Zone.GRID
		"season":
			season_view.set_shell_focused(false)
			season_view.focus_initial()
			_zone = Zone.GRID
		_:
			tab_bar.focus_tab(_tab)
			_zone = Zone.TABS
	_update_hints()


func _focus_active_tab() -> void:
	_focus_tabs()


func _focus_tabs() -> void:
	if _tab_id() == "squad" and squad_view.visible:
		squad_view.blur()
	transfers_view.set_shell_focused(true)
	office_view.set_shell_focused(true)
	season_view.set_shell_focused(true)
	tab_bar.focus_tab(_tab)
	_zone = Zone.TABS
	_update_hints()


func _open_transfers_tab() -> void:
	if CareerJobs.is_unemployed(_career):
		_open_browse_jobs()
		return
	_open_transfer_centre_overlay()


func _open_transfer_centre_overlay() -> void:
	if _transfer_centre_open or _inbox_open or _squad_screen != null or _plan_open \
			or _busy or _advancing or overlay.is_open() or _match_overlay.is_open():
		return
	_transfer_centre_open = true
	_busy = true
	var leaving := _active_section_node()
	if leaving != null and not leaving.visible:
		leaving = null
	if leaving == grid:
		_freeze_grid_tiles(true)
	var content_top := UiTokens.TAB_H + UiTokens.GAP
	transfers_view.position = Vector2(0.0, content_top)
	transfers_view.size = Vector2(UiTokens.PANEL_W, body.size.y - content_top)
	body.move_child(transfers_view, body.get_child_count() - 1)
	if not UiTransition.instant:
		transfers_view.modulate.a = 0.0
		transfers_view.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	transfers_view.set_shell_focused(false)
	var payload := {"return_route": {"tab": "centre"}}
	if CareerIncomingOffers.unread_count(_career) > 0:
		payload["tab"] = "received"
	transfers_view.open(_career, CareerSession.catalog, "centre", payload)
	breadcrumb.set_items(transfers_view.breadcrumb("centre"))
	breadcrumb.position = Vector2.ZERO
	if not UiTransition.instant:
		transfers_view.modulate.a = 0.0
		transfers_view.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	await UiTransition.crossfade_controls(leaving, transfers_view, [], [],
		func() -> void:
			_set_tabs_row(false, true, true)
			_crossfade_hints(), self)
	if not is_inside_tree():
		_busy = false
		return
	grid.visible = false
	squad_view.visible = false
	office_view.visible = false
	season_view.visible = false
	placeholder.visible = false
	if leaving != null:
		leaving.modulate.a = 1.0
		leaving.scale = Vector2.ONE
		if leaving == grid:
			_freeze_grid_tiles(false)
	transfers_view.modulate.a = 1.0
	transfers_view.scale = Vector2.ONE
	_busy = false
	if _transfer_centre_open:
		transfers_view.focus_initial()
	_update_hints()


func _close_transfer_centre_overlay() -> void:
	if not _transfer_centre_open:
		return
	_busy = true
	_cancel_handled = true
	call_deferred("_clear_cancel_handled")
	_transfer_centre_open = false
	_refresh_transfer_tile()
	var returning := _active_section_node()
	if returning != null:
		returning.visible = true
		body.move_child(returning, body.get_child_count() - 1)
		if not UiTransition.instant:
			returning.modulate.a = 0.0
			returning.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
		if _tab_id() == "centre":
			_freeze_grid_tiles(false)
			transfer_tile.grab_focus()
			_snap_grid_tiles()
			_zone = Zone.GRID
		else:
			_focus_first_tile()
		await UiTransition.crossfade_controls(transfers_view, returning, [], [],
			func() -> void:
				_set_tabs_row(true, false, true)
				_crossfade_hints(), self)
		if not is_inside_tree():
			_busy = false
			return
		returning.modulate.a = 1.0
		returning.scale = Vector2.ONE
	else:
		_set_tabs_row(true, false, true)
	transfers_view.close()
	transfers_view.modulate.a = 1.0
	transfers_view.scale = Vector2.ONE
	_busy = false
	_update_hints()


func _open_browse_jobs(subtab := "offers") -> void:
	_office_entry = "jobs"
	_office_payload = {"subtab": subtab}
	_zone = Zone.GRID
	var oidx := _index_for_tab("office")
	if oidx >= 0:
		_set_section(oidx, 1)
	_office_entry = "hub"
	_office_payload = {}


func _on_placeholder_row_pressed(_index: int) -> void:
	if CareerJobs.is_unemployed(_career):
		_open_browse_jobs()


func _active_section_node() -> Control:
	match _tab_id():
		"centre":
			return grid
		"squad":
			return squad_view
		"transfers":
			return transfers_view
		"office":
			return office_view
		"season":
			return season_view
	return placeholder


func _open_inbox(focus_msg_id := "") -> void:
	if _inbox_open or _transfer_centre_open or _squad_screen != null or _plan_open or _busy or _advancing \
			or overlay.is_open() or _match_overlay.is_open() or _inbox_view == null:
		return
	_inbox_open = true
	_inbox_dirty = false
	_inbox_from_tile = focus_msg_id.is_empty() and news_tile != null and news_tile.has_focus()
	_busy = true
	var leaving := _active_section_node()
	if leaving != null and not leaving.visible:
		leaving = null
	if leaving == grid:
		_freeze_grid_tiles(true)
	breadcrumb.set_items([UiText.t("menu.career"), UiText.t("career.hub.inbox.title")])
	breadcrumb.position = Vector2.ZERO
	var content_top := UiTokens.TAB_H + UiTokens.GAP
	_inbox_view.position = Vector2(0.0, content_top)
	_inbox_view.size = Vector2(UiTokens.PANEL_W, body.size.y - content_top)
	body.move_child(_inbox_view, body.get_child_count() - 1)
	if not UiTransition.instant:
		_inbox_view.modulate.a = 0.0
		_inbox_view.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	_inbox_view.open(_career, CareerSession.catalog, focus_msg_id)
	if not UiTransition.instant:
		_inbox_view.modulate.a = 0.0
		_inbox_view.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	await UiTransition.crossfade_controls(leaving, _inbox_view, [], [],
		func() -> void:
			_set_tabs_row(false, true, true)
			_crossfade_hints(), self)
	if not is_inside_tree():
		_busy = false
		return
	grid.visible = false
	squad_view.visible = false
	transfers_view.visible = false
	office_view.visible = false
	season_view.visible = false
	placeholder.visible = false
	if leaving != null:
		leaving.modulate.a = 1.0
		leaving.scale = Vector2.ONE
		if leaving == grid:
			_freeze_grid_tiles(false)
	_inbox_view.modulate.a = 1.0
	_inbox_view.scale = Vector2.ONE
	_busy = false
	if _inbox_open and _inbox_view != null:
		_inbox_view.focus_initial()
	_update_hints()


func _close_inbox(refocus := true) -> void:
	if not _inbox_open or _inbox_view == null:
		return
	_busy = true
	if not refocus:
		_inbox_open = false
		await _fade_out(_inbox_view)
		if not is_inside_tree():
			_busy = false
			return
		_inbox_view.close()
		_inbox_view.visible = false
		_inbox_view.modulate.a = 1.0
		_inbox_view.scale = Vector2.ONE
		if _inbox_dirty:
			_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
			_apply_snapshot()
		else:
			_refresh_inbox_tile()
		_inbox_dirty = false
		_busy = false
		_update_hints()
		return
	var was_dirty := _inbox_dirty
	_inbox_dirty = false
	if was_dirty:
		_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
		_apply_snapshot()
		# Keep _inbox_open = true across _apply_tab() so _apply_tab_layout() does
		# not prematurely flip _set_tabs_row before the crossfade frame starts.
		_apply_tab()
	else:
		_refresh_inbox_tile()
		var section := _active_section_node()
		if section != null:
			section.visible = true
	_inbox_open = false
	var returning := _active_section_node()
	if returning != null and returning.visible:
		body.move_child(returning, body.get_child_count() - 1)
		if not UiTransition.instant:
			returning.modulate.a = 0.0
			returning.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
		if _tab_id() == "centre":
			_freeze_grid_tiles(false)
			if _inbox_from_tile or not _match_day:
				news_tile.grab_focus()
			else:
				play_tile.grab_focus()
			_snap_grid_tiles()
			_zone = Zone.GRID
		else:
			_focus_first_tile()
		await UiTransition.crossfade_controls(_inbox_view, returning, [], [],
			func() -> void:
				_set_tabs_row(true, false, true)
				_crossfade_hints(), self)
		if not is_inside_tree():
			_busy = false
			return
		returning.modulate.a = 1.0
		returning.scale = Vector2.ONE
	else:
		_set_tabs_row(true, false, true)
	_inbox_view.close()
	_inbox_view.visible = false
	_inbox_view.modulate.a = 1.0
	_inbox_view.scale = Vector2.ONE
	_busy = false
	_update_hints()


func _on_inbox_changed() -> void:
	_inbox_dirty = true
	_apply_snapshot()
	_autosave()
	_update_hints()


func _on_inbox_meta_updated() -> void:
	_refresh_inbox_tile()
	_dirty = true
	_update_hints()


func _on_inbox_route(route: Dictionary) -> void:
	await _close_inbox(false)
	var tab := str(route.get("tab", ""))
	var view := str(route.get("view", ""))
	var subtab := str(route.get("subtab", ""))
	var player_id := str(route.get("player_id", ""))
	var scout_id := str(route.get("scout_id", ""))
	if tab == "transfers":
		_transfers_entry = view if not view.is_empty() else "hub"
		_transfers_payload = {
			"subtab": subtab,
			"player_id": player_id,
			"scout_id": scout_id,
		}
		_zone = Zone.GRID
		var tidx := _index_for_tab("transfers")
		if tidx >= 0:
			_set_section(tidx, 1)
		_transfers_entry = "hub"
		_transfers_payload = {}
		return
	if tab == "squad":
		_zone = Zone.GRID
		var sidx := _index_for_tab("squad")
		if sidx >= 0:
			_set_section(sidx, 1)
		if view == "centre":
			squad_view.open_centre(player_id)
			get_viewport().gui_release_focus()
		return
	if tab == "academy" or tab == "office":
		_office_entry = view if not view.is_empty() else "hub"
		_office_payload = {
			"subtab": subtab,
			"player_id": player_id,
			"scout_id": scout_id,
		}
		_zone = Zone.GRID
		var oidx := _index_for_tab("office")
		if oidx >= 0:
			_set_section(oidx, 1)
		_office_entry = "hub"
		_office_payload = {}
		return


# The shared Game Plan screen (same as the prematch hub / match pause) opened
# full-screen over the hub. It edits MatchLineup models; the career reads them
# back when the plan closes.
# Ticket 06 screens (contract talks, shirt number, release) replace the body
# under a breadcrumb, like the squad plan does.
func _open_squad_screen(action: String, player_id: String) -> void:
	if _squad_screen != null or _plan_open or _busy:
		return
	var path := str(SQUAD_SCREENS.get(action, ""))
	if path.is_empty() or not ResourceLoader.exists(path):
		return
	var script := load(path) as Script
	if script == null:
		return
	var screen := script.new() as Control
	if screen == null:
		return
	screen.name = "SquadAction"
	screen.position = Vector2(0.0, UiTokens.TAB_H + UiTokens.GAP)
	screen.size = Vector2(UiTokens.PANEL_W,
		body.size.y - UiTokens.TAB_H - UiTokens.GAP)
	screen.visible = false
	body.add_child(screen)
	_squad_screen = screen
	_squad_screen_kind = action
	if screen.has_signal("closed"):
		screen.connect("closed", _close_squad_screen)
	if screen.has_signal("changed"):
		screen.connect("changed", _on_squad_screen_changed)
	if not UiTransition.instant:
		screen.modulate.a = 0.0
		screen.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	screen.call("open", _career, CareerSession.catalog, {"player_id": player_id})
	screen.visible = true
	if not UiTransition.instant:
		screen.modulate.a = 0.0
		screen.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	breadcrumb.set_items([
		UiText.t("menu.career"),
		UiText.t("career.hub.tab.squad"),
		_squad_crumb_label(action),
	])
	breadcrumb.position = Vector2.ZERO
	_busy = true
	var leaving := squad_view if squad_view.visible else null
	await UiTransition.crossfade_controls(leaving, screen, [], [],
		func() -> void:
			_set_tabs_row(false, true, true)
			_crossfade_hints(), self)
	if not is_inside_tree():
		_busy = false
		return
	squad_view.visible = false
	squad_view.modulate.a = 1.0
	squad_view.scale = Vector2.ONE
	if is_instance_valid(screen):
		screen.modulate.a = 1.0
		screen.scale = Vector2.ONE
		if screen.has_method("focus_initial"):
			screen.focus_initial()
	_busy = false
	_update_hints()


func _close_squad_screen() -> void:
	if _squad_screen == null:
		return
	var screen := _squad_screen
	_squad_screen = null
	_squad_screen_kind = ""
	_busy = true
	var returning := squad_view if _tab_id() == "squad" else null
	if returning != null:
		returning.visible = true
		if not UiTransition.instant:
			returning.modulate.a = 0.0
			returning.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
		body.move_child(returning, body.get_child_count() - 1)
	await UiTransition.crossfade_controls(screen, returning, [], [],
		func() -> void:
			_apply_tab_layout()
			_crossfade_hints(), self)
	if not is_inside_tree():
		_busy = false
		return
	if is_instance_valid(screen):
		if screen.has_method("close"):
			screen.close()
		screen.queue_free()
	if returning != null:
		returning.modulate.a = 1.0
		returning.scale = Vector2.ONE
	_busy = false
	_update_hints()
	squad_view.focus_initial()


func _on_squad_screen_changed() -> void:
	_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
	_apply_snapshot()
	squad_view.refresh()
	_autosave()
	_update_hints()


func _open_plan_overlay() -> void:
	if _plan_open or _plan_transition or _busy or _advancing:
		return
	var opponent_id := 0
	var next = _snapshot.get("season", {}).get("next")
	if next is Dictionary:
		opponent_id = int((next.get("opponent", {}) as Dictionary).get("id", 0))
	var models := CareerPlan.build(CareerSession.catalog, _career,
		int(_career.club_id), opponent_id)
	ShellState.home_team = CareerSession.catalog.career_club(int(_career.club_id))
	ShellState.away_team = CareerSession.catalog.career_club(opponent_id) \
		if opponent_id > 0 else {}
	_plan.formation_source = CareerPlan.formation_source()
	_plan.formation_id = _career.formation
	_plan_initial_sig = _plan_signature()
	_plan.setup_prematch(models["home"], models["away"], [0])
	_plan_open = true
	_plan_transition = true
	plan_host.visible = true
	if not UiTransition.instant:
		plan_host.modulate.a = 0.0
		plan_host.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	_plan.open_plan()
	await UiTransition.crossfade_controls(panel_wrap, plan_host, [], [], Callable(), self)
	if not is_inside_tree():
		_plan_transition = false
		return
	panel_wrap.visible = false
	panel_wrap.modulate.a = 1.0
	panel_wrap.scale = Vector2.ONE
	plan_host.modulate.a = 1.0
	plan_host.scale = Vector2.ONE
	hints.visible = false
	_set_tabs_row(false, false, false)
	_sync_header_visibility()
	_plan_transition = false


func _plan_signature() -> String:
	if _career == null:
		return ""
	return "%s|%s|%s" % [
		_career.formation,
		",".join(_career.lineup),
		",".join(_career.bench_order),
	]


func _close_plan_overlay() -> void:
	if not _plan_open or _plan_transition:
		return
	_plan_transition = true
	var model: MatchLineup = _plan.lineup_model(0)
	if model != null:
		CareerPlan.apply(_career, model, _plan.formation_id)
	var plan_changed := _plan_signature() != _plan_initial_sig
	if plan_changed:
		_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
		_apply_snapshot()
		squad_view.refresh()
	_plan_open = false
	hints.visible = true
	if not UiTransition.instant:
		panel_wrap.modulate.a = 0.0
		panel_wrap.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	panel_wrap.visible = true
	_sync_header_visibility()
	_apply_tab_layout()
	_update_hints()
	await UiTransition.crossfade_controls(plan_host, panel_wrap, [], [], Callable(), self)
	if not is_inside_tree():
		_plan_transition = false
		return
	_plan.close_plan()
	plan_host.visible = false
	plan_host.modulate.a = 1.0
	plan_host.scale = Vector2.ONE
	panel_wrap.modulate.a = 1.0
	panel_wrap.scale = Vector2.ONE
	_plan_transition = false
	_focus_first_tile()
	if plan_changed:
		if UiTransition.instant:
			_autosave()
		else:
			call_deferred("_autosave")


func _plan_action(action: String, device := -1) -> bool:
	if _plan == null or _plan_transition:
		return true
	return _plan.handle_ui_action(action, device)


func _direction_action(direction: Vector2i) -> String:
	if direction == Vector2i.LEFT:
		return "left"
	if direction == Vector2i.RIGHT:
		return "right"
	if direction == Vector2i.UP:
		return "up"
	if direction == Vector2i.DOWN:
		return "down"
	return ""


func _on_nav_moved(direction: Vector2i) -> void:
	if _play_modal_open and _play_modal != null and _play_modal.is_open():
		_play_modal.move_focus(direction)
		return
	if _exit_modal_open and _exit_modal != null and _exit_modal.is_open():
		_exit_modal.move_focus(direction)
		return
	if _settings_open and _settings_screen != null:
		_settings_screen.handle_nav(direction)
		return
	if _office_modal != null and _office_modal.is_open():
		_office_modal.move_focus(direction)
		return
	if _edge_handled:
		return
	if _intro.is_open():
		return
	if _plan_open:
		_plan_action(_direction_action(direction))
		return
	if _match_overlay.is_open():
		if (_match_phase in ["matchday_results", "matchday_table", "matchday_bracket"]
				or (_match_phase == "season_review" and _review_step == 0)) \
				and (direction == Vector2i.UP or direction == Vector2i.DOWN):
			_match_overlay.scroll_step(-1 if direction == Vector2i.UP else 1)
		return
	if _busy or _advancing:
		return
	if _squad_screen != null or _inbox_open or _transfer_centre_open:
		_update_hints()
		return
	if overlay.is_open():
		if direction == Vector2i.UP or direction == Vector2i.DOWN:
			overlay.scroll_step(-1 if direction == Vector2i.UP else 1)
		return
	# The strip comes first: a custom-drawn section (squad, transfers) also
	# reads UiNav, so its move handler would eat Left/Right while the tabs have
	# focus and the sections would never page.
	if _zone == Zone.TABS:
		var tab_owner := get_viewport().gui_get_focus_owner()
		if tab_owner != null and not tab_bar.is_ancestor_of(tab_owner):
			if _tab_id() == "centre" and grid.is_ancestor_of(tab_owner):
				_zone = Zone.GRID
			elif _tab_id() == "transfers" and transfers_view.is_ancestor_of(tab_owner):
				_zone = Zone.GRID
				transfers_view.set_shell_focused(false)
			elif _tab_id() == "office" and office_view.is_ancestor_of(tab_owner):
				_zone = Zone.GRID
				office_view.set_shell_focused(false)
			elif _tab_id() == "season" and season_view.is_ancestor_of(tab_owner):
				_zone = Zone.GRID
				season_view.set_shell_focused(false)
	if _zone == Zone.TABS:
		if direction == Vector2i.LEFT:
			_switch_section(-1)
		elif direction == Vector2i.RIGHT:
			_switch_section(1)
		elif direction == Vector2i.DOWN:
			_focus_first_tile()
		return
	if _tab_id() == "centre":
		# The Centre dashboard follows the tiles' real positions: the next-match
		# tile spans the top-left, the table the top-right, Transfer Centre sits
		# under the next-match tile. Edge pushes page sections / reach the tabs.
		var cur_focus := get_viewport().gui_get_focus_owner() as Control
		if cur_focus == null or not grid.is_ancestor_of(cur_focus):
			_focus_first_tile()
			return
		var neighbour := _focus_grid_neighbour(direction)
		if neighbour != null:
			neighbour.grab_focus()
			return
		if direction == Vector2i.UP:
			_focus_active_tab()
		elif direction == Vector2i.LEFT:
			_switch_section(-1, true)
		elif direction == Vector2i.RIGHT:
			_switch_section(1, true)
		return
	if _tab_id() == "squad" and squad_view.visible:
		if squad_view.handle_moved(direction):
			return
		if squad_view.current_view() != "overview":
			return
		if direction == Vector2i.UP:
			_focus_active_tab()
		elif direction == Vector2i.LEFT:
			_switch_section(-1, true)
		elif direction == Vector2i.RIGHT:
			_switch_section(1, true)
		return
	if _tab_id() == "transfers" and transfers_view.visible and (_zone != Zone.TABS or _transfers_overlay()):
		_update_hints()
		return
	if _tab_id() == "office" and office_view.visible and (_zone != Zone.TABS or _office_overlay()):
		_update_hints()
		return
	if _tab_id() == "season" and season_view.visible and (_zone != Zone.TABS or _season_overlay()):
		_update_hints()
		return


# Nearest focusable tile in the pushed direction, measured on the real rects:
# the dashboard's cells have different spans, so a hardcoded row/column map
# drifts away from what the player sees.
func _focus_grid_neighbour(direction: Vector2i) -> Control:
	var current := get_viewport().gui_get_focus_owner() as Control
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
	# The focused tile is pushed/scaled by a few px; the tolerance keeps a tall
	# top-row tile recognised as the top row.
	var index := FocusGrid.neighbour(rects, current.get_global_rect(), direction,
		UiTokens.SELECTED_PUSH * 2.0)
	return tiles[index] if index >= 0 else null


func _on_nav_confirmed() -> void:
	if _play_modal_open and _play_modal != null and _play_modal.is_open():
		_play_modal.activate_focused()
		return
	if _exit_modal_open and _exit_modal != null and _exit_modal.is_open():
		_exit_modal.activate_focused()
		return
	if _settings_open and _settings_screen != null:
		_settings_screen.handle_confirm()
		return
	if _office_modal != null and _office_modal.is_open():
		_office_modal.activate_focused()
		return
	if _intro.is_open():
		_close_intro()
		return
	if _plan_open:
		_plan_action("confirm")
		return
	if _match_overlay.is_open():
		if Time.get_ticks_msec() < _match_confirm_guard_until:
			return
		_match_action()
		return
	if _advancing:
		_stop_advance()
		return
	if _busy or overlay.is_open():
		return
	if _squad_screen != null or _inbox_open or _transfer_centre_open:
		_update_hints()
		return
	if _zone == Zone.TABS:
		_focus_first_tile()
		return
	if _tab_id() == "squad" and squad_view.visible:
		squad_view.handle_confirmed()
		return
	if _tab_id() == "transfers" and transfers_view.visible and (_zone != Zone.TABS or _transfers_overlay()):
		_update_hints()
		return
	if _tab_id() == "office" and office_view.visible and (_zone != Zone.TABS or _office_overlay()):
		_update_hints()
		return
	if _tab_id() == "season" and season_view.visible and (_zone != Zone.TABS or _season_overlay()):
		_update_hints()
		return
	var focus := get_viewport().gui_get_focus_owner()
	if focus == null and _tab_id() == "centre":
		_focus_first_tile()
		return
	if focus is BaseButton and not (focus as BaseButton).disabled:
		(focus as BaseButton).pressed.emit()


func _on_nav_cancelled() -> void:
	if _play_modal_open and _play_modal != null and _play_modal.is_open():
		_play_modal.close()
		return
	if _exit_modal_open and _exit_modal != null and _exit_modal.is_open():
		_exit_modal.close()
		return
	if _settings_open and _settings_screen != null:
		if not _busy:
			_settings_screen.handle_cancel()
		return
	if _office_modal != null and _office_modal.is_open():
		_office_modal.close()
		return
	if _cancel_handled:
		_cancel_handled = false
		return
	if _intro.is_open():
		_close_intro()
		return
	if _plan_open:
		if not _plan_action("cancel"):
			_close_plan_overlay()
		return
	if _match_overlay.is_open():
		_match_back()
		return
	if _busy or _advancing:
		return
	if _squad_screen != null or _inbox_open or _transfer_centre_open:
		_update_hints()
		return
	if overlay.is_open():
		_close_overlay()
		return
	if UiNav.event_was_modal():
		return
	if _tab_id() == "squad" and squad_view.visible and squad_view.handle_cancelled():
		return
	if _tab_id() == "transfers" and transfers_view.visible and (_zone != Zone.TABS or _transfers_overlay()):
		_update_hints()
		return
	if _tab_id() == "office" and office_view.visible and (_zone != Zone.TABS or _office_overlay()):
		_update_hints()
		return
	if _tab_id() == "season" and season_view.visible and (_zone != Zone.TABS or _season_overlay()):
		_update_hints()
		return
	if _tab_id() != "centre":
		var cidx := maxi(0, _index_for_tab("centre"))
		_set_section(cidx, -1)
		return
	_exit()


func _on_nav_tab_previous(suppress_landing := true) -> void:
	if _play_modal_open or _exit_modal_open or _settings_open or _intro.is_open():
		return
	if overlay.is_open():
		if not _busy:
			overlay.switch_competition(-1)
			hints.setup(_overlay_hints())
		return
	if _plan_open:
		_plan_action("tab_prev")
		return
	if _busy or _advancing or overlay.is_open() or _match_overlay.is_open() \
			or _squad_screen != null or _inbox_open or _transfer_centre_open:
		return
	if _tab_id() == "squad" and squad_view.visible and squad_view.handle_tab(-1):
		return
	if _transfers_overlay() or _office_overlay() or _season_overlay():
		# A transfers/office/season sub-screen owns the tab keys itself; on the
		# landing the strip still pages through the sections.
		return
	_switch_section(-1, suppress_landing)


func _on_nav_tab_next(suppress_landing := true) -> void:
	if _play_modal_open or _exit_modal_open or _settings_open or _intro.is_open():
		return
	if overlay.is_open():
		if not _busy:
			overlay.switch_competition(1)
			hints.setup(_overlay_hints())
		return
	if _plan_open:
		_plan_action("tab_next")
		return
	if _busy or _advancing or overlay.is_open() or _match_overlay.is_open() \
			or _squad_screen != null or _inbox_open or _transfer_centre_open:
		return
	if _tab_id() == "squad" and squad_view.visible and squad_view.handle_tab(1):
		return
	if _transfers_overlay() or _office_overlay() or _season_overlay():
		return
	_switch_section(1, suppress_landing)


# A transfers sub-screen is open (search, centre, offer, network…): it owns the
# tab keys and its own hints, the landing strip does not.
func _transfers_overlay() -> bool:
	return (_tab_id() == "transfers" or _transfer_centre_open) \
		and transfers_view.visible and transfers_view.is_overlay()


func _office_overlay() -> bool:
	return _tab_id() == "office" and office_view.visible and office_view.is_overlay()


func _season_overlay() -> bool:
	return _tab_id() == "season" and season_view.visible and season_view.is_overlay()


func _on_season_view_changed() -> void:
	_apply_tab_layout()
	_update_hints()


func _on_season_opening(view: String) -> void:
	if view == "hub":
		_set_tabs_row(true, false)
		_crossfade_hints()
		return
	breadcrumb.set_items(season_view.breadcrumb(view))
	breadcrumb.position = Vector2.ZERO
	_set_tabs_row(false, true)
	_crossfade_hints()
	season_view.set_shell_focused(false)
	_zone = Zone.GRID


func _on_season_changed() -> void:
	_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
	_apply_snapshot()
	if not CareerJobs.is_unemployed(_career):
		squad_view.refresh()
	if UiTransition.instant:
		_autosave()
	else:
		call_deferred("_autosave")
	_update_hints()


func _on_world_data_dirty() -> void:
	# Viewing/simulating another league only mutates career.data["world_leagues"]:
	# own club, squad, table and fixtures are unchanged, so skip the expensive
	# snapshot/squad rebuild and just mark dirty (saved on next autosave/exit).
	_dirty = true


func _open_overlay_for_competition(competition_id: String) -> void:
	_open_overlay(competition_id)


func _on_season_transfer_route(view: String, payload: Dictionary) -> void:
	if CareerJobs.is_unemployed(_career):
		return
	_transfers_entry = view if not view.is_empty() else "hub"
	_transfers_payload = payload.duplicate(true)
	_zone = Zone.GRID
	var tidx := _index_for_tab("transfers")
	if tidx >= 0:
		_set_section(tidx, -1)
	_transfers_entry = "hub"
	_transfers_payload = {}


func _on_transfers_return_requested(route: Dictionary) -> void:
	var tab := str(route.get("tab", ""))
	if tab == "centre" and _transfer_centre_open:
		_close_transfer_centre_overlay()
		return
	if tab == "season":
		_season_entry = str(route.get("view", "hub"))
		_season_payload = route.get("payload", {}) if route.get("payload") is Dictionary else {}
		_zone = Zone.GRID
		var sidx := _index_for_tab("season")
		if sidx >= 0:
			_set_section(sidx, 1)
		_season_entry = "hub"
		_season_payload = {}


func _on_season_squad_player(player_id: String) -> void:
	if CareerJobs.is_unemployed(_career):
		return
	_zone = Zone.GRID
	var sidx := _index_for_tab("squad")
	if sidx >= 0:
		_set_section(sidx, -1)
	squad_view.open_centre(player_id)
	get_viewport().gui_release_focus()


func _on_season_inbox_requested() -> void:
	_open_inbox()


func _on_table_tile_pressed() -> void:
	if CareerJobs.is_unemployed(_career):
		_open_browse_jobs()
		return
	var sec := table_tile.active_section_name()
	if sec == "TABLE":
		_open_overlay()
		return
	if sec == "SCORERS":
		_season_entry = "player_stats"
		_season_payload = {
			"tab": "goals",
			"scope": "my_competitions",
			"competition_id": _career.league_id,
		}
		_zone = Zone.GRID
		var sidx := _index_for_tab("season")
		if sidx >= 0:
			_set_section(sidx, 1)
		_season_entry = "hub"
		_season_payload = {}
		return
	# Remaining SOON sections (FIXTURES, TOP TRANSFERS, NEW TRANSFERS) are no-op.


func _on_office_view_changed() -> void:
	_apply_tab_layout()
	_update_hints()


func _on_office_opening(view: String) -> void:
	if view == "hub":
		_set_tabs_row(true, false)
		_crossfade_hints()
		return
	breadcrumb.set_items(office_view.breadcrumb(view))
	breadcrumb.position = Vector2.ZERO
	_set_tabs_row(false, true)
	_crossfade_hints()
	office_view.set_shell_focused(false)
	_zone = Zone.GRID


func _on_office_changed() -> void:
	_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
	_apply_snapshot()
	if not CareerJobs.is_unemployed(_career):
		squad_view.refresh()
	_autosave()
	_update_hints()


func office_modal() -> UiModal:
	return _office_modal


func choose_modal_action(action_id: String) -> void:
	if _office_modal != null and _office_modal.is_open():
		_on_office_modal_action(action_id)


func _on_retention_requested(ctx: Dictionary) -> void:
	if _office_modal == null:
		return
	_modal_context = ctx.duplicate(true)
	var kind := str(ctx.get("kind", "resign"))
	var gp := UiNav.using_gamepad()
	var confirm_key := "A" if gp else "ENTER"
	if kind == "resign" and not bool(ctx.get("needs_retention", false)):
		var mid := bool(ctx.get("mid_season", false))
		var penalty_text := UiText.t("career.hub.resign.penalty_mid") if mid \
			else UiText.t("career.hub.resign.penalty_none")
		_office_modal.open(
			UiText.t("career.hub.resign.prompt", {"detail": penalty_text}),
			[
				{"id": "confirm_resign", "label": UiText.t("career.hub.resign.confirm"), "key": confirm_key},
				{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": "B" if gp else "ESC"},
			]
		)
		return
	var ret: Dictionary = ctx.get("retention", {})
	var new_sal := UiText.format_money(int(ret.get("new_salary", 0)), true)
	var bud_bonus := UiText.format_money(int(ret.get("budget_bonus", 0)))
	var target_name := str(ctx.get("club_name", ""))
	var reason_line := UiText.t("career.hub.retention.reason_results")
	if not target_name.is_empty():
		reason_line = UiText.t("career.hub.retention.reason_approach", {
			"club": UiText.ltr_isolate(target_name),
		})
	var msg := UiText.t("career.hub.retention.prompt", {
		"reason": reason_line,
		"salary": new_sal,
		"bonus": bud_bonus,
	})
	_office_modal.open(msg, [
		{"id": "stay", "label": UiText.t("career.hub.retention.stay"), "key": confirm_key},
		{"id": "leave", "label": UiText.t("career.hub.retention.leave"), "key": confirm_key},
	])


func _on_office_modal_action(action_id: String) -> void:
	var ctx := _modal_context.duplicate(true)
	_modal_context = {}
	if _office_modal != null and _office_modal.is_open():
		_office_modal.close()
	var kind := str(ctx.get("kind", ""))
	if action_id == "cancel":
		return
	if action_id == "confirm_resign" or (action_id == "leave" and kind == "resign"):
		CareerJobs.enter_unemployed(_career, CareerSession.catalog, "resigned")
		_on_club_switched()
		return
	if action_id == "stay":
		var ret: Dictionary = ctx.get("retention", {})
		var oid := str(ctx.get("offer_id", ""))
		CareerJobs.accept_retention(_career, ret, oid)
		if _inbox_open and _inbox_view != null:
			_inbox_view.open(_career, CareerSession.catalog)
		_on_office_changed()
		office_view.refresh()
		return
	if action_id == "leave" and (kind == "offer" or kind == "inbox_offer"):
		if _busy:
			return
		var oid := str(ctx.get("offer_id", ""))
		var offer: Dictionary = ctx.get("offer", {})
		if offer.is_empty() and not oid.is_empty():
			offer = CareerJobs.find_offer(_career, oid)
		var cid := str(ctx.get("club_id", offer.get("club_id", "")))
		if not cid.is_empty():
			_busy = true
			var busy := get_node_or_null("/root/UiBusy")
			var tok := -1
			if busy != null:
				tok = int(busy.call("begin", -1, Color(-1.0, 0.0, 0.0, 0.0), true))
			var res := await CareerJobs.switch_club_async(
				get_tree(), _career, CareerSession.catalog, cid, offer)
			if busy != null and tok >= 0:
				busy.call("end", tok)
			_busy = false
			if not is_inside_tree():
				return
			if bool(res.get("ok", false)):
				if _inbox_open and _inbox_view != null:
					_inbox_view.open(_career, CareerSession.catalog)
				_on_club_switched()


func _on_office_modal_closed() -> void:
	_modal_context = {}


func _on_club_switched() -> void:
	if _squad_screen != null:
		_close_squad_screen()
	if _transfer_centre_open:
		_transfer_centre_open = false
		transfers_view.close()
	_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
	if not CareerJobs.is_unemployed(_career):
		squad_view.setup(_career, CareerSession.catalog)
	_apply_snapshot()
	_apply_tab()
	office_view.refresh()
	season_view.refresh()
	_autosave()
	_update_hints()


func _on_squad_state_changed() -> void:
	_update_hints()


func _on_squad_pointer_focused() -> void:
	_zone = Zone.GRID
	_update_hints()


func _on_squad_changed() -> void:
	_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
	_apply_snapshot()
	_autosave()
	_update_hints()


func _on_transfers_view_changed() -> void:
	if _transfer_centre_open and _busy:
		return
	_apply_tab_layout()
	_update_hints()


# The row fades together with the view fade, so entering/leaving the search
# does not look delayed.
func _on_transfers_opening(view: String) -> void:
	if _transfer_centre_open and _busy:
		return
	if view == "hub":
		_set_tabs_row(true, false)
		_crossfade_hints()
		return
	breadcrumb.set_items(transfers_view.breadcrumb(view))
	breadcrumb.position = Vector2.ZERO
	_set_tabs_row(false, true)
	_crossfade_hints()
	# The sub-screen owns the keys now: leave the tab-strip zone, otherwise an
	# arrow pages the main sections (and closes the screen) instead of the screen
	# itself.
	transfers_view.set_shell_focused(false)
	_zone = Zone.GRID


func _on_transfers_changed() -> void:
	_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
	_apply_snapshot()
	squad_view.refresh()
	_autosave()
	_update_hints()


func _on_transfers_exit() -> void:
	_cancel_handled = true
	call_deferred("_clear_cancel_handled")
	_zone = Zone.GRID
	var cidx := maxi(0, _index_for_tab("centre"))
	_set_section(cidx, -1)


func _on_transfers_tab(delta: int) -> void:
	_switch_section(delta)


func _show_tick_event(events: Array) -> void:
	if events.is_empty():
		return
	var last = events[-1]
	if last is Dictionary:
		hints.set_status(UiText.resolve_record(last, "message"))


func _on_device_changed(_gamepad: bool) -> void:
	if _plan_open:
		if _plan != null:
			_plan.refresh_hints()
		return
	if _match_overlay.is_open():
		if _match_phase == "season_review":
			hints.setup(_season_review_hints())
			hints.set_status(_season_review_note())
		else:
			hints.setup(_match_hints())
			hints.set_status(_match_note())
		return
	if overlay.is_open():
		hints.setup(_overlay_hints())
		return
	_update_hints()


func _input(event: InputEvent) -> void:
	if _settings_open and _settings_screen != null:
		if not _settings_screen.is_capturing():
			return
		var captured := false
		if event is InputEventKey:
			captured = _settings_screen.handle_key(event as InputEventKey)
		elif event is InputEventJoypadButton:
			captured = _settings_screen.handle_joy(event as InputEventJoypadButton)
		elif event is InputEventJoypadMotion:
			captured = _settings_screen.handle_motion(event as InputEventJoypadMotion)
		if captured:
			get_viewport().set_input_as_handled()
		return
	if _play_modal_open or _exit_modal_open:
		return
	if _plan_open:
		if _is_details_event(event):
			get_viewport().set_input_as_handled()
			_plan_action("details")
		elif _is_key(event, KEY_Q):
			get_viewport().set_input_as_handled()
			_plan_action("tab_prev")
		elif _is_key(event, KEY_E):
			get_viewport().set_input_as_handled()
			_plan_action("tab_next")
		return
	if _match_overlay.is_open():
		if _match_phase == "live" and _is_skip_event(event):
			get_viewport().set_input_as_handled()
			_finish_simulation()
		return
	if _intro.is_open():
		return
	if overlay.is_open():
		if _busy:
			return
		if _is_details_event(event):
			get_viewport().set_input_as_handled()
			_open_rules_from_screen()
		elif _is_key(event, KEY_Q):
			get_viewport().set_input_as_handled()
			overlay.switch_competition(-1)
			hints.setup(_overlay_hints())
		elif _is_key(event, KEY_E):
			get_viewport().set_input_as_handled()
			overlay.switch_competition(1)
			hints.setup(_overlay_hints())
		return
	if _busy or _advancing or _inbox_open or _transfer_centre_open or UiNav.is_modal() \
			or _transfers_overlay() or _office_overlay() or _season_overlay():
		return
	if _squad_screen == null and (_tab_id() != "transfers" or _zone == Zone.TABS):
		# On the Transfers landing the transfer screen reads Q/E itself, but
		# while the main strip is focused the hub must page the sections.
		if _is_key(event, KEY_Q):
			get_viewport().set_input_as_handled()
			_on_nav_tab_previous(false)
			return
		if _is_key(event, KEY_E):
			get_viewport().set_input_as_handled()
			_on_nav_tab_next(false)
			return
	if _tab_id() == "squad" and squad_view.visible and _is_details_event(event):
		get_viewport().set_input_as_handled()
		squad_view.handle_details()
		return
	if _squad_screen != null:
		return
	var wants_save := false
	if event is InputEventKey:
		var key := event as InputEventKey
		wants_save = key.pressed and not key.echo and (
			key.keycode == KEY_S or key.physical_keycode == KEY_S)
	elif event is InputEventJoypadButton:
		var button := event as InputEventJoypadButton
		wants_save = button.pressed and button.button_index == JOY_BUTTON_START
	if wants_save:
		get_viewport().set_input_as_handled()
		_save()


func _on_next_pressed() -> void:
	if _intro.is_open():
		return
	if _advancing:
		_stop_advance()
		return
	if _busy:
		return
	if CareerJobs.is_unemployed(_career):
		var next_win := CareerJobs.next_offer_window_date(_career.date)
		_sim_start = _career.date
		_sim_date = _career.date
		if UiTransition.instant:
			_advance_instant(next_win)
			return
		_advancing = true
		_advance_token += 1
		_render_simulation()
		_run_advance(next_win, _advance_token)
		return
	var next = _snapshot.get("season", {}).get("next")
	if not (next is Dictionary):
		var season_end := CareerSeason.season_end(_career)
		if _career.date < season_end:
			_sim_start = _career.date
			_sim_date = _career.date
			if UiTransition.instant:
				_advance_instant(season_end)
				return
			_advancing = true
			_advance_token += 1
			_render_simulation()
			_run_advance(season_end, _advance_token)
			return
		_open_season_review()
		return
	var match_date := str(next.get("date", ""))
	if _career.date >= match_date:
		hints.set_status(UiText.t("career.hub.status.match_day_pending"))
		return
	_sim_start = _career.date
	_sim_date = _career.date
	if UiTransition.instant:
		_advance_instant(match_date)
		return
	_advancing = true
	_advance_token += 1
	_render_simulation()
	_run_advance(match_date, _advance_token)


func _render_simulation() -> void:
	next_tile.setup(CareerHubModel.next_tile(_snapshot, _sim_date, _sim_start))


func _step_calendar_day(day: String, cached_clubs: Array = [],
		cached_strengths: Dictionary = {}) -> Dictionary:
	var ok := false
	if CareerJobs.is_unemployed(_career):
		ok = CareerSeason.advance_unemployed(_career, day)
	else:
		var next_fixture := CareerSeason.next_fixture(_career)
		if next_fixture.is_empty():
			ok = CareerSeason.advance_days(_career, day)
		else:
			var clubs := cached_clubs if not cached_clubs.is_empty() else _league_clubs()
			var strengths := cached_strengths if not cached_strengths.is_empty() else _strengths(clubs)
			ok = CareerSeason.advance_to(_career, day, clubs, strengths, CareerSession.catalog)
	if not ok:
		return {
			"ok": false,
			"error": CareerSeason.last_error,
			"inbox_stop_id": "",
			"intros": [],
			"changed": false,
			"events": [],
		}
	var tick := CareerAdvance.tick(_career, CareerSession.catalog, day)
	var intros := [] if CareerJobs.is_unemployed(_career) \
		else CareerIntro.pending(_career, day, CareerSession.catalog)
	return {
		"ok": true,
		"error": "",
		"inbox_stop_id": str(tick.get("inbox_stop_id", "")),
		"intros": intros,
		"changed": bool(tick.get("changed", false)),
		"events": tick.get("events", []),
	}


func _step_calendar_day_async(day: String, cached_clubs: Array = [],
		cached_strengths: Dictionary = {}) -> Dictionary:
	var ok := false
	if CareerJobs.is_unemployed(_career):
		ok = CareerSeason.advance_unemployed(_career, day)
	else:
		var next_fixture := CareerSeason.next_fixture(_career)
		if next_fixture.is_empty():
			ok = CareerSeason.advance_days(_career, day)
		else:
			var clubs := cached_clubs if not cached_clubs.is_empty() else _league_clubs()
			var strengths := cached_strengths if not cached_strengths.is_empty() else _strengths(clubs)
			var busy := get_node_or_null("/root/UiBusy")
			var tok := -1
			if busy != null:
				tok = int(busy.call("begin", -1, Color(-1.0, 0.0, 0.0, 0.0), false))
			ok = await CareerSeason.advance_to_async(
				get_tree(), _career, day, clubs, strengths, CareerSession.catalog)
			if busy != null and tok >= 0:
				busy.call("end", tok)
			if not is_inside_tree():
				return {"ok": false, "error": "", "inbox_stop_id": "", "intros": [],
					"changed": false, "events": []}
	if not ok:
		return {
			"ok": false,
			"error": CareerSeason.last_error,
			"inbox_stop_id": "",
			"intros": [],
			"changed": false,
			"events": [],
		}
	var tick := CareerAdvance.tick(_career, CareerSession.catalog, day)
	var intros := [] if CareerJobs.is_unemployed(_career) \
		else CareerIntro.pending(_career, day, CareerSession.catalog)
	return {
		"ok": true,
		"error": "",
		"inbox_stop_id": str(tick.get("inbox_stop_id", "")),
		"intros": intros,
		"changed": bool(tick.get("changed", false)),
		"events": tick.get("events", []),
	}


func _advance_instant(target: String) -> void:
	_last_inbox_stop_id = ""
	var clubs: Array = []
	var strengths: Dictionary = {}
	if not CareerJobs.is_unemployed(_career) and not CareerSeason.next_fixture(_career).is_empty():
		clubs = _league_clubs()
		strengths = _strengths(clubs)
	var last_events: Array = []
	while _career.date < target:
		var next_day := CareerSeason.add_days(_career.date, 1)
		if next_day > target:
			next_day = target
		var step := _step_calendar_day(next_day, clubs, strengths)
		if not bool(step.get("ok", false)):
			hints.set_status(str(step.get("error", "")), true)
			_apply_snapshot()
			return
		for facts in step.get("intros", []):
			CareerIntro.mark_seen(_career, str(facts.get("competition", "")))
		var evs: Array = step.get("events", [])
		if not evs.is_empty():
			last_events = evs
		var stop_id := str(step.get("inbox_stop_id", ""))
		if not stop_id.is_empty():
			_last_inbox_stop_id = stop_id
			break
	_finish_advance(_career.date, last_events)


func _run_advance(match_date: String, token: int) -> void:
	_last_inbox_stop_id = ""
	var clubs: Array = []
	var strengths: Dictionary = {}
	if not CareerJobs.is_unemployed(_career) and not CareerSeason.next_fixture(_career).is_empty():
		clubs = _league_clubs()
		strengths = _strengths(clubs)
	var last_events: Array = []
	while _advancing and _advance_token == token and _sim_date < match_date:
		await get_tree().create_timer(ADVANCE_TICK).timeout
		if not is_inside_tree() or not _advancing or _advance_token != token:
			return
		_sim_date = CareerSeason.add_days(_sim_date, 1)
		if _sim_date > match_date:
			_sim_date = match_date
		var step := await _step_calendar_day_async(_sim_date, clubs, strengths)
		if not is_inside_tree() or not _advancing or _advance_token != token:
			return
		if not bool(step.get("ok", false)):
			_advancing = false
			_sim_start = ""
			_sim_date = ""
			hints.set_status(str(step.get("error", "")), true)
			_apply_snapshot()
			return
		_render_simulation()
		var evs: Array = step.get("events", [])
		if not evs.is_empty():
			last_events = evs
		var intros: Array = step.get("intros", [])
		var stop_id := str(step.get("inbox_stop_id", ""))
		if not intros.is_empty():
			_pending_inbox_stop_id = stop_id
			_pause_for_intro(intros, match_date, last_events)
			return
		if not stop_id.is_empty():
			_last_inbox_stop_id = stop_id
			_finish_advance(_sim_date, last_events)
			_open_inbox(stop_id)
			return
	if _advancing and _advance_token == token:
		_finish_advance(_sim_date, last_events)


func _pause_for_intro(intros: Array, target: String, events: Array = []) -> void:
	# The calendar stands on the day the club first reaches the tournament; the
	# popup closes back into the same advance (or opens Inbox if a stop email
	# arrived on the same morning).
	_intro_queue = intros
	_intro_target = target
	_finish_advance(_sim_date, events)
	_show_intro()


func _show_intro() -> void:
	if _intro_queue.is_empty():
		if not _pending_inbox_stop_id.is_empty():
			var stop_id := _pending_inbox_stop_id
			_pending_inbox_stop_id = ""
			_intro_target = ""
			_last_inbox_stop_id = stop_id
			_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
			_apply_snapshot()
			_autosave()
			_open_inbox(stop_id)
			return
		_resume_advance()
		return
	var facts: Dictionary = _intro_queue.pop_front()
	CareerIntro.mark_seen(_career, str(facts.get("competition", "")))
	_intro.setup(facts)
	_intro.open()
	_autosave()


func _close_intro() -> void:
	_intro.close()
	if _intro_from_screen:
		# The rules popup was opened from the tournament screen: the screen is
		# still behind it, so the calendar must not resume.
		_intro_from_screen = false
		hints.setup(_overlay_hints())
		return
	_show_intro()


func _open_rules_from_screen() -> void:
	if _intro.is_open() or not overlay.is_open():
		return
	var section := overlay.current_section()
	var id := str(section.get("base_id", section.get("id", "")))
	if id.is_empty():
		return
	var facts := CareerIntro.facts(_career, id, CareerSession.catalog)
	if not str(section.get("phase", "")).is_empty():
		# Apertura/Clausura are separate tournaments: the shared league facts
		# must not title the Apertura card with the league's Clausura name.
		facts["label"] = str(section.get("label", facts.get("label", "")))
	_intro.setup(facts)
	_intro.open()
	_intro_from_screen = true


func _resume_advance() -> void:
	var target := _intro_target
	_intro_target = ""
	if target.is_empty() or target <= _career.date:
		_apply_snapshot()
		return
	_sim_start = _career.date
	_sim_date = _career.date
	if UiTransition.instant:
		_advance_instant(target)
		return
	_advancing = true
	_advance_token += 1
	_render_simulation()
	_run_advance(target, _advance_token)


func _stop_advance() -> void:
	if not _advancing:
		return
	_finish_advance(_career.date)


func _finish_advance(final_date: String, events: Array = []) -> void:
	_advancing = false
	_advance_token += 1
	_sim_start = ""
	_sim_date = ""
	_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
	_apply_snapshot()
	next_tile.play_advance_in()
	if not _autosave():
		return
	_show_tick_event(events)
	var next = _snapshot.get("season", {}).get("next")
	var round_no := int(next.get("round", 0)) if next is Dictionary else 0
	hints.set_status(UiText.t("career.hub.status.advanced", {
		"date": CareerHubModel.short_date(final_date),
		"round": round_no,
	}))


func _open_season_review() -> void:
	if _busy or _advancing or _match_overlay.is_open():
		return
	_review_transition = CareerSeason.transition(CareerSession.catalog, _career)
	if _review_transition.is_empty():
		hints.set_status(CareerSeason.last_error if not CareerSeason.last_error.is_empty()
			else UiText.t("career.hub.err.season_complete"), true)
		return
	_review = _review_transition.get("review", {})
	_review_step = 0
	_match_phase = "season_review"
	_match_return_tile = null
	_busy = true
	_render_match_overlay()
	_match_overlay.open()
	var extras_out: Array[Control] = []
	if header_bar != null and header_bar.visible:
		extras_out.append(header_bar)
	await UiTransition.crossfade_controls(body, _match_overlay.card(), extras_out, [], Callable(), self)
	if not is_inside_tree():
		_busy = false
		return
	body.visible = false
	body.modulate.a = 1.0
	body.scale = Vector2.ONE
	if header_bar != null:
		header_bar.modulate.a = 1.0
	_sync_header_visibility()
	_match_overlay.card().modulate.a = 1.0
	_match_overlay.card().scale = Vector2.ONE
	_update_hints()
	_busy = false


func _start_new_season() -> void:
	if _busy:
		return
	var transition := _review_transition
	if transition.is_empty():
		transition = CareerSeason.transition(CareerSession.catalog, _career)
	if transition.is_empty():
		hints.set_status(CareerSeason.last_error, true)
		return
	# Close the review first; the new season starts on the next day (July 1).
	await _close_match_overlay()
	if not is_inside_tree():
		return
	_review_transition = transition
	await _commit_next_season()


func _commit_next_season() -> void:
	if _busy:
		return
	_busy = true
	_advancing = false
	_advance_token += 1
	_sim_start = ""
	_sim_date = ""
	var transition := _review_transition
	_review_transition = {}
	var busy := get_node_or_null("/root/UiBusy")
	var tok := -1
	if busy != null:
		tok = int(busy.call("begin", -1, Color(-1.0, 0.0, 0.0, 0.0), true))
	var ok := await CareerSeason.next_season_async(
		get_tree(), _career, CareerSession.catalog, transition)
	if not is_inside_tree():
		if busy != null and tok >= 0:
			busy.call("end", tok)
		_busy = false
		return
	if not ok:
		hints.set_status(CareerSeason.last_error, true)
		_apply_snapshot()
		if busy != null and tok >= 0:
			busy.call("end", tok)
		_busy = false
		return
	_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
	_apply_snapshot()
	next_tile.play_advance_in()
	var saved := _autosave()
	if busy != null and tok >= 0:
		busy.call("end", tok)
	_busy = false
	if not saved:
		return
	hints.set_status(UiText.t("career.hub.status.season_begins", {
		"season": CareerHubModel.season_label(_career.season_start),
		"date": CareerHubModel.short_date(_career.season_start),
	}))


func _show_review_step(step: int) -> void:
	# Same shell transition as the matchday results -> table swap.
	if _busy or not _match_overlay.is_open():
		return
	_busy = true
	await _fade_out(_match_overlay.card())
	_review_step = step
	_render_match_overlay()
	await _fade_in(_match_overlay.card())
	_busy = false


func play_modal() -> UiModal:
	return _play_modal


func _on_play_pressed() -> void:
	if _busy or _advancing or _match_overlay.is_open() or _play_modal_open or _play_modal == null:
		return
	var fixture := CareerSeason.next_fixture(_career)
	if fixture.is_empty():
		hints.set_status(UiText.t("career.hub.err.season_complete"), true)
		return
	if _career.date < str(fixture.get("date", "")):
		hints.set_status(UiText.t("career.hub.err.advance_first"), true)
		return
	var home_club := CareerSession.catalog.career_club(int(fixture.get("home", 0)))
	var away_club := CareerSession.catalog.career_club(int(fixture.get("away", 0)))
	var home_name := str(home_club.get("name", fixture.get("home", "")))
	var away_name := str(away_club.get("name", fixture.get("away", "")))
	var comp_id := str(fixture.get("competition", _career.league_id))
	var comp_name := _competition_name(comp_id)
	var gp := UiNav.using_gamepad()
	var confirm_key := "A" if gp else "ENTER"
	if DisplayServer.get_name() != "headless" and not _match_scenes_preloaded:
		_match_scenes_preloaded = true
		ResourceLoader.load_threaded_request(CONTROLLER_SELECT_SCENE, "PackedScene")
		ResourceLoader.load_threaded_request(NETWORK_HOST_SCENE, "PackedScene")
	_prepared_play_ctx = {}
	_play_modal_open = true
	UiNav.push_modal(_play_modal)
	_play_modal.open(
		UiText.t("career.hub.play_modal.prompt", {
			"home": UiText.ltr_isolate(home_name),
			"away": UiText.ltr_isolate(away_name),
			"competition": UiText.ltr_isolate(comp_name),
		}),
		[
			{"id": "local", "label": UiText.t("career.hub.play_modal.local"), "key": confirm_key},
			{"id": "online", "label": UiText.t("career.hub.play_modal.online"), "key": confirm_key},
		]
	)
	if DisplayServer.get_name() != "headless":
		call_deferred("_prepare_play_context")


func _prepare_play_context() -> void:
	if not _play_modal_open or not _prepared_play_ctx.is_empty():
		return
	# Wait until the modal open animation finishes so SQLite hydration does not
	# hitch the modal fade-in, while completing before the user clicks an option.
	await get_tree().create_timer(UiTokens.SCREEN_IN + 0.04).timeout
	if not is_inside_tree() or not _play_modal_open or not _prepared_play_ctx.is_empty():
		return
	_prepared_play_ctx = CareerMatchContext.build(CareerSession.catalog, _career, "local")


func _on_play_modal_action(action_id: String) -> void:
	if action_id != "local" and action_id != "online":
		if _play_modal != null and _play_modal.is_open():
			_play_modal.close()
		return
	var mode := "local" if action_id == "local" else "online_host"
	var ctx: Dictionary = {}
	if not _prepared_play_ctx.is_empty():
		ctx = _prepared_play_ctx
		_prepared_play_ctx = {}
		ctx["mode"] = mode
	else:
		ctx = CareerMatchContext.build(CareerSession.catalog, _career, mode)
	if ctx.is_empty():
		if _play_modal != null and _play_modal.is_open():
			_play_modal.close()
		hints.set_status(CareerMatchContext.last_error, true)
		return
	if UiTransition.instant:
		if _play_modal != null and _play_modal.is_open():
			_play_modal.close()
	else:
		# Fold the open modal + window scrim into the scene crossfade (behind the
		# raised incoming scene) and stop any in-flight modal open tween so they
		# fade out smoothly with PanelWrap.
		_play_modal_open = false
		if _play_modal != null:
			_play_modal._kill_tween()
			UiNav.pop_modal(_play_modal)
			_play_modal.add_to_group(&"ui_transition_target")
		var scrim := get_node_or_null(UiModalShell.WINDOW_SCRIM_NAME)
		if scrim != null:
			scrim.add_to_group(&"ui_transition_target")
	CareerSession.pending_match = ctx
	CareerSession.return_focus_tile = "play"
	_leave(CONTROLLER_SELECT_SCENE if mode == "local" else NETWORK_HOST_SCENE)


func _on_play_modal_closed() -> void:
	_play_modal_open = false
	_prepared_play_ctx = {}
	if _play_modal != null:
		UiNav.pop_modal(_play_modal)
	if is_inside_tree() and _tab_id() == "centre" and _match_day \
			and play_tile != null and play_tile.visible:
		play_tile.grab_focus()
		_snap_grid_tiles()
		_zone = Zone.GRID
		_update_hints()


func _on_simulation_pressed() -> void:
	if _busy or _advancing or _match_overlay.is_open():
		return
	_busy = true
	_match_setup = _build_match_setup()
	if _match_setup.is_empty():
		_busy = false
		return
	_match_result = {}
	_matchday = {}
	_match_phase = "setup"
	_match_minute = 0
	_match_confirm_guard_until = 0
	_match_return_tile = simulation_tile
	_busy = false
	_open_match_overlay()


func _open_match_overlay() -> void:
	if _match_overlay.is_open() or _busy:
		return
	_busy = true
	_render_match_overlay()
	_match_overlay.open()
	if _match_phase == "matchday_results" and not UiTransition.instant:
		_match_confirm_guard_until = Time.get_ticks_msec() + 300
	var extras_out: Array[Control] = []
	if header_bar != null and header_bar.visible:
		extras_out.append(header_bar)
	await UiTransition.crossfade_controls(body, _match_overlay.card(), extras_out, [], Callable(), self)
	if not is_inside_tree():
		_busy = false
		return
	body.visible = false
	body.modulate.a = 1.0
	body.scale = Vector2.ONE
	if header_bar != null:
		header_bar.modulate.a = 1.0
	_sync_header_visibility()
	_match_overlay.card().modulate.a = 1.0
	_match_overlay.card().scale = Vector2.ONE
	_busy = false


func _close_match_overlay() -> void:
	if not _match_overlay.is_open() or _busy:
		return
	_busy = true
	_match_token += 1
	_match_phase = ""
	_match_confirm_guard_until = 0
	_matchday_bracket_cache = {}
	_matchday_bracket_comp = ""
	_last_played_fixture = {}
	_review = {}
	_review_step = 0
	_review_transition = {}
	_match_overlay.close()
	_snapshot = CareerFactory.snapshot(CareerSession.catalog, _career)
	_apply_snapshot()
	if CareerJobs.is_unemployed(_career):
		_apply_tab()
	body.visible = true
	if not UiTransition.instant:
		body.modulate.a = 0.0
		body.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	var extras_in: Array[Control] = []
	if header_bar != null:
		header_bar.visible = true
		if not UiTransition.instant:
			header_bar.modulate.a = 0.0
		extras_in.append(header_bar)
	await UiTransition.crossfade_controls(_match_overlay.card(), body, [], extras_in, Callable(), self)
	if not is_inside_tree():
		_busy = false
		return
	_match_overlay.hide_card()
	_match_overlay.card().modulate.a = 1.0
	_match_overlay.card().scale = Vector2.ONE
	body.modulate.a = 1.0
	body.scale = Vector2.ONE
	if header_bar != null:
		header_bar.modulate.a = 1.0
	_sync_header_visibility()
	hints.set_status("")
	_update_hints()
	var return_tile := _match_return_tile
	_match_return_tile = null
	if _tab_id() == "centre" and return_tile != null and return_tile.visible \
			and not (return_tile is BaseButton and (return_tile as BaseButton).disabled):
		return_tile.grab_focus()
		_snap_grid_tiles()
		_zone = Zone.GRID
	else:
		_focus_first_tile()
	_busy = false
	if not _pending_inbox_stop_id.is_empty():
		var stop_id := _pending_inbox_stop_id
		_pending_inbox_stop_id = ""
		_last_inbox_stop_id = stop_id
		if not UiTransition.instant:
			_open_inbox(stop_id)


func _render_match_overlay() -> void:
	if _match_phase == "season_review":
		_match_overlay.render_season_review(_review, _review_step,
			CareerSession.catalog.career_club(int(_career.club_id)),
			_career.season_start)
		hints.setup(_season_review_hints())
		hints.set_status(_season_review_note())
		return
	if _match_phase in ["setup", "live", "done"]:
		_match_overlay.render_simulation(
			_match_setup, _match_result, _match_phase, _match_minute)
	elif _match_phase in ["matchday_results", "matchday_table", "matchday_bracket"]:
		var step := "results" if _match_phase == "matchday_results" else (
			"bracket" if _match_phase == "matchday_bracket" else "table")
		var bracket_model := _matchday_bracket_model() if _has_matchday_bracket() else {}
		_match_overlay.render_matchday(_matchday, step, bracket_model)
	hints.setup(_match_hints())
	hints.set_status(_match_note())


func _match_action() -> void:
	if _busy:
		return
	match _match_phase:
		"season_review":
			if _review_step == 0:
				_show_review_step(1)
			else:
				_start_new_season()
		"setup":
			_begin_simulation()
		"live":
			_finish_simulation()
		"done":
			_show_matchday("results")
		"matchday_results":
			if not (_matchday.get("standings", []) as Array).is_empty():
				_show_matchday("table")
			elif _has_matchday_bracket():
				_show_matchday("bracket")
			else:
				_close_match_overlay()
		"matchday_table", "matchday_bracket":
			_close_match_overlay()


func _match_back() -> void:
	if _busy:
		return
	match _match_phase:
		"season_review":
			if _review_step == 1:
				_show_review_step(0)
			else:
				_close_match_overlay()
		"setup", "matchday_results":
			_close_match_overlay()
		"matchday_table", "matchday_bracket":
			_show_matchday("results")


func _begin_simulation() -> void:
	if _match_phase != "setup":
		return
	_busy = true
	var ok := await _play_current_match_async()
	if not is_inside_tree():
		_busy = false
		return
	if not ok:
		_busy = false
		return
	_match_phase = "live"
	_match_minute = 0
	_match_token += 1
	_render_match_overlay()
	_busy = false
	_run_match_clock(_match_token)


func _finish_simulation() -> void:
	if _match_phase != "live":
		return
	_match_token += 1
	_match_minute = 90
	_match_phase = "done"
	_render_match_overlay()


func _show_matchday(step: String) -> void:
	if _busy:
		return
	if _matchday.is_empty():
		_matchday = _matchday_data()
	_busy = true
	await _fade_out(_match_overlay.card())
	if step == "results":
		_match_phase = "matchday_results"
	elif step == "bracket":
		_match_phase = "matchday_bracket"
	else:
		_match_phase = "matchday_table"
	_render_match_overlay()
	await _fade_in(_match_overlay.card())
	_busy = false


func _has_matchday_bracket() -> bool:
	if not (_matchday.get("standings", []) as Array).is_empty():
		return false
	if not bool(_matchday.get("has_bracket", false)):
		return false
	return not _matchday_bracket_model().is_empty()


func _matchday_bracket_model() -> Dictionary:
	var comp_id := str(_matchday.get("competition_id", ""))
	if comp_id.is_empty() or _career == null or CareerSession.catalog == null:
		return {}
	if CareerJobs.is_unemployed(_career):
		return {}
	if comp_id == _matchday_bracket_comp and not _matchday_bracket_cache.is_empty():
		return _matchday_bracket_cache
	_matchday_bracket_comp = comp_id
	_matchday_bracket_cache = {}
	var full := CareerTournamentModel.screen(_snapshot, _career, CareerSession.catalog)
	var comps: Array = full.get("competitions", [])
	var sections: Dictionary = full.get("sections", {})
	var matched_comp: Dictionary = {}
	for raw_c in comps:
		if not (raw_c is Dictionary):
			continue
		var c: Dictionary = raw_c
		if str(c.get("id", "")) == comp_id or str(c.get("base_id", "")) == comp_id:
			matched_comp = c.duplicate(true)
			break
	if matched_comp.is_empty():
		return {}
	var matched_id := str(matched_comp.get("id", ""))
	var sec = sections.get(matched_id, {})
	if not (sec is Dictionary) or (sec as Dictionary).is_empty():
		return {}
	var view_kind := str((sec as Dictionary).get("view", ""))
	if view_kind not in ["bracket", "stages", "match"]:
		return {}
	matched_comp["current"] = true
	_matchday_bracket_cache = {
		"competitions": [matched_comp],
		"sections": {matched_id: sec},
		"club_id": str(full.get("club_id", _career.club_id)),
	}
	return _matchday_bracket_cache


func _run_match_clock(token: int) -> void:
	while _match_phase == "live" and _match_token == token and _match_minute < 90:
		await get_tree().create_timer(1.0).timeout
		if not is_inside_tree() or _match_phase != "live" or _match_token != token:
			return
		_match_minute += 1
		if _match_minute >= 90:
			_finish_simulation()
			return
		_render_match_overlay()


func _play_current_match() -> bool:
	var fixture := CareerSeason.next_fixture(_career)
	if fixture.is_empty():
		hints.set_status(UiText.t("career.hub.err.season_complete"), true)
		return false
	if _career.date < str(fixture.get("date", "")):
		hints.set_status(UiText.t("career.hub.err.advance_first"), true)
		return false
	if _match_setup.is_empty():
		hints.set_status(UiText.t("career.hub.err.lineup_not_ready"), true)
		return false
	var match_date := str(fixture.get("date", _career.date))
	_last_played_fixture = fixture.duplicate(true)
	var league_clubs := _league_clubs()
	var strengths := _strengths(league_clubs)
	if CareerSeason.play_next_match(_career, league_clubs, strengths, CareerSession.catalog).is_empty():
		hints.set_status(CareerSeason.last_error, true)
		return false
	var fid := str(fixture.get("id", ""))
	var score = _career.results.get(fid)
	if not (score is Dictionary):
		hints.set_status(UiText.t("career.hub.err.no_result"), true)
		return false
	_match_result = CareerMatch.build_match_simulation(
		_career.seed, fixture, _match_setup, score)
	if not (_career.data.get("match_events") is Dictionary):
		_career.data["match_events"] = {}
	_career.data["match_events"][fid] = CareerMatchEvents.from_own_match(
		fixture, _match_setup, score, _match_result)
	var comp_id := str(fixture.get("competition", _career.league_id))
	var match_events := CareerCondition.apply_match_outcome(
		_career, fixture, _match_setup, _match_result, comp_id)
	CareerFinances.on_match_played(
		_career, CareerSession.catalog, fixture, score,
		str(fixture.get("home", "")) == _career.club_id)
	CareerSummary.on_match_played(_career, CareerSession.catalog, fixture, score)
	var board_res := CareerBoard.on_match_played(_career, CareerSession.catalog, fixture, score, _match_setup)
	if bool(board_res.get("sacked", false)):
		CareerJobs.enter_unemployed(_career, CareerSession.catalog, "sacked")
	CareerInbox.ingest_events(_career, CareerSession.catalog, match_events, match_date)
	var tick := CareerAdvance.tick(_career, CareerSession.catalog)
	if not str(tick.get("inbox_stop_id", "")).is_empty():
		_pending_inbox_stop_id = str(tick.get("inbox_stop_id", ""))
	if bool(tick.get("changed", false)):
		_show_tick_event(tick.get("events", []))
	return _autosave()


func _play_current_match_async() -> bool:
	var fixture := CareerSeason.next_fixture(_career)
	if fixture.is_empty():
		hints.set_status(UiText.t("career.hub.err.season_complete"), true)
		return false
	if _career.date < str(fixture.get("date", "")):
		hints.set_status(UiText.t("career.hub.err.advance_first"), true)
		return false
	if _match_setup.is_empty():
		hints.set_status(UiText.t("career.hub.err.lineup_not_ready"), true)
		return false
	var match_date := str(fixture.get("date", _career.date))
	_last_played_fixture = fixture.duplicate(true)
	var league_clubs := _league_clubs()
	var strengths := _strengths(league_clubs)
	var busy := get_node_or_null("/root/UiBusy")
	var tok := -1
	if busy != null:
		tok = int(busy.call("begin", -1, Color(-1.0, 0.0, 0.0, 0.0), false))
	var played := await CareerSeason.play_next_match_async(
		get_tree(), _career, league_clubs, strengths, CareerSession.catalog)
	if busy != null and tok >= 0:
		busy.call("end", tok)
	if not is_inside_tree():
		return false
	if played.is_empty():
		hints.set_status(CareerSeason.last_error, true)
		return false
	var fid := str(fixture.get("id", ""))
	var score = _career.results.get(fid)
	if not (score is Dictionary):
		hints.set_status(UiText.t("career.hub.err.no_result"), true)
		return false
	_match_result = CareerMatch.build_match_simulation(
		_career.seed, fixture, _match_setup, score)
	if not (_career.data.get("match_events") is Dictionary):
		_career.data["match_events"] = {}
	_career.data["match_events"][fid] = CareerMatchEvents.from_own_match(
		fixture, _match_setup, score, _match_result)
	var comp_id := str(fixture.get("competition", _career.league_id))
	var match_events := CareerCondition.apply_match_outcome(
		_career, fixture, _match_setup, _match_result, comp_id)
	CareerFinances.on_match_played(
		_career, CareerSession.catalog, fixture, score,
		str(fixture.get("home", "")) == _career.club_id)
	CareerSummary.on_match_played(_career, CareerSession.catalog, fixture, score)
	var board_res := CareerBoard.on_match_played(_career, CareerSession.catalog, fixture, score, _match_setup)
	if bool(board_res.get("sacked", false)):
		CareerJobs.enter_unemployed(_career, CareerSession.catalog, "sacked")
	CareerInbox.ingest_events(_career, CareerSession.catalog, match_events, match_date)
	var tick := CareerAdvance.tick(_career, CareerSession.catalog)
	if not str(tick.get("inbox_stop_id", "")).is_empty():
		_pending_inbox_stop_id = str(tick.get("inbox_stop_id", ""))
	if bool(tick.get("changed", false)):
		_show_tick_event(tick.get("events", []))
	return _autosave()


func _build_match_setup() -> Dictionary:
	var fixture := CareerSeason.next_fixture(_career)
	if fixture.is_empty():
		hints.set_status(UiText.t("career.hub.err.season_complete"), true)
		return {}
	if _career.date < str(fixture.get("date", "")):
		hints.set_status(UiText.t("career.hub.err.advance_first"), true)
		return {}
	var catalog := CareerSession.catalog
	var clubs := {}
	for club_id in [str(fixture.get("home", "")), str(fixture.get("away", ""))]:
		clubs[club_id] = catalog.career_club(int(club_id))
	var our_players := CareerSquad.roster(catalog, _career, _career.club_id, false)
	if our_players.is_empty():
		hints.set_status(UiText.t("career.hub.err.squad_missing"), true)
		return {}
	var our_ids: Array = []
	for player in our_players:
		our_ids.append(str(player.get("id", "")))
	CareerCondition.ensure_player_states(_career, our_ids)
	CareerCondition.recover_condition(_career, _career.date)
	var blocked := CareerCondition.blocked_player_ids(_career)
	var own_home := str(fixture.get("home", "")) == _career.club_id
	var home_players := our_players if own_home \
		else CareerSquad.roster(catalog, _career, int(fixture.get("home", "")), false)
	var away_players := our_players if not own_home \
		else CareerSquad.roster(catalog, _career, int(fixture.get("away", "")), false)
	var home_lineup := CareerMatch.build_lineup(
		home_players,
		_career.lineup if own_home else [],
		_career.bench_order if own_home else [],
		blocked if own_home else [],
		_career.formation if own_home else CareerFormations.DEFAULT)
	var away_lineup := CareerMatch.build_lineup(
		away_players,
		_career.lineup if not own_home else [],
		_career.bench_order if not own_home else [],
		blocked if not own_home else [],
		_career.formation if not own_home else CareerFormations.DEFAULT)
	var own_lineup := home_lineup if own_home else away_lineup
	var starters: Array = []
	for slot in own_lineup.get("slots", []):
		starters.append(str(slot.get("player", {}).get("id", "")))
	var bench: Array = []
	for player in own_lineup.get("bench", []):
		bench.append(str(player.get("id", "")))
	_career.lineup = starters
	_career.bench_order = bench
	var comp_id := str(fixture.get("competition", _career.league_id))
	return CareerMatch.build_match_setup(
		_career, fixture, _competition_name(comp_id), clubs, home_lineup, away_lineup)


func _matchday_data() -> Dictionary:
	var clubs := {}
	for club in _league_clubs():
		var club_id := str(club.get("id", ""))
		clubs[club_id] = CareerSession.catalog.career_club(int(club_id))
	var comp_id := str(_last_played_fixture.get("competition", _career.league_id)) \
		if not _last_played_fixture.is_empty() else _career.league_id
	return CareerSeason.matchday_state(
		_career, clubs, _competition_name(comp_id),
		_last_played_fixture, CareerSession.catalog)


func _competition_name(comp_id: String) -> String:
	if comp_id.is_empty() or comp_id == _career.league_id:
		return TournamentNames.label(_career.league_id, _league_name())
	var fallback := comp_id
	for entry in _career.data.get("competitions", []):
		if entry is Dictionary and str((entry as Dictionary).get("id", "")) == comp_id:
			var lbl := str((entry as Dictionary).get("label", (entry as Dictionary).get("name", "")))
			if not lbl.is_empty():
				fallback = lbl
				break
	if fallback == comp_id and CareerSession.catalog != null:
		var lg := CareerSession.catalog.league_by_id(comp_id)
		if not lg.is_empty() and not str(lg.get("name", "")).is_empty():
			fallback = str(lg.get("name", ""))
	return TournamentNames.label(comp_id, fallback)


func _league_clubs() -> Array:
	# The career composition is authoritative: after promotion/relegation it
	# differs from the club rows' database league.
	var catalog := CareerSession.catalog
	if _career.league_club_ids.is_empty():
		return catalog.all_teams_for_league(_career.league_id)
	var clubs: Array = []
	for club_id in _career.league_club_ids:
		var club := catalog.career_club(int(club_id))
		if not club.is_empty():
			clubs.append(club)
	return clubs


func _strengths(league_clubs: Array) -> Dictionary:
	var strengths := {}
	for club in league_clubs:
		var club_id := str(club.get("id", ""))
		strengths[club_id] = CareerSeason.squad_strength(CareerSquad.roster(
			CareerSession.catalog, _career, int(club_id), false))
	return strengths


func _league_name() -> String:
	return str(_snapshot.get("club", {}).get("league_name", ""))


func _match_note() -> String:
	match _match_phase:
		"setup":
			return UiText.t("career.hub.match.note_setup")
		"live":
			return UiText.t("career.hub.match.note_live")
		"done":
			return UiText.t("career.hub.match.note_done")
		"matchday_results":
			return UiText.t("career.hub.match.note_results")
		"matchday_table":
			return UiText.t("career.hub.match.note_table")
		"matchday_bracket":
			return UiText.t("career.hub.match.note_bracket")
		"season_review":
			return _season_review_note()
	return ""


func _season_review_note() -> String:
	return UiText.t("career.hub.review.note_review") if _review_step == 0 \
		else UiText.t("career.hub.review.note_new_season")


func _season_review_hints() -> Array:
	var next_label := UiText.t("career.hub.hint.next") if _review_step == 0 \
		else UiText.t("career.hub.hint.start_season")
	var back_label := UiText.t("hints.close") if _review_step == 0 \
		else UiText.t("career.hub.hint.table")
	if UiNav.using_gamepad():
		return [
			{"keys": ["A"], "label": next_label},
			{"keys": ["B"], "label": back_label},
		]
	return [
		{"keys": ["ENTER"], "label": next_label},
		{"keys": ["ESC"], "label": back_label},
	]


func _match_hints() -> Array:
	var gamepad := UiNav.using_gamepad()
	match _match_phase:
		"setup":
			return [
				{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.hub.hint.start")},
				{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("hints.back")},
			]
		"live":
			return [{"keys": ["Y"] if gamepad else ["R"], "label": UiText.t("career.hub.hint.skip")}]
		"done":
			return [{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.hub.hint.continue")}]
		"matchday_results":
			var has_table := not (_matchday.get("standings", []) as Array).is_empty()
			if has_table:
				return [
					{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.hub.hint.table")},
					{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("career.hub.hint.hub")},
				]
			if _has_matchday_bracket():
				return [
					{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.hub.hint.bracket")},
					{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("career.hub.hint.hub")},
				]
			return [
				{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.hub.hint.hub")},
			]
		"matchday_table", "matchday_bracket":
			return [
				{"keys": ["L-STICK"] if gamepad else ["↑", "↓"], "label": UiText.t("hints.scroll")},
				{"keys": ["A"] if gamepad else ["ENTER"], "label": UiText.t("career.hub.hint.hub")},
				{"keys": ["B"] if gamepad else ["ESC"], "label": UiText.t("career.hub.hint.results")},
			]
	return []


func _is_key(event: InputEvent, code: Key) -> bool:
	if not (event is InputEventKey):
		return false
	var key := event as InputEventKey
	return key.pressed and not key.echo \
		and (key.keycode == code or key.physical_keycode == code)


func _is_details_event(event: InputEvent) -> bool:
	if event is InputEventKey:
		var key := event as InputEventKey
		return key.pressed and not key.echo \
			and (key.keycode == KEY_R or key.physical_keycode == KEY_R)
	if event is InputEventJoypadButton:
		var button := event as InputEventJoypadButton
		return button.pressed and button.button_index == JOY_BUTTON_Y
	return false


func _is_skip_event(event: InputEvent) -> bool:
	if event is InputEventKey:
		var key := event as InputEventKey
		return key.pressed and not key.echo \
			and (key.keycode == KEY_R or key.physical_keycode == KEY_R)
	if event is InputEventJoypadButton:
		var button := event as InputEventJoypadButton
		return button.pressed and button.button_index == JOY_BUTTON_Y
	return false


func _open_overlay(competition_id := "") -> void:
	if CareerJobs.is_unemployed(_career):
		_open_browse_jobs()
		return
	if overlay.is_open() or _busy or _advancing or _match_overlay.is_open() \
			or _transfer_centre_open:
		return
	_busy = true
	if _tab_id() == "centre":
		_freeze_grid_tiles(true)
	overlay.setup(CareerTournamentModel.screen(_snapshot, _career,
		CareerSession.catalog))
	if not competition_id.is_empty():
		if overlay.has_method("select_competition"):
			overlay.call("select_competition", competition_id)
		else:
			var comps: Array = overlay.get("_model").get("competitions", [])
			for step in comps.size():
				if overlay.current_id() == competition_id:
					break
				overlay.switch_competition(1)
	overlay.open()
	if not UiTransition.instant:
		overlay.card().modulate.a = 0.0
		overlay.card().scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	var extras_out: Array[Control] = []
	if header_bar != null and header_bar.visible:
		extras_out.append(header_bar)
	await UiTransition.crossfade_controls(body, overlay.card(), extras_out, [],
		func() -> void: _crossfade_hints(func() -> void: hints.setup(_overlay_hints())), self)
	if not is_inside_tree():
		_busy = false
		return
	body.visible = false
	body.modulate.a = 1.0
	body.scale = Vector2.ONE
	if _tab_id() == "centre":
		_freeze_grid_tiles(false)
	if header_bar != null:
		header_bar.modulate.a = 1.0
	_sync_header_visibility()
	overlay.card().modulate.a = 1.0
	overlay.card().scale = Vector2.ONE
	_busy = false


func _close_overlay() -> void:
	if not overlay.is_open() or _busy:
		return
	_busy = true
	overlay.close()
	if _tab_id() == "season" and season_view != null and season_view.is_overlay():
		var sub := season_view.subview(season_view.current_view())
		if sub != null and sub.has_method("arm_modal_guard"):
			sub.call("arm_modal_guard")
	body.visible = true
	if not UiTransition.instant:
		body.modulate.a = 0.0
		body.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	var extras_in: Array[Control] = []
	if header_bar != null:
		header_bar.visible = true
		if not UiTransition.instant:
			header_bar.modulate.a = 0.0
		extras_in.append(header_bar)
	if _tab_id() == "centre":
		_freeze_grid_tiles(false)
		table_tile.grab_focus()
		_snap_grid_tiles()
		_zone = Zone.GRID
	else:
		var node := _active_section_node()
		if node != null and node.has_method("focus_initial"):
			node.call("focus_initial")
		_zone = Zone.GRID
	await UiTransition.crossfade_controls(overlay.card(), body, [], extras_in,
		func() -> void: _crossfade_hints(), self)
	if not is_inside_tree():
		_busy = false
		return
	overlay.hide_card()
	overlay.card().modulate.a = 1.0
	overlay.card().scale = Vector2.ONE
	body.modulate.a = 1.0
	body.scale = Vector2.ONE
	if header_bar != null:
		header_bar.modulate.a = 1.0
	_sync_header_visibility()
	_update_hints()
	_busy = false


func _fade_out(node: Control) -> void:
	node.pivot_offset = node.size * 0.5
	if UiTransition.instant:
		node.modulate.a = 0.0
		node.scale = Vector2.ONE * UiTransition.SCALE_FROM
		return
	var tween := create_tween().set_parallel(true)
	tween.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tween.tween_property(node, "modulate:a", 0.0, UiTransition.OUT_TIME)
	tween.tween_property(node, "scale", Vector2.ONE * UiTransition.SCALE_FROM,
		UiTransition.OUT_TIME)
	await tween.finished


func _fade_in(node: Control) -> void:
	node.pivot_offset = node.size * 0.5
	if UiTransition.instant:
		node.modulate.a = 1.0
		node.scale = Vector2.ONE
		return
	node.modulate.a = 0.0
	node.scale = Vector2.ONE * UiTransition.SCALE_FROM
	# Absorb any preceding heavy setup/save frame delta while invisible so the
	# first tween step never jumps past alpha 0.5 in a single frame.
	if is_inside_tree():
		await get_tree().process_frame
		if not is_inside_tree() or not is_instance_valid(node):
			return
		node.pivot_offset = node.size * 0.5
	var tween := create_tween().set_parallel(true)
	tween.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tween.tween_property(node, "modulate:a", 1.0, UiTransition.IN_TIME)
	tween.tween_property(node, "scale", Vector2.ONE, UiTransition.IN_TIME)
	await tween.finished


func _save() -> bool:
	if _career == null:
		return false
	_career.touch()
	var store := CareerSession.store if CareerSession.store != null else CareerSaveStore.new()
	if not store.save(_career):
		hints.set_status(store.last_error, true)
		return false
	CareerSession.store = store
	_dirty = false
	hints.set_status(UiText.t("career.hub.status.saved", {"time": _timestamp(_career.updated_at)}))
	return true


func _autosave() -> bool:
	if _career == null:
		return false
	if _career.autosave:
		return _save()
	_dirty = true
	return true


func is_dirty() -> bool:
	return _dirty


func is_settings_open() -> bool:
	return _settings_open


func settings_screen() -> SettingsScreen:
	return _settings_screen


func exit_modal() -> UiModal:
	return _exit_modal


func open_settings() -> void:
	if _settings_open or _busy or _advancing or _plan_open or _match_overlay.is_open() \
			or overlay.is_open() or _intro.is_open() or _exit_modal_open or _transfer_centre_open:
		return
	if _settings_screen == null or _career == null:
		return
	_settings_open = true
	_busy = true
	if _tab_id() == "season" and season_view != null:
		season_view.call("_freeze_landing", true)
	if not UiTransition.instant:
		settings_host.modulate.a = 0.0
		settings_host.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	settings_host.visible = true
	_settings_screen.set_scrim(false)
	_settings_screen.size = UiTokens.DESIGN_SIZE
	var opts := _career.match_settings()
	_settings_screen.open({
		"career": true,
		"close_on_cancel": false,
		"animate_close": true,
		"options": {
			"difficulty": float(opts.get("difficulty", 0.8)),
			"duration": float(opts.get("duration", MatchPackage.DEFAULT_DURATION)),
			"editable": true,
		},
		"autosave": _career.autosave,
	})
	_settings_screen.snap_tiles()
	await UiTransition.crossfade_controls(panel_wrap, settings_host, [], [], Callable(), self)
	if not is_inside_tree():
		_busy = false
		return
	panel_wrap.visible = false
	panel_wrap.modulate.a = 1.0
	panel_wrap.scale = Vector2.ONE
	if _tab_id() == "season" and season_view != null:
		season_view.call("_freeze_landing", false)
	_sync_header_visibility()
	settings_host.modulate.a = 1.0
	settings_host.scale = Vector2.ONE
	_busy = false


func _on_settings_closed() -> void:
	if not _settings_open or _busy:
		return
	_busy = true
	_settings_open = false
	if _settings_screen != null:
		_settings_screen.freeze_tiles(true)
	if season_view != null:
		season_view.refresh_settings_tile()
	_update_hints()
	if not UiTransition.instant:
		panel_wrap.modulate.a = 0.0
		panel_wrap.scale = Vector2.ONE * UiTokens.CROSS_SCALE_FROM
	panel_wrap.visible = true
	_sync_header_visibility()
	if _tab_id() == "season" and season_view != null and season_view.visible:
		season_view.focus_settings_tile(true)
		_zone = Zone.GRID
	else:
		_focus_first_tile()
	await UiTransition.crossfade_controls(settings_host, panel_wrap, [], [], Callable(), self)
	if not is_inside_tree():
		_busy = false
		return
	if _settings_screen != null:
		_settings_screen.freeze_tiles(false)
		_settings_screen.dismiss()
	settings_host.visible = false
	settings_host.modulate.a = 1.0
	settings_host.scale = Vector2.ONE
	panel_wrap.modulate.a = 1.0
	panel_wrap.scale = Vector2.ONE
	_busy = false


func _on_settings_match_option_changed(field: String, value: float) -> void:
	if _career == null:
		return
	_career.set_match_setting(field, value)
	_autosave()


func _on_settings_autosave_toggled(enabled: bool) -> void:
	if _career == null:
		return
	_career.autosave = enabled
	_save()


func _exit() -> void:
	if _career == null:
		CareerSession.clear()
		_leave(MAIN_MENU_SCENE)
		return
	if _career.autosave:
		if not _save():
			return
		CareerSession.clear()
		_leave(MAIN_MENU_SCENE)
		return
	if not _dirty:
		CareerSession.clear()
		_leave(MAIN_MENU_SCENE)
		return
	_open_exit_modal()


func _open_exit_modal() -> void:
	if _exit_modal == null or _exit_modal_open:
		return
	_exit_modal_open = true
	UiNav.push_modal(_exit_modal)
	var gp := UiNav.using_gamepad()
	var confirm_key := "A" if gp else "ENTER"
	var cancel_key := "B" if gp else "ESC"
	_exit_modal.open(
		UiText.t("career.hub.exit.prompt"),
		[
			{"id": "save_exit", "label": UiText.t("career.hub.exit.save_exit"), "key": confirm_key},
			{"id": "exit_discard", "label": UiText.t("career.hub.exit.discard"), "key": confirm_key},
			{"id": "cancel", "label": UiText.upper(UiText.t("common.cancel")), "key": cancel_key},
		]
	)


func _on_exit_modal_action(action_id: String) -> void:
	if _exit_modal != null and _exit_modal.is_open():
		_exit_modal.close()
	match action_id:
		"save_exit":
			if not _save():
				return
			CareerSession.clear()
			_leave(MAIN_MENU_SCENE)
		"exit_discard":
			CareerSession.clear()
			_leave(MAIN_MENU_SCENE)
		"cancel":
			pass


func _on_exit_modal_closed() -> void:
	_exit_modal_open = false
	if _exit_modal != null:
		UiNav.pop_modal(_exit_modal)


func _leave(path: String) -> void:
	UiTransition.change_scene(path)


func _update_hints() -> void:
	if _inbox_open and _inbox_view != null:
		hints.setup(_inbox_view.hints())
		hints.set_status(_inbox_view.status(), _inbox_view.status_error())
		return
	if _transfer_centre_open and transfers_view != null:
		hints.setup(transfers_view.hints())
		hints.set_status(transfers_view.status(), transfers_view.status_error())
		return
	if _squad_screen != null:
		hints.setup(_squad_screen.hints() if _squad_screen.has_method("hints") else [])
		if _squad_screen.has_method("status"):
			hints.set_status(str(_squad_screen.status()),
				bool(_squad_screen.status_error()) if _squad_screen.has_method("status_error") else false)
		return
	if _match_overlay.is_open():
		if _match_phase == "season_review":
			hints.setup(_season_review_hints())
		else:
			hints.setup(_match_hints())
		return
	if _zone == Zone.TABS and not _transfers_overlay() and not _office_overlay() \
			and not _season_overlay():
		hints.setup(_gamepad_hints() if UiNav.using_gamepad() else _keyboard_hints())
		return
	if _tab_id() == "squad" and squad_view.visible:
		hints.setup(squad_view.hints())
		hints.set_status(squad_view.status(), squad_view.status_error())
		return
	if _tab_id() == "transfers" and transfers_view.visible:
		hints.setup(transfers_view.hints())
		hints.set_status(transfers_view.status(), transfers_view.status_error())
		return
	if _tab_id() == "office" and office_view.visible:
		hints.setup(office_view.hints())
		hints.set_status(office_view.status(), office_view.status_error())
		return
	if _tab_id() == "season" and season_view.visible:
		hints.setup(season_view.hints())
		hints.set_status(season_view.status(), season_view.status_error())
		return
	var base := _gamepad_hints() if UiNav.using_gamepad() else _keyboard_hints()
	if _tab_id() == "centre" and table_tile != null and table_tile.has_focus() \
			and _career != null and not CareerJobs.is_unemployed(_career):
		base = base.duplicate()
		base.insert(1, {
			"keys": ["RS"] if UiNav.using_gamepad() else ["Z", "X"],
			"label": UiText.t("career.hub.hint.section"),
		})
	hints.setup(base)


func _keyboard_hints() -> Array:
	return [
		{"keys": ["Q", "E"], "label": UiText.t("hints.tabs")},
		{"keys": ["ENTER"], "label": UiText.t("hints.select")},
		{"keys": ["ESC"], "label": UiText.t("career.hub.hint.menu") if _tab_id() == "centre" else UiText.t("career.hub.hint.centre")},
		{"keys": ["S"], "label": UiText.t("career.hub.hint.save")},
	]


func _gamepad_hints() -> Array:
	return [
		{"keys": ["LB", "RB"], "label": UiText.t("hints.tabs")},
		{"keys": ["A"], "label": UiText.t("hints.select")},
		{"keys": ["B"], "label": UiText.t("career.hub.hint.menu") if _tab_id() == "centre" else UiText.t("career.hub.hint.centre")},
		{"keys": ["START"], "label": UiText.t("career.hub.hint.save")},
	]


func _overlay_hints() -> Array:
	if UiNav.using_gamepad():
		return [
			{"keys": ["L-STICK"], "label": UiText.t("hints.scroll")},
			{"keys": ["L1", "R1"], "label": UiText.t("career.hub.hint.competition")},
			{"keys": ["Y"], "label": UiText.t("career.hub.hint.rules")},
			{"keys": ["B"], "label": UiText.t("hints.back")},
		]
	return [
		{"keys": ["↑", "↓"], "label": UiText.t("hints.scroll")},
		{"keys": ["Q", "E"], "label": UiText.t("career.hub.hint.competition")},
		{"keys": ["R"], "label": UiText.t("career.hub.hint.rules")},
		{"keys": ["ESC"], "label": UiText.t("hints.back")},
	]


static func _timestamp(iso: String) -> String:
	return iso.substr(0, 16).replace("T", " ") if iso.length() >= 16 else iso


func _logo(path: String) -> Texture2D:
	if path.is_empty():
		return null
	return UiAssets.usable_texture(
		UiAssets.load_texture_mipmapped(path.trim_prefix("/")))
