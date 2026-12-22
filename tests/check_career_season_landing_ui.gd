extends SceneTree
# Headless check for Ticket 06: 5-tab CareerHub with SEASON tab, CareerSeasonView
# 6-tile asymmetric landing geometry (1480x626.4), UNEMPLOYED mode, SETTINGS
# tile launching SettingsScreen, CENTRE SCORERS section (Z/X + JOY_AXIS_RIGHT_X +
# Enter / no-op on SOON), S manual save guard on SEASON overlays, and
# CareerTransfersView return_route back to SEASON.
#
# Run:  godot --headless --path . -s res://tests/check_career_season_landing_ui.gd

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
	print("== check_career_season_landing_ui: ",
		"PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	_directory = "user://career_season_landing_test_%d" % Time.get_ticks_usec()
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

	# 1. Model tabs check
	_check(CareerHubModel.TABS == ["CENTRE", "SQUAD", "TRANSFERS", "OFFICE", "SEASON"],
		"CareerHubModel has 5 tabs ending with SEASON")
	_check(CareerHubModel.TAB_IDS == ["centre", "squad", "transfers", "office", "season"],
		"CareerHubModel TAB_IDS has 5 ids ending with season")

	var career := CareerFactory.create(catalog, 131, "Season Manager", 189, 77)
	_check(career != null, "career created")
	if career == null:
		_finish()
		return

	# Simulate 2 league matchdays so SCORERS and TEAM STATS have live data
	var league_clubs := catalog.all_teams_for_league(career.league_id)
	var strengths := {}
	for c in league_clubs:
		var cid := str(c.get("id", ""))
		strengths[cid] = CareerSeason.squad_strength(
			CareerSquad.roster(catalog, career, int(cid), false))
	var next_fix := CareerSeason.next_fixture(career)
	if not next_fix.is_empty():
		var target_date := str(next_fix.get("date", career.date))
		CareerSeason.advance_to(career, target_date, league_clubs, strengths, catalog)
		CareerSeason.play_next_match(career, league_clubs, strengths, catalog)
		var next_fix2 := CareerSeason.next_fixture(career)
		if not next_fix2.is_empty():
			CareerSeason.advance_to(career, str(next_fix2.get("date", career.date)),
				league_clubs, strengths, catalog)
			CareerSeason.play_next_match(career, league_clubs, strengths, catalog)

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
	var header_bar: Control = hub.get_node("Design/PanelWrap/HeaderBar")
	var table_tile: CareerHubTableTile = hub.get_node("Design/PanelWrap/Body/Grid/TableTile")
	var season_view: CareerSeasonView = hub.get_node("Design/PanelWrap/Body/SeasonView")
	var transfers_view: CareerTransfersView = hub.get_node("Design/PanelWrap/Body/TransfersView")
	var overlay: CareerTournamentView = hub.get_node("Design/Overlay")

	_check(tab_bar.get_tab_button(4) != null, "5th tab button SEASON exists")

	# 2. CENTRE SCORERS section: Z/X + JOY_AXIS_RIGHT_X + Enter / no-op on SOON
	nav.moved.emit(Vector2i.DOWN)
	await _frames(2)
	nav.moved.emit(Vector2i.RIGHT)
	await _frames(2)
	_check(table_tile.has_focus(), "table_tile focused on CENTRE")
	_check(table_tile.active_section_name() == "TABLE", "starts on TABLE section")

	# X switches to SCORERS
	var x_ev := InputEventKey.new()
	x_ev.keycode = KEY_X
	x_ev.physical_keycode = KEY_X
	x_ev.pressed = true
	table_tile._input(x_ev)
	await _frames(2)
	_check(table_tile.active_section_name() == "SCORERS", "X switches tile to SCORERS")
	var srows: Array = table_tile.get("_scorers_rows")
	_check(srows.size() >= 2 and srows.size() <= 7,
		"SCORERS shows header + up to 6 rows (%d)" % srows.size())

	# JOY_AXIS_RIGHT_X switches to FIXTURES (SOON) with deadzone + latch
	var jm_right := InputEventJoypadMotion.new()
	jm_right.axis = JOY_AXIS_RIGHT_X
	jm_right.axis_value = 0.8
	table_tile._input(jm_right)
	await _frames(1)
	_check(table_tile.active_section_name() == "FIXTURES",
		"JOY_AXIS_RIGHT_X (+0.8) advances to FIXTURES")
	# While latched, another +0.9 must NOT double-step
	var jm_hold := InputEventJoypadMotion.new()
	jm_hold.axis = JOY_AXIS_RIGHT_X
	jm_hold.axis_value = 0.9
	table_tile._input(jm_hold)
	await _frames(1)
	_check(table_tile.active_section_name() == "FIXTURES",
		"latched stick does not double-advance")
	# Pressing Enter on SOON section (FIXTURES) is a no-op
	nav.confirmed.emit()
	await _frames(4)
	_check(not overlay.is_open() and tab_bar.get_active_tab() == 0,
		"Enter on SOON section is a no-op")
	# Release stick below 0.25 and deflect left -> back to SCORERS
	var jm_center := InputEventJoypadMotion.new()
	jm_center.axis = JOY_AXIS_RIGHT_X
	jm_center.axis_value = 0.1
	table_tile._input(jm_center)
	var jm_left := InputEventJoypadMotion.new()
	jm_left.axis = JOY_AXIS_RIGHT_X
	jm_left.axis_value = -0.8
	table_tile._input(jm_left)
	await _frames(2)
	_check(table_tile.active_section_name() == "SCORERS",
		"JOY_AXIS_RIGHT_X (-0.8) after release returns to SCORERS")

	# Z switches back to TABLE
	var z_ev := InputEventKey.new()
	z_ev.keycode = KEY_Z
	z_ev.physical_keycode = KEY_Z
	z_ev.pressed = true
	table_tile._input(z_ev)
	await _frames(2)
	_check(table_tile.active_section_name() == "TABLE", "Z returns to TABLE")

	# Back to SCORERS and press Enter -> opens SEASON > PLAYER STATS
	table_tile._input(x_ev)
	await _frames(2)
	nav.confirmed.emit()
	await _frames(6)
	_check(tab_bar.get_active_tab() == 4 and season_view.visible,
		"Enter on SCORERS switches to SEASON tab")
	_check(season_view.current_view() == "player_stats",
		"Enter on SCORERS opens player_stats subscreen")
	_check(header_bar.visible, "HeaderBar stays visible on SEASON subscreen")

	# Guard S manual save on SEASON overlay
	career.autosave = false
	hub.set("_dirty", true)
	var prev_updated := career.updated_at
	var s_key := InputEventKey.new()
	s_key.keycode = KEY_S
	s_key.physical_keycode = KEY_S
	s_key.pressed = true
	hub._input(s_key)
	await _frames(2)
	_check(hub.is_dirty(), "S manual save is blocked while SEASON overlay is active")
	career.autosave = true

	# Close subscreen back to SEASON landing
	nav.cancelled.emit()
	await _frames(4)
	_check(season_view.current_view() == "hub" and header_bar.visible,
		"Esc from SEASON subscreen returns to SEASON landing with header visible")
	_check(season_view.player_stats_tile().has_focus(),
		"Esc from PLAYER STATS restores focus on PLAYER STATS tile")
	season_view.team_stats_tile().pressed.emit()
	await _frames(4)
	season_view.call("_on_sub_closed")
	await _frames(4)
	_check(season_view.team_stats_tile().has_focus(),
		"Back from TEAM STATS restores focus on TEAM STATS tile")
	season_view.fixtures_tile().pressed.emit()
	await _frames(4)
	season_view.call("_on_sub_closed")
	await _frames(4)
	_check(season_view.fixtures_tile().has_focus(),
		"Back from FIXTURES restores focus on FIXTURES tile")

	# 3. Geometry of 6 tiles in 1480 x 626.4 without overlaps
	var tiles := season_view.landing_tiles()
	_check(tiles.size() == 6, "CareerSeasonView has 6 landing tiles")
	var bounds := Rect2(Vector2.ZERO, season_view.size)
	var rects: Array[Rect2] = []
	var inside_all := true
	for t in tiles:
		var r: Rect2 = t.get("_base_rect")
		rects.append(r)
		if r.position.x < -0.5 or r.position.y < -0.5 \
				or r.end.x > bounds.size.x + 1.0 or r.end.y > bounds.size.y + 1.0 \
				or r.size.x <= 50.0 or r.size.y <= 50.0:
			inside_all = false
	_check(inside_all, "all 6 tiles fit inside 1480 x 626.4 (%s)" % str(bounds.size))
	var overlap := false
	for i in range(rects.size()):
		for j in range(i + 1, rects.size()):
			var inter := rects[i].intersection(rects[j])
			if inter.size.x > 0.5 and inter.size.y > 0.5:
				overlap = true
	_check(not overlap, "no two SEASON landing tiles overlap")

	# Dynamic league count on OTHER LEAGUES + SETTINGS content
	var expected_leagues := "%d Leagues" % catalog.career_leagues().size()
	_check(season_view.other_leagues_tile().subtitle.find(expected_leagues) >= 0,
		"OTHER LEAGUES tile shows dynamic league count (%s)" % expected_leagues)
	_check(season_view.settings_tile().subtitle.find("DIFFICULTY 0.80") >= 0,
		"SETTINGS tile shows numeric difficulty 0.80")
	var badge_lbl: Label = season_view.settings_tile().get("_badge_label")
	_check(badge_lbl != null and badge_lbl.text == "AUTOSAVE: ON",
		"SETTINGS tile shows AUTOSAVE: ON badge")

	# 4. Pressing SETTINGS tile opens SettingsScreen and hides HeaderBar
	season_view.settings_tile().pressed.emit()
	await _frames(4)
	_check(hub.is_settings_open(), "SETTINGS tile opens SettingsScreen")
	_check(not header_bar.visible, "HeaderBar hides while SettingsScreen is open")
	# Toggle autosave in SettingsScreen
	var ss: SettingsScreen = hub.settings_screen()
	var ss_tiles: Array = ss.get("_tiles")
	(ss_tiles[6] as BentoTile).pressed.emit()
	await _frames(2)
	_check(not career.autosave, "AUTOSAVE toggled OFF via SettingsScreen")
	ss.handle_cancel()
	await _frames(4)
	_check(not hub.is_settings_open() and header_bar.visible,
		"closing SettingsScreen restores hub and HeaderBar")
	_check(badge_lbl.text == "AUTOSAVE: OFF",
		"SETTINGS tile refreshes badge to AUTOSAVE: OFF")
	career.autosave = true

	# 5. CareerTransfersView return_route back to SEASON
	var other_club_id := 0
	for c in league_clubs:
		if str(c.get("id", "")) != career.club_id:
			other_club_id = int(c.get("id", 0))
			break
	var other_roster := catalog.career_squad(other_club_id)
	if not other_roster.is_empty():
		var target_pid := str(other_roster[0].get("id", ""))
		season_view.transfer_route_requested.emit("offer", {
			"player_id": target_pid,
			"return_route": {
				"tab": "season",
				"view": "player_stats",
				"payload": {"tab": "goals"},
			},
		})
		await _frames(6)
		_check(tab_bar.get_active_tab() == 2 and transfers_view.current_view() == "offer",
			"transfer_route_requested opens TRANSFERS offer screen")
		transfers_view.call("_on_closed")
		await _frames(6)
		_check(tab_bar.get_active_tab() == 4 and season_view.current_view() == "player_stats",
			"closing offer returns to SEASON > player_stats via return_route")
		nav.cancelled.emit()
		await _frames(4)

	# 6. UNEMPLOYED mode: FIXTURES disabled & FOCUS_NONE, other 5 active
	CareerJobs.enter_unemployed(career, catalog, "resigned")
	hub.call("_on_club_switched")
	await _frames(4)
	var fix_tile := season_view.fixtures_tile()
	_check(fix_tile.disabled and fix_tile.focus_mode == Control.FOCUS_NONE,
		"UNEMPLOYED disables FIXTURES tile and sets FOCUS_NONE")
	_check(fix_tile.subtitle.find("UNAVAILABLE WHILE UNEMPLOYED") >= 0,
		"UNEMPLOYED shows UNAVAILABLE WHILE UNEMPLOYED on FIXTURES tile")
	var other_five_ok := not season_view.calendar_tile().disabled \
		and not season_view.other_leagues_tile().disabled \
		and not season_view.team_stats_tile().disabled \
		and not season_view.player_stats_tile().disabled \
		and not season_view.settings_tile().disabled
	_check(other_five_ok, "all 5 other SEASON tiles remain active in UNEMPLOYED")

	# 7. Tab wrap via Q/E across all 5 tabs
	hub.call("_focus_tabs")
	await _frames(2)
	hub.call("_set_section", 0, -1)
	await _frames(3)
	for step in range(5):
		nav.tab_next.emit()
		await _frames(2)
	_check(tab_bar.get_active_tab() == 0,
		"5 tab_next steps cycle cleanly through all 5 tabs back to CENTRE")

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
