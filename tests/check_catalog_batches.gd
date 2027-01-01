extends SceneTree
# Parity and performance check for TeamCatalog/CareerSquad batch queries and
# stats models (ticket 02).
#
# Run: godot --headless --path . -s res://tests/check_catalog_batches.gd

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _finish() -> void:
	print("== check_catalog_batches: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens DB: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	# 1. batch_club_strengths() parity vs load_team_rating()["average"].
	var all_strengths := catalog.batch_club_strengths()
	_check(all_strengths.size() > 4000,
		"batch_club_strengths() covers club teams (count=%d)" % all_strengths.size())

	var es1_teams := catalog.all_teams_for_league("ES1")
	var gb1_teams := catalog.all_teams_for_league("GB1")
	var sample_ids: Array = []
	for t in es1_teams + gb1_teams:
		sample_ids.append(str((t as Dictionary).get("id", "")))
	# Include a few zero-player clubs from the database.
	var db := catalog.sql_query()
	var zero_clubs: Array = db.call("select",
		"SELECT t.id AS id FROM teams t LEFT JOIN players p ON p.team_id = t.id " \
		+ "WHERE t.league_id <> 'NAT' GROUP BY t.id HAVING COUNT(p.id) = 0 LIMIT 5", [])
	for z in zero_clubs:
		sample_ids.append(str((z as Dictionary).get("id", "")))

	var subset_strengths := catalog.batch_club_strengths(sample_ids)
	var max_diff := 0.0
	var zero_absent := true
	var strength_ok := true
	for raw_cid in sample_ids:
		var cid := str(raw_cid)
		var rating := catalog.load_team_rating(int(cid))
		if rating.is_empty():
			if all_strengths.has(cid) or subset_strengths.has(cid):
				zero_absent = false
		else:
			var expected := float(rating["average"])
			if not all_strengths.has(cid) or not subset_strengths.has(cid):
				strength_ok = false
			else:
				var d1 := absf(float(all_strengths[cid]) - expected)
				var d2 := absf(float(subset_strengths[cid]) - expected)
				max_diff = maxf(max_diff, maxf(d1, d2))
				if d1 >= 1e-6 or d2 >= 1e-6:
					strength_ok = false
					print("    strength mismatch cid=%s all=%.8f sub=%.8f rating=%.8f" % [
						cid, float(all_strengths[cid]), float(subset_strengths[cid]), expected,
					])
	_check(strength_ok, "batch_club_strengths matches load_team_rating (max_diff=%.8f)" % max_diff)
	_check(zero_absent, "clubs with 0 players are omitted from batch_club_strengths")

	# National teams (NAT) must not appear in batch_club_strengths().
	var nat_teams := catalog.all_teams_for_league("NAT")
	var nat_leaked := 0
	for nt in nat_teams:
		var ncid := str((nt as Dictionary).get("id", ""))
		if all_strengths.has(ncid):
			nat_leaked += 1
	_check(nat_leaked == 0, "national teams excluded from batch_club_strengths (leaked=%d)" % nat_leaked)

	# 2. career_player_briefs() parity including >500 chunking, gen_*, duplicates, invalid IDs.
	var pid_rows: Array = db.call("select", "SELECT id FROM players ORDER BY id LIMIT 620", [])
	var test_pids: Array = ["gen_999", -5, 0, "not_an_int", ""]
	var valid_pids: Array[String] = []
	for row in pid_rows:
		var pid_str := str((row as Dictionary).get("id", ""))
		valid_pids.append(pid_str)
		test_pids.append(pid_str)
	# Add duplicates to verify deduplication.
	test_pids.append(valid_pids[0])
	test_pids.append(int(valid_pids[1]))

	var briefs := catalog.career_player_briefs(test_pids)
	_check(briefs.size() == valid_pids.size(),
		"career_player_briefs returned exact count (%d == %d)" % [briefs.size(), valid_pids.size()])
	_check(not briefs.has("gen_999") and not briefs.has("0") and not briefs.has("-5"),
		"career_player_briefs ignores non-numeric and <=0 IDs")
	var brief_mismatch := 0
	for i in [0, 1, 10, 250, 499, 500, 619]:
		var pid_str := valid_pids[i]
		var single := catalog.career_player(int(pid_str), false)
		var brief: Dictionary = briefs.get(pid_str, {})
		if str(brief.get("id", "")) != str(single.get("id", "")) \
				or str(brief.get("name", "")) != str(single.get("name", "")) \
				or str(brief.get("role", "")) != str(single.get("role", "")):
			brief_mismatch += 1
	_check(brief_mismatch == 0, "career_player_briefs matches career_player (mismatches=%d)" % brief_mismatch)

	# 3. CareerSquad.rosters_batch() parity vs CareerSquad.roster() with deltas, youth, empty club.
	var career := CareerFactory.create(catalog, 131, "Batch Tester", 189, 42)
	_check(career != null, "created career for batch parity")
	if career == null:
		catalog.close()
		_finish()
		return

	# Inject a youth player and club_deltas (incoming + outgoing) + test empty club early exit.
	var gen_id := CareerPlayers.allocate_id(career)
	CareerPlayers.store_generated(career, {
		"id": gen_id,
		"name": "Lamine Testinho",
		"role": "CF",
		"birth_date": "2008-05-10",
		"overall": 74.0,
		"pot": 88.0,
		"market_value": 2500000,
		"generated": true,
	})
	var barca_squad := catalog.career_squad(131, false)
	var madrid_squad := catalog.career_squad(418, false)
	var barca_out_pid := str((barca_squad[0] as Dictionary).get("id", ""))
	var madrid_in_pid := str((madrid_squad[0] as Dictionary).get("id", ""))
	var empty_cid := str((zero_clubs[0] as Dictionary).get("id", "")) if not zero_clubs.is_empty() else "99999999"
	career.data["club_deltas"] = {
		"131": {"in": [madrid_in_pid, gen_id], "out": [barca_out_pid]},
		"418": {"in": [barca_out_pid], "out": [madrid_in_pid]},
		# Even if an empty club has a delta, CareerSquad.roster() exits early when base.is_empty().
		empty_cid: {"in": [gen_id], "out": []},
	}
	var batch_club_ids := ["131", "418", "13", "368", empty_cid]
	var batched_rosters := CareerSquad.rosters_batch(catalog, career, batch_club_ids, false)
	var roster_mismatch := 0
	for cid in batch_club_ids:
		var expected_r := CareerSquad.roster(catalog, career, int(cid), false)
		var actual_r: Array = batched_rosters.get(cid, [])
		if expected_r != actual_r:
			roster_mismatch += 1
	_check(roster_mismatch == 0,
		"CareerSquad.rosters_batch matches CareerSquad.roster exactly (mismatches=%d)" % roster_mismatch)
	_check((batched_rosters.get(empty_cid, ["x"]) as Array).is_empty(),
		"CareerSquad.rosters_batch preserves early exit when base squad is empty")

	# 4. Simulate 10 matchdays so PlayerStats & TeamStats have rich data, verify & benchmark.
	var clubs := catalog.all_teams_for_league(career.league_id)
	var league_cids: Array = []
	for c in clubs:
		league_cids.append(str((c as Dictionary).get("id", "")))
	var league_rosters := CareerSquad.rosters_batch(catalog, career, league_cids, false)
	var strengths := {}
	for cid in league_cids:
		strengths[cid] = CareerSeason.squad_strength(league_rosters.get(cid, []))
	for _i in 10:
		var nf := CareerSeason.next_fixture(career)
		if nf.is_empty():
			break
		CareerSeason.advance_to(career, str(nf["date"]), clubs, strengths, catalog)
		CareerSeason.play_next_match(career, clubs, strengths, catalog)
	# Also add a stat record for our generated player.
	var pstates: Dictionary = career.data.get("player_state", {})
	pstates[gen_id] = {
		"stats_by_competition": {
			career.league_id: {
				"apps": 4, "starts": 3, "minutes": 290, "goals": 3, "assists": 1,
				"yellow": 0, "red": 0, "clean_sheets": 0, "goals_conceded": 0,
			},
		},
	}
	career.data["player_state"] = pstates
	career.player_ids.append(gen_id)

	# Warm up once, then time warm builds.
	var ps_warm := CareerPlayerStatsModel.build(career, catalog, {
		"mode": "my_competitions", "competition_id": career.league_id, "category": "goals",
	})
	var ts_warm := CareerTeamStatsModel.build(career, catalog, career.league_id)

	var t0 := Time.get_ticks_usec()
	var ps_res := CareerPlayerStatsModel.build(career, catalog, {
		"mode": "my_competitions", "competition_id": career.league_id, "category": "goals",
	})
	var ps_ms := float(Time.get_ticks_usec() - t0) / 1000.0

	var t1 := Time.get_ticks_usec()
	var ts_res := CareerTeamStatsModel.build(career, catalog, career.league_id)
	var ts_ms := float(Time.get_ticks_usec() - t1) / 1000.0

	_check(ps_res == ps_warm and (ps_res.get("rows", []) as Array).size() > 50,
		"CareerPlayerStatsModel.build returned %d rows in %.2f ms" % [
			(ps_res.get("rows", []) as Array).size(), ps_ms,
		])
	_check(ps_ms <= 20.0,
		"CareerPlayerStatsModel.build warm <= 20 ms (actual=%.2f ms)" % ps_ms)

	var found_gen := false
	for row in ps_res.get("rows", []):
		if str((row as Dictionary).get("player_id", "")) == gen_id:
			found_gen = str((row as Dictionary).get("name", "")) == "Lamine Testinho" \
				and str((row as Dictionary).get("role", "")) == "CF"
	_check(found_gen, "CareerPlayerStatsModel resolves generated youth players correctly")

	_check(ts_res == ts_warm and (ts_res.get("rows", []) as Array).size() == 20,
		"CareerTeamStatsModel.build returned %d rows in %.2f ms" % [
			(ts_res.get("rows", []) as Array).size(), ts_ms,
		])
	_check(ts_ms <= 25.0,
		"CareerTeamStatsModel.build warm <= 25 ms (actual=%.2f ms)" % ts_ms)

	# Archive mode parity check.
	var archive_entry := {
		"leaders": {
			"goals": [
				{"player_id": valid_pids[0], "club_id": "131", "apps": 20, "minutes": 1700, "value": 15},
				{"player_id": valid_pids[1], "club_id": "418", "apps": 19, "minutes": 1600, "value": 12},
			],
		},
	}
	var arch_res := CareerPlayerStatsModel.build(career, catalog, {
		"mode": "archive", "archive_entry": archive_entry, "category": "goals",
	})
	var arch_rows: Array = arch_res.get("rows", [])
	_check(arch_rows.size() == 2
		and str((arch_rows[0] as Dictionary).get("role", "")) == str(briefs[valid_pids[0]]["role"]).to_upper(),
		"CareerPlayerStatsModel archive mode resolves player briefs via batch")

	catalog.close()
	_finish()
