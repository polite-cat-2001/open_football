extends SceneTree
# Headless check for Ticket 08: CareerFixturesView (BY ROUND / MY CLUB, round
# headers for regular/multi-stage/knockout, CareerMatchReportModal on Enter,
# T -> CareerTournamentView.select_competition, render_external_league on
# world_leagues) and CareerTeamStatsView (3 tabs fit in 1920x1080, S ->
# CareerSortModal without hub save, right club summary update, OTHER LEAGUE,
# UNEMPLOYED mode).
#
# Run:  godot --headless --path . -s res://tests/check_career_fixtures_team_stats_ui.gd

const HUB := "res://scenes/career_hub.tscn"

var failures: Array[String] = []
var _directory := ""


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _frames(count: int) -> void:
	for i in count:
		await process_frame


func _finish() -> void:
	_cleanup()
	CareerSaveStore.root_override = ""
	CareerSession.clear()
	print("== check_career_fixtures_team_stats_ui: ",
		"PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_fix_tstats_test_%d" % Time.get_ticks_usec()
	CareerSaveStore.root_override = _directory
	CareerSession.clear()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))
	var nav := root.get_node("UiNav")
	var tr := root.get_node("UiTransition")
	tr.set("instant", true)

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	# Pure round-header formatting checks
	_check(CareerFixturesView.format_round_header([{"round": 5}], "ES1", false) == "ROUND 5",
		"regular league header formats as ROUND 5")
	_check(CareerFixturesView.format_round_header(
		[{"round": 3, "stage": "apertura", "stage_round": 3}], "ARGC", false) == "APERTURA · ROUND 3",
		"multi-stage league header formats as APERTURA · ROUND 3")
	_check(CareerFixturesView.format_round_header(
		[{"round": 6, "stage": "quarter_final"}], "CDR", true) == "QUARTER-FINALS",
		"cup stage header formats as QUARTER-FINALS")
	_check(CareerFixturesView.format_round_header(
		[{"round": 8}], "CDR", true) == "FINAL",
		"1-match cup round infers FINAL")

	var career := CareerFactory.create(catalog, 131, "Tactician", 189, 202)
	_check(career != null, "career created")
	if career == null:
		_finish()
		return
	# Advance & play 2 matchdays so fixtures, AI events & team stats are populated
	var next1 := CareerSeason.next_fixture(career)
	var sim_target := CareerSeason.add_days(str(next1.get("date", career.date)), 10)
	CareerCalendarSim.run_to_date_sync(career, catalog, sim_target)

	var store := CareerSaveStore.new(_directory)
	_check(store.save(career), "career saves")
	CareerSession.career = career
	CareerSession.store = store
	CareerSession.catalog = catalog

	change_scene_to_file(HUB)
	await _frames(12)
	var hub := current_scene
	_check(hub != null and hub.name == "CareerHub", "CareerHub opens")
	if hub == null or hub.name != "CareerHub":
		_finish()
		return

	var season_view: CareerSeasonView = hub.get_node("Design/PanelWrap/Body/SeasonView")
	var overlay: CareerTournamentView = hub.get_node("Design/Overlay")
	hub.call("_set_section", 4, 1)
	await _frames(4)

	# --- 1. CareerFixturesView ---
	season_view.fixtures_tile().pressed.emit()
	await _frames(6)
	var fv: CareerFixturesView = season_view.subview("fixtures") as CareerFixturesView
	_check(fv != null and fv.visible, "FIXTURES tile opens CareerFixturesView")
	_check(fv.active_mode() == "by_round", "FIXTURES starts in BY ROUND mode")
	_check(fv.round_count() > 0 and fv.row_count() > 0,
		"BY ROUND lists rounds (%d) and fixture rows (%d)" % [fv.round_count(), fv.row_count()])
	_check(fv.current_round_label().begins_with("ROUND "),
		"league round header starts with ROUND (%s)" % fv.current_round_label())

	# Enter on played match opens CareerMatchReportModal
	_check(fv.open_report_at(0), "activating a played match opens CareerMatchReportModal")
	await _frames(3)
	_check(fv.report_modal().is_open(), "CareerMatchReportModal is open from FIXTURES")
	nav.cancelled.emit()
	await _frames(4)
	_check(not fv.report_modal().is_open() and fv.visible,
		"Esc closes report modal and stays on FIXTURES")

	# Switch to MY CLUB via E
	var e_key := InputEventKey.new()
	e_key.keycode = KEY_E
	e_key.physical_keycode = KEY_E
	e_key.pressed = true
	fv._input(e_key)
	await _frames(3)
	_check(fv.active_mode() == "my_club" and fv.row_count() > 0,
		"E switches FIXTURES to MY CLUB with club fixtures (%d)" % fv.row_count())
	# Switch back to BY ROUND
	fv.set_mode(0)
	await _frames(2)

	# T opens CareerTournamentView on selected competition (test cup if available, else league)
	var t_comp := career.league_id
	for comp in (fv.get("_competitions") as Array):
		if str((comp as Dictionary).get("id", "")) == "CDR":
			t_comp = "CDR"
			break
	fv.select_competition_chip(t_comp)
	await _frames(2)
	var t_key := InputEventKey.new()
	t_key.keycode = KEY_T
	t_key.physical_keycode = KEY_T
	t_key.pressed = true
	fv._input(t_key)
	await _frames(6)
	_check(overlay.is_open() and overlay.current_id() == t_comp,
		"T opens CareerTournamentView directly on selected competition (%s)" % t_comp)
	nav.cancelled.emit()
	await _frames(6)
	_check(not overlay.is_open(), "Esc closes CareerTournamentView back to FIXTURES")

	# Reusable external league mode on world_leagues (GB1)
	var gb_state := CareerWorldLeagues.ensure_up_to(career, catalog, "GB1", career.date, true)
	var ext_fv := CareerFixturesView.new()
	ext_fv.size = Vector2(1110.0, 500.0)
	hub.add_child(ext_fv)
	ext_fv.render_external_league(career, catalog,
		gb_state.get("schedule", []), gb_state.get("results", {}),
		gb_state.get("match_events", {}), "GB1")
	await _frames(3)
	_check(ext_fv.round_count() > 0 and ext_fv.row_count() > 0,
		"reusable external fixtures view renders GB1 rounds (%d)" % ext_fv.round_count())
	ext_fv.queue_free()

	# Close FIXTURES back to SEASON landing
	nav.cancelled.emit()
	await _frames(4)
	_check(season_view.current_view() == "hub", "Esc returns from FIXTURES to SEASON landing")

	# --- 2. CareerTeamStatsView ---
	season_view.team_stats_tile().pressed.emit()
	await _frames(6)
	var tsv: CareerTeamStatsView = season_view.subview("team_stats") as CareerTeamStatsView
	_check(tsv != null and tsv.visible, "TEAM STATS tile opens CareerTeamStatsView")
	_check(tsv.rows().size() >= 18, "TEAM STATS shows all league clubs (%d)" % tsv.rows().size())

	# All 3 tabs fit without clipping in 1920x1080
	var all_fit := true
	for ti in range(3):
		tsv.set_tab(ti)
		await _frames(2)
		all_fit = all_fit and tsv.table_columns_fit()
	_check(all_fit, "all 3 TEAM STATS tabs fit columns cleanly in 1920x1080")
	tsv.set_tab(0)
	await _frames(2)

	# Focus movement updates right summary card
	var first_club := tsv.selected_club_name()
	nav.moved.emit(Vector2i.DOWN)
	await _frames(2)
	var second_club := tsv.selected_club_name()
	_check(not first_club.is_empty() and second_club != first_club,
		"Down updates right club summary card (%s -> %s)" % [first_club, second_club])

	# S opens CareerSortModal WITHOUT triggering CareerHub manual save
	career.autosave = false
	hub.set("_dirty", true)
	var s_key := InputEventKey.new()
	s_key.keycode = KEY_S
	s_key.physical_keycode = KEY_S
	s_key.pressed = true
	hub._input(s_key)
	tsv._input(s_key)
	await _frames(3)
	_check(tsv.sort_modal().is_open(), "S opens CareerSortModal in TEAM STATS")
	_check(hub.is_dirty(), "hub manual save was NOT triggered by S in TEAM STATS")
	tsv.sort_modal().close()
	await _frames(3)
	career.autosave = true

	# Sorting changes order
	tsv.apply_sort("goals_for", "desc")
	await _frames(2)
	var rows_sorted := tsv.rows()
	_check(int(rows_sorted[0].get("goals_for", 0)) >= int(rows_sorted[-1].get("goals_for", 0)),
		"sort by goals_for desc orders highest scorers first")

	# OTHER LEAGUE selector (GB1)
	tsv.select_other_league("GB1")
	await _frames(4)
	_check(tsv.active_competition() == "GB1" and tsv.rows().size() == 20,
		"OTHER LEAGUE loads GB1 (20 clubs)")

	# UNEMPLOYED mode opens on last_league_id / GB1
	nav.cancelled.emit()
	await _frames(4)
	CareerJobs.enter_unemployed(career, catalog, "resigned")
	hub.call("_on_club_switched")
	await _frames(4)
	season_view.team_stats_tile().pressed.emit()
	await _frames(6)
	_check(tsv.visible and tsv.rows().size() > 0,
		"TEAM STATS works in UNEMPLOYED mode (%s, %d clubs)" % [tsv.active_competition(), tsv.rows().size()])

	_finish()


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
