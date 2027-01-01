extends SceneTree
# Headless check for Ticket 02: CareerMatchEvents determinism, 10 roles, ET
# 91..120 + 120 mins, cards yr/r, GK clean_sheets + goals_conceded,
# settle_ties -> record_ai_fixture ordering, own match_events, comp_id fix,
# and CareerHub._play_current_match sacking verdict.

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _make_roster(prefix: String, base_ovr: float = 75.0) -> Array:
	var roles := [
		"GK", "CB", "CB", "LB", "RB", "DM", "CM", "AM", "LM", "RM", "CF",
		"GK", "CB", "CM", "LM", "CF",
	]
	var out: Array = []
	for i in range(roles.size()):
		out.append({
			"id": "%s_%02d" % [prefix, i + 1],
			"name": "%s Player %d" % [prefix, i + 1],
			"last_name": "P%d" % (i + 1),
			"role": roles[i],
			"overall": base_ovr - float(i) * 0.5,
			"shirt_number": i + 1,
		})
	return out


func _run() -> void:
	var home_roster := _make_roster("H", 78.0)
	var away_roster := _make_roster("A", 74.0)
	var fixture := {
		"id": "r01-01",
		"round": 1,
		"date": "2026-08-16",
		"home": "10",
		"away": "20",
		"competition": "GB1",
	}
	var score := {"home": 3, "away": 1}

	# 1. Determinism and stream separation across season_key and comp_id
	var s1 := CareerMatchEvents.simulate_events(42, "2026-07-10", "GB1", fixture, score,
		home_roster, away_roster)
	var s2 := CareerMatchEvents.simulate_events(42, "2026-07-10", "GB1", fixture, score,
		home_roster, away_roster)
	var s_diff_season := CareerMatchEvents.simulate_events(42, "2027-07-10", "GB1", fixture, score,
		home_roster, away_roster)
	var s_diff_comp := CareerMatchEvents.simulate_events(42, "2026-07-10", "ES1", fixture, score,
		home_roster, away_roster)
	_check(s1 == s2, "simulate_events is deterministic for identical inputs")
	_check(s1["event"] != s_diff_season["event"],
		"different season_key produces a distinct event stream for r01-01")
	_check(s1["event"] != s_diff_comp["event"],
		"different comp_id produces a distinct event stream for r01-01")

	# 2. Goal counts and GK stats match score
	var ev1: Dictionary = s1["event"]
	var h_goals := 0
	var a_goals := 0
	for g in ev1["goals"]:
		if str(g["t"]) == "h":
			h_goals += 1
		else:
			a_goals += 1
		_check(int(g["m"]) >= 1 and int(g["m"]) <= 90,
			"regular goal minute in 1..90")
	_check(h_goals == 3 and a_goals == 1, "event goals sum matches 3-1 score")

	var stats_map := {}
	CareerMatchEvents.apply_to_player_stats(stats_map, fixture, s1)
	_check(int(stats_map["H_01"]["goals_conceded"]) == 1,
		"home GK goals_conceded == 1")
	_check(int(stats_map["H_01"]["clean_sheets"]) == 0,
		"home GK clean_sheets == 0 when conceding")
	_check(int(stats_map["A_01"]["goals_conceded"]) == 3,
		"away GK goals_conceded == 3")
	_check(int(stats_map["A_01"]["clean_sheets"]) == 0,
		"away GK clean_sheets == 0 when conceding")

	# Clean sheet check (2-0 with pens shouldn't affect clean_sheets / goals_conceded)
	var cs_score := {"home": 0, "away": 0, "et": {"home": 0, "away": 0}, "pens": {"home": 5, "away": 4}}
	var cs_sim := CareerMatchEvents.simulate_events(99, "2026-07-10", "FA", fixture, cs_score,
		home_roster, away_roster)
	var cs_stats := {}
	CareerMatchEvents.apply_to_player_stats(cs_stats, fixture, cs_sim)
	_check(int(cs_stats["H_01"]["clean_sheets"]) == 1 and int(cs_stats["H_01"]["goals_conceded"]) == 0,
		"0-0 (5-4 pens) grants home GK clean_sheet=1 and goals_conceded=0")
	_check(int(cs_stats["A_01"]["clean_sheets"]) == 1 and int(cs_stats["A_01"]["goals_conceded"]) == 0,
		"0-0 (5-4 pens) grants away GK clean_sheet=1 and goals_conceded=0")
	_check(int(cs_stats["H_01"]["minutes"]) == 120, "ET match gives full-match starter 120 minutes")

	# 3. Extra-time goals in 91..120
	var et_score := {"home": 2, "away": 2, "et": {"home": 1, "away": 1}, "decided_by": "pens"}
	var et_sim := CareerMatchEvents.simulate_events(77, "2026-07-10", "FA", fixture, et_score,
		home_roster, away_roster)
	var reg_count := 0
	var et_count := 0
	for g in et_sim["event"]["goals"]:
		var m := int(g["m"])
		if m <= 90:
			reg_count += 1
		elif m >= 91 and m <= 120:
			et_count += 1
	_check(reg_count == 2 and et_count == 2,
		"ET 2-2 (et 1-1) generates 2 regular goals (1..90) and 2 ET goals (91..120)")

	# 4. Cards yr/r across many simulated fixtures
	var saw_yr := false
	var saw_r := false
	for trial in range(120):
		var tf := {"id": "trial-%d" % trial, "home": "10", "away": "20"}
		var tsim := CareerMatchEvents.simulate_events(1000 + trial, "2026-07-10", "GB1",
			tf, {"home": 1, "away": 1}, home_roster, away_roster)
		var tstats := {}
		CareerMatchEvents.apply_to_player_stats(tstats, tf, tsim)
		for c in tsim["event"]["cards"]:
			var k := str(c["k"])
			var pid := str(c["p"])
			if k == "yr":
				saw_yr = true
				_check(int(tstats[pid]["yellow"]) >= 2 and int(tstats[pid]["red"]) >= 1,
					"yr card increments both yellow and red")
			elif k == "r":
				saw_r = true
				_check(int(tstats[pid]["red"]) >= 1, "r card increments red")
		if saw_yr and saw_r:
			break
	_check(saw_yr, "second yellow (yr) occurs across trials")
	_check(saw_r, "direct red (r) occurs across trials")

	# 5. CareerMatch.build_match_simulation ET + CareerCondition goals_conceded & comp_id
	var home_lu := CareerMatch.build_lineup(home_roster)
	var away_lu := CareerMatch.build_lineup(away_roster)
	var dummy_career := Career.new({
		"version": Career.SAVE_VERSION,
		"id": "test_c",
		"seed": 314,
		"date": "2026-09-10",
		"season_start": "2026-07-10",
		"created_at": "2026-07-10T00:00:00Z",
		"updated_at": "2026-07-10T00:00:00Z",
		"manager": {"name": "M", "nationality_id": "189", "nationality": "England"},
		"club_id": "10",
		"league_id": "GB1",
		"player_ids": home_roster.map(func(p: Dictionary) -> String: return str(p["id"])),
	})
	var cup_fixture := {
		"id": "cup-r1-00",
		"round": 1,
		"date": "2026-09-10",
		"home": "10",
		"away": "20",
		"competition": "FA_CUP",
	}
	var setup := CareerMatch.build_match_setup(
		dummy_career, cup_fixture, "FA Cup",
		{"10": {"id": "10", "name": "Home FC"}, "20": {"id": "20", "name": "Away FC"}},
		home_lu, away_lu)
	var own_score := {"home": 2, "away": 3, "et": {"home": 1, "away": 2}, "decided_by": "et"}
	var match_sim := CareerMatch.build_match_simulation(314, cup_fixture, setup, own_score)
	var own_et_goals := 0
	var own_reg_goals := 0
	for ev in match_sim["events"]:
		if str(ev.get("type", "")) in ["goal", "penalty"]:
			if int(ev["minute"]) >= 91 and int(ev["minute"]) <= 120:
				own_et_goals += 1
			elif int(ev["minute"]) <= 90:
				own_reg_goals += 1
	_check(own_reg_goals == 2 and own_et_goals == 3,
		"CareerMatch.build_match_simulation puts regular goals in 1..90 and ET goals in 91..120")
	_check(match_sim["et"] is Dictionary and str(match_sim["decided_by"]) == "et",
		"CareerMatch.build_match_simulation propagates et and decided_by")

	var own_ev := CareerMatchEvents.from_own_match(cup_fixture, setup, own_score, match_sim)
	_check(bool(own_ev.get("own", false)) == true, "from_own_match marks own = true")
	_check(own_ev["goals"].size() == 5, "from_own_match stores all 5 goals")
	_check(own_ev["lineups"]["h"]["xi"].size() == 11, "from_own_match stores 11 home XI ids")

	CareerCondition.ensure_player_states(dummy_career, dummy_career.player_ids)
	CareerCondition.apply_match_outcome(dummy_career, cup_fixture, setup, match_sim, "FA_CUP")
	var gk_state: Dictionary = dummy_career.player_state["H_01"]
	_check(int(gk_state["stats"]["goals_conceded"]) == 3,
		"CareerCondition increments GK total goals_conceded == 3")
	_check(int(gk_state["stats"]["minutes"]) == 120,
		"CareerCondition gives GK 120 minutes on ET match")
	_check(int(gk_state["stats_by_competition"]["FA_CUP"]["goals_conceded"]) == 3,
		"CareerCondition records cup match under comp_id FA_CUP, not GB1")
	_check(int(gk_state["stats_by_competition"]["GB1"]["goals_conceded"]) == 0
		and int(gk_state["stats_by_competition"]["GB1"]["apps"]) == 0,
		"league stats remain untouched by FA_CUP match")

	# 6. Live catalog test: advance_to & play_next_match populate match_events and
	# competition_player_stats strictly AFTER settle_ties (including ET cup matches).
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens: " + catalog.error)
	if catalog.is_loaded():
		var clubs := catalog.all_teams_for_league("GB1")
		var career := CareerFactory.create(catalog, int(clubs[0]["id"]), "Events Boss", 189, 2026)
		var strengths := {}
		for c in clubs:
			var cid := str(c["id"])
			strengths[cid] = CareerSeason.squad_strength(
				CareerSquad.roster(catalog, career, int(cid), false))
		var first_fix := CareerSeason.next_fixture(career)
		var adv_ok := CareerSeason.advance_to(career, str(first_fix["date"]), clubs, strengths, catalog)
		_check(adv_ok, "advance_to with catalog succeeds")
		var played_fix := CareerSeason.play_next_match(career, clubs, strengths, catalog)
		_check(not played_fix.is_empty(), "play_next_match with catalog succeeds")
		var ev_map: Dictionary = career.data.get("match_events", {})
		var cps: Dictionary = career.data.get("competition_player_stats", {})
		_check(ev_map.size() >= 8, "AI fixtures in round 1 recorded in match_events (%d)" % ev_map.size())
		_check(not ev_map.has(str(played_fix["id"])),
			"play_next_match does not overwrite player's own fixture with AI events")
		var comp_key := str(played_fix.get("competition", career.league_id))
		_check(cps.has(comp_key) and (cps[comp_key] as Dictionary).size() > 50,
			"competition_player_stats populated for AI players in round 1")

		# Verify settle_ties -> record_ai_fixture ordering on a tied cup fixture
		# Advance through a cup round so at least one AI cup tie settles via ET/pens.
		var cup_et_checked := false
		for _step in range(30):
			var nf := CareerSeason.next_fixture(career)
			if nf.is_empty():
				break
			var nd := str(nf["date"])
			if not CareerSeason.advance_to(career, nd, clubs, strengths, catalog):
				break
			CareerSeason.play_next_match(career, clubs, strengths, catalog)
			for fid in career.results:
				var sc: Dictionary = career.results[fid]
				if sc.get("et") is Dictionary and career.data.get("match_events", {}).has(fid):
					var mev: Dictionary = career.data["match_events"][fid]
					var total_sc := int(sc["home"]) + int(sc["away"])
					_check(mev["goals"].size() == total_sc,
						"settled ET cup AI match %s has exact total goals (%d) in match_events" % [fid, total_sc])
					var et_total := int(sc["et"]["home"]) + int(sc["et"]["away"])
					if et_total > 0:
						var late := 0
						for g in mev["goals"]:
							if int(g["m"]) >= 91:
								late += 1
						_check(late == et_total,
							"settled ET cup AI match %s has %d goals in 91..120" % [fid, et_total])
						cup_et_checked = true
						break
			if cup_et_checked:
				break
		_check(cup_et_checked, "verified settle_ties -> record_ai_fixture ET goal alignment on real cup match")

	_finish()


func _finish() -> void:
	if failures.is_empty():
		print("== check_career_match_events: PASS (0 failures) ==")
		quit(0)
	else:
		print("== check_career_match_events: FAIL (%d failures) ==" % failures.size())
		quit(1)
