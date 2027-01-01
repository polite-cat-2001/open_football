extends SceneTree
# Windowed screenshot book for the Career SEASON tab (Ticket 11 visual QA).
#
# Run:  godot --path . -s res://tests/capture_career_season_shots.gd
# Out:  .scratch/ui_shots/career_season_<name>_<WxH>.png

const HUB := "res://scenes/career_hub.tscn"
const OUT_DIR := "C:/Users/Egor/Desktop/projects/open_football/.scratch/ui_shots"
const SIZES := [Vector2i(1920, 1080), Vector2i(1280, 720)]

var _saved := 0
var _directory := ""


func _init() -> void:
	call_deferred("_run")


func _frames(count: int) -> void:
	for i in count:
		await process_frame


func _shot(name: String, sz: Vector2i) -> void:
	await _frames(6)
	await RenderingServer.frame_post_draw
	var img := root.get_texture().get_image()
	if img == null:
		push_error("no image for " + name)
		return
	var path := "%s/career_season_%s_%dx%d.png" % [OUT_DIR, name, sz.x, sz.y]
	var err := img.save_png(path)
	if err == OK:
		_saved += 1
		print("  captured: ", path)
	else:
		push_error("save failed: " + path)


func _run() -> void:
	DirAccess.make_dir_recursive_absolute(OUT_DIR)
	_directory = "user://career_season_shots_%d" % Time.get_ticks_usec()
	CareerSaveStore.root_override = _directory
	CareerSession.clear()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))

	var tr := root.get_node_or_null("UiTransition")
	if tr != null:
		tr.set("instant", true)

	var catalog := TeamCatalog.new()
	if not catalog.load_data_root():
		push_error("catalog failed: " + catalog.error)
		quit(1)
		return

	var career := CareerFactory.create(catalog, 131, "Visual QA Manager", 189, 777)
	# Advance into late August so played matches, W/D/L scores, scorers & stats exist
	var first_fix := CareerSeason.next_fixture(career)
	var first_match_date := str(first_fix.get("date", "2026-08-15"))
	CareerCalendarSim.run_to_date_sync(career, catalog, CareerSeason.add_days(first_match_date, 18))

	var store := CareerSaveStore.new(_directory)
	store.save(career)
	CareerSession.career = career
	CareerSession.store = store
	CareerSession.catalog = catalog

	root.mode = Window.MODE_WINDOWED
	change_scene_to_file(HUB)
	await _frames(14)
	var hub := current_scene
	if hub == null or hub.name != "CareerHub":
		push_error("CareerHub failed to load")
		quit(1)
		return

	var season_view: CareerSeasonView = hub.get_node("Design/PanelWrap/Body/SeasonView")
	var table_tile: CareerHubTableTile = hub.get_node("Design/PanelWrap/Body/Grid/TableTile")

	for sz in SIZES:
		root.size = sz
		await _frames(6)

		# 1. CENTRE with SCORERS section
		hub.call("_set_section", 0, -1)
		await _frames(4)
		table_tile.grab_focus()
		table_tile.call("_select_section", 1)
		await _frames(4)
		await _shot("centre_scorers", sz)

		# 2. SEASON landing (6 tiles + CareerHeaderBar)
		hub.call("_set_section", 4, 1)
		await _frames(4)
		await _shot("landing", sz)

		# 3. CALENDAR with played match selected + Match Report (Events & Lineups)
		season_view.calendar_tile().pressed.emit()
		await _frames(6)
		var cal: CareerCalendarView = season_view.subview("calendar") as CareerCalendarView
		cal.select_date(first_match_date)
		await _frames(4)
		await _shot("calendar", sz)

		# Match report modal (Events + Lineups)
		var cell := cal.cell_for_date(first_match_date)
		if cell != null:
			cal.call("_on_cell_activated", cell)
			await _frames(4)
			await _shot("match_report_events", sz)
			if cal.report_modal().has_lineups():
				cal.report_modal().switch_tab("lineups")
				await _frames(4)
				await _shot("match_report_lineups", sz)
			cal.report_modal().close()
			await _frames(4)
		cal.closed.emit()
		await _frames(4)

		# 4. FIXTURES (BY ROUND + MY CLUB)
		season_view.fixtures_tile().pressed.emit()
		await _frames(6)
		var fv: CareerFixturesView = season_view.subview("fixtures") as CareerFixturesView
		await _shot("fixtures_round", sz)
		fv.set_mode(1)
		await _frames(4)
		await _shot("fixtures_my_club", sz)
		fv.closed.emit()
		await _frames(4)

		# 5. TEAM STATS (3 tabs)
		season_view.team_stats_tile().pressed.emit()
		await _frames(6)
		var tsv: CareerTeamStatsView = season_view.subview("team_stats") as CareerTeamStatsView
		tsv.set_tab(0)
		await _frames(4)
		await _shot("team_stats_form", sz)
		tsv.set_tab(1)
		await _frames(4)
		await _shot("team_stats_attack", sz)
		tsv.set_tab(2)
		await _frames(4)
		await _shot("team_stats_discipline", sz)
		tsv.closed.emit()
		await _frames(4)

		# 6. PLAYER STATS (GOALS + CLEAN SHEETS)
		season_view.player_stats_tile().pressed.emit()
		await _frames(6)
		var psv: CareerPlayerStatsView = season_view.subview("player_stats") as CareerPlayerStatsView
		psv.set_category(0)
		await _frames(4)
		await _shot("player_stats_goals", sz)
		psv.set_category(2)
		await _frames(4)
		await _shot("player_stats_clean_sheets", sz)
		psv.closed.emit()
		await _frames(4)

		# 7. OTHER LEAGUES (ARGC multi-phase STANDINGS + GB1 FIXTURES + TOP SCORERS)
		season_view.other_leagues_tile().pressed.emit()
		await _frames(6)
		var olv: CareerOtherLeaguesView = season_view.subview("other_leagues") as CareerOtherLeaguesView
		olv.select_league("ARGC")
		await _frames(6)
		await _shot("other_leagues_argc", sz)
		olv.select_league("GB1")
		await _frames(6)
		olv.set_tab(1)
		await _frames(4)
		await _shot("other_leagues_fixtures", sz)
		olv.set_tab(2)
		await _frames(4)
		await _shot("other_leagues_scorers", sz)
		olv.closed.emit()
		await _frames(4)

		# 8. SETTINGS (7 tiles with AUTOSAVE) + UNSAVED CHANGES modal
		season_view.settings_tile().pressed.emit()
		await _frames(6)
		await _shot("settings", sz)
		hub.settings_screen().handle_cancel()
		await _frames(4)

		# Unsaved changes modal
		career.autosave = false
		hub.set("_dirty", true)
		hub.call("_open_exit_modal")
		await _frames(4)
		await _shot("unsaved_exit", sz)
		hub.exit_modal().close()
		await _frames(4)
		career.autosave = true

	# 9. UNEMPLOYED SEASON landing at both sizes
	CareerJobs.enter_unemployed(career, catalog, "resigned")
	hub.call("_on_club_switched")
	hub.call("_set_section", 4, 1)
	await _frames(4)
	for sz in SIZES:
		root.size = sz
		await _frames(6)
		await _shot("unemployed", sz)

	_cleanup()
	CareerSaveStore.root_override = ""
	CareerSession.clear()
	print("captured ", _saved, " career season screenshots into ", OUT_DIR)
	quit(0)


func _cleanup() -> void:
	if _directory.is_empty():
		return
	var dir := DirAccess.open(_directory)
	if dir == null:
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if not dir.current_is_dir():
			dir.remove(name)
		name = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(_directory))
