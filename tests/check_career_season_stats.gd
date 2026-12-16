extends SceneTree
# Headless check for Ticket 04: CareerTeamStatsModel & CareerPlayerStatsModel.
# Verifies purity (no career.data mutations), STREAK priority rules, AVG OVR ==
# squad_strength, GA/90 & G/90 formatting on 0 minutes, transferred player
# merging without double count + current_club_id, GK-only clean_sheets, and
# CENTRE top_scorers(6).

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _run() -> void:
	# 1. STREAK priority table (§8)
	_check(CareerTeamStatsModel.compute_streak([]) == "—", "empty streak == —")
	_check(CareerTeamStatsModel.compute_streak(["L", "W", "W", "W"]) == "W3", "3 wins -> W3")
	_check(CareerTeamStatsModel.compute_streak(["W", "L", "L"]) == "L2", "2 losses -> L2")
	_check(CareerTeamStatsModel.compute_streak(["W", "D", "D"]) == "D2", "2 draws -> D2")
	_check(CareerTeamStatsModel.compute_streak(["L", "W", "D", "W", "D"]) == "U4",
		"W-D-W-D (4 unbeaten, <2 same) -> U4")
	_check(CareerTeamStatsModel.compute_streak(["L", "D", "W"]) == "W1",
		"2 unbeaten ending in W -> W1")
	_check(CareerTeamStatsModel.compute_streak(["W", "L"]) == "L1", "single L -> L1")
	_check(CareerTeamStatsModel.compute_streak(["L", "D"]) == "D1", "single D -> D1")

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var clubs := catalog.all_teams_for_league("GB1")
	var our_club_id := int(clubs[0]["id"])
	var ai_club_id := int(clubs[1]["id"])
	var career := CareerFactory.create(catalog, our_club_id, "Stats Boss", 189, 4040)
	var strengths := {}
	for c in clubs:
		var cid := str(c["id"])
		strengths[cid] = CareerSeason.squad_strength(
			CareerSquad.roster(catalog, career, int(cid), false))

	# Play 4 rounds so we have rich results, match_events, and player stats.
	for _r in range(4):
		var nf := CareerSeason.next_fixture(career)
		if nf.is_empty():
			break
		CareerSeason.advance_to(career, str(nf["date"]), clubs, strengths, catalog)
		var played := CareerSeason.play_next_match(career, clubs, strengths, catalog)
		var fid := str(played.get("id", ""))
		var comp_id := str(played.get("competition", career.league_id))
		var sc: Dictionary = career.results.get(fid, {})
		var home_id := str(played.get("home", ""))
		var away_id := str(played.get("away", ""))
		var h_lu := CareerMatch.build_lineup(CareerSquad.roster(catalog, career, int(home_id), false))
		var a_lu := CareerMatch.build_lineup(CareerSquad.roster(catalog, career, int(away_id), false))
		var setup := CareerMatch.build_match_setup(career, played, "GB1",
			{home_id: catalog.career_club(int(home_id)), away_id: catalog.career_club(int(away_id))},
			h_lu, a_lu)
		var msim := CareerMatch.build_match_simulation(career.seed, played, setup, sc)
		career.data["match_events"][fid] = CareerMatchEvents.from_own_match(played, setup, sc, msim)
		CareerCondition.ensure_player_states(career, career.player_ids)
		CareerCondition.apply_match_outcome(career, played, setup, msim, comp_id)

	# Simulate a mid-season transferred player who has stats in BOTH our player_state
	# AND AI competition_player_stats for GB1 (disjoint matches), currently at our club!
	var transferred_pid := str(career.player_ids[2])
	var own_st := CareerCondition.competition_stats(
		career.data["player_state"][transferred_pid], "GB1")
	own_st["apps"] = 2
	own_st["starts"] = 2
	own_st["minutes"] = 180
	own_st["goals"] = 3
	own_st["assists"] = 1
	career.data["competition_player_stats"]["GB1"][transferred_pid] = {
		"club_id": str(ai_club_id),
		"apps": 3, "starts": 3, "minutes": 270, "goals": 4, "assists": 2,
		"yellow": 1, "red": 0, "clean_sheets": 0, "goals_conceded": 0,
	}

	# Also add a zero-minute edge-case player to verify "—" for G/90 and GA/90
	var zero_min_gk := ""
	for pid in career.player_ids:
		var pinfo := catalog.career_player(int(pid))
		if str(pinfo.get("role", "")) == "GK":
			zero_min_gk = str(pid)
			break
	if not zero_min_gk.is_empty():
		var gk_blk := CareerCondition.competition_stats(
			career.data["player_state"][zero_min_gk], "TEST_ZERO")
		gk_blk["apps"] = 1
		gk_blk["minutes"] = 0
		gk_blk["goals"] = 0
		gk_blk["clean_sheets"] = 0
		gk_blk["goals_conceded"] = 0

	# Snapshot career.to_save() BEFORE calling read models to prove ZERO mutations!
	var before_save := career.to_save()

	# 2. CareerTeamStatsModel on active league GB1
	var team_model := CareerTeamStatsModel.build(career, catalog, "GB1")
	var rows: Array = team_model.get("rows", [])
	_check(rows.size() == 20, "TeamStatsModel returns all 20 GB1 clubs")
	var our_row := {}
	for r in rows:
		if bool(r["own"]):
			our_row = r
			break
	_check(not our_row.is_empty(), "TeamStatsModel marks own club row")
	var expected_ovr := CareerSeason.squad_strength(
		CareerSquad.roster(catalog, career, our_club_id, false))
	_check(absf(float(our_row["avg_ovr"]) - expected_ovr) < 0.001,
		"AVG OVR matches CareerSeason.squad_strength exactly")
	_check((our_row["form"] as Array).size() >= 1, "own club has form entries")
	var summary: Dictionary = team_model["summaries"].get(str(our_club_id), {})
	_check(not summary.is_empty() and (summary["last_five"] as Array).size() >= 1,
		"club summary carries last_five matches")

	var sorted_gf := CareerTeamStatsModel.sort_rows(rows, "goals_for", true)
	_check(int(sorted_gf[0]["goals_for"]) >= int(sorted_gf[-1]["goals_for"]),
		"sort_rows sorts goals_for descending")

	# 3. CareerPlayerStatsModel: merged transferred player without double count
	var goals_model := CareerPlayerStatsModel.build(career, catalog, {
		"mode": "my_competitions",
		"competition_id": "GB1",
		"category": "goals",
	})
	var found_transferred := {}
	for r in goals_model["rows"]:
		if str(r["player_id"]) == transferred_pid:
			found_transferred = r
			break
	_check(not found_transferred.is_empty(), "transferred player appears in merged leaderboard")
	_check(int(found_transferred["apps"]) == 5 and int(found_transferred["goals"]) == 7
		and int(found_transferred["assists"]) == 3 and int(found_transferred["minutes"]) == 450,
		"transferred player sums own + AI stats without double count (apps=5, goals=7, assists=3)")
	_check(str(found_transferred["club_id"]) == str(our_club_id),
		"transferred player displays current club_id via CareerWorldMarket.current_club_id")

	# 4. Clean sheets tab: GK-only, real GA and GA/90
	var cs_model := CareerPlayerStatsModel.build(career, catalog, {
		"mode": "my_competitions",
		"competition_id": "GB1",
		"category": "clean_sheets",
	})
	var cs_rows: Array = cs_model["rows"]
	_check(cs_rows.size() >= 10, "clean_sheets tab lists GKs (%d)" % cs_rows.size())
	var all_gk := true
	for r in cs_rows:
		if str(r["role"]) != "GK":
			all_gk = false
			break
	_check(all_gk, "clean_sheets filters strictly to role == GK")

	# Zero-minute edge case: "—" for G/90 and GA/90
	var zm_model := CareerPlayerStatsModel.build(career, catalog, {
		"mode": "my_competitions",
		"competition_id": "TEST_ZERO",
		"category": "clean_sheets",
	})
	_check(zm_model["rows"].size() == 1
		and str(zm_model["rows"][0]["ga_per_90_text"]) == "—"
		and str(zm_model["rows"][0]["goals_per_90_text"]) == "—",
		"minutes == 0 formats G/90 and GA/90 as —")

	# 5. All 5 categories & filters
	for cat in ["goals", "assists", "clean_sheets", "discipline", "appearances"]:
		var m := CareerPlayerStatsModel.build(career, catalog, {
			"mode": "my_competitions",
			"competition_id": "GB1",
			"category": cat,
		})
		_check((m["rows"] as Array).size() > 0, "category %s returns rows" % cat)

	# 6. CENTRE top_scorers(6)
	var top6 := CareerPlayerStatsModel.top_scorers(career, catalog, "GB1", 6)
	_check(top6.size() >= 1 and top6.size() <= 6, "top_scorers returns <= 6 leaders (%d)" % top6.size())
	var sorted_ok := true
	for i in range(top6.size() - 1):
		if int(top6[i]["goals"]) < int(top6[i + 1]["goals"]):
			sorted_ok = false
			break
	_check(sorted_ok, "top_scorers is sorted descending by goals")
	_check(str(top6[0]["player_id"]) == transferred_pid,
		"top scorer (7 goals) is ranked #1")

	# 7. Purity check: career.data MUST NOT have been mutated!
	var after_save := career.to_save()
	_check(after_save == before_save,
		"CareerTeamStatsModel & CareerPlayerStatsModel do NOT mutate career.data")

	_finish()


func _finish() -> void:
	if failures.is_empty():
		print("== check_career_season_stats: PASS (0 failures) ==")
		quit(0)
	else:
		print("== check_career_season_stats: FAIL (%d failures) ==" % failures.size())
		quit(1)
