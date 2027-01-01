extends SceneTree
# Headless check for Ticket 03: CareerWorldLeagues lazy/incremental simulation,
# window-aware season_end_for (BRA1 2026-12-30 -> 2027-12-29), atomic 3+ tier
# pyramid rollover (GB3 -> GB2), eager & lazy catch-up across multi-tier
# countries with differing boundaries (Argentina), CareerJobs.switch_club
# world-league transfer, and compact archiving in world_leagues_archive.

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _check_country_invariants(career: Career, catalog: TeamCatalog,
		country_name: String, expected_sizes: Dictionary, label: String) -> void:
	var seen := {}
	var dupes := 0
	var size_ok := true
	for lid in expected_sizes:
		var roster := CareerWorldLeagues.league_roster(career, catalog, str(lid))
		if roster.size() != int(expected_sizes[lid]):
			size_ok = false
			print("    size mismatch for %s: got %d expected %d" % [
				lid, roster.size(), int(expected_sizes[lid])])
		for cid in roster:
			if seen.has(cid):
				dupes += 1
			seen[cid] = lid
	_check(size_ok, "%s: every league in %s kept its exact size" % [label, country_name])
	_check(dupes == 0, "%s: zero duplicate clubs across %s pyramid" % [label, country_name])


func _run() -> void:
	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	# 1. Window-aware season_end_for & LeagueRegulations.season_end fix
	_check(CareerWorldLeagues.season_year_of("GB1", "2026-07-10") == 2026,
		"season_year_of GB1 2026-07-10 == 2026")
	_check(CareerWorldLeagues.season_year_of("BRA1", "2026-12-30") == 2027,
		"season_year_of BRA1 2026-12-30 == 2027")
	_check(CareerWorldLeagues.season_end_for("BRA1", "2026-12-30") == "2027-12-29",
		"season_end_for BRA1 2026-12-30 == 2027-12-29")
	_check(LeagueRegulations.season_end("BRA1", "2026-12-30") == "2027-12-29",
		"LeagueRegulations.season_end BRA1 2026-12-30 == 2027-12-29")

	# 2. Opening ES1, IT1, BRA1, ARGC mid-season GB1 (2026-10-15)
	var gb1_clubs := catalog.all_teams_for_league("GB1")
	var career := CareerFactory.create(catalog, int(gb1_clubs[0]["id"]), "World Boss", 189, 202603)
	_check(career != null, "GB1 career created")
	career.data["date"] = "2026-10-15"

	for lid in ["ES1", "IT1", "BRA1", "ARGC"]:
		var st := CareerWorldLeagues.ensure_up_to(career, catalog, lid, "2026-10-15", true)
		var res: Dictionary = st.get("results", {})
		var ev: Dictionary = st.get("match_events", {})
		var ps: Dictionary = st.get("player_stats", {})
		_check(res.size() > 0, "%s has played results as of 2026-10-15 (%d)" % [lid, res.size()])
		_check(ev.size() == res.size(), "%s generated match_events for every played match" % lid)
		_check(ps.size() > 50, "%s populated player_stats (%d players)" % [lid, ps.size()])

	# Snapshot ES1 results as of 2026-10-15, apply an AI transfer delta, and advance to 2026-12-01
	var es1_sk := CareerJobs.season_start_covering("ES1", "2026-10-15")
	var es1_oct: Dictionary = (career.data["world_leagues"][es1_sk]["ES1"]["results"] as Dictionary).duplicate(true)
	var es1_ids: Array = career.data["world_leagues"][es1_sk]["ES1"]["league_club_ids"]
	# Inject a club_deltas entry to ensure incremental sim reads updated CareerSquad rosters without error.
	career.club_deltas[str(es1_ids[0])] = {"in": [], "out": []}
	var es1_dec := CareerWorldLeagues.ensure_up_to(career, catalog, "ES1", "2026-12-01", true)
	var es1_dec_res: Dictionary = es1_dec["results"]
	_check(es1_dec_res.size() > es1_oct.size(),
		"ES1 incrementally simulated new matches (%d -> %d)" % [es1_oct.size(), es1_dec_res.size()])
	var immutable_ok := true
	for fid in es1_oct:
		if es1_dec_res.get(fid) != es1_oct[fid]:
			immutable_ok = false
			break
	_check(immutable_ok, "ES1 results <= simulated_through were never overwritten")
	_check(str(es1_dec["simulated_through"]) == "2026-12-01", "simulated_through updated to 2026-12-01")

	# 3. July 2027 expiry: ES1 2026 archived, ongoing BRA1 2027 NOT closed
	var bra_2027 := CareerWorldLeagues.ensure_up_to(career, catalog, "BRA1", "2027-05-10", true)
	var bra_2027_sk := CareerJobs.season_start_covering("BRA1", "2027-05-10")
	_check(bra_2027_sk == "2026-12-30", "BRA1 2027 uses season_key 2026-12-30")
	_check((bra_2027["results"] as Dictionary).size() > 0, "BRA1 2027 has played matches by May 2027")

	CareerWorldLeagues.archive_expired(career, catalog, "2027-07-10")
	var wl_after: Dictionary = career.data.get("world_leagues", {})
	var arch: Dictionary = career.data.get("world_leagues_archive", {})
	_check(not wl_after.get(es1_sk, {}).has("ES1"),
		"ES1 2026 raw state removed from world_leagues after archiving")
	_check(arch.get(es1_sk, {}).has("ES1"),
		"ES1 2026 archived in world_leagues_archive")
	var es1_arch: Dictionary = arch[es1_sk]["ES1"]
	_check((es1_arch.get("table", []) as Array).size() == 20,
		"ES1 archive has full 20-club table")
	_check((es1_arch.get("leaders", {}).get("goals", []) as Array).size() > 0,
		"ES1 archive captured top scorers")
	_check(wl_after.get(bra_2027_sk, {}).has("BRA1"),
		"July 2027 cutoff does NOT close ongoing BRA1 2027 season")

	# 4. CareerJobs.switch_club into already-opened IT1 transfers results up to date - 1 + builds cups
	var sw_career := CareerFactory.create(catalog, int(gb1_clubs[0]["id"]), "Switch Boss", 189, 77777)
	sw_career.data["date"] = "2026-10-20"
	var it1_pre := CareerWorldLeagues.ensure_up_to(sw_career, catalog, "IT1", "2026-10-15", true)
	var it1_sk := CareerJobs.season_start_covering("IT1", "2026-10-20")
	var it1_pre_results: Dictionary = (it1_pre["results"] as Dictionary).duplicate(true)
	var it1_target_club := str((it1_pre["league_club_ids"] as Array)[0])
	var sw_res := CareerJobs.switch_club(sw_career, catalog, it1_target_club)
	_check(bool(sw_res.get("ok", false)), "switch_club into opened IT1 succeeds")
	_check(sw_career.league_id == "IT1", "career switched to IT1")
	var transferred_preserved := true
	for fid in it1_pre_results:
		if sw_career.results.get(fid) != it1_pre_results[fid]:
			transferred_preserved = false
			break
	_check(transferred_preserved, "switch_club preserved all pre-opened IT1 results")
	_check(not sw_career.data.get("world_leagues", {}).get(it1_sk, {}).has("IT1"),
		"IT1 removed from world_leagues once active")
	_check(sw_career.data.get("world_leagues", {}).get("2026-07-10", {}).has("GB1"),
		"old active league GB1 exported into world_leagues on switch_club")
	var has_non_league_comp := false
	for comp in sw_career.data.get("competitions", []):
		if comp is Dictionary and str((comp as Dictionary).get("kind", "")) != "league":
			has_non_league_comp = true
			break
	_check(has_non_league_comp, "domestic cup/supercup built on top of transferred IT1 schedule")

	# 5. Atomic 3+ tier pyramid rollover in next_season (GB3 -> GB2)
	var eng_sizes := {}
	for lid in ["GB1", "GB2", "GB3", "GB4"]:
		eng_sizes[lid] = catalog.all_teams_for_league(lid).size()
	var gb3_clubs := catalog.all_teams_for_league("GB3")
	var gb3_career := CareerFactory.create(catalog, int(gb3_clubs[0]["id"]), "League One Boss", 189, 9001)
	gb3_career.data["results"] = {}
	# Finish all league + generated cup/playoff rounds, with our GB3 club winning every league match.
	for _round_pass in range(12):
		CareerFactory.ensure_stages(gb3_career)
		CareerCompetitions.ensure(gb3_career)
		var added_any := false
		for f in gb3_career.schedule:
			var fid := str(f.get("id", ""))
			if gb3_career.results.has(fid):
				continue
			added_any = true
			var is_league := str(f.get("competition", "GB3")) == "GB3"
			if str(f.get("home", "")) == gb3_career.club_id:
				gb3_career.data["results"][fid] = {"home": 3, "away": 0} if is_league else {"home": 0, "away": 2}
			elif str(f.get("away", "")) == gb3_career.club_id:
				gb3_career.data["results"][fid] = {"home": 0, "away": 3} if is_league else {"home": 2, "away": 0}
			else:
				gb3_career.data["results"][fid] = {"home": 1, "away": 0}
		if not added_any:
			break
	gb3_career.data["date"] = CareerSeason.season_end(gb3_career)
	var trans := CareerSeason.transition(catalog, gb3_career)
	_check(not trans.is_empty(), "GB3 season transition succeeds: " + CareerSeason.last_error)
	_check(str(trans.get("league_id", "")) == "GB2", "GB3 winner promotes to GB2")
	var ns_ok := CareerSeason.next_season(gb3_career, catalog, trans)
	_check(ns_ok, "GB3 -> GB2 next_season succeeds: " + CareerSeason.last_error)
	_check(gb3_career.league_id == "GB2", "career league_id is now GB2")
	var wlr_gb2 := CareerWorldLeagues.league_roster(gb3_career, catalog, "GB2")
	var career_sorted := gb3_career.league_club_ids.duplicate()
	career_sorted.sort()
	var wlr_sorted := wlr_gb2.duplicate()
	wlr_sorted.sort()
	_check(career_sorted == wlr_sorted,
		"career.league_club_ids == world_league_rosters['GB2'] after GB3 -> GB2 promotion")
	_check(gb3_career.league_club_ids.has(gb3_career.club_id),
		"promoted club is in GB2 league_club_ids")
	_check_country_invariants(gb3_career, catalog, "England", eng_sizes, "GB3->GB2 next_season")

	# 6. Lazy catch-up for unvisited multi-tier country (Argentina: ARGC, ARG2, AR3F) in Season 3 (2028)
	var arg_sizes := {}
	for lid in ["ARGC", "ARG2", "AR3F"]:
		arg_sizes[lid] = catalog.all_teams_for_league(lid).size()
	var arg_orig_argc := CareerWorldLeagues.league_roster(gb3_career, catalog, "ARGC")
	CareerWorldLeagues.ensure_country_pyramid_current(gb3_career, catalog, "Argentina", 2028)
	var arg_rolled := int(gb3_career.data.get("world_pyramid_rolled", {}).get("Argentina", 0))
	_check(arg_rolled == 2027, "Argentina lazy catch-up rolled through 2027 (got %d)" % arg_rolled)
	_check_country_invariants(gb3_career, catalog, "Argentina", arg_sizes, "Argentina lazy catch-up 2028")
	var arg_new_argc := CareerWorldLeagues.league_roster(gb3_career, catalog, "ARGC")
	_check(arg_new_argc != arg_orig_argc,
		"Argentina ARGC roster actually changed after 2 seasons of promotion/relegation")

	_finish()


func _finish() -> void:
	if failures.is_empty():
		print("== check_career_world_leagues: PASS (0 failures) ==")
		quit(0)
	else:
		print("== check_career_world_leagues: FAIL (%d failures) ==" % failures.size())
		quit(1)
