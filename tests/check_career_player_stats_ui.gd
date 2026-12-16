extends SceneTree
# Headless check for Ticket 09: CareerPlayerStatsView (5 categories including
# CLEAN SHEETS with GA/GA90, F filter modal, S sort modal without hub save,
# Enter -> CareerPlayerActions with scout + offer return_route, own player ->
# SQUAD CENTRE, UNEMPLOYED read_only CareerPlayerActions with only CLOSE row,
# and reusable external + archive leaders modes).
#
# Run:  godot --headless --path . -s res://tests/check_career_player_stats_ui.gd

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
	print("== check_career_player_stats_ui: ",
		"PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_pstats_ui_test_%d" % Time.get_ticks_usec()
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

	var career := CareerFactory.create(catalog, 131, "Scout Chief", 189, 303)
	_check(career != null, "career created")
	if career == null:
		_finish()
		return
	# Advance & play 3 matchdays so all 5 player stats categories have data
	var next1 := CareerSeason.next_fixture(career)
	var target_d := CareerSeason.add_days(str(next1.get("date", career.date)), 18)
	CareerCalendarSim.run_to_date_sync(career, catalog, target_d)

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

	var tab_bar: UiTabBar = hub.get_node("Design/PanelWrap/Body/TabBar")
	var season_view: CareerSeasonView = hub.get_node("Design/PanelWrap/Body/SeasonView")
	var transfers_view: CareerTransfersView = hub.get_node("Design/PanelWrap/Body/TransfersView")
	var squad_view = hub.get_node("Design/PanelWrap/Body/SquadView")

	hub.call("_set_section", 4, 1)
	await _frames(4)
	season_view.player_stats_tile().pressed.emit()
	await _frames(6)
	var psv: CareerPlayerStatsView = season_view.subview("player_stats") as CareerPlayerStatsView
	_check(psv != null and psv.visible, "PLAYER STATS tile opens CareerPlayerStatsView")
	if psv == null:
		_finish()
		return

	# 1. All 5 categories
	_check(psv.active_category() == "goals" and psv.rows().size() > 0,
		"GOALS category renders players (%d)" % psv.rows().size())
	psv.set_category(1)
	await _frames(2)
	_check(psv.active_category() == "assists" and psv.rows().size() > 0,
		"ASSISTS category renders players (%d)" % psv.rows().size())
	psv.set_category(2)
	await _frames(2)
	var cs_rows := psv.rows()
	var all_gk := not cs_rows.is_empty()
	var has_ga := all_gk
	for r in cs_rows:
		if str(r.get("role", "")) != "GK":
			all_gk = false
		if not r.has("goals_conceded") or not r.has("ga_per_90_text"):
			has_ga = false
	_check(all_gk and has_ga, "CLEAN SHEETS shows only GKs with GA and GA/90 (%d)" % cs_rows.size())
	psv.set_category(3)
	await _frames(2)
	_check(psv.active_category() == "discipline" and psv.rows().size() > 0,
		"DISCIPLINE category renders players")
	psv.set_category(4)
	await _frames(2)
	_check(psv.active_category() == "appearances" and psv.rows().size() > 0,
		"APPEARANCES category renders players")
	psv.set_category(0)
	await _frames(2)

	# 2. F filter modal
	var f_key := InputEventKey.new()
	f_key.keycode = KEY_F
	f_key.physical_keycode = KEY_F
	f_key.pressed = true
	psv._input(f_key)
	await _frames(2)
	_check(psv.filter_modal().call("is_open"), "F opens filter modal")
	psv.filter_modal().call("close")
	await _frames(2)
	psv.apply_filter("", "FWD")
	await _frames(2)
	var all_fwd := not psv.rows().is_empty()
	for r in psv.rows():
		if str(r.get("position_group", "")) != "FWD":
			all_fwd = false
	_check(all_fwd, "position filter FWD restricts leaderboard to forwards (%d)" % psv.rows().size())
	psv.apply_filter("", "ALL")
	await _frames(2)

	# 3. S sort modal without triggering CareerHub save
	career.autosave = false
	hub.set("_dirty", true)
	var s_key := InputEventKey.new()
	s_key.keycode = KEY_S
	s_key.physical_keycode = KEY_S
	s_key.pressed = true
	hub._input(s_key)
	psv._input(s_key)
	await _frames(2)
	_check(psv.sort_modal().is_open(), "S opens CareerSortModal in PLAYER STATS")
	_check(hub.is_dirty(), "S in PLAYER STATS does NOT trigger CareerHub manual save")
	psv.sort_modal().close()
	await _frames(2)
	career.autosave = true

	# 4. Activate other-club player -> CareerPlayerActions (scout + offer return_route)
	var other_idx := -1
	var own_idx := -1
	for i in range(psv.rows().size()):
		if bool(psv.rows()[i].get("own", false)):
			if own_idx < 0:
				own_idx = i
		else:
			if other_idx < 0:
				other_idx = i
	_check(other_idx >= 0, "found another club's player in leaderboard")
	if other_idx >= 0:
		psv.activate_row(other_idx)
		await _frames(4)
		var act := psv.actions_modal()
		_check(act.is_open(), "activating other-club player opens CareerPlayerActions")
		var rids := act.row_ids()
		_check(rids.has("shortlist") and rids.has("offer_transfer"),
			"normal CareerPlayerActions includes shortlist & offer rows (%s)" % str(rids))
		# Test scout_requested in-place if a scout exists
		var scouts := CareerScouting.assignable_scouts(career)
		if not scouts.is_empty():
			var sid := str((scouts[0] as Dictionary).get("id", ""))
			act.scout_requested.emit(sid)
			await _frames(2)
			_check(not CareerScouting.report_for(career, act.player_id()).is_empty(),
				"scout_requested assigns scout in-place")
		# Trigger offer navigation -> TRANSFERS > offer -> Esc back to SEASON > player_stats
		act.call("_offer", "transfer")
		await _frames(6)
		_check(tab_bar.get_active_tab() == 2 and transfers_view.current_view() == "offer",
			"offer action navigates to TRANSFERS > offer")
		transfers_view.call("_on_closed")
		await _frames(6)
		_check(tab_bar.get_active_tab() == 4 and season_view.current_view() == "player_stats",
			"closing offer returns to SEASON > player_stats via return_route")

	# 5. Activate own-club player -> SQUAD > SQUAD CENTRE
	psv.set_scope("my_club")
	await _frames(3)
	_check(psv.rows().size() > 0, "MY CLUB scope lists own club players (%d)" % psv.rows().size())
	if not psv.rows().is_empty():
		psv.activate_row(0)
		await _frames(6)
		_check(tab_bar.get_active_tab() == 1 and squad_view.current_view() == "centre",
			"activating own-club player opens SQUAD > SQUAD CENTRE")

	# 6. UNEMPLOYED -> defaults to OTHER LEAGUES + CareerPlayerActions read_only
	CareerJobs.enter_unemployed(career, catalog, "resigned")
	hub.call("_on_club_switched")
	await _frames(4)
	hub.call("_set_section", 4, 1)
	await _frames(4)
	season_view.player_stats_tile().pressed.emit()
	await _frames(6)
	_check(psv.active_scope() == "other_league" and psv.rows().size() > 0,
		"UNEMPLOYED opens PLAYER STATS on OTHER LEAGUES (%d players)" % psv.rows().size())
	psv.activate_row(0)
	await _frames(4)
	var ro_act := psv.actions_modal()
	_check(ro_act.is_open(), "UNEMPLOYED opens CareerPlayerActions modal")
	_check(ro_act.row_ids() == ["close"],
		"UNEMPLOYED CareerPlayerActions is read_only with ONLY CLOSE row (%s)" % str(ro_act.row_ids()))
	ro_act.call("_on_row_pressed", "close")
	await _frames(4)
	_check(not ro_act.is_open(), "CLOSE row dismisses read_only CareerPlayerActions")

	# 7. Reusable external + archive leaders modes
	var gb_sk := CareerJobs.season_start_covering("GB1", career.date)
	var gb_state := CareerWorldLeagues.ensure_up_to(career, catalog, "GB1", career.date, true)
	var archive := CareerWorldLeagues.archive_league(career, catalog, gb_sk, "GB1", [],
		gb_state.get("player_stats", {}))
	var ext_psv := CareerPlayerStatsView.new()
	ext_psv.size = Vector2(1110.0, 500.0)
	hub.add_child(ext_psv)
	ext_psv.render_external_league(career, catalog, gb_state, "GB1")
	await _frames(2)
	_check(ext_psv.rows().size() > 0, "render_external_league renders GB1 players (%d)" % ext_psv.rows().size())
	ext_psv.render_archive_leaders(career, catalog, archive, "GB1")
	await _frames(2)
	_check(ext_psv.rows().size() > 0 and ext_psv.rows().size() <= 25,
		"render_archive_leaders renders archived top-25 leaders (%d)" % ext_psv.rows().size())
	ext_psv.queue_free()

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
