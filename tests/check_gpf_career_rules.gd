extends SceneTree
# Headless check for Ticket 02: C++ runtime starting fatigue, blocked-player
# rejection, strict MatchRules (league/cup/supercup/2-leg/singleton reset),
# and get_match_report() telemetry (starters at 00:00, goals/assists/penalties/
# own goals, yellow/yellow_red/red cards, substitutions, fatigue).
#
# Run:  godot --headless --path . -s res://tests/check_gpf_career_rules.gd

const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")

const PHASE_PRE_MATCH := 0
const PHASE_1ST_HALF := 1
const PHASE_2ND_HALF := 2
const PHASE_1ST_EXTRA := 3
const PHASE_2ND_EXTRA := 4
const PHASE_PENALTIES := 5

const TOUCH_INTENTIONAL_KICKED := 0
const TOUCH_INTENTIONAL_NONKICKED := 1
const TOUCH_ACCIDENTAL := 2

const SET_PIECE_CORNER := 4
const SET_PIECE_PENALTY := 6

var failures: Array[String] = []
var runtime: Node
var base_pkg: Dictionary = {}


func _init() -> void:
	runtime = ClassDB.instantiate("GpfRuntimeNode")
	if runtime == null:
		print("CHECK FAIL: GpfRuntimeNode is not registered")
		quit(1)
		return
	runtime.set("manual_step", true)
	runtime.set("auto_start_match", false)
	runtime.set("human_control", false)
	runtime.set("match_duration", 0.0)
	get_root().add_child(runtime)
	runtime.start_runtime_now()
	if not runtime.is_runtime_ready():
		print("CHECK FAIL: runtime did not start: ", runtime.get_last_error())
		quit(1)
		return

	base_pkg = MatchPackageFixture.build("", ShellState.DEFAULT_HOME_TEAM_ID,
		ShellState.DEFAULT_AWAY_TEAM_ID, {"duration": 0.0})
	if base_pkg.is_empty():
		print("CHECK FAIL: match package fixture could not be built")
		quit(1)
		return

	_test_prematch_blocked_swap()
	_test_fatigue_blocked_starters_and_report()
	_test_rules_league_allow_draw()
	_test_rules_supercup_pens_90()
	_test_rules_cup_extra_time_and_pens()
	_test_rules_second_leg_level_goes_to_et()
	_test_rules_second_leg_decisive_ends_at_90()
	_test_quick_match_resets_rules()

	runtime.stop_match()
	if failures.is_empty():
		print("CHECK PASS: gpf career rules & match report")
		quit(0)
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		quit(1)


func _make_pkg(rules: Dictionary = {}, fatigue_slot0 := 100, block_last := false) -> Dictionary:
	var pkg: Dictionary = base_pkg.duplicate(true)
	if not rules.is_empty():
		pkg["career"] = true
		pkg["rules"] = rules.duplicate(true)
	var home_players: Array = pkg["home"]["players"]
	home_players[0]["fatigue"] = fatigue_slot0
	if block_last and home_players.size() > 11:
		home_players[home_players.size() - 1]["blocked"] = true
	return pkg


func _start_pkg(pkg: Dictionary) -> bool:
	runtime.stop_match()
	runtime.clear_prematch_plan_data()
	if not runtime.set_match_package(pkg):
		_fail("set_match_package failed: " + runtime.get_last_error())
		return false
	if not runtime.start_match():
		_fail("start_match failed: " + runtime.get_last_error())
		return false
	return true


func _advance_until(cond: Callable, max_ticks := 4000, step := 20) -> bool:
	var ticks := 0
	while ticks < max_ticks:
		if cond.call():
			return true
		runtime.step_fixed(step)
		ticks += step
	return cond.call()


func _skip_to_end_of_phase(target_phase: int) -> bool:
	# Wait until match is in play & not in set piece during target_phase, then skip clock.
	var ready := _advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		if bool(s.get("paused", false)):
			runtime.continue_after_phase_break()
			runtime.resume_match()
		return int(s.get("match_phase", -1)) == target_phase \
			and bool(s.get("in_play", false)) \
			and not bool(s.get("in_set_piece", false)) \
			and not bool(s.get("goal_scored", false))
	, 4000, 10)
	if not ready:
		return false
	return bool(runtime.debug_skip_to_period_end())


func _force_goal_for_team(scoring_team: int) -> bool:
	var snap: Dictionary = runtime.get_snapshot()
	var before := int(snap.get("score0", 0)) + int(snap.get("score1", 0))
	var target_side := int(snap.get("team1_side", 1)) if scoring_team == 0 else int(snap.get("team0_side", -1))
	# Goal of `other` team is at X = other_side * 55.0
	var gx := float(target_side) * 54.6
	var vx := float(target_side) * 40.0
	runtime.debug_set_ball(Vector3(gx, 0.0, 1.0), Vector3(vx, 0.0, 0.0))
	return _advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		return int(s.get("score0", 0)) + int(s.get("score1", 0)) > before
	, 200, 5)


func _test_prematch_blocked_swap() -> void:
	var pkg := _make_pkg({"allow_draw": true, "tiebreak_method": "none"}, 100, true)
	runtime.stop_match()
	runtime.clear_prematch_plan_data()
	_check(runtime.set_match_package(pkg), "prematch set_match_package with blocked player succeeds")
	var order_before: PackedInt32Array = runtime.debug_get_plan_order(0)
	var starter_db := int(order_before[1])
	var blocked_db := int(order_before[order_before.size() - 1])
	# e_NetPlanOp_Swap == 0
	runtime.net_commit_plan(0, PackedInt32Array([0, starter_db, blocked_db]))
	var order_after: PackedInt32Array = runtime.debug_get_plan_order(0)
	_check(order_after == order_before,
		"prematch PlanSwap involving blocked player is rejected without mutating order")


func _test_fatigue_blocked_starters_and_report() -> void:
	var pkg := _make_pkg({"allow_draw": true, "tiebreak_method": "none"}, 60, true)
	if not _start_pkg(pkg):
		return

	# 1. Check starters0/1 at 00:00 (e_MatchPhase_PreMatch, before first kickoff).
	var pre_report: Dictionary = runtime.get_match_report()
	_check(int(pre_report.get("match_phase", -1)) == PHASE_PRE_MATCH,
		"pre-kickoff report sees match_phase == PreMatch")
	_check((pre_report.get("starters0", []) as Array).size() == 11
		and (pre_report.get("starters1", []) as Array).size() == 11,
		"starters0/1 have 11 database_ids at 00:00 before kickoff")

	# 2. Check starting fatigue ~60 and persistence across set-piece ResetPosition.
	var squad0: Dictionary = runtime.get_squad(0)
	var players0: Array = squad0.get("players", [])
	var slot0_db := int(pkg["home"]["players"][0]["database_id"])
	var initial_fat := int((pre_report.get("fatigue", {}) as Dictionary).get(slot0_db, -1))
	_check(initial_fat >= 58 and initial_fat <= 62,
		"starting fatigue=60 applied in PlayerBase::PlayerBase (got %d)" % initial_fat)

	# Run into live play, then force a set piece (triggers ResetSituation/ResetPosition).
	var in_play_ok := _advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		return int(s.get("match_phase", 0)) == PHASE_1ST_HALF \
			and bool(s.get("in_play", false)) and not bool(s.get("in_set_piece", false))
	, 2000, 10)
	_check(in_play_ok, "match enters 1st half open play")
	runtime.debug_force_set_piece(2, 0) # corner
	runtime.step_fixed(250) # wait past prepareTime (ResetSituation)
	var after_sp_fat := int((runtime.get_match_report().get("fatigue", {}) as Dictionary).get(slot0_db, -1))
	_check(after_sp_fat <= 65,
		"starting fatigue is NOT reset to 100 after set piece ResetPosition (got %d)" % after_sp_fat)

	# 3. Blocked player rejected by queue_substitution; valid bench player accepted & applied.
	var starter_id := int(players0[2]["id"])
	var valid_bench_id := int(players0[11]["id"])
	var blocked_id := int(players0[players0.size() - 1]["id"])
	var blocked_sub := bool(runtime.queue_substitution(0, starter_id, blocked_id))
	_check(not blocked_sub, "queue_substitution rejects blocked player")
	var valid_sub := bool(runtime.queue_substitution(0, starter_id, valid_bench_id))
	_check(valid_sub, "queue_substitution accepts available bench player")

	# Advance past set piece startTime so pending sub applies.
	var sub_applied := _advance_until(func() -> bool:
		return (runtime.get_match_report().get("subs", []) as Array).size() >= 1
	, 1000, 10)
	_check(sub_applied, "queued valid substitution applies and appears in get_match_report().subs")

	# 4. Cards: yellow, yellow_red, and direct red even after yellow (cards == 4).
	runtime.debug_give_yellow_card(0, false) # 1st yellow to first non-GK active player
	runtime.debug_give_yellow_card(0, false) # 2nd yellow to same player -> yellow_red
	runtime.debug_give_yellow_card(1, false) # 1st yellow on team1
	runtime.debug_give_red_card(1, false)    # direct red on same team1 player (cards == 4 -> "red")
	var card_rep: Array = runtime.get_match_report().get("cards", [])
	_check(card_rep.size() == 4, "get_match_report().cards records all 4 card events (got %d)" % card_rep.size())
	if card_rep.size() >= 4:
		_check(str(card_rep[0]["kind"]) == "yellow", "1st yellow recorded as 'yellow'")
		_check(str(card_rep[1]["kind"]) == "yellow_red", "2nd yellow recorded as 'yellow_red'")
		_check(str(card_rep[2]["kind"]) == "yellow", "team1 1st yellow recorded as 'yellow'")
		_check(str(card_rep[3]["kind"]) == "red", "direct red after yellow (cards==4) recorded as 'red'")

	# 5. Assist tracking: pass from slot 5 -> slot 6 on team0 -> goal.
	_advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		return bool(s.get("in_play", false)) and not bool(s.get("in_set_piece", false))
	, 1500, 10)
	var assister_db := int(pkg["home"]["players"][5]["database_id"])
	var scorer_db := int(pkg["home"]["players"][6]["database_id"])
	runtime.debug_simulate_touch(0, 5, TOUCH_INTENTIONAL_KICKED)
	runtime.step_fixed(10)
	runtime.debug_simulate_touch(0, 6, TOUCH_INTENTIONAL_KICKED)
	_check(_force_goal_for_team(0), "forced goal with teammate assist scores")
	var goals: Array = runtime.get_match_report().get("goals", [])
	_check(goals.size() >= 1, "goal recorded in get_match_report().goals")
	if not goals.is_empty():
		var g: Dictionary = goals[goals.size() - 1]
		_check(int(g["team"]) == 0 and int(g["scorer_id"]) == scorer_db
			and int(g["assist_id"]) == assister_db and not bool(g["penalty"]) and not bool(g["own_goal"]),
			"goal records correct scorer_id, assist_id, penalty=false, own_goal=false")

	# 6. Own goal: team1 defender touches last -> ball enters team1 goal (team0 benefits).
	_advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		return bool(s.get("in_play", false)) and not bool(s.get("in_set_piece", false)) \
			and not bool(s.get("goal_scored", false))
	, 2000, 10)
	var og_defender_db := int(pkg["away"]["players"][3]["database_id"])
	runtime.debug_simulate_touch(1, 3, TOUCH_INTENTIONAL_KICKED)
	_check(_force_goal_for_team(0), "forced own goal scores for beneficiary team 0")
	goals = runtime.get_match_report().get("goals", [])
	if goals.size() >= 2:
		var g: Dictionary = goals[goals.size() - 1]
		_check(int(g["team"]) == 0 and bool(g["own_goal"]) and int(g["scorer_id"]) == og_defender_db
			and int(g["assist_id"]) == -1 and not bool(g["penalty"]),
			"own goal records beneficiary team=0, offender scorer_id, assist_id=-1, own_goal=true")

	# 7. Direct penalty vs rebound penalty (touchesSinceRestart == 1 vs 2).
	_advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		return bool(s.get("in_play", false)) and not bool(s.get("in_set_piece", false)) \
			and not bool(s.get("goal_scored", false))
	, 2000, 10)
	runtime.debug_force_set_piece(SET_PIECE_PENALTY, 0)
	_advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		return bool(s.get("in_play", false)) and int(s.get("set_piece_type", 0)) == SET_PIECE_PENALTY
	, 1000, 10)
	runtime.debug_simulate_touch(0, 7, TOUCH_INTENTIONAL_KICKED)
	_check(_force_goal_for_team(0), "direct penalty goal scores")
	goals = runtime.get_match_report().get("goals", [])
	if not goals.is_empty():
		var g: Dictionary = goals[goals.size() - 1]
		_check(bool(g["penalty"]) and int(g["assist_id"]) == -1,
			"direct penalty (1 touch) has penalty=true and assist_id=-1")

	# Rebound after penalty (2 touches from teammates -> open play goal + assist).
	_advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		return bool(s.get("in_play", false)) and not bool(s.get("in_set_piece", false)) \
			and not bool(s.get("goal_scored", false))
	, 2000, 10)
	runtime.debug_force_set_piece(SET_PIECE_PENALTY, 0)
	_advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		return bool(s.get("in_play", false)) and int(s.get("set_piece_type", 0)) == SET_PIECE_PENALTY
	, 1000, 10)
	var pen_taker_db := int(pkg["home"]["players"][7]["database_id"])
	var rebounder_db := int(pkg["home"]["players"][8]["database_id"])
	runtime.debug_simulate_touch(0, 7, TOUCH_INTENTIONAL_KICKED)
	runtime.debug_simulate_touch(1, 0, TOUCH_ACCIDENTAL) # keeper save (accidental!) does NOT break assist chain
	runtime.debug_simulate_touch(0, 8, TOUCH_INTENTIONAL_KICKED)
	_check(_force_goal_for_team(0), "rebound after penalty scores")
	goals = runtime.get_match_report().get("goals", [])
	if not goals.is_empty():
		var g: Dictionary = goals[goals.size() - 1]
		_check(not bool(g["penalty"]) and int(g["scorer_id"]) == rebounder_db
			and int(g["assist_id"]) == pen_taker_db,
			"penalty rebound (2 touches + accidental GK touch) has penalty=false and assist_id=taker")


func _test_rules_league_allow_draw() -> void:
	var pkg := _make_pkg({"allow_draw": true, "tiebreak_method": "none"})
	if not _start_pkg(pkg):
		return
	_check(_skip_to_end_of_phase(PHASE_1ST_HALF), "league: skip 1st half")
	_check(_skip_to_end_of_phase(PHASE_2ND_HALF), "league: skip 2nd half (0-0 draw)")
	var over := _advance_until(func() -> bool:
		return bool(runtime.get_snapshot().get("game_over", false))
	, 1500, 10)
	var snap: Dictionary = runtime.get_snapshot()
	_check(over and bool(snap.get("ended_in_regular_time", false))
		and bool(snap.get("strict_rules", false)),
		"league allow_draw=true ends 0-0 draw at 90' with ended_in_regular_time=true & strict_rules=true")


func _test_rules_supercup_pens_90() -> void:
	var pkg := _make_pkg({"allow_draw": false, "tiebreak_method": "pens"})
	if not _start_pkg(pkg):
		return
	_check(_skip_to_end_of_phase(PHASE_1ST_HALF), "supercup: skip 1st half")
	_check(_skip_to_end_of_phase(PHASE_2ND_HALF), "supercup: skip 2nd half (0-0 draw)")
	var parked := _advance_until(func() -> bool:
		return bool(runtime.get_snapshot().get("shootout_order_pending", false))
	, 1500, 10)
	var snap: Dictionary = runtime.get_snapshot()
	var rep: Dictionary = runtime.get_match_report()
	_check(parked, "supercup pens: draw at 90' parks immediately at shootout_order_pending")
	_check(int(snap.get("match_phase", -1)) == PHASE_PENALTIES,
		"supercup pens: phase jumps directly to Penalties (5)")
	_check(int(snap.get("match_time_ms", -1)) == 5400000,
		"supercup pens: match clock stays at 90:00 (5400000 ms), not 120:00 (got %d)" % int(snap.get("match_time_ms", -1)))
	_check(not bool(rep.get("had_extra_time", true))
		and int(rep.get("et_score0", -1)) == 0 and int(rep.get("et_score1", -1)) == 0
		and int(rep.get("ended_minute", -1)) == 90,
		"supercup pens report: had_extra_time=false, et_score=0-0, ended_minute=90")


func _test_rules_cup_extra_time_and_pens() -> void:
	var pkg := _make_pkg({"allow_draw": false, "tiebreak_method": "extra_time_pens"})
	if not _start_pkg(pkg):
		return
	_check(_skip_to_end_of_phase(PHASE_1ST_HALF), "cup: skip 1st half")
	_check(_skip_to_end_of_phase(PHASE_2ND_HALF), "cup: skip 2nd half (0-0)")
	var entered_et := _advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		if bool(s.get("paused", false)):
			runtime.continue_after_phase_break()
			runtime.resume_match()
		return int(s.get("match_phase", -1)) == PHASE_1ST_EXTRA and bool(s.get("in_play", false))
	, 2000, 10)
	_check(entered_et and not bool(runtime.get_snapshot().get("game_over", false)),
		"cup extra_time_pens: 0-0 at 90' enters 1stExtraTime")
	_check(_skip_to_end_of_phase(PHASE_1ST_EXTRA), "cup: skip 1st extra time")
	_check(_skip_to_end_of_phase(PHASE_2ND_EXTRA), "cup: skip 2nd extra time (0-0)")
	var parked := _advance_until(func() -> bool:
		return bool(runtime.get_snapshot().get("shootout_order_pending", false))
	, 1500, 10)
	var snap: Dictionary = runtime.get_snapshot()
	var rep: Dictionary = runtime.get_match_report()
	_check(parked, "cup extra_time_pens: 0-0 at 120' parks at shootout_order_pending")
	_check(int(snap.get("match_time_ms", -1)) == 7200000 and bool(rep.get("had_extra_time", false))
		and int(rep.get("ended_minute", -1)) == 120,
		"cup extra_time_pens: clock=120:00 (7200000), had_extra_time=true, ended_minute=120")


func _test_rules_second_leg_level_goes_to_et() -> void:
	# Leg 1: away won 1:0 at home -> leg1_home=0, leg1_away=1.
	# In Leg 2: home scores 1 (1-0) -> agg 1:1 -> MUST go to 1stExtraTime, NOT end at 90'!
	var pkg := _make_pkg({
		"allow_draw": false, "tiebreak_method": "extra_time_pens",
		"is_second_leg": true, "leg1_home": 0, "leg1_away": 1,
		"away_goals": false, "away_goals_extra_time": true,
	})
	if not _start_pkg(pkg):
		return
	_check(_skip_to_end_of_phase(PHASE_1ST_HALF), "2leg level: skip 1st half")
	_advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		if bool(s.get("paused", false)):
			runtime.continue_after_phase_break()
			runtime.resume_match()
		return int(s.get("match_phase", -1)) == PHASE_2ND_HALF \
			and bool(s.get("in_play", false)) and not bool(s.get("in_set_piece", false))
	, 2000, 10)
	runtime.debug_simulate_touch(0, 6, TOUCH_INTENTIONAL_KICKED)
	_check(_force_goal_for_team(0), "2leg level: team0 scores to make Leg 2 1-0 (agg 1-1)")
	_check(_skip_to_end_of_phase(PHASE_2ND_HALF), "2leg level: skip end of 2nd half")
	var entered_et := _advance_until(func() -> bool:
		var s: Dictionary = runtime.get_snapshot()
		if bool(s.get("paused", false)):
			runtime.continue_after_phase_break()
			runtime.resume_match()
		return int(s.get("match_phase", -1)) == PHASE_1ST_EXTRA
	, 2000, 10)
	var snap: Dictionary = runtime.get_snapshot()
	_check(entered_et and not bool(snap.get("game_over", false))
		and bool(snap.get("is_second_leg", false))
		and int(snap.get("leg1_home", -1)) == 0 and int(snap.get("leg1_away", -1)) == 1,
		"2leg level (Leg1 0-1 + Leg2 1-0 = agg 1-1): continues to 1stExtraTime, snapshot carries leg1")


func _test_rules_second_leg_decisive_ends_at_90() -> void:
	# Leg 1: team0 won 2:0 -> leg1_home=2, leg1_away=0.
	# Leg 2: 0-0 draw at 90' -> agg 2:0 -> MUST end at 90'!
	var pkg := _make_pkg({
		"allow_draw": false, "tiebreak_method": "extra_time_pens",
		"is_second_leg": true, "leg1_home": 2, "leg1_away": 0,
		"away_goals": false, "away_goals_extra_time": true,
	})
	if not _start_pkg(pkg):
		return
	_check(_skip_to_end_of_phase(PHASE_1ST_HALF), "2leg decisive: skip 1st half")
	_check(_skip_to_end_of_phase(PHASE_2ND_HALF), "2leg decisive: skip 2nd half (0-0, agg 2-0)")
	var over := _advance_until(func() -> bool:
		return bool(runtime.get_snapshot().get("game_over", false))
	, 1500, 10)
	var snap: Dictionary = runtime.get_snapshot()
	_check(over and bool(snap.get("ended_in_regular_time", false)),
		"2leg decisive (Leg1 2-0 + Leg2 0-0 = agg 2-0): ends at 90' without extra time")


func _test_quick_match_resets_rules() -> void:
	var qm_pkg := _make_pkg() # no "rules" key
	if not _start_pkg(qm_pkg):
		return
	var snap: Dictionary = runtime.get_snapshot()
	_check(not bool(snap.get("strict_rules", true)) and not bool(snap.get("is_second_leg", true)),
		"Quick Match after career match resets package_rules (strict_rules=false, is_second_leg=false)")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		_fail(message)


func _fail(message: String) -> void:
	failures.append(message)
	print("  FAIL: ", message)
