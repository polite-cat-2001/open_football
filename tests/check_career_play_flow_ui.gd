extends SceneTree
# Headless check for Tickets 05 & 06: CareerHub PLAY modal, local prematch flow
# (controller_select -> kit_select -> prematch skipping team_select),
# SideSelectView career teams/crests/YOUR CLUB, Match Options persistence +
# options_dirty on EXIT, sibling AggregatePlate without mutating MatchScoreboard,
# GpfSlice.choice_needed strict_rules, PauseScreen career QUIT_PAGES + FORFEIT
# modal, MatchResultScreen CAREER chip + GpfMatchOver competition_name,
# GpfGamePlan blocked bench filter, and CareerHub return into RESULTS OF THE DAY.
#
# Run:  godot --headless --path . -s res://tests/check_career_play_flow_ui.gd

const PAUSE_SCENE := preload("res://scenes/match/pause_screen.tscn")

var failures: Array[String] = []
var catalog: TeamCatalog


func _initialize() -> void:
	catalog = TeamCatalog.new()
	if not catalog.load_data_root():
		print("CHECK FAIL: TeamCatalog failed to open: ", catalog.error)
		quit(1)
		return
	call_deferred("_run_all")


func _run_all() -> void:
	var tr := get_root().get_node_or_null("UiTransition")
	if tr != null:
		tr.set("instant", true)
	await _test_hub_play_modal_and_local_prematch_flow()
	await _test_hud_aggregate_plate_and_choice_needed()
	await _test_pause_screen_and_match_result_career()
	await _test_game_plan_filters_blocked_bench()
	await _test_hub_return_with_post_match_result()
	await _test_two_legged_postmatch_results_and_bracket()
	CareerSession.clear()
	catalog.close()
	if failures.is_empty():
		print("CHECK PASS: career play flow UI")
		quit(0)
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		quit(1)


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _frames(n: int = 4) -> void:
	for _i in range(n):
		await process_frame


func _make_matchday_career(seed_val: int = 5501) -> Career:
	var club_id := ShellState.DEFAULT_HOME_TEAM_ID
	var career := CareerFactory.create(catalog, club_id, "Flow Manager", 1, seed_val, "none", "static")
	career.autosave = false
	var fix := CareerSeason.next_fixture(career)
	if not fix.is_empty():
		career.data["date"] = str(fix.get("date", career.date))
	return career


func _test_hub_play_modal_and_local_prematch_flow() -> void:
	var nav := get_root().get_node_or_null("UiNav")
	var career := _make_matchday_career(5501)
	var orig_lineup := career.lineup.duplicate(true)
	CareerSession.career = career
	CareerSession.catalog = catalog
	CareerSession.store = null
	CareerSession.clear_pending_match()
	CareerSession.post_match_result = {}
	CareerSession.options_dirty = false

	change_scene_to_file("res://scenes/career_hub.tscn")
	await _frames(12)
	var hub := current_scene
	_check(hub != null and hub.name == "CareerHub", "CareerHub opens on match day")
	if hub == null or hub.name != "CareerHub":
		return

	# Press PLAY -> opens UiModal with LOCAL MATCH & PLAY ONLINE, pushing UiNav modal.
	var play_tile: Control = hub.get_node("Design/PanelWrap/Body/Grid/PlayTile")
	play_tile.grab_focus()
	await _frames(2)
	nav.confirmed.emit()
	await _frames(4)
	_check(bool(hub.get("_play_modal_open")), "PLAY opens _play_modal")
	_check(bool(nav.is_modal()), "PLAY modal pushes itself onto UiNav modal stack")

	# Esc closes modal cleanly, pops UiNav modal stack, and restores focus to PLAY tile.
	nav.cancelled.emit()
	await _frames(4)
	_check(not bool(hub.get("_play_modal_open")), "Esc closes _play_modal")
	_check(not bool(nav.is_modal()), "closing _play_modal pops UiNav modal stack")
	_check(hub.get_viewport().gui_get_focus_owner() == play_tile,
		"Esc from _play_modal keeps focus on PLAY tile")

	# Open modal again and choose LOCAL MATCH -> controller_select.tscn.
	play_tile.grab_focus()
	await _frames(2)
	nav.confirmed.emit()
	await _frames(4)
	nav.confirmed.emit() # default focused action is LOCAL MATCH
	await _frames(10)
	var ctrl_scene := current_scene
	_check(ctrl_scene != null and ctrl_scene.get_script() != null
		and str(ctrl_scene.get_script().resource_path).ends_with("controller_select.gd"),
		"LOCAL MATCH navigates to controller_select")
	_check(not CareerSession.pending_match.is_empty()
		and str(CareerSession.pending_match.get("mode", "")) == "local",
		"CareerSession.pending_match populated with mode='local'")
	if ctrl_scene != null and ctrl_scene.get("view") != null:
		var ssv: SideSelectView = ctrl_scene.get("view")
		_check(ssv.teams_visible(), "SideSelectView shows career home/away team headers")
		var own_side := str(CareerSession.pending_match.get("own_side", "home"))
		_check(ssv.team_own_visible(own_side) and not ssv.team_own_visible("away" if own_side == "home" else "home"),
			"SideSelectView shows YOUR CLUB chip only on the manager's side")

	# Confirm keyboard (starts on home) -> skips team_select and lands on kit_select!
	nav.confirmed.emit()
	await _frames(10)
	var kit_scene := current_scene
	_check(kit_scene != null and kit_scene.get_script() != null
		and str(kit_scene.get_script().resource_path).ends_with("kit_select.gd"),
		"controller_select skips team_select and opens kit_select in career mode")

	# Confirm home kit then away kit -> prematch.tscn!
	nav.confirmed.emit()
	await _frames(4)
	nav.confirmed.emit()
	await _frames(10)
	var pre_scene := current_scene
	_check(pre_scene != null and pre_scene.get_script() != null
		and str(pre_scene.get_script().resource_path).ends_with("prematch.gd"),
		"kit_select opens prematch (Match Hub)")

	if pre_scene != null:
		# Verify MATCH OPTIONS edit persists to career & sets options_dirty when autosave=false.
		pre_scene.call("_on_option_changed", "difficulty", 0.9)
		_check(is_equal_approx(float(career.match_settings().get("difficulty", 0.0)), 0.9),
			"prematch option edit writes to career.set_match_setting()")
		_check(CareerSession.options_dirty,
			"prematch option edit sets CareerSession.options_dirty when autosave=false")
		# Verify build_package builds a career package without mutating career.lineup.
		var pkg: Dictionary = pre_scene.call("build_package")
		_check(bool(pkg.get("career", false)) and pkg.has("rules") and pkg.has("fixture_meta"),
			"prematch build_package produces a career package with rules and fixture_meta")
		_check(career.lineup == orig_lineup, "prematch never mutates career.lineup")
		# EXIT returns to CareerHub, clears pending_match, and transfers options_dirty -> _dirty!
		pre_scene.call("_on_exit_requested")
		await _frames(12)
		_check(current_scene != null and current_scene.name == "CareerHub",
			"prematch EXIT returns to CareerHub")
		_check(CareerSession.pending_match.is_empty(), "prematch EXIT clears pending_match")
		_check(bool(current_scene.get("_dirty")),
			"CareerHub absorbs CareerSession.options_dirty into _dirty on return")
		var returned_play: Control = current_scene.get_node_or_null("Design/PanelWrap/Body/Grid/PlayTile")
		_check(returned_play != null and current_scene.get_viewport().gui_get_focus_owner() == returned_play,
			"returning to CareerHub restores focus to PLAY tile")


func _test_hud_aggregate_plate_and_choice_needed() -> void:
	# 1. GpfSlice.choice_needed respects strict_rules.
	var gpf_slice_script := load("res://scripts/match/gpf_slice.gd")
	var draw_90_snap := {
		"phase_break_pending": true,
		"phase_break_next_phase": 3,
		"score0": 1,
		"score1": 1,
		"game_over": false,
		"shootout_active": false,
	}
	_check(gpf_slice_script.choice_needed(draw_90_snap),
		"choice_needed returns true on 90' draw when strict_rules is absent/false")
	var strict_snap := draw_90_snap.duplicate()
	strict_snap["strict_rules"] = true
	_check(not gpf_slice_script.choice_needed(strict_snap),
		"choice_needed returns false when strict_rules == true")

	# 2. Sibling AggregatePlate in GpfHud.
	var hud := GpfHud.new()
	get_root().add_child(hud)
	hud.setup_core(null)
	hud.build_overlays()
	await _frames(2)

	var base_width := hud.scoreboard.size.x
	var base_edge := hud.scoreboard.team_outer_edge_x(1)
	var snap1 := {
		"score0": 1, "score1": 0, "match_time_ms": 600000,
		"paused": false, "in_play": true,
		"is_second_leg": false, "leg1_home": 0, "leg1_away": 0,
	}
	hud.apply_snapshot(snap1)
	_check(hud.aggregate_plate != null and not hud.aggregate_plate.visible,
		"AggregatePlate is hidden when is_second_leg == false")
	_check(hud.aggregate_plate.get_parent() == hud.root_layer,
		"AggregatePlate is a sibling of MatchScoreboard under root_layer")

	var snap2 := {
		"score0": 0, "score1": 2, "match_time_ms": 1200000,
		"paused": false, "in_play": true,
		"is_second_leg": true, "leg1_home": 1, "leg1_away": 0,
	}
	hud.apply_snapshot(snap2)
	_check(hud.aggregate_plate.visible, "AggregatePlate is visible when is_second_leg == true")
	_check(hud.aggregate_plate.score_text() == "1 - 2",
		"AggregatePlate sums leg1 + current score live (got '%s')" % hud.aggregate_plate.score_text())
	_check(is_equal_approx(hud.aggregate_plate.position.x, hud.scoreboard.position.x + hud.scoreboard.size.x + 8.0),
		"AggregatePlate sits 8 px right of MatchScoreboard")
	_check(is_equal_approx(hud.scoreboard.size.x, base_width)
		and is_equal_approx(hud.scoreboard.team_outer_edge_x(1), base_edge),
		"MatchScoreboard width and team_outer_edge_x(1) are completely unchanged")
	hud.queue_free()


func _test_pause_screen_and_match_result_career() -> void:
	# 1. PauseScreen in career mode (host/local): 1 QUIT page, pager hidden, FORFEIT modal with STAY default.
	var ps := PAUSE_SCENE.instantiate() as PauseScreen
	get_root().add_child(ps)
	await _frames(2)
	ps.set_career_mode(true, false)
	ps.open(0)
	await _frames(2)
	_check(ps.quit_tile.page_count == 1,
		"PauseScreen career mode filters QUIT_PAGES to 1 page (QUIT MATCH)")
	_check(not ps._pager.visible, "PauseScreen career mode hides quit pager dots")

	var forfeited := [false]
	ps.forfeit_requested.connect(func() -> void: forfeited[0] = true)
	ps.quit_tile.pressed.emit()
	await _frames(2)
	_check(ps.modal != null and ps.modal.is_open(),
		"PauseScreen QUIT MATCH opens FORFEIT MATCH? modal in career mode")
	var modal_body := _find_label_containing(ps.modal, "FORFEIT MATCH?")
	_check(modal_body, "Career forfeit modal shows 'FORFEIT MATCH?' warning")
	# Pressing confirm immediately activates default focused action (STAY -> cancel), NOT forfeit!
	ps.modal.activate_focused()
	await _frames(2)
	_check(not forfeited[0], "Default focus in FORFEIT modal is STAY (does not forfeit)")

	# Re-open and move focus to FORFEIT & QUIT -> emits forfeit_requested!
	ps.quit_tile.pressed.emit()
	await _frames(2)
	ps.modal.move_focus(Vector2i.DOWN)
	ps.modal.activate_focused()
	await _frames(2)
	_check(forfeited[0], "Choosing FORFEIT & QUIT emits forfeit_requested")
	ps.queue_free()

	# 2. GpfMatchOver + MatchResultScreen in career mode.
	var mo := GpfMatchOver.new()
	get_root().add_child(mo)
	mo.setup()
	var career_pkg := {
		"career": true,
		"home": {"name": "FC Barcelona", "league": "LaLiga"},
		"away": {"name": "Real Madrid", "league": "LaLiga"},
		"fixture_meta": {"competition_name": "Copa del Rey"},
	}
	mo.set_match(null, career_pkg)
	mo.open_result()
	await _frames(2)
	var data: Dictionary = mo.call("_data", "")
	_check(str(data.get("meta", "")) == "Copa del Rey",
		"GpfMatchOver._data() reads competition_name from fixture_meta")
	var restart_tile: BentoTile = mo.result._tiles[1]
	_check(restart_tile.disabled, "MatchResultScreen disables RESTART MATCH in career mode")
	_check(_find_label_containing(restart_tile, "CAREER"),
		"MatchResultScreen marks disabled RESTART MATCH tile with 'CAREER' chip")
	mo.queue_free()


func _test_game_plan_filters_blocked_bench() -> void:
	# Squad with 11 active + 2 bench (one available, one blocked) -> < 18 players!
	var blocked_db := 99002
	var avail_db := 99001
	var players_pkg: Array = []
	for i in range(11):
		players_pkg.append({"database_id": 99100 + i, "last_name": "S%d" % i, "blocked": false})
	players_pkg.append({"database_id": avail_db, "last_name": "BenchOk", "blocked": false})
	players_pkg.append({"database_id": blocked_db, "last_name": "BenchBlocked", "blocked": true})
	var prev_pkg := ShellState.match_package
	ShellState.match_package = {
		"career": true,
		"home": {"players": players_pkg},
		"away": {"players": players_pkg},
	}
	var gp := GpfGamePlan.new()
	gp.mode = "match"
	gp._build_match_roster()
	var squad_players: Array = []
	for i in range(11):
		squad_players.append({"id": i + 1, "database_id": 99100 + i, "name": "S%d" % i,
			"active": true, "left_pitch": false})
	squad_players.append({"id": 12, "database_id": avail_db, "name": "BenchOk",
		"active": false, "left_pitch": false})
	squad_players.append({"id": 13, "database_id": blocked_db, "name": "BenchBlocked",
		"active": false, "left_pitch": false})
	var entries: Array = gp._match_entries(0, {"players": squad_players})
	var has_avail := false
	var has_blocked := false
	for e in entries:
		if int(e.get("database_id", 0)) == avail_db:
			has_avail = true
		if int(e.get("database_id", 0)) == blocked_db:
			has_blocked = true
	_check(has_avail and not has_blocked,
		"GpfGamePlan._match_entries hides blocked players from pause bench even when < 18 players")
	gp.free()
	ShellState.match_package = prev_pkg


func _test_hub_return_with_post_match_result() -> void:
	var career := _make_matchday_career(5502)
	var fix := CareerSeason.next_fixture(career)
	var ctx := CareerMatchContext.build(catalog, career, "local")
	var pkg := MatchPackage.new().build_from_career(catalog, career, ctx, {})
	var report := {
		"score0": 2, "score1": 0, "had_extra_time": false, "had_shootout": false,
		"match_phase": 2, "ended_minute": 90,
		"goals": [], "cards": [], "subs": [], "fatigue": {},
	}
	CareerMatchSettlement.commit_played(career, catalog, null, ctx, pkg, report)
	CareerSession.career = career
	CareerSession.catalog = catalog
	CareerSession.store = null

	change_scene_to_file("res://scenes/career_hub.tscn")
	await _frames(14)
	var hub := current_scene
	_check(hub != null and hub.name == "CareerHub", "CareerHub loads on post-match return")
	if hub != null:
		var ov = hub.get("_match_overlay")
		_check(ov != null and ov.is_open(),
			"CareerHub._ready() opens match overlay immediately on post_match_result")
		_check(str(hub.get("_match_phase")) == "matchday_results",
			"CareerHub._ready() lands on RESULTS OF THE DAY")
		_check(CareerSession.post_match_result.is_empty(),
			"CareerHub._ready() consumes and clears CareerSession.post_match_result")
		_check(bool(hub.get("_dirty")),
			"CareerHub._ready() preserves dirty flag when autosave=false")


func _test_two_legged_postmatch_results_and_bracket() -> void:
	var career := CareerFactory.create(catalog, ShellState.DEFAULT_HOME_TEAM_ID,
		"Cup Manager", 1, 7711, "real", "static")
	career.autosave = false
	var own_id := str(career.club_id)
	var opp_id := str(ShellState.DEFAULT_AWAY_TEAM_ID)
	var leg1 := {
		"id": "euro:CL:r16:00:0", "round": 51, "date": "2027-03-10",
		"home": opp_id, "away": own_id, "tie": "r16:00", "leg": 0,
		"group": -1, "competition": "CL", "stage": "euro:CL", "stage_round": 2,
	}
	var leg2 := {
		"id": "euro:CL:r16:00:1", "round": 52, "date": "2027-03-17",
		"home": own_id, "away": opp_id, "tie": "r16:00", "leg": 1,
		"group": -1, "competition": "CL", "stage": "euro:CL", "stage_round": 2,
	}
	if not (career.data.get("schedule") is Array):
		career.data["schedule"] = []
	if not (career.data.get("results") is Dictionary):
		career.data["results"] = {}
	(career.data["schedule"] as Array).append(leg1)
	(career.data["schedule"] as Array).append(leg2)
	(career.data["results"] as Dictionary)["euro:CL:r16:00:0"] = {"home": 2, "away": 1}
	(career.data["results"] as Dictionary)["euro:CL:r16:00:1"] = {"home": 2, "away": 0}
	var md := CareerSeason.matchday_state(career, {}, "UEFA Champions League", leg2, catalog)
	_check(str(md.get("round_label", "")) == "ROUND OF 16 · LEG 2",
		"2nd-leg matchday round_label is 'ROUND OF 16 · LEG 2' (got '%s')" % str(md.get("round_label", "")))
	var res_arr: Array = md.get("results", [])
	_check(res_arr.size() == 1,
		"2nd-leg matchday_state filters only leg 2 fixtures, not leg 1 (got %d)" % res_arr.size())
	if not res_arr.is_empty():
		var row: Dictionary = res_arr[0]
		_check(bool(row.get("is_second_leg", false)), "2nd-leg result row sets is_second_leg=true")
		var agg: Dictionary = row.get("agg", {})
		_check(int(agg.get("home", -1)) == 3 and int(agg.get("away", -1)) == 2,
			"2nd-leg result row computes aggregate 3-2 (got %d-%d)" % [int(agg.get("home", -1)), int(agg.get("away", -1))])
		_check(str(row.get("winner_id", "")) == own_id,
			"2nd-leg result row identifies advancing club as winner_id")
	_check(bool(md.get("has_bracket", false)), "knockout matchday_state sets has_bracket=true")

	# Verify CareerMatchOverlay renders AGG subtitle and ADV chip on results step.
	var ov := CareerMatchOverlay.new()
	get_root().add_child(ov)
	ov.layout_overlay(Rect2(Vector2.ZERO, Vector2(1480.0, 820.0)))
	ov.render_matchday(md, "results")
	ov.open()
	await _frames(2)
	_check(_find_label_containing(ov, "ROUND OF 16 · LEG 2"),
		"CareerMatchOverlay header shows 'ROUND OF 16 · LEG 2'")
	_check(_find_label_containing(ov, "AGG 3 : 2"),
		"CareerMatchOverlay result row shows 'AGG 3 : 2'")
	_check(_find_label_containing(ov, "ADV"),
		"CareerMatchOverlay result row shows 'ADV' badge for advancing club")
	_check(_find_label_containing(ov, "1 / 2"),
		"CareerMatchOverlay header shows '1 / 2' when bracket step is available")
	ov.queue_free()

	# Verify CareerTournamentView Variant 1 per-leg alignment (flipped Leg 1/Leg 2) & penalty marker.
	var tv := CareerTournamentView.new()
	var home_club := {"id": own_id, "name": "FC Barcelona", "logo": ""}
	var away_club := {"id": opp_id, "name": "AS Roma", "logo": ""}
	var tie_two_leg := {
		"home": home_club, "away": away_club,
		"score": "3–2", "winner": own_id, "own": true,
		"legs": [
			{"leg": 0, "home": away_club, "away": home_club, "score": "2–1"},
			{"leg": 1, "home": home_club, "away": away_club, "score": "2–0"},
		],
	}
	var info := tv._extract_tie_legs(tie_two_leg, home_club, away_club)
	_check(bool(info["two_legged"]) and int(info["played_legs"]) == 2,
		"CareerTournamentView._extract_tie_legs recognizes 2 played legs")
	_check(info["home_legs"] == ["1", "2"] and info["away_legs"] == ["2", "0"],
		"CareerTournamentView._extract_tie_legs aligns flipped Leg 1/Leg 2 goals to row clubs (got %s vs %s)" % [
			str(info["home_legs"]), str(info["away_legs"])])
	var tie_pens := {
		"home": home_club, "away": away_club,
		"score": "3–3", "winner": opp_id, "own": false,
		"legs": [
			{"leg": 0, "home": home_club, "away": away_club, "score": "2–3"},
			{"leg": 1, "home": away_club, "away": home_club, "score": "0–1 (4–5 p)"},
		],
	}
	var pen_info := tv._extract_tie_legs(tie_pens, home_club, away_club)
	_check(bool(pen_info["pen_decided"]) and pen_info["home_legs"] == ["2", "1"]
		and pen_info["away_legs"] == ["3", "0"],
		"CareerTournamentView._extract_tie_legs flags penalties and aligns reversed 2nd leg")
	tv.free()


func _find_label_containing(node: Node, needle: String) -> bool:
	if node is Label and (node as Label).text.find(needle) >= 0:
		return true
	for child in node.get_children():
		if _find_label_containing(child, needle):
			return true
	return false
