extends SceneTree
# Headless check for Ticket 04: CareerMatchSettlement (commit_played & commit_forfeit),
# own_goal / yellow_red protocol & stats & report modal, real fatigue only for
# participants, Career._normalize_results forfeit persistence, CareerBrackets.tie_winner
# & settle_ties forfeit handling across all 3 resolvers, and pre-sacking matchday snapshot.
#
# Run:  godot --headless --path . -s res://tests/check_career_settlement.gd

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
	await _run()
	catalog.close()
	if failures.is_empty():
		print("CHECK PASS: career match settlement")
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


func _new_career(seed_val: int = 4242) -> Career:
	var club_id := ShellState.DEFAULT_HOME_TEAM_ID
	var career := CareerFactory.create(catalog, club_id, "Test Manager", 1, seed_val, "none", "static")
	career.data["autosave"] = false
	var next_fix := CareerSeason.next_fixture(career)
	if not next_fix.is_empty():
		career.data["date"] = str(next_fix.get("date", career.date))
	return career


func _build_ctx_pkg(career: Career) -> Dictionary:
	var ctx := CareerMatchContext.build(catalog, career, "local")
	var mp := MatchPackage.new()
	var pkg := mp.build_from_career(catalog, career, ctx, {})
	return {"ctx": ctx, "pkg": pkg}


func _run() -> void:
	await _test_commit_played_events_fatigue_and_stats()
	_test_commit_forfeit_scores_persistence_and_trust()
	_test_two_legged_forfeit_and_tie_winner_resolvers()
	_test_sacked_preserves_matchday_snapshot_and_inbox_stop()


func _test_commit_played_events_fatigue_and_stats() -> void:
	var career := _new_career(1001)
	var fixture := CareerSeason.next_fixture(career)
	var fid := str(fixture.get("id", ""))
	var match_date := str(fixture.get("date", ""))
	var built := _build_ctx_pkg(career)
	var ctx: Dictionary = built["ctx"]
	var pkg: Dictionary = built["pkg"]
	var own_side := str(ctx.get("own_side", "home"))
	var opp_side := "away" if own_side == "home" else "home"
	var own_idx := 0 if own_side == "home" else 1
	var opp_idx := 1 - own_idx
	var own_players: Array = pkg[own_side]["players"]
	var opp_players: Array = pkg[opp_side]["players"]

	var gk_id := int(own_players[0]["database_id"])
	var scorer_id := int(own_players[9]["database_id"])
	var assister_id := int(own_players[8]["database_id"])
	var carded_id := int(own_players[3]["database_id"])
	var sub_out_id := int(own_players[5]["database_id"])
	var sub_in_id := int(own_players[11]["database_id"])
	var unused_bench_id := int(own_players[12]["database_id"])
	var own_og_defender_id := int(own_players[2]["database_id"])
	var opp_og_defender_id := int(opp_players[2]["database_id"])

	# Set distinct starting fatigue on unused bench player so we verify it is NOT overwritten.
	CareerCondition.ensure_player_states(career, [str(unused_bench_id), str(scorer_id), str(sub_in_id)])
	career.data["player_state"][str(unused_bench_id)]["fatigue"] = 93
	career.data["player_state"][str(scorer_id)]["fatigue"] = 100

	var report := {
		"score0": 2 if own_idx == 0 else 1,
		"score1": 1 if own_idx == 0 else 2,
		"score90_0": 2 if own_idx == 0 else 1,
		"score90_1": 1 if own_idx == 0 else 2,
		"had_extra_time": false,
		"et_score0": 0,
		"et_score1": 0,
		"had_shootout": false,
		"shootout_score0": 0,
		"shootout_score1": 0,
		"match_phase": 2,
		"ended_minute": 90,
		"starters0": [],
		"starters1": [],
		"goals": [
			# Regular goal with assist by own club
			{"team": own_idx, "scorer_id": scorer_id, "assist_id": assister_id,
				"minute": 23, "penalty": false, "own_goal": false, "extra_time": false},
			# Own goal by opponent defender benefiting own club
			{"team": own_idx, "scorer_id": opp_og_defender_id, "assist_id": -1,
				"minute": 55, "penalty": false, "own_goal": true, "extra_time": false},
			# Own goal by own defender benefiting opponent (must count as GK goals_conceded!)
			{"team": opp_idx, "scorer_id": own_og_defender_id, "assist_id": -1,
				"minute": 70, "penalty": false, "own_goal": true, "extra_time": false},
		],
		"cards": [
			{"team": own_idx, "player_id": carded_id, "minute": 30, "kind": "yellow"},
			{"team": own_idx, "player_id": carded_id, "minute": 64, "kind": "yellow_red"},
		],
		"subs": [
			{"team": own_idx, "out_id": sub_out_id, "in_id": sub_in_id, "minute": 60},
		],
		"fatigue": {
			scorer_id: 74,
			sub_in_id: 88,
			unused_bench_id: 12, # MUST be ignored because unused_bench_id never entered pitch!
		},
	}

	var res := CareerMatchSettlement.commit_played(career, catalog, null, ctx, pkg, report)
	_check(bool(res.get("ok", false)), "commit_played returns ok=true")
	_check(career.results.has(fid), "fixture score written to career.results via play_next_match")
	var saved_score: Dictionary = career.results[fid]
	_check(int(saved_score["home"]) == report["score0"] and int(saved_score["away"]) == report["score1"],
		"real 3D score stored (not Poisson-overwritten)")
	_check(career.date == CareerSeason.add_days(match_date, 1),
		"career date advanced by +1 day after match")

	# Check AI matches of the same round were simulated too.
	var round_no := int(fixture.get("round", 0))
	var played_in_round := 0
	for m in career.schedule:
		if int(m.get("round", 0)) == round_no and career.results.has(str(m.get("id", ""))):
			played_in_round += 1
	_check(played_in_round >= 2, "other AI fixtures in the round were simulated (%d)" % played_in_round)

	# Check match_events protocol: yellow_red produces single "yr", own_goal has og=true.
	var ev_rec: Dictionary = career.data.get("match_events", {}).get(fid, {})
	var ev_cards: Array = ev_rec.get("cards", [])
	_check(ev_cards.size() == 2 and str(ev_cards[0]["k"]) == "y" and str(ev_cards[1]["k"]) == "yr",
		"yellow_red stored as single 'yr' card without duplicate 'r'")
	var ev_goals: Array = ev_rec.get("goals", [])
	_check(ev_goals.size() == 3 and bool(ev_goals[1].get("og", false)) and bool(ev_goals[2].get("og", false)),
		"own_goal records stored with og=true")

	# Check player stats & condition:
	var pstates: Dictionary = career.data.get("player_state", {})
	var scorer_st: Dictionary = pstates[str(scorer_id)]
	var assister_st: Dictionary = pstates[str(assister_id)]
	var carded_st: Dictionary = pstates[str(carded_id)]
	var gk_st: Dictionary = pstates[str(gk_id)]
	var sub_out_st: Dictionary = pstates[str(sub_out_id)]
	var sub_in_st: Dictionary = pstates[str(sub_in_id)]
	var unused_st: Dictionary = pstates[str(unused_bench_id)]
	var og_def_st: Dictionary = pstates[str(own_og_defender_id)]

	_check(int(scorer_st["stats"]["goals"]) == 1, "scorer credited 1 goal")
	_check(int(assister_st["stats"]["assists"]) == 1, "assister credited 1 assist")
	_check(int(og_def_st["stats"]["goals"]) == 0, "own goal offender NOT credited a goal")
	_check(int(gk_st["stats"]["goals_conceded"]) == 1,
		"GK credited goals_conceded=1 for own_goal against his team")
	_check(int(carded_st["stats"]["yellow"]) == 2 and int(carded_st["stats"]["red"]) == 1,
		"yellow_red credits +1 yellow (total 2) and +1 red")
	_check(int(carded_st["stats"]["minutes"]) == 64,
		"yellow_red caps minutes at dismissal minute (64)")
	_check(carded_st.get("suspension") is Dictionary and int(carded_st["suspension"]["matches"]) == 1,
		"yellow_red gives single 1-match suspension")
	_check(int(sub_out_st["stats"]["minutes"]) == 60 and int(sub_in_st["stats"]["minutes"]) == 30,
		"substitution splits minutes 60/30")
	_check(int(scorer_st["fatigue"]) == 74 and int(sub_in_st["fatigue"]) == 88,
		"real fatigue applied to players who participated (74 and 88)")
	_check(int(unused_st["fatigue"]) == 93,
		"unused bench player fatigue UNTOUCHED (stays 93, not 12)")
	_check(scorer_st.get("injury") == null and carded_st.get("injury") == null,
		"no random injuries generated in 3D match")

	# Check CareerTeamStatsModel skips og=true in scorer_goals.
	var ts := CareerTeamStatsModel.build(career, catalog, career.league_id)
	var own_top_ok := true
	for row in ts.get("rows", []):
		if str(row.get("club_id", "")) == career.club_id:
			var top = row.get("top_scorer", {})
			if top is Dictionary and str(top.get("player_id", "")) == str(opp_og_defender_id):
				own_top_ok = false
	_check(own_top_ok, "CareerTeamStatsModel skips og=true when tallying scorer_goals")

	# Check CareerMatchReportModal renders " (OG)" for own goals.
	var modal := CareerMatchReportModal.new()
	get_root().add_child(modal)
	await process_frame
	modal.open(career, catalog, fixture, saved_score, ev_rec)
	var found_og_text := _find_label_containing(modal, "(OG)")
	_check(found_og_text, "CareerMatchReportModal displays '(OG)' for own goals")
	modal.close()
	modal.queue_free()


func _test_commit_forfeit_scores_persistence_and_trust() -> void:
	# Case A: normal forfeit (0:0 -> 0:3), cards/minutes/fatigue kept, no 3 GK goals_conceded, -5 trust.
	var career := _new_career(2002)
	var fixture := CareerSeason.next_fixture(career)
	var fid := str(fixture.get("id", ""))
	var built := _build_ctx_pkg(career)
	var ctx: Dictionary = built["ctx"]
	var pkg: Dictionary = built["pkg"]
	var own_side := str(ctx.get("own_side", "home"))
	var own_idx := 0 if own_side == "home" else 1
	var own_players: Array = pkg[own_side]["players"]
	var gk_id := int(own_players[0]["database_id"])
	var card_pid := int(own_players[4]["database_id"])
	var low_fat_pid := int(own_players[6]["database_id"])
	var fresh_pid := int(own_players[7]["database_id"])

	CareerCondition.ensure_player_states(career, [str(gk_id), str(card_pid), str(low_fat_pid), str(fresh_pid)])
	career.data["player_state"][str(low_fat_pid)]["fatigue"] = 10 # < FATIGUE_PER_SUB (15) -> must clamp to 0
	career.data["player_state"][str(fresh_pid)]["fatigue"] = 100  # 1st-min quit -> max 85 (100 - 15)

	# Baseline trust before match
	var board_before := CareerBoard.ensure_initialized(career, catalog)
	var trust_before := int(board_before["trust"])

	var report := {
		"score0": 1, "score1": 0, # leading 1-0 when quitting at 35'
		"had_extra_time": false, "had_shootout": false,
		"match_phase": 1, "ended_minute": 35,
		"goals": [
			{"team": own_idx, "scorer_id": fresh_pid, "assist_id": -1,
				"minute": 12, "penalty": false, "own_goal": false, "extra_time": false},
		],
		"cards": [
			{"team": own_idx, "player_id": card_pid, "minute": 20, "kind": "red"},
		],
		"subs": [],
		"fatigue": {
			low_fat_pid: 8,
			fresh_pid: 98,
			gk_id: 95,
		},
	}

	var res := CareerMatchSettlement.commit_forfeit(career, catalog, null, ctx, pkg, report)
	_check(bool(res.get("ok", false)), "commit_forfeit returns ok=true")
	var sc: Dictionary = career.results[fid]
	var expected_h := 0 if own_idx == 0 else 3
	var expected_a := 3 if own_idx == 0 else 0
	_check(int(sc["home"]) == expected_h and int(sc["away"]) == expected_a,
		"forfeit awards 0-3 against manager club (got %d-%d)" % [int(sc["home"]), int(sc["away"])])
	_check(bool(sc.get("forfeit", false)) and str(sc.get("forfeit_loser", "")) == career.club_id,
		"forfeit flags set on result")

	# Round-trip save/load preserves forfeit & forfeit_loser without bumping SAVE_VERSION.
	var saved_dict := career.to_save()
	var reloaded := Career.from_save(saved_dict)
	var reloaded_sc: Dictionary = reloaded.results.get(fid, {})
	_check(bool(reloaded_sc.get("forfeit", false))
		and str(reloaded_sc.get("forfeit_loser", "")) == career.club_id,
		"Career.to_save() -> from_save() preserves forfeit & forfeit_loser")

	# Goals discarded, red card kept, actual minutes (35 / 20 for sent-off), no 3 technical GK goals_conceded.
	var ev_rec: Dictionary = career.data["match_events"][fid]
	_check((ev_rec.get("goals", []) as Array).is_empty(), "forfeit discards goals/assists from match_events")
	_check((ev_rec.get("cards", []) as Array).size() == 1, "forfeit preserves red card in match_events")
	var pstates: Dictionary = career.data["player_state"]
	_check(int(pstates[str(fresh_pid)]["stats"]["goals"]) == 0, "forfeit does not credit discarded goals")
	_check(int(pstates[str(card_pid)]["stats"]["red"]) == 1
		and int(pstates[str(card_pid)]["stats"]["minutes"]) == 20,
		"forfeit preserves red card & cuts minutes to 20")
	_check(int(pstates[str(fresh_pid)]["stats"]["minutes"]) == 35,
		"forfeit records actual minutes up to ended_minute (35)")
	_check(int(pstates[str(gk_id)]["stats"]["goals_conceded"]) == 0
		and int(pstates[str(gk_id)]["stats"]["clean_sheets"]) == 0,
		"forfeit neither penalizes GK with 3 technical goals nor grants clean_sheet")
	_check(int(pstates[str(low_fat_pid)]["fatigue"]) == 0,
		"forfeit clamps low fatigue safely to 0 (no negative)")
	_check(int(pstates[str(fresh_pid)]["fatigue"]) == 85,
		"forfeit applies min(real=98, current-15=85) == 85")
	var trust_after := int(career.data["board"]["trust"])
	_check(trust_after <= trust_before - 7,
		"forfeit applies extra -5 trust delta on top of loss penalty (%d -> %d)" % [trust_before, trust_after])

	# Case B: already losing by 4+ (0:4) -> keeps actual score 0:4!
	var career_b := _new_career(2003)
	var fix_b := CareerSeason.next_fixture(career_b)
	var fid_b := str(fix_b.get("id", ""))
	var built_b := _build_ctx_pkg(career_b)
	var ctx_b: Dictionary = built_b["ctx"]
	var pkg_b: Dictionary = built_b["pkg"]
	var own_idx_b := 0 if str(ctx_b.get("own_side", "home")) == "home" else 1
	var rep_b := {
		"score0": 0 if own_idx_b == 0 else 4,
		"score1": 4 if own_idx_b == 0 else 0,
		"had_extra_time": false, "had_shootout": false,
		"match_phase": 2, "ended_minute": 70,
		"goals": [], "cards": [], "subs": [], "fatigue": {},
	}
	CareerMatchSettlement.commit_forfeit(career_b, catalog, null, ctx_b, pkg_b, rep_b)
	var sc_b: Dictionary = career_b.results[fid_b]
	_check(int(sc_b["home"]) == rep_b["score0"] and int(sc_b["away"]) == rep_b["score1"],
		"forfeit when already trailing by 4+ keeps actual 0-4 score")


func _test_two_legged_forfeit_and_tie_winner_resolvers() -> void:
	var entrants := ["A", "B"]
	var fixtures := [
		{"id": "t:0", "home": "A", "away": "B", "tie": "t", "leg": 0},
		{"id": "t:1", "home": "B", "away": "A", "tie": "t", "leg": 1},
	]
	# 1) Leg 1: A wins 4-0, Leg 2: A forfeits 0-3 (B home 3-0 A) -> agg A 4-3 B -> A advances!
	var res1 := {
		"t:0": {"home": 4, "away": 0},
		"t:1": {"home": 3, "away": 0, "forfeit": true, "forfeit_loser": "A"},
	}
	CareerBrackets.settle_ties(entrants, fixtures, res1, 1, {"method": "extra_time_pens", "away_goals": false})
	var rows1 := CareerBrackets.tie_results(entrants, fixtures, res1)
	_check(CareerBrackets.tie_winner(rows1[0]) == "A"
		and CareerTournamentModel._tie_winner(rows1[0]) == "A"
		and CareerContinental._winner_of(rows1[0], res1) == "A",
		"2-leg 4-0 + 0-3 forfeit (agg 4-3): A advances across all 3 resolvers")

	# 2) Leg 1: A wins 3-0, Leg 2: A forfeits 0-3 -> agg 3-3 -> decided_by=forfeit, NO ET/pens, B advances!
	var res2 := {
		"t:0": {"home": 3, "away": 0},
		"t:1": {"home": 3, "away": 0, "forfeit": true, "forfeit_loser": "A"},
	}
	CareerBrackets.settle_ties(entrants, fixtures, res2, 2, {"method": "extra_time_pens", "away_goals": false})
	_check(str(res2["t:1"].get("decided_by", "")) == "forfeit"
		and not res2["t:1"].has("et") and not res2["t:1"].has("pens"),
		"2-leg 3-0 + 0-3 forfeit (agg 3-3): decided_by='forfeit' without phantom ET/pens")
	var rows2 := CareerBrackets.tie_results(entrants, fixtures, res2)
	_check(CareerBrackets.tie_winner(rows2[0]) == "B"
		and CareerTournamentModel._tie_winner(rows2[0]) == "B"
		and CareerContinental._winner_of(rows2[0], res2) == "B",
		"2-leg 3-0 + 0-3 forfeit: B advances across all 3 resolvers")

	# 3) Leg 1: B home 1-4 A (A has 4 away goals!), Leg 2: A home forfeits 0-3 B -> agg 4-4 with away_goals=true!
	#    Forfeit check MUST run BEFORE away_goals so B advances, NOT A!
	var fixtures3 := [
		{"id": "t:0", "home": "B", "away": "A", "tie": "t", "leg": 0},
		{"id": "t:1", "home": "A", "away": "B", "tie": "t", "leg": 1},
	]
	var res3 := {
		"t:0": {"home": 1, "away": 4},
		"t:1": {"home": 0, "away": 3, "forfeit": true, "forfeit_loser": "A"},
	}
	CareerBrackets.settle_ties(entrants, fixtures3, res3, 3, {"method": "extra_time_pens", "away_goals": true})
	_check(str(res3["t:1"].get("decided_by", "")) == "forfeit",
		"2-leg 4-1 away + 0-3 forfeit with away_goals=true: decided_by='forfeit' (not away_goals)")
	var rows3 := CareerBrackets.tie_results(entrants, fixtures3, res3)
	_check(CareerBrackets.tie_winner(rows3[0]) == "B"
		and CareerTournamentModel._tie_winner(rows3[0]) == "B"
		and CareerContinental._winner_of(rows3[0], res3) == "B",
		"2-leg 4-4 with away_goals=true + forfeit: B advances across all 3 resolvers")

	# 4) Forfeit in ET / penalties (decided_by="forfeit" already set even if Leg 1 was 4-0!) -> B advances!
	var res4 := {
		"t:0": {"home": 4, "away": 0},
		"t:1": {"home": 3, "away": 0, "forfeit": true, "forfeit_loser": "A", "decided_by": "forfeit"},
	}
	var rows4 := CareerBrackets.tie_results(entrants, fixtures, res4)
	_check(CareerBrackets.tie_winner(rows4[0]) == "B"
		and CareerTournamentModel._tie_winner(rows4[0]) == "B"
		and CareerContinental._winner_of(rows4[0], res4) == "B",
		"forfeit in ET/pens (decided_by='forfeit' pre-set): opponent B advances even if aggregate favored A")


func _test_sacked_preserves_matchday_snapshot_and_inbox_stop() -> void:
	var career := _new_career(3003)
	# Simulate enough league matches so _should_sack_midseason threshold is met.
	var clubs := catalog.all_teams_for_league(career.league_id)
	var total_league := 0
	for f in career.schedule:
		if str(f.get("competition", career.league_id)) == career.league_id \
				and (str(f.get("home", "")) == career.club_id or str(f.get("away", "")) == career.club_id):
			total_league += 1
	var min_matches := maxi(10, int(ceil(float(total_league) * 0.30)))
	if not (career.data.get("results") is Dictionary):
		career.data["results"] = {}
	# Mark first min_matches rounds played for own club so league_played >= min_matches.
	var played_own := 0
	for f in career.schedule:
		if played_own >= min_matches:
			break
		var fid := str(f.get("id", ""))
		if str(f.get("competition", career.league_id)) == career.league_id:
			career.data["results"][fid] = {"home": 0, "away": 1}
			if str(f.get("home", "")) == career.club_id or str(f.get("away", "")) == career.club_id:
				played_own += 1
	var next_fix := CareerSeason.next_fixture(career)
	career.data["date"] = str(next_fix.get("date", career.date))
	# Force trust low enough that a loss triggers mid-season sacking.
	var board := CareerBoard.ensure_initialized(career, catalog)
	board["trust"] = 10
	board["warnings"] = 3

	var built := _build_ctx_pkg(career)
	var ctx: Dictionary = built["ctx"]
	var pkg: Dictionary = built["pkg"]
	var own_idx := 0 if str(ctx.get("own_side", "home")) == "home" else 1
	var report := {
		"score0": 0 if own_idx == 0 else 2,
		"score1": 2 if own_idx == 0 else 0,
		"had_extra_time": false, "had_shootout": false,
		"match_phase": 2, "ended_minute": 90,
		"goals": [], "cards": [], "subs": [], "fatigue": {},
	}

	var res := CareerMatchSettlement.commit_played(career, catalog, null, ctx, pkg, report)
	_check(bool(res.get("sacked", false)), "low trust + loss triggers sacking")
	_check(CareerJobs.is_unemployed(career), "career entered unemployed state after sacking")
	var md: Dictionary = res.get("matchday", {})
	_check(not md.is_empty() and not (md.get("results", []) as Array).is_empty(),
		"post_match_result['matchday'] precomputed BEFORE enter_unemployed() clears schedule/results")
	var stop_id := str(res.get("inbox_stop_id", ""))
	_check(not stop_id.is_empty(), "post_match_result['inbox_stop_id'] captures board.sacked message ID")
	# Verify stop_id actually points to a board.sacked message in career inbox.
	var found_sacked := false
	for m in career.data.get("inbox", {}).get("messages", []):
		if m is Dictionary and str(m.get("id", "")) == stop_id \
				and str(m.get("category", "")) == "board.sacked":
			found_sacked = true
			break
	_check(found_sacked, "inbox_stop_id resolves to the board.sacked inbox email")


func _find_label_containing(node: Node, needle: String) -> bool:
	if node is Label and (node as Label).text.find(needle) >= 0:
		return true
	for child in node.get_children():
		if _find_label_containing(child, needle):
			return true
	return false
