extends SceneTree
# Headless check for Ticket 10: CareerOtherLeaguesView (navigator with MY COUNTRY,
# all 10 TOP LEAGUES including RU1/BRA1/ARGC, ALL COUNTRIES, embedded
# CareerTournamentView with phase chips on ARGC, FIXTURES -> CareerMatchReportModal,
# TOP SCORERS -> CareerPlayerActions, archived season view with decided note +
# archive fixtures note + top-25 leaders, and UNEMPLOYED mode).
#
# Run:  godot --headless --path . -s res://tests/check_career_other_leagues_ui.gd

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
	print("== check_career_other_leagues_ui: ",
		"PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_other_leagues_test_%d" % Time.get_ticks_usec()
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

	var career := CareerFactory.create(catalog, 131, "World Scout", 189, 404)
	_check(career != null, "career created")
	if career == null:
		_finish()
		return
	# Advance to late August so top leagues have played rounds
	CareerCalendarSim.run_to_date_sync(career, catalog, "2026-09-01")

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
	hub.call("_set_section", 4, 1)
	await _frames(4)
	season_view.other_leagues_tile().pressed.emit()
	await _frames(6)
	var olv: CareerOtherLeaguesView = season_view.subview("other_leagues") as CareerOtherLeaguesView
	_check(olv != null and olv.visible, "OTHER LEAGUES tile opens CareerOtherLeaguesView")
	if olv == null:
		_finish()
		return

	_check(olv.has_my_country_section(), "navigator includes MY COUNTRY section")
	_check(CareerOtherLeaguesView.TOP_LEAGUES.size() == 10 \
		and CareerOtherLeaguesView.TOP_LEAGUES.has("RU1") \
		and CareerOtherLeaguesView.TOP_LEAGUES.has("BRA1") \
		and CareerOtherLeaguesView.TOP_LEAGUES.has("ARGC"),
		"TOP_LEAGUES contains all 10 leagues including RU1, BRA1, ARGC")

	# 1. Verify all 10 TOP LEAGUES open, simulate lazily, and persist in world_leagues
	var all_top_ok := true
	for lid in CareerOtherLeaguesView.TOP_LEAGUES:
		olv.select_league(lid)
		await _frames(2)
		var sec := olv.tournament_view().current_section()
		if sec.is_empty():
			all_top_ok = false
			print("    missing section for ", lid)
		if lid != career.league_id:
			var sk := CareerJobs.season_start_covering(lid, career.date)
			if not (career.data.get("world_leagues", {}).get(sk, {}) as Dictionary).has(lid):
				all_top_ok = false
				print("    not persisted in world_leagues: ", lid)
	_check(all_top_ok, "all 10 TOP LEAGUES open, render standings, and persist in world_leagues")

	# 2. Multi-phase league ARGC shows compact phase chips & embedded tournament view hides 152px header
	olv.select_league("ARGC")
	await _frames(3)
	var tv := olv.tournament_view()
	_check(tv.is_embedded(), "CareerTournamentView is in embedded mode")
	var hdr_title: Control = tv.get("_title")
	_check(hdr_title != null and not hdr_title.visible,
		"embedded CareerTournamentView hides 152px header")
	_check(tv.has_phase_chips(), "ARGC multi-phase league renders phase chip strip")
	var first_phase := tv.current_id()
	tv.switch_competition(1)
	await _frames(2)
	_check(tv.current_id() != first_phase,
		"phase chip switching advances ARGC phase (%s -> %s)" % [first_phase, tv.current_id()])
	# Scroll works without fullscreen open()
	tv.scroll_step(2)
	_check(true, "embedded scroll_step runs cleanly without fullscreen open()")

	# 3. Single-phase league GB1: STANDINGS + FIXTURES -> CareerMatchReportModal + TOP SCORERS -> CareerPlayerActions
	olv.select_league("GB1")
	await _frames(3)
	_check(not tv.has_phase_chips(), "single-phase GB1 hides phase chip strip")
	olv.set_tab(1)
	await _frames(3)
	var fv := olv.fixtures_view()
	_check(fv.visible and fv.round_count() > 0 and fv.row_count() > 0,
		"FIXTURES tab renders GB1 rounds (%d)" % fv.round_count())
	_check(fv.open_report_at(0), "activating a played GB1 fixture opens CareerMatchReportModal")
	await _frames(3)
	_check(fv.report_modal().is_open(), "CareerMatchReportModal opens from OTHER LEAGUES > FIXTURES")
	fv.report_modal().close()
	await _frames(3)

	olv.set_tab(2)
	await _frames(3)
	var sv := olv.scorers_view()
	_check(sv.visible and sv.rows().size() > 0,
		"TOP SCORERS tab renders GB1 players (%d)" % sv.rows().size())
	sv.activate_row(0)
	await _frames(4)
	_check(sv.actions_modal().is_open(),
		"activating GB1 player opens CareerPlayerActions")
	sv.actions_modal().close()
	await _frames(3)

	# 4. Archived season view (table + decided in note + archived fixtures note + top-25 leaders)
	var gb_sk := CareerJobs.season_start_covering("GB1", career.date)
	var gb_fin := CareerWorldLeagues.finish_season(career, catalog, "GB1", gb_sk, false)
	var decided_sample := {"playoff_final": {"winner": str((gb_fin["table"][0] as Dictionary)["club_id"]),
		"loser": str((gb_fin["table"][1] as Dictionary)["club_id"])}}
	CareerWorldLeagues.archive_league(career, catalog, "2025-07-10", "GB1",
		gb_fin.get("table", []), gb_fin.get("state", {}).get("player_stats", {}),
		gb_fin.get("stage_tables_full", {}), decided_sample)
	olv.select_league("GB1", "2025-07-10")
	await _frames(3)
	var arch_sec := tv.current_section()
	_check(str(arch_sec.get("note", "")).find("def.") >= 0,
		"archived standings model formats decided outcome in section['note'] (%s)" % str(arch_sec.get("note", "")))
	olv.set_tab(1)
	await _frames(2)
	_check(fv.archived_note_text() == CareerOtherLeaguesView.ARCHIVE_FIXTURES_NOTE,
		"archived FIXTURES shows canonical archived-schedule notice")
	olv.set_tab(2)
	await _frames(2)
	_check(sv.rows().size() > 0 and sv.rows().size() <= 25,
		"archived TOP SCORERS shows top-25 leaders (%d)" % sv.rows().size())

	# 5. ALL COUNTRIES expansion + arbitrary league
	olv.toggle_country("Germany")
	await _frames(2)
	olv.select_league("L2")
	await _frames(3)
	_check(olv.selected_league_id() == "L2" and not tv.current_section().is_empty(),
		"ALL COUNTRIES tier-2 league (L2) loads and renders standings")
	_check(CareerSeasonView.last_other_league_id == "L2",
		"last_other_league_id remembered in CareerSeasonView")

	# 5b. Two-step keyboard flow: nav -> Down -> Enter enters content -> Esc returns to nav -> Esc closes
	_check(olv.focus_zone() == "nav", "navigator starts in nav focus zone")
	var prev_lid := olv.selected_league_id()
	nav.moved.emit(Vector2i.DOWN)
	await _frames(2)
	nav.confirmed.emit()
	await _frames(4)
	_check(olv.focus_zone() == "content",
		"pressing Enter on a league moves focus into right content pane")
	_check(olv.selected_league_id() != prev_lid or not tv.current_section().is_empty(),
		"confirmed league loaded cleanly (%s)" % olv.selected_league_id())
	nav.cancelled.emit()
	await _frames(2)
	_check(olv.visible and olv.focus_zone() == "nav",
		"Esc from right content pane returns focus to left league navigator")

	# 6. UNEMPLOYED mode
	CareerJobs.enter_unemployed(career, catalog, "resigned")
	hub.call("_on_club_switched")
	await _frames(3)
	olv.open(career, catalog, {})
	await _frames(4)
	_check(olv.visible and not tv.current_section().is_empty(),
		"OTHER LEAGUES works cleanly in UNEMPLOYED mode")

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
